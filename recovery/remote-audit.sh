export PATH=/var/jb/usr/bin:/var/jb/usr/sbin:/var/jb/bin:/var/jb/sbin:/usr/bin:/usr/sbin:/bin:/sbin:$PATH
set +e
sec() { echo; echo "######## $* ########"; }

sec "DEPLOY59: GPU OVERCLOCK VIA DYLD_INSERT"

# Build the overclock dylib
cat > /tmp/oc_gpu.c << 'CEOF'
#include <stdio.h>
#include <mach/mach.h>
#include <stdint.h>
#include <unistd.h>
#include <fcntl.h>
#include <dlfcn.h>
#include <string.h>

static int ofd;
static uint64_t (*kread64_fn)(uint64_t);
static int (*kwrite32_fn)(uint64_t, uint32_t);
static uint64_t (*kwrite64_fn)(uint64_t, uint64_t);

#define KBASE    0xFFFFFFF01A35C000ULL
#define KERNPROC 0xFFFFFFF01A486978ULL

// Scan kernel data segment for gPhysBase/gVirtBase
// These are typically near each other in the __DATA segment
// gPhysBase holds the physical base (usually 0x800000000 on A9)
// gVirtBase holds the corresponding virtual address
static int find_phys_virt_base(uint64_t *phys_base, uint64_t *virt_base) {
    // Strategy: scan kernel DATA region for values that look like physical/virtual bases
    // Physical base is typically 0x800000000 (or similar DRAM base)
    // Virtual base is typically 0xFFFFFFF0xxxxxxxx

    // The kernel text starts at kbase. Data segment is after text.
    // From deploy57: sec_text_addr=0xFFFFFFF00714C000, sec_text_sz=0x685DA0
    // So data starts around 0xFFFFFFF00714C000 + 0x685DA0 = 0xFFFFFFF00D7A9DA0
    // But let's search a known region. gPhysBase/gVirtBase are in __DATA.__common
    // typically around kbase + 0x900000 to kbase + 0xC00000

    // Actually, search the region from kbase+0x700000 (after text) for 8 consecutive bytes
    // where the value looks like 0x800XXXXXX (physical DRAM base)
    uint64_t search_start = KBASE + 0x800000;
    uint64_t search_end = KBASE + 0x1200000;

    dprintf(ofd, "Scanning 0x%llx - 0x%llx for gPhysBase...\n",
            (unsigned long long)search_start, (unsigned long long)search_end);

    for (uint64_t addr = search_start; addr < search_end; addr += 8) {
        uint64_t val = kread64_fn(addr);
        // Look for physical base: typically 0x800000000 on iPhone 6s
        if (val >= 0x800000000ULL && val <= 0x900000000ULL && (val & 0xFFFFF) == 0) {
            // Check if next 8 bytes look like a virtual base (0xFFFFFFF0xxxxxxxx)
            uint64_t next = kread64_fn(addr + 8);
            if ((next & 0xFFFFFFFF00000000ULL) == 0xFFFFFFF000000000ULL) {
                dprintf(ofd, "FOUND: addr=0x%llx gPhysBase=0x%llx gVirtBase=0x%llx\n",
                        (unsigned long long)addr,
                        (unsigned long long)val,
                        (unsigned long long)next);
                *phys_base = val;
                *virt_base = next;
                return 0;
            }
        }
    }

    // Second scan: also try looking for gVirtBase first (it has a recognizable pattern)
    for (uint64_t addr = search_start; addr < search_end; addr += 8) {
        uint64_t val = kread64_fn(addr);
        if ((val & 0xFFFFFFFF00000000ULL) == 0xFFFFFFF000000000ULL &&
            (val & 0xFFF) == 0) {
            uint64_t prev = kread64_fn(addr - 8);
            if (prev >= 0x800000000ULL && prev <= 0x900000000ULL && (prev & 0xFFFFF) == 0) {
                dprintf(ofd, "FOUND(rev): addr=0x%llx gPhysBase=0x%llx gVirtBase=0x%llx\n",
                        (unsigned long long)(addr-8),
                        (unsigned long long)prev,
                        (unsigned long long)val);
                *phys_base = prev;
                *virt_base = val;
                return 0;
            }
        }
    }

    return -1;
}

