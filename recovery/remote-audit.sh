export PATH=/var/jb/usr/bin:/var/jb/usr/sbin:/var/jb/bin:/var/jb/sbin:/usr/bin:/usr/sbin:/bin:/sbin:$PATH
set +e
sec() { echo; echo "######## $* ########"; }

sec "FIND LIBKRW"
find / -name "libkrw*" -maxdepth 6 2>/dev/null | head -20
echo "---dpkg---"
dpkg -l 2>/dev/null | grep -i krw
echo "---dimentio---"
which dimentio 2>/dev/null; ls /var/jb/usr/bin/dimentio 2>/dev/null

sec "GPU AND PMGR RECON"
cd /tmp
cat > gpu_oc.c << 'CEOF'
#include <stdio.h>
#include <stdint.h>
#include <string.h>
#include <stdlib.h>
#include <dlfcn.h>
#include <mach/mach.h>
#include <IOKit/IOKitLib.h>
#include <CoreFoundation/CoreFoundation.h>

void* try_load_krw(void) {
    const char *paths[] = {
        "/var/jb/usr/lib/libkrw-dopamine.dylib",
        "/var/jb/usr/lib/libkrw.0.dylib",
        "/var/jb/usr/lib/libkrw.dylib",
        "/usr/lib/libkrw-dopamine.dylib",
        "/usr/lib/libkrw.0.dylib",
        "/usr/lib/libkrw.dylib",
        NULL
    };
    for (int i = 0; paths[i]; i++) {
        void *h = dlopen(paths[i], RTLD_NOW);
        if (h) { printf("Loaded: %s\n", paths[i]); return h; }
    }
    void *h = dlopen("libkrw.dylib", RTLD_NOW);
    if (h) { printf("Loaded generic libkrw\n"); return h; }
    return NULL;
}

void dump_prop(io_service_t svc, const char *key) {
    CFStringRef cfkey = CFStringCreateWithCString(kCFAllocatorDefault, key, kCFStringEncodingUTF8);
    CFTypeRef ref = IORegistryEntryCreateCFProperty(svc, cfkey, kCFAllocatorDefault, 0);
    CFRelease(cfkey);
    if (!ref) return;
    if (CFGetTypeID(ref) == CFDataGetTypeID()) {
        CFDataRef data = (CFDataRef)ref;
        CFIndex len = CFDataGetLength(data);
        const uint8_t *bytes = CFDataGetBytePtr(data);
        printf("%s: %ld bytes: ", key, (long)len);
        for (CFIndex i = 0; i < len && i < 160; i++) printf("%02X", bytes[i]);
        if (len > 160) printf("...");
        printf("\n");
        if (len % 8 == 0 && len <= 256) {
            int n = (int)(len / 8);
            for (int i = 0; i < n; i++) {
                uint32_t a = *(uint32_t*)(bytes + i*8);
                uint32_t b = *(uint32_t*)(bytes + i*8 + 4);
                printf("  [%d] %u (%u MHz) / %u mV\n", i, a, a/1000000, b);
            }
        }
    }
    CFRelease(ref);
}

