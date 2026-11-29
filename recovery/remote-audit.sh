export PATH=/var/jb/usr/bin:/var/jb/usr/sbin:/var/jb/bin:/var/jb/sbin:/usr/bin:/usr/sbin:/bin:/sbin:$PATH
set +e
sec() { echo; echo "######## $* ########"; }

sec "DEPLOY58: DYLD_INSERT into dimentio + trustcache add"

# Build a dylib that, when loaded inside dimentio's process,
# grabs host_priv and reads/writes PMGR registers
cat > /tmp/oc_inject.c << 'CEOF'
#include <stdio.h>
#include <mach/mach.h>
#include <stdint.h>
#include <unistd.h>
#include <fcntl.h>
#include <dlfcn.h>

// Try to read kernel memory via vm_read_overwrite on kernel_task port
static int try_kread(mach_port_t kport, uint64_t addr, uint64_t *out) {
    vm_size_t sz = 8;
    kern_return_t kr = vm_read_overwrite(kport, addr, 8, (vm_address_t)out, &sz);
    return kr;
}

__attribute__((constructor))
void oc_main(void) {
    int fd = open("/var/jb/oc_result.txt", O_WRONLY|O_CREAT|O_TRUNC, 0644);
    if (fd < 0) return;

    dprintf(fd, "=== OC INJECT LOADED (pid=%d) ===\n", getpid());

    // Inside dimentio's process, we should have HOST_PRIV
    mach_port_t host = mach_host_self();
    dprintf(fd, "host=0x%x\n", host);

    // Try to get kernel task port via host_get_special_port(4)
    mach_port_t kport = MACH_PORT_NULL;
    kern_return_t kr;

    kr = host_get_special_port(host, 0, 4, &kport);
    dprintf(fd, "special_port(4): kr=%d port=0x%x\n", kr, kport);

    if (kr != 0 || kport == MACH_PORT_NULL) {
        // Try other special ports
        for (int i = 0; i <= 10; i++) {
            mach_port_t p = MACH_PORT_NULL;
            kr = host_get_special_port(host, 0, i, &p);
            if (kr == 0 && p != MACH_PORT_NULL) {
                dprintf(fd, "  special(%d)=0x%x\n", i, p);
            }
        }
    }

    // Try kernel task port
    if (kport != MACH_PORT_NULL) {
        uint64_t val = 0;
        kr = try_kread(kport, 0xFFFFFFF01A35C000ULL, &val);
        dprintf(fd, "kbase_read: kr=%d val=0x%llx\n", kr, (unsigned long long)val);
        if (kr == 0) {
            dprintf(fd, "KERNEL READ WORKS!\n");

            // Read PMGR base (physical 0x20E000000)
            // We need gPhysBase and gVirtBase to convert phys->virt
            // For now, try reading some known kernel addresses

            // kernproc at 0xFFFFFFF01A486978
            uint64_t kp = 0;
            try_kread(kport, 0xFFFFFFF01A486978ULL, &kp);
            dprintf(fd, "kernproc=0x%llx\n", (unsigned long long)kp);
        }
    }

    // Also try loading libdimentio and calling init from inside dimentio's process
    void *dim = dlopen("/var/jb/usr/lib/libdimentio.0.dylib", RTLD_NOW);
    dprintf(fd, "libdimentio=%p\n", dim);
    if (dim) {
        int (*dinit)(void) = dlsym(dim, "dimentio_init");
        dprintf(fd, "dimentio_init=%p\n", dinit);
        if (dinit) {
            int rc = dinit();
            dprintf(fd, "dimentio_init()=%d\n", rc);
        }
    }

    // Try libjailbreak too — maybe it works in dimentio's context
    void *jb = dlopen("/var/jb/basebin/libjailbreak.dylib", RTLD_NOW);
    dprintf(fd, "libjailbreak=%p\n", jb);
    if (jb) {
        uint64_t (*kr64)(uint64_t) = dlsym(jb, "kread64");
        uint64_t (*pr64)(uint64_t) = dlsym(jb, "physread64");
        if (kr64) {
            uint64_t v = kr64(0xFFFFFFF01A35C000ULL);
            dprintf(fd, "jb_kread64(kbase)=0x%llx\n", (unsigned long long)v);
        }
        if (pr64) {
            uint64_t v = pr64(0x20E000000ULL);
            dprintf(fd, "jb_physread64(PMGR)=0x%llx\n", (unsigned long long)v);
        }
    }

    dprintf(fd, "=== DONE ===\n");
    close(fd);
}
CEOF

