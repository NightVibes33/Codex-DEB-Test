export PATH=/var/jb/usr/bin:/var/jb/usr/sbin:/var/jb/bin:/var/jb/sbin:/usr/bin:/usr/sbin:/bin:/sbin:$PATH
set +e
sec() { echo; echo "######## $* ########"; }

sec "LIBKRW TEST"
cd /tmp

cat > krw2.c << 'CEOF'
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
    char *a[] = {"/var/jb/usr/bin/jbctl", "proc_set_debugged", pidstr, NULL};
    pid_t jp; posix_spawn(&jp, a[0], NULL, NULL, a, environ);
    int st; waitpid(jp, &st, 0);
    printf("debugged\n"); fflush(stdout);

    // Load libjailbreak and checkin
    void *jb = dlopen("/var/jb/basebin/libjailbreak.dylib", RTLD_NOW);
    if (jb) {
        int (*ci)(void) = dlsym(jb, "jbclient_process_checkin");
        TRY("checkin") { printf("checkin=%d\n", ci()); } ENDTRY;
    }
    fflush(stdout);

    // Load libkrw
    printf("\n=== LIBKRW ===\n");
    void *krw = dlopen("/var/jb/usr/lib/libkrw.0.dylib", RTLD_NOW);
    printf("libkrw=%p err=%s\n", krw, krw ? "ok" : dlerror());
    fflush(stdout);

    if (krw) {
        // List ALL symbols from libkrw
        const char *names[] = {
            "kread", "kwrite", "kbase", "kread_buf", "kwrite_buf",
            "krw_kbase", "krw_kread", "krw_kwrite",
            "krw_kread32", "krw_kread64", "krw_kwrite32", "krw_kwrite64",
            "kreadbuf", "kwritebuf",
            NULL
        };
        for (int i = 0; names[i]; i++) {
            void *p = dlsym(krw, names[i]);
            if (p) printf("  %s = %p\n", names[i], p);
        }
        fflush(stdout);

        // Try the standard kread
        int (*kread)(uint64_t, void*, size_t) = dlsym(krw, "kread");
        int (*kreadbuf)(uint64_t, void*, size_t) = dlsym(krw, "kreadbuf");

        if (kread) {
            uint32_t magic = 0;
            TRY("kread4") {
                int rc = kread(0xFFFFFFF01A35C000ULL, &magic, 4);
                printf("kread(kbase,4) rc=%d magic=0x%08X\n", rc, magic);
            } ENDTRY;
        }
        if (kreadbuf) {
            uint32_t magic = 0;
            TRY("kreadbuf4") {
                int rc = kreadbuf(0xFFFFFFF01A35C000ULL, &magic, 4);
                printf("kreadbuf(kbase,4) rc=%d magic=0x%08X\n", rc, magic);
            } ENDTRY;
        }
    }
    fflush(stdout);

    // Also try loading dopamine plugin directly and calling krw_initializer
    printf("\n=== DOPAMINE PLUGIN ===\n");
    void *dp = dlopen("/var/jb/usr/lib/libkrw/libkrw-dopamine.dylib", RTLD_NOW);
    printf("dopamine plugin=%p\n", dp);
    if (dp) {
        // krw_initializer returns a struct with function pointers
        void* (*init)(void) = dlsym(dp, "krw_initializer");
        void* (*kcall_fn)(void) = dlsym(dp, "kcall");
        printf("krw_initializer=%p kcall=%p\n", init, kcall_fn);

        if (init) {
            TRY("krw_initializer") {
                void *result = init();
                printf("krw_initializer() = %p\n", result);
                if (result) {
                    // The initializer returns a struct with function pointers
                    // Typically: { kbase, kread, kwrite, ... }
                    uint64_t *ptrs = (uint64_t*)result;
                    for (int i = 0; i < 8; i++) {
                        printf("  init_result[%d] = 0x%llX\n", i, (unsigned long long)ptrs[i]);
                    }
                }
            } ENDTRY;
        }
    }
    fflush(stdout);

    // Last resort: try calling libjailbreak_physrw_init with crafted args
    printf("\n=== PHYSRW_INIT ===\n");
    if (jb) {
        // Looking at the decompiled code, libjailbreak_physrw_init likely takes
        // function pointers for physread and physwrite
        // Let's try calling jbclient_root_get_physrw after a fresh dlopen

        // Close and reopen libjailbreak
        dlclose(jb);
        jb = dlopen("/var/jb/basebin/libjailbreak.dylib", RTLD_NOW);

        int (*get_physrw)(void) = dlsym(jb, "jbclient_root_get_physrw");
        uint64_t (*pr64)(uint64_t) = dlsym(jb, "physread64");

        // Checkin again
        int (*ci2)(void) = dlsym(jb, "jbclient_process_checkin");
        TRY("ci2") { printf("checkin2=%d\n", ci2()); } ENDTRY;

        // physrw
        TRY("physrw2") {
            int rc = get_physrw();
            printf("physrw2=%d\n", rc);
        } ENDTRY;

        // Check gPrimitives again
        void *gp = dlsym(jb, "gPrimitives");
        if (gp) {
            uint64_t *q = (uint64_t*)gp;
            printf("gPrimitives:");
            for (int i = 0; i < 8; i++) printf(" %llX", (unsigned long long)q[i]);
            printf("\n");
        }

        // Try reading
        TRY("pr64") {
            uint64_t v = pr64(0x20E000000ULL);
            printf("PMGR=0x%llX\n", (unsigned long long)v);
        } ENDTRY;
    }
    fflush(stdout);

    printf("\nDONE\n");
    return 0;
}
CEOF
clang -o /tmp/krw2 /tmp/krw2.c -arch arm64 2>&1
echo "compile=$?"
ldid -S/tmp/ent.plist /tmp/krw2 2>&1
echo "run:"
timeout 15 /tmp/krw2 2>&1
echo "exit=$?"

sec "DONE36"
