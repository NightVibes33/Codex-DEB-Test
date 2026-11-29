export PATH=/var/jb/usr/bin:/var/jb/usr/sbin:/var/jb/bin:/var/jb/sbin:/usr/bin:/usr/sbin:/bin:/sbin:$PATH
set +e
sec() { echo; echo "######## $* ########"; }

sec "KRW SCAN"
cd /tmp
cat > kscan.c << 'CEOF'
#include <stdio.h>
#include <stdint.h>
#include <string.h>
#include <stdlib.h>
#include <dlfcn.h>
#include <unistd.h>

typedef struct {
    uint64_t (*kbase)(void);
    int (*kread)(uint64_t from, void *to, size_t len);
    int (*kwrite)(const void *from, uint64_t to, size_t len);
    void *reserved[4];
} krw_plugin_t;

int main(void) {
    // Known from dimentio
    const uint64_t KBASE = 0xFFFFFFF01A35C000ULL;

    void *h = dlopen("/var/jb/usr/lib/libkrw/libkrw-dopamine.dylib", RTLD_NOW);
    if (!h) { printf("dlopen: %s\n", dlerror()); return 1; }

    void (*init_fn)(krw_plugin_t *) = dlsym(h, "krw_initializer");
    if (!init_fn) { printf("no init\n"); return 1; }

    krw_plugin_t p = {0};
    init_fn(&p);
    printf("kread=%p kwrite=%p\n", p.kread, p.kwrite);
    fflush(stdout);

    if (!p.kread) { printf("no kread\n"); return 1; }

    // Verify kbase by reading Mach-O magic
    uint32_t magic = 0;
    int ret = p.kread(KBASE, &magic, 4);
    printf("kread(KBASE) ret=%d magic=0x%X (expect 0xFEEDFACF)\n", ret, magic);
    fflush(stdout);

    if (magic != 0xFEEDFACF) {
        printf("Wrong magic - kread broken or wrong kbase\n");
        return 1;
    }

    // __DATA segment: kbase + 0x7DC000, size 0xA8000
    uint64_t data_base = KBASE + 0x7DC000;
    uint8_t page[4096];

    // 1. Find PMGR phys refs
    printf("\n=== Scan __DATA for PMGR 0x20E000000 ===\n");
    int pmgr_found = 0;
    for (uint64_t off = 0; off < 0xA8000; off += 4096) {
        if (p.kread(data_base + off, page, 4096) != 0) continue;
        for (int j = 0; j <= 4096 - 8; j += 8) {
            uint64_t val;
            memcpy(&val, page + j, 8);
            if (val == 0x20E000000ULL) {
                uint64_t addr = data_base + off + j;
                printf("PMGR at 0x%llX\n", (unsigned long long)addr);
                uint64_t ctx[8];
                p.kread(addr - 32, ctx, 64);
                for (int k = 0; k < 8; k++)
                    printf("  [%+d] 0x%llX%s\n", (k-4)*8,
                        (unsigned long long)ctx[k], k==4?" <--":"");
                pmgr_found++;
                fflush(stdout);
            }
        }
    }

    // 2. Find IO virtual addresses (kernel IO mappings live in 0xFFFFFFF03x range)
    printf("\n=== Scan __DATA for IO VAs ===\n");
    int io_found = 0;
    for (uint64_t off = 0; off < 0xA8000; off += 4096) {
        if (p.kread(data_base + off, page, 4096) != 0) continue;
        for (int j = 0; j <= 4096 - 8; j += 8) {
            uint64_t val;
            memcpy(&val, page + j, 8);
            if (val >= 0xFFFFFFF030000000ULL && val < 0xFFFFFFF040000000ULL) {
                printf("  0x%llX -> 0x%llX\n",
                    (unsigned long long)(data_base + off + j), (unsigned long long)val);
                io_found++;
            }
        }
    }

    // 3. Also scan PRELINK_DATA
    printf("\n=== Scan PRELINK_DATA for PMGR 0x20E000000 ===\n");
    uint64_t pld = 0xFFFFFFF01ACF8000ULL;
    for (uint64_t off = 0; off < 0x140000; off += 4096) {
        if (p.kread(pld + off, page, 4096) != 0) continue;
        for (int j = 0; j <= 4096 - 8; j += 8) {
            uint64_t val;
            memcpy(&val, page + j, 8);
            if (val == 0x20E000000ULL) {
                uint64_t addr = pld + off + j;
                printf("PMGR at 0x%llX\n", (unsigned long long)addr);
                uint64_t ctx[8];
                p.kread(addr - 32, ctx, 64);
                for (int k = 0; k < 8; k++)
                    printf("  [%+d] 0x%llX%s\n", (k-4)*8,
                        (unsigned long long)ctx[k], k==4?" <--":"");
                pmgr_found++;
                fflush(stdout);
            }
        }
    }

    // 4. Scan PRELINK_DATA for IO VAs
    printf("\n=== PRELINK_DATA IO VAs ===\n");
    for (uint64_t off = 0; off < 0x140000; off += 4096) {
        if (p.kread(pld + off, page, 4096) != 0) continue;
        for (int j = 0; j <= 4096 - 8; j += 8) {
            uint64_t val;
            memcpy(&val, page + j, 8);
            if (val >= 0xFFFFFFF030000000ULL && val < 0xFFFFFFF040000000ULL) {
                printf("  0x%llX -> 0x%llX\n",
                    (unsigned long long)(pld + off + j), (unsigned long long)val);
                io_found++;
            }
        }
    }

    printf("\nTotal: PMGR refs=%d, IO VAs=%d\n", pmgr_found, io_found);
    printf("kwrite=%s\n", p.kwrite ? "YES" : "NO");

    // 5. If we found PMGR phys ref paired with an IO VA, that's the mapping
    // Also try reading gPhysBase/gVirtBase
    uint64_t pair[2] = {0};
    if (p.kread(KBASE + 0x7E40D8, pair, 16) == 0) {
        printf("\ngPhysBase=0x%llX gVirtBase=0x%llX\n",
            (unsigned long long)pair[0], (unsigned long long)pair[1]);
    }

    printf("\nDONE\n");
    return 0;
}
CEOF

clang -o /tmp/kscan /tmp/kscan.c -arch arm64 2>&1
echo "rc=$?"
cat > /tmp/ent.plist << 'EEOF'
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
EEOF
ldid -S/tmp/ent.plist /tmp/kscan 2>&1
echo "run:"
timeout 45 /tmp/kscan 2>&1
echo "exit: $?"

sec "DONE24"
