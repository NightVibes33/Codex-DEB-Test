export PATH=/var/jb/usr/bin:/var/jb/usr/sbin:/var/jb/bin:/var/jb/sbin:/usr/bin:/usr/sbin:/bin:/sbin:$PATH
set +e
sec() { echo; echo "######## $* ########"; }

sec "KREAD RECON"
cd /tmp

cat > kread_recon.c << 'CEOF'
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

static int (*kread_fn)(uint64_t, void*, size_t);
static int (*kwrite_fn)(uint64_t, const void*, size_t);

uint64_t kr64(uint64_t addr) {
    uint64_t val = 0;
    kread_fn(addr, &val, 8);
    return val;
}
uint32_t kr32(uint64_t addr) {
    uint32_t val = 0;
    kread_fn(addr, &val, 4);
    return val;
}
void kreadbuf(uint64_t addr, void *buf, size_t len) {
    kread_fn(addr, buf, len);
}

int main(void) {
    signal(SIGSEGV, handler);
    signal(SIGBUS, handler);

    // proc_set_debugged + checkin
    char pidstr[16]; snprintf(pidstr, sizeof(pidstr), "%d", getpid());
    char *a[] = {"/var/jb/usr/bin/jbctl", "proc_set_debugged", pidstr, NULL};
    pid_t jp; posix_spawn(&jp, a[0], NULL, NULL, a, environ);
    int st; waitpid(jp, &st, 0);

    void *jb = dlopen("/var/jb/basebin/libjailbreak.dylib", RTLD_NOW);
    int (*ci)(void) = dlsym(jb, "jbclient_process_checkin");
    ci();

    // Load libkrw
    void *krw = dlopen("/var/jb/usr/lib/libkrw.0.dylib", RTLD_NOW);
    if (!krw) { printf("no libkrw\n"); return 1; }
    kread_fn = dlsym(krw, "kread");
    kwrite_fn = dlsym(krw, "kwrite");
    uint64_t (*kbase_fn)(void) = dlsym(krw, "kbase");
    if (!kread_fn || !kbase_fn) { printf("no kread/kbase\n"); return 1; }

    uint64_t kbase = kbase_fn();
    printf("kbase=0x%llX\n", (unsigned long long)kbase);
    printf("magic=0x%08X\n", kr32(kbase));
    fflush(stdout);

    // kernproc is at known address
    uint64_t kernproc_ptr = 0xFFFFFFF01A486978ULL;
    uint64_t kernproc = kr64(kernproc_ptr);
    printf("kernproc=0x%llX\n", (unsigned long long)kernproc);
    fflush(stdout);

    // On XNU, IO mappings are done via ml_io_map which uses IODeviceMemory
    // The PMGR is mapped via the IOService tree
    // We need to find the virtual address for physical 0x20E000000

    // Strategy: Scan the kernel's gIOKernelMemoryEntries or similar
    // On A9 XNU, IO space is typically mapped starting at 0xFFFFFFF0F8000000
    // The PMGR at phys 0x20E000000 should be in the IO map region

    // Let's try the common A9 IO base mapping
    // On iPhone 6s, the IO map typically starts around:
    // VA = 0xFFFFFFF007004000 + (phys - io_base)
    // But the exact mapping depends on the kernel slide

    // Alternative: scan for PMGR signature patterns in IO space
    // PMGR registers have known bit patterns

    // First let's find the kernel slide
    uint64_t slide = kbase - 0xFFFFFFF007004000ULL; // unslid base
    printf("slide=0x%llX\n", (unsigned long long)slide);

    // On XNU for A9, IO space (physical 0x200000000+) is mapped via
    // ml_io_map into kernel virtual space. The mappings are stored
    // in the IOMapper / IODeviceMemory structures.

    // Let's scan for the actual gVirtBase/gPhysBase/gPhysSize globals
    // These are in the __DATA.__data segment
    // On A9 XNU: gVirtBase, gPhysBase, gPhysSize control VA<->PA mapping

    // Another approach: use the kernel's pmap to translate phys->virt
    // Or search for known PMGR register values

    // Let's try reading known IO space addresses
    // The ml_io_map on A9 creates mappings in a specific VA range
    // Typically: 0xFFFFFFF0F8XXXXXX for IO-mapped peripherals

    printf("\n=== IO MAPPING SCAN ===\n");

    // Try different possible VA ranges for PMGR (phys 0x20E000000)
    // On A9, arm-io is at phys 0x200000000
    // PMGR offset from arm-io base = 0x0E000000
    // The kernel maps arm-io children individually via ml_io_map

    // Let's look at the IOService registry to find the PMGR mapping
    // by reading the IODeviceMemory descriptor from the PMGR node

    // But first, let's try brute-force: read a few candidate VA ranges
    // On iOS 15, IO peripherals are often in 0xFFFFFFF0F0000000 - 0xFFFFFFF0FFFFFFFF range

    // PMGR should contain recognizable patterns - clock gate registers
    // have specific bit patterns (enabled/disabled states)

    // Let's try to find gPhysBase and gVirtBase from the kernel
    // These are typically near the start of __DATA

    // Read kernproc task to find the kernel map
    // proc->task is at offset 0x10 on this kernel
    printf("\n=== KERNEL TASK ===\n");
    uint64_t kernproc_val = kr64(kernproc_ptr);
    // Try different proc struct offsets for ->task
    for (int off = 0x08; off <= 0x20; off += 8) {
        uint64_t maybe_task = kr64(kernproc_val + off);
        printf("kernproc+0x%02X = 0x%llX\n", off, (unsigned long long)maybe_task);
    }
    fflush(stdout);

    // Use dimentio's known our_task value as reference
    uint64_t our_task = 0xFFFFFFF47BBF92D8ULL; // from dimentio output (may be stale)

    // Let's try to find gVirtBase by scanning kernel data
    // On A9 iOS 15, the data segment is after text
    // kbase + text_size + data_offset
    // We know sec_text_addr from dimentio: 0xFFFFFFF00714C000

    // Actually, let's search for the ARM io map base
    // by looking at the kernel boot args or the device tree in memory

    // Simpler approach: scan possible IO VA ranges and look for non-zero values
    printf("\n=== VA SCAN FOR IO ===\n");
    uint64_t io_bases[] = {
        0xFFFFFFF010000000ULL,  // possible IO map region
        0xFFFFFFF020000000ULL,
        0xFFFFFFF030000000ULL,
        0xFFFFFFF040000000ULL,
        0xFFFFFFF0E0000000ULL,
        0xFFFFFFF0F0000000ULL,
        0xFFFFFFF0F8000000ULL,
        0xFFFFFFF100000000ULL,
        0xFFFFFFF200000000ULL,
        0xFFFFFFF300000000ULL,
    };
    for (int b = 0; b < 10; b++) {
        TRY("io_scan") {
            uint64_t v = kr64(io_bases[b]);
            printf("VA 0x%llX = 0x%llX\n", (unsigned long long)io_bases[b], (unsigned long long)v);
        } ENDTRY;
    }
    fflush(stdout);

    // Try reading PMGR via the slid IO base
    // On A9 with KTRR, IO is mapped at high VA like 0xFFFFFFF0F0000000 + offset
    // PMGR phys 0x20E000000, arm-io phys 0x200000000
    // If arm-io VA = X, then PMGR VA = X + 0x0E000000

    // Some kernels put IO at gVirtBase = kbase + big_offset
    // Let's try with known patterns:
    // On A9 iOS 15 KASLR, IO space could be anywhere
    // But the page tables will tell us - let's read TTBR1_EL1
    // We can't read system registers from userspace, but we can find
    // the kernel page tables from the kernel task structure

    printf("\n=== KERNEL PMAP ===\n");
    // On XNU, the kernel pmap is accessible via kernel_pmap global
    // kernel_pmap is typically near the beginning of __DATA
    // Let's try to find it by pattern matching

    // Actually, let's use a more direct approach
    // We know the kernel base, let's find __DATA segment and scan for
    // pointers that look like page table entries

    // Mach-O header parsing to find __DATA segment
    uint32_t ncmds = kr32(kbase + 16);
    uint32_t sizeofcmds = kr32(kbase + 20);
    printf("ncmds=%u sizeofcmds=%u\n", ncmds, sizeofcmds);

    uint64_t data_vmaddr = 0, data_vmsize = 0;
    uint64_t cmd_off = kbase + 32; // skip mach_header_64
    for (uint32_t i = 0; i < ncmds && i < 50; i++) {
        uint32_t cmd = kr32(cmd_off);
        uint32_t cmdsize = kr32(cmd_off + 4);
        if (cmd == 0x19) { // LC_SEGMENT_64
            char segname[17] = {0};
            kreadbuf(cmd_off + 8, segname, 16);
            uint64_t vmaddr = kr64(cmd_off + 24);
            uint64_t vmsize = kr64(cmd_off + 32);
            printf("seg %-16s VA=0x%llX size=0x%llX\n", segname,
                   (unsigned long long)vmaddr, (unsigned long long)vmsize);
            if (strcmp(segname, "__DATA") == 0) {
                data_vmaddr = vmaddr;
                data_vmsize = vmsize;
            }
        }
        cmd_off += cmdsize;
    }
    fflush(stdout);

    printf("\nDONE\n");
    return 0;
}
CEOF
clang -o /tmp/kread_recon /tmp/kread_recon.c -arch arm64 2>&1
echo "compile=$?"
ldid -S/tmp/ent.plist /tmp/kread_recon 2>&1
echo "run:"
timeout 20 /tmp/kread_recon 2>&1
echo "exit=$?"

sec "DONE37"