# Compile as dylib
clang -shared -o /tmp/oc_inject.dylib /tmp/oc_inject.c -arch arm64 \
  -Wno-deprecated-declarations 2>&1
echo "compile=$?"

# Sign with entitlements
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
    <key>com.apple.private.kernel.get-kext-info</key>
    <true/>
    <key>com.apple.private.security.no-container</key>
    <true/>
</dict>
</plist>
ENTEOF

ldid -S/tmp/ent.plist /tmp/oc_inject.dylib 2>&1
echo "sign=$?"

# Copy to /var/jb/ to avoid sandbox issues
cp /tmp/oc_inject.dylib /var/jb/oc_inject.dylib

# Clean previous result
rm -f /var/jb/oc_result.txt

sec "ATTEMPT 1: DYLD_INSERT_LIBRARIES on dimentio"
# Try injecting our dylib into dimentio via DYLD_INSERT
DYLD_INSERT_LIBRARIES=/var/jb/oc_inject.dylib /var/jb/usr/bin/dimentio 2>&1 | head -30
echo "dyld_insert=$?"

echo "--- result ---"
cat /var/jb/oc_result.txt 2>/dev/null || echo "(no result file)"

sec "ATTEMPT 2: trustcache add with binary path"
# Some versions of jbctl accept a binary path directly
rm -f /var/jb/oc_result.txt

# Build a standalone binary version too
cat > /tmp/oc_standalone.c << 'CEOF2'
#include <stdio.h>
#include <mach/mach.h>
#include <stdint.h>
#include <dlfcn.h>

int main(void) {
    mach_port_t host = mach_host_self();
    printf("host=0x%x\n", host);

    mach_port_t kport = MACH_PORT_NULL;
    kern_return_t kr = host_get_special_port(host, 0, 4, &kport);
    printf("special(4) kr=%d port=0x%x\n", kr, kport);

    if (kr == 0 && kport != MACH_PORT_NULL) {
        vm_size_t sz = 8;
        uint64_t val = 0;
        kr = vm_read_overwrite(kport, 0xFFFFFFF01A35C000ULL, 8,
                               (vm_address_t)&val, &sz);
        printf("kbase kr=%d val=0x%llx\n", kr, (unsigned long long)val);
    }

    // Try dimentio_init
    void *dim = dlopen("/var/jb/usr/lib/libdimentio.0.dylib", RTLD_NOW);
    printf("libdimentio=%p\n", dim);
    if (dim) {
        int (*dinit)(void) = dlsym(dim, "dimentio_init");
        if (dinit) {
            int rc = dinit();
            printf("dimentio_init=%d\n", rc);
        }
    }
    return 0;
}
CEOF2

clang -o /tmp/oc_standalone /tmp/oc_standalone.c -arch arm64 -Wno-deprecated-declarations 2>&1
ldid -S/tmp/ent.plist /tmp/oc_standalone 2>&1

# Check jbctl trustcache subcommands
sec "JBCTL TRUSTCACHE INFO"
jbctl 2>&1
echo "---"
jbctl trustcache 2>&1
echo "---"
# Try various add formats
jbctl trustcache add /tmp/oc_standalone 2>&1
echo "tc_bin=$?"

# Try with 'file' keyword
jbctl trustcache add file /tmp/oc_standalone 2>&1
echo "tc_file=$?"

sec "ATTEMPT 3: opainject into dimentio background"
# Launch dimentio in background, quickly inject before it exits
# dimentio runs fast so this likely won't work, but try
/var/jb/usr/bin/dimentio &
DPID=$!
sleep 0.1
opainject $DPID /var/jb/oc_inject.dylib 2>&1
echo "inject_dimentio=$?"
wait $DPID 2>/dev/null

echo "--- result ---"
cat /var/jb/oc_result.txt 2>/dev/null || echo "(no result file)"

sec "ATTEMPT 4: Run standalone after trustcache"
jbctl proc_set_debugged $$ 2>&1
/tmp/oc_standalone 2>&1
echo "standalone=$?"

sec "DONE58"
