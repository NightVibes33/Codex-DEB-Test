export PATH=/var/jb/usr/bin:/var/jb/usr/sbin:/var/jb/bin:/var/jb/sbin:/usr/bin:/usr/sbin:/bin:/sbin:$PATH
set +e
sec() { echo; echo "######## $* ########"; }

sec "PHYSRW VALIDATE"
cd /tmp
cat > physrw3.c << 'CEOF'
#include <stdio.h>
#include <stdint.h>
#include <dlfcn.h>
#include <string.h>
#include <unistd.h>
#include <signal.h>
#include <setjmp.h>

static sigjmp_buf jmpbuf;
static volatile int in_try = 0;
void handler(int sig) { if (in_try) siglongjmp(jmpbuf, sig); _exit(128+sig); }
#define TRY(label) do { in_try=1; int _sig=sigsetjmp(jmpbuf,1); if(_sig){printf("CRASH(%d) %s\n",_sig,label);fflush(stdout);in_try=0;break;}
#define ENDTRY in_try=0; } while(0)

int main(void) {
    signal(SIGSEGV, handler);
    signal(SIGBUS, handler);
    printf("uid=%d pid=%d\n", getuid(), getpid());

    void *h = dlopen("/var/jb/basebin/libjailbreak.dylib", RTLD_NOW);
    if (!h) { printf("dlopen fail\n"); return 1; }

    int (*get_physrw)(void) = dlsym(h, "jbclient_root_get_physrw");
    uint64_t (*kr64)(uint64_t) = dlsym(h, "kread64");
    uint64_t (*pr64)(uint64_t) = dlsym(h, "physread64");
    uint32_t (*kr32)(uint64_t) = dlsym(h, "kread32");
    uint32_t (*pr32)(uint64_t) = dlsym(h, "physread32");
    void (*kw64)(uint64_t, uint64_t) = dlsym(h, "kwrite64");
    void (*pw64)(uint64_t, uint64_t) = dlsym(h, "physwrite64");

    printf("kr32=%p pr32=%p kw64=%p pw64=%p\n", kr32, pr32, kw64, pw64);
    fflush(stdout);

    int rc = get_physrw();
    printf("physrw rc=%d\n", rc);
    if (rc != 0) { printf("FAILED\n"); return 1; }
    fflush(stdout);

    uint64_t kbase = 0xFFFFFFF01A35C000ULL;

    // 1. Validate kread: check Mach-O magic at kbase
    printf("\n=== KREAD VALIDATION ===\n");
    TRY("kread32 kbase") {
        uint32_t magic = kr32(kbase);
        printf("kbase magic (kr32) = 0x%08X (expect 0xFEEDFACF)\n", magic);
    } ENDTRY;

    TRY("kread64 kbase") {
        uint64_t v = kr64(kbase);
        printf("kbase (kr64) = 0x%016llX\n", (unsigned long long)v);
    } ENDTRY;

    TRY("kread64 kbase+8") {
        uint64_t v = kr64(kbase + 8);
        printf("kbase+8 (kr64) = 0x%016llX\n", (unsigned long long)v);
    } ENDTRY;

    // Read kernproc to validate
    TRY("kread64 kernproc") {
        uint64_t v = kr64(0xFFFFFFF01A486978ULL);
        printf("kernproc ptr = 0x%016llX\n", (unsigned long long)v);
    } ENDTRY;

    // 2. Validate physread: PMGR registers
    printf("\n=== PHYSREAD PMGR ===\n");
    uint64_t pmgr_base = 0x20E000000ULL;
    for (int i = 0; i < 16; i++) {
        TRY("physread64 pmgr") {
            uint64_t v = pr64(pmgr_base + i * 8);
            printf("PMGR[0x%03X] = 0x%016llX\n", i*8, (unsigned long long)v);
        } ENDTRY;
    }
    fflush(stdout);

    // 3. Read GPU SGX registers (phys 0x201000000)
    printf("\n=== PHYSREAD SGX GPU ===\n");
    uint64_t sgx_base = 0x201000000ULL;
    for (int i = 0; i < 8; i++) {
        TRY("physread64 sgx") {
            uint64_t v = pr64(sgx_base + i * 8);
            printf("SGX[0x%03X] = 0x%016llX\n", i*8, (unsigned long long)v);
        } ENDTRY;
    }
    fflush(stdout);

    // 4. Read CPU DVFM registers (phys 0x202050000)
    printf("\n=== PHYSREAD CPU DVFM ===\n");
    uint64_t cpu_base = 0x202050000ULL;
    for (int i = 0; i < 8; i++) {
        TRY("physread64 cpu") {
            uint64_t v = pr64(cpu_base + i * 8);
            printf("CPU0[0x%03X] = 0x%016llX\n", i*8, (unsigned long long)v);
        } ENDTRY;
    }
    fflush(stdout);

    // 5. Read PMGR clock gate area for GPU (PMGR + 0x68000 region)
    printf("\n=== PHYSREAD PMGR GPU CLK ===\n");
    uint64_t gpu_clk = pmgr_base + 0x68000ULL;
    for (int i = 0; i < 8; i++) {
        TRY("physread64 gpu_clk") {
            uint64_t v = pr64(gpu_clk + i * 8);
            printf("PMGR_GPU[0x%03X] = 0x%016llX\n", i*8, (unsigned long long)v);
        } ENDTRY;
    }
    fflush(stdout);

    // 6. Read PMGR PLL area (PLLs typically at PMGR + 0x0000-0x1000)
    printf("\n=== PHYSREAD PMGR PLL ===\n");
    for (int off = 0; off <= 0x200; off += 0x20) {
        TRY("physread64 pll") {
            uint64_t v = pr64(pmgr_base + off);
            printf("PMGR_PLL[0x%04X] = 0x%016llX\n", off, (unsigned long long)v);
        } ENDTRY;
    }
    fflush(stdout);

    printf("\nDONE\n");
    return 0;
}
CEOF

clang -o /tmp/physrw3 /tmp/physrw3.c -arch arm64 2>&1
echo "compile rc=$?"
ldid -S/tmp/ent.plist /tmp/physrw3 2>&1
echo "run:"
timeout 20 /tmp/physrw3 2>&1
echo "exit: $?"

sec "DONE31"
