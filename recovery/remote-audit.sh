export PATH=/var/jb/usr/bin:/var/jb/usr/sbin:/var/jb/bin:/var/jb/sbin:/usr/bin:/usr/sbin:/bin:/sbin:$PATH
set +e
sec() { echo; echo "######## $* ########"; }

cd /tmp

# Use dimentio's EXACT entitlements
cat > /tmp/ent.plist << 'ENTEOF'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>get-task-allow</key>
    <true/>
    <key>task_for_pid-allow</key>
    <true/>
    <key>platform-application</key>
    <true/>
    <key>com.apple.private.kernel.get-kext-info</key>
    <true/>
    <key>com.apple.private.security.no-container</key>
    <true/>
    <key>com.apple.security.iokit-user-client-class</key>
    <string>AppleMobileApNonceUserClient</string>
    <key>com.apple.system-task-ports</key>
    <true/>
    <key>com.apple.security.exception.iokit-user-client-class</key>
    <array>
        <string>IOSurfaceRootUserClient</string>
    </array>
</dict>
</plist>
ENTEOF

sec "INIT WITH DIMENTIO ENTS"
cat > /tmp/kinit2.c << 'CEOF'
#include <stdio.h>
#include <stdlib.h>
#include <dlfcn.h>
#include <stdint.h>
#include <string.h>
#include <unistd.h>
#include <setjmp.h>
#include <signal.h>

static jmp_buf jbuf;
static void crash_handler(int s){longjmp(jbuf,s);}

typedef int (*kread_buf_t)(uint64_t addr, void *buf, size_t sz);

int main(void) {
    void *dim = dlopen("/var/jb/usr/lib/libdimentio.0.dylib", RTLD_NOW);
    if(!dim){printf("dlopen: %s\n",dlerror());return 1;}

    int(*init)(void) = dlsym(dim, "dimentio_init");

    // Redirect stdout to capture init's output
    int pfd[2]; pipe(pfd);
    int sout = dup(1);
    dup2(pfd[1], 1);

    int rc = init();

    fflush(stdout);
    dup2(sout, 1);
    close(pfd[1]);
    char cap[8192]={0};
    read(pfd[0], cap, sizeof(cap)-1);
    close(pfd[0]);

    printf("init()=%d\n", rc);
    printf("output:\n%s\n", cap);

    if(rc != 0) {
        printf("FAILED rc=%d\n", rc);
        return 1;
    }

    // Parse kbase
    uint64_t kbase = 0;
    char *p = strstr(cap, "kbase: ");
    if(p) kbase = strtoull(p+7, NULL, 16);
    printf("kbase=0x%llx\n", (unsigned long long)kbase);

    // Get dylib base
    Dl_info info;
    dladdr(init, &info);
    uint64_t base = (uint64_t)info.dli_fbase;
    printf("base=%p\n", (void*)base);

    // Parse mach-o to find __DATA
    uint32_t *mh = (uint32_t*)base;
    uint32_t ncmds = mh[4];
    uint8_t *lc = (uint8_t*)(base + 32);

    uint64_t text_va=0, text_sz=0, data_va=0, data_sz=0;
    for(uint32_t i=0; i<ncmds && i<32; i++) {
        uint32_t cmd = *(uint32_t*)lc;
        uint32_t csz = *(uint32_t*)(lc+4);
        if(cmd == 0x19) {
            char *nm = (char*)(lc+8);
            uint64_t va = *(uint64_t*)(lc+24);
            uint64_t vs = *(uint64_t*)(lc+32);
            if(strncmp(nm,"__TEXT",6)==0){text_va=va;text_sz=vs;}
            if(strncmp(nm,"__DATA",6)==0){data_va=va;data_sz=vs;}
        }
        lc += csz;
    }

    int64_t slide = (int64_t)base - (int64_t)text_va;
    uint64_t ds = data_va + slide;
    uint64_t tlo = text_va + slide;
    uint64_t thi = tlo + text_sz;

    printf("slide=0x%llx data@0x%llx[0x%llx]\n",
           (unsigned long long)slide, (unsigned long long)ds, (unsigned long long)data_sz);

    // Scan data for function pointers
    signal(SIGSEGV, crash_handler);
    signal(SIGBUS, crash_handler);

    int idx = 0;
    for(uint64_t off=0; off<data_sz && idx<20; off+=8) {
        if(setjmp(jbuf)==0) {
            uint64_t val = *(uint64_t*)(ds+off);
            if(val >= tlo && val < thi) {
                printf("  data+0x%04llx = 0x%llx", (unsigned long long)off, (unsigned long long)val);

                // Try it as kread
                if(kbase) {
                    if(setjmp(jbuf)==0) {
                        uint64_t result = 0;
                        kread_buf_t kr = (kread_buf_t)val;
                        int r = kr(kbase, &result, 8);
                        printf(" -> kread(kbase)=%d val=0x%llx", r, (unsigned long long)result);
                        if(r==0 && (result & 0xFFFFFFFF) == 0xFEEDFACF) {
                            printf(" *** KREAD FOUND! ***");
                        }
                    } else {
                        printf(" -> CRASH");
                    }
                }
                printf("\n");
                idx++;
            }
        }
    }

    int(*term)(void) = dlsym(dim, "dimentio_term");
    if(term) term();
    printf("\nDONE\n");
    return 0;
}
CEOF

clang -o /tmp/kinit2 /tmp/kinit2.c -arch arm64 -Wno-deprecated-declarations 2>&1
echo "compile=$?"
ldid -S/tmp/ent.plist /tmp/kinit2 2>&1
jbctl proc_set_debugged $$ 2>&1
timeout 20 /tmp/kinit2 2>&1
echo "run_exit=$?"

sec "DONE51"
