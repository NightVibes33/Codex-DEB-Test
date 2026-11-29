export PATH=/var/jb/usr/bin:/var/jb/usr/sbin:/var/jb/bin:/var/jb/sbin:/usr/bin:/usr/sbin:/bin:/sbin:$PATH
set +e
sec() { echo; echo "######## $* ########"; }

sec "PMGR MMIO LOOKUP"
cat > /tmp/pmgr_map.c << 'SRC'
#include <stdio.h>
#include <stdint.h>
#include <string.h>
#include <unistd.h>
#include <dlfcn.h>
#include <mach/mach.h>
#include <IOKit/IOKitLib.h>
#include <CoreFoundation/CoreFoundation.h>

typedef int (*kread_fn)(uint64_t, void *, size_t);
typedef int (*kbase_fn)(uint64_t *);
typedef int (*kwrite_fn)(uint64_t, const void *, size_t);

static kread_fn kr;
static kwrite_fn kw;

/* Print all properties of a registry entry */
void dump_props(io_registry_entry_t entry, const char *label) {
    CFMutableDictionaryRef props = NULL;
    kern_return_t ret = IORegistryEntryCreateCFProperties(entry, &props,
        kCFAllocatorDefault, 0);
    if (ret != 0 || !props) {
        printf("[%s] no properties (0x%x)\n", label, ret);
        return;
    }
    CFIndex count = CFDictionaryGetCount(props);
    printf("[%s] %ld properties:\n", label, (long)count);

    CFStringRef *keys = malloc(sizeof(CFStringRef) * count);
    CFTypeRef *vals = malloc(sizeof(CFTypeRef) * count);
    CFDictionaryGetKeysAndValues(props, (const void**)keys, (const void**)vals);

    for (CFIndex i = 0; i < count; i++) {
        char kbuf[256];
        CFStringGetCString(keys[i], kbuf, sizeof(kbuf), kCFStringEncodingUTF8);
        CFTypeID tid = CFGetTypeID(vals[i]);

        if (tid == CFNumberGetTypeID()) {
            long long val;
            CFNumberGetValue(vals[i], kCFNumberLongLongType, &val);
            printf("  %s = %lld (0x%llX)\n", kbuf, val, (unsigned long long)val);
        } else if (tid == CFStringGetTypeID()) {
            char vbuf[512];
            CFStringGetCString(vals[i], vbuf, sizeof(vbuf), kCFStringEncodingUTF8);
            printf("  %s = \"%s\"\n", kbuf, vbuf);
        } else if (tid == CFDataGetTypeID()) {
            CFIndex len = CFDataGetLength(vals[i]);
            const uint8_t *p = CFDataGetBytePtr(vals[i]);
            printf("  %s = <data %ld bytes>", kbuf, (long)len);
            if (len <= 64) {
                printf(" [");
                for (CFIndex j = 0; j < len && j < 64; j++)
                    printf("%02X", p[j]);
                printf("]");
            }
            /* If it looks like it could contain addresses (8-byte aligned, in range) */
            if (len >= 8 && len <= 256 && (len % 8 == 0)) {
                printf("\n    as u64:");
                for (CFIndex j = 0; j + 8 <= len; j += 8) {
                    uint64_t v;
                    memcpy(&v, p + j, 8);
                    printf(" 0x%llX", (unsigned long long)v);
                }
            }
            printf("\n");
        } else if (tid == CFBooleanGetTypeID()) {
            printf("  %s = %s\n", kbuf, CFBooleanGetValue(vals[i]) ? "true" : "false");
        } else if (tid == CFArrayGetTypeID()) {
            CFIndex alen = CFArrayGetCount(vals[i]);
            printf("  %s = <array %ld items>\n", kbuf, (long)alen);
        } else if (tid == CFDictionaryGetTypeID()) {
            printf("  %s = <dict>\n", kbuf);
        } else {
            printf("  %s = <type %lu>\n", kbuf, (unsigned long)tid);
        }
    }
    free(keys); free(vals);
    CFRelease(props);
}

