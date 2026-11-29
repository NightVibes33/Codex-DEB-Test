export PATH=/var/jb/usr/bin:/var/jb/usr/sbin:/var/jb/bin:/var/jb/sbin:/usr/bin:/usr/sbin:/bin:/sbin:$PATH
set +e
sec() { echo; echo "######## $* ########"; }

sec "DEPLOY64: steal dimentio's tfp0 for MMIO access"

cat > /tmp/oc64.c << 'CEOF'
#include <stdio.h>
#include <mach/mach.h>
#include <stdint.h>
#include <unistd.h>
#include <fcntl.h>
#include <dlfcn.h>
#include <stdlib.h>
#include <string.h>
#include <mach-o/dyld.h>

static int g_fd = -1;
static mach_port_t g_tfp0 = MACH_PORT_NULL;

// Scan loaded images for mach ports that can read kernel memory
static void find_tfp0(void) {
    uint32_t count = _dyld_image_count();
    dprintf(g_fd, "dyld images: %d\n", count);

    for (uint32_t i = 0; i < count; i++) {
        const char *name = _dyld_get_image_name(i);
        intptr_t slide = _dyld_get_image_vmaddr_slide(i);
        const struct mach_header_64 *mh = (void*)_dyld_get_image_header(i);

        if (!mh || !name) continue;
        // Only scan dimentio and libdimentio
        if (!strstr(name, "dimentio") && !strstr(name, "libdimentio")) continue;

        dprintf(g_fd, "Scanning: %s (slide=0x%lx)\n", name, (unsigned long)slide);

        // Find __DATA segment
        uint64_t offset = sizeof(struct mach_header_64);
        for (uint32_t c = 0; c < mh->ncmds; c++) {
            struct load_command *lc = (void*)((uint8_t*)mh + offset);
            if (lc->cmd == 0x19) { // LC_SEGMENT_64
                struct segment_command_64 *seg = (void*)lc;
                if (strcmp(seg->segname, "__DATA") == 0) {
                    uint64_t data_start = seg->vmaddr + slide;
                    uint64_t data_size = seg->vmsize;
                    dprintf(g_fd, "  __DATA: 0x%llx - 0x%llx (%lld bytes)\n",
                            (unsigned long long)data_start,
                            (unsigned long long)(data_start + data_size),
                            (long long)data_size);

                    // Scan for Mach port values (small positive integers in port range)
                    // tfp0 would be a 32-bit mach_port_t value
                    uint32_t *scan = (uint32_t*)data_start;
                    uint32_t nwords = (uint32_t)(data_size / 4);

                    for (uint32_t w = 0; w < nwords; w++) {
                        uint32_t val = scan[w];
                        // Mach ports are typically small-ish positive numbers
                        // with specific bit patterns (low bits indicate right type)
                        // Port names: bits [31:8] = index, bits [7:4] = gen, bits [3:0] = type
                        // Type 2 = send right, type 3 = receive right
                        if (val >= 0x100 && val <= 0x20000 && (val & 0x3) != 0) {
                            // Test this potential port with vm_read_overwrite
                            uint64_t kval = 0;
                            vm_size_t sz = 8;
                            kern_return_t kr = vm_read_overwrite(val,
                                0xFFFFFFF01A35C000ULL, 8, (vm_address_t)&kval, &sz);
                            if (kr == 0 && kval == 0x100000cfeedfacfULL) {
                                dprintf(g_fd, "  FOUND tfp0=0x%x at offset 0x%x! kval=0x%llx\n",
                                        val, w*4, (unsigned long long)kval);
                                g_tfp0 = val;
                                return;
                            }
                        }
                    }
                }
            }
            offset += lc->cmdsize;
        }
    }

    // Also check the main binary's ipc space for ports
    // Try the dimentio binary's known port (from output: host = 0xC0B)
    // The kernel task port would be in the same port space
    mach_port_t host = mach_host_self();
    dprintf(g_fd, "host_self=0x%x\n", host);

    // Scan nearby port numbers
    for (mach_port_t p = 0x103; p < host + 0x1000; p += 4) {
        if (p == host || p == mach_task_self()) continue;
        uint64_t kval = 0;
        vm_size_t sz = 8;
        kern_return_t kr = vm_read_overwrite(p,
            0xFFFFFFF01A35C000ULL, 8, (vm_address_t)&kval, &sz);
        if (kr == 0 && kval == 0x100000cfeedfacfULL) {
            dprintf(g_fd, "FOUND tfp0=0x%x (brute) kval=0x%llx\n",
                    p, (unsigned long long)kval);
            g_tfp0 = p;
            return;
        }
    }

    dprintf(g_fd, "tfp0 not found\n");
}

