export PATH=/var/jb/usr/bin:/var/jb/usr/sbin:/var/jb/bin:/var/jb/sbin:/usr/bin:/usr/sbin:/bin:/sbin:$PATH
set +e
sec() { echo; echo "######## $* ########"; }

sec "LIBDIMENTIO SYMBOLS"
# List all exported symbols
objdump --syms /var/jb/usr/lib/libdimentio.0.dylib 2>&1 | head -60 || true
echo "---"
# Try otool
otool -tV /var/jb/usr/lib/libdimentio.0.dylib 2>&1 | head -20 || true
echo "---"
# Try dyldinfo
dyldinfo -export /var/jb/usr/lib/libdimentio.0.dylib 2>&1 | head -60 || true
echo "---"
# objdump exports
llvm-objdump-16 --exports-trie /var/jb/usr/lib/libdimentio.0.dylib 2>&1 | head -60 || true
echo "---"
# Try ObjectDump (from Procursus)
ObjectDump /var/jb/usr/lib/libdimentio.0.dylib 2>&1 | head -100 || true

sec "DIMENTIO SRC ANALYSIS"
# Check the dimentio binary to understand what functions it uses from libdimentio
strings /var/jb/usr/lib/libdimentio.0.dylib 2>&1 | grep -v "^$" | head -80

sec "DLSYM SCAN"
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

cat > dscan.c << 'CEOF'
#include <stdio.h>
#include <dlfcn.h>
#include <stdint.h>

int main(void) {
    void *dim = dlopen("/var/jb/usr/lib/libdimentio.0.dylib", RTLD_NOW);
    if(!dim){printf("fail: %s\n",dlerror());return 1;}

    // Try every possible function name from dimentio source
    const char *names[] = {
        "dimentio_init", "dimentio_term",
        "kread_buf", "kwrite_buf", "kread_uint64", "kwrite_uint64",
        "kread64", "kwrite64", "kread32", "kwrite32",
        "get_kbase", "set_nonce",
        "dimentio_kbase", "dimentio_kernproc",
        "kern_read", "kern_write",
        "kread_addr", "kwrite_addr",
        "kread", "kwrite",
        "phys_read", "phys_write",
        "physread64", "physwrite64",
        "read_kernel", "write_kernel",
        "tfp0_init", "task_for_pid_0",
        "get_tfp0", "get_kernel_task",
        // Callback setters
        "set_kread", "set_kwrite",
        "dimentio_set_kread", "dimentio_set_kwrite",
        "register_kread", "register_kwrite",
        // Other
        "exploit_init", "exploit_term",
        "checkm8_init", "pongoterm_init",
        NULL
    };
    for(int i=0; names[i]; i++){
        void *sym = dlsym(dim, names[i]);
        if(sym) printf("  FOUND: %s = %p\n", names[i], sym);
    }

    // Also check the dimentio binary's imports from libdimentio
    printf("\nDONE\n");
    return 0;
}
CEOF
clang -o /tmp/dscan /tmp/dscan.c -arch arm64 2>&1
ldid -S/tmp/ent.plist /tmp/dscan 2>&1
timeout 10 /tmp/dscan 2>&1
echo "exit=$?"

sec "DONE47"
