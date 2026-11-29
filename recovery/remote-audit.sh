export PATH=/var/jb/usr/bin:/var/jb/usr/sbin:/var/jb/bin:/var/jb/sbin:/usr/bin:/usr/sbin:/bin:/sbin:$PATH
set +e
sec() { echo; echo "######## $* ########"; }

sec "DIMENTIO USAGE"
dimentio --help 2>&1 | head -20
echo "---"
dimentio 2>&1 | head -20

sec "KERNEL READ VIA C"
cd /tmp
cat > kread.c << 'CEOF'
#include <stdio.h>
#include <stdint.h>
#include <string.h>
#include <stdlib.h>
#include <dlfcn.h>

// Try loading the dopamine krw plugin directly
typedef struct {
    const char *name;
    int (*kread)(uint64_t addr, void *buf, size_t len);
    int (*kwrite)(void *buf, uint64_t addr, size_t len);
    uint64_t (*kbase)(void);
} krw_plugin_t;

int main(void) {
    // Try loading dopamine's krw plugin directly
    const char *paths[] = {
        "/var/jb/usr/lib/libkrw/libkrw-dopamine.dylib",
        "/var/jb/usr/lib/libkrw.0.dylib",
        NULL
    };

    for (int pi = 0; paths[pi]; pi++) {
        printf("Trying %s...\n", paths[pi]);
        fflush(stdout);
        void *h = dlopen(paths[pi], RTLD_NOW);
        if (!h) { printf("  dlopen: %s\n", dlerror()); continue; }

        // Look for all exported symbols
        const char *syms[] = {
            "kbase", "kread", "kwrite",
            "krw_kbase", "krw_kread", "krw_kwrite",
            "kcall", "kopen", "kclose",
            "krw_initializer",
            NULL
        };
        for (int i = 0; syms[i]; i++) {
            void *s = dlsym(h, syms[i]);
            printf("  %s = %p\n", syms[i], s);
        }
        fflush(stdout);

        // Try kbase
        uint64_t (*kbase_fn)(void) = dlsym(h, "kbase");
        if (kbase_fn) {
            printf("  Calling kbase()...\n");
            fflush(stdout);
            uint64_t kb = kbase_fn();
            printf("  kbase = 0x%llX\n", (unsigned long long)kb);
            fflush(stdout);

            if (kb != 0) {
                // Try kread
                int (*kread_fn)(uint64_t, void*, size_t) = dlsym(h, "kread");
                if (kread_fn) {
                    printf("  Calling kread(kbase, 16)...\n");
                    fflush(stdout);
                    uint8_t buf[16];
                    int ret = kread_fn(kb, buf, 16);
                    printf("  kread ret=%d, first 16 bytes: ", ret);
                    for (int j = 0; j < 16; j++) printf("%02X", buf[j]);
                    printf("\n");
                    fflush(stdout);

                    if (ret == 0) {
                        // Read gPhysBase/gVirtBase at kbase+0x7E40D8
                        uint64_t pair[2] = {0};
                        ret = kread_fn(kb + 0x7E40D8, pair, 16);
                        printf("  gPhysBase/gVirtBase read ret=%d\n", ret);
                        printf("  gPhysBase=0x%llX gVirtBase=0x%llX\n",
                            (unsigned long long)pair[0], (unsigned long long)pair[1]);
                        fflush(stdout);

                        // Scan __DATA for PMGR phys 0x20E000000
                        printf("\n  Scanning __DATA for 0x20E000000...\n");
                        int found = 0;
                        uint64_t data_base = kb + 0x7DC000; // __DATA start
                        uint8_t page[4096];
                        for (uint64_t off = 0; off < 0xA8000 && found < 10; off += 4096) {
                            ret = kread_fn(data_base + off, page, 4096);
                            if (ret != 0) continue;
                            for (int j = 0; j <= 4096 - 8; j += 8) {
                                uint64_t val;
                                memcpy(&val, page + j, 8);
                                if (val == 0x20E000000ULL) {
                                    uint64_t addr = data_base + off + j;
                                    printf("  PMGR HIT at 0x%llX\n", (unsigned long long)addr);
                                    // Read context: 8 u64 around it
                                    uint64_t ctx[8];
                                    kread_fn(addr - 32, ctx, 64);
                                    for (int k = 0; k < 8; k++)
                                        printf("    [%+d] 0x%llX%s\n", (k-4)*8,
                                            (unsigned long long)ctx[k], k==4?" <--":"");
                                    found++;
                                    fflush(stdout);
                                }
                            }
                        }
                        printf("  PMGR refs found: %d\n", found);

                        // Also scan for IO VA range (0xFFFFFFF03x)
                        printf("\n  Scanning __DATA for IO VAs (0xFFFFFFF030-040)...\n");
                        int iofound = 0;
                        for (uint64_t off = 0; off < 0xA8000 && iofound < 30; off += 4096) {
                            ret = kread_fn(data_base + off, page, 4096);
                            if (ret != 0) continue;
                            for (int j = 0; j <= 4096 - 8; j += 8) {
                                uint64_t val;
                                memcpy(&val, page + j, 8);
                                if (val >= 0xFFFFFFF030000000ULL && val < 0xFFFFFFF040000000ULL) {
                                    printf("    kaddr=0x%llX val=0x%llX\n",
                                        (unsigned long long)(data_base + off + j), (unsigned long long)val);
                                    iofound++;
                                }
                            }
                        }
                        printf("  IO VAs found: %d\n", iofound);
                        fflush(stdout);
                    }
                }
            }
        }
        dlclose(h);
        break; // Only try first successful load
    }

    printf("\nDONE\n");
    return 0;
}
CEOF

echo "compile:"
clang -o /tmp/kread /tmp/kread.c -arch arm64 2>&1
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
</dict>
</plist>
EEOF
ldid -S/tmp/ent.plist /tmp/kread 2>&1
echo "run:"
timeout 30 /tmp/kread 2>&1
echo "exit: $?"

sec "DONE22"
