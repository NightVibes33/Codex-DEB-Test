export PATH=/var/jb/usr/bin:/var/jb/usr/sbin:/var/jb/bin:/var/jb/sbin:/usr/bin:/usr/sbin:/bin:/sbin:$PATH
set +e
sec() { echo; echo "######## $* ########"; }

sec "COMPILE OVERCLOCK TOOL"
# Write overclock.c to /tmp
cat > /tmp/overclock.c << 'OVERCLOCK_SRC'
/*
 * overclock.c - GPU/Memory Overclock Tool for iPhone 6s (A9 S8000)
 * Uses libkrw (dlopen) for kernel R/W on PMGR registers.
 * Based on OrchardLinux A9 GPU overclock research.
 */
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <stdint.h>
#include <unistd.h>
#include <dlfcn.h>

typedef int (*kbase_fn)(uint64_t *addr);
typedef int (*kread_fn)(uint64_t from, void *to, size_t len);
typedef int (*kwrite_fn)(void *from, uint64_t to, size_t len);

static kbase_fn p_kbase = NULL;
static kread_fn p_kread = NULL;
static kwrite_fn p_kwrite = NULL;

static int load_libkrw(void) {
    void *h = dlopen("/var/jb/usr/lib/libkrw-dopamine.dylib", RTLD_LAZY);
    if (!h) h = dlopen("/var/jb/usr/lib/libkrw.0.dylib", RTLD_LAZY);
    if (!h) { fprintf(stderr, "dlopen libkrw: %s\n", dlerror()); return -1; }
    p_kbase = (kbase_fn)dlsym(h, "kbase");
    p_kread = (kread_fn)dlsym(h, "kread");
    p_kwrite = (kwrite_fn)dlsym(h, "kwrite");
    if (!p_kread) p_kread = (kread_fn)dlsym(h, "kreadbuf");
    if (!p_kwrite) p_kwrite = (kwrite_fn)dlsym(h, "kwritebuf");
    printf("symbols: kbase=%p kread=%p kwrite=%p\n", (void*)p_kbase, (void*)p_kread, (void*)p_kwrite);
    if (!p_kbase || !p_kread || !p_kwrite) { fprintf(stderr, "missing symbols\n"); return -1; }
    return 0;
}

static int kread32(uint64_t a, uint32_t *v) { return p_kread(a, v, 4); }
static int kwrite32(uint64_t a, uint32_t v) { return p_kwrite(&v, a, 4); }

static uint64_t g_kbase = 0, g_physbase = 0, g_virtbase = 0;

static uint64_t p2kv(uint64_t p) {
    if (!g_physbase || !g_virtbase) return 0;
    return p - g_physbase + g_virtbase;
}

static int find_bases(void) {
    int r;
    r = p_kbase(&g_kbase);
    if (r) { fprintf(stderr, "kbase() failed: %d\n", r); return r; }
    printf("kbase: 0x%llX\n", (unsigned long long)g_kbase);

    /* Scan kernel DATA for gPhysBase/gVirtBase pair */
    uint8_t buf[4096];
    for (uint64_t off = 0x600000; off < 0xC00000; off += sizeof(buf)) {
        r = p_kread(g_kbase + off, buf, sizeof(buf));
        if (r) continue;
        for (size_t i = 0; i < sizeof(buf) - 16; i += 8) {
            uint64_t v1 = *(uint64_t*)(buf+i), v2 = *(uint64_t*)(buf+i+8);
            if ((v1 & 0xFFFFFFF000000000ULL) == 0x800000000ULL &&
                (v2 & 0xFFFFFFF000000000ULL) == 0xFFFFFFF000000000ULL &&
                !(v1 & 0xFFF) && !(v2 & 0xFFF)) {
                g_physbase = v1; g_virtbase = v2;
                printf("gPhysBase=0x%llX gVirtBase=0x%llX (kbase+0x%llX)\n",
                    (unsigned long long)v1, (unsigned long long)v2, (unsigned long long)off+i);
                return 0;
            }
            if ((v2 & 0xFFFFFFF000000000ULL) == 0x800000000ULL &&
                (v1 & 0xFFFFFFF000000000ULL) == 0xFFFFFFF000000000ULL &&
                !(v1 & 0xFFF) && !(v2 & 0xFFF)) {
                g_physbase = v2; g_virtbase = v1;
                printf("gPhysBase=0x%llX gVirtBase=0x%llX (kbase+0x%llX)\n",
                    (unsigned long long)v2, (unsigned long long)v1, (unsigned long long)off+i);
                return 0;
            }
        }
    }
    fprintf(stderr, "gPhysBase/gVirtBase not found\n");
    return -1;
}

#define PMGR_PHYS 0x20E000000ULL
#define MEMCLK_OFF 0x68000

