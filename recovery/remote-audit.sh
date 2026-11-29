export PATH=/var/jb/usr/bin:/var/jb/usr/sbin:/var/jb/bin:/var/jb/sbin:/usr/bin:/usr/sbin:/bin:/sbin:$PATH
set +e
sec() { echo; echo "######## $* ########"; }

sec "DIMENTIO KBASE"
# Get current kbase from dimentio
dimentio 2>&1 | head -5

sec "JB STATE"
# Check jailbreakd
ps aux | grep jailbreakd | grep -v grep
launchctl list | grep jailbreak

sec "KREAD DIRECT"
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

cat > kr43.c << 'CEOF'
#include <stdio.h>
#include <stdint.h>
#include <dlfcn.h>
#include <unistd.h>
#include <spawn.h>
#include <sys/wait.h>
#include <string.h>
#include <signal.h>
#include <setjmp.h>
#include <stdlib.h>
extern char **environ;

static sigjmp_buf jmpbuf;
static volatile int in_try = 0;
void sighand(int sig) { if(in_try) siglongjmp(jmpbuf,sig); _exit(128+sig); }
#define TRY do { in_try=1; int _s=sigsetjmp(jmpbuf,1); if(_s){printf("SIG=%d\n",_s);fflush(stdout);in_try=0;break;}
#define ENDTRY in_try=0; } while(0)

int main(int argc, char **argv) {
    signal(SIGSEGV, sighand);
    signal(SIGBUS, sighand);

    // Get kbase from command line (from dimentio)
    uint64_t kbase = 0;
    if(argc>1) kbase = strtoull(argv[1], NULL, 0);
    printf("using kbase=0x%llX\n",(unsigned long long)kbase);fflush(stdout);

    char pidstr[16]; snprintf(pidstr,sizeof(pidstr),"%d",getpid());
    char *a[]={"/var/jb/usr/bin/jbctl","proc_set_debugged",pidstr,NULL};
    pid_t jp; posix_spawn(&jp,a[0],NULL,NULL,a,environ);
    int st; waitpid(jp,&st,0);
    printf("debugged pid=%d\n",getpid());fflush(stdout);

    void *jb=dlopen("/var/jb/basebin/libjailbreak.dylib",RTLD_NOW);
    if(!jb){printf("no jb: %s\n",dlerror());return 1;}

    int(*ci)(void)=dlsym(jb,"jbclient_process_checkin");
    int ci_rc=-1;
    TRY { ci_rc=ci(); } ENDTRY;
    printf("checkin=%d\n",ci_rc);fflush(stdout);
    if(ci_rc!=0){printf("checkin failed\n");return 1;}

    // Try physrw to init primitives
    int(*physrw)(void)=dlsym(jb,"jbclient_root_get_physrw");
    if(physrw){
        int pr=-1;
        TRY { pr=physrw(); } ENDTRY;
        printf("physrw=%d\n",pr);fflush(stdout);
    }

    void *krw=dlopen("/var/jb/usr/lib/libkrw.0.dylib",RTLD_NOW);
    if(!krw){printf("no krw\n");return 1;}
    int(*kr)(uint64_t,void*,size_t)=dlsym(krw,"kread");
    printf("kr=%p\n",(void*)kr);fflush(stdout);

    // Try kread with given kbase
    uint32_t magic=0;
    int rr=-1;
    TRY { rr=kr(kbase,&magic,4); } ENDTRY;
    printf("kread rc=%d magic=0x%08X\n",rr,magic);fflush(stdout);

    if(magic!=0xFEEDFACF){
        printf("magic mismatch\n");
        // Try kbase() anyway
        uint64_t(*kb)(void)=dlsym(krw,"kbase");
        if(kb){
            uint64_t kb_val=0;
            TRY { kb_val=kb(); } ENDTRY;
            printf("kbase()=0x%llX\n",(unsigned long long)kb_val);fflush(stdout);
            if(kb_val){
                TRY { kr(kb_val,&magic,4); } ENDTRY;
                printf("magic2=0x%08X\n",magic);fflush(stdout);
                if(magic==0xFEEDFACF) kbase=kb_val;
            }
        }
    }

    if(magic!=0xFEEDFACF){printf("cannot read kernel\n");return 1;}
    printf("KREAD WORKS kbase=0x%llX\n",(unsigned long long)kbase);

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
    fflush(stdout);
    printf("DONE\n");
    return 0;
}
CEOF
clang -o /tmp/kr43 /tmp/kr43.c -arch arm64 2>&1
echo "cc=$?"
ldid -S/tmp/ent.plist /tmp/kr43 2>&1

# Extract kbase from dimentio
KBASE=$(dimentio 2>&1 | grep -o 'kbase=0x[0-9a-fA-F]*' | head -1 | cut -d= -f2)
echo "dimentio kbase=$KBASE"

# If dimentio doesn't give kbase, use the known value
if [ -z "$KBASE" ]; then
    KBASE="0xFFFFFFF01A35C000"
    echo "using fallback kbase=$KBASE"
fi

timeout 20 /tmp/kr43 "$KBASE" 2>&1
echo "exit=$?"

sec "DONE43"
