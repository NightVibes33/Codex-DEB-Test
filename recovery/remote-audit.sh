export PATH=/var/jb/usr/bin:/var/jb/usr/sbin:/var/jb/bin:/var/jb/sbin:/usr/bin:/usr/sbin:/bin:/sbin:$PATH
set +e
sec() { echo; echo "######## $* ########"; }

sec "GPU DT NODE"
cd /tmp
cat > gpu_dt.c << 'CEOF'
#include <stdio.h>
#include <stdint.h>
#include <string.h>
#include <stdlib.h>
#include <mach/mach.h>
#include <IOKit/IOKitLib.h>
#include <CoreFoundation/CoreFoundation.h>

void dump_prop(io_service_t svc, const char *key) {
    CFStringRef cfkey = CFStringCreateWithCString(kCFAllocatorDefault, key, kCFStringEncodingUTF8);
    CFTypeRef ref = IORegistryEntryCreateCFProperty(svc, cfkey, kCFAllocatorDefault, 0);
    CFRelease(cfkey);
    if (!ref) return;
    CFTypeID tid = CFGetTypeID(ref);
    if (tid == CFDataGetTypeID()) {
        CFDataRef data = (CFDataRef)ref;
        CFIndex len = CFDataGetLength(data);
        const uint8_t *bytes = CFDataGetBytePtr(data);
        printf("%s (%ld bytes): ", key, (long)len);
        for (CFIndex i = 0; i < len && i < 256; i++) printf("%02X", bytes[i]);
        if (len > 256) printf("...");
        printf("\n");
        if (len % 8 == 0 && len <= 256) {
            int n = (int)(len / 8);
            for (int i = 0; i < n; i++) {
                uint32_t a, b;
                memcpy(&a, bytes + i*8, 4);
                memcpy(&b, bytes + i*8 + 4, 4);
                printf("  P%d: %u Hz (%u MHz) / %u mV\n", i, a, a/1000000, b);
            }
        }
    } else if (tid == CFNumberGetTypeID()) {
        long long val = 0;
        CFNumberGetValue((CFNumberRef)ref, kCFNumberLongLongType, &val);
        printf("%s = %lld (0x%llX)\n", key, val, (unsigned long long)val);
    } else if (tid == CFStringGetTypeID()) {
        char buf[256];
        CFStringGetCString((CFStringRef)ref, buf, sizeof(buf), kCFStringEncodingUTF8);
        printf("%s = %s\n", key, buf);
    }
    CFRelease(ref);
}

void scan_node(io_registry_entry_t entry, int depth) {
    io_name_t name;
    IORegistryEntryGetName(entry, name);
    for (int i = 0; i < depth; i++) printf("  ");
    printf("%s\n", name);
    fflush(stdout);

    // Check if this looks like a GPU node
    int is_gpu = (strstr(name, "gpu") || strstr(name, "GPU") ||
                  strstr(name, "sgx") || strstr(name, "SGX") ||
                  strstr(name, "GFX") || strstr(name, "gfx") ||
                  strstr(name, "AGX") || strstr(name, "agx") ||
                  strstr(name, "G7") || strstr(name, "PowerVR"));
    if (is_gpu) {
        printf(">>> GPU NODE FOUND: %s <<<\n", name);
        const char *props[] = {
            "voltage-states0", "voltage-states1", "voltage-states2",
            "voltage-states3", "voltage-states4", "voltage-states5",
            "perf-states", "compatible", "device_type", "reg",
            "gpu-num-perf-states", "gpu-perf-map",
            "gpu-core-count", "gpu-parent",
            NULL
        };
        for (int i = 0; props[i]; i++) dump_prop(entry, props[i]);
        fflush(stdout);
    }

    // Recurse children (max depth 6)
    if (depth < 6) {
        io_iterator_t children;
        if (IORegistryEntryGetChildIterator(entry, kIODeviceTreePlane, &children) == KERN_SUCCESS) {
            io_registry_entry_t child;
            while ((child = IOIteratorNext(children))) {
                scan_node(child, depth + 1);
                IOObjectRelease(child);
            }
            IOObjectRelease(children);
        }
    }
}

int main(void) {
    printf("=== Device Tree GPU scan ===\n");
    fflush(stdout);

    io_registry_entry_t root = IORegistryEntryFromPath(0, kIODeviceTreePlane ":/");
    if (!root) { printf("No DT root\n"); return 1; }
    scan_node(root, 0);
    IOObjectRelease(root);

    printf("\n=== IOService GPU scan ===\n");
    fflush(stdout);

    CFMutableDictionaryRef match = IOServiceMatching("AppleARMIODevice");
    io_iterator_t iter = 0;
    kern_return_t kr = IOServiceGetMatchingServices(0, match, &iter);
    if (kr == KERN_SUCCESS) {
        io_service_t svc;
        while ((svc = IOIteratorNext(iter))) {
            io_name_t n;
            IORegistryEntryGetName(svc, n);
            if (strstr(n, "gpu") || strstr(n, "sgx") || strstr(n, "gfx") ||
                strstr(n, "GPU") || strstr(n, "SGX") || strstr(n, "GFX")) {
                printf("IOService GPU: %s\n", n);
                const char *props[] = {
                    "voltage-states0", "voltage-states1", "voltage-states2",
                    "voltage-states3", "voltage-states4", "voltage-states5",
                    "perf-states", "compatible", "reg",
                    NULL
                };
                for (int i = 0; props[i]; i++) dump_prop(svc, props[i]);
            }
            IOObjectRelease(svc);
        }
        IOObjectRelease(iter);
    }

    printf("\nDONE\n");
    return 0;
}
CEOF

echo "compile gpu_dt:"
clang -o /tmp/gpu_dt /tmp/gpu_dt.c -framework IOKit -framework CoreFoundation -arch arm64 2>&1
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
ldid -S/tmp/ent.plist /tmp/gpu_dt 2>&1
echo "run gpu_dt:"
timeout 15 /tmp/gpu_dt 2>&1
echo "exit: $?"

sec "DIMENTIO KERNEL READ"
# Use dimentio to read kernel memory - find PMGR IO mapping
KBASE=0xFFFFFFF01A35C000
# Read at kbase+0x7E40D8 (gPhysBase/gVirtBase pair we found before)
echo "gPhysBase/gVirtBase:"
dimentio -r8 $((KBASE + 0x7E40D8)) 2>&1 | head -5
dimentio -r8 $((KBASE + 0x7E40E0)) 2>&1 | head -5

# Scan for 0x20E000000 in __DATA segment
echo "Scanning __DATA for PMGR phys refs..."
DATA_BASE=$((KBASE + 0x7DC000))
for off in $(seq 0 4096 393216); do
    addr=$((DATA_BASE + off))
    # Read 4096 bytes and search for the pattern
    result=$(dimentio -r4096 $addr 2>/dev/null | grep -i "20e000000" || true)
    if [ -n "$result" ]; then
        echo "HIT at offset $off: $result"
    fi
done

# Also try reading CPU DVFM states via cpu-impl-reg
echo "CPU DVFM via dimentio:"
# cpu-impl-reg at phys 0x202050000 - but dimentio reads kernel virtual, not physical
# Try kbase for DVFM table offset
echo "voltage-states1 parsed as DVFM periods:"
# From deploy20: voltage-states1 values are period-based, not frequency
# freq = base_clock / period where base_clock ~= 24MHz * PLL_mult
# Actually these are raw DVFS entries: [period_ns, voltage_uV] or similar

sec "DONE21"