__attribute__((constructor))
void oc_gpu_main(void) {
    ofd = open("/var/jb/oc_result.txt", O_WRONLY|O_CREAT|O_TRUNC, 0644);
    if (ofd < 0) return;

    dprintf(ofd, "=== GPU OVERCLOCK (pid=%d) ===\n", getpid());

    // Load libjailbreak for kread64/kwrite64
    void *jb = dlopen("/var/jb/basebin/libjailbreak.dylib", RTLD_NOW);
    if (!jb) {
        dprintf(ofd, "FAIL: no libjailbreak: %s\n", dlerror());
        close(ofd);
        return;
    }

    kread64_fn = dlsym(jb, "kread64");
    kwrite64_fn = dlsym(jb, "kwrite64");
    kwrite32_fn = dlsym(jb, "kwrite32");

    // Also get physread/physwrite
    uint64_t (*physread64)(uint64_t) = dlsym(jb, "physread64");
    void (*physwrite64)(uint64_t, uint64_t) = dlsym(jb, "physwrite64");
    void (*physwrite32)(uint64_t, uint32_t) = dlsym(jb, "physwrite32");

    dprintf(ofd, "kread64=%p kwrite64=%p kwrite32=%p\n", kread64_fn, kwrite64_fn, kwrite32_fn);
    dprintf(ofd, "physread64=%p physwrite64=%p physwrite32=%p\n", physread64, physwrite64, physwrite32);

    // Verify kread64 works
    uint64_t magic = kread64_fn(KBASE);
    dprintf(ofd, "kbase_magic=0x%llx\n", (unsigned long long)magic);
    if (magic != 0x100000cfeedfacfULL) {
        dprintf(ofd, "FAIL: kread64 not working (expected 0x100000cfeedfacf)\n");
        close(ofd);
        return;
    }
    dprintf(ofd, "kread64 VERIFIED!\n");

    // Test kwrite64 - read a value, write it back (safe NOP write)
    uint64_t test_addr = KERNPROC;
    uint64_t test_val = kread64_fn(test_addr);
    dprintf(ofd, "kernproc=0x%llx\n", (unsigned long long)test_val);

    // Find gPhysBase and gVirtBase
    uint64_t gPhysBase = 0, gVirtBase = 0;
    int rc = find_phys_virt_base(&gPhysBase, &gVirtBase);
    if (rc != 0) {
        dprintf(ofd, "FAIL: could not find gPhysBase/gVirtBase\n");

        // Try physread64 directly for PMGR registers
        // Even if 0 was returned before, let's try with specific PMGR offsets
        // PMGR clock regs for GPU (SGX) are typically at PMGR+0x50000 area
        dprintf(ofd, "Trying physread64 for PMGR offsets...\n");
        if (physread64) {
            // S8000 PMGR GPU clock register is typically at:
            // PMGR_BASE + PS_GFX offset
            uint64_t pmgr_phys = 0x20E000000ULL;
            for (int off = 0; off < 0x100; off += 4) {
                uint64_t v = physread64(pmgr_phys + off);
                if (v != 0) {
                    dprintf(ofd, "pmgr+0x%x = 0x%llx\n", off, (unsigned long long)v);
                }
            }
            // Also check the GPU PS register area (around 0x50000-0x58000)
            for (uint64_t off = 0x50000; off < 0x58000; off += 0x1000) {
                uint64_t v = physread64(pmgr_phys + off);
                dprintf(ofd, "pmgr+0x%llx = 0x%llx\n", (unsigned long long)off, (unsigned long long)v);
            }
            // Memory clock area at 0x68000
            uint64_t v = physread64(pmgr_phys + 0x68000);
            dprintf(ofd, "pmgr+0x68000 = 0x%llx\n", (unsigned long long)v);
        }

        close(ofd);
        return;
    }

    dprintf(ofd, "gPhysBase=0x%llx gVirtBase=0x%llx\n",
            (unsigned long long)gPhysBase, (unsigned long long)gVirtBase);

    // Convert PMGR physical address to virtual
    // virt = phys - gPhysBase + gVirtBase
    uint64_t pmgr_phys = 0x20E000000ULL;
    uint64_t pmgr_virt = pmgr_phys - gPhysBase + gVirtBase;
    dprintf(ofd, "PMGR phys=0x%llx virt=0x%llx\n",
            (unsigned long long)pmgr_phys, (unsigned long long)pmgr_virt);

    // Read some PMGR registers to verify mapping
    dprintf(ofd, "\n--- PMGR REGISTER DUMP ---\n");
    for (int off = 0; off < 0x20; off += 4) {
        // kread64 reads 8 bytes, but PMGR regs are 32-bit
        uint64_t v = kread64_fn(pmgr_virt + off);
        dprintf(ofd, "PMGR+0x%02x = 0x%llx\n", off, (unsigned long long)v);
    }

    // Read GPU (SGX) power state register
    // On S8000, SGX PS register is in the PMGR PS block
    // Look for it in the typical PS range (0x50000-0x58000)
    dprintf(ofd, "\n--- GPU PS REGISTERS ---\n");
    for (uint64_t off = 0x50000; off < 0x58100; off += 0x8) {
        uint64_t v = kread64_fn(pmgr_virt + off);
        if (v != 0) {
            dprintf(ofd, "PMGR+0x%05llx = 0x%llx\n", (unsigned long long)off, (unsigned long long)v);
        }
    }

    // Memory clock register at PMGR+0x68000
    dprintf(ofd, "\n--- MEMORY CLK ---\n");
    for (uint64_t off = 0x68000; off < 0x68020; off += 8) {
        uint64_t v = kread64_fn(pmgr_virt + off);
        dprintf(ofd, "PMGR+0x%05llx = 0x%llx\n", (unsigned long long)off, (unsigned long long)v);
    }

    // SGX registers (GPU MMIO) at 0x201000000 (phys)
    uint64_t sgx_phys = 0x201000000ULL;
    uint64_t sgx_virt = sgx_phys - gPhysBase + gVirtBase;
    dprintf(ofd, "\n--- SGX GPU REGS (0x201000000) ---\n");
    dprintf(ofd, "sgx_virt=0x%llx\n", (unsigned long long)sgx_virt);
    // Read GPU ID and status registers
    for (int off = 0; off < 0x40; off += 8) {
        uint64_t v = kread64_fn(sgx_virt + off);
        if (v != 0) {
            dprintf(ofd, "SGX+0x%02x = 0x%llx\n", off, (unsigned long long)v);
        }
    }

    dprintf(ofd, "\n=== DONE ===\n");
    close(ofd);
}
CEOF

clang -shared -o /tmp/oc_gpu.dylib /tmp/oc_gpu.c -arch arm64 \
  -Wno-deprecated-declarations -O2 2>&1
echo "compile=$?"

cat > /tmp/ent.plist << 'ENTEOF'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>platform-application</key>
    <true/>
    <key>com.apple.private.security.container-required</key>
    <false/>
    <key>get-task-allow</key>
    <true/>
</dict>
</plist>
ENTEOF

ldid -S/tmp/ent.plist /tmp/oc_gpu.dylib 2>&1
echo "sign=$?"
cp /tmp/oc_gpu.dylib /var/jb/oc_gpu.dylib
rm -f /var/jb/oc_result.txt

sec "RUNNING OVERCLOCK RECON"
DYLD_INSERT_LIBRARIES=/var/jb/oc_gpu.dylib /var/jb/usr/bin/dimentio 2>&1 | head -5
echo "exit=$?"

sec "RESULTS"
cat /var/jb/oc_result.txt 2>/dev/null || echo "(no result)"

sec "DONE59"
