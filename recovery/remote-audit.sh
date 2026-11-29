export PATH=/var/jb/usr/bin:/var/jb/usr/sbin:/var/jb/bin:/var/jb/sbin:/usr/bin:/usr/sbin:/bin:/sbin:$PATH
set +e
sec() { echo; echo "######## $* ########"; }

sec "LIBKRW HEADER CHECK"
# Check if libkrw header exists for compilation
ls -la /var/jb/usr/include/libkrw* 2>/dev/null || echo "(no libkrw header)"
find /var/jb/usr/include -name '*krw*' 2>/dev/null || echo "(no krw includes found)"
find /var/jb/usr/include -name '*dimentio*' 2>/dev/null || echo "(no dimentio includes)"

sec "LIBKRW DEV INSTALL"
# Install libkrw-dev for the header
apt-get install -y libkrw-dev 2>&1 | tail -5 || echo "(install failed)"
ls -la /var/jb/usr/include/libkrw* 2>/dev/null || echo "(still no header)"

sec "LIBKRW HEADER CONTENT"
cat /var/jb/usr/include/libkrw.h 2>/dev/null | head -60 || echo "(no header)"

sec "LIBDIMENTIO HEADER"
apt-get install -y libdimentio-dev 2>&1 | tail -5 || echo "(install failed)"
cat /var/jb/usr/include/libdimentio.h 2>/dev/null | head -80 || echo "(no header)"

sec "ARCH INFO"
uname -m
file /var/jb/usr/bin/dimentio 2>/dev/null || true
# Check SDK/toolchain availability
ls /var/jb/usr/lib/clang/ 2>/dev/null || echo "(no clang lib)"
ls /usr/lib/clang/ 2>/dev/null || echo "(no system clang)"

sec "DIMENTIO SOURCE REVIEW"
# dimentio actually can do phys read/write internally - let's check its strings
strings /var/jb/usr/bin/dimentio 2>/dev/null | grep -iE 'phys|kread|kwrite|read|write|kcall|MMIO|map' | head -20 || true

sec "KRW VIA LIBKRW TEST"
# Let's see if we can run a tiny script using the system's built-in tools
# Check if there's any scripting language available
which perl ruby lua 2>/dev/null || echo "(no scripting lang)"
# Check for any existing tools that do kernel memory access
ls /var/jb/usr/bin/ 2>/dev/null | tr ' ' '\n' | sort | head -100

sec "DONE6"
