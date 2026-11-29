export PATH=/var/jb/usr/bin:/var/jb/usr/sbin:/var/jb/bin:/var/jb/sbin:/usr/bin:/usr/sbin:/bin:/sbin:$PATH
set +e
sec() { echo; echo "######## $* ########"; }

sec "APPROACH A: JBCTL THEN BINARY"
cd /tmp

cat > pmgr4.c << 'CEOF'
#include <stdio.h>
#include <stdint.h>
#include <dlfcn.h>
#include <unistd.h>
#include <signal.h>
#include <setjmp.h>
#include <spawn.h>
#include <sys/wait.h>

static sigjmp_buf jmpbuf;
static volatile int in_try = 0;
void handler(int sig) { if (in_try) siglongjmp(jmpbuf, sig); _exit(128+sig); }
#define TRY(label) do { in_try=1; int _sig=sigsetjmp(jmpbuf,1); if(_sig){printf("CRASH(%d) %s\n",_sig,label);fflush(stdout);in_try=0;break;}
#define ENDTRY in_try=0; } while(0)

extern char **environ;

int main(void) {
    signal(SIGSEGV, handler);
    signal(SIGBUS, handler);
    printf("pid=%d uid=%d\n", getpid(), getuid());
    fflush(stdout);

    // Step 1: Call jbctl proc_set_debugged on ourselves via posix_spawn
    char pidstr[16];
    snprintf(pidstr, sizeof(pidstr), "%d", getpid());
    char *argv[] = {"/var/jb/usr/bin/jbctl", "proc_set_debugged", pidstr, NULL};
    pid_t jpid;
    int jrc = posix_spawn(&jpid, "/var/jb/usr/bin/jbctl", NULL, NULL, argv, environ);
    printf("jbctl spawn rc=%d pid=%d\n", jrc, jpid);
    if (jrc == 0) {
        int status;
        waitpid(jpid, &status, 0);
        printf("jbctl exit=%d\n", WEXITSTATUS(status));
    }
    fflush(stdout);

    // Step 2: Load libjailbreak
    void *h = dlopen("/var/jb/basebin/libjailbreak.dylib", RTLD_NOW);
    if (!h) { printf("dlopen fail: %s\n", dlerror()); return 1; }

    int (*checkin)(void) = dlsym(h, "jbclient_process_checkin");
    int (*get_physrw)(void) = dlsym(h, "jbclient_root_get_physrw");
    uint32_t (*kr32)(uint64_t) = dlsym(h, "kread32");
    uint64_t (*kr64)(uint64_t) = dlsym(h, "kread64");
    uint64_t (*pr64)(uint64_t) = dlsym(h, "physread64");

    // Step 3: Try checkin
    TRY("checkin") {
        int rc = checkin();
        printf("checkin rc=%d\n", rc);
    } ENDTRY;

    // Step 4: Try physrw
    TRY("physrw") {
        int rc = get_physrw();
        printf("physrw rc=%d\n", rc);
    } ENDTRY;

    // Step 5: Validate
    TRY("kread32") {
        uint32_t v = kr32(0xFFFFFFF01A35C000ULL);
        printf("kbase magic=0x%08X (want FEEDFACF)\n", v);
    } ENDTRY;

    TRY("physread") {
        uint64_t v = pr64(0x20E000000ULL);
        printf("PMGR[0]=0x%016llX\n", (unsigned long long)v);
    } ENDTRY;

    printf("DONE_A\n");
    return 0;
}
CEOF
clang -o /tmp/pmgr4 /tmp/pmgr4.c -arch arm64 2>&1
echo "compile=$?"
ldid -S/tmp/ent.plist /tmp/pmgr4 2>&1
timeout 10 /tmp/pmgr4 2>&1
echo "exit=$?"

sec "APPROACH B: LAUNCHD VIA BOOTSTRAP"
# Write binary that outputs to file
cat > pmgr5.c << 'C5EOF'
#include <stdio.h>
#include <stdint.h>
#include <dlfcn.h>
#include <unistd.h>
#include <signal.h>
#include <setjmp.h>

