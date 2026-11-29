export PATH=/var/jb/usr/bin:/var/jb/usr/sbin:/var/jb/bin:/var/jb/sbin:/usr/bin:/usr/sbin:/bin:/sbin:$PATH
set +e
sec() { echo; echo "######## $* ########"; }

sec "DEPLOY61: Post-init tfp0 + targeted gPhysBase scan"

cat > /tmp/oc61.c << 'CEOF'
#include <stdio.h>
#include <mach/mach.h>
#include <stdint.h>
#include <unistd.h>
#include <fcntl.h>
#include <dlfcn.h>
#include <pthread.h>
#include <string.h>

static void *oc_thread(void *arg) {
    // Wait for dimentio to finish initializing
    usleep(500000); // 500ms

    int fd = open("/var/jb/oc_result.txt", O_WRONLY|O_CREAT|O_TRUNC, 0644);
    if (fd < 0) return NULL;

    dprintf(fd, "=== DEPLOY61 (pid=%d) ===\n", getpid());

    mach_port_t host = mach_host_self();
    dprintf(fd, "host=0x%x\n", host);

    // After dimentio init, try task_for_pid(0)
    mach_port_t tfp0 = MACH_PORT_NULL;
    kern_return_t kr = task_for_pid(mach_task_self(), 0, &tfp0);
    dprintf(fd, "task_for_pid(0): kr=%d port=0x%x\n", kr, tfp0);

    // Also try special ports again (dimentio may have registered one)
    for (int i = 0; i <= 20; i++) {
        mach_port_t p = MACH_PORT_NULL;
        kr = host_get_special_port(host, 0, i, &p);
        if (kr == 0 && p != MACH_PORT_NULL) {
            // Quick test: try reading kbase
            uint64_t v = 0;
            vm_size_t sz = 8;
            kern_return_t rkr = vm_read_overwrite(p, 0xFFFFFFF01A35C000ULL, 8, (vm_address_t)&v, &sz);
            if (rkr == 0 && v != 0) {
                dprintf(fd, "special(%d)=0x%x vm_read=0x%llx %s\n", i, p,
                        (unsigned long long)v,
                        v == 0x100000cfeedfacfULL ? "<<< KERNEL!" : "");
                if (v == 0x100000cfeedfacfULL) tfp0 = p;
            }
        }
    }

    // Try libjailbreak after dimentio init
    void *jb = dlopen("/var/jb/basebin/libjailbreak.dylib", RTLD_NOW);
    if (jb) {
        uint64_t (*kr64)(uint64_t) = dlsym(jb, "kread64");
        if (kr64) {
            uint64_t v = kr64(0xFFFFFFF01A35C000ULL);
            dprintf(fd, "jb_kread64(kbase)=0x%llx %s\n", (unsigned long long)v,
                    v == 0x100000cfeedfacfULL ? "WORKS!" : "broken");
            if (v == 0x100000cfeedfacfULL && tfp0 == MACH_PORT_NULL) {
                // libjailbreak works! Use it for everything
                dprintf(fd, "Using libjailbreak path\n");

                uint64_t (*kw64)(uint64_t, uint64_t) = dlsym(jb, "kwrite64");
                uint64_t (*pr64)(uint64_t) = dlsym(jb, "physread64");
                void (*pw64)(uint64_t, uint64_t) = dlsym(jb, "physwrite64");
                void (*pw32)(uint64_t, uint32_t) = dlsym(jb, "physwrite32");

                dprintf(fd, "kw64=%p pr64=%p pw64=%p pw32=%p\n", kw64, pr64, pw64, pw32);

                // Try physread64 for PMGR
                if (pr64) {
                    for (int off = 0; off < 0x20; off += 4) {
                        uint64_t pv = pr64(0x20E000000ULL + off);
                        dprintf(fd, "physread(PMGR+0x%x)=0x%llx\n", off, (unsigned long long)pv);
                    }
                }
            }
        }
    }

    // If we got tfp0, do a targeted scan for gPhysBase
    if (tfp0 != MACH_PORT_NULL) {
        dprintf(fd, "\nUsing tfp0=0x%x\n", tfp0);

        // Read kbase to verify
        uint64_t v = 0;
        vm_size_t sz = 8;
        kr = vm_read_overwrite(tfp0, 0xFFFFFFF01A35C000ULL, 8, (vm_address_t)&v, &sz);
        dprintf(fd, "verify kbase: kr=%d v=0x%llx\n", kr, (unsigned long long)v);

        // Smart scan: look for gPhysBase in a narrow region
        // The kernel's __DATA.__common section contains these globals
        // From the kernel header, find __DATA segment
        // Read the Mach-O header to find __DATA segment address
        uint64_t kbase = 0xFFFFFFF01A35C000ULL;

        // Read ncmds from header
        uint32_t ncmds = 0;
        sz = 4;
        vm_read_overwrite(tfp0, kbase + 16, 4, (vm_address_t)&ncmds, &sz);
        dprintf(fd, "ncmds=%d\n", ncmds);

        // Walk load commands to find __DATA segment
        uint64_t offset = 32; // sizeof(mach_header_64)
        uint64_t data_vmaddr = 0, data_vmsize = 0;
        for (uint32_t i = 0; i < ncmds && i < 50; i++) {
            uint32_t cmd = 0, cmdsize = 0;
            sz = 4;
            vm_read_overwrite(tfp0, kbase + offset, 4, (vm_address_t)&cmd, &sz);
            vm_read_overwrite(tfp0, kbase + offset + 4, 4, (vm_address_t)&cmdsize, &sz);

            if (cmd == 0x19) { // LC_SEGMENT_64
                char segname[17] = {0};
                sz = 16;
                vm_read_overwrite(tfp0, kbase + offset + 8, 16, (vm_address_t)segname, &sz);
                uint64_t vmaddr = 0, vmsize = 0;
                sz = 8;
                vm_read_overwrite(tfp0, kbase + offset + 24, 8, (vm_address_t)&vmaddr, &sz);
                vm_read_overwrite(tfp0, kbase + offset + 32, 8, (vm_address_t)&vmsize, &sz);
                dprintf(fd, "seg %-16s vmaddr=0x%llx vmsize=0x%llx\n",
                        segname, (unsigned long long)vmaddr, (unsigned long long)vmsize);
                if (strcmp(segname, "__DATA") == 0) {
                    data_vmaddr = vmaddr;
                    data_vmsize = vmsize;
                }
            }
            offset += cmdsize;
        }

        // Scan __DATA for gPhysBase (physical DRAM base ~0x800000000)
        if (data_vmaddr && data_vmsize) {
            dprintf(fd, "\nScanning __DATA for gPhysBase...\n");
            // Scan in chunks of 4KB for speed
            uint8_t buf[4096];
            int found = 0;
            for (uint64_t a = data_vmaddr; a < data_vmaddr + data_vmsize && !found; a += 4096) {
                sz = 4096;
                kr = vm_read_overwrite(tfp0, a, 4096, (vm_address_t)buf, &sz);
                if (kr != 0) continue;

                for (int j = 0; j < 4096 - 16; j += 8) {
                    uint64_t val = *(uint64_t*)(buf + j);
                    if (val >= 0x800000000ULL && val <= 0x900000000ULL && (val & 0x3FFF) == 0) {
                        uint64_t nval = *(uint64_t*)(buf + j + 8);
                        if ((nval >> 32) == 0xFFFFFFF0 && (nval & 0x3FFF) == 0) {
                            dprintf(fd, "FOUND gPhysBase=0x%llx gVirtBase=0x%llx at 0x%llx\n",
                                    (unsigned long long)val, (unsigned long long)nval,
                                    (unsigned long long)(a + j));

                            // Map PMGR
                            uint64_t pmgr_virt = 0x20E000000ULL - val + nval;
                            dprintf(fd, "PMGR virt=0x%llx\n", (unsigned long long)pmgr_virt);

                            // Read PMGR registers
                            dprintf(fd, "\n--- PMGR ---\n");
                            for (int off = 0; off < 0x40; off += 4) {
                                uint32_t rv = 0;
                                vm_size_t s4 = 4;
                                vm_read_overwrite(tfp0, pmgr_virt + off, 4, (vm_address_t)&rv, &s4);
                                dprintf(fd, "PMGR+0x%03x = 0x%08x\n", off, rv);
                            }

                            // SGX GPU regs
                            uint64_t sgx_virt = 0x201000000ULL - val + nval;
                            dprintf(fd, "\n--- SGX (0x201000000) ---\n");
                            for (int off = 0; off < 0x100; off += 4) {
                                uint32_t rv = 0;
                                vm_size_t s4 = 4;
                                vm_read_overwrite(tfp0, sgx_virt + off, 4, (vm_address_t)&rv, &s4);
                                if (rv) dprintf(fd, "SGX+0x%03x = 0x%08x\n", off, rv);
                            }

                            // SGX perf regs
                            uint64_t sgx2_virt = 0x201E00000ULL - val + nval;
                            dprintf(fd, "\n--- SGX2 (0x201E00000) ---\n");
                            for (int off = 0; off < 0x100; off += 4) {
                                uint32_t rv = 0;
                                vm_size_t s4 = 4;
                                vm_read_overwrite(tfp0, sgx2_virt + off, 4, (vm_address_t)&rv, &s4);
                                if (rv) dprintf(fd, "SGX2+0x%03x = 0x%08x\n", off, rv);
                            }

                            // Mem clock
                            dprintf(fd, "\n--- MEM CLK (PMGR+0x68000) ---\n");
                            for (int off = 0; off < 0x20; off += 4) {
                                uint32_t rv = 0;
                                vm_size_t s4 = 4;
                                vm_read_overwrite(tfp0, pmgr_virt + 0x68000 + off, 4, (vm_address_t)&rv, &s4);
                                dprintf(fd, "PMGR+0x%05x = 0x%08x\n", 0x68000+off, rv);
                            }

                            found = 1;
                            break;
                        }
                    }
                }
            }
            if (!found) dprintf(fd, "gPhysBase not found in __DATA\n");
        }
    } else {
        dprintf(fd, "No kernel R/W available\n");
    }

    dprintf(fd, "\n=== DONE ===\n");
    close(fd);
    return NULL;
}

__attribute__((constructor))
void oc_start(void) {
    pthread_t t;
    pthread_create(&t, NULL, oc_thread, NULL);
    pthread_detach(t);
}
CEOF

clang -shared -o /tmp/oc61.dylib /tmp/oc61.c -arch arm64 \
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

ldid -S/tmp/ent.plist /tmp/oc61.dylib 2>&1
echo "sign=$?"
cp /tmp/oc61.dylib /var/jb/oc61.dylib
rm -f /var/jb/oc_result.txt

sec "RUNNING"
# Run dimentio with DYLD_INSERT, wait 3s for thread to finish
timeout 15 sh -c 'DYLD_INSERT_LIBRARIES=/var/jb/oc61.dylib /var/jb/usr/bin/dimentio; sleep 2'
echo "exit=$?"

sec "RESULTS"
cat /var/jb/oc_result.txt 2>/dev/null || echo "(no result)"

sec "DONE61"
