export PATH=/var/jb/usr/bin:/var/jb/usr/sbin:/var/jb/bin:/var/jb/sbin:/usr/bin:/usr/sbin:/bin:/sbin:$PATH
set +e
sec() { echo; echo "######## $* ########"; }

sec "KREAD SEGMENTS"
cd /tmp

cat > kr38.c << 'CEOF'
#include <stdio.h>
#include <stdint.h>
#include <dlfcn.h>
#include <unistd.h>
#include <spawn.h>
#include <sys/wait.h>
#include <string.h>
extern char **environ;

int main(void) {
    char pidstr[16]; snprintf(pidstr,sizeof(pidstr),"%d",getpid());
    char *a[]={"/var/jb/usr/bin/jbctl","proc_set_debugged",pidstr,NULL};
    pid_t jp; posix_spawn(&jp,a[0],NULL,NULL,a,environ);
    int st; waitpid(jp,&st,0);

    void *jb=dlopen("/var/jb/basebin/libjailbreak.dylib",RTLD_NOW);
    if(!jb){printf("no jb\n");return 1;}
    int(*ci)(void)=dlsym(jb,"jbclient_process_checkin");
    if(!ci){printf("no ci\n");return 1;}
    int rc=ci();
    printf("checkin=%d\n",rc);fflush(stdout);

    void *krw=dlopen("/var/jb/usr/lib/libkrw.0.dylib",RTLD_NOW);
    if(!krw){printf("no krw: %s\n",dlerror());return 1;}
    int(*kr)(uint64_t,void*,size_t)=dlsym(krw,"kread");
    uint64_t(*kb)(void)=dlsym(krw,"kbase");
    if(!kr||!kb){printf("no funcs\n");return 1;}

    uint64_t kbase=kb();
    printf("kbase=0x%llX\n",(unsigned long long)kbase);

    uint32_t magic=0;
    kr(kbase,&magic,4);
    printf("magic=0x%08X\n",magic);
    if(magic!=0xFEEDFACF){printf("bad magic\n");return 1;}

    // Parse Mach-O segments
    uint32_t ncmds=0;
    kr(kbase+16,&ncmds,4);
    printf("ncmds=%u\n",ncmds);

    uint64_t off=kbase+32; // after mach_header_64 (32 bytes)
    for(uint32_t i=0;i<ncmds&&i<40;i++){
        uint32_t cmd=0,cmdsize=0;
        kr(off,&cmd,4);
        kr(off+4,&cmdsize,4);
        if(cmdsize==0)break;
        if(cmd==0x19){ // LC_SEGMENT_64
            char segname[17]={0};
            kr(off+8,segname,16);
            uint64_t vmaddr=0,vmsize=0;
            kr(off+24,&vmaddr,8);
            kr(off+32,&vmsize,8);
            printf("SEG %-16s 0x%llX sz=0x%llX\n",segname,
                   (unsigned long long)vmaddr,(unsigned long long)vmsize);
        }
        off+=cmdsize;
    }
    fflush(stdout);
    printf("DONE\n");
    return 0;
}
CEOF
clang -o /tmp/kr38 /tmp/kr38.c -arch arm64 2>&1
echo "cc=$?"
ldid -S/tmp/ent.plist /tmp/kr38 2>&1
timeout 15 /tmp/kr38 2>&1
echo "exit=$?"

sec "DONE38"
