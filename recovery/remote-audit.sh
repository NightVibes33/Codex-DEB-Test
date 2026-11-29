export PATH=/var/jb/usr/bin:/var/jb/usr/sbin:/var/jb/bin:/var/jb/sbin:/usr/bin:/usr/sbin:/bin:/sbin:$PATH
set +e
sec() { echo; echo "######## $* ########"; }

sec "INSPECT PRIMITIVES"
cd /tmp

cat > inspect.c << 'CEOF'
#include <stdio.h>
#include <stdint.h>
#include <dlfcn.h>
#include <unistd.h>
#include <signal.h>
#include <setjmp.h>
#include <spawn.h>
#include <sys/wait.h>
#include <mach/mach.h>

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
    fflush(stdout);

    // proc_set_debugged first
    char pidstr[16];
    snprintf(pidstr, sizeof(pidstr), "%d", getpid());
    char *argv[] = {"/var/jb/usr/bin/jbctl", "proc_set_debugged", pidstr, NULL};
    pid_t jpid; int jrc;
    jrc = posix_spawn(&jpid, argv[0], NULL, NULL, argv, environ);
    if (jrc == 0) { int st; waitpid(jpid, &st, 0); printf("debugged ok\n"); }
    fflush(stdout);

    void *h = dlopen("/var/jb/basebin/libjailbreak.dylib", RTLD_NOW);
    if (!h) { printf("dlopen fail\n"); return 1; }

    // Get ALL exported symbols
    printf("\n=== SYMBOLS ===\n");
    const char *syms[] = {
        "jbclient_process_checkin",
        "jbclient_root_get_physrw",
        "jbclient_root_get_physrw_internal",
        "physread32", "physread64", "physwrite32", "physwrite64",
        "kread8", "kread16", "kread32", "kread64",
        "kwrite8", "kwrite16", "kwrite32", "kwrite64",
        "kcall", "kcall8",
        "kbase", "proc_find", "proc_self",
        "jbclient_root_get_pplrw",
        "jbclient_root_steal_pplrw",
        "pplrw_init",
        "physrw_pte_init",
        "libjailbreak_physrw_init",
        "gPPLRWStatus",
        "gPhysRWStatus",
        NULL
    };
    for (int i = 0; syms[i]; i++) {
        void *p = dlsym(h, syms[i]);
        printf("  %s = %p\n", syms[i], p);
    }
    fflush(stdout);

    // Check internal function pointer tables
    // Look for primitives-related globals
    printf("\n=== GLOBALS ===\n");
    const char *globals[] = {
        "gPrimitives", "gPPLRWStatus", "gPhysRWStatus",
        "primitives_initialized", "physrw_dev",
        NULL
    };
    for (int i = 0; globals[i]; i++) {
        void *p = dlsym(h, globals[i]);
        if (p) {
            printf("  %s @ %p:", globals[i], p);
            TRY("global read") {
                uint64_t *q = (uint64_t*)p;
                for (int j = 0; j < 4; j++) printf(" 0x%llX", (unsigned long long)q[j]);
            } ENDTRY;
            printf("\n");
        } else {
            printf("  %s = (null)\n", globals[i]);
        }
    }
    fflush(stdout);

    // Do checkin + physrw
    int (*checkin)(void) = dlsym(h, "jbclient_process_checkin");
    int (*get_physrw)(void) = dlsym(h, "jbclient_root_get_physrw");

    TRY("checkin") { printf("checkin=%d\n", checkin()); } ENDTRY;
    fflush(stdout);
    TRY("physrw") { printf("physrw=%d\n", get_physrw()); } ENDTRY;
    fflush(stdout);

    // Check globals AFTER init
    printf("\n=== GLOBALS AFTER INIT ===\n");
    for (int i = 0; globals[i]; i++) {
        void *p = dlsym(h, globals[i]);
        if (p) {
            printf("  %s:", globals[i]);
            TRY("post-init") {
                uint64_t *q = (uint64_t*)p;
                for (int j = 0; j < 8; j++) printf(" 0x%llX", (unsigned long long)q[j]);
            } ENDTRY;
            printf("\n");
        }
    }
    fflush(stdout);

    // Dump first 32 bytes of physread64 function to understand what it does
    printf("\n=== PHYSREAD64 CODE ===\n");
    void *pr64 = dlsym(h, "physread64");
    if (pr64) {
        uint32_t *code = (uint32_t*)pr64;
        for (int i = 0; i < 16; i++) {
            printf("  +%02X: %08X\n", i*4, code[i]);
        }
    }
    fflush(stdout);

    // Also dump kread64
    printf("\n=== KREAD64 CODE ===\n");
    void *kr64 = dlsym(h, "kread64");
    if (kr64) {
        uint32_t *code = (uint32_t*)kr64;
        for (int i = 0; i < 16; i++) {
            printf("  +%02X: %08X\n", i*4, code[i]);
        }
    }
    fflush(stdout);

    // Try host_get_special_port for kernel task
    printf("\n=== HOST PORTS ===\n");
    mach_port_t host = mach_host_self();
    for (int port_id = 1; port_id <= 10; port_id++) {
        mach_port_t sp = MACH_PORT_NULL;
        kern_return_t kr = host_get_special_port(host, HOST_LOCAL_NODE, port_id, &sp);
        if (kr == KERN_SUCCESS && sp != MACH_PORT_NULL) {
            printf("  special_port[%d] = 0x%X\n", port_id, sp);
        }
    }
    // Try port 4 (HOST_PRIV) specifically
    mach_port_t hp = MACH_PORT_NULL;
    kern_return_t kr = host_get_special_port(host, HOST_LOCAL_NODE, 4, &hp);
    printf("  host_priv port: kr=%d port=0x%X\n", kr, hp);
    fflush(stdout);

    printf("\nDONE\n");
    return 0;
}
CEOF
clang -o /tmp/inspect /tmp/inspect.c -arch arm64 2>&1
echo "compile=$?"
ldid -S/tmp/ent.plist /tmp/inspect 2>&1
echo "run:"
timeout 10 /tmp/inspect 2>&1
echo "exit=$?"

sec "DONE34"
