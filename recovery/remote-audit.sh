export PATH=/var/jb/usr/bin:/var/jb/usr/sbin:/var/jb/bin:/var/jb/sbin:/usr/bin:/usr/sbin:/bin:/sbin:$PATH
set +e
sec() { echo; echo "######## $* ########"; }

sec "DEPLOY63: find gPhysBase + IO mapping via kread64"

cat > /tmp/oc63.c << 'CEOF'
#include <stdio.h>
#include <mach/mach.h>
#include <stdint.h>
#include <unistd.h>
#include <fcntl.h>
#include <dlfcn.h>
#include <stdlib.h>
#include <string.h>

static int g_fd = -1;
static uint64_t (*g_kr64)(uint64_t) = NULL;
static void (*g_kw64)(uint64_t, uint64_t) = NULL;

static void oc_atexit(void) {
    g_fd = open("/var/jb/oc_result.txt", O_WRONLY|O_CREAT|O_TRUNC, 0644);
    if (g_fd < 0) return;

    void *jb = dlopen("/var/jb/basebin/libjailbreak.dylib", RTLD_NOW);
    if (!jb) { dprintf(g_fd, "no jb\n"); close(g_fd); return; }
    g_kr64 = dlsym(jb, "kread64");
    g_kw64 = dlsym(jb, "kwrite64");
    if (!g_kr64) { dprintf(g_fd, "no kr64\n"); close(g_fd); return; }

    uint64_t v = g_kr64(0xFFFFFFF01A35C000ULL);
    dprintf(g_fd, "kread64(kbase)=0x%llx %s\n", (unsigned long long)v,
            v == 0x100000cfeedfacfULL ? "OK" : "BAD");
    if (v != 0x100000cfeedfacfULL) { close(g_fd); return; }

    // Parse Mach-O to find __DATA segment
    uint64_t kbase = 0xFFFFFFF01A35C000ULL;
    uint32_t ncmds = g_kr64(kbase + 16) & 0xFFFFFFFF;
    dprintf(g_fd, "ncmds=%d\n", ncmds);

    uint64_t offset = 32;
    uint64_t data_va = 0, data_sz = 0;
    for (uint32_t i = 0; i < ncmds && i < 60; i++) {
        uint64_t hdr = g_kr64(kbase + offset);
        uint32_t cmd = hdr & 0xFFFFFFFF;
        uint32_t cmdsize = (hdr >> 32) & 0xFFFFFFFF;
        if (cmdsize == 0 || cmdsize > 0x10000) break;

        if (cmd == 0x19) { // LC_SEGMENT_64
            // Read segname (16 bytes at offset+8)
            uint64_t w1 = g_kr64(kbase + offset + 8);
            uint64_t w2 = g_kr64(kbase + offset + 16);
            char segname[17];
            memcpy(segname, &w1, 8);
            memcpy(segname+8, &w2, 8);
            segname[16] = 0;

            uint64_t vmaddr = g_kr64(kbase + offset + 24);
            uint64_t vmsize = g_kr64(kbase + offset + 32);
            dprintf(g_fd, "seg %-16s va=0x%llx sz=0x%llx\n", segname,
                    (unsigned long long)vmaddr, (unsigned long long)vmsize);
            if (strcmp(segname, "__DATA") == 0) {
                data_va = vmaddr; data_sz = vmsize;
            }
        }
        offset += cmdsize;
    }

    if (!data_va) { dprintf(g_fd, "no __DATA\n"); close(g_fd); return; }

    // Scan __DATA for gPhysBase/gVirtBase
    // gPhysBase: physical DRAM base ~0x800000000, page-aligned
    // gVirtBase: kernel virtual addr starting with 0xFFFFFFF0, page-aligned
    // They are stored consecutively as a pair
    dprintf(g_fd, "\nScanning __DATA (0x%llx, %lld KB)...\n",
            (unsigned long long)data_va, (unsigned long long)data_sz/1024);

    uint64_t gPhysBase = 0, gVirtBase = 0;
    uint64_t found_at = 0;

    for (uint64_t a = data_va; a < data_va + data_sz; a += 8) {
        uint64_t val = g_kr64(a);
        // Look for DRAM physical base (0x800000000-0x900000000, page-aligned)
        if (val >= 0x800000000ULL && val <= 0x900000000ULL && (val & 0x3FFF) == 0) {
            uint64_t nval = g_kr64(a + 8);
            // Next value should be kernel virtual address, page-aligned
            if ((nval >> 36) == (0xFFFFFFF0ULL >> 4) && (nval & 0x3FFF) == 0) {
                gPhysBase = val;
                gVirtBase = nval;
                found_at = a;
                dprintf(g_fd, "CANDIDATE gPhysBase=0x%llx gVirtBase=0x%llx at 0x%llx\n",
                        (unsigned long long)val, (unsigned long long)nval,
                        (unsigned long long)a);
                // Try using it: read kbase through the mapping
                // kbase_phys = kbase - gVirtBase + gPhysBase
                // But that's not useful for verification. Instead check if
                // the offset makes sense for this SoC
                int64_t delta = (int64_t)(nval - val);
                dprintf(g_fd, "  delta=0x%llx\n", (unsigned long long)delta);

                // For A9: DRAM starts at 0x800000000, kernel text at ~0xFFFFFFF007004000
                // so delta ~ 0xFFFFFEF007004000 (wraps)
                // Try computing IO virtual address
                // arm-io phys base = 0x200000000
                // PMGR phys = 0x20E000000
                // If IO is mapped with same delta:
                uint64_t pmgr_try = 0x20E000000ULL + delta;
                dprintf(g_fd, "  PMGR_try=0x%llx\n", (unsigned long long)pmgr_try);

                // Try reading it
                uint64_t pmgr_val = g_kr64(pmgr_try);
                dprintf(g_fd, "  kread64(PMGR_try)=0x%llx\n", (unsigned long long)pmgr_val);

                // Even if the linear mapping doesn't cover IO, let's note it
                // Also look at address right before this pair - might be gIOBase
                uint64_t prev = g_kr64(a - 8);
                uint64_t prev2 = g_kr64(a - 16);
                dprintf(g_fd, "  prev[-8]=0x%llx prev[-16]=0x%llx\n",
                        (unsigned long long)prev, (unsigned long long)prev2);

                // Break on first good match
                break;
            }
        }
    }

    if (!gPhysBase) {
        dprintf(g_fd, "gPhysBase not found\n");
        close(g_fd);
        return;
    }

    // Also search for 0x200000000 (arm-io base) stored near a kernel VA
    dprintf(g_fd, "\nSearching for arm-io base (0x200000000) in __DATA...\n");
    int io_found = 0;
    for (uint64_t a = data_va; a < data_va + data_sz && io_found < 5; a += 8) {
        uint64_t val = g_kr64(a);
        if (val == 0x200000000ULL) {
            // Check neighbors for kernel virtual addresses
            uint64_t p1 = g_kr64(a - 8);
            uint64_t n1 = g_kr64(a + 8);
            uint64_t n2 = g_kr64(a + 16);
            dprintf(g_fd, "  0x200000000 at 0x%llx: prev=0x%llx next=0x%llx next2=0x%llx\n",
                    (unsigned long long)a, (unsigned long long)p1,
                    (unsigned long long)n1, (unsigned long long)n2);
            io_found++;
        }
        // Also look for 0x20E000000 (PMGR phys)
        if (val == 0x20E000000ULL) {
            uint64_t n1 = g_kr64(a + 8);
            dprintf(g_fd, "  0x20E000000 at 0x%llx: next=0x%llx\n",
                    (unsigned long long)a, (unsigned long long)n1);
            io_found++;
        }
    }

    // Try brute-force: look for PMGR registers at various virtual addresses
    // PMGR registers are non-zero when active. Try offsets around common patterns.
    dprintf(g_fd, "\nBrute-force PMGR virtual address search...\n");
    // The io mapping might use a different offset. Try a few likely bases:
    // In some kernels, IO is mapped at gVirtBase - 0x600000000 for A9
    // or at a completely separate VA range

    uint64_t io_bases[] = {
        gVirtBase - (gPhysBase - 0x200000000ULL),  // linear extension below DRAM
        0xFFFFFFF000000000ULL + 0x200000000ULL,     // fixed offset from VA base
        gVirtBase - 0x800000000ULL + 0x200000000ULL, // another linear calc
    };

    for (int b = 0; b < 3; b++) {
        uint64_t io_base = io_bases[b];
        uint64_t pmgr_va = io_base + 0x0E000000ULL;

        // Read first few PMGR registers - look for non-zero
        uint64_t r0 = g_kr64(pmgr_va);
        uint64_t r1 = g_kr64(pmgr_va + 0x1000);
        uint64_t r2 = g_kr64(pmgr_va + 0x10000);
        dprintf(g_fd, "try io_base=0x%llx => PMGR@0x%llx: [0]=0x%llx [0x1000]=0x%llx [0x10000]=0x%llx\n",
                (unsigned long long)io_base, (unsigned long long)pmgr_va,
                (unsigned long long)r0, (unsigned long long)r1, (unsigned long long)r2);
    }

    // Also try reading AppleARMPE/arm-io device node from device tree in memory
    // The in-kernel DT has the reg property with physical addresses
    // But the driver's IOMemoryMap virtual address is what we need

    // Last resort: scan for a pointer that equals gPhysBase - 0x600000000 (io phys base)
    // near another pointer that is a kernel VA (the io virt base)
    dprintf(g_fd, "\nSearching for IO mapping base pair...\n");
    int io_pair_found = 0;
    for (uint64_t a = data_va; a < data_va + data_sz && io_pair_found < 3; a += 8) {
        uint64_t val = g_kr64(a);
        // IO physical addresses: 0x200000000 - 0x300000000
        if (val >= 0x200000000ULL && val < 0x300000000ULL && (val & 0xFFF) == 0) {
            uint64_t nval = g_kr64(a + 8);
            // Next should be kernel VA
            if ((nval >> 32) >= 0xFFFFFFF0ULL && (nval & 0xFFF) == 0 && nval != gVirtBase) {
                dprintf(g_fd, "IO pair: phys=0x%llx virt=0x%llx at 0x%llx\n",
                        (unsigned long long)val, (unsigned long long)nval,
                        (unsigned long long)a);
                // Try computing PMGR VA from this
                uint64_t pmgr_test = 0x20E000000ULL - val + nval;
                uint64_t pmgr_r = g_kr64(pmgr_test);
                uint64_t pmgr_r2 = g_kr64(pmgr_test + 0x10000);
                dprintf(g_fd, "  PMGR@0x%llx: [0]=0x%llx [0x10000]=0x%llx\n",
                        (unsigned long long)pmgr_test,
                        (unsigned long long)pmgr_r, (unsigned long long)pmgr_r2);
                io_pair_found++;
            }
        }
    }

    dprintf(g_fd, "\n=== DONE ===\n");
    close(g_fd);
}

__attribute__((constructor))
void oc_start(void) {
    atexit(oc_atexit);
}
CEOF

clang -shared -o /tmp/oc63.dylib /tmp/oc63.c -arch arm64 \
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
    <key>task_for_pid-allow</key>
    <true/>
    <key>com.apple.system-task-ports</key>
    <true/>
</dict>
</plist>
ENTEOF

ldid -S/tmp/ent.plist /tmp/oc63.dylib 2>&1
echo "sign=$?"
cp /tmp/oc63.dylib /var/jb/oc63.dylib
rm -f /var/jb/oc_result.txt

sec "RUNNING"
DYLD_INSERT_LIBRARIES=/var/jb/oc63.dylib /var/jb/usr/bin/dimentio 2>&1
echo "exit=$?"

sec "RESULTS"
cat /var/jb/oc_result.txt 2>/dev/null || echo "(no result)"

sec "DONE63"
