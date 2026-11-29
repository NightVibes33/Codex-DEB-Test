export PATH=/var/jb/usr/bin:/var/jb/usr/sbin:/var/jb/bin:/var/jb/sbin:/usr/bin:/usr/sbin:/bin:/sbin:$PATH
set +e
sec() { echo; echo "######## $* ########"; }

sec "MACH KREAD"
cd /tmp
cat > mkread.c << 'CEOF'
#include <stdio.h>
#include <stdint.h>
#include <string.h>
#include <stdlib.h>
#include <unistd.h>
#include <mach/mach.h>

// mach_vm.h is blocked on iOS, declare manually
extern kern_return_t mach_vm_read_overwrite(vm_map_t, uint64_t, uint64_t, uint64_t, uint64_t*);

// Known from dimentio
#define KBASE 0xFFFFFFF01A35C000ULL

int kread_mach(mach_port_t tp, uint64_t addr, void *buf, size_t len) {
    mach_vm_size_t outsize = 0;
    kern_return_t kr = mach_vm_read_overwrite(tp, addr, len, (mach_vm_address_t)buf, &outsize);
    return (kr == KERN_SUCCESS && outsize == len) ? 0 : -1;
}

int main(void) {
    // Method 1: task_for_pid(0) - get kernel task
    mach_port_t kernel_task = MACH_PORT_NULL;
    kern_return_t kr;

    printf("pid=%d uid=%d\n", getpid(), getuid());
    fflush(stdout);

    kr = task_for_pid(mach_task_self(), 0, &kernel_task);
    printf("task_for_pid(0): kr=%d port=%u\n", kr, kernel_task);
    fflush(stdout);

    if (kr != KERN_SUCCESS || kernel_task == MACH_PORT_NULL) {
        // Method 2: Try host_get_special_port
        mach_port_t host = mach_host_self();
        kr = host_get_special_port(host, HOST_LOCAL_NODE, 4, &kernel_task);
        printf("host_get_special_port(4): kr=%d port=%u\n", kr, kernel_task);
        fflush(stdout);
    }

    if (kernel_task == MACH_PORT_NULL) {
        printf("Cannot get kernel task port\n");
        return 1;
    }

    // Verify by reading Mach-O magic at kbase
    uint32_t magic = 0;
    int ret = kread_mach(kernel_task, KBASE, &magic, 4);
    printf("kread(KBASE) ret=%d magic=0x%X\n", ret, magic);
    fflush(stdout);

    if (magic != 0xFEEDFACF) {
        printf("Wrong magic or kread failed\n");
        // Try with KSLR slide variants
        return 1;
    }

    printf("KERNEL READ WORKS!\n");
    fflush(stdout);

    // Read gPhysBase/gVirtBase
    uint64_t pair[2] = {0};
    kread_mach(kernel_task, KBASE + 0x7E40D8, pair, 16);
    printf("gPhysBase=0x%llX gVirtBase=0x%llX\n",
        (unsigned long long)pair[0], (unsigned long long)pair[1]);
    fflush(stdout);

    // Scan __DATA for PMGR 0x20E000000
    printf("\n=== Scan for PMGR 0x20E000000 ===\n");
    uint64_t data_base = KBASE + 0x7DC000;
    uint8_t page[4096];
    int found = 0;
    for (uint64_t off = 0; off < 0xA8000 && found < 10; off += 4096) {
        if (kread_mach(kernel_task, data_base + off, page, 4096) != 0) continue;
        for (int j = 0; j <= 4096 - 8; j += 8) {
            uint64_t val;
            memcpy(&val, page + j, 8);
            if (val == 0x20E000000ULL) {
                uint64_t addr = data_base + off + j;
                printf("PMGR at 0x%llX\n", (unsigned long long)addr);
                uint64_t ctx[8];
                kread_mach(kernel_task, addr - 32, ctx, 64);
                for (int k = 0; k < 8; k++)
                    printf("  [%+d] 0x%llX%s\n", (k-4)*8,
                        (unsigned long long)ctx[k], k==4?" <--":"");
                found++;
                fflush(stdout);
            }
        }
    }

    // Scan for IO VAs
    printf("\n=== Scan for IO VAs (0xFFFFFFF03x) ===\n");
    int io = 0;
    for (uint64_t off = 0; off < 0xA8000 && io < 50; off += 4096) {
        if (kread_mach(kernel_task, data_base + off, page, 4096) != 0) continue;
        for (int j = 0; j <= 4096 - 8; j += 8) {
            uint64_t val;
            memcpy(&val, page + j, 8);
            if (val >= 0xFFFFFFF030000000ULL && val < 0xFFFFFFF040000000ULL) {
                printf("  0x%llX -> 0x%llX\n",
                    (unsigned long long)(data_base + off + j), (unsigned long long)val);
                io++;
            }
        }
    }

    // Also PRELINK_DATA
    printf("\n=== PRELINK_DATA PMGR scan ===\n");
    uint64_t pld = 0xFFFFFFF01ACF8000ULL;
    for (uint64_t off = 0; off < 0x140000; off += 4096) {
        if (kread_mach(kernel_task, pld + off, page, 4096) != 0) continue;
        for (int j = 0; j <= 4096 - 8; j += 8) {
            uint64_t val;
            memcpy(&val, page + j, 8);
            if (val == 0x20E000000ULL) {
                uint64_t addr = pld + off + j;
                printf("PMGR at 0x%llX\n", (unsigned long long)addr);
                uint64_t ctx[8];
                kread_mach(kernel_task, addr - 32, ctx, 64);
                for (int k = 0; k < 8; k++)
                    printf("  [%+d] 0x%llX%s\n", (k-4)*8,
                        (unsigned long long)ctx[k], k==4?" <--":"");
                found++;
                fflush(stdout);
            }
        }
    }

    // PRELINK_DATA IO VAs
    printf("\n=== PRELINK_DATA IO VAs ===\n");
    for (uint64_t off = 0; off < 0x140000 && io < 100; off += 4096) {
        if (kread_mach(kernel_task, pld + off, page, 4096) != 0) continue;
        for (int j = 0; j <= 4096 - 8; j += 8) {
            uint64_t val;
            memcpy(&val, page + j, 8);
            if (val >= 0xFFFFFFF030000000ULL && val < 0xFFFFFFF040000000ULL) {
                printf("  0x%llX -> 0x%llX\n",
                    (unsigned long long)(pld + off + j), (unsigned long long)val);
                io++;
            }
        }
    }

    printf("\nTotals: PMGR refs=%d IO VAs=%d\n", found, io);
    printf("kwrite test: ");
    // Check if kwrite works (don't actually write)
    uint8_t test[1];
    mach_vm_size_t os = 0;
    kr = mach_vm_read_overwrite(kernel_task, KBASE, 1, (mach_vm_address_t)test, &os);
    printf("read OK, ");
    // vm_write needs vm_protect first
    printf("kwrite will need vm_protect\n");

    printf("\nDONE\n");
    return 0;
}
CEOF

clang -o /tmp/mkread /tmp/mkread.c -arch arm64 2>&1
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
ldid -S/tmp/ent.plist /tmp/mkread 2>&1
echo "run:"
timeout 60 /tmp/mkread 2>&1
echo "exit: $?"

sec "DONE25"