int main(void) {
    // GPU voltage states from pmgr
    printf("=== PMGR voltage-states ===\n");
    CFMutableDictionaryRef match = IOServiceMatching("AppleARMIODevice");
    io_iterator_t iter;
    kern_return_t kr = IOServiceGetMatchingServices(0, match, &iter);
    if (kr == KERN_SUCCESS) {
        io_service_t svc;
        while ((svc = IOIteratorNext(iter))) {
            io_name_t name;
            IORegistryEntryGetName(svc, name);
            if (strcmp(name, "pmgr") == 0) {
                for (int i = 0; i <= 15; i++) {
                    char key[32];
                    snprintf(key, sizeof(key), "voltage-states%d", i);
                    dump_prop(svc, key);
                }
                dump_prop(svc, "perf-states");
                IOObjectRelease(svc);
                break;
            }
            IOObjectRelease(svc);
        }
        IOObjectRelease(iter);
    }

    // GPU device properties
    printf("\n=== AGX GPU ===\n");
    match = IOServiceMatching("AGXAccelerator");
    kr = IOServiceGetMatchingServices(0, match, &iter);
    if (kr == KERN_SUCCESS) {
        io_service_t gpu;
        while ((gpu = IOIteratorNext(iter))) {
            io_name_t name;
            IORegistryEntryGetName(gpu, name);
            printf("GPU: %s\n", name);

            // Walk parents to find gpu node with perf-state data
            io_registry_entry_t p = 0;
            IORegistryEntryGetParentEntry(gpu, kIOServicePlane, &p);
            while (p) {
                io_name_t pn;
                IORegistryEntryGetName(p, pn);
                printf("  parent: %s\n", pn);
                dump_prop(p, "perf-state-table");
                dump_prop(p, "voltage-states5");
                dump_prop(p, "reg");
                io_registry_entry_t np = 0;
                IORegistryEntryGetParentEntry(p, kIOServicePlane, &np);
                IOObjectRelease(p);
                p = np;
                if (strcmp(pn, "arm-io") == 0) { IOObjectRelease(p); break; }
            }
            IOObjectRelease(gpu);
        }
        IOObjectRelease(iter);
    }

    // Kernel access
    printf("\n=== Kernel ===\n");
    void *krwh = try_load_krw();
    if (!krwh) {
        printf("No libkrw found: %s\n", dlerror());
        goto done;
    }

    uint64_t (*kbase_fn)(void) = dlsym(krwh, "kbase");
    int (*kread_fn)(uint64_t, void*, size_t) = dlsym(krwh, "kread");
    int (*kwrite_fn)(uint64_t, void*, size_t) = dlsym(krwh, "kwrite");
    if (!kbase_fn || !kread_fn) { printf("Missing symbols\n"); goto done; }

    uint64_t kb = kbase_fn();
    printf("kbase=0x%llX kwrite=%s\n", (unsigned long long)kb, kwrite_fn ? "YES" : "NO");

    uint64_t pair[2];
    if (kread_fn(kb + 0x7E40D8, pair, 16) == 0) {
        printf("gPhysBase=0x%llX gVirtBase=0x%llX\n",
            (unsigned long long)pair[0], (unsigned long long)pair[1]);
    }

    // Scan __DATA for PMGR phys 0x20E000000
    printf("\nScan __DATA for 0x20E000000...\n");
    uint8_t buf[4096];
    int found = 0;
    uint64_t data_base = kb + 0x7DC000;
    for (uint64_t off = 0; off < 0xC0000 && found < 10; off += 4096) {
        if (kread_fn(data_base + off, buf, 4096) != 0) continue;
        for (int j = 0; j < 4096 - 7; j += 8) {
            uint64_t val = *(uint64_t*)(buf + j);
            if (val == 0x20E000000ULL) {
                uint64_t addr = data_base + off + j;
                printf("HIT at 0x%llX\n", (unsigned long long)addr);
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

    // Also try PRELINK_DATA area
    if (!found) {
        printf("Scan __PRELINK_DATA...\n");
        uint64_t pld_base = 0xFFFFFFF01ACF8000ULL;
        for (uint64_t off = 0; off < 0x140000 && found < 10; off += 4096) {
            if (kread_fn(pld_base + off, buf, 4096) != 0) continue;
            for (int j = 0; j < 4096 - 7; j += 8) {
                uint64_t val = *(uint64_t*)(buf + j);
                if (val == 0x20E000000ULL) {
                    printf("HIT at 0x%llX\n", (unsigned long long)(pld_base + off + j));
                    found++;
                }
            }
        }
    }

    printf("Total refs: %d\n", found);

done:
    printf("\nDONE\n");
    return 0;
}
CEOF

echo "compile:"
clang -o /tmp/gpu_oc /tmp/gpu_oc.c -framework IOKit -framework CoreFoundation -arch arm64 2>&1
echo "rc=$?"
ldid -S/tmp/ent.plist /tmp/gpu_oc 2>&1
echo "run:"
/tmp/gpu_oc
echo "exit: $?"

sec "DONE19"
