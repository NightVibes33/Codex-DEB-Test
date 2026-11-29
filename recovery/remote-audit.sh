export PATH=/var/jb/usr/bin:/var/jb/usr/sbin:/var/jb/bin:/var/jb/sbin:/usr/bin:/usr/sbin:/bin:/sbin:$PATH
set +e
sec() { echo; echo "######## $* ########"; }

sec "DEPLOY55: FIX SANDBOX AND FIND IDOWNLOADD"

cd /tmp

# Find idownloadd using ps instead of pgrep
sec "FIND PROCESSES"
ps aux 2>/dev/null | grep -E "(idownloadd|jailbreakd|launchd)" | grep -v grep | head -10
ps -eo pid,comm 2>/dev/null | grep -E "(idownloadd|jailbreakd|launchd)" | head -10
# Also try
IDPID=$(ps aux 2>/dev/null | grep idownloadd | grep -v grep | awk '{print $2}' | head -1)
echo "idownloadd PID from ps=$IDPID"
# Fall back: check if it's in the basebin
ls -la /var/jb/basebin/idownloadd 2>&1
# Find by process
ps -eo pid,comm 2>/dev/null | head -30

# Build dylib - same code but we'll put it in a sandbox-friendly location
cat > /tmp/pmgr_read.c << 'CEOF'
#include <stdio.h>
#include <stdlib.h>
#include <dlfcn.h>
#include <stdint.h>
#include <string.h>
#include <unistd.h>
#include <fcntl.h>

typedef uint64_t (*kread64_t)(uint64_t addr);
typedef int (*kwrite64_t)(uint64_t addr, uint64_t val);

#define KBASE 0xFFFFFFF01A35C000ULL

__attribute__((constructor))
void pmgr_reader(void) {
    int fd = open("/var/jb/pmgr_out.txt", O_WRONLY|O_CREAT|O_TRUNC, 0644);
    if (fd < 0) fd = open("/tmp/pmgr_out.txt", O_WRONLY|O_CREAT|O_TRUNC, 0644);
    if (fd < 0) return;
    FILE *f = fdopen(fd, "w");
    if (!f) { close(fd); return; }

    fprintf(f, "=== INJECTED pid=%d ===\n", getpid());

    void *jb = dlopen("/var/jb/basebin/libjailbreak.dylib", RTLD_NOW);
    fprintf(f, "libjailbreak=%p err=%s\n", jb, jb ? "ok" : dlerror());
    fflush(f);
    if (!jb) { fclose(f); return; }

    kread64_t kr64 = (kread64_t)dlsym(jb, "kread64");
    kwrite64_t kw64 = (kwrite64_t)dlsym(jb, "kwrite64");
    fprintf(f, "kread64=%p kwrite64=%p\n", kr64, kw64);
    fflush(f);

    if (!kr64) { fprintf(f, "no kread64\n"); fclose(f); return; }

    uint64_t magic = kr64(KBASE);
    fprintf(f, "kread64(kbase)=0x%llx\n", (unsigned long long)magic);
    fflush(f);

    if (magic == 0 || magic == (uint64_t)-1) {
        fprintf(f, "kread64 NOT working from this process\n");

        // Try initializing libjailbreak first
        void *(*jbclient_process_checkin)(void*, void*) = dlsym(jb, "jbclient_process_checkin");
        fprintf(f, "jbclient_process_checkin=%p\n", jbclient_process_checkin);
        if (jbclient_process_checkin) {
            // Don't call it - it segfaulted before
            fprintf(f, "skipping checkin (crashed before)\n");
        }

        // Try libkrw instead
        void *krw = dlopen("/var/jb/usr/lib/libkrw.0.dylib", RTLD_NOW);
        fprintf(f, "libkrw=%p\n", krw);
        if (krw) {
            int (*kread)(uint64_t, void*, size_t) = dlsym(krw, "kread");
            fprintf(f, "libkrw kread=%p\n", kread);
            if (kread) {
                uint64_t val = 0;
                int rc = kread(KBASE, &val, 8);
                fprintf(f, "libkrw kread rc=%d val=0x%llx\n", rc, (unsigned long long)val);
            }
        }

        fclose(f);
        return;
    }

    fprintf(f, "\n=== KREAD64 WORKS! ===\n");

    // Find gPhysBase/gVirtBase
    uint64_t gPhysBase = 0, gVirtBase = 0;
    for (uint64_t off = 0x400000; off < 0x1200000 && gPhysBase == 0; off += 8) {
        uint64_t v = kr64(KBASE + off);
        if (v >= 0x800000000ULL && v <= 0x900000000ULL && (v & 0x3FFF) == 0) {
            uint64_t v2 = kr64(KBASE + off + 8);
            if ((v2 >> 36) == 0xFFFFFFF) {
                gPhysBase = v;
                gVirtBase = v2;
                fprintf(f, "gPhysBase=0x%llx gVirtBase=0x%llx at kbase+0x%llx\n",
                        (unsigned long long)v, (unsigned long long)v2,
                        (unsigned long long)off);
            }
        }
    }
    fflush(f);

    if (gPhysBase == 0) {
        fprintf(f, "gPhysBase NOT found\n");
        fclose(f);
        return;
    }

    // PMGR phys: 0x20E000000
    uint64_t pmgr_virt = 0x20E000000ULL - gPhysBase + gVirtBase;
    fprintf(f, "PMGR_VIRT=0x%llx\n", (unsigned long long)pmgr_virt);

    fprintf(f, "\nPMGR first 128 bytes:\n");
    for (int i = 0; i < 16; i++) {
        uint64_t v = kr64(pmgr_virt + i*8);
        fprintf(f, "  PMGR+0x%03x: 0x%016llx\n", i*8, (unsigned long long)v);
    }

    fprintf(f, "\nPMGR+0x68000 (mem clock):\n");
    for (int i = 0; i < 8; i++) {
        uint64_t v = kr64(pmgr_virt + 0x68000 + i*8);
        fprintf(f, "  PMGR+0x68%03x: 0x%016llx\n", i*8, (unsigned long long)v);
    }

    // SGX (GPU): phys 0x201000000
    uint64_t sgx_virt = 0x201000000ULL - gPhysBase + gVirtBase;
    fprintf(f, "\nSGX_VIRT=0x%llx\n", (unsigned long long)sgx_virt);
    fprintf(f, "SGX first 128 bytes:\n");
    for (int i = 0; i < 16; i++) {
        uint64_t v = kr64(sgx_virt + i*8);
        fprintf(f, "  SGX+0x%03x: 0x%016llx\n", i*8, (unsigned long long)v);
    }

    // CPU0: phys 0x202050000
    uint64_t cpu0_virt = 0x202050000ULL - gPhysBase + gVirtBase;
    fprintf(f, "\nCPU0_VIRT=0x%llx\n", (unsigned long long)cpu0_virt);
    fprintf(f, "CPU0 first 128 bytes:\n");
    for (int i = 0; i < 16; i++) {
        uint64_t v = kr64(cpu0_virt + i*8);
        fprintf(f, "  CPU0+0x%03x: 0x%016llx\n", i*8, (unsigned long long)v);
    }

    fprintf(f, "\n=== SUMMARY ===\n");
    fprintf(f, "KREAD_WORKS=YES\n");
    fprintf(f, "KWRITE_AVAILABLE=%s\n", kw64 ? "YES" : "NO");
    fprintf(f, "gPhysBase=0x%llx\n", (unsigned long long)gPhysBase);
    fprintf(f, "gVirtBase=0x%llx\n", (unsigned long long)gVirtBase);
    fprintf(f, "PMGR_VIRT=0x%llx\n", (unsigned long long)pmgr_virt);
    fprintf(f, "SGX_VIRT=0x%llx\n", (unsigned long long)sgx_virt);
    fprintf(f, "CPU0_VIRT=0x%llx\n", (unsigned long long)cpu0_virt);

    fclose(f);
}
CEOF

