export PATH=/var/jb/usr/bin:/var/jb/usr/sbin:/var/jb/bin:/var/jb/sbin:/usr/bin:/usr/sbin:/bin:/sbin:$PATH
set +e
sec() { echo; echo "######## $* ########"; }

sec "DEPLOY57: DIMENTIO ARGS + MINIMAL INJECT"

# Check dimentio help/usage
sec "DIMENTIO USAGE"
/var/jb/usr/bin/dimentio --help 2>&1 | head -20
/var/jb/usr/bin/dimentio -h 2>&1 | head -20
# Try running with no args to see usage
/var/jb/usr/bin/dimentio 2>&1 | head -5

# Check if dimentio can read arbitrary addresses with arguments
# Common dimentio flags: -g (get nonce), -s (set), -e (boot-args), -d (dump)
/var/jb/usr/bin/dimentio -d 2>&1 | head -5 || true

# Build a MINIMAL dylib - just one test call, write result, exit
cat > /tmp/tiny.c << 'CEOF'
#include <stdio.h>
#include <dlfcn.h>
#include <stdint.h>
#include <unistd.h>
#include <fcntl.h>

__attribute__((constructor))
void tiny_test(void) {
    int fd = open("/var/jb/pmgr_out.txt", O_WRONLY|O_CREAT|O_TRUNC, 0644);
    if (fd < 0) return;

    void *jb = dlopen("/var/jb/basebin/libjailbreak.dylib", RTLD_NOW);
    dprintf(fd, "jb=%p\n", jb);
    if (!jb) { dprintf(fd, "err=%s\n", dlerror()); close(fd); return; }

    // List ALL exports
    uint64_t (*pr64)(uint64_t) = dlsym(jb, "physread64");
    uint64_t (*kr64)(uint64_t) = dlsym(jb, "kread64");
    int (*get_physrw)(uint64_t*, uint64_t*) = dlsym(jb, "jbclient_root_get_physrw");
    void *checkin = dlsym(jb, "jbclient_process_checkin");
    int (*get_pplrw)(void) = dlsym(jb, "jbclient_root_get_pplrw");

    dprintf(fd, "pr64=%p kr64=%p physrw=%p checkin=%p pplrw=%p\n",
            pr64, kr64, get_physrw, checkin, get_pplrw);

    // Try get_pplrw first (PPL = Page Protection Layer)
    if (get_pplrw) {
        int rc = get_pplrw();
        dprintf(fd, "get_pplrw=%d\n", rc);
    }

    // Try get_physrw
    if (get_physrw) {
        uint64_t a=0, b=0;
        int rc = get_physrw(&a, &b);
        dprintf(fd, "get_physrw=%d a=0x%llx b=0x%llx\n", rc,
                (unsigned long long)a, (unsigned long long)b);
    }

    // Try physread64 on a known-safe address (PMGR base)
    if (pr64) {
        uint64_t v = pr64(0x20E000000ULL);
        dprintf(fd, "phys(PMGR)=0x%llx\n", (unsigned long long)v);
    }

    // Try kread64
    if (kr64) {
        uint64_t v = kr64(0xFFFFFFF01A35C000ULL);
        dprintf(fd, "kread(kbase)=0x%llx\n", (unsigned long long)v);
    }

    dprintf(fd, "DONE\n");
    close(fd);
}
CEOF

sec "COMPILE TINY"
clang -shared -o /var/jb/tiny.dylib /tmp/tiny.c -arch arm64 \
    -install_name /var/jb/tiny.dylib 2>&1
echo "rc=$?"
cat > /tmp/de.plist << 'E'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>platform-application</key><true/>
<key>com.apple.private.security.container-required</key><false/>
</dict></plist>
E
ldid -S/tmp/de.plist /var/jb/tiny.dylib 2>&1
echo "sign=$?"

rm -f /var/jb/pmgr_out.txt

sec "INJECT TINY"
jbctl proc_set_debugged $$ 2>&1
/var/jb/basebin/opainject $$ /var/jb/tiny.dylib 2>&1
echo "inject=$?"
sleep 2

sec "TINY OUTPUT"
cat /var/jb/pmgr_out.txt 2>/dev/null || echo "none"

# Alternative approach: use dimentio's own kread by spawning it
# and communicating via pipes
sec "DIMENTIO PIPE APPROACH"
# Parse full dimentio output for ALL addresses it reads
timeout 10 /var/jb/usr/bin/dimentio 2>&1 | tee /tmp/dim_full.txt
echo "---"
echo "Full dimentio output:"
cat /tmp/dim_full.txt

sec "DONE57"
