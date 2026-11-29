export PATH=/var/jb/usr/bin:/var/jb/usr/sbin:/var/jb/bin:/var/jb/sbin:/usr/bin:/usr/sbin:/bin:/sbin:$PATH
set +e
sec() { echo; echo "######## $* ########"; }

sec "DIMENTIO KREAD VIA LIBRARY"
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

cat > /tmp/kover.c << 'CEOF'
#include <stdio.h>
#include <stdlib.h>
#include <dlfcn.h>
#include <stdint.h>
#include <string.h>
#include <unistd.h>
#include <mach/mach.h>
#include <setjmp.h>
#include <signal.h>

static jmp_buf jbuf;
static void crash_handler(int s){longjmp(jbuf,s);}

// dimentio source defines these as global (non-static) variables:
// kread_buf_t kread_buf;   // typedef kern_return_t (*kread_buf_t)(uint64_t addr, void *buf, size_t sz)
// kwrite_buf_t kwrite_buf;
// They are NOT exported via __attribute__((visibility)), but they ARE
// in the dylib's symbol table as private external symbols.
// dlsym won't find them, but we can find them by scanning.

typedef kern_return_t (*kread_buf_t)(uint64_t addr, void *buf, size_t sz);
typedef kern_return_t (*kwrite_buf_t)(uint64_t addr, const void *buf, size_t sz);

