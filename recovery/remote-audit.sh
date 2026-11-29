export PATH=/var/jb/usr/bin:/var/jb/usr/sbin:/var/jb/bin:/var/jb/sbin:/usr/bin:/usr/sbin:/bin:/sbin:$PATH
set +e
sec() { echo; echo "######## $* ########"; }

sec "PHYSRW TEST2"
cd /tmp
cat > physrw2.c << 'CEOF'
#include <stdio.h>
#include <stdint.h>
#include <dlfcn.h>
#include <string.h>
#include <unistd.h>
#include <signal.h>
#include <setjmp.h>

static sigjmp_buf jmpbuf;
static volatile int in_try = 0;

void handler(int sig) {
    if (in_try) siglongjmp(jmpbuf, sig);
    _exit(128+sig);
}

#define TRY(label) do { \
    in_try = 1; \
    int _sig = sigsetjmp(jmpbuf, 1); \
    if (_sig) { printf("  CRASHED (signal %d) in %s\n", _sig, label); fflush(stdout); in_try=0; break; }

#define ENDTRY in_try = 0; } while(0)

int main(void) {
    signal(SIGSEGV, handler);
    signal(SIGBUS, handler);
    signal(SIGABRT, handler);

    printf("uid=%d pid=%d\n", getuid(), getpid());
    fflush(stdout);

    void *h = dlopen("/var/jb/basebin/libjailbreak.dylib", RTLD_NOW);
    if (!h) { printf("dlopen fail: %s\n", dlerror()); return 1; }
    printf("libjailbreak loaded\n");
    fflush(stdout);

    // Get all function pointers
    char* (*get_jbroot)(void) = dlsym(h, "jbclient_get_jbroot");
    int (*get_physrw)(void) = dlsym(h, "jbclient_root_get_physrw");
    uint64_t (*kr64)(uint64_t) = dlsym(h, "kread64");
    void (*kw64)(uint64_t, uint64_t) = dlsym(h, "kwrite64");
    uint64_t (*pr64)(uint64_t) = dlsym(h, "physread64");
    void (*pw64)(uint64_t, uint64_t) = dlsym(h, "physwrite64");

    // 1. Try jbclient_get_jbroot (simplest call)
    TRY("get_jbroot") {
        char *root = get_jbroot();
        printf("jbroot = %s\n", root ? root : "(null)");
        fflush(stdout);
    } ENDTRY;

    // 2. Try jbclient_root_get_physrw
    TRY("get_physrw") {
        printf("Calling jbclient_root_get_physrw...\n");
        fflush(stdout);
        int rc = get_physrw();
        printf("  physrw rc = %d\n", rc);
        fflush(stdout);
    } ENDTRY;

    // 3. Try kread64 on kernel base (might work if primitives initialized by library)
    TRY("kread64") {
        printf("kread64(0xFFFFFFF01A35C000)...\n");
        fflush(stdout);
        uint64_t v = kr64(0xFFFFFFF01A35C000ULL);
        printf("  = 0x%016llX\n", (unsigned long long)v);
        fflush(stdout);
    } ENDTRY;

    // 4. Try physread64 on PMGR
    TRY("physread64") {
        printf("physread64(0x20E000000)...\n");
        fflush(stdout);
        uint64_t v = pr64(0x20E000000ULL);
        printf("  PMGR[0] = 0x%016llX\n", (unsigned long long)v);
        fflush(stdout);
    } ENDTRY;

    // 5. Check if there's a global primitives struct we can inspect
    // The gPrimitives struct should contain function pointers
    void *gp = dlsym(h, "gPrimitives");
    printf("gPrimitives = %p\n", gp);
    if (gp) {
        uint64_t *ptrs = (uint64_t*)gp;
        for (int i = 0; i < 16; i++) {
            TRY("gPrimitives read") {
                printf("  gPrimitives[%d] = 0x%016llX\n", i, (unsigned long long)ptrs[i]);
            } ENDTRY;
        }
    }
    fflush(stdout);

    // 6. Try dimentio approach: use it to read a specific kernel address
    // Parse its output for the PMGR IO virtual address
    printf("\n=== DIMENTIO KREAD APPROACH ===\n");
    fflush(stdout);

    // Use dimentio to read kernel memory at known locations
    // First, check what dimentio can do
    FILE *fp = popen("dimentio 2>&1 | head -40", "r");
    if (fp) {
        char buf[512];
        while (fgets(buf, sizeof(buf), fp)) printf("dim: %s", buf);
        pclose(fp);
    }
    fflush(stdout);

    // Try using dimentio's kbase to scan for PMGR mapping
    // The kernel maps IO space via ml_io_map which creates entries in
    // the gIOKernelMemoryEntries or stores them as IODeviceMemory objects.
    // We need to find the virtual address for phys 0x20E000000.
    //
    // On XNU, ml_io_map stores the mapping in io_map_start = 0xFFFFFFF0F8000000 range
    // Let's try reading a few addresses in that range via dimentio

    printf("\nDONE\n");
    return 0;
}
CEOF

clang -o /tmp/physrw2 /tmp/physrw2.c -arch arm64 2>&1
echo "compile rc=$?"
ldid -S/tmp/ent.plist /tmp/physrw2 2>&1
echo "run:"
timeout 15 /tmp/physrw2 2>&1
echo "exit: $?"

sec "DIMENTIO KREAD"
# Try using dimentio with specific args to see if it can read addresses
dimentio -h 2>&1 | head -20
echo "---"
# dimentio normally just prints kbase, kernproc etc
# Let's capture its full normal output and look for useful data
dimentio 2>&1 | head -60

sec "DONE30"
