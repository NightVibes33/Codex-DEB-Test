export PATH=/var/jb/usr/bin:/var/jb/usr/sbin:/var/jb/bin:/var/jb/sbin:/usr/bin:/usr/sbin:/bin:/sbin:$PATH
# Overclock Recon Pass 2: targeted CPU DVFM, GPU pstates, PMGR registers
set +e
sec() { echo; echo "######## $* ########"; }

sec "CPU CLUSTER DT"
# The CPU cluster in IODeviceTree is under arm-io
ioreg -p IODeviceTree -l 2>/dev/null | grep -B5 -A15 '"compatible" = <"apple,twister"' | head -80 || true

sec "CPU DVFM TABLE"
# DVFM states are in the cpu-impl node or cpufreqs
ioreg -p IODeviceTree -l 2>/dev/null | grep -B3 -A10 'dvfm-states\|cpu-dvfm' | head -100 || true

sec "CLPC PROPERTIES"
ioreg -p IODeviceTree -l 2>/dev/null | grep -B2 -A5 -i 'clpc\|perf-ctrl\|AppleS8000Perf' | head -100 || true

sec "ALL CPU RELATED DT"
# Dump anything with "cpu" in the IODeviceTree
ioreg -p IODeviceTree -l 2>/dev/null | grep -B1 -A3 '"cpu\|CPU\|twister\|arm-io.*cpu\|cluster' | head -150 || true

sec "PMGR CLOCK IDS"
ioreg -p IODeviceTree -l -n pmgr 2>/dev/null | grep -E '"[a-z].*clock\|"[a-z].*freq\|"[a-z].*volt\|"[a-z].*state\|"[a-z].*perf\|"[a-z].*dvf\|"[a-z].*pll\|reg"' | head -80 || true

sec "GPU FULL NODE"
ioreg -p IODeviceTree -l -n sgx 2>/dev/null | grep -E '"[a-z]' | head -60 || true

sec "PERF CONTROLLER (IOService)"
ioreg -l -c AppleS8000PerformanceController 2>/dev/null | grep -E '"[a-z]' | head -80 || true

sec "CLPC SERVICE"
ioreg -l 2>/dev/null | grep -B1 -A5 'AppleCLPC\|CLPC' | head -80 || true

sec "PMGR REG RANGE"
# Get the PMGR register base address from DT
ioreg -p IODeviceTree -l -n pmgr 2>/dev/null | grep '"reg"' | head -5 || true

sec "ARM-IO REG"
ioreg -p IODeviceTree -l -n arm-io 2>/dev/null | grep '"reg"\|"ranges"' | head -5 || true

sec "LIBKRW TEST"
# Test if we can use libkrw for kernel r/w
if [ -e /var/jb/usr/lib/libkrw.0.dylib ]; then
    echo "libkrw found"
    # Check for krw header
    ls /var/jb/usr/include/libkrw* 2>/dev/null || echo "(no krw header)"
    # Check for kopen/kread/kwrite tools
    for f in kopen kread kwrite kclose krw; do
        command -v "$f" 2>/dev/null && echo "found: $f" || true
    done
fi

sec "AVAILABLE COMPILERS"
clang --version 2>/dev/null | head -2 || echo "(no clang)"
cc --version 2>/dev/null | head -2 || echo "(no cc)"

sec "DONE2"
