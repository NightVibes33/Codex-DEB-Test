export PATH=/var/jb/usr/bin:/var/jb/usr/sbin:/var/jb/bin:/var/jb/sbin:/usr/bin:/usr/sbin:/bin:/sbin:$PATH
set +e
sec() { echo; echo "######## $* ########"; }

sec "FIND PHYSBASE WIDE SCAN"
cat > /tmp/scanphys.c << 'SRC'
#include <stdio.h>
#include <stdint.h>
#include <unistd.h>
#include <dlfcn.h>
#include <string.h>
#include <mach-o/loader.h>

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

    uint64_t base;
    kb(&base);
    printf("kbase=0x%llX\n", (unsigned long long)base);

    /* Parse MachO header to find __DATA segment */
    struct mach_header_64 mh;
    kr(base, &mh, sizeof(mh));
    printf("ncmds=%u\n", mh.ncmds);

    uint64_t off = base + sizeof(mh);
    uint64_t data_start = 0, data_size = 0;
    uint64_t dataconst_start = 0, dataconst_size = 0;
    for (uint32_t i = 0; i < mh.ncmds; i++) {
        struct load_command lc;
        kr(off, &lc, sizeof(lc));
        if (lc.cmd == LC_SEGMENT_64) {
            struct segment_command_64 sg;
            kr(off, &sg, sizeof(sg));
            printf("seg: %.16s vmaddr=0x%llX vmsize=0x%llX\n",
                sg.segname, (unsigned long long)sg.vmaddr, (unsigned long long)sg.vmsize);
            if (strncmp(sg.segname, "__DATA", 7) == 0) {
                data_start = sg.vmaddr;
                data_size = sg.vmsize;
            }
            if (strncmp(sg.segname, "__DATA_CONST", 13) == 0) {
                dataconst_start = sg.vmaddr;
                dataconst_size = sg.vmsize;
            }
        }
        off += lc.cmdsize;
    }

    printf("\n__DATA: 0x%llX size 0x%llX\n", (unsigned long long)data_start, (unsigned long long)data_size);
    printf("__DATA_CONST: 0x%llX size 0x%llX\n", (unsigned long long)dataconst_start, (unsigned long long)dataconst_size);

    /* Scan __DATA for gPhysBase/gVirtBase */
    if (data_start && data_size) {
        printf("\nScanning __DATA for gPhysBase/gVirtBase...\n");
        uint64_t end = data_start + data_size;
        if (end - data_start > 0x2000000) end = data_start + 0x2000000; /* cap at 32MB */
        int found = 0;
        for (uint64_t a = data_start; a < end - 16 && !found; a += 8) {
            uint64_t v1, v2;
            if (kr(a, &v1, 8)) continue;
            if (kr(a+8, &v2, 8)) continue;
            /* physbase is in DRAM range 0x8xxxxxxxx, virtbase is 0xFFFFFFFxxxxxxxxx */
            if ((v1 & 0xFFFFFFF000000000ULL) == 0x800000000ULL &&
                (v2 & 0xFFFFFFF000000000ULL) == 0xFFFFFFF000000000ULL &&
                !(v1 & 0xFFF) && !(v2 & 0xFFF)) {
                printf("FOUND: physbase=0x%llX virtbase=0x%llX at 0x%llX\n",
                    (unsigned long long)v1, (unsigned long long)v2, (unsigned long long)a);
                found = 1;

                /* Test phys2kv: map PMGR and read */
                uint64_t pmgr_phys = 0x20E000000ULL;
                uint64_t pmgr_kv = pmgr_phys - v1 + v2;
                printf("PMGR phys=0x%llX kv=0x%llX\n", (unsigned long long)pmgr_phys, (unsigned long long)pmgr_kv);
                uint32_t pv;
                int r = kr(pmgr_kv, &pv, 4);
                printf("PMGR[0]: 0x%08X (r=%d)\n", pv, r);
                r = kr(pmgr_kv + 0x68000, &pv, 4);
                printf("PMGR+0x68000: 0x%08X (r=%d, state=%u)\n", pv, r, pv & 0xF);
            }
            if ((v2 & 0xFFFFFFF000000000ULL) == 0x800000000ULL &&
                (v1 & 0xFFFFFFF000000000ULL) == 0xFFFFFFF000000000ULL &&
                !(v1 & 0xFFF) && !(v2 & 0xFFF)) {
                printf("FOUND(rev): physbase=0x%llX virtbase=0x%llX at 0x%llX\n",
                    (unsigned long long)v2, (unsigned long long)v1, (unsigned long long)a);
                found = 1;

                uint64_t pmgr_phys = 0x20E000000ULL;
                uint64_t pmgr_kv = pmgr_phys - v2 + v1;
                printf("PMGR phys=0x%llX kv=0x%llX\n", (unsigned long long)pmgr_phys, (unsigned long long)pmgr_kv);
                uint32_t pv;
                int r = kr(pmgr_kv, &pv, 4);
                printf("PMGR[0]: 0x%08X (r=%d)\n", pv, r);
                r = kr(pmgr_kv + 0x68000, &pv, 4);
                printf("PMGR+0x68000: 0x%08X (r=%d, state=%u)\n", pv, r, pv & 0xF);
            }
            if ((a & 0x3FFFF) == 0) printf("  at 0x%llX\n", (unsigned long long)(a - data_start));
        }
        if (!found) printf("not found\n");
    }
    return 0;
}
SRC
clang -O2 -o /tmp/scanphys /tmp/scanphys.c 2>&1
ldid -S/tmp/ent.plist /tmp/scanphys 2>&1
echo "=== SCAN ==="
timeout 120 /tmp/scanphys 2>&1
echo "exit: $?"

sec "DONE9"
