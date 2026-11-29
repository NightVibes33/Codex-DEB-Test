export PATH=/var/jb/usr/bin:/var/jb/usr/sbin:/var/jb/bin:/var/jb/sbin:/usr/bin:/usr/sbin:/bin:/sbin:$PATH
set +e
sec() { echo; echo "######## $* ########"; }

sec "PMGR REG DUMP"

# Dump the raw hex of the 'reg' property from the pmgr device tree node
# reg = array of (phys_addr_u64, size_u64) pairs
# On S8000, #address-cells=2, #size-cells=2 so each entry = 16 bytes
# 320 bytes / 16 = 20 entries

cd /tmp

cat > pmgr_reg.c << 'CEOF'
#include <stdio.h>
#include <stdint.h>
#include <string.h>
#include <dlfcn.h>
#include <mach/mach.h>
#include <IOKit/IOKitLib.h>
#include <CoreFoundation/CoreFoundation.h>

int main(void) {
    // Find the pmgr IODevice
    CFMutableDictionaryRef match = IOServiceMatching("AppleARMIODevice");
    io_iterator_t iter;
    kern_return_t kr = IOServiceGetMatchingServices(0, match, &iter);
    if (kr != KERN_SUCCESS) { printf("match failed: %d\n", kr); return 1; }

    io_service_t svc;
    io_service_t pmgr_svc = 0;
    while ((svc = IOIteratorNext(iter))) {
        io_name_t name;
        IORegistryEntryGetName(svc, name);
        if (strcmp(name, "pmgr") == 0) { pmgr_svc = svc; break; }
        IOObjectRelease(svc);
    }
    IOObjectRelease(iter);
    if (!pmgr_svc) { printf("pmgr not found\n"); return 1; }
    printf("Found pmgr service\n");

    // Get 'reg' property
    CFTypeRef regRef = IORegistryEntryCreateCFProperty(pmgr_svc, CFSTR("reg"), kCFAllocatorDefault, 0);
    if (!regRef) { printf("no reg property\n"); IOObjectRelease(pmgr_svc); return 1; }

    if (CFGetTypeID(regRef) == CFDataGetTypeID()) {
        CFDataRef data = (CFDataRef)regRef;
        CFIndex len = CFDataGetLength(data);
        const uint8_t *bytes = CFDataGetBytePtr(data);
        printf("reg: %ld bytes\n", (long)len);

        // Print raw hex
        printf("RAW: ");
        for (CFIndex i = 0; i < len; i++) printf("%02X", bytes[i]);
        printf("\n");

        // Parse as (phys_hi32, phys_lo32, size_hi32, size_lo32) with #addr-cells=2, #size-cells=2
        // Each cell is 4 bytes, big-endian in device tree? No — on ARM, reg is little-endian u32 cells
        // Actually on Apple DT, reg entries are native-endian (little-endian on ARM64)
        int entries = (int)(len / 16);
        printf("Entries: %d\n", entries);
        for (int i = 0; i < entries; i++) {
            uint32_t *p = (uint32_t*)(bytes + i * 16);
            // cells: addr_hi, addr_lo, size_hi, size_lo (each u32 LE)
            uint64_t addr = ((uint64_t)p[1] << 32) | p[0];
            uint64_t size = ((uint64_t)p[3] << 32) | p[2];
            printf("  [%2d] phys=0x%llX size=0x%llX\n", i, (unsigned long long)addr, (unsigned long long)size);

            // Check if this could be the main PMGR block (0x20E000000)
            if (addr >= 0x200000000ULL && addr < 0x220000000ULL) {
                printf("       *** PMGR CANDIDATE (arm-io range) ***\n");
            }
        }
    } else {
        printf("reg is not CFData (typeID=%lu)\n", CFGetTypeID(regRef));
    }
    CFRelease(regRef);

    // Also get 'ranges' from the parent arm-io node
    io_registry_entry_t parent = 0;
    IORegistryEntryGetParentEntry(pmgr_svc, kIOServicePlane, &parent);
    if (parent) {
        io_name_t pname;
        IORegistryEntryGetName(parent, pname);
        printf("\nParent: %s\n", pname);

        // Get parent's parent (arm-io is grandparent of pmgr driver, parent of pmgr device)
        // Actually pmgr device's parent should be arm-io
        CFTypeRef rangesRef = IORegistryEntryCreateCFProperty(parent, CFSTR("ranges"), kCFAllocatorDefault, 0);
        if (rangesRef && CFGetTypeID(rangesRef) == CFDataGetTypeID()) {
            CFDataRef rd = (CFDataRef)rangesRef;
            CFIndex rlen = CFDataGetLength(rd);
            const uint8_t *rb = CFDataGetBytePtr(rd);
            printf("ranges: %ld bytes\n", (long)rlen);
            // ranges translates child addr -> parent addr
            // Format: child_addr(2 cells), parent_addr(2 cells), size(2 cells) = 24 bytes each
            int rent = (int)(rlen / 24);
            printf("Range entries: %d\n", rent);
            for (int i = 0; i < rent && i < 30; i++) {
                uint32_t *p = (uint32_t*)(rb + i * 24);
                uint64_t child = ((uint64_t)p[1] << 32) | p[0];
                uint64_t par   = ((uint64_t)p[3] << 32) | p[2];
                uint64_t sz    = ((uint64_t)p[5] << 32) | p[4];
                printf("  [%2d] child=0x%llX parent=0x%llX size=0x%llX\n", i,
                    (unsigned long long)child, (unsigned long long)par, (unsigned long long)sz);
            }
            CFRelease(rangesRef);
        } else {
            printf("No 'ranges' on parent\n");
            // Try grandparent
            io_registry_entry_t gp = 0;
            IORegistryEntryGetParentEntry(parent, kIOServicePlane, &gp);
            if (gp) {
                io_name_t gpname;
                IORegistryEntryGetName(gp, gpname);
                printf("Grandparent: %s\n", gpname);
                CFTypeRef gr = IORegistryEntryCreateCFProperty(gp, CFSTR("ranges"), kCFAllocatorDefault, 0);
                if (gr && CFGetTypeID(gr) == CFDataGetTypeID()) {
                    CFDataRef grd = (CFDataRef)gr;
                    CFIndex glen = CFDataGetLength(grd);
                    const uint8_t *gb = CFDataGetBytePtr(grd);
                    printf("grandparent ranges: %ld bytes\n", (long)glen);
                    int gent = (int)(glen / 24);
                    for (int i = 0; i < gent && i < 30; i++) {
                        uint32_t *p = (uint32_t*)(gb + i * 24);
                        uint64_t child = ((uint64_t)p[1] << 32) | p[0];
                        uint64_t par   = ((uint64_t)p[3] << 32) | p[2];
                        uint64_t sz    = ((uint64_t)p[5] << 32) | p[4];
                        printf("  [%2d] child=0x%llX parent=0x%llX size=0x%llX\n", i,
                            (unsigned long long)child, (unsigned long long)par, (unsigned long long)sz);
                    }
                    CFRelease(gr);
                }
                IOObjectRelease(gp);
            }
        }
        IOObjectRelease(parent);
    }

    // Now try to find the PMGR VA via kread scan of IODeviceMemory descriptors
    // Load libkrw
    void *krw = dlopen("/var/jb/usr/lib/libkrw-dopamine.dylib", RTLD_NOW);
    if (!krw) { printf("\nlibkrw: %s\n", dlerror()); goto done; }
    uint64_t (*kbase_fn)(void) = dlsym(krw, "kbase");
    int (*kread_fn)(uint64_t, void*, size_t) = dlsym(krw, "kread");
    if (!kbase_fn || !kread_fn) { printf("kbase/kread not found\n"); goto done; }

    uint64_t kb = kbase_fn();
    printf("\nkbase: 0x%llX\n", (unsigned long long)kb);

    // Scan kernel data for the known PMGR physical address 0x20E000000
    // Look in __DATA segment (kbase+0x7DC000, size 0xA8000) for pointers
    // containing 0x20E000000 or the mapped VA
    printf("\nScanning kernel __DATA for PMGR phys 0x20E000000...\n");
    uint64_t data_start = kb + 0x7DC000;  // approximate __DATA start
    uint64_t scan_size = 0xA8000;
    uint8_t buf[4096];
    int found = 0;
    for (uint64_t off = 0; off < scan_size && found < 20; off += 4096) {
        if (kread_fn(data_start + off, buf, 4096) != 0) continue;
        for (int j = 0; j < 4096 - 7; j += 8) {
            uint64_t val = *(uint64_t*)(buf + j);
            // Check for PMGR phys base
            if (val == 0x20E000000ULL || val == 0x20E080000ULL) {
                printf("  PMGR phys ref at 0x%llX: 0x%llX\n",
                    (unsigned long long)(data_start + off + j), (unsigned long long)val);
                // Check adjacent value (might be VA)
                if (j + 8 < 4096) {
                    uint64_t next = *(uint64_t*)(buf + j + 8);
                    printf("    next u64: 0x%llX\n", (unsigned long long)next);
                }
                if (j >= 8) {
                    uint64_t prev = *(uint64_t*)(buf + j - 8);
                    printf("    prev u64: 0x%llX\n", (unsigned long long)prev);
                }
                found++;
            }
        }
    }
    if (!found) printf("  No direct PMGR phys refs found in __DATA\n");

    // Also scan for IO virtual addresses (0xFFFFFFF03xxxxxxx range)
    // by looking at gPhysBase/gVirtBase pair we found before
    printf("\nChecking gPhysBase at kbase+0x7E40D8...\n");
    uint64_t pair[2];
    if (kread_fn(kb + 0x7E40D8, pair, 16) == 0) {
        printf("  gPhysBase=0x%llX gVirtBase=0x%llX\n",
            (unsigned long long)pair[0], (unsigned long long)pair[1]);
        printf("  offset = virt - phys = 0x%llX\n",
            (unsigned long long)(pair[1] - pair[0]));
    }

    // Try ml_io_map approach: scan for the PMGR mapping in the iomap region
    // On XNU, ml_io_map returns addresses in a specific range
    // Let's read around kbase + __DATA to find io_map entries
    // IODeviceMemory stores IOMemoryDescriptor objects with mapped addresses
    // Let's try reading from the PMGR driver's IODeviceMemory array

    // Alternative: use ioreg to get the PMGR address directly
    // The pmgr device tree node's 'reg' values are offsets within arm-io space
    // arm-io maps 0x200000000 phys. So reg offset 0x0E000000 -> phys 0x20E000000
    // The kernel maps this via ml_io_map at boot.
    // We need to find that mapping in the kernel's IO page tables.

    // Let's scan for the io_map result - typically 0xFFFFFFF0Fxxxxxxx on iOS 15
    // Try reading gIOKernelBase if it exists
    printf("\nScanning for PMGR VA in kernel memory...\n");
    // The io_map area is typically after the kernel's main segments
    // On A9 iOS 15, io mappings start around 0xFFFFFFF030000000+
    // Let's look for a u64 pair (0x20E000000, va) anywhere in __DATA
    uint64_t data_base = kb + 0x7DC000;
    found = 0;
    for (uint64_t off = 0; off < 0xC0000 && found < 5; off += 4096) {
        if (kread_fn(data_base + off, buf, 4096) != 0) continue;
        for (int j = 0; j < 4096 - 15; j += 8) {
            uint64_t v = *(uint64_t*)(buf + j);
            // IO-mapped VAs on this device are in 0xFFFFFFF030xxxxxx range
            // Check if any value maps to PMGR by checking phys = va - (gVirtBase - gPhysBase)
            // But that's only for DRAM. For IO, there's a separate mapping.
            // Let's just look for values near 0x20E000000
            if (v >= 0x20E000000ULL && v <= 0x20E100000ULL) {
                printf("  Phys PMGR ref at kaddr=0x%llX val=0x%llX\n",
                    (unsigned long long)(data_base + off + j), (unsigned long long)v);
                found++;
            }
        }
    }

done:
    IOObjectRelease(pmgr_svc);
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
clang -o /tmp/pmgr_reg /tmp/pmgr_reg.c -framework IOKit -framework CoreFoundation \
    -arch arm64 -target arm64-apple-ios15.0 -isysroot /usr/share/SDKs/iPhoneOS.sdk 2>&1
echo $?
ldid -S/tmp/ent.plist /tmp/pmgr_reg 2>&1
echo "run:"
/tmp/pmgr_reg
echo "exit: $?"

sec "DONE17"
