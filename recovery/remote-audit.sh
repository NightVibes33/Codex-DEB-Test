export PATH=/var/jb/usr/bin:/var/jb/usr/sbin:/var/jb/bin:/var/jb/sbin:/usr/bin:/usr/sbin:/bin:/sbin:$PATH
set +e
sec() { echo; echo "######## $* ########"; }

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

sec "INIT DEBUG"
# First just call init without redirecting anything, see full output
cat > /tmp/kinit.c << 'CEOF'
#include <stdio.h>
#include <dlfcn.h>
#include <stdint.h>
int main(void) {
    fprintf(stderr, "loading...\n");
    void *dim = dlopen("/var/jb/usr/lib/libdimentio.0.dylib", RTLD_NOW);
    if(!dim){fprintf(stderr,"dlopen: %s\n",dlerror());return 1;}
    int(*init)(void) = dlsym(dim, "dimentio_init");
    fprintf(stderr, "calling init...\n");
    int rc = init();
    fprintf(stderr, "init returned %d\n", rc);
    int(*term)(void) = dlsym(dim, "dimentio_term");
    if(term) term();
    return rc;
}
CEOF
clang -o /tmp/kinit /tmp/kinit.c -arch arm64 2>&1
ldid -S/tmp/ent.plist /tmp/kinit 2>&1
jbctl proc_set_debugged $$ 2>&1

# Add to trustcache
jbctl trustcache add /tmp/kinit 2>&1

echo "--- running kinit ---"
timeout 15 /tmp/kinit 2>&1
echo "exit=$?"

sec "DIMENTIO BINARY ENTITLEMENTS"
# Check dimentio's entitlements vs ours
ldid -e /var/jb/usr/bin/dimentio 2>&1
echo "---"
ldid -e /tmp/kinit 2>&1

sec "CODESIGN CHECK"
codesign -d --entitlements - /var/jb/usr/bin/dimentio 2>&1 | head -30 || true
echo "---"
# Check if dimentio is in trustcache
cat /var/jb/basebin/.fakelib/info.plist 2>/dev/null | head -20 || true

sec "DONE50"
