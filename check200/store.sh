#!/usr/bin/env bash
# The engine harness's package-archive store (ADR-572), whole, for the check on GitHub's runners. One store for both
# sets of the check (run.json "set", ADR-610): it holds the mirror's archives, no class's verdict.
#
#   store.sh build    into $RUNNER_TEMP/caches/package-archives/<mirror host>/<path>/: every archive of the release
#                     miktex-<snapshot> (the library matrix's copy of the package mirror) that archive-headers.jsonl
#                     lists, each with its <file>.headers.json as the harness writes it; an archive whose size or MD5
#                     is not the one the mirror answered is left out (and counted)
#
# Why: the mirror refuses GitHub's runners (HTTP 403), and the harness answers an engine's request for an archive the
# store holds from disk, so with the store whole the engine never meets the mirror. The bytes are the mirror's (MD5 =
# the mirror's ETag), the headers the mirror's own (one HEAD from the Mac: headers.sh), so the engine sees what it
# would see from the mirror.
set -euo pipefail
H=check200/archive-headers.jsonl
base=$(head -1 "$H" | jq -r .base)
mirror=$(head -1 "$H" | jq -r .mirror)
snapshot=${mirror##*/s}
rel=${base#https://}
dest="$RUNNER_TEMP/caches/package-archives/$rel"
work="$RUNNER_TEMP/miktex"
releases=$(jq -r --arg d "$GITHUB_REPOSITORY" '.releases // $d' check200/run.json)

case "${1:-}" in
  build)
    mkdir -p "$work/parts" "$work/x" "$dest"
    gh release download "miktex-$snapshot" --repo "$releases" --pattern "miktex-$snapshot.tar.part*" --dir "$work/parts" --clobber
    cat "$work"/parts/miktex-"$snapshot".tar.part* | tar -x -C "$work/x" packages
    rm -rf "$work/parts"
    python3 -I - "$H" "$work/x/packages" "$dest" <<'EOF'
import hashlib, json, os, sys
listing, src, dest = sys.argv[1:4]
kept = bad = absent = 0
with open(listing) as f:
    next(f)
    for line in f:
        a = json.loads(line)
        p = os.path.join(src, a["file"])
        if not os.path.isfile(p):
            absent += 1; continue
        h = hashlib.md5()
        with open(p, "rb") as g:
            for chunk in iter(lambda: g.read(1 << 20), b""): h.update(chunk)
        if os.path.getsize(p) != a["size"] or h.hexdigest() != a["md5"]:
            bad += 1; continue
        os.replace(p, os.path.join(dest, a["file"]))
        headers = dict(a["headers"]); headers.setdefault("access-control-allow-origin", "*")
        with open(os.path.join(dest, a["file"] + ".headers.json"), "w") as g:
            g.write(json.dumps(headers, separators=(",", ":")) + "\n")
        kept += 1
print(f"store: {kept} archives kept, {bad} with another size or MD5 left out, {absent} not in the release")
if kept == 0: sys.exit(1)
EOF
    rm -rf "$work"
    echo "store: $(du -sh "$RUNNER_TEMP/caches/package-archives" | cut -f1)"
    ;;
  *) sed -n '2,13p' "$0" >&2; exit 2 ;;
esac
