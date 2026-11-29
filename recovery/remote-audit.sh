export PATH=/var/jb/usr/bin:/var/jb/usr/sbin:/var/jb/bin:/var/jb/sbin:/usr/bin:/usr/sbin:/bin:/sbin:$PATH
set +e
sec() { echo; echo "######## $* ########"; }

sec "LIBKRW PATHS"
dpkg -L libkrw0 2>/dev/null
echo "---"
dpkg -L libkrw0-dopamine 2>/dev/null
echo "---"
ls -la /var/jb/usr/lib/libkrw* 2>/dev/null
echo "---"
# Resolve the actual path through the preboot symlink
readlink -f /var/jb/usr/lib/libkrw.0.dylib 2>/dev/null
readlink -f /var/jb/usr/lib/libkrw-dopamine.dylib 2>/dev/null

sec "OVERCLOCK TOOL"
cd /tmp
cat > oc.c << 'CEOF'
#include <stdio.h>
#include <stdint.h>
#include <string.h>
#include <stdlib.h>
#include <dlfcn.h>
#include <mach/mach.h>
#include <IOKit/IOKitLib.h>
#include <CoreFoundation/CoreFoundation.h>

void dump_data_prop(io_service_t svc, const char *key) {
    CFStringRef cfkey = CFStringCreateWithCString(kCFAllocatorDefault, key, kCFStringEncodingUTF8);
    CFTypeRef ref = IORegistryEntryCreateCFProperty(svc, cfkey, kCFAllocatorDefault, 0);
    CFRelease(cfkey);
    if (!ref) return;
    if (CFGetTypeID(ref) != CFDataGetTypeID()) { CFRelease(ref); return; }
    CFDataRef data = (CFDataRef)ref;
    CFIndex len = CFDataGetLength(data);
    const uint8_t *bytes = CFDataGetBytePtr(data);
    printf("%s (%ld bytes): ", key, (long)len);
    for (CFIndex i = 0; i < len && i < 160; i++) printf("%02X", bytes[i]);
    if (len > 160) printf("...");
    printf("\n");
    // Parse as u32 pairs if 8-byte aligned
    if (len % 8 == 0 && len <= 256) {
        int n = (int)(len / 8);
        for (int i = 0; i < n; i++) {
            uint32_t a, b;
            memcpy(&a, bytes + i*8, 4);
            memcpy(&b, bytes + i*8 + 4, 4);
            if (a > 0) printf("  [%d] %u (%u MHz) / %u mV\n", i, a, a/1000000, b);
            else printf("  [%d] %u / %u\n", i, a, b);
        }
    }
    CFRelease(ref);
}

