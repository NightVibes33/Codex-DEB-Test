# Runs on the GitHub runner before the remote script. Fetches the official TrollStore release and verifies it against GitHub's asset digest.
api=$(curl -fsSL https://api.github.com/repos/opa334/TrollStore/releases/latest)
tag=$(printf '%s' "$api" | python3 -c 'import json,sys;print(json.load(sys.stdin)["tag_name"])')
digest=$(printf '%s' "$api" | python3 -c 'import json,sys;print([a.get("digest","") for a in json.load(sys.stdin)["assets"] if a["name"]=="TrollStore.tar"][0])')
curl -fsSL -o TrollStore.tar "https://github.com/opa334/TrollStore/releases/download/$tag/TrollStore.tar"
got="sha256:$(sha256sum TrollStore.tar | cut -d' ' -f1)"
echo "TrollStore release $tag digest=$digest got=$got"
if [ -n "$digest" ] && [ "$digest" != "$got" ]; then echo "digest mismatch"; exit 1; fi
sshpass -e ssh "${opts[@]}" mobile@"$HOST" "cat > /var/mobile/Media/TrollStore-official-$tag.tar" < TrollStore.tar
export TS_TAG=$tag
