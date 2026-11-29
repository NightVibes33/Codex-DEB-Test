#!/bin/sh
# Local recovery utility. Run on the owner's jailbroken iPhone, not in CI.
# audit (default): inventory only. backup: private local snapshot.
# install PACKAGE: review and install one original package via configured APT sources.
set -eu
umask 077
export PATH=/var/jb/usr/bin:/var/jb/usr/sbin:/var/jb/bin:/var/jb/sbin:$PATH
JB=/var/jb
MEDIA=/var/mobile/Media
SAVED=$MEDIA/Erika/SavedPackages
RECOVERY=$MEDIA/tweak-recovery-before-restore
mode=${1:-audit}
[ -d "$JB" ] || { echo "Rootless bootstrap not present; stopping."; exit 1; }
command -v dpkg-query >/dev/null
command -v apt-get >/dev/null
status() {
    dpkg-query -W -f='${Status} ${Version}\n' "$1" 2>/dev/null || :
}
audit() {
    echo '=== Installed package database ==='
    dpkg-query -W -f='${Package}\t${Version}\t${Status}\n'
    echo '=== Saved package metadata (not installed) ==='
    for deb in "$SAVED"/*.deb; do
        [ -f "$deb" ] || continue
        printf '%s\n' "${deb##*/}"
        dpkg-deb -f "$deb" Package Version Architecture || :
    done
    echo '=== Package database health ==='
    dpkg --audit
    echo '=== Tweak directories ==='
    for d in "$JB/usr/lib/TweakInject" "$JB/Library/MobileSubstrate/DynamicLibraries"; do
        if [ -d "$d" ]; then ls -ld "$d"; ls -1 "$d"; fi
    done
    echo '=== Recent SpringBoard reports (filenames only) ==='
    ls -t "$MEDIA/../Library/Logs/CrashReporter"/SpringBoard* 2>/dev/null | head -n 10 || :
}
backup() {
    [ "$(id -u)" = 0 ] || { echo 'Run backup as root locally.'; exit 1; }
    mkdir -p "$RECOVERY"
    SNAP=$(mktemp -d "$RECOVERY/snapshot.XXXXXX")
    chmod 0700 "$SNAP"
    dpkg-query -W -f='${Package}\t${Version}\t${Status}\n' > "$SNAP/packages.tsv"
    set --
    for p in var/jb/Library/dpkg var/jb/var/lib/dpkg var/jb/etc/apt var/mobile/Library/Preferences var/mobile/Media/Erika/SavedPackages; do
        [ ! -e "/$p" ] || set -- "$@" "$p"
    done
    [ "$#" -gt 0 ]
    tar -C / -cf "$SNAP/state.tar" "$@"
    tar -tf "$SNAP/state.tar" > "$SNAP/archive-index.txt"
    echo "Private local backup: $SNAP"
}
install_one() {
    [ "$(id -u)" = 0 ] || { echo 'Run install as root locally.'; exit 1; }
    pkg=${2:-}
    # Explicit original package IDs only; crash-associated and protected packages excluded.
    case "$pkg" in
        com.opa334.altlist|com.opa334.cranelite|com.opa334.libsandy|com.opa334.choicy|com.spark.snowboard|com.spark.libsparkapplist|ws.hbang.common|com.cydiageek.downloadpercent|com.michaelmelita1.interactivesiri|com.michaelmelita1.little16|com.hoangdus.speedster|com.nahtedetihw.airpodscompanion|me.tomt000.stageduo) ;;
        *) echo 'Package not in reviewed original-ID list; use its official Sileo listing instead.'; exit 1 ;;
    esac
    case "$(status "$pkg")" in 'install ok installed '*) echo 'Already installed; no changes.'; exit 0;; esac
    [ -z "$(dpkg --audit)" ] || { echo 'Package database needs repair first.'; exit 1; }
    apt-cache policy "$pkg"
    echo 'Confirm the candidate is the original release, rootless, iOS 15 compatible, and from its legitimate developer.'
    printf 'Continue to simulation? [y/N] '
    read -r answer
    [ "$answer" = y ] || exit 0
    plan=$(mktemp)
    trap 'rm -f "$plan"' EXIT HUP INT TERM
    apt-get -s --no-remove install "$pkg" > "$plan" 2>&1 || { cat "$plan"; exit 1; }
    cat "$plan"
    if grep -Eq '^Remv |^Inst (openssh[^ ]*|ellekit|dpkg|apt[^ ]*|libc6|firmware|procursus[^ ]*)( |:)|^Inst [^ ]+ [[]' "$plan"; then
        echo 'Plan changes an existing or protected package; stopping.'; exit 1
    else
        [ "$?" -eq 1 ] || { echo 'Cannot validate plan; stopping.'; exit 1; }
    fi
    printf 'Create backup and install this package? [y/N] '
    read -r answer
    [ "$answer" = y ] || exit 0
    backup
    apt-get --no-remove -o APT::Get::AllowUnauthenticated=false -o Acquire::AllowInsecureRepositories=false install "$pkg"
    status "$pkg"
}
case "$mode" in
    audit) audit ;;
    backup) backup ;;
    install) install_one "$@" ;;
    *) echo "Usage: sh $0 audit|backup|install PACKAGE"; exit 1 ;;
esac
