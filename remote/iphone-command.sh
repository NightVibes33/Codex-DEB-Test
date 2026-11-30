echo "=== INTERNAL RECON ==="
sw_vers 2>/dev/null; uname -a; sysctl -n hw.machine 2>/dev/null
MG=/var/containers/Shared/SystemGroup/systemgroup.com.apple.mobilegestaltcache/Library/Caches/com.apple.MobileGestalt.plist
ls -la "$MG"
mkdir -p /var/mobile/internal-backup
cp -p "$MG" /var/mobile/internal-backup/com.apple.MobileGestalt.plist.orig && echo "MG_BACKUP_OK"
cp -p /var/mobile/Library/Preferences/.GlobalPreferences.plist /var/mobile/internal-backup/ 2>/dev/null && echo GP_BACKUP_OK
ls -la /var/mobile/internal-backup
for t in plutil defaults plistutil ldid python3; do echo "$t=$(command -v $t)"; done
plutil 2>&1 | head -25
head -c 8 "$MG" | od -c | head -2
grep -c "EqrsVvjcYDdxHBiQmGhAWw\|LBJfwOEzExRxzlAnSuI7eg" "$MG"
echo "=== END ==="
