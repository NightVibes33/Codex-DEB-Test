export PATH=/var/jb/usr/bin:/var/jb/usr/sbin:/var/jb/bin:/var/jb/sbin:/usr/bin:/usr/sbin:/bin:/sbin:$PATH
set +e
sec() { echo; echo "######## $* ########"; }

sec "APPROACH: COPY DIMENTIO BINARY"
# The dimentio binary at /var/jb/usr/bin/dimentio is in the trustcache
# and dimentio_init works from within it.
# Strategy: copy the binary, patch it to load our code, or
# better yet: just inject a dylib into dimentio's process.

# First approach: use DYLD_INSERT_LIBRARIES to inject our kread code
# into the dimentio process

cd /tmp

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

# Approach A: Use opainject to inject into the dimentio process
# Dopamine includes opainject at /var/jb/basebin/opainject
sec "OPAINJECT CHECK"
ls -la /var/jb/basebin/opainject 2>&1
/var/jb/basebin/opainject 2>&1 | head -5

# Approach B: Just copy the dimentio binary and modify it
# Actually - simpler. Write a wrapper that exec's dimentio with
# a crafted environment to read addresses we need.

# Approach C: Write a thin dylib that constructor-hooks into dimentio
sec "DYLIB INJECTION"
cat > /tmp/kread_hook.c << 'CEOF'
#include <stdio.h>
#include <stdlib.h>
#include <dlfcn.h>
#include <stdint.h>
#include <string.h>
#include <unistd.h>
#include <mach/mach.h>

// This dylib gets loaded INTO the dimentio process
// After dimentio_init() runs (from dimentio's main),
// the global kread_buf/kwrite_buf will be set.
// We use atexit or dimentio_term hook to do our reads.

// But we need them AFTER init. Let's use a different approach:
// Scan for them at runtime from main via __attribute__((constructor))
// that runs BEFORE dimentio's main... that won't work.

// Better: We override dimentio_term to intercept AFTER init has run
// and BEFORE cleanup.

// Actually, the simplest: just make a standalone binary that
// copies the dimentio binary's approach.

// Let's look at what dimentio actually does:
// 1. Gets host_priv port
// 2. Uses host_priv to do host_get_special_port
// 3. The init rc=5 means it failed at step "find kernel base" or similar
// The issue is our binary doesn't have kernel task port access

// Key insight from dimentio output: "host: 0x1303"
// In our binary: "host: 0x1103"
// The dimentio binary gets host_priv directly because it's in trustcache
// Our binary gets a less-privileged host port
CEOF

# Forget the dylib approach. Let's try the most direct approach:
# Run dimentio and parse its output to get kernel addresses,
# then use mach_vm_read with the task port it finds

sec "PARSE DIMENTIO FOR TASK PORT"
# dimentio prints our_task and itk_space
# If we know our_task, we know the kernel task struct
# More importantly, can we get the kernel task port?
timeout 10 /var/jb/usr/bin/dimentio 2>&1 | tee /tmp/dim_out.txt
echo "---"

# Parse key values
KBASE=$(grep 'kbase:' /tmp/dim_out.txt | head -1 | awk '{print $2}')
KERNPROC=$(grep 'kernproc:' /tmp/dim_out.txt | head -1 | awk '{print $2}')
OUR_TASK=$(grep 'our_task:' /tmp/dim_out.txt | head -1 | awk '{print $2}')
echo "KBASE=$KBASE KERNPROC=$KERNPROC OUR_TASK=$OUR_TASK"

# Key idea: use dimentio to SET a nonce, which involves kwrite
# If we can craft the right nonce value that happens to write to PMGR...
# No, too dangerous and dimentio only writes to nvram_object.

# Better idea: fork/exec dimentio from within our process,
# then inherit its kernel memory access somehow?

# Actually, let me try a completely different thing:
# Check if we have /dev/iomem or any other phys memory access
sec "PHYS ACCESS PATHS"
ls -la /dev/mem 2>&1
ls -la /dev/kmem 2>&1
ls -la /dev/io* 2>&1 | head -10
# Check for Apple-specific devices
ls -la /dev/pci* 2>&1
ls -la /dev/arm* 2>&1

# Check IOKit registry for PMGR
ioreg -l 2>/dev/null | grep -i pmgr | head -5 || true
ioreg -l 2>/dev/null | grep -i "AppleS8000" | head -5 || true

sec "HOST PORT TEST"
# The key difference: dimentio gets host: 0xB07/0x1307 (privileged)
# Our binary gets host: 0x1103 (less privileged)
# host_priv is needed for kernel memory access
# Let's check if we can get host_priv
cat > /tmp/htest.c << 'CEOF2'
#include <stdio.h>
#include <mach/mach.h>
#include <stdint.h>

int main(void) {
    mach_port_t host = mach_host_self();
    printf("host_self=0x%x\n", host);

    // Try host_get_special_port for kernel task
    mach_port_t kport = MACH_PORT_NULL;
    kern_return_t kr;

    // Special port 4 is HOST_PRIV
    kr = host_get_special_port(host, 0, 4, &kport);
    printf("host_get_special(4) kr=%d port=0x%x\n", kr, kport);

    // Try task_for_pid(0)
    mach_port_t tfp0 = MACH_PORT_NULL;
    kr = task_for_pid(mach_task_self(), 0, &tfp0);
    printf("task_for_pid(0) kr=%d tfp0=0x%x\n", kr, tfp0);

    // Try processor_set_default -> host_processor_set_priv -> task_for_pid
    processor_set_name_t psn;
    kr = processor_set_default(host, &psn);
    printf("processor_set_default kr=%d psn=0x%x\n", kr, psn);

    if(kr == 0) {
        processor_set_t ps;
        kr = host_processor_set_priv(host, psn, &ps);
        printf("host_processor_set_priv kr=%d ps=0x%x\n", kr, ps);

        if(kr == 0) {
            // Try processor_set_tasks to get kernel task
            task_array_t tasks;
            mach_msg_type_number_t cnt;
            kr = processor_set_tasks(ps, &tasks, &cnt);
            printf("processor_set_tasks kr=%d cnt=%d\n", kr, cnt);
            if(kr == 0 && cnt > 0) {
                printf("first task port=0x%x\n", tasks[0]);
                // Task 0 is usually kernel_task
                // Try to read from it
                vm_size_t sz = 8;
                uint64_t val = 0;
                kr = vm_read_overwrite(tasks[0], 0xFFFFFFF01A35C000ULL, 8, (vm_address_t)&val, &sz);
                printf("vm_read(kbase via tasks[0]) kr=%d val=0x%llx\n", kr, (unsigned long long)val);
            }
        }
    }

    return 0;
}
CEOF2
clang -o /tmp/htest /tmp/htest.c -arch arm64 -Wno-deprecated-declarations 2>&1
ldid -S/tmp/ent.plist /tmp/htest 2>&1
jbctl proc_set_debugged $$ 2>&1
timeout 10 /tmp/htest 2>&1
echo "htest_exit=$?"

sec "DONE52"
