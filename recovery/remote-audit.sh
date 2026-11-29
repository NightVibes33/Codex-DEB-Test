export PATH=/var/jb/usr/bin:/var/jb/usr/sbin:/var/jb/bin:/var/jb/sbin:/usr/bin:/usr/sbin:/bin:/sbin:$PATH
set +e
sec() { echo; echo "######## $* ########"; }

sec "DEPLOY54: OPAINJECT INTO IDOWNLOADD"

cd /tmp

# Find idownloadd PID
IDPID=$(pgrep -x idownloadd 2>/dev/null | head -1)
echo "idownloadd PID=$IDPID"
if [ -z "$IDPID" ]; then
  echo "idownloadd not running, trying launchd..."
  IDPID=$(pgrep -x launchd 2>/dev/null | head -1)
  echo "launchd PID=$IDPID"
fi

# Build a dylib that reads PMGR via libjailbreak's physread64
cat > /tmp/pmgr_read.c << 'CEOF'
#include <stdio.h>
#include <stdlib.h>
#include <dlfcn.h>
#include <stdint.h>
#include <string.h>
#include <unistd.h>
#include <fcntl.h>

// libjailbreak function types
typedef int (*jbclient_root_get_physrw_t)(uint64_t *a, uint64_t *b);
typedef uint64_t (*physread64_t)(uint64_t addr);
typedef int (*physwrite64_t)(uint64_t addr, uint64_t val);
typedef uint64_t (*kread64_t)(uint64_t addr);
typedef int (*kwrite64_t)(uint64_t addr, uint64_t val);

