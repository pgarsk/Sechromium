#!/usr/bin/env bash
# Helpers for the chained CI build on GitHub-hosted runners
# (.github/workflows/build-stage.yml). A Chromium build takes longer than
# one 6 h job, so every stage restores the build directory of the previous
# stage, builds until shortly before the time limit and saves it again.
#
#   ci-stage.sh free-disk          remove preinstalled tools we do not need
#   ci-stage.sh layout             choose disks; writes WORK_DIR, OUT_STORE,
#                                  STATE_DIR to $GITHUB_ENV
#   ci-stage.sh restore <dir>      unpack state parts from <dir> into OUT_STORE
#   ci-stage.sh mount-out          bind-mount OUT_STORE at $OUT_DIR
#   ci-stage.sh normalize          make timestamps of the fresh checkout
#                                  older than the restored build outputs
#   ci-stage.sh save               pack OUT_STORE into STATE_DIR (deletes the
#                                  checkout first to make room)
#
# Why "normalize": every stage starts from a fresh checkout, so all sources
# have new timestamps and ninja would rebuild everything. All sources get a
# fixed old timestamp instead; files whose content differs from the previous
# stage (patches changed between runs) get the current time and are rebuilt.
set -euo pipefail
source "$(dirname "$0")/env.sh"

OLD_MTIME=946684800  # 2000-01-01
FILTERS_REL=chrome/browser/resources/sechromium_adblock
FIXED_WORK=/opt/sechromium

need() { [[ -n "${!1:-}" ]] || die "$1 is not set"; }

free_disk() {
  df -h / /mnt 2>/dev/null || true
  sudo rm -rf /usr/share/dotnet /usr/local/lib/android /opt/ghc /usr/local/.ghcup \
    /opt/hostedtoolcache/CodeQL /usr/local/share/boost /usr/share/swift \
    /usr/local/share/powershell /usr/local/share/chromium /usr/local/lib/node_modules \
    /opt/microsoft /opt/google /opt/az /usr/lib/jvm /usr/share/miniconda || true
  if command -v docker >/dev/null; then sudo docker system prune -af >/dev/null 2>&1 || true; fi
  sudo apt-get clean || true
  df -h / /mnt 2>/dev/null || true
}

avail_kb() { df -Pk "$1" | awk 'NR == 2 { print $4 }'; }

layout() {
  need GITHUB_ENV
  local home_dir="$HOME" mnt_dir=/mnt big small
  if [[ -d /mnt ]] && sudo mkdir -p /mnt/sechromium && sudo chown "$(id -u):$(id -g)" /mnt/sechromium; then
    if (( $(avail_kb /mnt) > $(avail_kb "$home_dir") )); then
      big=/mnt/sechromium small="$home_dir/sechromium"
    else
      big="$home_dir/sechromium" small=/mnt/sechromium
    fi
  else
    big="$home_dir/sechromium" small="$home_dir/sechromium"
  fi
  mkdir -p "$big" "$small/out" "$small/state"
  log "checkout on $big ($(( $(avail_kb "$big") / 1048576 )) GB free), build dir on $small ($(( $(avail_kb "$small") / 1048576 )) GB free)"
  # The checkout always appears at the same path, whichever disk holds it,
  # so build commands of every stage are identical (ninja would otherwise
  # rebuild steps whose command line contains an absolute path).
  sudo mkdir -p "$FIXED_WORK"
  mountpoint -q "$FIXED_WORK" || sudo mount --bind "$big" "$FIXED_WORK"
  {
    echo "WORK_DIR=$FIXED_WORK/work"
    echo "OUT_STORE=$small/out"
    echo "STATE_DIR=$small/state"
  } >>"$GITHUB_ENV"
}

