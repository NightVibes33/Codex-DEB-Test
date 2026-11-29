export PATH=/var/jb/usr/bin:/var/jb/usr/sbin:/var/jb/bin:/var/jb/sbin:/usr/bin:/usr/sbin:/bin:/sbin:$PATH
set +e
sec() { echo; echo "######## $* ########"; }

sec "IOKIT PMGR V2"
cat > /tmp/iofind2.c << 'SRC'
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

int main() {
    if (getuid()) return 1;
    void *h = dlopen("/var/jb/usr/lib/libkrw-dopamine.dylib", RTLD_LAZY);
    if (!h) h = dlopen("/var/jb/usr/lib/libkrw.0.dylib", RTLD_LAZY);
    if (!h) { fprintf(stderr, "dlopen: %s\n", dlerror()); return 1; }
    kbase_fn kb = (kbase_fn)dlsym(h, "kbase");
    kread_fn kr = (kread_fn)dlsym(h, "kread");
    if (!kr) kr = (kread_fn)dlsym(h, "kreadbuf");
    if (!kb || !kr) return 1;
    uint64_t kbase; kb(&kbase);
    printf("kbase: 0x%llX\n", (unsigned long long)kbase);

    /* Use 0 instead of kIOMasterPortDefault on iOS */
    mach_port_t master = 0;

    /* Find AppleARMPMGR */
    io_iterator_t iter;
    kern_return_t ret = IOServiceGetMatchingServices(master,
        IOServiceMatching("AppleARMPMGR"), &iter);
    printf("AppleARMPMGR: 0x%x\n", ret);
    io_service_t svc;
    while ((svc = IOIteratorNext(iter)) != 0) {
        io_name_t name;
        IORegistryEntryGetName(svc, name);
        printf("  %s\n", name);
        IOObjectRelease(svc);
    }
    IOObjectRelease(iter);

    /* Find AppleS8000CLPC (clock controller) */
    ret = IOServiceGetMatchingServices(master,
        IOServiceMatching("AppleS8000CLPC"), &iter);
    printf("AppleS8000CLPC: 0x%x\n", ret);
    while ((svc = IOIteratorNext(iter)) != 0) {
        io_name_t name; IORegistryEntryGetName(svc, name);
        printf("  %s\n", name);
        IOObjectRelease(svc);
    }
    IOObjectRelease(iter);

    /* Try IOGPU or AGX */
    const char *classes[] = {"AGXAccelerator", "IOGPU", "IOGPUDevice",
        "AGXFamilyAccelerator", "SGXGFX", "IOAccelerator", NULL};
    for (int i = 0; classes[i]; i++) {
        ret = IOServiceGetMatchingServices(master,
            IOServiceMatching(classes[i]), &iter);
        if (ret == 0) {
            while ((svc = IOIteratorNext(iter)) != 0) {
                io_name_t name; IORegistryEntryGetName(svc, name);
                printf("GPU class %s: %s\n", classes[i], name);
                IOObjectRelease(svc);
            }
            IOObjectRelease(iter);
        }
    }

    /* Get ALL IO services and find PMGR-related ones */
    printf("\nSearching all IOService entries for PMGR/GPU...\n");
    ret = IOServiceGetMatchingServices(master,
        IOServiceMatching("IOService"), &iter);
    int svc_count = 0;
    while ((svc = IOIteratorNext(iter)) != 0) {
        io_name_t name, cls;
        IORegistryEntryGetName(svc, name);
        IOObjectGetClass(svc, cls);
        if (strstr(name, "pmgr") || strstr(name, "PMGR") ||
            strstr(name, "gpu") || strstr(name, "GPU") ||
            strstr(name, "GFX") || strstr(name, "gfx") ||
            strstr(name, "AGX") || strstr(name, "agx") ||
            strstr(cls, "PMGR") || strstr(cls, "GPU") ||
            strstr(cls, "AGX") || strstr(cls, "GFX")) {
            printf("  name=%s class=%s\n", name, cls);
        }
        svc_count++;
        IOObjectRelease(svc);
    }
    IOObjectRelease(iter);
    printf("Total services scanned: %d\n", svc_count);

    /* Now: use kread to find the gIOKitPageMap or similar.
     * On XNU, ml_io_map creates wired kernel mappings for IO registers.
     * These are tracked in the kernel's pmap.
     *
     * Key insight: the PMGR driver (AppleARMPMGR) stores the mapped
     * virtual base in its instance variables. If we find the IOService
     * object in kernel memory, we can read its ivar for the MMIO base.
     *
     * But there's an even simpler approach using the kernel's
     * boot_args structure. On A9, the gPhysBase IS in __DATA,
     * but maybe with an unexpected alignment or the variables
     * are split (not adjacent).
     *
     * Let's search for gPhysBase alone (not paired with gVirtBase):
     */
    printf("\nSearching for standalone gPhysBase candidates in __DATA...\n");
    uint64_t data_start = kbase + 0x7DC000;
    uint64_t data_end = data_start + 0xA8000;
    int count = 0;
    for (uint64_t a = data_start; a < data_end; a += 8) {
        uint64_t v;
        if (kr(a, &v, 8)) continue;
        /* gPhysBase is page-aligned, in DRAM range, typically 0x800000000-0x880000000 */
        if (v >= 0x800000000ULL && v < 0x880000000ULL && !(v & 0x3FFF)) {
            printf("  [+0x%llX] = 0x%llX", (unsigned long long)(a-kbase), (unsigned long long)v);
            /* Check next 8 bytes for potential gVirtBase */
            uint64_t v2;
            if (kr(a+8, &v2, 8) == 0 && v2 >= 0xFFFFFFF000000000ULL) {
                printf(" next=0x%llX (possible gVirtBase!)", (unsigned long long)v2);
            }
            /* Check previous 8 bytes */
            uint64_t vp;
            if (kr(a-8, &vp, 8) == 0 && vp >= 0xFFFFFFF000000000ULL && !(vp & 0x3FFF)) {
                printf(" prev=0x%llX (possible gVirtBase!)", (unsigned long long)vp);
            }
            printf("\n");
            count++;
            if (count > 30) break;
        }
    }
    printf("Found %d candidates\n", count);

    return 0;
}
SRC
clang -O2 -framework IOKit -framework CoreFoundation -o /tmp/iofind2 /tmp/iofind2.c 2>&1
echo "compile: $?"
ldid -S/tmp/ent.plist /tmp/iofind2 2>&1
timeout 60 /tmp/iofind2 2>&1
echo "exit: $?"

sec "DONE12"
