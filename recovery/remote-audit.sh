export PATH=/var/jb/usr/bin:/var/jb/usr/sbin:/var/jb/bin:/var/jb/sbin:/usr/bin:/usr/sbin:/bin:/sbin:$PATH
set +e
sec() { echo; echo "######## $* ########"; }

sec "DEPLOY65: tfp0 + vm_region enumeration for PMGR"

cat > /tmp/oc65.c << 'CEOF'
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

static uint64_t kr64(uint64_t addr) {
    uint64_t v = 0;
    vm_size_t sz = 8;
    vm_read_overwrite(g_tfp0, addr, 8, (vm_address_t)&v, &sz);
    return v;
}

static uint32_t kr32(uint64_t addr) {
    uint32_t v = 0;
    vm_size_t sz = 4;
    vm_read_overwrite(g_tfp0, addr, 4, (vm_address_t)&v, &sz);
    return v;
}

static void find_tfp0(void) {
    /* Scan dimentio's __DATA for a port that reads kbase */
    uint32_t count = _dyld_image_count();
    for (uint32_t i = 0; i < count; i++) {
        const char *name = _dyld_get_image_name(i);
        intptr_t slide = _dyld_get_image_vmaddr_slide(i);
        const struct mach_header_64 *mh = (void*)_dyld_get_image_header(i);
        if (!mh || !name) continue;
        if (!strstr(name, "dimentio")) continue;

        uint64_t offset = sizeof(struct mach_header_64);
        for (uint32_t c = 0; c < mh->ncmds; c++) {
            struct load_command *lc = (void*)((uint8_t*)mh + offset);
            if (lc->cmd == 0x19) {
                struct segment_command_64 *seg = (void*)lc;
                if (strcmp(seg->segname, "__DATA") == 0) {
                    uint32_t *scan = (uint32_t*)(seg->vmaddr + slide);
                    uint32_t nw = (uint32_t)(seg->vmsize / 4);
                    for (uint32_t w = 0; w < nw; w++) {
                        uint32_t val = scan[w];
                        if (val >= 0x103 && val <= 0x20000 && (val & 0x3) != 0) {
                            uint64_t kval = 0;
                            vm_size_t sz = 8;
                            if (vm_read_overwrite(val, 0xFFFFFFF01A35C000ULL, 8,
                                    (vm_address_t)&kval, &sz) == 0
                                && kval == 0x100000cfeedfacfULL) {
                                dprintf(g_fd, "FOUND tfp0=0x%x at DATA+0x%x\n", val, w*4);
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

    /* Brute: scan port namespace */
    mach_port_t host = mach_host_self();
    dprintf(g_fd, "host=0x%x, brute scanning...\n", host);
    for (mach_port_t p = 0x103; p < host + 0x2000; p += 4) {
        if (p == host || p == mach_task_self()) continue;
        uint64_t kval = 0;
        vm_size_t sz = 8;
        if (vm_read_overwrite(p, 0xFFFFFFF01A35C000ULL, 8,
                (vm_address_t)&kval, &sz) == 0
            && kval == 0x100000cfeedfacfULL) {
            dprintf(g_fd, "FOUND tfp0=0x%x (brute)\n", p);
            g_tfp0 = p;
            return;
        }
    }
    dprintf(g_fd, "tfp0 NOT found\n");
}

static void oc_atexit(void) {
    g_fd = open("/var/jb/oc_result.txt", O_WRONLY|O_CREAT|O_TRUNC, 0644);
    if (g_fd < 0) return;
    dprintf(g_fd, "=== DEPLOY65 ===\n");

    find_tfp0();
    if (g_tfp0 == MACH_PORT_NULL) { close(g_fd); return; }

    /* ---- Phase 1: Try the IO pair from deploy63 directly ---- */
    /* IO pair: phys=0x200000000 virt=0xfffffff0c0458000 */
    /* PMGR = arm-io+0x0E000000 => virt=0xfffffff0ce458000 */
    uint64_t pmgr_guess = 0xFFFFFFF0CE458000ULL;
    uint32_t pmgr_test = kr32(pmgr_guess);
    dprintf(g_fd, "PMGR guess 0x%llx => 0x%x\n",
            (unsigned long long)pmgr_guess, pmgr_test);

    /* Also try the base IO mapping */
    uint64_t io_base = 0xFFFFFFF0C0458000ULL;
    uint32_t io_test = kr32(io_base);
    dprintf(g_fd, "IO base 0x%llx => 0x%x\n",
            (unsigned long long)io_base, io_test);

    /* ---- Phase 2: vm_region_64 enumeration ---- */
    /* Jump between mapped regions — FAST, no brute force */
    dprintf(g_fd, "\n--- vm_region_64 scan ---\n");

    /* Start above physmap end (~gVirtBase + 2GB DRAM) */
    uint64_t address = 0xFFFFFFF0B0000000ULL;
    int found = 0;

    while (address < 0xFFFFFFFF00000000ULL && found < 200) {
        vm_size_t size = 0;
        vm_region_basic_info_data_64_t info;
        mach_msg_type_number_t cnt = VM_REGION_BASIC_INFO_COUNT_64;
        mach_port_t obj = MACH_PORT_NULL;

        kern_return_t ret = vm_region_64(g_tfp0,
            (vm_address_t*)&address, &size,
            VM_REGION_BASIC_INFO_64, (vm_region_info_t)&info, &cnt, &obj);

        if (ret != KERN_SUCCESS) {
            dprintf(g_fd, "vm_region_64 ended: kr=%d after %d regions\n", ret, found);
            break;
        }

        /* Report all regions — IO maps are typically <=16MB */
        if (size <= 0x10000000) {
            uint32_t r0 = kr32(address);
            uint32_t r4 = kr32(address + 4);
            dprintf(g_fd, "R 0x%llx sz=0x%llx p=%d/%d [0]=0x%x [4]=0x%x\n",
                    (unsigned long long)address, (unsigned long long)size,
                    info.protection, info.max_protection, r0, r4);

            /* Check if this is PMGR: size ~1MB, non-zero content */
            /* PMGR is 0x100000 (1MB) and PS_* regs have non-zero values */
            if (size >= 0x80000 && size <= 0x200000 && (r0 || r4)) {
                /* Read some characteristic PMGR offsets */
                uint32_t ps0 = kr32(address + 0x0);
                uint32_t ps1 = kr32(address + 0x8);
                uint32_t ps2 = kr32(address + 0x10);
                uint32_t ps3 = kr32(address + 0x48000); /* GPU PS reg area */
                uint32_t clk = kr32(address + 0x68000); /* memory clock area */
                dprintf(g_fd, "  PMGR? ps0=0x%x ps1=0x%x ps2=0x%x gpu=0x%x mem=0x%x\n",
                        ps0, ps1, ps2, ps3, clk);
            }

            /* Check if SGX (GPU): ~2MB region */
            if (size >= 0x100000 && size <= 0x400000 && (r0 || r4)) {
                uint32_t s0 = kr32(address);
                uint32_t s4 = kr32(address + 0x100);
                dprintf(g_fd, "  SGX? [0]=0x%x [0x100]=0x%x\n", s0, s4);
            }

            found++;
        } else {
            /* Large region — just note it */
            dprintf(g_fd, "R 0x%llx sz=0x%llx (large) p=%d/%d\n",
                    (unsigned long long)address, (unsigned long long)size,
                    info.protection, info.max_protection);
            found++;
        }

        address += size;
    }

    /* ---- Phase 3: Also check below physmap for IO maps ---- */
    /* Some IO maps may be between __PLK and physmap */
    dprintf(g_fd, "\n--- pre-physmap scan ---\n");
    address = 0xFFFFFFF01B000000ULL; /* after kernel __DATA */
    int found2 = 0;
    while (address < 0xFFFFFFF030000000ULL && found2 < 100) {
        vm_size_t size = 0;
        vm_region_basic_info_data_64_t info;
        mach_msg_type_number_t cnt = VM_REGION_BASIC_INFO_COUNT_64;
        mach_port_t obj = MACH_PORT_NULL;

        kern_return_t ret = vm_region_64(g_tfp0,
            (vm_address_t*)&address, &size,
            VM_REGION_BASIC_INFO_64, (vm_region_info_t)&info, &cnt, &obj);

        if (ret != KERN_SUCCESS) break;
        if (address >= 0xFFFFFFF030000000ULL) break;

        if (size <= 0x10000000 && size >= 0x1000) {
            uint32_t r0 = kr32(address);
            dprintf(g_fd, "R 0x%llx sz=0x%llx p=%d/%d [0]=0x%x\n",
                    (unsigned long long)address, (unsigned long long)size,
                    info.protection, info.max_protection, r0);
            found2++;
        }
        address += size;
    }
    dprintf(g_fd, "pre-physmap: %d regions\n", found2);

    dprintf(g_fd, "\n=== DONE65 ===\n");
    close(g_fd);
}

__attribute__((constructor))
void oc_start(void) { atexit(oc_atexit); }
CEOF

clang -shared -o /tmp/oc65.dylib /tmp/oc65.c -arch arm64 \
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

ldid -S/tmp/ent.plist /tmp/oc65.dylib 2>&1
echo "sign=$?"
cp /tmp/oc65.dylib /var/jb/oc65.dylib
rm -f /var/jb/oc_result.txt

sec "RUNNING"
DYLD_INSERT_LIBRARIES=/var/jb/oc65.dylib /var/jb/usr/bin/dimentio 2>&1
echo "exit=$?"

sec "RESULTS"
cat /var/jb/oc_result.txt 2>/dev/null || echo "(no result)"

sec "DONE65"