int main(int argc, char **argv) {
    void *dim = dlopen("/var/jb/usr/lib/libdimentio.0.dylib", RTLD_NOW);
    if(!dim){printf("dlopen fail: %s\n",dlerror());return 1;}

    // Get base address
    Dl_info info;
    void *init_fn = dlsym(dim, "dimentio_init");
    if(!dladdr(init_fn, &info)){printf("dladdr fail\n");return 1;}

    uint64_t base = (uint64_t)info.dli_fbase;
    printf("dylib base: %p\n", info.dli_fbase);
    printf("init at: %p (offset 0x%llx)\n", init_fn, (uint64_t)init_fn - base);

    // Call init - capture stdout
    int pfd[2];
    if(pipe(pfd)<0){perror("pipe");return 1;}
    int sout = dup(1);
    dup2(pfd[1], 1);

    int(*initf)(void) = (int(*)(void))init_fn;
    int rc = initf();

    fflush(stdout);
    dup2(sout, 1);
    close(pfd[1]);

    char capbuf[8192]={0};
    read(pfd[0], capbuf, sizeof(capbuf)-1);
    close(pfd[0]);

    printf("init()=%d\n", rc);

    // Parse kbase
    uint64_t kbase = 0;
    char *p = strstr(capbuf, "kbase: ");
    if(p) kbase = strtoull(p+7, NULL, 16);
    printf("kbase=0x%llx\n", (unsigned long long)kbase);

    if(rc != 0 || kbase == 0) {
        printf("FAILED\n");
        return 1;
    }

    // Now scan dylib's data segment for the kread_buf/kwrite_buf function pointers
    // After init(), these should be set to point to internal functions
    // Parse mach-o header to find __DATA segment
    uint32_t *mh = (uint32_t*)base;
    if(*mh != 0xFEEDFACF) {
        printf("bad magic: 0x%x\n", *mh);
        return 1;
    }

    uint32_t ncmds = mh[4];
    uint32_t sizeofcmds = mh[5];
    uint8_t *lc = (uint8_t*)(base + 32); // after mach_header_64

    uint64_t text_vmaddr = 0, text_vmsize = 0;
    uint64_t data_vmaddr = 0, data_vmsize = 0;
    uint64_t data_fileoff = 0;

    for(uint32_t i = 0; i < ncmds && i < 32; i++) {
        uint32_t cmd = *(uint32_t*)lc;
        uint32_t csz = *(uint32_t*)(lc+4);
        if(cmd == 0x19) { // LC_SEGMENT_64
            char *name = (char*)(lc+8);
            uint64_t va = *(uint64_t*)(lc+24);
            uint64_t vs = *(uint64_t*)(lc+32);
            uint64_t fo = *(uint64_t*)(lc+40);
            printf("seg %.16s va=0x%llx sz=0x%llx fo=0x%llx\n",
                   name, (unsigned long long)va, (unsigned long long)vs, (unsigned long long)fo);
            if(strncmp(name, "__TEXT", 6)==0) { text_vmaddr=va; text_vmsize=vs; }
            if(strncmp(name, "__DATA", 6)==0) { data_vmaddr=va; data_vmsize=vs; data_fileoff=fo; }
        }
        lc += csz;
    }

    // The slide is base - text_vmaddr (since __TEXT is first and contains the header)
    int64_t slide = (int64_t)base - (int64_t)text_vmaddr;
    printf("slide=0x%llx\n", (unsigned long long)slide);

    uint64_t data_start = data_vmaddr + slide;
    printf("data segment at 0x%llx size 0x%llx\n",
           (unsigned long long)data_start, (unsigned long long)data_vmsize);

    // Scan data segment for values that look like function pointers
    // (pointing into the dylib's text segment)
    uint64_t text_lo = text_vmaddr + slide;
    uint64_t text_hi = text_lo + text_vmsize;

    printf("\nScanning __DATA for func ptrs in [0x%llx, 0x%llx)...\n",
           (unsigned long long)text_lo, (unsigned long long)text_hi);

    kread_buf_t found_kread = NULL;
    kwrite_buf_t found_kwrite = NULL;
    int nfound = 0;

    signal(SIGSEGV, crash_handler);
    signal(SIGBUS, crash_handler);

    for(uint64_t off = 0; off < data_vmsize; off += 8) {
        if(setjmp(jbuf)==0) {
            uint64_t val = *(uint64_t*)(data_start + off);
            if(val >= text_lo && val < text_hi) {
                printf("  data+0x%04llx = 0x%llx (func ptr #%d)\n",
                       (unsigned long long)off, (unsigned long long)val, nfound);
                // The first two function pointers in the data segment after init
                // are likely kread_buf and kwrite_buf
                if(nfound == 0) found_kread = (kread_buf_t)val;
                if(nfound == 1) found_kwrite = (kwrite_buf_t)val;
                nfound++;
                if(nfound > 15) break; // don't go crazy
            }
        }
    }

    printf("\nFound %d potential func ptrs\n", nfound);

    // Try each found pointer as kread
    if(kbase && nfound > 0) {
        printf("\nTrying found pointers as kread(kbase)...\n");
        // Reset scan and try each one
        int idx = 0;
        for(uint64_t off = 0; off < data_vmsize && idx < nfound && idx < 8; off += 8) {
            if(setjmp(jbuf)==0) {
                uint64_t val = *(uint64_t*)(data_start + off);
                if(val >= text_lo && val < text_hi) {
                    kread_buf_t try_kr = (kread_buf_t)val;
                    uint64_t result = 0;
                    printf("  trying ptr#%d at data+0x%04llx... ", idx, (unsigned long long)off);
                    fflush(stdout);

                    if(setjmp(jbuf)==0) {
                        kern_return_t kr = try_kr(kbase, &result, 8);
                        printf("kr=%d val=0x%llx\n", kr, (unsigned long long)result);
                        if(kr == 0 && result != 0) {
                            printf("  *** KREAD WORKS! ptr#%d ***\n", idx);
                            // Read PMGR base
                            uint64_t pmgr_phys = 0x20E000000ULL;
                            // We need phys-to-virt... but let's see what we got
                            // The MH_MAGIC should be at kbase
                            uint32_t kmagic = (uint32_t)(result & 0xFFFFFFFF);
                            printf("  kbase magic: 0x%x (expect 0xFEEDFACF)\n", kmagic);
                        }
                    } else {
                        printf("CRASHED\n");
                    }
                    idx++;
                }
            }
        }
    }

    // Cleanup
    int(*termf)(void) = dlsym(dim, "dimentio_term");
    if(termf) termf();

    printf("\nDONE\n");
    return 0;
}
CEOF

clang -o /tmp/kover /tmp/kover.c -arch arm64 -Wno-deprecated-declarations 2>&1
echo "compile=$?"
ldid -S/tmp/ent.plist /tmp/kover 2>&1
jbctl proc_set_debugged $$ 2>&1
timeout 20 /tmp/kover 2>&1
echo "run_exit=$?"

sec "DONE49"