sec "COMPILE"
clang -shared -o /var/jb/pmgr_read.dylib /tmp/pmgr_read.c -arch arm64 \
    -Wno-deprecated-declarations -install_name /var/jb/pmgr_read.dylib 2>&1
echo "compile_rc=$?"
ldid -S/tmp/dylib_ent.plist /var/jb/pmgr_read.dylib 2>&1 || true
# Try minimal signing
cat > /tmp/dylib_ent.plist << 'ENTEOF2'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>platform-application</key>
    <true/>
    <key>com.apple.private.security.container-required</key>
    <false/>
</dict>
</plist>
ENTEOF2
ldid -S/tmp/dylib_ent.plist /var/jb/pmgr_read.dylib 2>&1
echo "sign_rc=$?"

rm -f /var/jb/pmgr_out.txt /tmp/pmgr_out.txt

sec "SELF-INJECT TEST"
# First try self-inject since it worked last time (task_for_pid succeeded)
# But put dylib in /var/jb/ this time to avoid sandbox block
jbctl proc_set_debugged $$ 2>&1
/var/jb/basebin/opainject $$ /var/jb/pmgr_read.dylib 2>&1
echo "self_inject_rc=$?"
sleep 2

sec "RESULTS"
cat /var/jb/pmgr_out.txt 2>/dev/null || cat /tmp/pmgr_out.txt 2>/dev/null || echo "No output file found"

# If self-inject didn't get kread working, try injecting into a different process
if ! grep -q "KREAD_WORKS=YES" /var/jb/pmgr_out.txt 2>/dev/null && \
   ! grep -q "KREAD_WORKS=YES" /tmp/pmgr_out.txt 2>/dev/null; then
    sec "TRYING INJECT INTO DIMENTIO PROCESS"
    # Run dimentio in background and inject into it while it's running
    # dimentio -g keeps running briefly while reading nonce
    /var/jb/usr/bin/dimentio -g &
    DPID=$!
    echo "dimentio bg PID=$DPID"
    sleep 0.5
    /var/jb/basebin/opainject "$DPID" /var/jb/pmgr_read.dylib 2>&1
    echo "dim_inject_rc=$?"
    wait "$DPID" 2>/dev/null
    sleep 1
    echo "--- dimentio inject output ---"
    cat /var/jb/pmgr_out.txt 2>/dev/null || cat /tmp/pmgr_out.txt 2>/dev/null || echo "No output"
fi

sec "DONE55"
