#!/usr/bin/env bash
# Verifies the APK signature. Fails for the public Chromium debug key and,
# if EXPECTED_CERT_SHA256 is set, for any other certificate than that one.
set -euo pipefail
source "$(dirname "$0")/env.sh"

apk="${1:?usage: verify-apk.sh <apk>}"
apksigner="$(ls -d "$SRC_DIR"/third_party/android_sdk/public/build-tools/*/apksigner 2>/dev/null | sort -V | tail -n1)"
[[ -x "$apksigner" ]] || die "apksigner not found in the Android SDK of $SRC_DIR"

certs="$("$apksigner" verify --verbose --print-certs "$apk")"
printf '%s\n' "$certs" | grep -E '^(Verified using|Signer #1 certificate (DN|SHA-256))'

dn="$(printf '%s\n' "$certs" | sed -n 's/^Signer #1 certificate DN: //p')"
sha256="$(printf '%s\n' "$certs" | sed -n 's/^Signer #1 certificate SHA-256 digest: //p')"
if [[ "$dn" == *"Android Debug"* && "${ALLOW_DEBUG_SIGNING:-0}" != 1 ]]; then
  die "APK is signed with the public debug key"
fi
if [[ -n "${EXPECTED_CERT_SHA256:-}" ]]; then
  want="$(tr -d ':[:space:]' <<<"$EXPECTED_CERT_SHA256" | tr 'A-F' 'a-f')"
  [[ "$sha256" == "$want" ]] || die "signing certificate $sha256 is not the expected $want"
fi
