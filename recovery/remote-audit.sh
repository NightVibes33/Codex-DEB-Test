export PATH=/var/jb/usr/bin:/var/jb/usr/sbin:/var/jb/bin:/var/jb/sbin:/usr/bin:/usr/sbin:/bin:/sbin:$PATH
set +e
sec() { echo; echo "######## $* ########"; }

sec "FIND LIBJAILBREAK"
find /var/jb /usr/lib /private/preboot -name 'libjailbreak*' -type f 2>/dev/null
find /var/jb /usr/lib /private/preboot -name 'jbctl' -type f 2>/dev/null
find /var/jb /usr/lib /private/preboot -name 'jailbreakd' -type f 2>/dev/null

sec "LIBJAILBREAK SYMBOLS"
# Check the main libjailbreak for physrw/jbclient symbols
for f in $(find /var/jb /private/preboot -name 'libjailbreak*' -type f 2>/dev/null | head -5); do
    echo "--- $f ---"
    ls -la "$f"
    nm -gU "$f" 2>/dev/null | grep -iE 'physrw|jbclient|kread|kwrite|phys|primitiv' | head -20
done

sec "JBCTL CHECK"
which jbctl 2>/dev/null
jbctl 2>&1 | head -20

sec "BASEBIN DIR"
# Dopamine stores BaseBin stuff in preboot
find /private/preboot -maxdepth 5 -name 'basebin' -type d 2>/dev/null
find /private/preboot -maxdepth 5 -name 'BaseBin' -type d 2>/dev/null
# Also check for the dopamine basebin
ls -la /var/jb/basebin/ 2>/dev/null | head -20

sec "PHYSRW TEST"
cd /tmp
cat > physrw_test.c << 'CEOF'
#include <stdio.h>
#include <stdint.h>
#include <dlfcn.h>
#include <string.h>
#include <unistd.h>

int main(void) {
    printf("uid=%d pid=%d\n", getuid(), getpid());
    fflush(stdout);

    // Try to find and load libjailbreak
    const char *paths[] = {
        "/var/jb/basebin/libjailbreak.dylib",
        "/var/jb/usr/lib/libjailbreak.dylib",
        "/usr/lib/libjailbreak.dylib",
        NULL
    };

    void *handle = NULL;
    for (int i = 0; paths[i]; i++) {
        handle = dlopen(paths[i], RTLD_NOW);
        if (handle) {
            printf("Loaded: %s\n", paths[i]);
            break;
        }
        printf("dlopen(%s): %s\n", paths[i], dlerror());
    }
    if (!handle) {
        // Try without path
        handle = dlopen("libjailbreak.dylib", RTLD_NOW);
        if (handle) printf("Loaded: libjailbreak.dylib (default path)\n");
        else printf("dlopen(libjailbreak.dylib): %s\n", dlerror());
    }
    fflush(stdout);

    if (!handle) {
        printf("FAILED to load libjailbreak\n");
        return 1;
    }

    // List interesting symbols
    const char *syms[] = {
        "jbclient_root_get_physrw",
        "jbclient_process_checkin",
        "jbclient_get_jbroot",
        "physread64",
        "physwrite64",
        "kread64",
        "kwrite64",
        "physread_ptr",
        "jbclient_root_get_physrw_internal",
        NULL
    };
    for (int i = 0; syms[i]; i++) {
        void *s = dlsym(handle, syms[i]);
        printf("  %s = %p\n", syms[i], s);
    }
    fflush(stdout);

    // Try jbclient_process_checkin first (may be needed to init)
    int (*checkin)(void) = dlsym(handle, "jbclient_process_checkin");
    if (checkin) {
        printf("Calling jbclient_process_checkin...\n");
        fflush(stdout);
        int rc = checkin();
        printf("  checkin returned: %d\n", rc);
        fflush(stdout);
    }

    // Try jbclient_root_get_physrw
    int (*get_physrw)(void) = dlsym(handle, "jbclient_root_get_physrw");
    if (get_physrw) {
        printf("Calling jbclient_root_get_physrw...\n");
        fflush(stdout);
        int rc = get_physrw();
        printf("  physrw returned: %d\n", rc);
        fflush(stdout);
    }

    // After physrw init, try physread64
    uint64_t (*pr64)(uint64_t) = dlsym(handle, "physread64");
    if (pr64) {
        printf("Calling physread64(0x20E000000)...\n");
        fflush(stdout);
        uint64_t val = pr64(0x20E000000ULL);
        printf("  PMGR[0] = 0x%016llX\n", (unsigned long long)val);
        fflush(stdout);
    }

    // Try kread64 too
    uint64_t (*kr64)(uint64_t) = dlsym(handle, "kread64");
    if (kr64) {
        printf("Calling kread64(kbase=0xFFFFFFF01A35C000)...\n");
        fflush(stdout);
        uint64_t val = kr64(0xFFFFFFF01A35C000ULL);
        printf("  kbase[0] = 0x%016llX\n", (unsigned long long)val);
        fflush(stdout);
    }

    printf("DONE\n");
    return 0;
}
CEOF

clang -o /tmp/physrw_test /tmp/physrw_test.c -arch arm64 2>&1
echo "compile rc=$?"

cat > /tmp/ent.plist << 'EEOF'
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
EEOF
ldid -S/tmp/ent.plist /tmp/physrw_test 2>&1
echo "run:"
timeout 15 /tmp/physrw_test 2>&1
echo "exit: $?"

sec "DONE29"
