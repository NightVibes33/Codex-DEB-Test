export PATH=/var/jb/usr/bin:/var/jb/usr/sbin:/var/jb/bin:/var/jb/sbin:/usr/bin:/usr/sbin:/bin:/sbin:$PATH
# Pass 3: backup, Cephei + TrollStore Helper, official TrollStore reinstall, isolated CircleApps15 test with auto-rollback.
set +e
sec() { echo; echo "######## $* ########"; }
JB=/var/jb
D=/var/mobile/Media/recovery-downloads
B=/var/mobile/Media/tweak-recovery-before-restore
CR=/var/mobile/Library/Logs/CrashReporter
mkdir -p "$B"

safe_install() { # args: label, debs/packages...
  label=$1; shift
  apt-get -s --no-remove -o APT::Get::AllowUnauthenticated=false install "$@" > "$B/plan-$label.txt" 2>&1; rc=$?
  cat "$B/plan-$label.txt" | grep -E '^(Inst|Remv|Conf|E:)'
  if [ $rc -ne 0 ]; then echo "SIMULATION FAILED for $label"; tail -5 "$B/plan-$label.txt"; return 1; fi
  if grep -Eq '^Remv |^Inst (openssh[^ ]*|ellekit|dpkg|apt[^ ]*|libc6|firmware|procursus[^ ]*|sudo|zsh|bash)( |:)|^Inst [^ ]+ \[' "$B/plan-$label.txt"; then echo "UNSAFE PLAN rejected for $label"; return 1; fi
  DEBIAN_FRONTEND=noninteractive apt-get -y --no-remove -o APT::Get::AllowUnauthenticated=false -o Acquire::Retries=1 install "$@" </dev/null > "$B/install-$label.txt" 2>&1; rc=$?
  tail -8 "$B/install-$label.txt"
  return $rc
}
sb_pid() { ps -axo pid,comm | awk '$2 ~ /SpringBoard$/ {print $1}' | head -1; }

sec BACKUP
SNAP=$B/snapshot-$(date +%Y%m%d-%H%M%S); mkdir -p "$SNAP"
dpkg-query -W -f='${Package}\t${Version}\t${Status}\n' > "$SNAP/packages.tsv"
tar -C / -cf "$SNAP/state.tar" var/jb/Library/dpkg var/jb/var/lib/dpkg var/jb/etc/apt var/mobile/Library/Preferences 2>/dev/null
TSA=$(ls -d /var/containers/Bundle/Application/*/TrollStore.app | head -1)
cp -p "$TSA/Info.plist" "$SNAP/TrollStore-Info-current.plist"
ls -la "$SNAP"

sec CEPHEI AND TROLLSTORE HELPER
apt-get update -o Acquire::Retries=1 >/dev/null 2>&1
safe_install cephei ws.hbang.common
safe_install trollhelper com.opa334.trollstorehelper
dpkg-query -W -f='${Package} ${Version} ${db:Status-Abbrev}\n' ws.hbang.common com.opa334.trollstorehelper
dpkg -L com.opa334.trollstorehelper | grep -v '\.png$' | head -30

sec TROLLSTORE REINSTALL
echo "tag=$TS_TAG"
TAR=/var/mobile/Media/TrollStore-official-$TS_TAG.tar
ls -la "$TAR"; sha256sum "$TAR"
H=$(dpkg -L com.opa334.trollstorehelper | grep '/trollstorehelper$' | head -1)
[ -z "$H" ] && H="$TSA/trollstorehelper"
echo "helper=$H"; ls -la "$H"
TS_APPS_BEFORE=$(ls /var/containers/Bundle/Application/*/ | grep -c '\.app$')
if [ -s "$TAR" ] && [ -n "$TS_TAG" ]; then
  "$H" install-trollstore "$TAR" 2>&1 | tail -20; echo "helper rc=$?"
