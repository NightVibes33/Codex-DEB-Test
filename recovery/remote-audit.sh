export PATH=/var/jb/usr/bin:/var/jb/usr/sbin:/var/jb/bin:/var/jb/sbin:/usr/bin:/usr/sbin:/bin:/sbin:$PATH
set +e
sec() { echo; echo "######## $* ########"; }

sec "APT DIMENTIO SEARCH"
apt list --installed 2>/dev/null | grep -i diment || echo "(not installed)"
apt-cache search dimentio 2>/dev/null || echo "(apt-cache failed)"
apt list -a dimentio 2>/dev/null || echo "(not in repos)"
dpkg -l | grep -i diment 2>/dev/null || echo "(no dpkg match)"

sec "APT SOURCES"
cat /var/jb/etc/apt/sources.list 2>/dev/null || true
ls /var/jb/etc/apt/sources.list.d/ 2>/dev/null || true
for f in /var/jb/etc/apt/sources.list.d/*.list /var/jb/etc/apt/sources.list.d/*.sources; do
    [ -f "$f" ] && echo "--- $f ---" && cat "$f" 2>/dev/null
done

sec "PYTHON3 CHECK"
which python3 2>/dev/null && python3 --version 2>/dev/null || echo "(no python3)"
which python 2>/dev/null && python --version 2>/dev/null || echo "(no python)"

sec "CTYPES TEST"
python3 -c "
import ctypes, ctypes.util
print('ctypes OK')
# Check if we can load libkrw
for lib in ['libkrw.0.dylib','libkrw-dopamine.dylib','libdimentio.0.dylib']:
    try:
        p = '/var/jb/usr/lib/' + lib
        h = ctypes.CDLL(p)
        print(f'LOADED: {lib}')
        # List symbols
        import subprocess
        r = subprocess.run(['nm','-gU',p], capture_output=True, text=True, timeout=5)
        if r.returncode == 0:
            for line in r.stdout.strip().split(chr(10))[:30]:
                print(f'  SYM: {line}')
        else:
            # try otool
            r2 = subprocess.run(['otool','-tV',p], capture_output=True, text=True, timeout=5)
            print(f'  otool: {r2.stdout[:500] if r2.returncode==0 else \"failed\"}')
    except Exception as e:
        print(f'FAIL: {lib}: {e}')
" 2>&1 || echo "(python3 ctypes failed)"

sec "NM LIBKRW SYMBOLS"
nm -gU /var/jb/usr/lib/libkrw.0.dylib 2>/dev/null | head -30 || true
nm -gU /var/jb/usr/lib/libkrw-dopamine.dylib 2>/dev/null | head -30 || true

sec "OTOOL LIBKRW"
otool -L /var/jb/usr/lib/libkrw.0.dylib 2>/dev/null | head -10 || true

sec "INSTALL DIMENTIO ATTEMPT"
# Try installing dimentio - it may be in Procursus repo
apt-get install -y --allow-unauthenticated dimentio 2>&1 | tail -10 || echo "(install failed)"
# Check if it appeared
which dimentio 2>/dev/null && echo "DIMENTIO INSTALLED OK" || echo "(still no dimentio)"

sec "ALTERNATIVE KRW PACKAGES"
apt-cache search kernel 2>/dev/null | grep -iE 'krw|read|write|tfp|diment|exploit' | head -10 || true
apt list --all-versions 2>/dev/null | grep -iE 'krw|diment|kern.*rw' | head -10 || true

sec "COMPILER CHECK"
which cc gcc clang 2>/dev/null || echo "(no compiler)"
# Check if we can use ldid to sign a binary uploaded from elsewhere
which ldid 2>/dev/null && ldid 2>&1 | head -3 || echo "(no ldid)"
which install_name_tool 2>/dev/null || echo "(no install_name_tool)"

sec "DONE4"
