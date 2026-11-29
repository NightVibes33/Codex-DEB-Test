export PATH=/var/jb/usr/bin:/var/jb/usr/sbin:/var/jb/bin:/var/jb/sbin:/usr/bin:/usr/sbin:/bin:/sbin:$PATH
# Overclock Recon (compact) — DVFS, PMGR, GPU, kernel r/w
set +e
sec() { echo; echo "######## $* ########"; }

sec "HW"
uname -a
sysctl hw.machine hw.model hw.ncpu hw.memsize hw.cpufrequency hw.cpufrequency_max hw.busfrequency 2>/dev/null || true

sec "BOOT ARGS"
nvram boot-args 2>/dev/null || echo "(n/a)"

sec "KERN"
sysctl kern.version kern.osversion kern.osrelease 2>/dev/null || true

# ---- DVFS/voltage tables (the critical data) ----
sec "DT VOLTAGE-STATES"
ioreg -p IODeviceTree -l 2>/dev/null | grep -B1 -A3 'voltage-states' || true

sec "DT PERF-STATES"
ioreg -p IODeviceTree -l 2>/dev/null | grep -B1 -A3 'perf-states' || true

sec "DT DVFM"
ioreg -p IODeviceTree -l 2>/dev/null | grep -B1 -A3 -i 'dvfm\|dvfs' || true

sec "DT CLOCK-FREQ"
ioreg -p IODeviceTree -l 2>/dev/null | grep -A1 'clock-frequency' || true

# ---- CPU node (just properties, not full dump) ----
sec "CPU0 PROPS"
ioreg -p IODeviceTree -l -n cpu0 2>/dev/null | grep -E '^\s+"[a-z]' | head -40 || true

sec "CPU1 PROPS"
ioreg -p IODeviceTree -l -n cpu1 2>/dev/null | grep -E '^\s+"[a-z]' | head -40 || true

# ---- GPU node ----
sec "SGX PROPS"
ioreg -p IODeviceTree -l -n sgx 2>/dev/null | grep -E '^\s+"[a-z]' | head -40 || true

# ---- PMGR node (just properties) ----
sec "PMGR PROPS"
ioreg -p IODeviceTree -l -n pmgr 2>/dev/null | grep -E '^\s+"[a-z]' | head -60 || true

# ---- GPU driver (IOService) ----
sec "GPU DRV"
ioreg -l 2>/dev/null | grep -i 'gpu\|sgx\|AGX\|PowerVR' | head -20 || true

# ---- freq/power sysctl ----
sec "FREQ SYSCTL"
sysctl -a 2>/dev/null | grep -iE 'freq|clock|dvfs|pstate|voltage|thermal|power' | head -50 || true

# ---- thermal ----
sec "THERMAL"
ioreg -l 2>/dev/null | grep -i 'temperature' | head -15 || true

# ---- kernel r/w ----
sec "KRW"
find /var/jb/usr/lib -name '*.dylib' 2>/dev/null | grep -iE 'krw|kern|kfd|dimentio' || echo "(none)"
ls -la /dev/kmem /dev/mem 2>/dev/null || echo "(no /dev/kmem)"
dpkg -l 2>/dev/null | grep -iE 'krw|dopamine|ellekit' || true

# ---- build tools ----
sec "TOOLS"
for cmd in clang make ldid jtool2 dpkg apt; do
  p=$(command -v "$cmd" 2>/dev/null) && echo "$cmd -> $p" || true
done

sec "DONE"
