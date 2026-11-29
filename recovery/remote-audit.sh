export PATH=/var/jb/usr/bin:/var/jb/usr/sbin:/var/jb/bin:/var/jb/sbin:/usr/bin:/usr/sbin:/bin:/sbin:$PATH
# Overclock Recon: dump DVFS, PMGR, device tree, thermal, build tools
set +e
sec() { echo; echo "######## $* ########"; }

sec "HARDWARE"
uname -a
sysctl hw.machine hw.model hw.ncpu hw.memsize hw.cpufrequency hw.cpufrequency_max hw.busfrequency hw.cachelinesize 2>/dev/null || true
sysctl hw.cpusubtype hw.cputype 2>/dev/null || true

sec "ALL HW SYSCTL"
sysctl hw 2>/dev/null || true

sec "BOOT ARGS"
nvram boot-args 2>/dev/null || echo "(nvram not available)"

sec "IOREG PMGR"
ioreg -p IODeviceTree -l -n pmgr 2>/dev/null | head -500 || echo "(no ioreg)"

sec "IOREG CPU0"
ioreg -p IODeviceTree -l -n cpu0 2>/dev/null | head -200 || true

sec "IOREG CPU1"
ioreg -p IODeviceTree -l -n cpu1 2>/dev/null | head -200 || true

sec "IOREG SGX (GPU)"
ioreg -p IODeviceTree -l -n sgx 2>/dev/null | head -300 || true
ioreg -l -n sgx 2>/dev/null | head -300 || true

sec "IOREG arm-io"
ioreg -p IODeviceTree -l -n arm-io 2>/dev/null | head -200 || true

sec "DT VOLTAGE-STATES"
ioreg -p IODeviceTree -l 2>/dev/null | grep -B2 -A5 'voltage-states' | head -300 || true

sec "DT PERF-STATES"
ioreg -p IODeviceTree -l 2>/dev/null | grep -B2 -A5 'perf-states' | head -300 || true

sec "DT DVFM"
ioreg -p IODeviceTree -l 2>/dev/null | grep -B2 -A5 -i 'dvfm\|dvfs\|operating-points\|opp-' | head -300 || true

sec "DT CLOCK-FREQUENCY"
ioreg -p IODeviceTree -l 2>/dev/null | grep -B2 -A2 'clock-frequency' | head -100 || true

sec "GPU DRIVER (IOService)"
ioreg -l -c IOGPU 2>/dev/null | head -200 || true
ioreg -l -c AGXAccelerator 2>/dev/null | head -200 || true
ioreg -l 2>/dev/null | grep -i 'gpu\|sgx\|gfx\|AGX\|PowerVR\|Rogue' | head -80 || true

sec "ALL FREQ/CLOCK/POWER SYSCTL"
sysctl -a 2>/dev/null | grep -iE 'freq|clock|dvfs|pstate|voltage|thermal|power|perf' | head -150 || true

sec "THERMAL"
ioreg -l 2>/dev/null | grep -i 'temperature\|thermal\|die-temp' | head -50 || true

sec "MEMORY BANDWIDTH BASELINE"
dd if=/dev/zero of=/tmp/bwtest bs=1048576 count=64 2>&1 || true
rm -f /tmp/bwtest

sec "BUILD TOOLS"
for cmd in cc gcc clang clang++ make cmake ldid jtool jtool2 codesign lipo otool nm objdump strings file dpkg apt; do
  p=$(command -v "$cmd" 2>/dev/null) && echo "$cmd -> $p" || true
done
echo "--- SDK ---"
ls /usr/include/*.h 2>/dev/null | head -5 || echo "(no /usr/include)"
ls /var/jb/usr/include/*.h 2>/dev/null | head -5 || echo "(no /var/jb/usr/include)"
ls /var/theos/sdks/ 2>/dev/null || echo "(no theos)"

sec "KERNEL R/W LIBRARIES"
find /var/jb/usr/lib -name '*.dylib' 2>/dev/null | grep -iE 'krw|kern|kfd|dimentio' || true
ls /var/jb/usr/lib/libkrw* /var/jb/usr/lib/libdimentio* /var/jb/usr/lib/libkernrw* 2>/dev/null || true

sec "DEV ACCESS"
ls -la /dev/kmem /dev/mem 2>/dev/null || echo "(no /dev/kmem or /dev/mem)"

sec "KERNEL"
sysctl kern.version kern.osversion kern.osrelease 2>/dev/null || true

sec "JAILBREAK ENV"
echo "Dopamine:"
dpkg -l 2>/dev/null | grep -i dopamine || true
echo "ellekit:"
dpkg -l 2>/dev/null | grep -i ellekit || true
echo "libkrw:"
dpkg -l 2>/dev/null | grep -i krw || true

sec "OVERCLOCK RECON COMPLETE"
