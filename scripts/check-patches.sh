#!/usr/bin/env bash
# Checks that ungoogled-chromium's and Sechromium's patches apply, in order,
# to the official Chromium release tarball. Only the files the patches touch
# are extracted, so this runs on a small CI runner (~1.6 GB download).
set -euo pipefail
source "$(dirname "$0")/env.sh"

CHECK_DIR="${CHECK_DIR:-$WORK_DIR/patch-check}"
base_url="https://commondatastorage.googleapis.com/chromium-browser-official"
name="chromium-$CHROMIUM_VERSION-lite.tar.xz"
tarball="$CHECK_DIR/$name"
mkdir -p "$CHECK_DIR"

log "ungoogled-chromium $UNGOOGLED_VERSION"
if [[ ! -d "$UNGOOGLED_DIR/.git" ]]; then
  git clone --quiet https://github.com/ungoogled-software/ungoogled-chromium.git "$UNGOOGLED_DIR"
fi
git -C "$UNGOOGLED_DIR" fetch --quiet --tags origin
git -C "$UNGOOGLED_DIR" checkout --quiet --force "$UNGOOGLED_COMMIT"

log "$name"
if [[ ! -f "$tarball" ]]; then
  curl -fL --retry 3 -o "$tarball.part" "$base_url/$name"
  mv "$tarball.part" "$tarball"
fi
expected="$(curl -fsSL --retry 3 "$base_url/$name.hashes" | awk '$1 == "sha256" { print $2 }')"
[[ -n "$expected" ]] || die "no sha256 in $name.hashes"
echo "$expected  $tarball" | sha256sum -c --quiet || die "checksum mismatch for $name"

# Files the patches modify or delete. Files that an earlier patch creates
# (and a later one modifies) are not in the tarball.
list="$CHECK_DIR/files.txt"
{ created_files "$UNGOOGLED_DIR/patches"; created_files "$REPO_DIR/patches"; } |
  sort -u >"$CHECK_DIR/created.txt"
for dir in "$UNGOOGLED_DIR/patches" "$REPO_DIR/patches"; do
  grep -v '^#' "$dir/series" | sed '/^[[:space:]]*$/d' | while IFS= read -r p; do
    sed -n 's#^--- a/\([^[:space:]]*\).*#\1#p' "$dir/$p"
  done
done | sort -u | comm -23 - "$CHECK_DIR/created.txt" |
  sed "s#^#chromium-$CHROMIUM_VERSION/#" >"$list"

tree="$CHECK_DIR/tree"
rm -rf "$tree"
mkdir -p "$tree"
log "extracting $(wc -l <"$list") files"
tar -xJf "$tarball" -C "$tree" --strip-components=1 -T "$list"

log "ungoogled-chromium patches"
python3 "$UNGOOGLED_DIR/utils/patches.py" apply "$tree" "$UNGOOGLED_DIR/patches"
log "Sechromium patches"
python3 "$UNGOOGLED_DIR/utils/patches.py" apply "$tree" "$REPO_DIR/patches"
log "all patches apply"
