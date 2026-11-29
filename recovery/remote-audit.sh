export PATH=/var/jb/usr/bin:/var/jb/usr/sbin:/var/jb/bin:/var/jb/sbin:/usr/bin:/usr/sbin:/bin:/sbin:$PATH
set +e
sec() { echo; echo "######## $* ########"; }

sec "CLANG SEARCH"
which clang cc gcc 2>/dev/null || echo "(no compiler in PATH)"
apt-cache search clang 2>/dev/null | head -20 || echo "(apt-cache failed)"
apt-cache search compiler 2>/dev/null | grep -i 'clang\|llvm\|gcc\|cc' | head -20 || echo "(no compiler packages)"
dpkg -l 2>/dev/null | grep -i clang | head -10 || echo "(no clang dpkg)"

sec "TOOLCHAIN CHECK"
ls /var/jb/usr/bin/clang* /var/jb/usr/bin/cc* /var/jb/usr/bin/gcc* 2>/dev/null || echo "(no compiler binaries)"
ls /usr/bin/clang* /usr/bin/cc* /usr/bin/gcc* 2>/dev/null || echo "(no system compiler)"
# Check for iOS SDK paths
ls /var/jb/usr/lib/clang/ 2>/dev/null || echo "(no clang lib)"
ls /usr/lib/libSystem* 2>/dev/null || echo "(no system libSystem)"
ls /usr/lib/libc* 2>/dev/null | head -5

sec "SDK HEADERS"
ls /usr/include/ 2>/dev/null | head -10 || echo "(no /usr/include)"
ls /var/jb/usr/include/stdio.h 2>/dev/null || echo "(no stdio.h in /var/jb)"
# Check if iOS SDK exists
ls /var/jb/usr/share/SDKs/ 2>/dev/null || echo "(no SDKs dir)"
find /var/jb -name 'libSystem*' 2>/dev/null | head -5 || echo "(no jb libSystem)"

sec "AVAILABLE SYSTEM LIBS"
ls /usr/lib/system/ 2>/dev/null | head -20 || echo "(no /usr/lib/system)"

sec "TRY APT INSTALL CLANG"
apt-get install -y clang 2>&1 | tail -10 || echo "(clang install failed)"
which clang 2>/dev/null && clang --version 2>&1 | head -3

sec "ALTERNATIVE: TRY COMPILE TEST"
# If clang is available, try a minimal compile
if command -v clang >/dev/null 2>&1; then
  cat > /tmp/test.c << 'TESTC'
#include <stdio.h>
#include <dlfcn.h>
int main() { printf("hello from compiled binary\n"); return 0; }
TESTC
  clang -o /tmp/test /tmp/test.c -ldl 2>&1 || echo "(compile failed)"
  /tmp/test 2>&1 || echo "(run failed)"
  file /tmp/test 2>/dev/null || true
  rm -f /tmp/test /tmp/test.c
else
  echo "(no clang to test)"
fi

sec "OSXCROSS OR THEOS CHECK"
ls /var/jb/opt/theos/ 2>/dev/null | head -5 || echo "(no theos)"
ls /var/jb/usr/share/theos/ 2>/dev/null || echo "(no theos share)"
apt-cache search theos 2>/dev/null | head -5 || echo "(no theos in apt)"

sec "DONE7"
