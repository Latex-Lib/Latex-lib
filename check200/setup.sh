#!/usr/bin/env bash
# The machine for one shard of the 200-class check (.github/workflows/check200.yml).
#
#   setup.sh open      the Flouest tree into $RUNNER_TEMP/flouest and the Mac's TinyTeX (Linux binaries added) at the
#                      absolute path it has on the Mac, from the releases run.json names; sets USER_HOME and
#                      MODULES_KEY for the later steps. The home path is masked in the logs. Says which set run.json
#                      names ("set", "200" by default; "heldout" needs the tree's tests/private/heldout, ADR-610).
#   setup.sh install   npm ci in the three folders whose node_modules the check loads
#   setup.sh probe     what the check sees of the machine (Node, ICU, locale, time zone, Chrome, TeX's banners and
#                      formats), so a difference from the Mac can be traced to it
set -euo pipefail

F=$RUNNER_TEMP/flouest
RUN=check200/run.json

opened() { # <release tag> <name>: the release's <name>.tar.zst.enc (or its parts), opened, as a tar stream
  local dir="$RUNNER_TEMP/download/$2"
  mkdir -p "$dir"
  local tries=0
  until gh release download "$1" --repo "$(jq -r --arg d "$GITHUB_REPOSITORY" '.releases // $d' check200/run.json)" --pattern "$2.tar.zst.enc*" --dir "$dir" --clobber; do
    tries=$((tries + 1)); [ "$tries" -lt 5 ] || { echo "setup: could not download $2 from $1" >&2; exit 1; }
    sleep 20
  done
  cat "$dir/$2".tar.zst.enc* | openssl enc -d -aes-256-cbc -pbkdf2 -iter 200000 -pass env:FLOUEST_KEY | zstd -dq
  rm -rf "$dir"
}

case "${1:-}" in
  open)
    : "${FLOUEST_KEY:?}" "${GH_TOKEN:?}"
    mkdir -p "$F"
    # The shard's own tree and set (check200/shard-meta.json, by the shard's position), else run.json's.
    k=${2:-}
    tree=""; checkset=""
    if [ -n "$k" ] && [ -f check200/shard-meta.json ]; then
      tree=$(jq -r --argjson k "$k" '.[$k].tree // empty' check200/shard-meta.json)
      checkset=$(jq -r --argjson k "$k" '.[$k].set // empty' check200/shard-meta.json)
    fi
    [ -n "$tree" ] || tree=$(jq -r .tree "$RUN")
    [ -n "$checkset" ] || checkset=$(jq -r '.set // "200"' "$RUN")
    echo "setup: tree $tree"
    opened "$tree" tree | tar -x -C "$F"
    opened "$(jq -r .tinytex "$RUN")" tinytex | sudo tar -x -C /
    tt=$(ls -d /Users/*/Library/TinyTeX | head -1)
    home=${tt%/Library/TinyTeX}
    echo "::add-mask::$home"
    echo "::add-mask::${home#/Users/}"
    sudo chown -R "$(id -u):$(id -g)" /Users
    echo "USER_HOME=$home" >> "$GITHUB_ENV"
    echo "MODULES_KEY=$(cat "$F/app/package-lock.json" "$F/mvp-editor-version-3/package-lock.json" "$F/Ai/Gateway/package-lock.json" | sha256sum | cut -c1-16)-node$(node --version)" >> "$GITHUB_ENV"
    # Chrome's sandbox under Ubuntu 24.04's AppArmor (unprivileged user namespaces).
    sudo sysctl -q -w kernel.apparmor_restrict_unprivileged_userns=0 || true
    echo "setup: tree $(du -sh "$F" | cut -f1), TinyTeX $(du -sh "$tt" | cut -f1)"
    if [ "$checkset" = heldout ] && [ ! -f "$F/template-automation/Heuristic/Handler_Builder/Handlers/tests/private/heldout/classes.json" ]; then
      echo "setup: run.json names the held-out set, and the tree has no tests/private/heldout/classes.json: pack the tree again after choosing it" >&2; exit 1
    fi
    echo "setup: set $checkset"
    ;;
  install)
    for d in app mvp-editor-version-3 Ai/Gateway; do
      (cd "$F/$d" && PLAYWRIGHT_SKIP_BROWSER_DOWNLOAD=1 npm ci --no-audit --no-fund --loglevel=error)
    done
    ;;
  probe)
    : "${USER_HOME:?}"
    bin="$USER_HOME/Library/TinyTeX/bin/x86_64-linux"
    echo "node $(node --version), icu $(node -p process.versions.icu)"
    env -u LANG -u LC_ALL TZ=America/Chicago node -e 'const o=Intl.DateTimeFormat().resolvedOptions();console.log("locale",Intl.Collator().resolvedOptions().locale,o.locale,o.timeZone,["b","a","B","é","e"].sort((a,b)=>a.localeCompare(b)).join(""))'
    echo "chrome $(google-chrome --version 2>/dev/null || echo none)"
    echo "cpus $(nproc), memory $(free -g | awk '/Mem:/{print $2}') GB"
    echo "system fonts: $(fc-list 2>/dev/null | wc -l) without the check's fontconfig; $( [ -f "$RUNNER_TEMP/fonts.conf" ] && FONTCONFIG_FILE="$RUNNER_TEMP/fonts.conf" fc-list 2>/dev/null | wc -l || echo '?') with it"
    work=$(mktemp -d)
    printf '\\documentclass{article}\\begin{document}x\\end{document}\n' > "$work/p.tex"
    for engine in pdflatex xelatex lualatex; do
      if (cd "$work" && HOME=$USER_HOME PATH="$bin:$PATH" "$engine" -interaction=nonstopmode -halt-on-error p.tex > /dev/null 2>&1); then
        echo "$engine: ok, $(head -1 "$work/p.log" | sed -E 's/\)? +[0-9]+ [A-Z]{3} [0-9]{4} [0-9:]+$/)/')"
      else
        echo "$engine: FAILED"; grep -m3 -E '^!|fatal|format' "$work/p.log" 2>/dev/null | sed "s#$USER_HOME#~#g" || true
      fi
    done
    rm -rf "$work"
    ;;
  *) sed -n '2,12p' "$0" >&2; exit 2 ;;
esac