int main() {
    if (getuid()) return 1;
    void *h = dlopen("/var/jb/usr/lib/libkrw-dopamine.dylib", RTLD_LAZY);
    if (!h) h = dlopen("/var/jb/usr/lib/libkrw.0.dylib", RTLD_LAZY);
    if (!h) { fprintf(stderr, "dlopen: %s\n", dlerror()); return 1; }
    kbase_fn kb = (kbase_fn)dlsym(h, "kbase");
    kr = (kread_fn)dlsym(h, "kread");
    if (!kr) kr = (kread_fn)dlsym(h, "kreadbuf");
    kw = (kwrite_fn)dlsym(h, "kwrite");
    if (!kw) kw = (kwrite_fn)dlsym(h, "kwritebuf");
    uint64_t kbase; kb(&kbase);
    printf("kbase: 0x%llX\n", (unsigned long long)kbase);
    printf("kwrite available: %s\n", kw ? "YES" : "NO");

    mach_port_t master = 0;
    io_iterator_t iter;
    io_service_t svc;
    kern_return_t ret;

    /* 1. Get AppleS8000PMGR properties */
    ret = IOServiceGetMatchingServices(master,
        IOServiceMatching("AppleS8000PMGR"), &iter);
    if (ret == 0) {
        while ((svc = IOIteratorNext(iter)) != 0) {
            dump_props(svc, "AppleS8000PMGR");

            /* Also check parent (the pmgr IODevice) */
            io_registry_entry_t parent;
            if (IORegistryEntryGetParentEntry(svc, kIOServicePlane, &parent) == 0) {
                io_name_t pname;
                IORegistryEntryGetName(parent, pname);
                printf("\nParent: %s\n", pname);
                dump_props(parent, "pmgr-parent");

                /* Check grandparent too */
                io_registry_entry_t gp;
                if (IORegistryEntryGetParentEntry(parent, kIOServicePlane, &gp) == 0) {
                    io_name_t gpname;
                    IORegistryEntryGetName(gp, gpname);
                    printf("\nGrandparent: %s\n", gpname);
                    dump_props(gp, "pmgr-grandparent");
                    IOObjectRelease(gp);
                }
                IOObjectRelease(parent);
            }
            IOObjectRelease(svc);
        }
        IOObjectRelease(iter);
    }

    /* 2. Get the 'pmgr' AppleARMIODevice properties - this should have reg/ranges */
    printf("\n\n--- Looking for pmgr IODevice ---\n");
    ret = IOServiceGetMatchingServices(master,
        IOServiceMatching("AppleARMIODevice"), &iter);
    if (ret == 0) {
        while ((svc = IOIteratorNext(iter)) != 0) {
            io_name_t name;
            IORegistryEntryGetName(svc, name);
            if (strcmp(name, "pmgr") == 0) {
                printf("Found pmgr IODevice!\n");
                dump_props(svc, "pmgr-iodevice");
            }
            IOObjectRelease(svc);
        }
        IOObjectRelease(iter);
    }

    /* 3. Get GPU properties */
    printf("\n\n--- GPU Properties ---\n");
    ret = IOServiceGetMatchingServices(master,
        IOServiceMatching("AGXAccelerator"), &iter);
    if (ret == 0) {
        while ((svc = IOIteratorNext(iter)) != 0) {
            dump_props(svc, "AGX-GPU");
            IOObjectRelease(svc);
        }
        IOObjectRelease(iter);
    }

    /* 4. Try to find PMGR MMIO via kernel memory scan
     * gPhysBase=0x87D9FC000, gVirtBase=0xFFFFFFF030AD8000
     * offset = gVirtBase - gPhysBase = 0xFFFFFFF030AD8000 - 0x87D9FC000
     * But this only works for DRAM, not IO space.
     *
     * For IO space, XNU maps via ml_io_map which uses pmap_map_bd().
     * These mappings use a separate VA range. On A9/iOS15:
     * IO virtual space appears to start around 0xFFFFFFF030000000
     *
     * PMGR phys = 0x20E000000, size = 0x80000 (512KB)
     * Let's try reading at various candidate VAs to find PMGR signature.
     * PMGR registers have a distinctive pattern at offset 0:
     * typically the chip revision register.
     */
    printf("\n\n--- Brute-force PMGR VA scan ---\n");

    /* The IO virtual base is typically near the end of kernel VA space.
     * On A9 iOS 15, we saw virt=0xFFFFFFF030AD8000 for a phys near top of DRAM.
     * IO mappings are typically BEFORE dram mappings in the VA space.
     * Let's scan a wide range. ml_io_map maps from io_virtual_base upward.
     * Common ranges: 0xFFFFFFF007000000 - 0xFFFFFFF010000000 */

    /* Actually, let's use ioreg to find the mapping */
    printf("\n--- Checking ioreg for PMGR ---\n");
    fflush(stdout);

    return 0;
}
SRC

# Also run ioreg to find PMGR device memory info
echo "=== ioreg pmgr ==="
ioreg -l -n pmgr 2>&1 | head -80

echo "=== ioreg AppleS8000PMGR ==="
ioreg -l -c AppleS8000PMGR 2>&1 | head -80

echo "=== compile and run ==="
clang -O2 -framework IOKit -framework CoreFoundation -o /tmp/pmgr_map /tmp/pmgr_map.c 2>&1
echo "compile: $?"
cat > /tmp/ent.plist << 'PLIST'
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
PLIST
ldid -S/tmp/ent.plist /tmp/pmgr_map 2>&1
timeout 60 /tmp/pmgr_map 2>&1
echo "exit: $?"

sec "DONE13"
