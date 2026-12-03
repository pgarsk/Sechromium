#!/usr/bin/env bash
# Builds chrome_public_apk with ungoogled-chromium's flags.gn followed by
# flags.android.gn. Extra GN args (e.g. release signing) come from
# EXTRA_GN_ARGS, one assignment per line; they are written to args.gn only.
set -euo pipefail
source "$(dirname "$0")/env.sh"

[[ -f "$SRC_DIR/.sechromium-patched" ]] || die "run scripts/apply-patches.sh first"

mkdir -p "$OUT_DIR"
# Later assignments win: flags.android.gn overrides ungoogled's flags.gn and
# EXTRA_GN_ARGS overrides both. GN rejects duplicate assignments, so only the
# last assignment of each (single-line) arg is kept.
# Comments are stripped from the flag files only, so values in
# EXTRA_GN_ARGS (e.g. a keystore password) may contain "#".
{
  { cat "$UNGOOGLED_DIR/flags.gn"; echo; cat "$REPO_DIR/flags.android.gn"; echo; } | sed 's/[[:space:]]*#.*$//'
  if [[ -n "${EXTRA_GN_ARGS:-}" ]]; then
    printf '%s\n' "$EXTRA_GN_ARGS"
  fi
} | awk -F= '
  NF >= 2 { key = $1; gsub(/[[:space:]]/, "", key); last[key] = $0; order[key] = ++n }
  END { for (k in order) print order[k] "\t" last[k] }' |
  sort -n | cut -f2- >"$OUT_DIR/args.gn"
chmod 600 "$OUT_DIR/args.gn"

log "gn gen $OUT_DIR"
(cd "$SRC_DIR" && gn gen "$OUT_DIR")

log "filter lists"
# Downloads the filter lists and converts them into the bundled ruleset
# (needs network access; the result depends on the day of the build).
"$REPO_DIR/scripts/build-filterlists.sh" "$SRC_DIR" "$OUT_DIR"

log "ninja chrome_public_apk"
(cd "$SRC_DIR" && autoninja -C "$OUT_DIR" chrome_public_apk)

apk="$OUT_DIR/apks/ChromePublic.apk"
[[ -f "$apk" ]] || die "build finished without $apk"
mkdir -p "$DIST_DIR"
version="${SECHROMIUM_VERSION:-$CHROMIUM_VERSION}"
cp "$apk" "$DIST_DIR/Sechromium-$version-arm64.apk"
log "APK: $DIST_DIR/Sechromium-$version-arm64.apk"
