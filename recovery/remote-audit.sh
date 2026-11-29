export PATH=/var/jb/usr/bin:/var/jb/usr/sbin:/var/jb/bin:/var/jb/sbin:/usr/bin:/usr/sbin:/bin:/sbin:$PATH
set +e
sec() { echo; echo "######## $* ########"; }

sec "KREAD RETRY"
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

cat > kr40.c << 'CEOF'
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

    // 1. proc_set_debugged
    char pidstr[16]; snprintf(pidstr,sizeof(pidstr),"%d",getpid());
    char *a[]={"/var/jb/usr/bin/jbctl","proc_set_debugged",pidstr,NULL};
    pid_t jp; posix_spawn(&jp,a[0],NULL,NULL,a,environ);
    int st; waitpid(jp,&st,0);
    printf("debugged\n");fflush(stdout);

    // Small delay to let daemon process
    usleep(100000);

    // 2. Load libjailbreak
    void *jb=dlopen("/var/jb/basebin/libjailbreak.dylib",RTLD_NOW);
    printf("jb=%p\n",jb);fflush(stdout);
    if(!jb) return 1;

    // 3. Try checkin with crash protection
    int(*ci)(void)=dlsym(jb,"jbclient_process_checkin");
    int ci_rc = -999;
    TRY {
        ci_rc = ci();
    } ENDTRY;
    printf("checkin=%d\n",ci_rc);fflush(stdout);
    if(ci_rc != 0) {
        // Try again after another delay
        usleep(200000);
        TRY {
            ci_rc = ci();
        } ENDTRY;
        printf("checkin2=%d\n",ci_rc);fflush(stdout);
    }

    // 4. Load libkrw regardless
    void *krw=dlopen("/var/jb/usr/lib/libkrw.0.dylib",RTLD_NOW);
    printf("krw=%p\n",krw);fflush(stdout);
    if(!krw){printf("no krw: %s\n",dlerror());return 1;}

    int(*kr)(uint64_t,void*,size_t)=dlsym(krw,"kread");
    uint64_t(*kb)(void)=dlsym(krw,"kbase");
    printf("kr=%p kb=%p\n",(void*)kr,(void*)kb);fflush(stdout);

    // 5. Try kbase
    uint64_t kbase = 0;
    TRY {
        kbase = kb();
    } ENDTRY;
    printf("kbase=0x%llX\n",(unsigned long long)kbase);fflush(stdout);
    if(!kbase) return 1;

    // 6. Read magic
    uint32_t magic=0;
    TRY {
        kr(kbase,&magic,4);
    } ENDTRY;
    printf("magic=0x%08X\n",magic);fflush(stdout);
    if(magic!=0xFEEDFACF){printf("bad\n");return 1;}

    // 7. Parse segments
    uint32_t ncmds=0;
    kr(kbase+16,&ncmds,4);
    printf("ncmds=%u\n",ncmds);fflush(stdout);
    if(ncmds>60) ncmds=60;

    uint64_t off=kbase+32;
    for(uint32_t i=0;i<ncmds;i++){
        uint32_t cmd=0,cmdsize=0;
        kr(off,&cmd,4);
        kr(off+4,&cmdsize,4);
        if(cmdsize<8||cmdsize>0x10000)break;
        if(cmd==0x19){ // LC_SEGMENT_64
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
    fflush(stdout);
    printf("DONE\n");
    return 0;
}
CEOF
clang -o /tmp/kr40 /tmp/kr40.c -arch arm64 2>&1
echo "cc=$?"
ldid -S/tmp/ent.plist /tmp/kr40 2>&1
echo "sign=$?"

# Try multiple times in case of transient failures
for attempt in 1 2 3; do
    echo "--- attempt $attempt ---"
    timeout 15 /tmp/kr40 2>&1
    rc=$?
    echo "exit=$rc"
    if [ $rc -eq 0 ]; then break; fi
    sleep 1
done

sec "DONE40"
