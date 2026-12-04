#!/usr/bin/env bash
# Applies ungoogled-chromium's patches, then Sechromium's patches, then
# ungoogled-chromium's domain substitution to the checkout from
# fetch-source.sh. Binary pruning is skipped: an Android build needs the
# prebuilt SDK, NDK and build tools that pruning would delete.
set -euo pipefail
source "$(dirname "$0")/env.sh"

[[ -d "$SRC_DIR" ]] || die "no checkout at $SRC_DIR; run scripts/fetch-source.sh first"
[[ ! -f "$SRC_DIR/.sechromium-patched" ]] ||
  die "$SRC_DIR is already patched; run scripts/fetch-source.sh to reset it"

log "ungoogled-chromium patches"
ungoogled_patches="$(ungoogled_patches_dir)"
python3 "$UNGOOGLED_DIR/utils/patches.py" apply "$SRC_DIR" "$ungoogled_patches"

log "Sechromium patches"
python3 "$UNGOOGLED_DIR/utils/patches.py" apply "$SRC_DIR" "$REPO_DIR/patches"

if [[ "${SKIP_DOMAIN_SUBSTITUTION:-0}" != 1 ]]; then
  log "domain substitution"
  rm -f "$WORK_DIR/domsubcache.tar.gz"
  python3 "$UNGOOGLED_DIR/utils/domain_substitution.py" apply \
    -r "$UNGOOGLED_DIR/domain_regex.list" \
    -f "$UNGOOGLED_DIR/domain_substitution.list" \
    -c "$WORK_DIR/domsubcache.tar.gz" \
    "$SRC_DIR"
fi

touch "$SRC_DIR/.sechromium-patched"