int main(int argc, char **argv) {
    if (getuid() != 0) { fprintf(stderr, "need root\n"); return 1; }
    printf("overclock v0.1 - iPhone 6s A9\n");

    if (load_libkrw()) return 1;
    printf("libkrw OK\n");

    if (find_bases()) return 1;

    uint64_t pmgr = p2kv(PMGR_PHYS);
    printf("PMGR kv: 0x%llX\n", (unsigned long long)pmgr);
    if (!pmgr) { fprintf(stderr, "phys2kv failed\n"); return 1; }

    int r; uint32_t v;

    if (argc >= 2 && strcmp(argv[1], "--info") == 0) {
        printf("\n=== PMGR INFO ===\n");
        r = kread32(pmgr, &v);
        printf("PMGR[0]: 0x%08X (r=%d)\n", v, r);
        r = kread32(pmgr + MEMCLK_OFF, &v);
        printf("PMGR+0x68000 (memclk): 0x%08X (r=%d)\n", v, r);
        printf("  current memclk state: %u\n", v & 0xF);

        /* Scan for GPU-related PMGR registers */
        printf("\nPMGR scan (0x50000-0x70000):\n");
        for (uint32_t o = 0x50000; o < 0x70000; o += 0x1000) {
            r = kread32(pmgr + o, &v);
            if (r == 0 && v != 0) printf("  +0x%05X: 0x%08X\n", o, v);
        }

        /* Read CPU DVFS registers */
        printf("\n=== CPU DVFS ===\n");
        uint64_t cpu0 = p2kv(0x202050000ULL);
        if (cpu0) {
            printf("cpu0-impl kv: 0x%llX\n", (unsigned long long)cpu0);
            for (int o = 0; o <= 0x40; o += 4) {
                r = kread32(cpu0 + o, &v);
                if (r == 0) printf("  cpu0+0x%02X: 0x%08X\n", o, v);
            }
            /* DVFS command register at +0x20 */
            r = kread32(cpu0 + 0x20, &v);
            printf("  DVFS_CMD (cpu0+0x20): 0x%08X\n", v);
        }

    } else if (argc >= 2 && strcmp(argv[1], "--memclk") == 0) {
        r = kread32(pmgr + MEMCLK_OFF, &v);
        printf("memclk reg: 0x%08X (state=%u)\n", v, v & 0xF);
        if (r != 0) { fprintf(stderr, "read failed\n"); return 1; }
        if ((v & 0xF) == 13) { printf("already at state 13\n"); return 0; }

        uint32_t nv = (v & ~0xFu) | 13;
        printf("setting state 13: 0x%08X -> 0x%08X\n", v, nv);
        r = kwrite32(pmgr + MEMCLK_OFF, nv);
        if (r) { fprintf(stderr, "write failed: %d\n", r); return 1; }

        for (int i = 0; i < 100; i++) {
            r = kread32(pmgr + MEMCLK_OFF, &v);
            if (r != 0) break;
            if (v & (1u << 31)) { printf("memclk boost OK: 0x%08X\n", v); return 0; }
            usleep(1000);
        }
        printf("warning: bit31 not set after poll, val=0x%08X\n", v);

    } else if (argc >= 2 && strcmp(argv[1], "--all") == 0) {
        /* Info + memclk boost */
        printf("\n=== INFO PASS ===\n");
        r = kread32(pmgr, &v);
        printf("PMGR[0]: 0x%08X (r=%d)\n", v, r);
        r = kread32(pmgr + MEMCLK_OFF, &v);
        printf("memclk: 0x%08X (state=%u)\n", v, v & 0xF);

        /* Apply memclk boost */
        if ((v & 0xF) != 13) {
            uint32_t nv = (v & ~0xFu) | 13;
            printf("boosting memclk: 0x%08X -> 0x%08X\n", v, nv);
            r = kwrite32(pmgr + MEMCLK_OFF, nv);
            if (r) fprintf(stderr, "memclk write failed: %d\n", r);
            else {
                for (int i = 0; i < 100; i++) {
                    r = kread32(pmgr + MEMCLK_OFF, &v);
                    if (r || (v & (1u<<31))) break;
                    usleep(1000);
                }
                printf("memclk result: 0x%08X\n", v);
            }
        } else printf("memclk already boosted\n");

        /* Scan GPU area */
        printf("\nGPU PMGR scan:\n");
        for (uint32_t o = 0x50000; o < 0x70000; o += 0x1000) {
            r = kread32(pmgr + o, &v);
            if (r == 0 && v != 0) printf("  +0x%05X: 0x%08X\n", o, v);
        }
    } else {
        printf("Usage: %s [--info | --memclk | --all]\n", argv[0]);
        printf("  --info    Read PMGR/GPU/CPU register state\n");
        printf("  --memclk  Boost memory clock (state 12->13)\n");
        printf("  --all     Info + apply memory clock boost\n");
    }
    return 0;
}
OVERCLOCK_SRC

echo "Source written to /tmp/overclock.c"
wc -c /tmp/overclock.c

sec "COMPILING"
cd /tmp
clang -O2 -o overclock overclock.c 2>&1
echo "compile exit: $?"
ls -la /tmp/overclock 2>/dev/null || echo "(binary not created)"

sec "SIGNING WITH LDID"
ldid -S /tmp/overclock 2>&1
echo "ldid exit: $?"

