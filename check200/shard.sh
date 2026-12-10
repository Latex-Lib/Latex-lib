#!/usr/bin/env bash
# One shard of the 200-class check (.github/workflows/check200.yml).
#
#   shard.sh run <k>    the caches into tests/out (the ones restored, else the seed release's; with FRESH=true no
#                       result cache), then `npm run check200 -- --only <shard k's classes> --no-ask` with the Mac's
#                       environment (HOME, TinyTeX's binaries, time zone, no locale), records and work folders into
#                       $RUNNER_TEMP/out. Prints the verdict lines only (classes by index); the whole output goes up sealed.
#                       run.json "set" (optional: "200", the default, or "heldout") is passed as CHECK200_SET, so a
#                       held-out run reads tests/private/heldout (ADR-610). Its engine results stay in its own
#                       tests/out-heldout/zerotex-cache, cold each run: the result cache restored here is the 200's.
#   shard.sh seal <k>   $RUNNER_TEMP/sealed/shard-<k>.tar.zst.enc: records, work folders, the check's output and the
#                       machine's probe; delta-<k>.tar.zst.enc: the result and supply cache entries this
#                       shard added under tests/out (not when FRESH=true; a held-out run adds no engine result there)
set -euo pipefail

F=$RUNNER_TEMP/flouest
TESTS=$F/template-automation/Heuristic/Handler_Builder/Handlers/tests
OUT=$RUNNER_TEMP/out
CACHES=$RUNNER_TEMP/caches
MARK=$RUNNER_TEMP/.before-check
k=${2:?the shard}
seal() { zstd -q -T0 -3 | openssl enc -aes-256-cbc -pbkdf2 -iter 200000 -salt -pass env:FLOUEST_KEY; }
unseal() { openssl enc -d -aes-256-cbc -pbkdf2 -iter 200000 -pass env:FLOUEST_KEY | zstd -dq; }

case "${1:-}" in
  run)
    : "${USER_HOME:?}" "${FLOUEST_KEY:?}"
    mkdir -p "$OUT" "$TESTS/out/_shared"
    # The seed (the Mac's store, supply cache and result cache), for whatever no cache brought.
    # A fresh run restores no result cache, so it always takes the supply cache (CTAN's index) from the seed.
    need_seed=0
    [ -d "$CACHES/package-archives" ] || need_seed=1
    [ -f "$CACHES/results.tar.zst.enc" ] || need_seed=1
    if [ "$need_seed" = 1 ]; then
      seed="$RUNNER_TEMP/seed"; mkdir -p "$seed"
      gh release download "$(jq -r .seed check200/run.json)" --repo "$(jq -r --arg d "$GITHUB_REPOSITORY" '.releases // $d' check200/run.json)" --pattern 'seed.tar.zst.enc*' --dir "$seed" --clobber
      cat "$seed"/seed.tar.zst.enc* | unseal | tar -x -C "$seed"
      [ -d "$CACHES/package-archives" ] || { mkdir -p "$CACHES"; mv "$seed/_shared/package-archives" "$CACHES/package-archives"; echo "shard: archive store from the seed"; }
    fi
    mv "$CACHES/package-archives" "$TESTS/out/_shared/package-archives"
    if [ -f "$CACHES/results.tar.zst.enc" ]; then
      unseal < "$CACHES/results.tar.zst.enc" | tar -x -C "$TESTS/out"
      echo "shard: result and supply caches from the Actions cache"
    elif [ -d "${seed:-/nonexistent}/supply-cache" ]; then
      mv "$seed/supply-cache" "$TESTS/out/supply-cache"
      if [ "${FRESH:-false}" = true ]; then echo "shard: fresh, no result cache"; else mv "$seed/zerotex-cache" "$TESTS/out/zerotex-cache"; echo "shard: result and supply caches from the seed"; fi
    fi
    [ "${FRESH:-false}" != true ] || rm -rf "$TESTS/out/zerotex-cache"
    rm -rf "${seed:-/nonexistent}"
    echo "shard: $(find "$TESTS/out/_shared/package-archives" -type f | wc -l) archives, $(find "$TESTS/out/zerotex-cache" -type f 2>/dev/null | wc -l) saved results"
    only=$(jq -r ".[$k] | map(tostring) | join(\",\")" check200/shards.json)
    classes=$(jq -r '.classes // 3' check200/run.json)
    checkset=""
    [ ! -f check200/shard-meta.json ] || checkset=$(jq -r --argjson k "$k" '.[$k].set // empty' check200/shard-meta.json)
    [ -n "$checkset" ] || checkset=$(jq -r '.set // "200"' check200/run.json)
    echo "shard $k: set $checkset"
    # The runner's own system fonts (DejaVu, Liberation...) hidden from TeX: on the Mac, XeTeX finds fonts by name through
    # Core Text, which sees none of them, so a class asking for one by name must fail here as it does there. Apple's
    # fonts cannot come along, so a class whose papers use one runs on the Mac (run.json "mac", plan.mjs --except).
    printf '<?xml version="1.0"?>\n<!DOCTYPE fontconfig SYSTEM "urn:fontconfig:fonts.dtd">\n<fontconfig><cachedir>%s</cachedir></fontconfig>\n' "$RUNNER_TEMP/fc-cache" > "$RUNNER_TEMP/fonts.conf"
    touch "$MARK"
    start=$(date +%s)
    status=0
    (cd "$TESTS/.." && env -u ANTHROPIC_BASE_URL -u ANTHROPIC_API_KEY -u LANG -u LC_ALL -u LANGUAGE \
      HOME="$USER_HOME" TZ=America/Chicago CHECK200_OUT="$OUT" CHECK200_SET="$checkset" FONTCONFIG_FILE="$RUNNER_TEMP/fonts.conf" \
      CLASS_READER_TEX="$USER_HOME/Library/TinyTeX/bin/x86_64-linux" \
      npm run --silent check200 -- --only "$only" --no-ask --classes "$classes") > "$OUT/check.log" 2>&1 || status=$?
    echo "shard $k: $(( $(date +%s) - start )) s, exit $status"
    # The verdict lines (a TeX Live class by its path, a private one by its index) and the counts, nothing else.
    grep -E '^((kit|library) #[0-9]+|[A-Za-z0-9._-]+/[A-Za-z0-9._/-]+\.cls): [a-z-]+( \([a-z]+\))? \[[0-9]+ s\]$|^[0-9]+ classes: |^Typesetting ' "$OUT/check.log" || true
    exit "$status"
    ;;
  seal)
    mkdir -p "$RUNNER_TEMP/sealed"
    bash check200/setup.sh probe > "$OUT/machine.txt" 2>&1 || true
    (cd "$OUT" && tar -cf - $(ls -d records work check.log machine.txt summary.json 2>/dev/null)) | seal > "$RUNNER_TEMP/sealed/shard-$k.tar.zst.enc"
    echo "seal: shard $k, $(du -h "$RUNNER_TEMP/sealed/shard-$k.tar.zst.enc" | cut -f1)"
    if [ "${FRESH:-false}" != true ] && [ -f "$MARK" ]; then
      list=$(cd "$TESTS/out" && find zerotex-cache supply-cache -type f -newer "$MARK" 2>/dev/null || true)
      if [ -n "$list" ]; then
        (cd "$TESTS/out" && printf '%s\n' "$list" | tar -cf - -T -) | seal > "$RUNNER_TEMP/sealed/delta-$k.tar.zst.enc"
        echo "seal: delta $k, $(printf '%s\n' "$list" | wc -l) files"
      fi
    fi
    ;;
  *) sed -n '2,13p' "$0" >&2; exit 2 ;;
esac
