export PATH=/var/jb/usr/bin:/var/jb/usr/sbin:/var/jb/bin:/var/jb/sbin:/usr/bin:/usr/sbin:/bin:/sbin:$PATH
set +e
sec() { echo; echo "######## $* ########"; }

sec "DIMENTIO APPROACH"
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

# Approach: use dimentio binary to read kernel memory
# dimentio's main() calls dimentio_init(), reads/writes kernel, then dimentio_term()
# We can look at how dimentio uses its internal primitives
# First, let's see what dimentio does with arguments
sec "DIMENTIO HELP"
timeout 5 /var/jb/usr/bin/dimentio 2>&1 || true

sec "DIMENTIO NOARG"
# Run dimentio with no args - it prints kernel info
timeout 10 /var/jb/usr/bin/dimentio 2>&1
echo "exit=$?"

# Now the key insight: dimentio's source code (open source by 0x7ff)
# uses IOSurface exploit to get kernel R/W. After dimentio_init(),
# it has working kread/kwrite internally. The functions are static/internal.
# But we can link against the dylib and call init, then scan for the
# internal function pointers stored in globals.

sec "SCAN INTERNALS"
cat > /tmp/kscan.c << 'CEOF'
#include <stdio.h>
#include <stdlib.h>
#include <dlfcn.h>
#include <stdint.h>
#include <string.h>
#include <mach/mach.h>
#include <setjmp.h>
#include <signal.h>

static jmp_buf jbuf;
static void crash_handler(int s){longjmp(jbuf,s);}

// After dimentio_init(), the library has kernel R/W set up internally.
// The dimentio source defines global function pointers:
//   kread_buf_t kread_buf;
//   kwrite_buf_t kwrite_buf;
// These are global variables in the dylib's data segment.
// Even though they're not exported as symbols, we can find them
// by scanning the loaded image's data section.