sec "ENTITLEMENTS"
# Need platform-application + task_for_pid for kernel R/W
cat > /tmp/ent.plist << 'ENT'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>platform-application</key>
    <true/>
    <key>com.apple.private.security.container-required</key>
    <false/>
    <key>task_for_pid-allow</key>
    <true/>
    <key>com.apple.system-task-ports</key>
    <true/>
    <key>get-task-allow</key>
    <true/>
    <key>com.apple.security.exception.iokit-user-client-class</key>
    <array>
        <string>IOSurfaceRootUserClient</string>
    </array>
</dict>
</plist>
ENT
ldid -S/tmp/ent.plist /tmp/overclock 2>&1
echo "ldid+ent exit: $?"

sec "KREAD DIAGNOSTIC"
# Test if kread works at all — read 8 bytes at kbase
cat > /tmp/krwtest.c << 'KRWTEST'
#include <stdio.h>
#include <stdlib.h>
#include <stdint.h>
#include <unistd.h>
#include <dlfcn.h>
#include <errno.h>

typedef int (*kbase_fn)(uint64_t *);
typedef int (*kread_fn)(uint64_t, void *, size_t);

int main() {
    if (getuid()) { fprintf(stderr, "need root\n"); return 1; }
    void *h = dlopen("/var/jb/usr/lib/libkrw-dopamine.dylib", RTLD_LAZY);
    if (!h) h = dlopen("/var/jb/usr/lib/libkrw.0.dylib", RTLD_LAZY);
    if (!h) { fprintf(stderr, "dlopen: %s\n", dlerror()); return 1; }

    kbase_fn kb = (kbase_fn)dlsym(h, "kbase");
    kread_fn kr = (kread_fn)dlsym(h, "kread");
    if (!kr) kr = (kread_fn)dlsym(h, "kreadbuf");
    printf("kbase=%p kread=%p\n", (void*)kb, (void*)kr);
    if (!kb || !kr) return 1;

    uint64_t base;
    int r = kb(&base);
    printf("kbase()=%d base=0x%llX\n", r, (unsigned long long)base);
    if (r) return 1;

    /* Test small reads at kbase (MachO header) */
    uint32_t magic;
    r = kr(base, &magic, 4);
    printf("kread(kbase,4)=%d magic=0x%08X\n", r, magic);

    uint64_t val8;
    r = kr(base, &val8, 8);
    printf("kread(kbase,8)=%d val=0x%llX\n", r, (unsigned long long)val8);

    /* Try reading at kbase+0x600000 (DATA segment area) */
    r = kr(base + 0x600000, &val8, 8);
    printf("kread(kbase+0x600000,8)=%d val=0x%llX\n", r, (unsigned long long)val8);

    /* Try a 4096 byte read */
    uint8_t buf[4096];
    r = kr(base, buf, 4096);
    printf("kread(kbase,4096)=%d\n", r);

    r = kr(base, buf, 256);
    printf("kread(kbase,256)=%d\n", r);

    /* If 4096 fails but small reads work, we need to read in chunks */
    if (r == 0) {
        /* Scan for physbase/virtbase with small reads */
        printf("\nScanning for gPhysBase/gVirtBase (8-byte reads)...\n");
        int found = 0;
        for (uint64_t off = 0x600000; off < 0xC00000 && !found; off += 8) {
            uint64_t v1, v2;
            r = kr(base + off, &v1, 8);
            if (r) continue;
            r = kr(base + off + 8, &v2, 8);
            if (r) continue;
            if ((v1 & 0xFFFFFFF000000000ULL) == 0x800000000ULL &&
                (v2 & 0xFFFFFFF000000000ULL) == 0xFFFFFFF000000000ULL &&
                !(v1 & 0xFFF) && !(v2 & 0xFFF)) {
                printf("FOUND: physbase=0x%llX virtbase=0x%llX at +0x%llX\n",
                    (unsigned long long)v1, (unsigned long long)v2, (unsigned long long)off);
                found = 1;
            }
            if ((v2 & 0xFFFFFFF000000000ULL) == 0x800000000ULL &&
                (v1 & 0xFFFFFFF000000000ULL) == 0xFFFFFFF000000000ULL &&
                !(v1 & 0xFFF) && !(v2 & 0xFFF)) {
                printf("FOUND: physbase=0x%llX virtbase=0x%llX at +0x%llX\n",
                    (unsigned long long)v2, (unsigned long long)v1, (unsigned long long)off);
                found = 1;
            }
            /* Progress every 128KB */
            if ((off & 0x1FFFF) == 0) printf("  scan offset: 0x%llX\n", (unsigned long long)off);
        }
        if (!found) printf("not found in 0x600000-0xC00000\n");
    }
    return 0;
}
KRWTEST
clang -O2 -o /tmp/krwtest /tmp/krwtest.c 2>&1
ldid -S/tmp/ent.plist /tmp/krwtest 2>&1
echo "=== Running kread diagnostic ==="
/tmp/krwtest 2>&1
echo "krwtest exit: $?"

sec "DONE8"
