echo "=== APPSTORE DIAG ==="
echo "--- tweaks injecting into installd/appstored/itunesstored ---"
for f in /var/jb/Library/MobileSubstrate/DynamicLibraries/*.plist; do
  if grep -qiE "installd|appstored|itunesstored|storekit|com.apple.AppStore|com.apple.Preferences.*store" "$f" 2>/dev/null; then echo "$f"; plutil -key Filter "$f" 2>/dev/null | tr '\n' ' '; echo; fi
done
echo "--- appsync packages ---"; dpkg -l | grep -iE "appsync|appstore|storekit|jbkit|choicy" 
echo "--- recent crashes ---"
ls -t /var/mobile/Library/Logs/CrashReporter/ 2>/dev/null | grep -iE "appstore|installd|itunesstored|storekit|AppStore" | head -10
echo "--- daemons ---"; ps -ax | grep -iE "appstored|installd|itunesstored|storedownloadd" | grep -v grep
echo "--- account debt flags ---"
for p in com.apple.appstored com.apple.itunesstored com.apple.storeservices; do
  f=/var/mobile/Library/Preferences/$p.plist; [ -f $f ] && { echo "[$p]"; plutil -show "$f" 2>/dev/null | grep -iE "debt|payment|balance|billing|fail|error" | head -8; }
done
echo "--- live download attempt log (20s) ---"
( oslog 2>/dev/null || true ) >/dev/null
echo "=== END ==="