static sigjmp_buf jmpbuf;
static volatile int in_try = 0;
void handler(int sig) { if (in_try) siglongjmp(jmpbuf, sig); _exit(128+sig); }
#define TRY(label) do { in_try=1; int _sig=sigsetjmp(jmpbuf,1); if(_sig){fprintf(f,"CRASH(%d) %s\n",_sig,label);fflush(f);in_try=0;break;}
#define ENDTRY in_try=0; } while(0)

int main(void) {
    signal(SIGSEGV, handler);
    signal(SIGBUS, handler);
    FILE *f = fopen("/tmp/pmgr5_out.txt","w");
    if(!f) return 1;
    fprintf(f,"pid=%d uid=%d ppid=%d\n",getpid(),getuid(),getppid());

    void *h = dlopen("/var/jb/basebin/libjailbreak.dylib", RTLD_NOW);
    if (!h) { fprintf(f,"dlopen fail\n"); fclose(f); return 1; }

    int (*checkin)(void) = dlsym(h, "jbclient_process_checkin");
    int (*get_physrw)(void) = dlsym(h, "jbclient_root_get_physrw");
    uint32_t (*kr32)(uint64_t) = dlsym(h, "kread32");
    uint64_t (*pr64)(uint64_t) = dlsym(h, "physread64");

    TRY("checkin") {
        int rc = checkin();
        fprintf(f,"checkin rc=%d\n",rc);
    } ENDTRY;

    TRY("physrw") {
        int rc = get_physrw();
        fprintf(f,"physrw rc=%d\n",rc);
    } ENDTRY;

    TRY("magic") {
        uint32_t v = kr32(0xFFFFFFF01A35C000ULL);
        fprintf(f,"kbase magic=0x%08X\n",v);
    } ENDTRY;

    TRY("pmgr") {
        for(int i=0;i<8;i++){
            uint64_t v = pr64(0x20E000000ULL + i*4);
            fprintf(f,"PMGR[0x%02X]=0x%016llX\n",i*4,(unsigned long long)v);
        }
    } ENDTRY;

    fprintf(f,"DONE_B\n");
    fclose(f);
    return 0;
}
C5EOF
clang -o /tmp/pmgr5 /tmp/pmgr5.c -arch arm64 2>&1
ldid -S/tmp/ent.plist /tmp/pmgr5 2>&1
chmod 755 /tmp/pmgr5

# Try multiple launchd loading approaches
cat > /tmp/com.oc.pmgr5.plist << 'PEOF'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>Label</key>
    <string>com.oc.pmgr5</string>
    <key>ProgramArguments</key>
    <array>
        <string>/tmp/pmgr5</string>
    </array>
    <key>RunAtLoad</key>
    <true/>
    <key>UserName</key>
    <string>root</string>
</dict>
</plist>
PEOF

# Try bootstrap system (iOS 15+ way)
launchctl bootstrap system /tmp/com.oc.pmgr5.plist 2>&1
echo "bootstrap rc=$?"
sleep 3
echo "=== OUTPUT B ==="
cat /tmp/pmgr5_out.txt 2>&1
launchctl bootout system/com.oc.pmgr5 2>&1 || true

# If bootstrap didn't work, try legacy load from /tmp
if [ ! -f /tmp/pmgr5_out.txt ]; then
    echo "bootstrap failed, trying legacy load..."
    launchctl load /tmp/com.oc.pmgr5.plist 2>&1
    echo "load rc=$?"
    sleep 3
    cat /tmp/pmgr5_out.txt 2>&1
    launchctl unload /tmp/com.oc.pmgr5.plist 2>&1 || true
fi

sec "APPROACH C: DIMENTIO PIPE"
# Use dimentio's working kread to read specific addresses
# dimentio can read kernel memory — let's leverage that
# Check if dimentio has any options for reading addresses
dimentio -h 2>&1 || true
echo "---"
# Try passing an address to dimentio (some builds support this)
dimentio -r 0x20E000000 2>&1 || true
echo "---"
# Check dimentio version/capabilities
strings /var/jb/usr/bin/dimentio 2>/dev/null | grep -i 'read\|write\|phys\|kread\|usage\|help' | head -20

sec "DONE33"
