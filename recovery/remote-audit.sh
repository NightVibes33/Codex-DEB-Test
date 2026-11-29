export PATH=/var/jb/usr/bin:/var/jb/usr/sbin:/var/jb/bin:/var/jb/sbin:/usr/bin:/usr/sbin:/bin:/sbin:$PATH
set +e
sec() { echo; echo "######## $* ########"; }

sec "PHYSMEM CHECK"
ls -la /dev/kmem /dev/mem 2>&1
# Check for any physmem kext
kextstat 2>/dev/null | grep -i phys
# Check for Dopamine's krw channel
ls -la /var/jb/var/run/ 2>/dev/null | head
ls -la /var/run/ 2>/dev/null | head

sec "DIMENTIO DETAIL"
# Get dimentio's full help and test its read capability
strings /var/jb/usr/bin/dimentio 2>/dev/null | grep -iE 'read|dump|usage|help|r[0-9]' | head -20

sec "IOKit PHYSMAP"
cd /tmp
cat > physmap.c << 'CEOF'
#include <stdio.h>
#include <stdint.h>
#include <string.h>
#include <stdlib.h>
#include <unistd.h>
#include <mach/mach.h>
#include <IOKit/IOKitLib.h>
#include <CoreFoundation/CoreFoundation.h>
#include <sys/mman.h>
#include <fcntl.h>

// Try to map PMGR physical address via IOKit IOMemoryDescriptor
// or via /dev/mem

int main(void) {
    printf("uid=%d\n", getuid());
    fflush(stdout);

    // Method 1: /dev/mem
    int fd = open("/dev/mem", O_RDWR);
    printf("/dev/mem: fd=%d\n", fd);
    if (fd >= 0) {
        void *map = mmap(NULL, 0x1000, PROT_READ, MAP_SHARED, fd, 0x20E000000ULL);
        printf("mmap PMGR: %p\n", map);
        if (map != MAP_FAILED) {
            uint32_t val;
            memcpy(&val, map, 4);
            printf("PMGR[0] = 0x%08X\n", val);
        }
        close(fd);
    }

    // Method 2: IOKit IODeviceMemory - try getting ApplePMGR's mapped memory
    printf("\n=== IOKit ApplePMGR ===\n");
    fflush(stdout);

    // Try to find the PMGR kext's IOService and get its memory mapping
    CFMutableDictionaryRef match;
    io_iterator_t iter;
    kern_return_t kr;

    // Search for AppleS8000PMGR or any PMGR IOService
    const char *classes[] = {
        "AppleARMPMGR", "AppleS8000PMGR", "ApplePMGR",
        "AppleARMIO", NULL
    };
    for (int i = 0; classes[i]; i++) {
        match = IOServiceMatching(classes[i]);
        if (!match) continue;
        kr = IOServiceGetMatchingServices(0, match, &iter);
        if (kr != KERN_SUCCESS) continue;
        io_service_t svc = IOIteratorNext(iter);
        if (svc) {
            io_name_t name;
            IORegistryEntryGetName(svc, name);
            printf("Found %s: %s\n", classes[i], name);

            // Try to open a user client
            io_connect_t conn = 0;
            kr = IOServiceOpen(svc, mach_task_self(), 0, &conn);
            printf("  IOServiceOpen: kr=%d conn=%u\n", kr, conn);

            if (conn) {
                // Try to map memory
                mach_vm_address_t addr = 0;
                mach_vm_size_t size = 0;
                // Use IOConnectMapMemory
                // extern kern_return_t IOConnectMapMemory64(...)
                // Not available in headers, declare manually
            }
            IOObjectRelease(svc);
        }
        IOObjectRelease(iter);
    }

    // Method 3: Use IODeviceMemory approach
    // Create an IOMemoryDescriptor for physical address and map it
    printf("\n=== Direct PMGR register access via IOKit properties ===\n");
    fflush(stdout);

    // Look for AppleARMPE or arm-io in IOService plane
    match = IOServiceMatching("AppleARMIODevice");
    kr = IOServiceGetMatchingServices(0, match, &iter);
    if (kr == KERN_SUCCESS) {
        io_service_t svc;
        while ((svc = IOIteratorNext(iter))) {
            io_name_t name;
            IORegistryEntryGetName(svc, name);
            if (strcmp(name, "pmgr") == 0) {
                printf("PMGR IOService found\n");
                // Walk up to find parent IOService provider
                io_registry_entry_t parent;
                kr = IORegistryEntryGetParentEntry(svc, kIOServicePlane, &parent);
                if (kr == KERN_SUCCESS) {
                    io_name_t pname;
                    IORegistryEntryGetName(parent, pname);
                    printf("PMGR parent: %s\n", pname);
                    IOObjectRelease(parent);
                }

                // Try to get PMGR's IODeviceMemory
                io_connect_t conn = 0;
                kr = IOServiceOpen(svc, mach_task_self(), 0, &conn);
                printf("PMGR IOServiceOpen: kr=%d conn=%u\n", kr, conn);
                fflush(stdout);
            }
            IOObjectRelease(svc);
        }
        IOObjectRelease(iter);
    }

    // Method 4: Use AppleARMPE IODeviceMemory (this is what checkra1n/palera1n use)
    printf("\n=== AppleARMPE ===\n");
    match = IOServiceMatching("AppleARMPE");
    if (match) {
        kr = IOServiceGetMatchingServices(0, match, &iter);
        if (kr == KERN_SUCCESS) {
            io_service_t svc = IOIteratorNext(iter);
            if (svc) {
                io_name_t name;
                IORegistryEntryGetName(svc, name);
                printf("Found: %s\n", name);
                io_connect_t conn = 0;
                kr = IOServiceOpen(svc, mach_task_self(), 0, &conn);
                printf("IOServiceOpen: kr=%d conn=%u\n", kr, conn);
                IOObjectRelease(svc);
            }
            IOObjectRelease(iter);
        }
    }

    printf("\nDONE\n");
    return 0;
}
CEOF

clang -o /tmp/physmap /tmp/physmap.c -framework IOKit -framework CoreFoundation -arch arm64 2>&1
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
        <string>AppleARMPEUserClient</string>
    </array>
</dict>
</plist>
EEOF
ldid -S/tmp/ent.plist /tmp/physmap 2>&1
echo "run:"
timeout 15 /tmp/physmap 2>&1
echo "exit: $?"

sec "DONE28"