fi
TSA=$(ls -d /var/containers/Bundle/Application/*/TrollStore.app | head -1)
echo "TrollStore now at $TSA"; ls -la "$TSA" | grep -E 'Info.plist|TrollStore$|trollstorehelper|PersistenceHelper'
sha256sum "$TSA/Info.plist"
plutil -key CFBundleShortVersionString "$TSA/Info.plist" 2>/dev/null; plutil -key CFBundleVersion "$TSA/Info.plist" 2>/dev/null
echo "apps before=$TS_APPS_BEFORE after=$(ls /var/containers/Bundle/Application/*/ | grep -c '\.app$')"
uicache -p "$TSA" 2>&1 | tail -2
sleep 2
su mobile -c "uiopen --bundleid com.opa334.TrollStore" 2>&1 || uiopen --bundleid com.opa334.TrollStore 2>&1
sleep 8
echo "TrollStore processes:"; ps -axo pid,etime,command | grep -i 'TrollStore.app/TrollStore' | grep -v grep
ls -t $CR | head -5

sec CIRCLEAPPS15 ISOLATED TEST
CA=$D/com.sugiuta.circleapps15_1.0.2_iphoneos-arm64.deb
sha256sum "$CA" /var/mobile/Media/Erika/SavedPackages/com.sugiuta.circleapps15_v1.0.2_iphoneos-arm64.deb
cmp "$CA" /var/mobile/Media/Erika/SavedPackages/com.sugiuta.circleapps15_v1.0.2_iphoneos-arm64.deb && echo "saved DEB identical to verified Havoc download"
touch /tmp/ca-mark
if safe_install circleapps "$CA"; then
  ls -la $JB/usr/lib/TweakInject/ | grep -i circle
  cat $JB/usr/lib/TweakInject/CircleAppsiPhone.plist; echo
  P0=$(sb_pid); echo "SpringBoard pid before respring: $P0"
  sbreload 2>&1 | tail -2 || killall -9 SpringBoard
  sleep 25; P1=$(sb_pid); echo "pid +25s: $P1"
  sleep 50; P2=$(sb_pid); echo "pid +75s: $P2"
  NEW=$(find $CR -maxdepth 2 -newer /tmp/ca-mark -name 'SpringBoard*' 2>/dev/null)
  echo "new SpringBoard reports: $NEW"
  if [ -z "$P2" ] || [ "$P1" != "$P2" ] || [ -n "$NEW" ]; then
    echo "SPRINGBOARD UNSTABLE -> disabling CircleApps (files kept, plist renamed)"
    for f in $JB/usr/lib/TweakInject/CircleApps*.plist; do mv "$f" "$f.disabled"; done
    for f in $NEW; do echo "=== $f"; head -c 4000 "$f"; echo; grep -n -i -E -A25 'Thread [0-9]+ Crashed|Last Exception Backtrace|"exception"|faultingThread' "$f" | head -120; grep -o -i -E '"name" *: *"[^"]*(circle|Tweak|ellekit|Cephei|MacDock|MacStatus|Cylinder|Choicy|CCSupport|Charging)[^"]*"' "$f" | sort -u; done
    sbreload 2>&1 | tail -1; sleep 20; echo "pid after rollback: $(sb_pid)"
  else
    echo "SPRINGBOARD STABLE for 75s with CircleApps15 loaded"
  fi
fi
ls -la /var/mobile/Library/Preferences/ | grep -i -E 'sugiuta|circleapps'
ls -t $CR | head -8

sec INJECTION CHECK
P=$(sb_pid); echo "SpringBoard pid $P"; ps -o pid,etime,command -p "$P"
apt-get -s install lsof >/dev/null 2>&1 && DEBIAN_FRONTEND=noninteractive apt-get -y --no-remove install lsof </dev/null >/dev/null 2>&1
command -v lsof && lsof -p "$P" 2>/dev/null | awk '{print $NF}' | grep -E 'TweakInject|ellekit|libsubstrate|Cephei|PreferenceLoader' | sort -u

sec END
