echo "=== APPSTORE RESET ==="
M=/var/mobile
mkdir -p $M/appstore-backup
for d in Library/Caches/com.apple.appstored Library/Caches/com.apple.AppStore Library/Caches/com.apple.itunesstored Library/Caches/com.apple.storeservices Library/Caches/com.apple.StoreServices Library/Caches/com.apple.iTunesStore; do
  [ -e "$M/$d" ] && { echo "clear $d"; rm -rf "$M/$d"; }
done
find $M/Containers/Data/Application -maxdepth 3 -name "com.apple.AppStore*" -path "*Caches*" -exec rm -rf {} + 2>/dev/null
for d in $M/Library/Caches/com.apple.appstored* $M/Library/com.apple.appstored; do ls -d $d 2>/dev/null; done
echo "--- stuck download queue ---"
ls -la $M/Library/Caches/com.apple.appstored 2>/dev/null; ls $M/Media/Downloads 2>/dev/null | head; rm -rf $M/Media/Downloads/* 2>/dev/null
echo "--- restart store daemons ---"
for p in AppStore appstored itunesstored storekitd installd storedownloadd askpermissiond cfprefsd; do killall -9 $p 2>/dev/null && echo "restarted $p"; done
sleep 3; ps -ax | grep -E "appstored|itunesstored|installd" | grep -v grep | awk '{print $NF}'
echo "=== DONE ==="
