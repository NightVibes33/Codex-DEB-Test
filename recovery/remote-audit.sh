export PATH=/var/jb/usr/bin:/var/jb/usr/sbin:/var/jb/bin:/var/jb/sbin:/usr/bin:/usr/sbin:/bin:/sbin:$PATH
set +e
sec() { echo; echo "######## $* ########"; }

sec "LAUNCHD PHYSRW"
cd /tmp

# Build the actual overclock recon binary
cat > pmgr_read.c << 'CEOF'
#include <stdio.h>
#include <stdint.h>
#include <dlfcn.h>
#include <unistd.h>
#include <signal.h>
#include <setjmp.h>
#include <fcntl.h>

static sigjmp_buf jmpbuf;
static volatile int in_try = 0;
void handler(int sig) { if (in_try) siglongjmp(jmpbuf, sig); _exit(128+sig); }
#define TRY(label) do { in_try=1; int _sig=sigsetjmp(jmpbuf,1); if(_sig){fprintf(out,"CRASH(%d) %s\n",_sig,label);fflush(out);in_try=0;break;}
#define ENDTRY in_try=0; } while(0)

int main(void) {
    signal(SIGSEGV, handler);
    signal(SIGBUS, handler);

    FILE *out = fopen("/tmp/pmgr_out.txt", "w");
    if (!out) out = stdout;

    fprintf(out, "uid=%d pid=%d ppid=%d\n", getuid(), getpid(), getppid());
    fflush(out);

    void *h = dlopen("/var/jb/basebin/libjailbreak.dylib", RTLD_NOW);
    if (!h) { fprintf(out, "dlopen fail: %s\n", dlerror()); fclose(out); return 1; }
    fprintf(out, "libjailbreak loaded\n");

    // Get function pointers
    int (*checkin)(void) = dlsym(h, "jbclient_process_checkin");
    int (*get_physrw)(void) = dlsym(h, "jbclient_root_get_physrw");
    uint64_t (*kr64)(uint64_t) = dlsym(h, "kread64");
    uint32_t (*kr32)(uint64_t) = dlsym(h, "kread32");
    uint64_t (*pr64)(uint64_t) = dlsym(h, "physread64");
    void (*pw64)(uint64_t, uint64_t) = dlsym(h, "physwrite64");

    fprintf(out, "checkin=%p physrw=%p kr64=%p pr64=%p\n", checkin, get_physrw, kr64, pr64);
    fflush(out);

    // Try checkin first (should work if spawned by launchd with Dopamine hooks)
    TRY("checkin") {
        fprintf(out, "Calling checkin...\n"); fflush(out);
        int rc = checkin();
        fprintf(out, "checkin rc=%d\n", rc); fflush(out);
    } ENDTRY;

    // Then physrw
    TRY("physrw") {
        fprintf(out, "Calling physrw...\n"); fflush(out);
        int rc = get_physrw();
        fprintf(out, "physrw rc=%d\n", rc); fflush(out);
    } ENDTRY;

    // Validate with Mach-O magic
    uint64_t kbase = 0xFFFFFFF01A35C000ULL;
    TRY("kread32 magic") {
        uint32_t magic = kr32(kbase);
        fprintf(out, "kbase magic=0x%08X (want 0xFEEDFACF)\n", magic);
        fflush(out);
    } ENDTRY;

    // If kread works, dump PMGR
    TRY("kread64 kbase") {
        uint64_t v = kr64(kbase);
        fprintf(out, "kbase val=0x%016llX\n", (unsigned long long)v);
        fflush(out);
    } ENDTRY;

    // Try physread on PMGR
    uint64_t pmgr = 0x20E000000ULL;
    fprintf(out, "\n=== PMGR DUMP ===\n");
    for (int i = 0; i < 32; i++) {
        TRY("pmgr") {
            uint64_t v = pr64(pmgr + i * 4);
            fprintf(out, "PMGR[0x%04X]=0x%016llX\n", i*4, (unsigned long long)v);
        } ENDTRY;
    }

    // GPU SGX regs
    fprintf(out, "\n=== SGX GPU ===\n");
    uint64_t sgx = 0x201000000ULL;
    for (int i = 0; i < 16; i++) {
        TRY("sgx") {
            uint64_t v = pr64(sgx + i * 4);
            fprintf(out, "SGX[0x%04X]=0x%016llX\n", i*4, (unsigned long long)v);
        } ENDTRY;
    }

    // CPU impl regs
    fprintf(out, "\n=== CPU IMPL ===\n");
    uint64_t cpu = 0x202050000ULL;
    for (int i = 0; i < 16; i++) {
        TRY("cpu") {
            uint64_t v = pr64(cpu + i * 4);
            fprintf(out, "CPU[0x%04X]=0x%016llX\n", i*4, (unsigned long long)v);
        } ENDTRY;
    }

    // PMGR GPU clock region
    fprintf(out, "\n=== PMGR GPU CLK (0x68000) ===\n");
    for (int i = 0; i < 16; i++) {
        TRY("gpuclk") {
            uint64_t v = pr64(pmgr + 0x68000 + i * 4);
            fprintf(out, "GPUCLK[0x%04X]=0x%016llX\n", i*4, (unsigned long long)v);
        } ENDTRY;
    }

    fprintf(out, "\nDONE\n");
    fclose(out);
    return 0;
}
CEOF

