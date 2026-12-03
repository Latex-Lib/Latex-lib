#!/usr/bin/env bash
# The gather job (.github/workflows/check200.yml): the shards' additions to the result and supply caches (artifacts
# check200-delta-*) folded into the result cache restored at $RUNNER_TEMP/caches/results.tar.zst.enc (else the seed
# release's), sealed again for the next run. Says results=new on $GITHUB_OUTPUT when it changed, so only then is it
# saved. With no result cache yet, the seed goes into it even when no shard added anything: the next run starts warm.
# (The package-archive store is the store job's, whole: check200/store.sh.) The result cache is the 200's alone: a
# held-out run (run.json "set", ADR-610) keeps its engine results, each with its paper's log, in tests/out-heldout, which
# shard.sh never seals, so no delta and no later run of the 200 carries a held-out paper.
set -euo pipefail
: "${FLOUEST_KEY:?}"
CACHES=$RUNNER_TEMP/caches
W=$RUNNER_TEMP/fold
seal() { zstd -q -T0 -10 | openssl enc -aes-256-cbc -pbkdf2 -iter 200000 -salt -pass env:FLOUEST_KEY; }
unseal() { openssl enc -d -aes-256-cbc -pbkdf2 -iter 200000 -pass env:FLOUEST_KEY | zstd -dq; }
releases=$(jq -r --arg d "$GITHUB_REPOSITORY" '.releases // $d' check200/run.json)

shopt -s nullglob
deltas=("$RUNNER_TEMP"/deltas/delta-*.tar.zst.enc)
seeded=0
[ -f "$CACHES/results.tar.zst.enc" ] || seeded=1
if [ "${#deltas[@]}" -eq 0 ] && [ "$seeded" = 0 ]; then echo "gather: no shard added anything"; exit 0; fi

mkdir -p "$W/new" "$W/base"
for d in "${deltas[@]}"; do unseal < "$d" | tar -x -C "$W/new"; done
if [ "$seeded" = 1 ]; then
  gh release download "$(jq -r .seed check200/run.json)" --repo "$releases" --pattern 'seed.tar.zst.enc*' --dir "$W/seed" --clobber
  cat "$W"/seed/seed.tar.zst.enc* | unseal | tar -x -C "$W/base" zerotex-cache supply-cache
  echo "gather: no result cache yet, starting from the seed"
else
  unseal < "$CACHES/results.tar.zst.enc" | tar -x -C "$W/base"
fi
for c in zerotex-cache supply-cache; do
  mkdir -p "$W/base/$c"
  [ ! -d "$W/new/$c" ] || cp -R "$W/new/$c/." "$W/base/$c/"
done
mkdir -p "$CACHES"
(cd "$W/base" && tar -cf - zerotex-cache supply-cache) | seal > "$CACHES/results.tar.zst.enc"
echo "results=new" >> "$GITHUB_OUTPUT"
echo "gather: $(find "$W/new" -type f | wc -l) files added, $(find "$W/base/zerotex-cache" -type f | wc -l) saved results, $(du -h "$CACHES/results.tar.zst.enc" | cut -f1) sealed"
