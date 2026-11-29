export PATH=/var/jb/usr/bin:/var/jb/usr/sbin:/var/jb/bin:/var/jb/sbin:/usr/bin:/usr/sbin:/bin:/sbin:$PATH
set +e
sec() { echo; echo "######## $* ########"; }

sec "DEPLOY60: task_for_pid(0) kernel R/W"

cat > /tmp/oc_tfp0.c << 'CEOF'
#include <stdio.h>
#include <mach/mach.h>
#include <stdint.h>
#include <unistd.h>
#include <fcntl.h>

static int ofd;

static uint64_t kread64(mach_port_t tfp0, uint64_t addr) {
    uint64_t val = 0;
    vm_size_t sz = 8;
    kern_return_t kr = vm_read_overwrite(tfp0, addr, 8, (vm_address_t)&val, &sz);
    if (kr != 0) return 0xDEAD000000000000ULL | kr;
    return val;
}

static uint32_t kread32(mach_port_t tfp0, uint64_t addr) {
    uint32_t val = 0;
    vm_size_t sz = 4;
    kern_return_t kr = vm_read_overwrite(tfp0, addr, 4, (vm_address_t)&val, &sz);
    if (kr != 0) return 0xDEAD0000 | kr;
    return val;
}

static kern_return_t kwrite32(mach_port_t tfp0, uint64_t addr, uint32_t val) {
    return vm_write(tfp0, addr, (vm_address_t)&val, 4);
}

#define KBASE    0xFFFFFFF01A35C000ULL
#define KERNPROC 0xFFFFFFF01A486978ULL

