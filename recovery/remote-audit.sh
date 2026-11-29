export PATH=/var/jb/usr/bin:/var/jb/usr/sbin:/var/jb/bin:/var/jb/sbin:/usr/bin:/usr/sbin:/bin:/sbin:$PATH
set +e
sec() { echo; echo "######## $* ########"; }

sec "DIMENTIO EXPLORATION"
# Full dimentio output
dimentio 2>&1

sec "DIMENTIO HELP"
dimentio --help 2>&1 || true
dimentio -h 2>&1 || true

sec "DIMENTIO USAGE"
# Try various args
dimentio 0x1234 2>&1 || true

sec "FIND KRW TOOLS"
# Any other kernel read tools?
which ktrw 2>&1 || true
which kfd 2>&1 || true
ls /var/jb/usr/bin/ 2>&1 | head -40
ls /var/jb/usr/lib/lib*.dylib 2>&1

sec "RECHECK JB STATE"
# Is jailbreakd even running?
ps aux | grep -E 'jailbreak|dopamine|launchd' | grep -v grep
# Check if we can restart jailbreakd
ls /var/jb/basebin/jailbreakd 2>&1
# Check boot info
nvram -p 2>&1 | head -10

sec "USERSPACE REBOOT?"
# Check if we can do a userspace reboot (re-jailbreak)
# This should re-run the jailbreak exploit and restore primitives
which launchctl
# Check if dopamine CLI exists
ls /var/jb/basebin/ 2>&1

sec "DONE45"
