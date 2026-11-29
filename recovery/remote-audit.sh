export PATH=/var/jb/usr/bin:/var/jb/usr/sbin:/var/jb/bin:/var/jb/sbin:/usr/bin:/usr/sbin:/bin:/sbin:$PATH
set +e
sec() { echo; echo "######## $* ########"; }

sec "LIBDIMENTIO EXPLORATION"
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

# First, dump libdimentio exports
echo "=== libdimentio exports ==="
nm -gU /var/jb/usr/lib/libdimentio.0.dylib 2>&1 | head -60

echo ""
echo "=== libdimentio strings ==="
strings /var/jb/usr/lib/libdimentio.0.dylib 2>&1 | grep -iE 'kread|kwrite|read|write|init|base|kern|phys|virt' | head -30

sec "TRY LIBDIMENTIO"
cat > kd46.c << 'CEOF'
#include <stdio.h>
#include <stdint.h>
#include <dlfcn.h>
#include <unistd.h>
#include <signal.h>
#include <setjmp.h>
#include <spawn.h>
#include <sys/wait.h>
extern char **environ;

static sigjmp_buf jmpbuf;
static volatile int in_try = 0;
void sighand(int sig) { if(in_try) siglongjmp(jmpbuf,sig); _exit(128+sig); }
#define TRY do { in_try=1; int _s=sigsetjmp(jmpbuf,1); if(_s){printf("SIG=%d\n",_s);fflush(stdout);in_try=0;break;}
#define ENDTRY in_try=0; } while(0)

int main(void) {
    signal(SIGSEGV, sighand);
    signal(SIGBUS, sighand);

    // proc_set_debugged first
    char pidstr[16]; snprintf(pidstr,sizeof(pidstr),"%d",getpid());
    char *a[]={"/var/jb/usr/bin/jbctl","proc_set_debugged",pidstr,NULL};
    pid_t jp; posix_spawn(&jp,a[0],NULL,NULL,a,environ);
    int st; waitpid(jp,&st,0);

    void *dim = dlopen("/var/jb/usr/lib/libdimentio.0.dylib", RTLD_NOW);
    if(!dim){printf("no libdimentio: %s\n",dlerror());return 1;}
    printf("libdimentio=%p\n",dim);fflush(stdout);

    // Try common dimentio API functions
    // dimentio_init, kread_buf, kwrite_buf, etc.
    void *init = dlsym(dim, "dimentio_init");
    void *kread_buf = dlsym(dim, "kread_buf");
    void *kwrite_buf = dlsym(dim, "kwrite_buf");
    void *kread64 = dlsym(dim, "kread64");
    void *kwrite64 = dlsym(dim, "kwrite64");
    void *get_kbase = dlsym(dim, "get_kbase");
    void *dimentio_term = dlsym(dim, "dimentio_term");

    printf("init=%p kread_buf=%p kwrite_buf=%p\n",init,kread_buf,kwrite_buf);
    printf("kread64=%p kwrite64=%p get_kbase=%p term=%p\n",kread64,kwrite64,get_kbase,dimentio_term);
    fflush(stdout);

    // Try init
    if(init){
        int(*init_fn)(uint64_t,int(*)(uint64_t),int(*)(uint64_t)) = init;
        // Try with no callbacks
        int rc=-1;
        // Try different init signatures
        // Common: dimentio_init(uint64_t flags, kread_func, kwrite_func)
        // Or: dimentio_init(void)
        // Let's try void first
        int(*init_void)(void) = init;
        TRY { rc=init_void(); } ENDTRY;
        printf("init()=%d\n",rc);fflush(stdout);
    }

    // Try get_kbase
    if(get_kbase){
        uint64_t(*gkb)(void) = get_kbase;
        uint64_t kb=0;
        TRY { kb=gkb(); } ENDTRY;
        printf("get_kbase()=0x%llX\n",(unsigned long long)kb);fflush(stdout);
    }

    // Try kread64
    if(kread64){
        uint64_t(*kr64)(uint64_t) = kread64;
        uint64_t val=0;
        TRY { val=kr64(0xFFFFFFF01A35C000ULL); } ENDTRY;
        printf("kread64(kbase)=0x%llX magic=0x%08X\n",(unsigned long long)val,(uint32_t)(val&0xFFFFFFFF));
        fflush(stdout);
    }

    printf("DONE\n");
    return 0;
}
CEOF
clang -o /tmp/kd46 /tmp/kd46.c -arch arm64 -L/var/jb/usr/lib 2>&1
echo "cc=$?"
ldid -S/tmp/ent.plist /tmp/kd46 2>&1
timeout 20 /tmp/kd46 2>&1
echo "exit=$?"

sec "DONE46"