__attribute__((constructor))
void oc_main(void) {
    ofd = open("/var/jb/oc_result.txt", O_WRONLY|O_CREAT|O_TRUNC, 0644);
    if (ofd < 0) return;

    dprintf(ofd, "=== DEPLOY60: task_for_pid(0) (pid=%d) ===\n", getpid());

    mach_port_t host = mach_host_self();
    dprintf(ofd, "host=0x%x\n", host);

    // Get kernel task port via task_for_pid(0)
    mach_port_t tfp0 = MACH_PORT_NULL;
    kern_return_t kr = task_for_pid(mach_task_self(), 0, &tfp0);
    dprintf(ofd, "task_for_pid(0): kr=%d tfp0=0x%x\n", kr, tfp0);

    if (kr != 0 || tfp0 == MACH_PORT_NULL) {
        // Try processor_set route to get kernel task
        mach_port_t pset = MACH_PORT_NULL, pset_priv = MACH_PORT_NULL;
        host_processor_set_priv(host, pset, &pset_priv);

        // Try host_get_special_port for ports 0-20
        dprintf(ofd, "Scanning special ports...\n");
        for (int i = 0; i <= 20; i++) {
            mach_port_t p = MACH_PORT_NULL;
            kr = host_get_special_port(host, 0, i, &p);
            if (kr == 0 && p != MACH_PORT_NULL) {
                dprintf(ofd, "  special(%d)=0x%x", i, p);
                // Try reading kernel memory with this port
                uint64_t v = 0;
                vm_size_t sz = 8;
                kern_return_t rkr = vm_read_overwrite(p, KBASE, 8, (vm_address_t)&v, &sz);
                dprintf(ofd, " vm_read(kbase)=kr%d:0x%llx", rkr, (unsigned long long)v);
                if (rkr == 0 && v == 0x100000cfeedfacfULL) {
                    dprintf(ofd, " <<< KERNEL TASK!");
                    tfp0 = p;
                }
                dprintf(ofd, "\n");
            }
        }

        // Also try task_for_pid with PID 1 (launchd)
        mach_port_t t1 = MACH_PORT_NULL;
        kr = task_for_pid(mach_task_self(), 1, &t1);
        dprintf(ofd, "task_for_pid(1): kr=%d port=0x%x\n", kr, t1);
    }

    if (tfp0 == MACH_PORT_NULL) {
        dprintf(ofd, "FAIL: no kernel task port found\n");
        close(ofd);
        return;
    }

    // Verify kernel read
    uint64_t magic = kread64(tfp0, KBASE);
    dprintf(ofd, "kbase=0x%llx (expect 0x100000cfeedfacf)\n", (unsigned long long)magic);

    if (magic != 0x100000cfeedfacfULL) {
        dprintf(ofd, "FAIL: kernel read verification failed\n");
        close(ofd);
        return;
    }
    dprintf(ofd, "KERNEL R/W VERIFIED!\n\n");

    // Find gPhysBase/gVirtBase by scanning kernel data
    uint64_t gPhysBase = 0, gVirtBase = 0;

    // Scan kernel data region
    // text: 0xFFFFFFF00714C000, size 0x685DA0
    // data should start around 0xFFFFFFF00D7A9DA0 or later
    // But gPhysBase/gVirtBase could be in __DATA_CONST or __DATA
    // Let's scan from kbase+0x700000 to kbase+0x1200000
    uint64_t scan_start = KBASE + 0x800000;
    uint64_t scan_end = KBASE + 0x1200000;
    dprintf(ofd, "Scanning for gPhysBase in 0x%llx..0x%llx\n",
            (unsigned long long)scan_start, (unsigned long long)scan_end);

    for (uint64_t a = scan_start; a < scan_end; a += 8) {
        uint64_t v = kread64(tfp0, a);
        if (v >= 0x800000000ULL && v <= 0x900000000ULL && (v & 0x3FFF) == 0) {
            uint64_t nv = kread64(tfp0, a + 8);
            if ((nv >> 32) == 0xFFFFFFF0 && (nv & 0x3FFF) == 0) {
                dprintf(ofd, "CANDIDATE: 0x%llx => phys=0x%llx virt=0x%llx\n",
                        (unsigned long long)a, (unsigned long long)v, (unsigned long long)nv);
                if (gPhysBase == 0) {
                    gPhysBase = v;
                    gVirtBase = nv;
                }
            }
        }
    }

    if (gPhysBase == 0) {
        dprintf(ofd, "FAIL: gPhysBase not found\n");
        close(ofd);
        return;
    }

    dprintf(ofd, "\ngPhysBase=0x%llx gVirtBase=0x%llx\n",
            (unsigned long long)gPhysBase, (unsigned long long)gVirtBase);

    // Map PMGR physical to virtual
    uint64_t pmgr_phys = 0x20E000000ULL;
    uint64_t pmgr_virt = pmgr_phys - gPhysBase + gVirtBase;
    dprintf(ofd, "PMGR: phys=0x%llx virt=0x%llx\n\n",
            (unsigned long long)pmgr_phys, (unsigned long long)pmgr_virt);

    // Dump PMGR header
    dprintf(ofd, "--- PMGR HEADER ---\n");
    for (int off = 0; off < 0x40; off += 4) {
        uint32_t v = kread32(tfp0, pmgr_virt + off);
        dprintf(ofd, "PMGR+0x%03x = 0x%08x\n", off, v);
    }

    // SGX (GPU) MMIO at physical 0x201000000
    uint64_t sgx_phys = 0x201000000ULL;
    uint64_t sgx_virt = sgx_phys - gPhysBase + gVirtBase;
    dprintf(ofd, "\n--- SGX GPU MMIO ---\n");
    dprintf(ofd, "SGX: phys=0x%llx virt=0x%llx\n",
            (unsigned long long)sgx_phys, (unsigned long long)sgx_virt);
    for (int off = 0; off < 0x100; off += 4) {
        uint32_t v = kread32(tfp0, sgx_virt + off);
        if (v != 0) {
            dprintf(ofd, "SGX+0x%03x = 0x%08x\n", off, v);
        }
    }

    // GPU perf state controller regs (SGX second region at 0x201E00000)
    uint64_t sgx2_phys = 0x201E00000ULL;
    uint64_t sgx2_virt = sgx2_phys - gPhysBase + gVirtBase;
    dprintf(ofd, "\n--- SGX PERF STATE REGS (0x201E00000) ---\n");
    for (int off = 0; off < 0x100; off += 4) {
        uint32_t v = kread32(tfp0, sgx2_virt + off);
        if (v != 0) {
            dprintf(ofd, "SGX2+0x%03x = 0x%08x\n", off, v);
        }
    }

    // Memory clock at PMGR+0x68000
    dprintf(ofd, "\n--- MEM CLK (PMGR+0x68000) ---\n");
    for (int off = 0; off < 0x40; off += 4) {
        uint32_t v = kread32(tfp0, pmgr_virt + 0x68000 + off);
        dprintf(ofd, "PMGR+0x%05x = 0x%08x\n", 0x68000 + off, v);
    }

    dprintf(ofd, "\n=== DONE ===\n");
    close(ofd);
}
CEOF

clang -shared -o /tmp/oc_tfp0.dylib /tmp/oc_tfp0.c -arch arm64 \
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

ldid -S/tmp/ent.plist /tmp/oc_tfp0.dylib 2>&1
echo "sign=$?"
cp /tmp/oc_tfp0.dylib /var/jb/oc_tfp0.dylib
rm -f /var/jb/oc_result.txt

sec "RUNNING"
DYLD_INSERT_LIBRARIES=/var/jb/oc_tfp0.dylib /var/jb/usr/bin/dimentio 2>&1 | head -5
echo "exit=$?"

sec "RESULTS"
cat /var/jb/oc_result.txt 2>/dev/null || echo "(no result)"

sec "DONE60"
