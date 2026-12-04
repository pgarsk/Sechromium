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

ungoogled_patches="$(ungoogled_patches_dir)"

# Files the patches modify or delete. Files that an earlier patch creates
# (and a later one modifies) are not in the tarball.
list="$CHECK_DIR/files.txt"
{ created_files "$ungoogled_patches"; created_files "$REPO_DIR/patches"; } |
  sort -u >"$CHECK_DIR/created.txt"
for dir in "$ungoogled_patches" "$REPO_DIR/patches"; do
  grep -v '^#' "$dir/series" | sed '/^[[:space:]]*$/d' | while IFS= read -r p; do
    sed -n 's#^--- a/\([^[:space:]]*\).*#\1#p' "$dir/$p"
  done
done | sort -u | comm -23 - "$CHECK_DIR/created.txt" |
  sed "s#^#chromium-$CHROMIUM_VERSION/#" >"$list"

tree="$CHECK_DIR/tree"
rm -rf "$tree"
mkdir -p "$tree"
log "extracting $(wc -l <"$list") files"
# The lite tarball lacks some Android-only files; tar reports them as
# missing and they are fetched from Chromium's git at the same tag below.
tar -xJf "$tarball" -C "$tree" --strip-components=1 -T "$list" 2>"$CHECK_DIR/tar.err" ||
  ! grep -v 'Not found in archive\|Exiting with failure status' "$CHECK_DIR/tar.err" >&2 ||
  die "tar failed"
sed "s#^chromium-$CHROMIUM_VERSION/##" "$list" | while IFS= read -r f; do
  [[ -e "$tree/$f" ]] && continue
  echo "fetching $f (not in the tarball)" >&2
  mkdir -p "$tree/$(dirname "$f")"
  curl -fsSL --retry 3 \
    "https://chromium.googlesource.com/chromium/src/+/refs/tags/$CHROMIUM_VERSION/$f?format=TEXT" |
    base64 -d >"$tree/$f" || die "cannot fetch $f"
done

log "ungoogled-chromium patches"
python3 "$UNGOOGLED_DIR/utils/patches.py" apply "$tree" "$ungoogled_patches"
log "Sechromium patches"
python3 "$UNGOOGLED_DIR/utils/patches.py" apply "$tree" "$REPO_DIR/patches"
log "all patches apply"
