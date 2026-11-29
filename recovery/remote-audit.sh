export PATH=/var/jb/usr/bin:/var/jb/usr/sbin:/var/jb/bin:/var/jb/sbin:/usr/bin:/usr/sbin:/bin:/sbin:$PATH
set +e
sec() { echo; echo "######## $* ########"; }

sec "PHYSBASE SEARCH V2"
cat > /tmp/scan2.c << 'SRC'
#include <stdio.h>
#include <stdint.h>
#include <string.h>
#include <unistd.h>
#include <dlfcn.h>

typedef int (*kbase_fn)(uint64_t *);
typedef int (*kread_fn)(uint64_t, void *, size_t);

int main() {
    if (getuid()) return 1;
    void *h = dlopen("/var/jb/usr/lib/libkrw-dopamine.dylib", RTLD_LAZY);
    if (!h) h = dlopen("/var/jb/usr/lib/libkrw.0.dylib", RTLD_LAZY);
    if (!h) return 1;
    kbase_fn kb = (kbase_fn)dlsym(h, "kbase");
    kread_fn kr = (kread_fn)dlsym(h, "kread");
    if (!kr) kr = (kread_fn)dlsym(h, "kreadbuf");
    if (!kb || !kr) return 1;

    uint64_t base; kb(&base);
    printf("kbase=0x%llX\n", (unsigned long long)base);

    /* __DATA at kbase+0x7DC000, size 0xA8000 */
    uint64_t data_start = base + 0x7DC000;
    uint64_t data_end = data_start + 0xA8000;

    printf("Scanning __DATA 0x%llX - 0x%llX\n",
        (unsigned long long)data_start, (unsigned long long)data_end);

    /* Dump ALL page-aligned pairs in __DATA where both could be addresses */
    printf("\nAll page-aligned candidate pairs:\n");
    int count = 0;
    for (uint64_t a = data_start; a < data_end - 16; a += 8) {
        uint64_t v1, v2;
        if (kr(a, &v1, 8)) continue;
        if (kr(a+8, &v2, 8)) continue;

        /* Broaden: physbase could be 0x8xxxxxxxx or 0x1xxxxxxxxx (depending on SoC)
         * virtbase is 0xFFFFFFFxxxxxxxxx
         * Both page-aligned */
        int v1_phys = (v1 >= 0x800000000ULL && v1 < 0x900000000ULL && !(v1 & 0xFFF));
        int v1_virt = (v1 >= 0xFFFFFFF000000000ULL && !(v1 & 0xFFF));
        int v2_phys = (v2 >= 0x800000000ULL && v2 < 0x900000000ULL && !(v2 & 0xFFF));
        int v2_virt = (v2 >= 0xFFFFFFF000000000ULL && !(v2 & 0xFFF));

        if (v1_phys && v2_virt) {
            printf("  [+0x%llX] phys=0x%llX virt=0x%llX\n",
                (unsigned long long)(a - base), (unsigned long long)v1, (unsigned long long)v2);
            count++;
        }
        if (v2_phys && v1_virt) {
            printf("  [+0x%llX] virt=0x%llX phys=0x%llX\n",
                (unsigned long long)(a - base), (unsigned long long)v1, (unsigned long long)v2);
            count++;
        }
    }
    printf("Found %d candidate pairs\n", count);

    /* Also dump a sample of values in __DATA to understand the data */
    printf("\nSample values from __DATA (first 256 bytes):\n");
    for (uint64_t a = data_start; a < data_start + 256; a += 8) {
        uint64_t v;
        if (kr(a, &v, 8) == 0) {
            printf("  +0x%llX: 0x%016llX\n",
                (unsigned long long)(a - base), (unsigned long long)v);
        }
    }

    /* Try PRELINK_DATA too */
    uint64_t pdata_start = base + 0x99C000; /* 0x1ACF8000 - 0x1A35C000 */
    uint64_t pdata_end = pdata_start + 0x140000;
    printf("\nScanning PRELINK_DATA 0x%llX - 0x%llX...\n",
        (unsigned long long)pdata_start, (unsigned long long)pdata_end);
    count = 0;
    for (uint64_t a = pdata_start; a < pdata_end - 16; a += 8) {
        uint64_t v1, v2;
        if (kr(a, &v1, 8)) continue;
        if (kr(a+8, &v2, 8)) continue;
        int v1_phys = (v1 >= 0x800000000ULL && v1 < 0x900000000ULL && !(v1 & 0xFFF));
        int v1_virt = (v1 >= 0xFFFFFFF000000000ULL && !(v1 & 0xFFF));
        int v2_phys = (v2 >= 0x800000000ULL && v2 < 0x900000000ULL && !(v2 & 0xFFF));
        int v2_virt = (v2 >= 0xFFFFFFF000000000ULL && !(v2 & 0xFFF));
        if ((v1_phys && v2_virt) || (v2_phys && v1_virt)) {
            printf("  [+0x%llX] 0x%llX 0x%llX\n",
                (unsigned long long)(a - base), (unsigned long long)v1, (unsigned long long)v2);
            count++;
            if (count > 20) { printf("  (truncated)\n"); break; }
        }
    }
    printf("Found %d pairs in PRELINK_DATA\n", count);

    /* Alternative approach: use kernproc (known from dimentio: 0xFFFFFFF01A486978)
     * to find proc0, then find the kernel_map, then find PMGR mappings */
    printf("\nDirect PMGR MMIO test:\n");
    printf("Trying direct kread at typical PMGR kv addresses...\n");

    /* On iOS, MMIO is typically mapped at high virtual addresses.
     * With KTRR/AMCC, the IO space mapping starts at gVirtBase + (phys_offset).
     * On A9: IO base = 0x200000000, DRAM base = 0x800000000.
     * If gPhysBase=0x800000000, then IO phys 0x20E000000 would be at:
     *   gVirtBase + (0x20E000000 - 0x800000000) = gVirtBase - 0x5F2000000
     * But this won't work because IO is below DRAM, so phys2kv doesn't apply to IO.
     *
     * The kernel maps IO space with ml_io_map(). These mappings use a different
     * virtual address range. Need to find them from IOKit registry.
     */

    return 0;
}
SRC
clang -O2 -o /tmp/scan2 /tmp/scan2.c 2>&1 && echo "compile OK"
ldid -S/tmp/ent.plist /tmp/scan2 2>&1
timeout 60 /tmp/scan2 2>&1
echo "exit: $?"

sec "DONE10"
