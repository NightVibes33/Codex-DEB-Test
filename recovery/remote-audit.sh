export PATH=/var/jb/usr/bin:/var/jb/usr/sbin:/var/jb/bin:/var/jb/sbin:/usr/bin:/usr/sbin:/bin:/sbin:$PATH
set +e
sec() { echo; echo "######## $* ########"; }

sec "SYSROOT DIAG"
echo "SDK paths:"
ls -d /usr/share/SDKs/* 2>&1 || echo "no /usr/share/SDKs"
ls -d /var/jb/usr/share/SDKs/* 2>&1 || echo "no /var/jb/usr/share/SDKs"
echo "stdio.h locations:"
find /usr /var/jb/usr -name "stdio.h" -maxdepth 6 2>/dev/null | head -10
echo "clang version:"
clang --version 2>&1 | head -3
echo "clang search dirs:"
echo | clang -E -v - 2>&1 | grep -A20 'search starts here' | head -25

sec "PMGR REG DUMP"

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

    CFTypeRef regRef = IORegistryEntryCreateCFProperty(pmgr_svc, CFSTR("reg"), kCFAllocatorDefault, 0);
    if (!regRef) { printf("no reg property\n"); IOObjectRelease(pmgr_svc); return 1; }

    if (CFGetTypeID(regRef) == CFDataGetTypeID()) {
        CFDataRef data = (CFDataRef)regRef;
        CFIndex len = CFDataGetLength(data);
        const uint8_t *bytes = CFDataGetBytePtr(data);
        printf("reg: %ld bytes\n", (long)len);

        printf("RAW: ");
        for (CFIndex i = 0; i < len; i++) printf("%02X", bytes[i]);
        printf("\n");

        int entries = (int)(len / 16);
        printf("Entries: %d\n", entries);
        for (int i = 0; i < entries; i++) {
            uint32_t *p = (uint32_t*)(bytes + i * 16);
            uint64_t addr = ((uint64_t)p[1] << 32) | p[0];
            uint64_t size = ((uint64_t)p[3] << 32) | p[2];
            printf("  [%2d] phys=0x%llX size=0x%llX\n", i, (unsigned long long)addr, (unsigned long long)size);
            if (addr >= 0x200000000ULL && addr < 0x220000000ULL) {
                printf("       *** PMGR CANDIDATE (arm-io range) ***\n");
            }
        }
    }
    CFRelease(regRef);

    // Get ranges from parent
    io_registry_entry_t parent = 0;
    IORegistryEntryGetParentEntry(pmgr_svc, kIOServicePlane, &parent);
    if (parent) {
        io_name_t pname;
        IORegistryEntryGetName(parent, pname);
        printf("\nParent: %s\n", pname);
        CFTypeRef rangesRef = IORegistryEntryCreateCFProperty(parent, CFSTR("ranges"), kCFAllocatorDefault, 0);
        if (rangesRef && CFGetTypeID(rangesRef) == CFDataGetTypeID()) {
            CFDataRef rd = (CFDataRef)rangesRef;
            CFIndex rlen = CFDataGetLength(rd);
            const uint8_t *rb = CFDataGetBytePtr(rd);
            printf("ranges: %ld bytes\n", (long)rlen);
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

    // libkrw scan
    void *krw = dlopen("/var/jb/usr/lib/libkrw-dopamine.dylib", RTLD_NOW);
    if (!krw) { printf("\nlibkrw: %s\n", dlerror()); goto done; }
    uint64_t (*kbase_fn)(void) = dlsym(krw, "kbase");
    int (*kread_fn)(uint64_t, void*, size_t) = dlsym(krw, "kread");
    if (!kbase_fn || !kread_fn) { printf("kbase/kread not found\n"); goto done; }

    uint64_t kb = kbase_fn();
    printf("\nkbase: 0x%llX\n", (unsigned long long)kb);

    // Check gPhysBase/gVirtBase
    printf("\nChecking gPhysBase at kbase+0x7E40D8...\n");
    uint64_t pair[2];
    if (kread_fn(kb + 0x7E40D8, pair, 16) == 0) {
        printf("  gPhysBase=0x%llX gVirtBase=0x%llX\n",
            (unsigned long long)pair[0], (unsigned long long)pair[1]);
    }

    // Scan __DATA for PMGR phys refs
    printf("\nScanning __DATA for 0x20E000000...\n");
    uint64_t data_start = kb + 0x7DC000;
    uint8_t buf[4096];
    int found = 0;
    for (uint64_t off = 0; off < 0xC0000 && found < 20; off += 4096) {
        if (kread_fn(data_start + off, buf, 4096) != 0) continue;
        for (int j = 0; j < 4096 - 7; j += 8) {
            uint64_t val = *(uint64_t*)(buf + j);
            if (val >= 0x20E000000ULL && val <= 0x20E100000ULL) {
                printf("  ref at 0x%llX: 0x%llX\n",
                    (unsigned long long)(data_start + off + j), (unsigned long long)val);
                if (j + 8 < 4096) {
                    uint64_t next = *(uint64_t*)(buf + j + 8);
                    printf("    next: 0x%llX\n", (unsigned long long)next);
                }
                if (j >= 8) {
                    uint64_t prev = *(uint64_t*)(buf + j - 8);
                    printf("    prev: 0x%llX\n", (unsigned long long)prev);
                }
                found++;
            }
        }
    }
    if (!found) printf("  None found\n");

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

# Try multiple compile strategies
COMPILED=0

# Strategy 1: with known sysroot
if [ -d /usr/share/SDKs/iPhoneOS.sdk ]; then
    echo "compile: strategy 1 (sysroot)"
    clang -o /tmp/pmgr_reg /tmp/pmgr_reg.c -framework IOKit -framework CoreFoundation \
        -arch arm64 -target arm64-apple-ios15.0 -isysroot /usr/share/SDKs/iPhoneOS.sdk 2>&1
    [ $? -eq 0 ] && COMPILED=1
fi

# Strategy 2: without sysroot at all
if [ $COMPILED -eq 0 ]; then
    echo "compile: strategy 2 (no sysroot)"
    clang -o /tmp/pmgr_reg /tmp/pmgr_reg.c -framework IOKit -framework CoreFoundation \
        -arch arm64 2>&1
    [ $? -eq 0 ] && COMPILED=1
fi

# Strategy 3: explicit include paths
if [ $COMPILED -eq 0 ]; then
    echo "compile: strategy 3 (explicit includes)"
    CLANG_INC=$(clang -print-resource-dir 2>/dev/null)/include
    clang -o /tmp/pmgr_reg /tmp/pmgr_reg.c -framework IOKit -framework CoreFoundation \
        -arch arm64 -I/var/jb/usr/include -I"$CLANG_INC" 2>&1
    [ $? -eq 0 ] && COMPILED=1
fi

# Strategy 4: find any sysroot
if [ $COMPILED -eq 0 ]; then
    echo "compile: strategy 4 (find sysroot)"
    SYSROOT=$(find / -name "iPhoneOS.sdk" -type d -maxdepth 6 2>/dev/null | head -1)
    if [ -n "$SYSROOT" ]; then
        echo "Found sysroot: $SYSROOT"
        clang -o /tmp/pmgr_reg /tmp/pmgr_reg.c -framework IOKit -framework CoreFoundation \
            -arch arm64 -target arm64-apple-ios15.0 -isysroot "$SYSROOT" 2>&1
        [ $? -eq 0 ] && COMPILED=1
    else
        echo "No iPhoneOS.sdk found anywhere"
    fi
fi

echo "compiled: $COMPILED"

if [ $COMPILED -eq 1 ]; then
    ldid -S/tmp/ent.plist /tmp/pmgr_reg 2>&1
    echo "run:"
    /tmp/pmgr_reg
    echo "exit: $?"
else
    echo "ALL COMPILE STRATEGIES FAILED"
fi

sec "DONE18"