int main(void) {
    void *dim = dlopen("/var/jb/usr/lib/libdimentio.0.dylib", RTLD_NOW);
    if(!dim){printf("dlopen fail: %s\n",dlerror());return 1;}

    // Redirect stdout to capture init output
    int pipefd[2];
    pipe(pipefd);
    int saved_stdout = dup(1);
    dup2(pipefd[1], 1);

    int(*init_fn)(void) = dlsym(dim, "dimentio_init");
    int rc = init_fn();

    // Restore stdout
    fflush(stdout);
    dup2(saved_stdout, 1);
    close(pipefd[1]);

    // Read captured output
    char buf[4096] = {0};
    read(pipefd[0], buf, sizeof(buf)-1);
    close(pipefd[0]);

    printf("init()=%d\n", rc);
    printf("captured: %s\n", buf);

    if(rc != 0) {
        printf("init failed\n");
        return 1;
    }

    // Parse kbase from output
    uint64_t kbase = 0;
    char *p = strstr(buf, "kbase: ");
    if(p) {
        kbase = strtoull(p+7, NULL, 16);
        printf("kbase=0x%llx\n", (unsigned long long)kbase);
    }

    // Now scan the dylib's loaded segments for function pointers
    // The dylib is loaded at some base. We know init's address.
    uint64_t init_addr = (uint64_t)init_fn;
    printf("init_fn at %p\n", init_fn);

    // dimentio source has these globals at file scope:
    // kread_buf_t kread_buf = NULL;
    // kwrite_buf_t kwrite_buf = NULL;
    // After init, they should be non-NULL function pointers
    // pointing into the dylib's text segment.

    // The dylib base is init_addr rounded down to page boundary
    // then search backwards for the mach-o header
    uint64_t page = init_addr & ~0xFFFULL;
    uint32_t *hp = NULL;
    for(int i = 0; i < 256; i++) {
        uint32_t *candidate = (uint32_t*)(page - i * 0x1000);
        signal(SIGSEGV, crash_handler);
        signal(SIGBUS, crash_handler);
        if(setjmp(jbuf)==0) {
            if(*candidate == 0xFEEDFACF) { // MH_MAGIC_64
                hp = candidate;
                printf("mach-o header at %p\n", hp);
                break;
            }
        }
    }

    if(!hp) {
        printf("could not find mach-o header\n");
        // Try using Dl_info
        Dl_info info;
        if(dladdr(init_fn, &info)) {
            printf("dli_fbase=%p dli_fname=%s\n", info.dli_fbase, info.dli_fname);
            hp = (uint32_t*)info.dli_fbase;
        }
    }

    if(!hp) {
        printf("FAIL: no header\n");
        return 1;
    }

    uint64_t dylib_base = (uint64_t)hp;
    printf("dylib_base=0x%llx\n", (unsigned long long)dylib_base);

    // Parse mach-o to find __DATA segment
    // header is 32 bytes for 64-bit
    uint32_t ncmds = hp[4]; // number of load commands
    printf("ncmds=%u\n", ncmds);

    uint8_t *cmd = (uint8_t*)(hp) + 32; // skip mach_header_64
    uint64_t data_addr = 0, data_size = 0;

    for(uint32_t i = 0; i < ncmds && i < 64; i++) {
        uint32_t cmd_type = *(uint32_t*)cmd;
        uint32_t cmd_size = *(uint32_t*)(cmd+4);

        if(cmd_type == 0x19) { // LC_SEGMENT_64
            char *segname = (char*)(cmd+8);
            uint64_t vmaddr = *(uint64_t*)(cmd+24);
            uint64_t vmsize = *(uint64_t*)(cmd+32);
            uint64_t slide = dylib_base; // simplified
            printf("seg: %.16s vmaddr=0x%llx vmsize=0x%llx\n",
                   segname, (unsigned long long)vmaddr, (unsigned long long)vmsize);
            if(strncmp(segname, "__DATA", 6) == 0) {
                data_addr = dylib_base + vmaddr; // need to account for ASLR
                data_size = vmsize;
            }
        }
        cmd = cmd + cmd_size;
    }

    // Actually, with ASLR the segments are slid. Use Dl_info base.
    // vmaddr in the binary is the unslid address. slide = dli_fbase - __TEXT.vmaddr
    // Let's just scan from dli_fbase + known offsets

    // Simpler: scan 64KB after the text segment for non-zero 8-byte values
    // that look like function pointers (in the dylib's text range)
    uint64_t text_start = dylib_base;
    uint64_t text_end = text_start + 0x20000; // generous text estimate

    printf("\nScanning data region for function pointers...\n");
    // The __DATA segment typically follows __TEXT
    // Scan from dylib_base + 0x4000 onwards for a few pages
    int found = 0;
    signal(SIGSEGV, crash_handler);
    signal(SIGBUS, crash_handler);

    for(uint64_t off = 0x4000; off < 0x10000; off += 8) {
        if(setjmp(jbuf)==0) {
            uint64_t val = *(uint64_t*)(dylib_base + off);
            // Check if it looks like a function pointer in the dylib
            if(val >= text_start && val < text_end && val != 0) {
                printf("  [+0x%llx] = 0x%llx (potential func ptr)\n",
                       (unsigned long long)off, (unsigned long long)val);
                found++;
                if(found > 20) break;
            }
        }
    }

    // Also try: after init, check if we can call task_for_pid(0)
    // dimentio sets up its own tfp0
    sec_fn:
    printf("\nTrying task_for_pid...\n");
    mach_port_t tfp0 = MACH_PORT_NULL;
    kern_return_t kr = task_for_pid(mach_task_self(), 0, &tfp0);
    printf("task_for_pid(0) kr=%d tfp0=0x%x\n", kr, tfp0);

    if(tfp0 != MACH_PORT_NULL && kr == 0) {
        printf("GOT TFP0!\n");
        // Try reading kernel base
        if(kbase) {
            vm_size_t sz = 8;
            uint64_t val = 0;
            kr = vm_read_overwrite(tfp0, kbase, 8, (vm_address_t)&val, &sz);
            printf("vm_read(kbase) kr=%d val=0x%llx\n", kr, (unsigned long long)val);
        }
    }

    // Cleanup
    int(*term_fn)(void) = dlsym(dim, "dimentio_term");
    if(term_fn) term_fn();

    printf("\nDONE\n");
    return 0;
}
CEOF

clang -o /tmp/kscan /tmp/kscan.c -arch arm64 -Wno-deprecated-declarations 2>&1
ldid -S/tmp/ent.plist /tmp/kscan 2>&1
jbctl proc_set_debugged $$ 2>&1
timeout 15 /tmp/kscan 2>&1
echo "scan_exit=$?"

sec "DONE48"
