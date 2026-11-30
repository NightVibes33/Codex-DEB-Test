echo "=== APPLY INTERNAL ==="
MG=/var/containers/Shared/SystemGroup/systemgroup.com.apple.mobilegestaltcache/Library/Caches/com.apple.MobileGestalt.plist
BK=/var/mobile/internal-backup
test -s $BK/com.apple.MobileGestalt.plist.orig || { echo NO_BACKUP_ABORT; exit 1; }
cat > $BK/restore.sh <<'R'
#!/var/jb/bin/sh
MG=/var/containers/Shared/SystemGroup/systemgroup.com.apple.mobilegestaltcache/Library/Caches/com.apple.MobileGestalt.plist
cp -p /var/mobile/internal-backup/com.apple.MobileGestalt.plist.orig "$MG"
cp -p /var/mobile/internal-backup/.GlobalPreferences.plist /var/mobile/Library/Preferences/.GlobalPreferences.plist
killall cfprefsd; killall -9 backboardd
R
chmod 755 $BK/restore.sh
cp -p "$MG" /tmp/mg.work
plutil -key CacheExtra -key EqrsVvjcYDdxHBiQmGhAWw -value 1 -type int /tmp/mg.work
plutil -key CacheExtra -key LBJfwOEzExRxzlAnSuI7eg -value 1 -type int /tmp/mg.work
plutil -convert binary1 /tmp/mg.work >/dev/null 2>&1
A=$(plutil -key CacheExtra -key EqrsVvjcYDdxHBiQmGhAWw /tmp/mg.work); B=$(plutil -key CacheExtra -key LBJfwOEzExRxzlAnSuI7eg /tmp/mg.work)
N=$(plutil -key CacheVersion /tmp/mg.work 2>/dev/null | wc -c); S0=$(wc -c < "$MG"); S1=$(wc -c < /tmp/mg.work); head -c 6 /tmp/mg.work | grep -q bplist && BP=1 || BP=0; echo "sizes $S0 -> $S1 bplist=$BP"
echo "internalInstall=$A internalStorage=$B topkeys=$N"
if [ "$A" = 1 ] && [ "$B" = 1 ] && [ "$BP" = 1 ] && [ "$S1" -gt 1000 ]; then
  cp /tmp/mg.work "$MG"; chown mobile:wheel "$MG"; chmod 644 "$MG"; echo MG_APPLIED
else echo MG_VERIFY_FAIL_NOT_APPLIED; exit 1; fi
U="sudo -u mobile"
$U defaults write -g UIStatusBarShowBuildVersion -bool YES
$U defaults write -g iMessageDiagnosticsEnabled -bool YES
$U defaults write -g IDSDiagnosticsEnabled -bool YES
$U defaults write -g VCDiagnosticsEnabled -bool YES
$U defaults write -g AccessoryDeveloperEnabled -bool YES
$U defaults write com.apple.AppStore debugGestureEnabled -bool YES
$U defaults write com.apple.mobilenotes DebugModeEnabled -bool YES
$U defaults write com.apple.springboard SBShowAuthenticationEngineeringUI -bool YES
$U defaults read -g UIStatusBarShowBuildVersion
killall cfprefsd 2>/dev/null
echo "respringing (userspace)..."
( sleep 2; killall -9 backboardd ) >/dev/null 2>&1 &
echo "=== DONE ==="