clang -o /tmp/pmgr_read /tmp/pmgr_read.c -arch arm64 2>&1
echo "compile rc=$?"
ldid -S/tmp/ent.plist /tmp/pmgr_read 2>&1
chmod 755 /tmp/pmgr_read

# Method 1: Try spawning via launchd
cat > /tmp/com.overclock.pmgrread.plist << 'PEOF'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>Label</key>
    <string>com.overclock.pmgrread</string>
    <key>ProgramArguments</key>
    <array>
        <string>/tmp/pmgr_read</string>
    </array>
    <key>RunAtLoad</key>
    <true/>
    <key>UserName</key>
    <string>root</string>
    <key>StandardOutPath</key>
    <string>/tmp/pmgr_launchd_stdout.txt</string>
    <key>StandardErrorPath</key>
    <string>/tmp/pmgr_launchd_stderr.txt</string>
</dict>
</plist>
PEOF

# Copy to LaunchDaemons and load
cp /tmp/com.overclock.pmgrread.plist /Library/LaunchDaemons/ 2>&1 || \
cp /tmp/com.overclock.pmgrread.plist /var/jb/Library/LaunchDaemons/ 2>&1
echo "plist copied"

# Try loading via launchctl
launchctl load /Library/LaunchDaemons/com.overclock.pmgrread.plist 2>&1 || \
launchctl load /var/jb/Library/LaunchDaemons/com.overclock.pmgrread.plist 2>&1
echo "launchctl load rc=$?"

# Wait for it to run
sleep 3

# Check output
echo "=== LAUNCHD OUTPUT ==="
cat /tmp/pmgr_out.txt 2>&1 || echo "(no output file)"
echo "=== LAUNCHD STDOUT ==="
cat /tmp/pmgr_launchd_stdout.txt 2>&1 || echo "(no stdout)"
echo "=== LAUNCHD STDERR ==="
cat /tmp/pmgr_launchd_stderr.txt 2>&1 || echo "(no stderr)"

# Unload
launchctl unload /Library/LaunchDaemons/com.overclock.pmgrread.plist 2>&1 || true
launchctl unload /var/jb/Library/LaunchDaemons/com.overclock.pmgrread.plist 2>&1 || true
rm -f /Library/LaunchDaemons/com.overclock.pmgrread.plist 2>&1 || true
rm -f /var/jb/Library/LaunchDaemons/com.overclock.pmgrread.plist 2>&1 || true

# Method 2: If launchd didn't work, try using jbctl to set up our process
sec "JBCTL METHOD"
echo "jbctl help:"
jbctl 2>&1 | head -20
echo "---"

# Try proc_set_debugged on ourselves then retry
cat > /tmp/pmgr_jbctl.c << 'C2EOF'
#include <stdio.h>
#include <stdint.h>
#include <dlfcn.h>
#include <unistd.h>
#include <stdlib.h>
#include <signal.h>
#include <setjmp.h>

static sigjmp_buf jmpbuf;
static volatile int in_try = 0;
void handler(int sig) { if (in_try) siglongjmp(jmpbuf, sig); _exit(128+sig); }
#define TRY(label) do { in_try=1; int _sig=sigsetjmp(jmpbuf,1); if(_sig){printf("CRASH(%d) %s\n",_sig,label);fflush(stdout);in_try=0;break;}
#define ENDTRY in_try=0; } while(0)

int main(void) {
    signal(SIGSEGV, handler);
    signal(SIGBUS, handler);
    printf("pid=%d\n", getpid());

    // First, have jbctl set us as debugged
    char cmd[256];
    snprintf(cmd, sizeof(cmd), "jbctl proc_set_debugged %d 2>&1", getpid());
    printf("Running: %s\n", cmd);
    fflush(stdout);
    system(cmd);

    void *h = dlopen("/var/jb/basebin/libjailbreak.dylib", RTLD_NOW);
    if (!h) { printf("dlopen fail\n"); return 1; }

    // Try the full init sequence: checkin then physrw
    int (*checkin)(void) = dlsym(h, "jbclient_process_checkin");
    int (*get_physrw)(void) = dlsym(h, "jbclient_root_get_physrw");
    uint32_t (*kr32)(uint64_t) = dlsym(h, "kread32");
    uint64_t (*pr64)(uint64_t) = dlsym(h, "physread64");

    TRY("checkin") {
        int rc = checkin();
        printf("checkin rc=%d\n", rc);
    } ENDTRY;

    TRY("physrw") {
        int rc = get_physrw();
        printf("physrw rc=%d\n", rc);
    } ENDTRY;

    TRY("kread32") {
        uint32_t v = kr32(0xFFFFFFF01A35C000ULL);
        printf("kbase magic=0x%08X\n", v);
    } ENDTRY;

    TRY("physread64") {
        uint64_t v = pr64(0x20E000000ULL);
        printf("PMGR[0]=0x%016llX\n", (unsigned long long)v);
    } ENDTRY;

    printf("DONE\n");
    return 0;
}
C2EOF
clang -o /tmp/pmgr_jbctl /tmp/pmgr_jbctl.c -arch arm64 2>&1
ldid -S/tmp/ent.plist /tmp/pmgr_jbctl 2>&1
echo "run jbctl method:"
timeout 10 /tmp/pmgr_jbctl 2>&1
echo "exit: $?"

sec "DONE32"
