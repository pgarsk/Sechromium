#!/usr/bin/env bash
# Shared settings for the Sechromium build scripts. Source, do not execute.
# Every path can be overridden from the environment.

REPO_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
UNGOOGLED_VERSION="$(<"$REPO_DIR/UNGOOGLED_VERSION")"
UNGOOGLED_COMMIT="$(<"$REPO_DIR/UNGOOGLED_COMMIT")"
CHROMIUM_VERSION="${UNGOOGLED_VERSION%-*}"

WORK_DIR="${WORK_DIR:-$REPO_DIR/build}"
DEPOT_TOOLS_DIR="${DEPOT_TOOLS_DIR:-$WORK_DIR/depot_tools}"
UNGOOGLED_DIR="${UNGOOGLED_DIR:-$WORK_DIR/ungoogled-chromium}"
CHROMIUM_DIR="${CHROMIUM_DIR:-$WORK_DIR/chromium}"
SRC_DIR="$CHROMIUM_DIR/src"
OUT_DIR="${OUT_DIR:-$SRC_DIR/out/Release}"
DIST_DIR="${DIST_DIR:-$WORK_DIR/dist}"

export PATH="$DEPOT_TOOLS_DIR:$PATH"
# depot_tools must not update itself in the middle of a build.
export DEPOT_TOOLS_UPDATE=0
# Never upload build metrics.
export DEPOT_TOOLS_METRICS=0

log() { printf '\n==> %s\n' "$*" >&2; }
die() { printf 'error: %s\n' "$*" >&2; exit 1; }

# Prints the files that a quilt patch series creates ("--- /dev/null").
created_files() {
  local patches_dir="$1" patch
  while IFS= read -r patch; do
    [[ -z "$patch" || "$patch" == \#* ]] && continue
    awk '/^--- \/dev\/null/ { getline; sub(/^\+\+\+ b\//, ""); sub(/\t.*$/, ""); print }' \
      "$patches_dir/$patch"
  done <"$patches_dir/series"
}

# Prints a directory with ungoogled-chromium's patches whose series leaves
# out the entries in patches/ungoogled-skip.txt (not suitable for Android).
ungoogled_patches_dir() {
  local dir="$WORK_DIR/ungoogled-patches" entry skip
  rm -rf "$dir" && mkdir -p "$dir"
  for entry in "$UNGOOGLED_DIR/patches"/*; do
    [[ "$(basename "$entry")" == series ]] || ln -s "$entry" "$dir/"
  done
  skip="$(grep -v '^[[:space:]]*\(#\|$\)' "$REPO_DIR/patches/ungoogled-skip.txt" || true)"
  if [[ -z "$skip" ]]; then
    cp "$UNGOOGLED_DIR/patches/series" "$dir/series"
  else
    while IFS= read -r entry; do
      grep -qxF "$entry" "$UNGOOGLED_DIR/patches/series" ||
        die "patches/ungoogled-skip.txt: $entry is not in ungoogled-chromium's series"
    done <<<"$skip"
    grep -vxF -f <(printf '%s\n' "$skip") "$UNGOOGLED_DIR/patches/series" >"$dir/series"
  fi
  printf '%s\n' "$dir"
}

# Prints the path of an Android SDK build tool (apksigner, zipalign): from
# the Chromium checkout if present, else from $ANDROID_HOME (GitHub runners).
find_build_tool() {
  local name="$1" dir found=""
  for dir in "$SRC_DIR/third_party/android_sdk/public/build-tools" \
             "${ANDROID_HOME:-/nonexistent}/build-tools" \
             "${ANDROID_SDK_ROOT:-/nonexistent}/build-tools"; do
    [[ -d "$dir" ]] || continue
    found="$(ls -d "$dir"/*/"$name" 2>/dev/null | sort -V | tail -n1)"
    [[ -n "$found" ]] && break
  done
  [[ -x "$found" ]] || die "$name not found (Chromium checkout or ANDROID_HOME)"
  printf '%s\n' "$found"
}
