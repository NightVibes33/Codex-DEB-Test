export PATH=/var/jb/usr/bin:/var/jb/usr/sbin:/var/jb/bin:/var/jb/sbin:/usr/bin:/usr/sbin:/bin:/sbin:$PATH
set +e
sec() { echo; echo "######## $* ########"; }

sec "KREAD WITH PHYSRW INIT"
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

cat > kr41.c << 'CEOF'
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

    // 2. Load libjailbreak
    void *jb=dlopen("/var/jb/basebin/libjailbreak.dylib",RTLD_NOW);
    if(!jb){printf("no jb\n");return 1;}

    // 3. Checkin
    int(*ci)(void)=dlsym(jb,"jbclient_process_checkin");
    int rc=ci();
    printf("checkin=%d\n",rc);fflush(stdout);

    // 4. Get physrw (this was in deploy36 and may init the krw primitives)
    int(*physrw)(void)=dlsym(jb,"jbclient_root_get_physrw");
    printf("physrw_fn=%p\n",(void*)physrw);fflush(stdout);
    if(physrw){
        int pr=0;
        TRY { pr=physrw(); } ENDTRY;
        printf("physrw=%d\n",pr);fflush(stdout);
        // Call twice like deploy36 did
        usleep(50000);
        TRY { pr=physrw(); } ENDTRY;
        printf("physrw2=%d\n",pr);fflush(stdout);
    }

    // 5. Load libkrw
    void *krw=dlopen("/var/jb/usr/lib/libkrw.0.dylib",RTLD_NOW);
    if(!krw){printf("no krw\n");return 1;}
    int(*kr)(uint64_t,void*,size_t)=dlsym(krw,"kread");
    uint64_t(*kb)(void)=dlsym(krw,"kbase");

    // 6. kbase
    uint64_t kbase=0;
    TRY { kbase=kb(); } ENDTRY;
    printf("kbase=0x%llX\n",(unsigned long long)kbase);fflush(stdout);

    if(!kbase){
        // Try alternative: read kbase from libjailbreak
        // Dopamine stores kernel base in a known location
        uint64_t(*jb_kb)(void)=dlsym(jb,"unsandbox");
        // Actually, try using dimentio to get kbase
        printf("kbase failed, trying dimentio\n");fflush(stdout);
        // Known kbase from previous runs
        kbase = 0xFFFFFFF01A35C000ULL;
        printf("using known kbase=0x%llX\n",(unsigned long long)kbase);fflush(stdout);
    }

    // 7. Try kread with known kbase
    uint32_t magic=0;
    int rr=-1;
    TRY { rr=kr(kbase,&magic,4); } ENDTRY;
    printf("kread rc=%d magic=0x%08X\n",rr,magic);fflush(stdout);

    if(magic==0xFEEDFACF){
        printf("KREAD WORKS!\n");fflush(stdout);
        // Parse segments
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
    } else {
        printf("kread failed too\n");
    }

    fflush(stdout);
    printf("DONE\n");
    return 0;
}
CEOF
clang -o /tmp/kr41 /tmp/kr41.c -arch arm64 2>&1
echo "cc=$?"
ldid -S/tmp/ent.plist /tmp/kr41 2>&1
timeout 20 /tmp/kr41 2>&1
echo "exit=$?"

sec "DONE41"
