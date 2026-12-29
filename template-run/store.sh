#!/usr/bin/env bash
# The engine's package archives for one job, into $RUNNER_TEMP/caches/package-archives: the package mirror refuses
# GitHub's machines (HTTP 403), so they come from the release miktex-9766 of this repository, each checked against the
# size and MD5 the mirror gave (archive-headers.jsonl).
#
#   store.sh        those packages.txt names, some 240 MB of 3.3 GB: the archives every template so far has asked for
#   store.sh all    every one: job.mjs asks for it when a command met a package that is not among them
set -euo pipefail
H=template-run/archive-headers.jsonl
base=$(head -1 "$H" | jq -r .base)
snapshot=$(head -1 "$H" | jq -r .mirror); snapshot=${snapshot##*/s}
dest="$RUNNER_TEMP/caches/package-archives/${base#https://}"
work="$RUNNER_TEMP/miktex"
mkdir -p "$work" "$dest"
gh release download "miktex-$snapshot" --repo "$GITHUB_REPOSITORY" --pattern "miktex-$snapshot.tar.part*" --dir "$work" --clobber
if [ "${1:-}" = all ]; then echo packages > "$work/wanted"; else sed 's#^#packages/#' template-run/packages.txt > "$work/wanted"; fi
cat "$work"/miktex-"$snapshot".tar.part* | tar -x -C "$work" -T "$work/wanted" || echo "store: some names are not in the release"
rm -f "$work"/miktex-*.part*
python3 -I - "$H" "$work/packages" "$dest" <<'PY'
import hashlib, json, os, sys
listing, src, dest = sys.argv[1:4]
kept = bad = 0
with open(listing) as f:
    next(f)
    for line in f:
        a = json.loads(line); p = os.path.join(src, a["file"])
        if not os.path.isfile(p): continue
        with open(p, "rb") as g: body = g.read()
        if len(body) != a["size"] or hashlib.md5(body).hexdigest() != a["md5"]:
            bad += 1; continue
        os.replace(p, os.path.join(dest, a["file"]))
        with open(os.path.join(dest, a["file"] + ".headers.json"), "w") as g: g.write(json.dumps(a["headers"], separators=(",", ":")) + "\n")
        kept += 1
print(f"store: {kept} archives kept, {bad} left out for another size or MD5")
sys.exit(0 if kept else 1)
PY
rm -rf "$work"
