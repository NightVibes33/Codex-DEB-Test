export PATH=/var/jb/usr/bin:/var/jb/usr/sbin:/var/jb/bin:/var/jb/sbin:/usr/bin:/usr/sbin:/bin:/sbin:$PATH
set +e
sec() { echo; echo "######## $* ########"; }

sec "KRW VIA PLUGIN INIT"
cd /tmp
cat > kread2.c << 'CEOF'
#include <stdio.h>
#include <stdint.h>
#include <string.h>
#include <stdlib.h>
#include <dlfcn.h>
#include <signal.h>
#include <unistd.h>

// libkrw plugin interface (from libkrw headers)
typedef struct {
    uint64_t (*kbase)(void);
    int (*kread)(uint64_t from, void *to, size_t len);
    int (*kwrite)(const void *from, uint64_t to, size_t len);
    void *reserved[4];
} krw_plugin_initializer_t;

static volatile int got_signal = 0;
static void sighandler(int sig) {
    got_signal = sig;
    // Can't do much in signal handler, just note it
    _exit(128 + sig);
}

int main(void) {
    signal(SIGSEGV, sighandler);
    signal(SIGBUS, sighandler);

    printf("=== Direct plugin init ===\n");
    fflush(stdout);

    // Load the dopamine plugin
    void *h = dlopen("/var/jb/usr/lib/libkrw/libkrw-dopamine.dylib", RTLD_NOW);
    if (!h) { printf("dlopen: %s\n", dlerror()); return 1; }

    // Get krw_initializer - it populates our struct
    void (*init_fn)(krw_plugin_initializer_t *) = dlsym(h, "krw_initializer");
    if (!init_fn) { printf("no krw_initializer\n"); return 1; }
    printf("krw_initializer at %p\n", init_fn);
    fflush(stdout);

    krw_plugin_initializer_t plugin = {0};
    printf("calling krw_initializer...\n");
    fflush(stdout);
    init_fn(&plugin);
    printf("plugin.kbase=%p kread=%p kwrite=%p\n", plugin.kbase, plugin.kread, plugin.kwrite);
    fflush(stdout);

    if (!plugin.kbase) {
        printf("kbase not set by plugin\n");
        // Try alternative: load libkrw.0.dylib which orchestrates the plugin
        printf("Trying libkrw.0.dylib wrapper...\n");
        fflush(stdout);
        void *lh = dlopen("/var/jb/usr/lib/libkrw.0.dylib", RTLD_NOW);
        if (!lh) { printf("dlopen: %s\n", dlerror()); return 1; }
        // Scan all symbols
        const char *names[] = {"kbase", "kread", "kwrite", "kopen", "kclose",
            "krw_kbase", "krw_kread", "krw_kwrite",
            "krw_kread64", "krw_kwrite64", "krw_kread32", "krw_kwrite32",
            NULL};
        for (int i = 0; names[i]; i++) {
            void *s = dlsym(lh, names[i]);
            if (s) printf("  %s = %p\n", names[i], s);
        }
        fflush(stdout);

        // Try the krw_ prefixed ones
        uint64_t (*kb)(void) = dlsym(lh, "krw_kbase");
        if (!kb) kb = dlsym(lh, "kbase");
        if (kb) {
            printf("Calling kbase...\n");
            fflush(stdout);
            uint64_t val = kb();
            printf("kbase = 0x%llX\n", (unsigned long long)val);
            fflush(stdout);
        }
        dlclose(lh);
        return 0;
    }

    uint64_t kb = plugin.kbase();
    printf("kbase = 0x%llX\n", (unsigned long long)kb);
    fflush(stdout);

    if (kb == 0) { printf("kbase returned 0\n"); return 1; }

    // Read Mach-O header to verify
    uint8_t hdr[16];
    int ret = plugin.kread(kb, hdr, 16);
    printf("kread(kbase) ret=%d header: ", ret);
    for (int i = 0; i < 16; i++) printf("%02X", hdr[i]);
    printf("\n");
    fflush(stdout);

    if (ret != 0) { printf("kread failed\n"); return 1; }

    // Read gPhysBase/gVirtBase
    uint64_t pair[2] = {0};
    ret = plugin.kread(kb + 0x7E40D8, pair, 16);
    printf("gPhysBase=0x%llX gVirtBase=0x%llX (ret=%d)\n",
        (unsigned long long)pair[0], (unsigned long long)pair[1], ret);
    fflush(stdout);

    // Scan __DATA for PMGR phys 0x20E000000
    printf("\nScanning __DATA for 0x20E000000...\n");
    int found = 0;
    uint64_t data_base = kb + 0x7DC000;
    uint8_t page[4096];
    for (uint64_t off = 0; off < 0xA8000 && found < 10; off += 4096) {
        ret = plugin.kread(data_base + off, page, 4096);
        if (ret != 0) continue;
        for (int j = 0; j <= 4096 - 8; j += 8) {
            uint64_t val;
            memcpy(&val, page + j, 8);
            if (val == 0x20E000000ULL) {
                uint64_t addr = data_base + off + j;
                printf("PMGR HIT at 0x%llX\n", (unsigned long long)addr);
                uint64_t ctx[8];
                plugin.kread(addr - 32, ctx, 64);
                for (int k = 0; k < 8; k++)
                    printf("  [%+d] 0x%llX%s\n", (k-4)*8,
                        (unsigned long long)ctx[k], k==4?" <--":"");
                found++;
                fflush(stdout);
            }
            // Also check for SGX phys 0x201000000
            if (val == 0x201000000ULL) {
                printf("SGX HIT at 0x%llX\n", (unsigned long long)(data_base + off + j));
                found++;
            }
        }
    }

    // Scan for IO virtual addresses
    printf("\nScanning for IO VAs (0xFFFFFFF030-040)...\n");
    int iofound = 0;
    for (uint64_t off = 0; off < 0xA8000 && iofound < 40; off += 4096) {
        ret = plugin.kread(data_base + off, page, 4096);
        if (ret != 0) continue;
        for (int j = 0; j <= 4096 - 8; j += 8) {
            uint64_t val;
            memcpy(&val, page + j, 8);
            if (val >= 0xFFFFFFF030000000ULL && val < 0xFFFFFFF040000000ULL) {
                printf("  kaddr=0x%llX val=0x%llX\n",
                    (unsigned long long)(data_base + off + j), (unsigned long long)val);
                iofound++;
            }
        }
    }
    printf("IO VAs found: %d, PMGR refs: %d\n", iofound, found);

    // If we found IO VAs, try to identify PMGR mapping
    // PMGR is 1MB at phys 0x20E000000
    // The IO VA for it would be gVirtBase + (0x20E000000 - gPhysBase) if in DRAM
    // But PMGR is MMIO, not DRAM, so it uses ml_io_map
    // The kernel keeps an io_map list. Try reading at some known offsets.

    printf("\nDONE\n");
    return 0;
}
CEOF

echo "compile:"
clang -o /tmp/kread2 /tmp/kread2.c -arch arm64 2>&1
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
ldid -S/tmp/ent.plist /tmp/kread2 2>&1
echo "run:"
timeout 30 /tmp/kread2 2>&1
echo "exit: $?"

sec "DONE23"
