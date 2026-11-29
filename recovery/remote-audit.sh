export PATH=/var/jb/usr/bin:/var/jb/usr/sbin:/var/jb/bin:/var/jb/sbin:/usr/bin:/usr/sbin:/bin:/sbin:$PATH
set +e
sec() { echo; echo "######## $* ########"; }

sec "DEPLOY53: FIND KERNEL TASK AMONG PROCESSOR_SET_TASKS"

cd /tmp

cat > /tmp/ent.plist << 'ENTEOF'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>get-task-allow</key>
    <true/>
    <key>task_for_pid-allow</key>
    <true/>
    <key>platform-application</key>
    <true/>
    <key>com.apple.private.security.container-required</key>
    <false/>
    <key>com.apple.system-task-ports</key>
    <true/>
    <key>com.apple.security.exception.iokit-user-client-class</key>
    <array>
        <string>IOSurfaceRootUserClient</string>
    </array>
</dict>
</plist>
ENTEOF

cat > /tmp/find_ktask.c << 'CEOF'
#include <stdio.h>
#include <mach/mach.h>
#include <stdint.h>
#include <unistd.h>

#define KBASE 0xFFFFFFF01A35C000ULL

int main(void) {
    mach_port_t host = mach_host_self();
    printf("host_self=0x%x\n", host);

    processor_set_name_t psn;
    kern_return_t kr = processor_set_default(host, &psn);
    printf("processor_set_default kr=%d\n", kr);
    if (kr != 0) return 1;

    processor_set_t ps;
    kr = host_processor_set_priv(host, psn, &ps);
    printf("host_processor_set_priv kr=%d\n", kr);
    if (kr != 0) return 1;

    task_array_t tasks;
    mach_msg_type_number_t cnt;
    kr = processor_set_tasks(ps, &tasks, &cnt);
    printf("processor_set_tasks kr=%d cnt=%d\n", kr, cnt);
    if (kr != 0) return 1;

    // Try each task port: kernel_task is the one where vm_read
    // at the kernel base address succeeds
    printf("Scanning %d task ports for kernel_task...\n", cnt);
    mach_port_t ktask = MACH_PORT_NULL;
    for (unsigned i = 0; i < cnt; i++) {
        if (tasks[i] == MACH_PORT_NULL) continue;
        vm_size_t sz = 8;
        uint64_t val = 0;
        kr = vm_read_overwrite(tasks[i], KBASE, 8, (vm_address_t)&val, &sz);
        if (kr == 0 && val != 0) {
            printf("FOUND kernel_task at index %d port=0x%x val=0x%llx\n",
                   i, tasks[i], (unsigned long long)val);
            ktask = tasks[i];
            break;
        }
        // Also try reading pid — kernel_task has pid 0
        // pid_t at task->bsd_info->p_pid
        // But we don't know the offset, so just try kbase read
    }

    if (ktask == MACH_PORT_NULL) {
        printf("kernel_task NOT found among %d ports\n", cnt);
        // Try alternate approach: read from each port at address 0
        // to identify kernel_task by its ability to read high addresses
        printf("Trying alternate: read 0xFFFFFFF000000000...\n");
        for (unsigned i = 0; i < cnt; i++) {
            if (tasks[i] == MACH_PORT_NULL) continue;
            vm_size_t sz = 8;
            uint64_t val = 0;
            kr = vm_read_overwrite(tasks[i], 0xFFFFFFF000000000ULL, 8,
                                   (vm_address_t)&val, &sz);
            if (kr == 0) {
                printf("ALT FOUND at index %d port=0x%x val=0x%llx\n",
                       i, tasks[i], (unsigned long long)val);
                ktask = tasks[i];
                break;
            }
        }
    }

    if (ktask == MACH_PORT_NULL) {
        printf("FAIL: no kernel_task found\n");
        // Print first 10 ports for debugging
        for (unsigned i = 0; i < 10 && i < cnt; i++) {
            printf("  tasks[%d]=0x%x\n", i, tasks[i]);
        }
        // Try to read a LOW address from tasks[0] to verify it's a valid task port
        vm_size_t sz = 8;
        uint64_t val = 0;
        // Try reading from task 0's own address space to see if ports work at all
        kr = vm_read_overwrite(tasks[0], (vm_address_t)main, 8,
                               (vm_address_t)&val, &sz);
        printf("vm_read(tasks[0], main) kr=%d val=0x%llx\n", kr, (unsigned long long)val);
        // Try last task
        kr = vm_read_overwrite(tasks[cnt-1], KBASE, 8,
                               (vm_address_t)&val, &sz);
        printf("vm_read(tasks[last], kbase) kr=%d val=0x%llx\n", kr, (unsigned long long)val);
        return 1;
    }

    printf("\n=== KERNEL TASK PORT ACQUIRED: 0x%x ===\n", ktask);

    // Now read PMGR registers via kernel task
    // PMGR phys base: 0x20E000000
    // We need phys-to-virt mapping. On iOS, kernel uses TTBR1 mapping.
    // Physical address 0x20E000000 maps to kernel virtual space.
    // The gPhysBase/gVirtBase determine the mapping:
    //   virt = phys - gPhysBase + gVirtBase
    // We can find gPhysBase and gVirtBase from the kernel.
    // But first, let's just verify we can read kernel memory at all.

    // Read Mach-O header at kbase
    uint64_t buf[4];
    vm_size_t sz = 32;
    kr = vm_read_overwrite(ktask, KBASE, 32, (vm_address_t)buf, &sz);
    printf("kbase read kr=%d magic=0x%llx\n", kr, (unsigned long long)buf[0]);

    // Read kernproc
    sz = 8;
    uint64_t kernproc_val = 0;
    kr = vm_read_overwrite(ktask, 0xFFFFFFF01A486978ULL, 8,
                           (vm_address_t)&kernproc_val, &sz);
    printf("kernproc read kr=%d val=0x%llx\n", kr, (unsigned long long)kernproc_val);

    // Now we need to find gPhysBase and gVirtBase
    // These are kernel global variables. We can search for them.
    // In XNU, they're exported symbols.
    // From dimentio, it found kbase=0xFFFFFFF01A35C000
    // We can scan the __DATA segment for likely phys/virt base values.
    // Physical RAM on A9 starts at 0x800000000 (or similar).
    // gPhysBase should be ~0x800000000
    // gVirtBase should be ~0xFFFFFFF000000000 + something

    // Strategy: use dimentio output to get these values
    // Let's just try a direct physical read approach:
    // ml_phys_read is at a known offset... no.

    // Simplest: try mach_vm_read with the physical address directly
    // On some jailbreaks, kernel_task's vm_map includes phys identity mapping
    sz = 8;
    uint64_t pmgr_val = 0;
    kr = vm_read_overwrite(ktask, 0x20E000000ULL, 8,
                           (vm_address_t)&pmgr_val, &sz);
    printf("PMGR direct phys read kr=%d val=0x%llx\n", kr, (unsigned long long)pmgr_val);

    // If that didn't work, try with ioPhysBase offset
    // KTRR region: kernel virt = 0xFFFFFFF000000000 + (phys - physbase)
    // Let's search for gPhysBase pattern in kernel DATA
    // gPhysBase is usually near gVirtBase in memory
    // Scan kernel data for values that look like physical base (~0x8xxxxxxxx)

    // Actually, let's just try the well-known KTRR mapping:
    // On A9, the kernel maps physical memory starting at some offset.
    // Try computing: PMGR_virt = KBASE + (PMGR_phys - TEXT_phys)
    // But we don't know TEXT_phys. Let's search.

    // Search from kbase+0x600000 to kbase+0xC00000 for values ~0x800xxxxxx
    printf("\nSearching for gPhysBase in kernel DATA...\n");
    uint64_t search_buf[512]; // 4KB at a time
    uint64_t gPhysBase = 0, gVirtBase = 0;
    for (uint64_t off = 0x600000; off < 0xC00000; off += 4096) {
        sz = 4096;
        kr = vm_read_overwrite(ktask, KBASE + off, 4096,
                               (vm_address_t)search_buf, &sz);
        if (kr != 0) continue;
        for (int j = 0; j < 512; j++) {
            uint64_t v = search_buf[j];
            // gPhysBase is typically 0x800000000 on A9
            if (v >= 0x800000000ULL && v <= 0x900000000ULL && (v & 0x3FFF) == 0) {
                // Check if next value looks like gVirtBase (0xFFFFFFFxxxxxxx)
                if (j + 1 < 512) {
                    uint64_t v2 = search_buf[j+1];
                    if ((v2 >> 36) == 0xFFFFFFF) {
                        printf("CANDIDATE gPhysBase=0x%llx gVirtBase=0x%llx at kbase+0x%llx\n",
                               (unsigned long long)v, (unsigned long long)v2,
                               (unsigned long long)(off + j*8));
                        if (gPhysBase == 0) {
                            gPhysBase = v;
                            gVirtBase = v2;
                        }
                    }
                }
            }
        }
    }

    if (gPhysBase != 0 && gVirtBase != 0) {
        printf("\n=== PHYS/VIRT BASE FOUND ===\n");
        printf("gPhysBase=0x%llx gVirtBase=0x%llx\n",
               (unsigned long long)gPhysBase, (unsigned long long)gVirtBase);

        // Calculate PMGR virtual address
        // virt = phys - gPhysBase + gVirtBase
        uint64_t pmgr_virt = 0x20E000000ULL - gPhysBase + gVirtBase;
        printf("PMGR virt=0x%llx\n", (unsigned long long)pmgr_virt);

        // Try to read PMGR via its virtual address
        sz = 8;
        kr = vm_read_overwrite(ktask, pmgr_virt, 8,
                               (vm_address_t)&pmgr_val, &sz);
        printf("PMGR virt read kr=%d val=0x%llx\n", kr, (unsigned long long)pmgr_val);

        if (kr == 0) {
            printf("\n=== PMGR ACCESS CONFIRMED ===\n");

            // Read GPU clock registers
            // SGX perf states are managed by PMGR
            // The GPU clock register is at PMGR + some offset
            // Let's read a range around the SGX area
            printf("\nPMGR first 64 bytes:\n");
            uint64_t pmgr_buf[8];
            sz = 64;
            kr = vm_read_overwrite(ktask, pmgr_virt, 64,
                                   (vm_address_t)pmgr_buf, &sz);
            if (kr == 0) {
                for (int i = 0; i < 8; i++)
                    printf("  +0x%02x: 0x%016llx\n", i*8, (unsigned long long)pmgr_buf[i]);
            }

            // Read memory clock area at PMGR+0x68000
            printf("\nPMGR+0x68000 (memory clock):\n");
            sz = 64;
            kr = vm_read_overwrite(ktask, pmgr_virt + 0x68000, 64,
                                   (vm_address_t)pmgr_buf, &sz);
            if (kr == 0) {
                for (int i = 0; i < 8; i++)
                    printf("  +0x68%03x: 0x%016llx\n", i*8, (unsigned long long)pmgr_buf[i]);
            }

            // Read CPU impl registers
            // cpu-impl-reg: 0x202050000 (CPU0)
            uint64_t cpu0_virt = 0x202050000ULL - gPhysBase + gVirtBase;
            printf("\nCPU0 impl virt=0x%llx:\n", (unsigned long long)cpu0_virt);
            sz = 64;
            kr = vm_read_overwrite(ktask, cpu0_virt, 64,
                                   (vm_address_t)pmgr_buf, &sz);
            printf("CPU0 read kr=%d\n", kr);
            if (kr == 0) {
                for (int i = 0; i < 8; i++)
                    printf("  +0x%02x: 0x%016llx\n", i*8, (unsigned long long)pmgr_buf[i]);
            }

            // Read SGX registers
            // SGX phys: 0x201000000 (from arm-io child offset 0x1000000)
            uint64_t sgx_virt = 0x201000000ULL - gPhysBase + gVirtBase;
            printf("\nSGX regs virt=0x%llx:\n", (unsigned long long)sgx_virt);
            sz = 64;
            kr = vm_read_overwrite(ktask, sgx_virt, 64,
                                   (vm_address_t)pmgr_buf, &sz);
            printf("SGX read kr=%d\n", kr);
            if (kr == 0) {
                for (int i = 0; i < 8; i++)
                    printf("  +0x%02x: 0x%016llx\n", i*8, (unsigned long long)pmgr_buf[i]);
            }
        }
    } else {
        printf("gPhysBase/gVirtBase NOT found in scanned range\n");
        // Fallback: try to find via __DATA_CONST.__const
        // Or use a different scan range
        printf("Trying wider scan 0x400000-0x1000000...\n");
        for (uint64_t off = 0x400000; off < 0x1000000; off += 4096) {
            sz = 4096;
            kr = vm_read_overwrite(ktask, KBASE + off, 4096,
                                   (vm_address_t)search_buf, &sz);
            if (kr != 0) continue;
            for (int j = 0; j < 511; j++) {
                uint64_t v = search_buf[j];
                if (v >= 0x800000000ULL && v <= 0x900000000ULL && (v & 0x3FFF) == 0) {
                    uint64_t v2 = search_buf[j+1];
                    if ((v2 >> 36) == 0xFFFFFFF) {
                        printf("WIDER CANDIDATE gPhysBase=0x%llx gVirtBase=0x%llx at kbase+0x%llx\n",
                               (unsigned long long)v, (unsigned long long)v2,
                               (unsigned long long)(off + j*8));
                        if (gPhysBase == 0) {
                            gPhysBase = v;
                            gVirtBase = v2;
                        }
                    }
                }
            }
        }
        if (gPhysBase != 0) {
            printf("Found in wider scan! gPhysBase=0x%llx gVirtBase=0x%llx\n",
                   (unsigned long long)gPhysBase, (unsigned long long)gVirtBase);
        }
    }

    printf("\nfind_ktask_exit=0\n");
    return 0;
}
CEOF

sec "COMPILE AND RUN"
clang -o /tmp/find_ktask /tmp/find_ktask.c -arch arm64 -Wno-deprecated-declarations 2>&1
echo "compile_rc=$?"
ldid -S/tmp/ent.plist /tmp/find_ktask 2>&1
echo "sign_rc=$?"
jbctl proc_set_debugged $$ 2>&1
echo "debugged_rc=$?"
timeout 30 /tmp/find_ktask 2>&1
echo "run_rc=$?"

sec "DONE53"
