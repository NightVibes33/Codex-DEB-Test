export PATH=/var/jb/usr/bin:/var/jb/usr/sbin:/var/jb/bin:/var/jb/sbin:/usr/bin:/usr/sbin:/bin:/sbin:$PATH
# READ-ONLY audit. Makes no changes to the device.
set +e
sec() { echo; echo "######## $* ########"; }
JB=/var/jb
CR=/var/mobile/Library/Logs/CrashReporter
sec IDENTITY
id; uname -a; sw_vers 2>/dev/null; ls -ld /var/jb; readlink /var/jb; date
sec DPKG LIST
dpkg-query -W -f='${Package}\t${Version}\t${db:Status-Abbrev}\t${Name}\n' | sort
sec DPKG AUDIT
dpkg --audit
sec APT SOURCES
for f in $JB/etc/apt/sources.list.d/* $JB/etc/apt/sources.list; do [ -f "$f" ] && { echo "--- $f"; cat "$f"; }; done
ls -la $JB/etc/apt/trusted.gpg.d/ 2>/dev/null
ls -la $JB/var/lib/apt/lists/ 2>/dev/null | head -60
sec SAVED DEBS
for d in /var/mobile/Media/Erika/SavedPackages/*.deb; do printf '%s | ' "${d##*/}"; dpkg-deb -f "$d" Package Version Depends 2>/dev/null | tr '\n' ' '; echo; done
sec APT ARCHIVES
ls -la $JB/var/cache/apt/archives/ 2>/dev/null
sec TWEAKINJECT
ls -la $JB/usr/lib/TweakInject/ 2>/dev/null
ls -la $JB/Library/MobileSubstrate/DynamicLibraries 2>/dev/null | head -5
sec PREFERENCELOADER BUNDLES
ls $JB/Library/PreferenceLoader/Preferences/ $JB/Library/PreferenceBundles/ 2>/dev/null
sec RECOVERY BACKUP DIR
ls -la /var/mobile/Media/tweak-recovery-before-restore/ 2>/dev/null
sec CRASH REPORT INDEX
ls -lt $CR 2>/dev/null | head -60
sec SPRINGBOARD REPORTS MENTIONING CIRCLEAPPS
for f in $(ls -t $CR/SpringBoard* $CR/Retired/SpringBoard* 2>/dev/null | head -40); do
  n=$(grep -c -i circleapps "$f" 2>/dev/null); echo "$n $f"
done
latest=$(for f in $(ls -t $CR/SpringBoard* $CR/Retired/SpringBoard* 2>/dev/null); do grep -qi circleapps "$f" && { echo "$f"; break; }; done)
if [ -n "$latest" ]; then
  echo "=== LATEST CIRCLEAPPS-RELATED: $latest"
  head -c 2500 "$latest"; echo
  echo "--- exception/termination"
  grep -E -i '"exception"|"termination"|"type"|"signal"|"codes"|"subtype"|abort|faultingThread|asi' "$latest" | head -40
  echo "--- frames referencing tweak images"
  grep -n -i -E 'circleapps|"imageIndex"|"symbol"' "$latest" | head -150
  echo "--- usedImages (names)"
  grep -o -E '"name" *: *"[^"]+"' "$latest" | sort -u | head -200
  echo "--- legacy text format excerpt"
  grep -n -E -i -A40 'Thread [0-9]+ Crashed|Last Exception Backtrace' "$latest" | head -120
fi
sec MOST RECENT SPRINGBOARD REPORT HEAD
r=$(ls -t $CR/SpringBoard* 2>/dev/null | head -1); [ -n "$r" ] && { echo "$r"; head -c 3000 "$r"; echo; grep -n -i -E -A30 'Last Exception Backtrace|Thread [0-9]+ Crashed|"exception"' "$r" | head -80; }
sec CIRCLEAPPS PREFS
ls -la /var/mobile/Library/Preferences/ 2>/dev/null | grep -i -E 'circle|sugiuta'
for p in /var/mobile/Library/Preferences/*ircle*.plist /var/mobile/Library/Preferences/com.sugiuta*.plist; do [ -f "$p" ] && { echo "--- $p"; plutil -p "$p" 2>/dev/null || plutil "$p" 2>/dev/null || cat "$p" | head -c 2000; }; done
dpkg-deb -c /var/mobile/Media/Erika/SavedPackages/com.sugiuta.circleapps15_v1.0.2_iphoneos-arm64.deb 2>/dev/null
dpkg-deb -I /var/mobile/Media/Erika/SavedPackages/com.sugiuta.circleapps15_v1.0.2_iphoneos-arm64.deb 2>/dev/null
sec TROLLSTORE
for a in /var/containers/Bundle/Application/*/TrollStore*.app; do
  [ -d "$a" ] || continue
  echo "--- $a"; ls -la "$a" | head -60; ls -la "$(dirname "$a")"
  plutil -p "$a/Info.plist" 2>/dev/null | head -80
  ldid -e "$a/TrollStore" 2>/dev/null | head -80
  ldid -e "$a/trollstorehelper" 2>/dev/null | head -20
  file "$a/TrollStore" "$a/trollstorehelper" 2>/dev/null
done
ls -la /var/mobile/Media/TrollStore-Info-before-url-rollback.plist
for t in $(ls -t $CR/TrollStore* $CR/trollstore* 2>/dev/null | head -3); do echo "--- $t"; head -c 2500 "$t"; echo; done
apt-cache search -n trollstore 2>/dev/null
ls /var/containers/Bundle/Application/*/ 2>/dev/null | grep -E '\.app$' | sort | head -120
sec CLAUDE CODE APP
ls -la $JB/Applications/ClaudeCode.app/ 2>/dev/null
plutil -p $JB/Applications/ClaudeCode.app/Info.plist 2>/dev/null
file $JB/Applications/ClaudeCode.app/* /var/mobile/Media/ClaudeCode-launcher-original 2>/dev/null
dpkg -L com.anthropic.claude-code 2>/dev/null | head -80
command -v claude claude-auth node; node --version 2>/dev/null
for f in $(command -v claude) $(command -v claude-auth); do echo "--- $f"; head -c 1500 "$f"; echo; done
ls $JB/Applications/ | head -80
sec APT CANDIDATES
for p in com.opa334.altlist ws.hbang.common preferenceloader ellekit com.opa334.cranelite com.opa334.libsandy com.opa334.choicy com.spark.snowboard com.spark.libsparkapplist com.rpetrich.rocketbootstrap net.limneos.libbulletin com.cydiageek.downloadpercent com.michaelmelita1.interactivesiri com.michaelmelita1.little16 com.hoangdus.speedster com.nahtedetihw.airpodscompanion me.tomt000.stageduo com.tigisoftware.filza com.tigisoftware.appdatamanager com.ps.polyfills com.ps.polyfillsregexp com.ps.gboardall com.icraze.keepmyjb com.0xkuj.3dappversionspoofer com.cureux.cc26 com.sugiuta.circleapps15 com.opa334.trollstorehelper; do
  echo "== $p"; apt-cache policy "$p" 2>/dev/null | head -6
done
sec END
