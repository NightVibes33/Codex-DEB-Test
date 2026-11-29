export PATH=/var/jb/usr/bin:/var/jb/usr/sbin:/var/jb/bin:/var/jb/sbin:/usr/bin:/usr/sbin:/bin:/sbin:$PATH
set +e
sec() { echo; echo "######## $* ########"; }

sec "DEPLOY56: PHYSRW DIRECT ACCESS"

cd /tmp

cat > /tmp/pmgr_phys.c << 'CEOF'
#include <stdio.h>
#include <stdlib.h>
#include <dlfcn.h>
#include <stdint.h>
#include <unistd.h>
#include <fcntl.h>

typedef int (*jbclient_root_get_physrw_t)(uint64_t *a, uint64_t *b);
typedef uint64_t (*physread64_t)(uint64_t addr);
typedef int (*physwrite64_t)(uint64_t addr, uint64_t val);
typedef void (*physread_buf_t)(uint64_t addr, void *buf, size_t len);
typedef uint64_t (*kread64_t)(uint64_t addr);
typedef int (*kwrite64_t)(uint64_t addr, uint64_t val);

#define KBASE    0xFFFFFFF01A35C000ULL
#define PMGR_PHYS 0x20E000000ULL
#define SGX_PHYS  0x201000000ULL
#define CPU0_PHYS 0x202050000ULL
#define CPU1_PHYS 0x202150000ULL
#define MEM_CLK_OFF 0x68000

