export PATH=/var/jb/usr/bin:/var/jb/usr/sbin:/var/jb/bin:/var/jb/sbin:/usr/bin:/usr/sbin:/bin:/sbin:$PATH
set +e
sec() { echo; echo "######## $* ########"; }

sec "KRW TOOLS"
# Check for kernel read/write tools
for cmd in kread kwrite krw kopen kclose dimentio; do
    p=$(which "$cmd" 2>/dev/null)
    [ -n "$p" ] && echo "FOUND: $cmd at $p" || true
done
# Check for libkrw-based utilities
ls -la /var/jb/usr/lib/libkrw* /var/jb/usr/lib/libdimentio* 2>/dev/null || true
ls -la /var/jb/usr/bin/k* /var/jb/usr/bin/dimentio* 2>/dev/null || true

sec "DIMENTIO CHECK"
dimentio 2>&1 | head -20 || echo "(no dimentio)"

sec "GPU PSTATE REGISTER"
# Try to use ioreg to get sgx node with reg property (actual MMIO base)
ioreg -p IODeviceTree -l -n sgx 2>/dev/null | grep -E '"reg"|"perf-state|compatible|clock-' | head -20 || true

sec "PMGR NODE DIRECT"
ioreg -p IODeviceTree -l -n pmgr 2>/dev/null | grep -E '"reg"|"clock|"name"|compatible' | head -10 || true

sec "GPU IOSERVICE"
ioreg -l -c AGXAccelerator 2>/dev/null | grep -E '"[a-z].*[Ff]req|[Pp]erf|[Cc]lock|[Ss]tate|[Pp]ower' | head -20 || true

sec "CLPC CPU FREQ"
ioreg -l -c AppleCLPCCPUFrequencyMetric 2>/dev/null | grep -E '"[a-z]' | head -20 || true

sec "PERF CONTROLLER PROPS"
ioreg -l -c AppleS8000PerformanceController 2>/dev/null | grep -E '"[a-z].*[Ff]req|dvfm|state|voltage|cluster|pstate' | head -30 || true

sec "APPLE SOC TUNER"
ioreg -l -c AppleS8000SOCTuner 2>/dev/null | grep -E '"[a-z]' | head -30 || true

sec "CPU IMPL REG"
# cpu-impl-reg gives the DVFS register base for CPU
ioreg -p IODeviceTree -l 2>/dev/null | grep -A2 'cpu-impl-reg' | head -10 || true

sec "AVAILABLE BINARIES"
ls /var/jb/usr/bin/ 2>/dev/null | tr ' ' '\n' | grep -iE 'krw|dimen|kern|mem|phy|map|tfp0|hsp4' || echo "(none matching)"

sec "TFP0 CHECK"
# Check if task_for_pid 0 works (Dopamine provides this via libkrw)
ls /var/jb/usr/lib/libkrw-dopamine* 2>/dev/null || true

sec "DONE3"
