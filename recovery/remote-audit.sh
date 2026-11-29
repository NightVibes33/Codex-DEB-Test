export PATH=/var/jb/usr/bin:/var/jb/usr/sbin:/var/jb/bin:/var/jb/sbin:/usr/bin:/usr/sbin:/bin:/sbin:$PATH
set +e
sec() { echo; echo "######## $* ########"; }

sec "KREAD SEGMENTS"
cd /tmp

# Write entitlements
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

cat > kr39.c << 'CEOF'
#include <stdio.h>
#include <stdint.h>
#include <dlfcn.h>
#include <unistd.h>
#include <spawn.h>
#include <sys/wait.h>
#include <string.h>
extern char **environ;

int main(void) {
    printf("pid=%d\n",getpid());fflush(stdout);

    char pidstr[16]; snprintf(pidstr,sizeof(pidstr),"%d",getpid());
    char *a[]={"/var/jb/usr/bin/jbctl","proc_set_debugged",pidstr,NULL};
    pid_t jp; posix_spawn(&jp,a[0],NULL,NULL,a,environ);
    int st; waitpid(jp,&st,0);
    printf("debugged done\n");fflush(stdout);

    void *jb=dlopen("/var/jb/basebin/libjailbreak.dylib",RTLD_NOW);
    printf("jb=%p\n",jb);fflush(stdout);
    if(!jb){printf("no jb: %s\n",dlerror());return 1;}

    int(*ci)(void)=dlsym(jb,"jbclient_process_checkin");
    printf("ci=%p\n",(void*)ci);fflush(stdout);
    if(!ci){printf("no ci\n");return 1;}

    int rc=ci();
    printf("checkin=%d\n",rc);fflush(stdout);

    void *krw=dlopen("/var/jb/usr/lib/libkrw.0.dylib",RTLD_NOW);
    printf("krw=%p\n",krw);fflush(stdout);
    if(!krw){printf("no krw: %s\n",dlerror());return 1;}

    int(*kr)(uint64_t,void*,size_t)=dlsym(krw,"kread");
    uint64_t(*kb)(void)=dlsym(krw,"kbase");
    printf("kr=%p kb=%p\n",(void*)kr,(void*)kb);fflush(stdout);

    uint64_t kbase=kb();
    printf("kbase=0x%llX\n",(unsigned long long)kbase);fflush(stdout);

    uint32_t magic=0;
    int rr=kr(kbase,&magic,4);
    printf("kread rc=%d magic=0x%08X\n",rr,magic);fflush(stdout);
    if(magic!=0xFEEDFACF){printf("bad magic\n");return 1;}

    // Parse Mach-O load commands to find segments
    uint32_t ncmds=0;
    kr(kbase+16,&ncmds,4);
    printf("ncmds=%u\n",ncmds);fflush(stdout);

    uint64_t off=kbase+32;
    for(uint32_t i=0;i<ncmds&&i<40;i++){
        uint32_t cmd=0,cmdsize=0;
        kr(off,&cmd,4);
        kr(off+4,&cmdsize,4);
        if(cmdsize<8||cmdsize>4096)break;
        if(cmd==0x19){ // LC_SEGMENT_64
            char segname[17]={0};
            kr(off+8,segname,16);
            uint64_t vmaddr=0,vmsize=0;
            kr(off+24,&vmaddr,8);
            kr(off+32,&vmsize,8);
            printf("SEG %-16s VA=0x%llX sz=0x%llX\n",segname,
                   (unsigned long long)vmaddr,(unsigned long long)vmsize);
        }
        off+=cmdsize;
    }
    fflush(stdout);
    printf("DONE\n");
    return 0;
}
CEOF
clang -o /tmp/kr39 /tmp/kr39.c -arch arm64 2>&1
echo "cc=$?"
ldid -S/tmp/ent.plist /tmp/kr39 2>&1
echo "sign=$?"
timeout 15 /tmp/kr39 2>&1
echo "exit=$?"

sec "DONE39"
