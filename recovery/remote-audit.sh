export PATH=/var/jb/usr/bin:/var/jb/usr/sbin:/var/jb/bin:/var/jb/sbin:/usr/bin:/usr/sbin:/bin:/sbin:$PATH
set +e
sec() { echo; echo "######## $* ########"; }

sec "DEPLOY62: atexit hook for post-init kernel R/W"

cat > /tmp/oc62.c << 'CEOF'
#include <stdio.h>
#include <mach/mach.h>
#include <stdint.h>
#include <unistd.h>
#include <fcntl.h>
#include <dlfcn.h>
#include <stdlib.h>
#include <string.h>

static void oc_atexit(void) {
    int fd = open("/var/jb/oc_result.txt", O_WRONLY|O_CREAT|O_TRUNC, 0644);
    if (fd < 0) return;

    dprintf(fd, "=== DEPLOY62 atexit (pid=%d) ===\n", getpid());

    // Try libjailbreak - dimentio should be fully initialized now
    void *jb = dlopen("/var/jb/basebin/libjailbreak.dylib", RTLD_NOW);
    uint64_t (*kr64)(uint64_t) = NULL;
    uint64_t (*pr64)(uint64_t) = NULL;
    void (*pw64)(uint64_t, uint64_t) = NULL;
    uint32_t (*pr32)(uint64_t) = NULL;
    void (*pw32)(uint64_t, uint32_t) = NULL;
    int have_krw = 0;

    if (jb) {
        kr64 = dlsym(jb, "kread64");
        pr64 = dlsym(jb, "physread64");
        pw64 = dlsym(jb, "physwrite64");
        pr32 = dlsym(jb, "physread32");
        pw32 = dlsym(jb, "physwrite32");
        dprintf(fd, "jb: kr64=%p pr64=%p pw64=%p pr32=%p pw32=%p\n",
                kr64, pr64, pw64, pr32, pw32);

        if (kr64) {
            uint64_t v = kr64(0xFFFFFFF01A35C000ULL);
            dprintf(fd, "kread64(kbase)=0x%llx %s\n", (unsigned long long)v,
                    v == 0x100000cfeedfacfULL ? "WORKS" : "BROKEN");
            if (v == 0x100000cfeedfacfULL) have_krw = 1;
        }
    }

    // Also try task_for_pid(0) now that dimentio ran
    mach_port_t tfp0 = MACH_PORT_NULL;
    kern_return_t kr = task_for_pid(mach_task_self(), 0, &tfp0);
    dprintf(fd, "task_for_pid(0): kr=%d port=0x%x\n", kr, tfp0);

    int have_tfp0 = 0;
    if (kr == 0 && tfp0 != MACH_PORT_NULL) {
        uint64_t v = 0;
        vm_size_t sz = 8;
        kr = vm_read_overwrite(tfp0, 0xFFFFFFF01A35C000ULL, 8, (vm_address_t)&v, &sz);
        dprintf(fd, "tfp0 vm_read kbase: kr=%d v=0x%llx\n", kr, (unsigned long long)v);
        if (kr == 0 && v == 0x100000cfeedfacfULL) have_tfp0 = 1;
    }

    if (!have_krw && !have_tfp0) {
        dprintf(fd, "NO kernel R/W available\n");
        close(fd);
        return;
    }

    // === PHYSREAD PATH (direct MMIO) ===
    if (have_krw && pr64) {
        dprintf(fd, "\n--- PMGR via physread64 (0x20E000000) ---\n");
        for (int off = 0; off < 0x80; off += 8) {
            uint64_t pv = pr64(0x20E000000ULL + off);
            dprintf(fd, "PMGR+0x%03x = 0x%016llx\n", off, (unsigned long long)pv);
        }

        // GPU SGX regs
        dprintf(fd, "\n--- SGX via physread64 (0x201000000) ---\n");
        for (int off = 0; off < 0x100; off += 8) {
            uint64_t pv = pr64(0x201000000ULL + off);
            if (pv) dprintf(fd, "SGX+0x%03x = 0x%016llx\n", off, (unsigned long long)pv);
        }

        // SGX perf state regs
        dprintf(fd, "\n--- SGX2 via physread64 (0x201E00000) ---\n");
        for (int off = 0; off < 0x200; off += 8) {
            uint64_t pv = pr64(0x201E00000ULL + off);
            if (pv) dprintf(fd, "SGX2+0x%03x = 0x%016llx\n", off, (unsigned long long)pv);
        }

        // Memory clock regs
        dprintf(fd, "\n--- MEM CLK via physread64 (PMGR+0x68000) ---\n");
        for (int off = 0; off < 0x40; off += 8) {
            uint64_t pv = pr64(0x20E068000ULL + off);
            dprintf(fd, "PMGR+0x%05x = 0x%016llx\n", 0x68000+off, (unsigned long long)pv);
        }

        // CPU DVFM regs
        dprintf(fd, "\n--- CPU0 DVFM via physread64 (0x202050000) ---\n");
        for (int off = 0; off < 0x200; off += 8) {
            uint64_t pv = pr64(0x202050000ULL + off);
            if (pv) dprintf(fd, "CPU0+0x%03x = 0x%016llx\n", off, (unsigned long long)pv);
        }
    }

    // === TFP0 PATH (virtual addresses via gPhysBase scan) ===
    if (have_tfp0) {
        dprintf(fd, "\n--- Scanning __DATA for gPhysBase via tfp0 ---\n");
        uint64_t kbase = 0xFFFFFFF01A35C000ULL;
        uint32_t ncmds = 0;
        vm_size_t sz = 4;
        vm_read_overwrite(tfp0, kbase + 16, 4, (vm_address_t)&ncmds, &sz);

        uint64_t offset = 32;
        uint64_t data_vmaddr = 0, data_vmsize = 0;
        for (uint32_t i = 0; i < ncmds && i < 50; i++) {
            uint32_t cmd = 0, cmdsize = 0;
            sz = 4;
            vm_read_overwrite(tfp0, kbase + offset, 4, (vm_address_t)&cmd, &sz);
            vm_read_overwrite(tfp0, kbase + offset + 4, 4, (vm_address_t)&cmdsize, &sz);
            if (cmd == 0x19) {
                char segname[17] = {0};
                sz = 16;
                vm_read_overwrite(tfp0, kbase + offset + 8, 16, (vm_address_t)segname, &sz);
                uint64_t vmaddr = 0, vmsize = 0;
                sz = 8;
                vm_read_overwrite(tfp0, kbase + offset + 24, 8, (vm_address_t)&vmaddr, &sz);
                vm_read_overwrite(tfp0, kbase + offset + 32, 8, (vm_address_t)&vmsize, &sz);
                dprintf(fd, "seg %-16s va=0x%llx sz=0x%llx\n", segname,
                        (unsigned long long)vmaddr, (unsigned long long)vmsize);
                if (strcmp(segname, "__DATA") == 0) {
                    data_vmaddr = vmaddr; data_vmsize = vmsize;
                }
            }
            offset += cmdsize;
        }

        if (data_vmaddr && data_vmsize) {
            uint8_t buf[4096];
            for (uint64_t a = data_vmaddr; a < data_vmaddr + data_vmsize; a += 4096) {
                sz = 4096;
                if (vm_read_overwrite(tfp0, a, 4096, (vm_address_t)buf, &sz) != 0) continue;
                for (int j = 0; j < 4096 - 16; j += 8) {
                    uint64_t val = *(uint64_t*)(buf + j);
                    if (val >= 0x800000000ULL && val <= 0x900000000ULL && (val & 0x3FFF) == 0) {
                        uint64_t nval = *(uint64_t*)(buf + j + 8);
                        if ((nval >> 32) == 0xFFFFFFF0 && (nval & 0x3FFF) == 0) {
                            dprintf(fd, "FOUND gPhysBase=0x%llx gVirtBase=0x%llx at 0x%llx\n",
                                    (unsigned long long)val, (unsigned long long)nval,
                                    (unsigned long long)(a + j));
                            // Done - we have the mapping
                            goto done_scan;
                        }
                    }
                }
            }
        }
        done_scan:;
    }

    dprintf(fd, "\n=== DONE ===\n");
    close(fd);
}

__attribute__((constructor))
void oc_start(void) {
    atexit(oc_atexit);
}
CEOF

clang -shared -o /tmp/oc62.dylib /tmp/oc62.c -arch arm64 \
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

ldid -S/tmp/ent.plist /tmp/oc62.dylib 2>&1
echo "sign=$?"
cp /tmp/oc62.dylib /var/jb/oc62.dylib
rm -f /var/jb/oc_result.txt

sec "RUNNING"
DYLD_INSERT_LIBRARIES=/var/jb/oc62.dylib /var/jb/usr/bin/dimentio 2>&1
echo "dimentio_exit=$?"

sec "RESULTS"
cat /var/jb/oc_result.txt 2>/dev/null || echo "(no result file)"

sec "DONE62"
