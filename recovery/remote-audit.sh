export PATH=/var/jb/usr/bin:/var/jb/usr/sbin:/var/jb/bin:/var/jb/sbin:/usr/bin:/usr/sbin:/bin:/sbin:$PATH
set +e
sec() { echo; echo "######## $* ########"; }

sec "LIBKRW WITH DEBUGGED"
cd /tmp

cat > krw_test.c << 'CEOF'
#include <stdio.h>
#include <stdint.h>
#include <dlfcn.h>
#include <unistd.h>
#include <signal.h>
#include <setjmp.h>
#include <spawn.h>
#include <sys/wait.h>
#include <string.h>

static sigjmp_buf jmpbuf;
static volatile int in_try = 0;
void handler(int sig) { if (in_try) siglongjmp(jmpbuf, sig); _exit(128+sig); }
#define TRY(label) do { in_try=1; int _sig=sigsetjmp(jmpbuf,1); if(_sig){printf("CRASH(%d) %s\n",_sig,label);fflush(stdout);in_try=0;break;}
#define ENDTRY in_try=0; } while(0)
extern char **environ;

int main(void) {
    signal(SIGSEGV, handler);
    signal(SIGBUS, handler);
    printf("pid=%d uid=%d\n", getpid(), getuid());

    // proc_set_debugged
    char pidstr[16];
    snprintf(pidstr, sizeof(pidstr), "%d", getpid());
    char *argv[] = {"/var/jb/usr/bin/jbctl", "proc_set_debugged", pidstr, NULL};
    pid_t jpid; posix_spawn(&jpid, argv[0], NULL, NULL, argv, environ);
    int st; waitpid(jpid, &st, 0);
    printf("debugged\n"); fflush(stdout);

    // Load libjailbreak and do checkin first
    void *jb = dlopen("/var/jb/basebin/libjailbreak.dylib", RTLD_NOW);
    if (jb) {
        int (*checkin)(void) = dlsym(jb, "jbclient_process_checkin");
        TRY("jb_checkin") {
            printf("jb checkin=%d\n", checkin());
        } ENDTRY;
    }
    fflush(stdout);

    // Now try libkrw
    printf("\n=== LIBKRW ===\n");
    void *krw = dlopen("/var/jb/usr/lib/libkrw.0.dylib", RTLD_NOW);
    if (!krw) {
        printf("libkrw dlopen fail: %s\n", dlerror());
        // Try loading the dopamine plugin directly
        krw = dlopen("/var/jb/usr/lib/libkrw/libkrw-dopamine.dylib", RTLD_NOW);
        if (!krw) printf("dopamine plugin fail: %s\n", dlerror());
    }
    if (!krw) { printf("No libkrw\n"); goto try_direct; }
    printf("libkrw loaded\n");

    // libkrw API
    int (*kread)(uint64_t, void*, size_t) = dlsym(krw, "kread");
    int (*kwrite)(uint64_t, const void*, size_t) = dlsym(krw, "kwrite");
    uint64_t (*kbase_fn)(void) = dlsym(krw, "kbase");

    // Also look for krw_initializer
    void *(*krw_init)(void) = dlsym(krw, "krw_initializer");

    printf("kread=%p kwrite=%p kbase=%p krw_init=%p\n", kread, kwrite, kbase_fn, krw_init);
    fflush(stdout);

    // Try kbase
    if (kbase_fn) {
        TRY("kbase") {
            uint64_t kb = kbase_fn();
            printf("kbase()=0x%llX\n", (unsigned long long)kb);
        } ENDTRY;
    }
    fflush(stdout);

    // Try kread
    if (kread) {
        uint64_t val = 0;
        TRY("kread") {
            int rc = kread(0xFFFFFFF01A35C000ULL, &val, 8);
            printf("kread rc=%d val=0x%llX\n", rc, (unsigned long long)val);
        } ENDTRY;

        uint32_t magic = 0;
        TRY("kread32") {
            int rc = kread(0xFFFFFFF01A35C000ULL, &magic, 4);
            printf("kread32 rc=%d magic=0x%08X (want FEEDFACF)\n", rc, magic);
        } ENDTRY;
    }
    fflush(stdout);

try_direct:
    // Also try: call libjailbreak_physrw_init directly
    printf("\n=== DIRECT PHYSRW INIT ===\n");
    if (jb) {
        void (*physrw_init)(void*, void*) = dlsym(jb, "libjailbreak_physrw_init");
        printf("libjailbreak_physrw_init = %p\n", physrw_init);

        // Also look for internal XPC functions
        const char *xpc_syms[] = {
            "jbclient_xpc_connect",
            "jbdswProcessBinary",
            "jbd_connect",
            "xpc_connection_create_mach_service",
            NULL
        };
        for (int i = 0; xpc_syms[i]; i++) {
            void *p = dlsym(jb, xpc_syms[i]);
            if (p) printf("  %s = %p\n", xpc_syms[i], p);
        }

        // Check all nm symbols for anything physrw/prim related
        // Let's look at what functions reference gPrimitives
        void *gp = dlsym(jb, "gPrimitives");
        printf("gPrimitives = %p\n", gp);

        // Try libjailbreak_physrw_init with NULL args (might set up defaults)
        if (physrw_init) {
            TRY("physrw_init(0,0)") {
                physrw_init(NULL, NULL);
                printf("physrw_init called\n");
            } ENDTRY;
        }
        fflush(stdout);

        // Check gPrimitives again
        if (gp) {
            uint64_t *q = (uint64_t*)gp;
            printf("gPrimitives after init:");
            TRY("gp_read") {
                for (int i = 0; i < 8; i++) printf(" 0x%llX", (unsigned long long)q[i]);
            } ENDTRY;
            printf("\n");
        }
    }
    fflush(stdout);

    // Try using dimentio's kread by looking at how it works
    // dimentio finds kbase by scanning NVRAM for boot-nonce
    // Let's see if we can find kernel task port via bootstrap
    printf("\n=== BOOTSTRAP PORTS ===\n");
    TRY("bootstrap") {
        #include <mach/mach.h>
        mach_port_t bp;
        task_get_bootstrap_port(mach_task_self(), &bp);
        printf("bootstrap port = 0x%X\n", bp);

        // Try looking up jailbreakd service
        mach_port_t jbd_port;
        kern_return_t kr;
        kr = bootstrap_look_up(bp, "com.opa334.jailbreakd", &jbd_port);
        printf("jailbreakd lookup: kr=%d port=0x%X\n", kr, jbd_port);

        kr = bootstrap_look_up(bp, "cy:com.saurik.substrated", &jbd_port);
        printf("substrated lookup: kr=%d port=0x%X\n", kr, jbd_port);
    } ENDTRY;
    fflush(stdout);

    printf("\nDONE\n");
    return 0;
}
CEOF
clang -o /tmp/krw_test /tmp/krw_test.c -arch arm64 -framework CoreFoundation 2>&1
echo "compile=$?"
ldid -S/tmp/ent.plist /tmp/krw_test 2>&1
echo "run:"
timeout 15 /tmp/krw_test 2>&1
echo "exit=$?"

sec "DONE35"
