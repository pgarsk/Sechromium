#!/usr/bin/env bash
# Fetches depot_tools, the pinned ungoogled-chromium release and a Chromium
# checkout for Android at the matching tag. Re-running it resets an existing
# checkout to the pristine tag (patches, domain substitution and new files are
# undone; out/ is kept for incremental builds).
#
# Disk: ~110 GB for the checkout, ~120 GB more for an official arm64 build.
set -euo pipefail
source "$(dirname "$0")/env.sh"

mkdir -p "$WORK_DIR"

log "depot_tools"
if [[ ! -d "$DEPOT_TOOLS_DIR/.git" ]]; then
  git clone --depth 1 https://chromium.googlesource.com/chromium/tools/depot_tools.git \
    "$DEPOT_TOOLS_DIR"
fi
# depot_tools bootstraps its own Python/CIPD on the first run.
(cd "$DEPOT_TOOLS_DIR" && DEPOT_TOOLS_UPDATE=1 ./update_depot_tools)

log "ungoogled-chromium $UNGOOGLED_VERSION"
if [[ ! -d "$UNGOOGLED_DIR/.git" ]]; then
  git clone --quiet https://github.com/ungoogled-software/ungoogled-chromium.git "$UNGOOGLED_DIR"
fi
git -C "$UNGOOGLED_DIR" fetch --quiet --tags origin
git -C "$UNGOOGLED_DIR" checkout --quiet --force "$UNGOOGLED_COMMIT"
# Tags can move; the commit is the pin.
[[ "$(git -C "$UNGOOGLED_DIR" rev-parse "refs/tags/$UNGOOGLED_VERSION^{commit}")" == "$UNGOOGLED_COMMIT" ]] ||
  die "tag $UNGOOGLED_VERSION does not point to the pinned commit $UNGOOGLED_COMMIT"
[[ "$(<"$UNGOOGLED_DIR/chromium_version.txt")" == "$CHROMIUM_VERSION" ]] ||
  die "ungoogled-chromium $UNGOOGLED_VERSION is not for Chromium $CHROMIUM_VERSION"

log "Chromium $CHROMIUM_VERSION (target_os android)"
mkdir -p "$CHROMIUM_DIR"
cat >"$CHROMIUM_DIR/.gclient" <<GCLIENT
solutions = [{
  "name": "src",
  "url": "https://chromium.googlesource.com/chromium/src.git",
  "managed": False,
  "custom_deps": {},
  "custom_vars": {
    "checkout_nacl": False,
    "checkout_pgo_profiles": False,
  },
}]
target_os = ["android"]
GCLIENT

# Files created by earlier patch runs are untracked; remove them so the
# patches apply again (gclient --reset only resets tracked files). This also
# covers a patch run that failed partway and left no marker.
if [[ -d "$SRC_DIR" ]]; then
  log "removing files created by earlier patch runs"
  { created_files "$UNGOOGLED_DIR/patches"; created_files "$REPO_DIR/patches"; } |
    while IFS= read -r f; do rm -f -- "$SRC_DIR/$f"; done
  rm -f "$SRC_DIR/.sechromium-patched" "$WORK_DIR/domsubcache.tar.gz"
fi

(cd "$CHROMIUM_DIR" &&
  gclient sync --revision "src@refs/tags/$CHROMIUM_VERSION" \
    --nohooks --no-history --reset --force -D --jobs "${GCLIENT_JOBS:-8}")

if [[ "${INSTALL_BUILD_DEPS:-0}" == 1 ]]; then
  log "system build dependencies (needs root)"
  sudo "$SRC_DIR/build/install-build-deps.sh" --android --no-prompt
fi

log "gclient runhooks"
(cd "$CHROMIUM_DIR" && gclient runhooks --jobs "${GCLIENT_JOBS:-8}")