__attribute__((constructor))
void pmgr_reader(void) {
    // Output to a file since we're running inside another process
    int fd = open("/tmp/pmgr_out.txt", O_WRONLY|O_CREAT|O_TRUNC, 0644);
    if (fd < 0) return;
    FILE *f = fdopen(fd, "w");
    if (!f) { close(fd); return; }

    fprintf(f, "=== PMGR READER INJECTED (pid=%d) ===\n", getpid());
    fflush(f);

    // Load libjailbreak
    void *jb = dlopen("/var/jb/basebin/libjailbreak.dylib", RTLD_NOW);
    fprintf(f, "libjailbreak=%p err=%s\n", jb, jb ? "ok" : dlerror());
    fflush(f);
    if (!jb) { fclose(f); return; }

    // Try physread64 first (direct physical memory access)
    physread64_t pr64 = (physread64_t)dlsym(jb, "physread64");
    physwrite64_t pw64 = (physwrite64_t)dlsym(jb, "physwrite64");
    kread64_t kr64 = (kread64_t)dlsym(jb, "kread64");
    kwrite64_t kw64 = (kwrite64_t)dlsym(jb, "kwrite64");
    jbclient_root_get_physrw_t get_physrw =
        (jbclient_root_get_physrw_t)dlsym(jb, "jbclient_root_get_physrw");

    fprintf(f, "physread64=%p physwrite64=%p\n", pr64, pw64);
    fprintf(f, "kread64=%p kwrite64=%p\n", kr64, kw64);
    fprintf(f, "jbclient_root_get_physrw=%p\n", get_physrw);
    fflush(f);

    // Try to get physrw access
    if (get_physrw) {
        uint64_t a = 0, b = 0;
        int rc = get_physrw(&a, &b);
        fprintf(f, "get_physrw rc=%d a=0x%llx b=0x%llx\n", rc,
                (unsigned long long)a, (unsigned long long)b);
        fflush(f);
    }

    // Try kread64 first (virtual kernel read)
    if (kr64) {
        uint64_t kbase_val = kr64(0xFFFFFFF01A35C000ULL);
        fprintf(f, "kread64(kbase)=0x%llx\n", (unsigned long long)kbase_val);
        fflush(f);

        if (kbase_val != 0 && kbase_val != (uint64_t)-1) {
            fprintf(f, "\n=== KREAD64 WORKS! ===\n");

            // Read kernproc
            uint64_t kernproc = kr64(0xFFFFFFF01A486978ULL);
            fprintf(f, "kernproc ptr=0x%llx\n", (unsigned long long)kernproc);

            // We need gPhysBase and gVirtBase to convert phys addresses
            // Scan kernel DATA for them
            uint64_t gPhysBase = 0, gVirtBase = 0;
            for (uint64_t off = 0x400000; off < 0x1200000 && gPhysBase == 0; off += 8) {
                uint64_t v = kr64(0xFFFFFFF01A35C000ULL + off);
                if (v >= 0x800000000ULL && v <= 0x900000000ULL && (v & 0x3FFF) == 0) {
                    uint64_t v2 = kr64(0xFFFFFFF01A35C000ULL + off + 8);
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

            if (gPhysBase != 0) {
                // PMGR phys: 0x20E000000
                uint64_t pmgr_virt = 0x20E000000ULL - gPhysBase + gVirtBase;
                fprintf(f, "\nPMGR virt=0x%llx\n", (unsigned long long)pmgr_virt);

                // Read PMGR first 128 bytes
                fprintf(f, "PMGR first 128 bytes:\n");
                for (int i = 0; i < 16; i++) {
                    uint64_t v = kr64(pmgr_virt + i*8);
                    fprintf(f, "  PMGR+0x%03x: 0x%016llx\n", i*8,
                            (unsigned long long)v);
                }
                fflush(f);

                // Read PMGR+0x68000 (memory clock)
                fprintf(f, "\nPMGR+0x68000 (memory clock):\n");
                for (int i = 0; i < 8; i++) {
                    uint64_t v = kr64(pmgr_virt + 0x68000 + i*8);
                    fprintf(f, "  PMGR+0x68%03x: 0x%016llx\n", i*8,
                            (unsigned long long)v);
                }
                fflush(f);

                // Read SGX (GPU) regs: phys 0x201000000
                uint64_t sgx_virt = 0x201000000ULL - gPhysBase + gVirtBase;
                fprintf(f, "\nSGX virt=0x%llx\n", (unsigned long long)sgx_virt);
                fprintf(f, "SGX first 128 bytes:\n");
                for (int i = 0; i < 16; i++) {
                    uint64_t v = kr64(sgx_virt + i*8);
                    fprintf(f, "  SGX+0x%03x: 0x%016llx\n", i*8,
                            (unsigned long long)v);
                }
                fflush(f);

                // Read CPU0 impl regs: phys 0x202050000
                uint64_t cpu0_virt = 0x202050000ULL - gPhysBase + gVirtBase;
                fprintf(f, "\nCPU0 impl virt=0x%llx\n", (unsigned long long)cpu0_virt);
                fprintf(f, "CPU0 first 128 bytes:\n");
                for (int i = 0; i < 16; i++) {
                    uint64_t v = kr64(cpu0_virt + i*8);
                    fprintf(f, "  CPU0+0x%03x: 0x%016llx\n", i*8,
                            (unsigned long long)v);
                }
                fflush(f);

                // Store gPhysBase/gVirtBase and ktask port for the overclock tool
                fprintf(f, "\n=== SUMMARY ===\n");
                fprintf(f, "gPhysBase=0x%llx\n", (unsigned long long)gPhysBase);
                fprintf(f, "gVirtBase=0x%llx\n", (unsigned long long)gVirtBase);
                fprintf(f, "PMGR_VIRT=0x%llx\n", (unsigned long long)pmgr_virt);
                fprintf(f, "SGX_VIRT=0x%llx\n", (unsigned long long)sgx_virt);
                fprintf(f, "CPU0_VIRT=0x%llx\n", (unsigned long long)cpu0_virt);
                fprintf(f, "KREAD_WORKS=YES\n");
            }
        } else {
            fprintf(f, "kread64 returned 0 or -1, not working\n");
        }
    }

    // Try physread64 if kread64 didn't work
    if (pr64) {
        fprintf(f, "\nTrying physread64 directly...\n");
        // Read PMGR at physical address
        uint64_t v = pr64(0x20E000000ULL);
        fprintf(f, "physread64(PMGR)=0x%llx\n", (unsigned long long)v);
        fflush(f);
    }

    fprintf(f, "\n=== PMGR READER DONE ===\n");
    fclose(f);
}
CEOF

sec "COMPILE DYLIB"
clang -shared -o /tmp/pmgr_read.dylib /tmp/pmgr_read.c -arch arm64 \
    -Wno-deprecated-declarations -install_name /tmp/pmgr_read.dylib 2>&1
echo "compile_rc=$?"

# Sign with entitlements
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
ldid -S/tmp/dylib_ent.plist /tmp/pmgr_read.dylib 2>&1
echo "sign_rc=$?"

# Clean previous output
rm -f /tmp/pmgr_out.txt

sec "INJECT INTO IDOWNLOADD"
echo "Injecting into PID $IDPID..."
/var/jb/basebin/opainject "$IDPID" /tmp/pmgr_read.dylib 2>&1
echo "inject_rc=$?"

# Wait for output
sleep 3
echo "---"

sec "INJECTION OUTPUT"
if [ -f /tmp/pmgr_out.txt ]; then
    cat /tmp/pmgr_out.txt
else
    echo "No output file - injection may have failed"
    echo "Trying alternative: inject into launchd..."
    LPID=$(pgrep -x launchd | head -1)
    echo "launchd PID=$LPID"
    /var/jb/basebin/opainject "$LPID" /tmp/pmgr_read.dylib 2>&1
    echo "inject2_rc=$?"
    sleep 3
    if [ -f /tmp/pmgr_out.txt ]; then
        cat /tmp/pmgr_out.txt
    else
        echo "Still no output"
        # Try injecting into our own shell
        echo "Self-inject test..."
        /var/jb/basebin/opainject $$ /tmp/pmgr_read.dylib 2>&1
        echo "self_inject_rc=$?"
        sleep 2
        cat /tmp/pmgr_out.txt 2>/dev/null || echo "No output from self-inject either"
    fi
fi

sec "DONE54"
