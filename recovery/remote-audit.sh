export PATH=/var/jb/usr/bin:/var/jb/usr/sbin:/var/jb/bin:/var/jb/sbin:/usr/bin:/usr/sbin:/bin:/sbin:$PATH
# Audit pass 2. Read-only except: downloads candidate .debs (no install) into a private folder.
set +e
sec() { echo; echo "######## $* ########"; }
JB=/var/jb
sec APT CONFIG
ls -la $JB/etc/apt/apt.conf.d/ $JB/etc/apt/auth.conf.d/ 2>/dev/null
for f in $JB/etc/apt/apt.conf.d/*; do echo "--- $f"; cat "$f"; done
sec BIGBOSS RELEASE
cat $JB/var/lib/apt/lists/apt.thebigboss.org_repofiles_cydia_dists_stable_Release
sec REPO STANZAS
for spec in "apt.thebigboss.org_repofiles_cydia_dists_stable_main_binary-iphoneos-arm64_Packages:preferenceloader com.opa334.altlist com.opa334.choicy com.tigisoftware.filza com.opa334.libsandy com.cydiageek.downloadpercent com.tigisoftware.appdatamanager" "havoc.app_._Packages:com.sugiuta.circleapps15 com.opa334.trollstorehelper com.opa334.cranelite com.spark.libsparkapplist com.hoangdus.speedster com.nahtedetihw.airpodscompanion me.tomt000.stageduo" "repo.chariz.com_._Packages:ws.hbang.common com.spark.snowboard"; do
  file=$JB/var/lib/apt/lists/${spec%%:*}
  for p in ${spec#*:}; do
    echo "== $p ($file)"
    awk -v P="$p" 'BEGIN{RS="";FS="\n"} { for(i=1;i<=NF;i++) if($i=="Package: " P){ for(j=1;j<=NF;j++) if($j ~ /^(Package|Version|Architecture|Maintainer|Author|Depends|Filename|SHA256|Tag|Depiction|Section|Size|Conflicts|Pre-Depends):/) print $j; print "--"; } }' "$file" | head -40
  done
done
sec DOWNLOAD TEST
D=/var/mobile/Media/recovery-downloads; mkdir -p $D; chown _apt $D 2>/dev/null; cd $D
for p in ws.hbang.common com.opa334.trollstorehelper com.spark.snowboard com.spark.libsparkapplist com.opa334.cranelite com.hoangdus.speedster com.nahtedetihw.airpodscompanion me.tomt000.stageduo com.cydiageek.downloadpercent com.opa334.libsandy com.tigisoftware.filza com.tigisoftware.appdatamanager com.sugiuta.circleapps15; do
  echo "== $p"; apt-get download -o Acquire::Retries=0 "$p" 2>&1 | tail -2
done
ls -la $D; for f in $D/*.deb; do sha256sum "$f"; done
sec TROLLSTORE DETAIL
A=$(ls -d /var/containers/Bundle/Application/*/TrollStore.app | head -1)
for p in "$A/Info.plist" /var/mobile/Media/TrollStore-Info-before-url-rollback.plist; do echo "--- $p"; sha256sum "$p"; plutil -p "$p" 2>/dev/null || cat "$p"; done
echo "=== B64 TrollStore binary"; gzip -c "$A/TrollStore" | base64 | tr -d '\n'; echo
echo "=== B64 current Info.plist"; base64 < "$A/Info.plist" | tr -d '\n'; echo
echo "=== B64 backup Info.plist"; base64 < /var/mobile/Media/TrollStore-Info-before-url-rollback.plist | tr -d '\n'; echo
ls -la /var/mobile/Media/ | grep -i -E 'troll|claude|info'
sec NEWTERM AND SHELL
grep -E '^(mobile|root):' $JB/etc/passwd /etc/passwd 2>/dev/null
ls -la /var/mobile/ | grep -E '^\S+\s+\S+\s+\S+\s+\S+\s+\S+\s+\S+\s+\S+\s+\S+\s+\.'
for f in /var/mobile/.zshrc /var/mobile/.zprofile /var/mobile/.bashrc /var/mobile/.bash_profile /var/mobile/.profile $JB/etc/zshrc $JB/etc/zprofile $JB/etc/profile; do [ -f "$f" ] && { echo "--- $f"; cat "$f" | head -40; }; done
plutil -p $JB/Applications/NewTerm.app/Info.plist 2>/dev/null | head -80
sec CLAUDE CODE DETAIL
plutil -p $JB/Applications/ClaudeCode.app/Info.plist
cat $JB/Applications/ClaudeCode.app/launcher.m; echo; cat $JB/Applications/ClaudeCode.app/launcher.c; echo
cat $JB/Applications/ClaudeCode.app/entitlements.xml
ls -la /var/mobile/Media/ClaudeCode-launcher-original*; file /var/mobile/Media/ClaudeCode-launcher-original* 2>/dev/null
strings $JB/Applications/ClaudeCode.app/ClaudeCode 2>/dev/null | grep -i -E 'newterm|pasteboard|claude|open|/var' | head -40
cat $JB/usr/local/bin/claude; echo; cat $JB/usr/local/bin/claude-auth | head -60
sec INJECTION CHECK
ls $JB/usr/bin | grep -E '^(lsof|vmmap|frida|cycript)$'
SB=$(pgrep -x SpringBoard); echo "SpringBoard pid $SB"; ps -o pid,lstart,command -p $SB
command -v lsof >/dev/null && lsof -p $SB 2>/dev/null | grep -E 'TweakInject|ellekit|libhooker|substrate' | awk '{print $NF}' | sort -u
ls -la $JB/usr/lib/ellekit* $JB/usr/lib/libellekit* $JB/usr/lib/libsubstrate* $JB/usr/lib/TweakLoader* $JB/basebin 2>/dev/null | head
sec END
