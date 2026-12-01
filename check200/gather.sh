#!/usr/bin/env bash
# The gather job (.github/workflows/check200.yml): the shards' additions (artifacts check200-delta-*) folded into the
# caches restored at $RUNNER_TEMP/caches (else the seed release's), for the next run. Says on $GITHUB_OUTPUT which
# changed (archives=new, results=new), so only those are saved.
set -euo pipefail
: "${FLOUEST_KEY:?}"
CACHES=$RUNNER_TEMP/caches
W=$RUNNER_TEMP/fold
seal() { zstd -q -T0 -10 | openssl enc -aes-256-cbc -pbkdf2 -iter 200000 -salt -pass env:FLOUEST_KEY; }
unseal() { openssl enc -d -aes-256-cbc -pbkdf2 -iter 200000 -pass env:FLOUEST_KEY | zstd -dq; }

shopt -s nullglob
deltas=("$RUNNER_TEMP"/deltas/delta-*.tar.zst.enc)
if [ "${#deltas[@]}" -eq 0 ]; then echo "gather: no shard added anything"; exit 0; fi

mkdir -p "$W/new" "$W/base"
for d in "${deltas[@]}"; do unseal < "$d" | tar -x -C "$W/new"; done
if [ ! -d "$CACHES/package-archives" ] || [ ! -f "$CACHES/results.tar.zst.enc" ]; then
  gh release download "$(jq -r .seed check200/run.json)" --repo "$(jq -r --arg d "$GITHUB_REPOSITORY" '.releases // $d' check200/run.json)" --pattern 'seed.tar.zst.enc*' --dir "$W/seed" --clobber
  cat "$W"/seed/seed.tar.zst.enc* | unseal | tar -x -C "$W/base"
  [ -d "$CACHES/package-archives" ] || { mkdir -p "$CACHES"; mv "$W/base/_shared/package-archives" "$CACHES/package-archives"; }
fi
[ ! -f "$CACHES/results.tar.zst.enc" ] || { rm -rf "$W/base"; mkdir -p "$W/base"; unseal < "$CACHES/results.tar.zst.enc" | tar -x -C "$W/base"; }

if [ -d "$W/new/_shared/package-archives" ]; then
  n=$(find "$W/new/_shared/package-archives" -type f | wc -l)
  cp -R "$W/new/_shared/package-archives/." "$CACHES/package-archives/"
  echo "archives=new" >> "$GITHUB_OUTPUT"
  echo "gather: $n archive files added, $(find "$CACHES/package-archives" -type f | wc -l) in the store"
fi
if [ -d "$W/new/zerotex-cache" ] || [ -d "$W/new/supply-cache" ]; then
  for c in zerotex-cache supply-cache; do
    mkdir -p "$W/base/$c"
    [ ! -d "$W/new/$c" ] || cp -R "$W/new/$c/." "$W/base/$c/"
  done
  (cd "$W/base" && tar -cf - zerotex-cache supply-cache) | seal > "$CACHES/results.tar.zst.enc"
  echo "results=new" >> "$GITHUB_OUTPUT"
  echo "gather: $(find "$W/base/zerotex-cache" -type f | wc -l) saved results, $(du -h "$CACHES/results.tar.zst.enc" | cut -f1) sealed"
fi