restore() {
  need OUT_STORE
  local dir="$1"
  shopt -s nullglob
  local parts=("$dir"/state.tar.zst.part-*)
  (( ${#parts[@]} )) || die "no state parts in $dir"
  log "restoring build directory (${#parts[@]} parts)"
  cat "${parts[@]}" | zstd -d -T0 | tar -C "$OUT_STORE" -xf -
  rm -f "${parts[@]}"
  df -h "$OUT_STORE"
}

mount_out() {
  need OUT_STORE; need OUT_DIR
  mkdir -p "$OUT_DIR"
  if [[ "$(stat -c %d "$OUT_STORE")" == "$(stat -c %d "$(dirname "$OUT_DIR")")" ]] &&
     [[ "$(cd "$OUT_STORE" && pwd -P)" == "$(cd "$OUT_DIR" && pwd -P)" ]]; then
    return
  fi
  # A bind mount, not a symlink: ninja and the build use paths like
  # ../../foo.cc relative to the build dir, which must resolve inside src.
  sudo mount --bind "$OUT_STORE" "$OUT_DIR"
}

# Prints "sha256  path" for every file a patch creates or modifies.
patched_manifest() {
  { created_files "$UNGOOGLED_DIR/patches"; created_files "$REPO_DIR/patches"
    for dir in "$UNGOOGLED_DIR/patches" "$REPO_DIR/patches"; do
      grep -v '^#' "$dir/series" | sed '/^[[:space:]]*$/d' | while IFS= read -r p; do
        sed -n 's#^+++ b/\([^[:space:]]*\).*#\1#p' "$dir/$p"
      done
    done; } | sort -u | while IFS= read -r f; do
      if [[ -f "$SRC_DIR/$f" ]]; then
        printf '%s  %s\n' "$(sha256sum <"$SRC_DIR/$f" | cut -d' ' -f1)" "$f"
      fi
    done
}

normalize() {
  need OUT_STORE
  log "normalizing source timestamps"
  find "$SRC_DIR" -xdev \( -path "$SRC_DIR/out" -o -name .git \) -prune -o -print0 |
    xargs -0 -r touch -h -d "@$OLD_MTIME"

  local new="$OUT_STORE/.sechromium-manifest.new" old="$OUT_STORE/.sechromium-manifest"
  patched_manifest >"$new"
  if [[ -f "$old" ]]; then
    # Files whose content changed since the previous stage (or that are no
    # longer patched) must be rebuilt: give them the current time.
    local changed
    changed="$(cat "$old" "$new" | sort | uniq -u | sed 's/^[0-9a-f]*  //' | sort -u)"
    if [[ -n "$changed" ]]; then
      log "$(wc -l <<<"$changed") patched file(s) changed since the previous stage"
      while IFS= read -r f; do
        [[ -e "$SRC_DIR/$f" ]] && touch "$SRC_DIR/$f"
      done <<<"$changed"
    fi
  fi
  mv "$new" "$old"

  # Reuse the filter lists of the first stage (same ruleset in every stage).
  # A saved ruleset without license notices (README.chromium) is not reused:
  # build.sh then regenerates it.
  if [[ -s "$OUT_STORE/.sechromium-filters/unindexed_ruleset.pb" &&
        -f "$OUT_STORE/.sechromium-filters/README.chromium" ]]; then
    mkdir -p "$SRC_DIR/$FILTERS_REL"
    cp -p "$OUT_STORE/.sechromium-filters/"* "$SRC_DIR/$FILTERS_REL/"
    echo "SKIP_FILTERLISTS=1" >>"${GITHUB_ENV:-/dev/null}"
  fi
}

save() {
  need OUT_STORE; need STATE_DIR
  if [[ -s "$SRC_DIR/$FILTERS_REL/unindexed_ruleset.pb" ]]; then
    mkdir -p "$OUT_STORE/.sechromium-filters"
    cp -p "$SRC_DIR/$FILTERS_REL/"* "$OUT_STORE/.sechromium-filters/"
  fi
  # Free the checkout disk first; the out dir must be unmounted before.
  if [[ -n "${OUT_DIR:-}" ]] && mountpoint -q "$OUT_DIR"; then sudo umount "$OUT_DIR"; fi
  rm -rf "$CHROMIUM_DIR"
  rm -f "$STATE_DIR"/state.tar.zst.part-*
  log "packing build directory ($(du -sh "$OUT_STORE" | cut -f1))"
  tar -C "$OUT_STORE" -cf - . | zstd -T0 -3 -q | split -b 3G - "$STATE_DIR/state.tar.zst.part-"
  ls -lh "$STATE_DIR"
}

cmd="${1:-}"; shift || true
case "$cmd" in
  free-disk) free_disk ;;
  layout) layout ;;
  restore) restore "$@" ;;
  mount-out) mount_out ;;
  normalize) normalize ;;
  save) save ;;
  *) die "usage: ci-stage.sh free-disk|layout|restore <dir>|mount-out|normalize|save" ;;
esac