__attribute__((constructor))
void pmgr_phys_reader(void) {
    int fd = open("/var/jb/pmgr_out.txt", O_WRONLY|O_CREAT|O_TRUNC, 0644);
    if (fd < 0) return;
    FILE *f = fdopen(fd, "w");
    if (!f) { close(fd); return; }

    fprintf(f, "=== DEPLOY56 PHYSRW pid=%d ===\n", getpid());

    void *jb = dlopen("/var/jb/basebin/libjailbreak.dylib", RTLD_NOW);
    fprintf(f, "libjailbreak=%p\n", jb);
    if (!jb) { fprintf(f, "err=%s\n", dlerror()); fclose(f); return; }

    // Enumerate ALL symbols we might need
    jbclient_root_get_physrw_t get_physrw = dlsym(jb, "jbclient_root_get_physrw");
    physread64_t pr64 = dlsym(jb, "physread64");
    physwrite64_t pw64 = dlsym(jb, "physwrite64");
    physread_buf_t pr_buf = dlsym(jb, "physread_buf");
    kread64_t kr64 = dlsym(jb, "kread64");
    kwrite64_t kw64 = dlsym(jb, "kwrite64");

    // Also look for kcall and other primitives
    void *kcall = dlsym(jb, "kcall");
    void *jbclient_process_checkin = dlsym(jb, "jbclient_process_checkin");
    void *jbclient_root_get_pplrw = dlsym(jb, "jbclient_root_get_pplrw");

    fprintf(f, "get_physrw=%p\n", get_physrw);
    fprintf(f, "physread64=%p physwrite64=%p physread_buf=%p\n", pr64, pw64, pr_buf);
    fprintf(f, "kread64=%p kwrite64=%p\n", kr64, kw64);
    fprintf(f, "kcall=%p checkin=%p get_pplrw=%p\n", kcall, jbclient_process_checkin, jbclient_root_get_pplrw);
    fflush(f);

    // Try to initialize physrw
    if (get_physrw) {
        fprintf(f, "\nCalling jbclient_root_get_physrw...\n");
        fflush(f);
        uint64_t a = 0, b = 0;
        int rc = get_physrw(&a, &b);
        fprintf(f, "get_physrw rc=%d a=0x%llx b=0x%llx\n", rc,
                (unsigned long long)a, (unsigned long long)b);
        fflush(f);
    }

    // Try physread64 on PMGR directly (physical address)
    if (pr64) {
        fprintf(f, "\nTrying physread64 on PMGR...\n");
        fflush(f);
        uint64_t v = pr64(PMGR_PHYS);
        fprintf(f, "physread64(0x%llx)=0x%llx\n",
                (unsigned long long)PMGR_PHYS, (unsigned long long)v);
        fflush(f);

        if (v != 0 && v != (uint64_t)-1) {
            fprintf(f, "\n=== PHYSREAD64 WORKS! ===\n");

            // Read PMGR registers
            fprintf(f, "\nPMGR first 128 bytes:\n");
            for (int i = 0; i < 16; i++) {
                uint64_t rv = pr64(PMGR_PHYS + i*8);
                fprintf(f, "  PMGR+0x%03x: 0x%016llx\n", i*8, (unsigned long long)rv);
            }

            // Memory clock
            fprintf(f, "\nPMGR+0x68000 (mem clock):\n");
            for (int i = 0; i < 16; i++) {
                uint64_t rv = pr64(PMGR_PHYS + MEM_CLK_OFF + i*8);
                fprintf(f, "  PMGR+0x68%03x: 0x%016llx\n", i*8, (unsigned long long)rv);
            }

            // SGX (GPU) registers
            fprintf(f, "\nSGX first 128 bytes:\n");
            for (int i = 0; i < 16; i++) {
                uint64_t rv = pr64(SGX_PHYS + i*8);
                fprintf(f, "  SGX+0x%03x: 0x%016llx\n", i*8, (unsigned long long)rv);
            }

            // CPU0 implementation registers
            fprintf(f, "\nCPU0 impl first 128 bytes:\n");
            for (int i = 0; i < 16; i++) {
                uint64_t rv = pr64(CPU0_PHYS + i*8);
                fprintf(f, "  CPU0+0x%03x: 0x%016llx\n", i*8, (unsigned long long)rv);
            }

            // CPU1 implementation registers
            fprintf(f, "\nCPU1 impl first 128 bytes:\n");
            for (int i = 0; i < 16; i++) {
                uint64_t rv = pr64(CPU1_PHYS + i*8);
                fprintf(f, "  CPU1+0x%03x: 0x%016llx\n", i*8, (unsigned long long)rv);
            }

            fprintf(f, "\n=== SUMMARY ===\n");
            fprintf(f, "PHYSREAD_WORKS=YES\n");
            fprintf(f, "PHYSWRITE_AVAILABLE=%s\n", pw64 ? "YES" : "NO");
            fflush(f);
        } else {
            fprintf(f, "physread64 returned 0 or -1\n");
        }
    }

    // Also try kread64 to find gPhysBase/gVirtBase as a backup
    if (kr64) {
        fprintf(f, "\nkread64 test: kbase=0x%llx\n",
                (unsigned long long)kr64(KBASE));

        // Try reading the Mach-O header as uint32
        uint64_t header = kr64(KBASE);
        fprintf(f, "kbase header=0x%llx (expect 0xfeedfacf...)\n",
                (unsigned long long)header);
        fflush(f);
    }

    // Also try libkrw
    void *krw = dlopen("/var/jb/usr/lib/libkrw.0.dylib", RTLD_NOW);
    if (krw) {
        fprintf(f, "\nlibkrw loaded\n");
        uint64_t (*kbase_fn)(void) = dlsym(krw, "kbase");
        int (*kread_fn)(uint64_t, void*, size_t) = dlsym(krw, "kread");
        fprintf(f, "kbase=%p kread=%p\n", kbase_fn, kread_fn);
        if (kbase_fn) {
            uint64_t kb = kbase_fn();
            fprintf(f, "kbase()=0x%llx\n", (unsigned long long)kb);
        }
        if (kread_fn) {
            uint64_t val = 0;
            int rc = kread_fn(KBASE, &val, 8);
            fprintf(f, "kread rc=%d val=0x%llx\n", rc, (unsigned long long)val);
        }
    }

    fprintf(f, "\n=== DONE ===\n");
    fclose(f);
}
CEOF

sec "COMPILE"
clang -shared -o /var/jb/pmgr_read.dylib /tmp/pmgr_phys.c -arch arm64 \
    -Wno-deprecated-declarations -install_name /var/jb/pmgr_read.dylib 2>&1
echo "compile_rc=$?"

cat > /tmp/dylib_ent.plist << 'ENTEOF'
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
ENTEOF
ldid -S/tmp/dylib_ent.plist /var/jb/pmgr_read.dylib 2>&1
echo "sign_rc=$?"

rm -f /var/jb/pmgr_out.txt

sec "INJECT"
jbctl proc_set_debugged $$ 2>&1
/var/jb/basebin/opainject $$ /var/jb/pmgr_read.dylib 2>&1
echo "inject_rc=$?"
sleep 3

sec "RESULTS"
cat /var/jb/pmgr_out.txt 2>/dev/null || echo "No output"

sec "DONE56"