int main(void) {
    printf("=== PMGR voltage-states ===\n");
    fflush(stdout);

    CFMutableDictionaryRef match = IOServiceMatching("AppleARMIODevice");
    if (!match) { printf("IOServiceMatching failed\n"); return 1; }
    io_iterator_t iter = 0;
    kern_return_t kr = IOServiceGetMatchingServices(0, match, &iter);
    if (kr != KERN_SUCCESS) { printf("matching failed: %d\n", kr); return 1; }

    io_service_t svc;
    while ((svc = IOIteratorNext(iter))) {
        io_name_t name;
        IORegistryEntryGetName(svc, name);
        if (strcmp(name, "pmgr") == 0) {
            printf("Found pmgr\n");
            fflush(stdout);
            for (int i = 0; i <= 15; i++) {
                char key[32];
                snprintf(key, sizeof(key), "voltage-states%d", i);
                dump_data_prop(svc, key);
                fflush(stdout);
            }
            IOObjectRelease(svc);
            break;
        }
        IOObjectRelease(svc);
    }
    IOObjectRelease(iter);

    // Kernel access via libkrw
    printf("\n=== Kernel Access ===\n");
    fflush(stdout);

    void *krwh = NULL;
    const char *kpaths[] = {
        "/var/jb/usr/lib/libkrw.0.dylib",
        "/var/jb/usr/lib/libkrw.dylib",
        "/var/jb/usr/lib/libkrw-dopamine.dylib",
        "/usr/lib/libkrw.0.dylib",
        NULL
    };
    for (int i = 0; kpaths[i]; i++) {
        krwh = dlopen(kpaths[i], RTLD_NOW);
        if (krwh) { printf("Loaded: %s\n", kpaths[i]); break; }
        printf("  try %s: %s\n", kpaths[i], dlerror());
    }
    if (!krwh) { printf("No libkrw available\n"); return 0; }
    fflush(stdout);

    uint64_t (*kbase_fn)(void) = dlsym(krwh, "kbase");
    int (*kread_fn)(uint64_t, void*, size_t) = dlsym(krwh, "kread");
    int (*kwrite_fn)(uint64_t, void*, size_t) = dlsym(krwh, "kwrite");
    printf("kbase=%p kread=%p kwrite=%p\n", kbase_fn, kread_fn, kwrite_fn);
    if (!kbase_fn || !kread_fn) { printf("Missing symbols\n"); return 0; }

    uint64_t kb = kbase_fn();
    printf("kbase=0x%llX\n", (unsigned long long)kb);
    printf("kwrite=%s\n", kwrite_fn ? "YES" : "NO");
    fflush(stdout);

    // gPhysBase/gVirtBase
    uint64_t pair[2] = {0};
    if (kread_fn(kb + 0x7E40D8, pair, 16) == 0) {
        printf("gPhysBase=0x%llX gVirtBase=0x%llX\n",
            (unsigned long long)pair[0], (unsigned long long)pair[1]);
    }
    fflush(stdout);

    // Scan __DATA for 0x20E000000
    printf("\nScan for PMGR phys 0x20E000000...\n");
    uint8_t buf[4096];
    int found = 0;
    uint64_t data_base = kb + 0x7DC000;
    for (uint64_t off = 0; off < 0xC0000 && found < 10; off += 4096) {
        if (kread_fn(data_base + off, buf, 4096) != 0) continue;
        for (int j = 0; j <= 4096 - 8; j += 8) {
            uint64_t val;
            memcpy(&val, buf + j, 8);
            if (val == 0x20E000000ULL) {
                uint64_t addr = data_base + off + j;
                printf("HIT at 0x%llX\n", (unsigned long long)addr);
                // Context
                uint64_t ctx[8];
                if (kread_fn(addr - 32, ctx, 64) == 0) {
                    for (int k = 0; k < 8; k++)
                        printf("  [%+d] 0x%llX%s\n", (k-4)*8,
                            (unsigned long long)ctx[k], k==4?" <--":"");
                }
                found++;
            }
        }
    }

    if (!found) {
        // Try PRELINK_DATA
        printf("Scan PRELINK_DATA...\n");
        uint64_t pld = 0xFFFFFFF01ACF8000ULL;
        for (uint64_t off = 0; off < 0x140000 && found < 10; off += 4096) {
            if (kread_fn(pld + off, buf, 4096) != 0) continue;
            for (int j = 0; j <= 4096 - 8; j += 8) {
                uint64_t val;
                memcpy(&val, buf + j, 8);
                if (val == 0x20E000000ULL) {
                    printf("HIT at 0x%llX\n", (unsigned long long)(pld + off + j));
                    found++;
                }
            }
        }
    }

    // Also scan for the GPU perf register base 0x20F000000
    printf("\nScan for GPU base 0x20F000000...\n");
    int gfound = 0;
    for (uint64_t off = 0; off < 0xC0000 && gfound < 10; off += 4096) {
        if (kread_fn(data_base + off, buf, 4096) != 0) continue;
        for (int j = 0; j <= 4096 - 8; j += 8) {
            uint64_t val;
            memcpy(&val, buf + j, 8);
            if (val == 0x20F000000ULL) {
                printf("HIT at 0x%llX\n", (unsigned long long)(data_base + off + j));
                gfound++;
            }
        }
    }

    // Try to find the IO virtual mapping via IODeviceMemory
    // The ApplePMGR kext stores its mapped base. Let's try to find it by
    // looking for kernel VAs in the IO range (0xFFFFFFF03xxxxxxx)
    // that when dereferenced would read as PMGR registers
    printf("\nScan for IO VA candidates (0xFFFFFFF030-0xFFFFFFF040)...\n");
    int iofound = 0;
    for (uint64_t off = 0; off < 0xC0000 && iofound < 20; off += 4096) {
        if (kread_fn(data_base + off, buf, 4096) != 0) continue;
        for (int j = 0; j <= 4096 - 8; j += 8) {
            uint64_t val;
            memcpy(&val, buf + j, 8);
            if (val >= 0xFFFFFFF030000000ULL && val < 0xFFFFFFF040000000ULL) {
                printf("  IO VA at kaddr=0x%llX val=0x%llX\n",
                    (unsigned long long)(data_base + off + j), (unsigned long long)val);
                iofound++;
            }
        }
    }

    printf("\nPMGR refs=%d GPU refs=%d IO VAs=%d\n", found, gfound, iofound);
    fflush(stdout);

    printf("\nDONE\n");
    return 0;
}
CEOF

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

echo "compile:"
clang -o /tmp/oc /tmp/oc.c -framework IOKit -framework CoreFoundation -arch arm64 2>&1
echo "rc=$?"
ldid -S/tmp/ent.plist /tmp/oc 2>&1
echo "run:"
/tmp/oc 2>&1
echo "exit: $?"

sec "DONE20"
