export PATH=/var/jb/usr/bin:/var/jb/usr/sbin:/var/jb/bin:/var/jb/sbin:/usr/bin:/usr/sbin:/bin:/sbin:$PATH
set +e
sec() { echo; echo "######## $* ########"; }

sec "JB DAEMON STATUS"
# Check jailbreakd status
launchctl list | grep -i jailbreak 2>&1 || echo "no jailbreakd in launchctl"
ls -la /var/jb/basebin/jailbreakd 2>&1
# Check if jailbreakd is running
ps aux | grep -i jailbreak | grep -v grep 2>&1 || echo "no jailbreakd process"
# Check launchd plist
ls /var/jb/Library/LaunchDaemons/ 2>&1
cat /var/jb/basebin/LaunchDaemons/*.plist 2>&1 | head -30

sec "TRY LDRESTART"
# Try ldrestart to refresh jailbreak state
# This restarts all userspace daemons including jailbreakd
echo "attempting ldrestart..."
# First compile and sign the binary BEFORE ldrestart
cd /tmp

cat > /tmp/ent.plist << 'ENTEOF'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>platform-application</key>
    <true/>
    <key>com.apple.private.security.container-required</key>
    <false/>
    <key>task_for_pid-allow</key>
    <true/>
    <key>com.apple.system-task-ports</key>
    <true/>
    <key>get-task-allow</key>
    <true/>
    <key>com.apple.security.exception.iokit-user-client-class</key>
    <array>
        <string>IOSurfaceRootUserClient</string>
    </array>
</dict>
</plist>
ENTEOF

cat > kr42.c << 'CEOF'
#include <stdio.h>
#include <stdint.h>
#include <dlfcn.h>
#include <unistd.h>
#include <spawn.h>
#include <sys/wait.h>
#include <string.h>
#include <signal.h>
#include <setjmp.h>
extern char **environ;

static sigjmp_buf jmpbuf;
static volatile int in_try = 0;
void handler(int sig) { if(in_try) siglongjmp(jmpbuf,sig); _exit(128+sig); }
#define TRY do { in_try=1; int _s=sigsetjmp(jmpbuf,1); if(_s){printf("SIG=%d\n",_s);fflush(stdout);in_try=0;break;}
#define ENDTRY in_try=0; } while(0)

int main(void) {
    signal(SIGSEGV, handler);
    signal(SIGBUS, handler);
    printf("pid=%d\n",getpid());fflush(stdout);

    char pidstr[16]; snprintf(pidstr,sizeof(pidstr),"%d",getpid());
    char *a[]={"/var/jb/usr/bin/jbctl","proc_set_debugged",pidstr,NULL};
    pid_t jp; posix_spawn(&jp,a[0],NULL,NULL,a,environ);
    int st; waitpid(jp,&st,0);
    printf("debugged\n");fflush(stdout);

    void *jb=dlopen("/var/jb/basebin/libjailbreak.dylib",RTLD_NOW);
    if(!jb){printf("no jb: %s\n",dlerror());return 1;}
    printf("jb=%p\n",jb);fflush(stdout);

    int(*ci)(void)=dlsym(jb,"jbclient_process_checkin");
    int ci_rc=-1;
    TRY { ci_rc=ci(); } ENDTRY;
    printf("checkin=%d\n",ci_rc);fflush(stdout);

    // Get physrw to init primitives
    int(*physrw)(void)=dlsym(jb,"jbclient_root_get_physrw");
    if(physrw){
        int pr=-1;
        TRY { pr=physrw(); } ENDTRY;
        printf("physrw=%d\n",pr);fflush(stdout);
    }

    void *krw=dlopen("/var/jb/usr/lib/libkrw.0.dylib",RTLD_NOW);
    if(!krw){printf("no krw: %s\n",dlerror());return 1;}
    printf("krw=%p\n",krw);fflush(stdout);

    int(*kr)(uint64_t,void*,size_t)=dlsym(krw,"kread");
    uint64_t(*kb)(void)=dlsym(krw,"kbase");

    uint64_t kbase=0;
    TRY { kbase=kb(); } ENDTRY;
    printf("kbase=0x%llX\n",(unsigned long long)kbase);fflush(stdout);

    // Also try the known kbase
    if(!kbase) kbase=0xFFFFFFF01A35C000ULL;

    uint32_t magic=0;
    TRY { kr(kbase,&magic,4); } ENDTRY;
    printf("magic=0x%08X\n",magic);fflush(stdout);

    if(magic==0xFEEDFACF){
        printf("KREAD WORKS\n");
        uint32_t ncmds=0;
        kr(kbase+16,&ncmds,4);
        printf("ncmds=%u\n",ncmds);
        if(ncmds>60) ncmds=60;
        uint64_t off=kbase+32;
        for(uint32_t i=0;i<ncmds;i++){
            uint32_t cmd=0,cmdsize=0;
            kr(off,&cmd,4);
            kr(off+4,&cmdsize,4);
            if(cmdsize<8||cmdsize>0x10000)break;
            if(cmd==0x19){
                char segname[17]={0};
                kr(off+8,segname,16);
                uint64_t vmaddr=0,vmsize=0;
                kr(off+24,&vmaddr,8);
                kr(off+32,&vmsize,8);
                printf("SEG %-16s 0x%llX 0x%llX\n",segname,
                       (unsigned long long)vmaddr,(unsigned long long)vmsize);
            }
            off+=cmdsize;
        }
    }

    fflush(stdout);
    printf("DONE\n");
    return 0;
}
CEOF
clang -o /tmp/kr42 /tmp/kr42.c -arch arm64 2>&1
echo "cc=$?"
ldid -S/tmp/ent.plist /tmp/kr42 2>&1
echo "sign=$?"

# Now try ldrestart to refresh jailbreakd, then run after it comes back
echo "running ldrestart..."
ldrestart 2>&1 &
sleep 8
echo "post-ldrestart"

# Run the binary
timeout 20 /tmp/kr42 2>&1
echo "exit=$?"

sec "DONE42"
