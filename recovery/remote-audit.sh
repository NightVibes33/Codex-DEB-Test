export PATH=/var/jb/usr/bin:/var/jb/usr/sbin:/var/jb/bin:/var/jb/sbin:/usr/bin:/usr/sbin:/bin:/sbin:$PATH
set +e
sec() { echo; echo "######## $* ########"; }

sec "ALL KRW METHODS"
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

cat > kr44.c << 'CEOF'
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

int main(void) {
    signal(SIGSEGV, sighand);
    signal(SIGBUS, sighand);

    uint64_t kbase = 0xFFFFFFF01A35C000ULL;
    printf("target kbase=0x%llX pid=%d\n",(unsigned long long)kbase,getpid());fflush(stdout);

    char pidstr[16]; snprintf(pidstr,sizeof(pidstr),"%d",getpid());
    char *a[]={"/var/jb/usr/bin/jbctl","proc_set_debugged",pidstr,NULL};
    pid_t jp; posix_spawn(&jp,a[0],NULL,NULL,a,environ);
    int st; waitpid(jp,&st,0);
    printf("debugged\n");fflush(stdout);

    // Load libjailbreak
    void *jb=dlopen("/var/jb/basebin/libjailbreak.dylib",RTLD_NOW);
    if(!jb){printf("no jb\n");return 1;}

    // Checkin
    int(*ci)(void)=dlsym(jb,"jbclient_process_checkin");
    int crc=-1;
    TRY { crc=ci(); } ENDTRY;
    printf("checkin=%d\n",crc);fflush(stdout);

    // Get physrw
    int(*physrw)(void)=dlsym(jb,"jbclient_root_get_physrw");
    if(physrw){
        int pr=-1;
        TRY { pr=physrw(); } ENDTRY;
        printf("physrw=%d\n",pr);fflush(stdout);
    }

    // METHOD 1: libjailbreak kread64/kwrite64
    printf("\n=== METHOD 1: libjailbreak kread64 ===\n");
    uint64_t(*jb_kread64)(uint64_t)=dlsym(jb,"kread64");
    void(*jb_kwrite64)(uint64_t,uint64_t)=dlsym(jb,"kwrite64");
    printf("jb_kread64=%p jb_kwrite64=%p\n",(void*)jb_kread64,(void*)jb_kwrite64);
    if(jb_kread64){
        uint64_t val=0;
        TRY { val=jb_kread64(kbase); } ENDTRY;
        printf("jb_kread64(kbase)=0x%llX magic=0x%08X\n",(unsigned long long)val,(uint32_t)(val&0xFFFFFFFF));
    }

    // METHOD 2: libjailbreak physread64
    printf("\n=== METHOD 2: libjailbreak physread64 ===\n");
    uint64_t(*physread64)(uint64_t,uint64_t)=dlsym(jb,"physread64");
    printf("physread64=%p\n",(void*)physread64);
    // Can't use - needs physical address, not virtual

    // METHOD 3: libkrw kread
    printf("\n=== METHOD 3: libkrw kread ===\n");
    void *krw=dlopen("/var/jb/usr/lib/libkrw.0.dylib",RTLD_NOW);
    if(krw){
        int(*kr)(uint64_t,void*,size_t)=dlsym(krw,"kread");
        int(*kw)(uint64_t,const void*,size_t)=dlsym(krw,"kwrite");
        uint64_t(*kb)(void)=dlsym(krw,"kbase");
        printf("kr=%p kw=%p kb=%p\n",(void*)kr,(void*)kw,(void*)kb);

        // Try kread
        uint32_t magic=0;
        int rr=-99;
        TRY { rr=kr(kbase,&magic,4); } ENDTRY;
        printf("kread rc=%d magic=0x%08X\n",rr,magic);

        // Try kbase
        uint64_t kb_val=0;
        TRY { kb_val=kb(); } ENDTRY;
        printf("kbase()=0x%llX\n",(unsigned long long)kb_val);
    } else {
        printf("no libkrw: %s\n",dlerror());
    }

    // METHOD 4: libkrw-dopamine directly
    printf("\n=== METHOD 4: libkrw-dopamine ===\n");
    void *dop=dlopen("/var/jb/usr/lib/libkrw/libkrw-dopamine.dylib",RTLD_NOW);
    if(dop){
        void *init=dlsym(dop,"krw_initializer");
        void *kcall=dlsym(dop,"kcall");
        printf("init=%p kcall=%p\n",init,kcall);
        // Don't call init - it segfaults
    } else {
        printf("no dop: %s\n",dlerror());
    }

    // METHOD 5: Check gPrimitives in libjailbreak
    printf("\n=== METHOD 5: gPrimitives ===\n");
    uint64_t *gp = (uint64_t*)dlsym(jb, "gPrimitives");
    if(gp){
        printf("gPrimitives=%p\n",(void*)gp);
        for(int i=0;i<8;i++){
            uint64_t v=0;
            TRY { v=gp[i]; } ENDTRY;
            printf("  [%d] = 0x%llX\n",i,(unsigned long long)v);
        }
    }

    // METHOD 6: Check if jailbreakd has kread via XPC
    // The jbctl binary can do proc_set_debugged, maybe there's a kread command?
    printf("\n=== METHOD 6: jbctl help ===\n");
    char *b[]={"/var/jb/usr/bin/jbctl","--help",NULL};
    pid_t hp;
    posix_spawn_file_actions_t fa;
    posix_spawn_file_actions_init(&fa);
    posix_spawn(&hp,b[0],NULL,NULL,b,environ);
    waitpid(hp,&st,0);

    // Also try "jbctl update" which might show options
    printf("\n=== jbctl no args ===\n");
    char *c[]={"/var/jb/usr/bin/jbctl",NULL};
    posix_spawn(&hp,c[0],NULL,NULL,c,environ);
    waitpid(hp,&st,0);

    fflush(stdout);
    printf("\nDONE\n");
    return 0;
}
CEOF
clang -o /tmp/kr44 /tmp/kr44.c -arch arm64 2>&1
echo "cc=$?"
ldid -S/tmp/ent.plist /tmp/kr44 2>&1
timeout 20 /tmp/kr44 2>&1
echo "exit=$?"

sec "DONE44"
