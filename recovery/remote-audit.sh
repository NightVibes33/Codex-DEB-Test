export PATH=/var/jb/usr/bin:/var/jb/usr/sbin:/var/jb/bin:/var/jb/sbin:/usr/bin:/usr/sbin:/bin:/sbin:$PATH
set +e
sec() { echo; echo "######## $* ########"; }

sec "DIMENTIO VERSION"
dimentio 2>&1 | head -5

sec "DIMENTIO HELP"
dimentio -h 2>&1 | head -20 || dimentio --help 2>&1 | head -20 || true

sec "TEST KREAD"
# Try reading kernel slide or a known address
# dimentio can read physical/virtual memory
# First test: just see what commands it supports
dimentio 2>&1

sec "PMGR BASE READ"
# PMGR base from DT: 0x20e000000 (physical, relative to SoC)
# ARM-IO maps at physical base. On A9 S8000:
# The DT reg for PMGR showed offset 0x0e000000 from arm-io parent
# arm-io #address-cells=2 means first reg entry base = 0x0e000000, size = 0x00100000
# Physical PMGR base = arm-io-base + 0x0e000000 = 0x20e000000
# But we need to verify - try reading PMGR+0 to see if it looks like a clock config

# Try using dimentio to read physical memory
# dimentio syntax: dimentio -r <address> <size>  or similar
# Let's first check the binary's actual interface
strings /var/jb/usr/bin/dimentio 2>/dev/null | grep -iE 'read|write|phys|kern|usage|addr|help' | head -20

sec "KREAD ATTEMPT"
# dimentio typically reads/writes kernel virtual memory
# Try reading the kernel base
dimentio -r 0xfffffff007004000 4 2>&1 | head -5 || echo "(kread failed)"

sec "IOREG GPU PSTATE DETAIL"
# Get the full sgx perf-states data for PLL programming
ioreg -p IODeviceTree -l -n sgx 2>/dev/null | grep -E '"perf-states' | head -5 || true
# Get raw hex of perf-states
ioreg -p IODeviceTree -l -n sgx 2>/dev/null | grep -A1 '"perf-states"' | head -10 || true

sec "IOREG GPU REG"
# GPU MMIO register base from sgx node 'reg' property
ioreg -p IODeviceTree -l -n sgx 2>/dev/null | grep '"reg"' | head -5 || true

sec "ARM-IO RANGES"
# Get arm-io ranges to compute physical addresses
ioreg -p IODeviceTree -l -n arm-io 2>/dev/null | grep -E '"ranges"|"reg"' | head -5 || true

sec "PMGR REG DETAIL"
# Full PMGR reg property to find GPU clock block
ioreg -p IODeviceTree -l -n pmgr 2>/dev/null | grep '"reg"' | head -5 || true

sec "GPU ACTIVE PSTATE"
# Check current GPU frequency via IOService
ioreg -l -c IOGPU 2>/dev/null | grep -iE 'freq|clock|state|perf' | head -10 || true
ioreg -l -c AGXAccelerator 2>/dev/null | grep -iE 'freq|clock|state|perf' | head -10 || true

sec "DONE5"