static void oc_atexit(void) {
    g_fd = open("/var/jb/oc_result.txt", O_WRONLY|O_CREAT|O_TRUNC, 0644);
    if (g_fd < 0) return;

    dprintf(g_fd, "=== DEPLOY64 (pid=%d) ===\n", getpid());

    find_tfp0();

    if (g_tfp0 == MACH_PORT_NULL) {
        dprintf(g_fd, "No tfp0 found\n");
        close(g_fd);
        return;
    }

    dprintf(g_fd, "\n=== MMIO ACCESS via tfp0=0x%x ===\n", g_tfp0);

    // Read PMGR registers via vm_read_overwrite
    // First need to find the PMGR virtual address
    // Let's try reading via the IO virtual mapping we found earlier
    // Or try direct page table walk

    // First, let's check: does vm_read_overwrite work for the IO pair we found?
    // IO pair: phys=0x200000000, virt=0xfffffff0c0458000
    // PMGR would be at 0xfffffff0c0458000 + 0x0E000000 = 0xfffffff0ce458000

    uint64_t test_addrs[] = {
        0xFFFFFFF0CE458000ULL, // from IO pair
        // Try ranges near kernel memory
    };

    for (int i = 0; i < 1; i++) {
        uint64_t v = 0;
        vm_size_t sz = 8;
        kern_return_t kr = vm_read_overwrite(g_tfp0, test_addrs[i], 8, (vm_address_t)&v, &sz);
        dprintf(g_fd, "vm_read(0x%llx): kr=%d v=0x%llx\n",
                (unsigned long long)test_addrs[i], kr, (unsigned long long)v);
    }

    // Smart approach: use the page table to find MMIO mappings
    // Find TTBR1 by looking for cpu_data->cpu_ttep
    // The kernel task's pmap contains the TTBR1 value

    // kernproc = 0xFFFFFFF01A486978
    // From kernproc, we can find the kernel task
    // proc->task is at offset 16 on this kernel
    uint64_t kernproc = 0xFFFFFFF01A486978ULL;
    uint64_t v = 0;
    vm_size_t sz = 8;

    // Read a few fields around kernproc to find the task
    dprintf(g_fd, "\nKernel proc fields:\n");
    for (int off = 0; off <= 0x40; off += 8) {
        vm_read_overwrite(g_tfp0, kernproc + off, 8, (vm_address_t)&v, &sz);
        dprintf(g_fd, "  kernproc+0x%02x = 0x%llx\n", off, (unsigned long long)v);
    }

    // kernel_task is typically at offset 0x10 from kernproc
    uint64_t kernel_task = 0;
    vm_read_overwrite(g_tfp0, kernproc + 0x10, 8, (vm_address_t)&kernel_task, &sz);
    dprintf(g_fd, "\nkernel_task = 0x%llx\n", (unsigned long long)kernel_task);

    if (kernel_task && (kernel_task >> 32) >= 0xFFFFFFF0) {
        // From task, find pmap
        // task->map is at some offset, map->pmap is at some offset
        // Let's dump task fields to find the map
        dprintf(g_fd, "Task fields:\n");
        for (int off = 0; off <= 0x100; off += 8) {
            vm_read_overwrite(g_tfp0, kernel_task + off, 8, (vm_address_t)&v, &sz);
            if (v && (v >> 32) >= 0xFFFFFFF0)
                dprintf(g_fd, "  task+0x%02x = 0x%llx\n", off, (unsigned long long)v);
        }
    }

    // Meanwhile, try brute-force IO mapping discovery
    // The PMGR PS_* registers have a characteristic pattern:
    // - Non-zero values (device power states)
    // - Bit patterns with specific fields
    // Let's try scanning the address space above the physmap
    // gVirtBase+2GB = 0xFFFFFFF0B0AD8000
    // IO mappings are typically above this

    dprintf(g_fd, "\nScanning for PMGR beyond physmap...\n");
    uint64_t scan_base = 0xFFFFFFF0B0000000ULL;
    uint64_t scan_end = 0xFFFFFFF110000000ULL;
    uint64_t step = 0x1000000; // 16MB steps

    for (uint64_t addr = scan_base; addr < scan_end; addr += step) {
        uint32_t val32 = 0;
        vm_size_t s4 = 4;
        kern_return_t kr = vm_read_overwrite(g_tfp0, addr, 4, (vm_address_t)&val32, &s4);
        if (kr == 0 && val32 != 0) {
            // Found non-zero readable memory above physmap
            // Check if it looks like PMGR by reading a few registers
            uint32_t v2 = 0, v3 = 0, v4 = 0;
            vm_read_overwrite(g_tfp0, addr + 0x1000, 4, (vm_address_t)&v2, &s4);
            vm_read_overwrite(g_tfp0, addr + 0x2000, 4, (vm_address_t)&v3, &s4);
            vm_read_overwrite(g_tfp0, addr + 0x10000, 4, (vm_address_t)&v4, &s4);
            dprintf(g_fd, "  0x%llx: [0]=0x%x [0x1000]=0x%x [0x2000]=0x%x [0x10000]=0x%x\n",
                    (unsigned long long)addr, val32, v2, v3, v4);
        }
    }

    dprintf(g_fd, "\n=== DONE ===\n");
    close(g_fd);
}

__attribute__((constructor))
void oc_start(void) {
    atexit(oc_atexit);
}
CEOF

clang -shared -o /tmp/oc64.dylib /tmp/oc64.c -arch arm64 \
  -Wno-deprecated-declarations -O2 2>&1
echo "compile=$?"

cat > /tmp/ent.plist << 'ENTEOF'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>platform-application</key>
    <true/>
    <key>com.apple.private.security.container-required</key>
    <false/>
    <key>get-task-allow</key>
    <true/>
    <key>task_for_pid-allow</key>
    <true/>
    <key>com.apple.system-task-ports</key>
    <true/>
</dict>
</plist>
ENTEOF

ldid -S/tmp/ent.plist /tmp/oc64.dylib 2>&1
echo "sign=$?"
cp /tmp/oc64.dylib /var/jb/oc64.dylib
rm -f /var/jb/oc_result.txt

sec "RUNNING"
DYLD_INSERT_LIBRARIES=/var/jb/oc64.dylib /var/jb/usr/bin/dimentio 2>&1
echo "exit=$?"

sec "RESULTS"
cat /var/jb/oc_result.txt 2>/dev/null || echo "(no result)"

sec "DONE64"
