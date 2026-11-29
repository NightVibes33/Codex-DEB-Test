export PATH=/var/jb/usr/bin:/var/jb/usr/sbin:/var/jb/bin:/var/jb/sbin:/usr/bin:/usr/sbin:/bin:/sbin:$PATH
set +e
sec() { echo; echo "######## $* ########"; }

sec "IOKIT PMGR MAPPING"
cat > /tmp/iofind.c << 'SRC'
#include <stdio.h>
#include <stdint.h>
#include <string.h>
#include <unistd.h>
#include <dlfcn.h>
#include <IOKit/IOKitLib.h>
#include <CoreFoundation/CoreFoundation.h>

typedef int (*kbase_fn)(uint64_t *);
typedef int (*kread_fn)(uint64_t, void *, size_t);
typedef int (*kwrite_fn)(void *, uint64_t, size_t);

static kread_fn kr = NULL;
static kwrite_fn kw = NULL;

int main() {
    if (getuid()) return 1;

    /* Load libkrw */
    void *h = dlopen("/var/jb/usr/lib/libkrw-dopamine.dylib", RTLD_LAZY);
    if (!h) h = dlopen("/var/jb/usr/lib/libkrw.0.dylib", RTLD_LAZY);
    if (!h) { fprintf(stderr, "dlopen: %s\n", dlerror()); return 1; }
    kbase_fn kb = (kbase_fn)dlsym(h, "kbase");
    kr = (kread_fn)dlsym(h, "kread");
    kw = (kwrite_fn)dlsym(h, "kwrite");
    if (!kr) kr = (kread_fn)dlsym(h, "kreadbuf");
    if (!kw) kw = (kwrite_fn)dlsym(h, "kwritebuf");
    printf("krw: kb=%p kr=%p kw=%p\n", (void*)kb, (void*)kr, (void*)kw);

    uint64_t kbase; kb(&kbase);
    printf("kbase: 0x%llX\n", (unsigned long long)kbase);

    /* Use ioreg output from device tree to find PMGR mappings.
     * The PMGR reg property tells us the physical address.
     * The kernel's IOMemoryDescriptor objects hold the KV mapping.
     *
     * But we can use a simpler approach: scan the kernel's IO space
     * virtual address range. On XNU, ml_io_map creates mappings
     * starting from gIOKitPageableSpace (or similar).
     *
     * Alternative: just try known virtual address ranges for MMIO.
     * On iOS 15/A9, MMIO typically maps around 0xFFFFFFF030000000+.
     */

    /* From the candidate pair we found: virt=0xFFFFFFF030AD8000 paired with
     * phys=0x87D9FC000. This virt is in the IO map area.
     * PMGR phys=0x20E000000. Let's see if there's a consistent mapping.
     *
     * Actually, let's just try reading the ioreg to find the mapping.
     */

    /* Try to find PMGR via IORegistry */
    io_iterator_t iter;
    kern_return_t ret = IOServiceGetMatchingServices(kIOMasterPortDefault,
        IOServiceMatching("AppleARMPMGR"), &iter);
    printf("IOServiceGetMatchingServices(AppleARMPMGR): 0x%x\n", ret);

    io_service_t svc;
    while ((svc = IOIteratorNext(iter)) != 0) {
        io_name_t name;
        IORegistryEntryGetName(svc, name);
        printf("Found: %s\n", name);

        /* Get register-mapN properties for the mapping addresses */
        CFTypeRef prop;
        for (int i = 0; i < 4; i++) {
            char key[32];
            snprintf(key, sizeof(key), "IODeviceMemory");
            prop = IORegistryEntryCreateCFProperty(svc,
                CFStringCreateWithCString(NULL, key, kCFStringEncodingASCII), NULL, 0);
            if (prop) {
                printf("  Has %s\n", key);
                CFRelease(prop);
                break;
            }
        }

        /* Try to map the PMGR registers via IOKit userspace mapping */
        io_connect_t conn;
        ret = IOServiceOpen(svc, mach_task_self(), 0, &conn);
        printf("  IOServiceOpen: 0x%x conn=%u\n", ret, conn);

        IOObjectRelease(svc);
    }
    IOObjectRelease(iter);

    /* Try SGXGFX (GPU) */
    ret = IOServiceGetMatchingServices(kIOMasterPortDefault,
        IOServiceMatching("SGXGFX"), &iter);
    printf("\nIOServiceGetMatchingServices(SGXGFX): 0x%x\n", ret);
    while ((svc = IOIteratorNext(iter)) != 0) {
        io_name_t name;
        IORegistryEntryGetName(svc, name);
        printf("Found: %s\n", name);
        IOObjectRelease(svc);
    }
    IOObjectRelease(iter);

    /* Try a brute-force MMIO scan approach:
     * We know PMGR phys is 0x20E000000. The kernel maps IO pages sequentially.
     * Let's scan the virtual range we found (around 0xFFFFFFF030000000) for
     * a known PMGR signature. The first word at PMGR base is typically a
     * chip version register.
     *
     * From device tree: PMGR at arm-io + 0x0E000000, arm-io at 0x200000000
     * So PMGR phys = 0x20E000000
     *
     * Let's try scanning for MMIO mappings by probing.
     * We'll read around the virt address we found and look for the memory
     * clock register pattern.
     */
    printf("\nProbing IO virtual space...\n");

    /* The candidate pair was: phys=0x87D9FC000 virt=0xFFFFFFF030AD8000
     * This was likely a DRAM mapping, not IO.
     *
     * For IO mappings, XNU uses a different allocator. On iOS,
     * IO virtual addresses are typically in the range
     * 0xFFFFFFF0_20000000 - 0xFFFFFFF0_30000000 or similar.
     *
     * Let's try yet another approach: search the kernel for
     * the string "pmgr" or the PMGR driver's vtable, then find
     * the mapped address from there.
     */

    /* Simplest valid approach: use the DT reg property.
     * The PMGR DT node has reg = <phys_hi phys_lo size_hi size_lo>
     * We already know: phys=0x20E000000, size=0x80000
     *
     * XNU's ml_io_map maps this to kernel virtual space.
     * On A9 iOS 15, this mapping starts at a base determined
     * by the first IO map call.
     *
     * Let's find it by scanning for the kernproc value
     * (0xFFFFFFF01A486978 from dimentio) and working from there
     * to find kernel globals including the IO map base.
     */
    printf("kernproc=0xFFFFFFF01A486978 (from dimentio)\n");

    /* Read kernproc to verify */
    uint64_t kernproc_ptr;
    int r = kr(0xFFFFFFF01A486978ULL, &kernproc_ptr, 8);
    printf("*kernproc=0x%llX (r=%d)\n", (unsigned long long)kernproc_ptr, r);

    /* Scan nearby for other kernel globals */
    printf("\nKernel globals around kernproc:\n");
    for (int64_t off = -256; off <= 256; off += 8) {
        uint64_t addr = 0xFFFFFFF01A486978ULL + off;
        uint64_t val;
        r = kr(addr, &val, 8);
        if (r == 0 && val != 0) {
            printf("  0x%llX [+%lld]: 0x%llX\n",
                (unsigned long long)addr, (long long)off, (unsigned long long)val);
        }
    }

    return 0;
}
SRC
clang -O2 -framework IOKit -framework CoreFoundation -o /tmp/iofind /tmp/iofind.c 2>&1
echo "compile: $?"
ldid -S/tmp/ent.plist /tmp/iofind 2>&1
timeout 30 /tmp/iofind 2>&1
echo "exit: $?"

sec "DONE11"
