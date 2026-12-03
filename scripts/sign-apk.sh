#!/usr/bin/env bash
# Re-signs a (debug-signed) APK with the release key. Replaces all existing
# signatures; the APK has minSdk >= 24, so only v2/v3 signatures are written
# and the zip entries (and their 16 KB alignment) stay untouched.
#
#   sign-apk.sh <in.apk> <out.apk>
# Environment: KEYSTORE (path), KEYSTORE_PASSWORD, KEY_ALIAS,
#              KEY_PASSWORD (optional, defaults to KEYSTORE_PASSWORD),
#              APKSIGNER / ZIPALIGN (optional, else newest Android SDK build-tools)
set -euo pipefail
source "$(dirname "$0")/env.sh"

in="${1:?usage: sign-apk.sh <in.apk> <out.apk>}"
out="${2:?usage: sign-apk.sh <in.apk> <out.apk>}"
for v in KEYSTORE KEYSTORE_PASSWORD KEY_ALIAS; do [[ -n "${!v:-}" ]] || die "$v is not set"; done
export KEYSTORE_PASSWORD
export KEY_PASSWORD="${KEY_PASSWORD:-$KEYSTORE_PASSWORD}"

apksigner="${APKSIGNER:-$(find_build_tool apksigner)}"
zipalign="${ZIPALIGN:-$(find_build_tool zipalign)}"

"$apksigner" sign --ks "$KEYSTORE" --ks-key-alias "$KEY_ALIAS" \
  --ks-pass env:KEYSTORE_PASSWORD --key-pass env:KEY_PASSWORD \
  --out "$out" "$in"
rm -f "$out.idsig"
# Uncompressed native libraries must stay 16 KB aligned (Android 15+ devices
# with 16 KB pages).
"$zipalign" -c -P 16 4 "$out" || die "$out is not 16 KB aligned after signing"
log "signed: $out"
