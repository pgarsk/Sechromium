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
# SKIP_FILTERLISTS=1 keeps rulesets that are already in place (the CI build
# stages restore the ones from the first stage, so all stages and resumed
# builds use the same lists). A ruleset without README.chromium comes from an
# older version of build-filterlists.sh that wrote no license notices; it is
# regenerated.
filters_dir="$SRC_DIR/chrome/browser/resources/sechromium_adblock"
if [[ "${SKIP_FILTERLISTS:-0}" == 1 && -s "$filters_dir/unindexed_ruleset.pb" &&
      -f "$filters_dir/README.chromium" ]]; then
  log "keeping the existing filter list ruleset ($(<"$filters_dir/ruleset_version.txt"))"
else
  "$REPO_DIR/scripts/build-filterlists.sh" "$SRC_DIR" "$OUT_DIR"
fi

log "ninja chrome_public_apk"
# Chromium's bundled ninja, called directly so that a time limit
# (NINJA_DEADLINE, a Unix time, used by the CI build stages) interrupts ninja
# itself; it then keeps everything built so far. Exit code 3 = time limit.
# NINJA_KEEP_GOING: number of failed commands before ninja stops (0: never).
ninja=("$SRC_DIR/third_party/ninja/ninja" -C "$OUT_DIR" -j "${NINJA_JOBS:-$(nproc)}"
       -k "${NINJA_KEEP_GOING:-1}" chrome_public_apk)
if [[ -n "${NINJA_DEADLINE:-}" ]]; then
  remaining=$(( NINJA_DEADLINE - $(date +%s) ))
  if (( remaining < 900 )); then
    log "less than 15 minutes left before the deadline; not starting ninja"
    exit 3
  fi
  # A watchdog stops ninja at the deadline with SIGTERM (ninja then stops its
  # running commands and removes their partial outputs), and kills it if it
  # has not exited 5 minutes later. Whatever ninja's exit status then is, the
  # flag file marks the run as stopped by the time limit. The watchdog's
  # output is discarded so that it never holds the pipe of a caller's tee.
  deadline_flag="$(mktemp)"
  rm -f "$deadline_flag"
  "${ninja[@]}" &
  ninja_pid=$!
  (
    sleep "$remaining"
    touch "$deadline_flag"
    kill -TERM "$ninja_pid"
    sleep 300
    kill -KILL "$ninja_pid"
  ) >/dev/null 2>&1 &
  watchdog_pid=$!
  status=0
  wait "$ninja_pid" || status=$?
  kill "$watchdog_pid" 2>/dev/null || true
  if [[ -e "$deadline_flag" ]]; then
    rm -f "$deadline_flag"
    log "time limit reached (ninja exit $status); the build continues in the next stage"
    exit 3
  fi
  [[ "$status" == 0 ]] || exit "$status"
else
  "${ninja[@]}"
fi

apk="$OUT_DIR/apks/ChromePublic.apk"
[[ -f "$apk" ]] || die "build finished without $apk"
mkdir -p "$DIST_DIR"
version="${SECHROMIUM_VERSION:-$CHROMIUM_VERSION}"
cp "$apk" "$DIST_DIR/Sechromium-$version-arm64.apk"
log "APK: $DIST_DIR/Sechromium-$version-arm64.apk"
# The unmodified filter lists compiled into this APK, with their notices
# (written by build-filterlists.sh; absent for an empty placeholder ruleset).
sources="$DIST_DIR/Sechromium-$version-filterlists-source.tar.xz"
if [[ -s "$filters_dir/unindexed_ruleset.pb" ]]; then
  [[ -f "$filters_dir/filterlists-source.tar.xz" ]] ||
    die "$filters_dir/filterlists-source.tar.xz missing; run scripts/build-filterlists.sh"
  cp "$filters_dir/filterlists-source.tar.xz" "$sources"
  log "filter list sources: $sources"
else
  rm -f "$sources"
fi
