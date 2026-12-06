#!/usr/bin/env bash
# Sechromium: builds the ruleset of the built-in ad blocker.
#
# Downloads the filter lists named in filters/lists.txt, reduces them to the
# network rules that Chromium's subresource filter can enforce, converts them
# with the in-tree ruleset_converter into the "unindexed ruleset" format and
# writes the result into the Chromium source tree, where the patch
# patches/sechromium/adblock/02-bundled-ruleset.patch compiles it into
# resources.pak:
#
#   $SRC_DIR/chrome/browser/resources/sechromium_adblock/unindexed_ruleset.pb
#       IDR_SECHROMIUM_ADBLOCK_RULESET (brotli-compressed by grit)
#   $SRC_DIR/chrome/browser/resources/sechromium_adblock/ruleset_version.txt
#       IDR_SECHROMIUM_ADBLOCK_RULESET_VERSION, e.g. "20261203-0123456789ab"
#       (browser re-indexes the ruleset only when this changes)
#   $SRC_DIR/chrome/browser/resources/sechromium_adblock/SOURCES.txt
#       list URLs and checksums (not compiled in; included in the source
#       archive below)
#   $SRC_DIR/chrome/browser/resources/sechromium_adblock/README.chromium
#   $SRC_DIR/chrome/browser/resources/sechromium_adblock/NOTICE.*.txt
#   $SRC_DIR/chrome/browser/resources/sechromium_adblock/LICENSE.*.txt
#       authors, licenses and modification notice of each list, read by
#       tools/licenses/licenses.py for chrome://credits
#       (patches/sechromium/adblock/05-filter-list-credits.patch); the
#       license texts are copied from filters/licenses/
#   $SRC_DIR/chrome/browser/resources/sechromium_adblock/filterlists-source.tar.xz
#       the unmodified lists, this script, the preprocessor, the converted
#       filter list and the notices (not compiled in; scripts/build.sh
#       publishes it next to the APK)
#
# A list URL without a known license notice (see classify_list_url) makes the
# script fail before anything is downloaded.
#
# Usage:
#   scripts/build-filterlists.sh [options] [SRC_DIR [OUT_DIR]]
#
#   SRC_DIR  Chromium src/ directory, already patched with the Sechromium
#            adblock patches (env: SRC_DIR).
#   OUT_DIR  GN out dir (env: OUT_DIR), e.g. "$SRC_DIR/out/Default". It must
#            have been generated with "gn gen". The host converter is built
#            there with
#              autoninja -C "$OUT_DIR" \
#                  components/subresource_filter/tools:ruleset_converter_host
#            and used from "$OUT_DIR/clang_x64/ruleset_converter" (Android or
#            other cross-compiling out dir on an x86-64 Linux build machine)
#            or "$OUT_DIR/ruleset_converter" (host out dir). Not needed with
#            --converter or --empty.
#
# Options:
#   --lists FILE      list of filter list URLs (env: LISTS_FILE; default:
#                     filters/lists.txt next to this script's directory)
#   --converter PATH  use an existing ruleset_converter binary instead of
#                     building it (env: RULESET_CONVERTER)
#   --empty           write an empty placeholder ruleset (no download, no
#                     converter). The browser then builds and runs without ad
#                     blocking rules. Useful for compile-only CI jobs.
#   --keep-work       keep the temporary work directory (for debugging)
#   -h, --help        show this help
#
# Environment:
#   NINJA                ninja command used to build the converter (default:
#                        autoninja if available, else ninja)
#   SECHROMIUM_MIN_RULES fail if fewer rules than this survive (default 10000)
#   SECHROMIUM_SOURCE_URL where the filter list source archive is published,
#                        named in the notices (default:
#                        https://github.com/pgarsk/Sechromium/releases)
#   SOURCE_DATE_EPOCH    if set, used for the date part of the version and for
#                        the file times in the source archive
#   TMPDIR               where the temporary work directory is created
#
# Requirements: bash, curl, python3 (>= 3.8), sha256sum, coreutils, GNU tar,
# xz.

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_DIR="$(cd "$SCRIPT_DIR/.." && pwd)"

die() {
  echo "build-filterlists: error: $*" >&2
  exit 1
}

log() {
  echo "build-filterlists: $*" >&2
}

usage() {
  sed -n '2,/^set -euo pipefail$/p' "${BASH_SOURCE[0]}" | sed -e '$d' -e 's/^# \{0,1\}//'
}

# Replaces file $1 with stdin only if the content differs, so that ninja does
# not rebuild chrome://credits or resources.pak for an unchanged file.
write_if_changed() {
  local dest="$1"
  cat >"$dest.tmp"
  if cmp -s "$dest.tmp" "$dest"; then
    rm -f "$dest.tmp"
  else
    mv -f "$dest.tmp" "$dest"
  fi
}

# Prints the license family of filter list URL $1: easylist, uassets or pgl.
# write_license_notices() has a notice for each family; a list from any other
# source cannot be bundled until a notice for it is added there.
classify_list_url() {
  case "$1" in
    https://easylist.to/easylist/*)
      echo easylist ;;
    https://ublockorigin.github.io/uAssets/* | \
      https://raw.githubusercontent.com/uBlockOrigin/uAssets/*)
      echo uassets ;;
    https://pgl.yoyo.org/adservers/*)
      echo pgl ;;
    *)
      die "no license notice known for $1; add one to classify_list_url() and write_license_notices()" ;;
  esac
}

# Writes README.chromium, the NOTICE.*.txt files and the LICENSE.*.txt files
# it names into $DEST_DIR, for the lists given as arguments 2..n. Files of
# list families that are not used are removed. tools/licenses/licenses.py
# shows every README.chromium entry with "Shipped: yes" in chrome://credits,
# with the contents of its license files as the license text.
# $1: ruleset version (YYYYMMDD-<hash>), or "" for the empty placeholder.
write_license_notices() {
  local version="$1"
  shift
  local divider="-------------------- DEPENDENCY DIVIDER --------------------"

  if [[ -z "$version" ]]; then
    rm -f "$DEST_DIR"/NOTICE.*.txt "$DEST_DIR"/LICENSE.*.txt
    # Present for the GN input of //components/resources:about_credits;
    # "Shipped: no" keeps it out of chrome://credits.
    printf '%s\n' \
      "Name: Sechromium ad blocker filter lists" \
      "URL: https://github.com/pgarsk/Sechromium" \
      "Version: none (empty placeholder ruleset)" \
      "License: N/A" \
      "Shipped: no" |
      write_if_changed "$DEST_DIR/README.chromium"
    return
  fi

  local url family easylist_urls=() uassets_urls=() pgl_urls=()
  for url in "$@"; do
    family="$(classify_list_url "$url")"
    case "$family" in
      easylist) easylist_urls+=("$url") ;;
      uassets) uassets_urls+=("$url") ;;
      pgl) pgl_urls+=("$url") ;;
    esac
  done

  local mod_date="${version:0:4}-${version:4:2}-${version:6:2}"
  local modified="Modified by Sechromium on $mod_date (ruleset version $version):
scripts/build-filterlists.sh converted these lists into the Chromium
subresource filter ruleset that is compiled into this browser. Only network
rules that the subresource filter can enforce were kept; cosmetic,
scriptlet, redirect and other unsupported rules were removed and the
remaining rules were normalized."
  local source_note="Source: the unmodified lists used for this ruleset, the conversion
script and the converted filter list are published with each Sechromium
release at
  $SOURCE_URL
(file Sechromium-<version>-filterlists-source.tar.xz). Current versions of
the lists are available from the URLs above."
  local entries=() need_gpl=0 need_cc=0 entry

  if [[ ${#easylist_urls[@]} -gt 0 ]]; then
    need_gpl=1
    need_cc=1
    {
      echo "EasyList filter lists"
      echo "Authors: The EasyList authors (https://easylist.to/)"
      echo
      echo "Dual licensed under the GNU General Public License version 3 or (at"
      echo "your option) any later version, and the Creative Commons"
      echo "Attribution-ShareAlike 3.0 Unported license or (at your option) any"
      echo "later version (https://easylist.to/pages/licence.html). Both license"
      echo "texts follow this notice."
      echo
      echo "Lists used:"
      printf '  %s\n' "${easylist_urls[@]}"
      echo
      echo "$modified"
      echo "This modified version is provided under the same licenses."
      echo
      echo "$source_note"
    } | write_if_changed "$DEST_DIR/NOTICE.easylist.txt"
    printf -v entry '%s\n' \
      "Name: EasyList filter lists" \
      "URL: https://easylist.to/" \
      "Version: $version" \
      "License: GPL-3.0-or-later, CC-BY-SA-3.0" \
      "License File: NOTICE.easylist.txt, LICENSE.GPL-3.0.txt, LICENSE.CC-BY-SA-3.0.txt" \
      "Shipped: yes"
    entries+=("$entry")
  else
    rm -f "$DEST_DIR/NOTICE.easylist.txt"
  fi

  if [[ ${#uassets_urls[@]} -gt 0 ]]; then
    need_gpl=1
    {
      echo "uBlock Origin filter lists (uAssets)"
      echo "Authors: The uBlock Origin uAssets contributors"
      echo "(https://github.com/uBlockOrigin/uAssets)"
      echo
      echo "Licensed under the GNU General Public License version 3"
      echo "(https://github.com/uBlockOrigin/uAssets/blob/master/LICENSE). The"
      echo "license text follows this notice."
      echo
      echo "Lists used:"
      printf '  %s\n' "${uassets_urls[@]}"
      echo
      echo "$modified"
      echo "This modified version is provided under the same license."
      echo
      echo "$source_note"
    } | write_if_changed "$DEST_DIR/NOTICE.uassets.txt"
    printf -v entry '%s\n' \
      "Name: uBlock Origin filter lists (uAssets)" \
      "URL: https://github.com/uBlockOrigin/uAssets" \
      "Version: $version" \
      "License: GPL-3.0" \
      "License File: NOTICE.uassets.txt, LICENSE.GPL-3.0.txt" \
      "Shipped: yes"
    entries+=("$entry")
  else
    rm -f "$DEST_DIR/NOTICE.uassets.txt"
  fi

  if [[ ${#pgl_urls[@]} -gt 0 ]]; then
    {
      echo "Peter Lowe's Ad and tracking server list"
      echo "Author: Peter Lowe (https://pgl.yoyo.org/adservers/)"
      echo
      echo "No license text is published for this list. It is included with"
      echo "attribution to its author; see https://pgl.yoyo.org/adservers/ for"
      echo "the author's terms."
      echo
      echo "Lists used:"
      printf '  %s\n' "${pgl_urls[@]}"
      echo
      echo "$modified"
      echo
      echo "$source_note"
    } | write_if_changed "$DEST_DIR/NOTICE.pgl.txt"
    printf -v entry '%s\n' \
      "Name: Peter Lowe's Ad and tracking server list" \
      "URL: https://pgl.yoyo.org/adservers/" \
      "Version: $version" \
      "License: Unknown (no license text published)" \
      "License File: NOTICE.pgl.txt" \
      "Shipped: yes"
    entries+=("$entry")
  else
    rm -f "$DEST_DIR/NOTICE.pgl.txt"
  fi

  if [[ "$need_gpl" -eq 1 ]]; then
    write_if_changed "$DEST_DIR/LICENSE.GPL-3.0.txt" <"$LICENSES_DIR/GPL-3.0.txt"
  else
    rm -f "$DEST_DIR/LICENSE.GPL-3.0.txt"
  fi
  if [[ "$need_cc" -eq 1 ]]; then
    write_if_changed "$DEST_DIR/LICENSE.CC-BY-SA-3.0.txt" <"$LICENSES_DIR/CC-BY-SA-3.0.txt"
  else
    rm -f "$DEST_DIR/LICENSE.CC-BY-SA-3.0.txt"
  fi

  local i
  {
    for i in "${!entries[@]}"; do
      [[ "$i" -eq 0 ]] || echo "$divider"
      printf '%s' "${entries[$i]}"
    done
  } | write_if_changed "$DEST_DIR/README.chromium"
}

LISTS_FILE="${LISTS_FILE:-$REPO_DIR/filters/lists.txt}"
CONVERTER="${RULESET_CONVERTER:-}"
EMPTY=0
KEEP_WORK=0
MIN_RULES="${SECHROMIUM_MIN_RULES:-10000}"
POSITIONAL=()

while [[ $# -gt 0 ]]; do
  case "$1" in
    --lists)
      [[ $# -ge 2 ]] || die "--lists needs an argument"
      LISTS_FILE="$2"
      shift 2
      ;;
    --lists=*)
      LISTS_FILE="${1#*=}"
      shift
      ;;
    --converter)
      [[ $# -ge 2 ]] || die "--converter needs an argument"
      CONVERTER="$2"
      shift 2
      ;;
    --converter=*)
      CONVERTER="${1#*=}"
      shift
      ;;
    --empty)
      EMPTY=1
      shift
      ;;
    --keep-work)
      KEEP_WORK=1
      shift
      ;;
    -h | --help)
      usage
      exit 0
      ;;
    --)
      shift
      POSITIONAL+=("$@")
      break
      ;;
    -*)
      die "unknown option: $1 (see --help)"
      ;;
    *)
      POSITIONAL+=("$1")
      shift
      ;;
  esac
done

[[ ${#POSITIONAL[@]} -le 2 ]] || die "too many arguments (see --help)"
if [[ ${#POSITIONAL[@]} -ge 1 ]]; then SRC_DIR="${POSITIONAL[0]}"; fi
if [[ ${#POSITIONAL[@]} -ge 2 ]]; then OUT_DIR="${POSITIONAL[1]}"; fi
SRC_DIR="${SRC_DIR:-}"
OUT_DIR="${OUT_DIR:-}"

[[ -n "$SRC_DIR" ]] || die "SRC_DIR not given (argument or environment)"
[[ -d "$SRC_DIR" ]] || die "SRC_DIR does not exist: $SRC_DIR"
SRC_DIR="$(cd "$SRC_DIR" && pwd)"
[[ -f "$SRC_DIR/chrome/browser/browser_resources.grd" ]] ||
  die "not a Chromium src directory: $SRC_DIR"
grep -q 'IDR_SECHROMIUM_ADBLOCK_RULESET' "$SRC_DIR/chrome/browser/browser_resources.grd" ||
  die "patches/sechromium/adblock/02-bundled-ruleset.patch is not applied to $SRC_DIR"
[[ "$MIN_RULES" =~ ^[0-9]+$ ]] || die "SECHROMIUM_MIN_RULES must be a number"

DEST_DIR="$SRC_DIR/chrome/browser/resources/sechromium_adblock"
mkdir -p "$DEST_DIR"
# License texts copied next to the ruleset for the notices.
LICENSES_DIR="$REPO_DIR/filters/licenses"
# Where the filter list source archive is published (named in the notices).
SOURCE_URL="${SECHROMIUM_SOURCE_URL:-https://github.com/pgarsk/Sechromium/releases}"

# --- Placeholder mode ---------------------------------------------------------
if [[ "$EMPTY" -eq 1 ]]; then
  : >"$DEST_DIR/unindexed_ruleset.pb"
  : >"$DEST_DIR/ruleset_version.txt"
  printf '%s\n' \
    "Sechromium ad blocker ruleset: EMPTY PLACEHOLDER (build-filterlists.sh --empty)." \
    "No filter lists are bundled; the built-in ad blocker has no rules." \
    >"$DEST_DIR/SOURCES.txt"
  rm -f "$DEST_DIR/filterlists-source.tar.xz"
  write_license_notices ""
  log "wrote empty placeholder ruleset to $DEST_DIR"
  exit 0
fi

command -v curl >/dev/null 2>&1 || die "curl not found"
command -v python3 >/dev/null 2>&1 || die "python3 not found"
command -v sha256sum >/dev/null 2>&1 || die "sha256sum not found"
command -v tar >/dev/null 2>&1 || die "tar not found"
command -v xz >/dev/null 2>&1 || die "xz not found"
[[ -f "$LISTS_FILE" ]] || die "lists file not found: $LISTS_FILE"

# --- List URLs ----------------------------------------------------------------
URLS=()
while IFS= read -r line || [[ -n "$line" ]]; do
  line="${line%$'\r'}"
  # Trim leading/trailing whitespace.
  line="${line#"${line%%[![:space:]]*}"}"
  line="${line%"${line##*[![:space:]]}"}"
  [[ -z "$line" || "$line" == \#* ]] && continue
  [[ "$line" =~ ^https://[^[:space:]]+$ ]] || die "invalid entry in $LISTS_FILE (https:// URLs only): $line"
  URLS+=("$line")
done <"$LISTS_FILE"
[[ ${#URLS[@]} -gt 0 ]] || die "no URLs in $LISTS_FILE"
# Every bundled list needs a license notice: check before building the
# converter and downloading anything.
for url in "${URLS[@]}"; do
  classify_list_url "$url" >/dev/null
done
[[ -s "$LICENSES_DIR/GPL-3.0.txt" && -s "$LICENSES_DIR/CC-BY-SA-3.0.txt" ]] ||
  die "license texts missing in $LICENSES_DIR"

# --- Converter ----------------------------------------------------------------
if [[ -z "$CONVERTER" ]]; then
  [[ -n "$OUT_DIR" ]] || die "OUT_DIR not given (argument or environment), and no --converter"
  [[ -d "$OUT_DIR" ]] || die "OUT_DIR does not exist: $OUT_DIR"
  OUT_DIR="$(cd "$OUT_DIR" && pwd)"
  [[ -f "$OUT_DIR/build.ninja" ]] || die "OUT_DIR has not been generated with 'gn gen': $OUT_DIR"
  grep -q 'ruleset_converter_host' "$SRC_DIR/components/subresource_filter/tools/BUILD.gn" ||
    die "components/subresource_filter/tools:ruleset_converter_host missing (patch 02 not applied?)"

  if [[ -n "${NINJA:-}" ]]; then
    read -r -a NINJA_CMD <<<"$NINJA"
  elif command -v autoninja >/dev/null 2>&1; then
    NINJA_CMD=(autoninja)
  elif command -v ninja >/dev/null 2>&1; then
    NINJA_CMD=(ninja)
  else
    die "neither autoninja nor ninja found (set NINJA)"
  fi
  log "building the host ruleset_converter in $OUT_DIR"
  "${NINJA_CMD[@]}" -C "$OUT_DIR" components/subresource_filter/tools:ruleset_converter_host

  for candidate in "$OUT_DIR/clang_x64/ruleset_converter" \
    "$OUT_DIR/clang_arm64/ruleset_converter" \
    "$OUT_DIR/ruleset_converter"; do
    if [[ -x "$candidate" && -f "$candidate" ]]; then
      CONVERTER="$candidate"
      break
    fi
  done
  [[ -n "$CONVERTER" ]] || die "built ruleset_converter not found in $OUT_DIR/{clang_x64,clang_arm64,.}/"
fi
[[ -x "$CONVERTER" && -f "$CONVERTER" ]] || die "ruleset_converter is not an executable file: $CONVERTER"
log "using converter $CONVERTER"

# --- Work directory -------------------------------------------------------------
WORK_DIR="$(mktemp -d "${TMPDIR:-/tmp}/sechromium-filterlists.XXXXXXXX")"
cleanup() {
  if [[ "$KEEP_WORK" -eq 1 ]]; then
    log "work directory kept: $WORK_DIR"
  else
    rm -rf "$WORK_DIR"
  fi
}
trap cleanup EXIT
# Downloaded (untrusted) lists and our own tooling live in separate directories.
DL_DIR="$WORK_DIR/lists"
TOOL_DIR="$WORK_DIR/tool"
mkdir -p "$DL_DIR" "$TOOL_DIR"
[[ "$WORK_DIR" != *,* ]] || die "TMPDIR must not contain ',': $WORK_DIR"

CURL_ARGS=(--fail --silent --show-error --location
  --proto '=https' --proto-redir '=https'
  --retry 3 --retry-delay 5 --connect-timeout 30 --max-time 600
  --max-filesize 52428800 --user-agent 'Mozilla/5.0 (filter list fetch)')

# --- Download -----------------------------------------------------------------
MANIFEST="$WORK_DIR/manifest.tsv"
: >"$MANIFEST"
i=0
for url in "${URLS[@]}"; do
  i=$((i + 1))
  file="$DL_DIR/$(printf 'list-%03d.txt' "$i")"
  log "downloading $url"
  curl "${CURL_ARGS[@]}" --output "$file" "$url" || die "download failed: $url"
  [[ -s "$file" ]] || die "downloaded list is empty: $url"
  printf '%s\t%s\n' "$file" "$url" >>"$MANIFEST"
done

# --- Preprocess (uBO/ABP syntax -> subset understood by ruleset_converter) ----
cat >"$TOOL_DIR/preprocess.py" <<'PYEOF'
"""Reduces uBlock Origin / Adblock Plus filter lists to the network filter
syntax understood by Chromium's subresource_filter RuleParser.

Rules whose semantics cannot be expressed are dropped (never weakened into a
broader exception). Run with python3 -I.
"""
import argparse
import collections
import posixpath
import re
import subprocess
import sys
import urllib.parse

# uBO "!#if" tokens that are true for this engine (Chromium, mobile, uBO
# syntax). Everything else (cap_html_filtering, cap_ipaddress, env_firefox,
# env_safari, ext_ubol, env_mv3, ...) is false.
TRUE_TOKENS = {"env_chromium", "env_mobile", "ext_ublock", "true"}

COSMETIC_RE = re.compile(r"#@?(?:\$\??|%|\?)?#")
HOSTS_RE = re.compile(
    r"^(?:0\.0\.0\.0|127\.0\.0\.1|::1|::)\s+([A-Za-z0-9][A-Za-z0-9.-]*)\s*(?:#.*)?$")
HOSTS_IGNORED = {"localhost", "localhost.localdomain", "local", "broadcasthost",
                 "ip6-localhost", "ip6-loopback", "0.0.0.0"}
COND_TOKEN_RE = re.compile(r"\s*(&&|\|\||!|\(|\)|[A-Za-z0-9_]+)")

ELEMENT_TYPES = {
    "other", "script", "image", "stylesheet", "object", "object-subrequest",
    "xmlhttprequest", "subdocument", "ping", "media", "font", "popup",
    "websocket", "webtransport", "webbundle",
}
TYPE_ALIASES = {
    "xhr": "xmlhttprequest", "css": "stylesheet", "frame": "subdocument",
    "beacon": "ping", "doc": "document", "background": "image",
    "xbl": "other", "dtd": "other", "popunder": "popup",
}
ACTIVATION_TYPES = {"document", "elemhide", "generichide", "genericblock"}
ACTIVATION_ALIASES = {"ghide": "generichide", "ehide": "elemhide"}
# Exception-only options that only affect cosmetic filtering, which this
# engine does not do: removed (a rule left without any type is dropped).
COSMETIC_ACTIVATIONS = {"elemhide", "generichide"}
# Options that are simply removed.
STRIPPED = {"important", "reason"}
# Types that the subresource filter never sees: removed from the rule (if
# the rule had no other positive type, the rule is dropped).
INERT_TYPES = {"popup"}


class CondError(Exception):
    pass


def eval_condition(expr):
    tokens = []
    pos = 0
    while pos < len(expr):
        m = COND_TOKEN_RE.match(expr, pos)
        if not m:
            if expr[pos:].strip() == "":
                break
            raise CondError(expr)
        tokens.append(m.group(1))
        pos = m.end()
    idx = [0]

    def peek():
        return tokens[idx[0]] if idx[0] < len(tokens) else None

    def take():
        tok = peek()
        if tok is None:
            raise CondError(expr)
        idx[0] += 1
        return tok

    def parse_or():
        value = parse_and()
        while peek() == "||":
            take()
            rhs = parse_and()
            value = value or rhs
        return value

    def parse_and():
        value = parse_not()
        while peek() == "&&":
            take()
            rhs = parse_not()
            value = value and rhs
        return value

    def parse_not():
        tok = take()
        if tok == "!":
            return not parse_not()
        if tok == "(":
            value = parse_or()
            if take() != ")":
                raise CondError(expr)
            return value
        if tok in ("&&", "||", ")"):
            raise CondError(expr)
        return tok in TRUE_TOKENS

    result = parse_or()
    if peek() is not None:
        raise CondError(expr)
    return result


class Preprocessor:
    def __init__(self, curl_args, include_dir):
        self.curl_args = curl_args
        self.include_dir = include_dir
        self.include_count = 0
        self.stats = collections.Counter()
        self.rules = collections.OrderedDict()  # normalized line -> key
        self.badfilters = set()

    # -- Directives -------------------------------------------------------
    def lines_of(self, path, url, depth):
        with open(path, "r", encoding="utf-8", errors="replace") as f:
            text = f.read()
        if text.startswith("\ufeff"):
            text = text[1:]
        # Each entry: (active_before_if, condition_value).
        stack = []
        active = True
        for raw in text.splitlines():
            line = raw.strip()
            if line.startswith("!#if"):
                expr = line[4:].strip()
                try:
                    cond = eval_condition(expr)
                except CondError:
                    self.stats["bad !#if expression (treated as false)"] += 1
                    cond = False
                stack.append((active, cond))
                active = active and cond
                continue
            if line.startswith("!#else"):
                if stack:
                    parent, cond = stack[-1]
                    active = parent and not cond
                continue
            if line.startswith("!#endif"):
                if stack:
                    active = stack.pop()[0]
                continue
            if not active:
                continue
            if line.startswith("!#include"):
                target = line[len("!#include"):].strip()
                yield from self.include(target, url, depth)
                continue
            yield line

    def include(self, target, base_url, depth):
        if not base_url or depth >= 3 or not target:
            self.stats["!#include skipped"] += 1
            return
        resolved = urllib.parse.urljoin(base_url, target)
        base = urllib.parse.urlsplit(base_url)
        new = urllib.parse.urlsplit(resolved)
        base_dir = posixpath.dirname(base.path) + "/"
        if (new.scheme != "https" or new.netloc != base.netloc or
                ".." in new.path.split("/") or
                not new.path.startswith(base_dir)):
            self.stats["!#include rejected (not same host/directory)"] += 1
            return
        self.include_count += 1
        path = "%s/include-%03d.txt" % (self.include_dir, self.include_count)
        cmd = ["curl"] + self.curl_args + ["--output", path, resolved]
        if subprocess.call(cmd) != 0:
            raise SystemExit("include download failed: " + resolved)
        print("build-filterlists: included " + resolved, file=sys.stderr)
        yield from self.lines_of(path, resolved, depth + 1)

    # -- Rule normalization -------------------------------------------------
    def normalize(self, line):
        """Returns (normalized_line, is_badfilter) or (None, reason)."""
        if not line or line[0] in "![":
            return None, None  # comment / header
        if COSMETIC_RE.search(line):
            return None, "cosmetic or scriptlet rule"
        try:
            line.encode("ascii")
        except UnicodeEncodeError:
            return None, "non-ASCII rule"
        m = HOSTS_RE.match(line)
        if m:
            host = m.group(1).rstrip(".").lower()
            if host in HOSTS_IGNORED:
                return None, "hosts file loopback entry"
            line = "||%s^" % host

        allow = line.startswith("@@")
        body = line[2:] if allow else line
        opt_pos = body.rfind("$")
        if opt_pos >= 0 and body.endswith("/"):
            opt_pos = -1  # regex without options, e.g. /ads$/
        if opt_pos >= 0:
            pattern, options = body[:opt_pos], body[opt_pos + 1:]
        else:
            pattern, options = body, ""

        if len(pattern) > 2 and pattern.startswith("/") and pattern.endswith("/"):
            return None, "regular expression rule"
        if any(c.isspace() for c in pattern):
            return None, "pattern with whitespace"
        if pattern in ("|", "||", "|||"):
            return None, "empty pattern"

        types_pos = []  # positive types, in order
        types_neg = []
        activations = []
        third_party = None  # None / True / False
        match_case = False
        domains = None
        badfilter = False
        had_positive = False
        had_all = False

        for raw_opt in options.split(",") if options else []:
            opt = raw_opt.strip()
            if not opt:
                continue
            neg = opt.startswith("~")
            if neg:
                opt = opt[1:]
            name, sep, value = opt.partition("=")
            name = name.strip().lower()
            if name == "badfilter" and not sep:
                badfilter = True
                continue
            if (name in STRIPPED or re.fullmatch(r"_+", name)):
                continue
            if name == "all" and not sep and not neg:
                had_all = True
                had_positive = True
                continue
            if name in ("third-party", "3p", "strict3p") and not sep:
                third_party = not neg
                continue
            if name in ("first-party", "1p", "1st-party") and not sep:
                third_party = neg
                continue
            if name == "match-case" and not sep and not neg:
                match_case = True
                continue
            if name in ("domain", "from") and sep and not neg:
                domains = value
                continue
            name = TYPE_ALIASES.get(name, name)
            name = ACTIVATION_ALIASES.get(name, name)
            if sep:
                return None, "unsupported option %s=" % name
            if name in ELEMENT_TYPES or name == "document":
                if neg:
                    if name in ELEMENT_TYPES:
                        types_neg.append(name)
                    # ~document: meaningless for subresources, dropped.
                    continue
                had_positive = True
                if name == "document":
                    if allow:
                        activations.append("document")
                    # Blocking $document (block the page itself) cannot be
                    # enforced; the type is removed below.
                    continue
                if name not in INERT_TYPES:
                    types_pos.append(name)
                continue
            if name in ACTIVATION_TYPES:
                if not allow or neg:
                    return None, "activation option on blocking rule"
                had_positive = True
                if name not in COSMETIC_ACTIVATIONS:
                    activations.append(name)
                continue
            return None, "unsupported option %s" % name

        if had_all:
            types_pos = []  # all types
            activations = []
        elif had_positive and not types_pos and not activations:
            # Only types that the subresource filter cannot see (popup,
            # blocking $document, cosmetic exceptions): removing them would
            # broaden the rule.
            return None, "only popup/document/cosmetic types"

        if domains is not None:
            kept = []
            for entry in domains.split("|"):
                entry = entry.strip()
                if not entry:
                    continue
                d = entry[1:] if entry.startswith("~") else entry
                if d.endswith(".*") or d.startswith("/") or "*" in d:
                    if entry.startswith("~"):
                        return None, "entity/regex domain exclusion"
                    self.stats["entity/regex domain entries removed"] += 1
                    continue
                kept.append(entry.lower())
            if not kept:
                return None, "only entity/regex domains"
            if not any(not e.startswith("~") for e in kept) and \
                    any(not e.startswith("~") for e in domains.split("|") if e):
                return None, "only entity/regex domains"
            domains = "|".join(kept)

        if (domains is None and pattern.strip("*|^") == "" and
                not types_pos and not activations):
            return None, "matches every request on every site"

        out_opts = []
        # Positive types first, then negated ones: RuleParser derives the
        # base type set from the sign of the first type option.
        out_opts.extend(sorted(set(types_pos)))
        out_opts.extend("~" + t for t in sorted(set(types_neg))
                        if t not in INERT_TYPES)
        out_opts.extend(dict.fromkeys(activations))
        if third_party is True:
            out_opts.append("third-party")
        elif third_party is False:
            out_opts.append("~third-party")
        if match_case:
            out_opts.append("match-case")
        if domains is not None:
            out_opts.append("domain=" + domains)
        out_opts = list(dict.fromkeys(out_opts))
        result = ("@@" if allow else "") + pattern
        if out_opts:
            result += "$" + ",".join(out_opts)
        return result, badfilter

    def add_file(self, path, url):
        for line in self.lines_of(path, url, 0):
            self.stats["input lines"] += 1
            result, info = self.normalize(line)
            if result is None:
                if info:
                    self.stats["dropped: " + info] += 1
                continue
            if info is True:
                self.badfilters.add(result)
                continue
            self.rules[result] = True

    def write(self, out_path):
        count = 0
        with open(out_path, "w", encoding="ascii", newline="\n") as f:
            f.write("! Generated by Sechromium scripts/build-filterlists.sh\n")
            for rule in self.rules:
                if rule in self.badfilters:
                    self.stats["removed by $badfilter"] += 1
                    continue
                f.write(rule + "\n")
                count += 1
        self.stats["output rules"] = count
        return count


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("--manifest", required=True)
    parser.add_argument("--output", required=True)
    parser.add_argument("--include-dir", required=True)
    parser.add_argument("--curl-arg", action="append", default=[])
    args = parser.parse_args()

    pre = Preprocessor(args.curl_arg, args.include_dir)
    with open(args.manifest, "r", encoding="utf-8") as f:
        for entry in f:
            entry = entry.rstrip("\n")
            if not entry:
                continue
            path, url = entry.split("\t", 1)
            before = len(pre.rules)
            pre.add_file(path, url)
            print("build-filterlists: %6d new rules from %s" %
                  (len(pre.rules) - before, url), file=sys.stderr)
    count = pre.write(args.output)
    for key in sorted(pre.stats):
        print("build-filterlists:   %-50s %8d" % (key, pre.stats[key]),
              file=sys.stderr)
    print(count)


if __name__ == "__main__":
    main()
PYEOF

COMBINED="$WORK_DIR/combined.txt"
PY_CURL_ARGS=()
for a in "${CURL_ARGS[@]}"; do PY_CURL_ARGS+=("--curl-arg=$a"); done
INCLUDE_DIR="$DL_DIR/includes"
mkdir -p "$INCLUDE_DIR"
log "preprocessing ${#URLS[@]} lists"
RULE_COUNT="$(cd "$TOOL_DIR" && python3 -I "$TOOL_DIR/preprocess.py" \
  --manifest "$MANIFEST" --output "$COMBINED" --include-dir "$INCLUDE_DIR" \
  "${PY_CURL_ARGS[@]}")"
[[ "$RULE_COUNT" =~ ^[0-9]+$ ]] || die "preprocessor failed"
log "$RULE_COUNT rules after preprocessing"
[[ "$RULE_COUNT" -ge "$MIN_RULES" ]] ||
  die "only $RULE_COUNT rules (< SECHROMIUM_MIN_RULES=$MIN_RULES); refusing to bundle a truncated ruleset"

# --- Convert ------------------------------------------------------------------
RULESET="$WORK_DIR/unindexed_ruleset.pb"
CONVERTER_LOG="$WORK_DIR/converter.log"
log "converting to the unindexed ruleset format"
if ! "$CONVERTER" \
  --input_format=filter-list \
  --output_format=unindexed-ruleset \
  --input_files="$COMBINED" \
  --output_file_url="$RULESET" \
  --chrome_version=59 2>"$CONVERTER_LOG"; then
  tail -n 50 "$CONVERTER_LOG" >&2 || true
  die "ruleset_converter failed"
fi
REJECTED="$(grep -c 'ERROR' "$CONVERTER_LOG" || true)"
if [[ "$REJECTED" -gt 0 ]]; then
  log "ruleset_converter rejected $REJECTED rules; first ones:"
  grep 'ERROR' "$CONVERTER_LOG" | head -n 20 >&2 || true
fi
[[ -s "$RULESET" ]] || die "ruleset_converter produced an empty ruleset"

# --- Version and install ------------------------------------------------------
RULESET_SHA="$(sha256sum "$RULESET" | cut -c1-64)"
if [[ -n "${SOURCE_DATE_EPOCH:-}" ]]; then
  DATE_PART="$(date -u -d "@$SOURCE_DATE_EPOCH" +%Y%m%d)"
else
  DATE_PART="$(date -u +%Y%m%d)"
fi
VERSION="$DATE_PART-${RULESET_SHA:0:12}"
# Must match GetBundledAdBlockRulesetVersion() in browser_process_impl.cc.
[[ "$VERSION" =~ ^[A-Za-z0-9_-][A-Za-z0-9._-]{0,63}$ ]] || die "invalid version: $VERSION"

cp "$RULESET" "$DEST_DIR/unindexed_ruleset.pb.tmp"
mv -f "$DEST_DIR/unindexed_ruleset.pb.tmp" "$DEST_DIR/unindexed_ruleset.pb"
printf '%s\n' "$VERSION" >"$DEST_DIR/ruleset_version.txt"

{
  echo "Sechromium built-in ad blocker: bundled filter lists"
  echo "Generated by scripts/build-filterlists.sh on $(date -u +%Y-%m-%dT%H:%M:%SZ)"
  echo "Ruleset version: $VERSION"
  echo "Ruleset sha256:  $RULESET_SHA ($RULE_COUNT rules)"
  echo
  echo "The ruleset is derived from the following lists. Authors, licenses"
  echo "and the modification notice of each list: README.chromium and"
  echo "NOTICE.*.txt next to the ruleset (shown in chrome://credits)."
  echo
  while IFS=$'\t' read -r file url; do
    printf '%s  sha256=%s\n' "$url" "$(sha256sum "$file" | cut -c1-64)"
  done <"$MANIFEST"
} >"$DEST_DIR/SOURCES.txt"

# --- License notices and source archive ---------------------------------------
write_license_notices "$VERSION" "${URLS[@]}"

# The exact input of this ruleset: the unmodified lists (and their !#include
# files) as downloaded, the preprocessor, the converted filter list fed to
# ruleset_converter, the list of URLs, this script and the notices with the
# license texts. Not compiled in; scripts/build.sh publishes it next to the
# APK.
ARCHIVE_DIR="$WORK_DIR/archive"
ARCHIVE_ROOT="$ARCHIVE_DIR/filterlists-source-$VERSION"
mkdir -p "$ARCHIVE_ROOT"
cp -R "$DL_DIR" "$ARCHIVE_ROOT/lists"
cp "$TOOL_DIR/preprocess.py" "$LISTS_FILE" "$DEST_DIR/SOURCES.txt" \
  "$DEST_DIR/README.chromium" "$DEST_DIR"/NOTICE.*.txt "$DEST_DIR"/LICENSE.*.txt \
  "$ARCHIVE_ROOT/"
cp "$COMBINED" "$ARCHIVE_ROOT/converted-filter-list.txt"
cp "${BASH_SOURCE[0]}" "$ARCHIVE_ROOT/build-filterlists.sh"
awk -F'\t' -v OFS='\t' -v d="$DL_DIR/" \
  'index($1, d) == 1 { $1 = "lists/" substr($1, length(d) + 1) } { print }' \
  "$MANIFEST" >"$ARCHIVE_ROOT/manifest.tsv"
tar --sort=name --mtime="@${SOURCE_DATE_EPOCH:-0}" --owner=0 --group=0 \
  --numeric-owner --mode='u+rwX,go+rX,go-w' -C "$ARCHIVE_DIR" \
  -cf - "filterlists-source-$VERSION" |
  xz -T1 >"$DEST_DIR/filterlists-source.tar.xz.tmp"
mv -f "$DEST_DIR/filterlists-source.tar.xz.tmp" "$DEST_DIR/filterlists-source.tar.xz"

log "wrote $DEST_DIR/unindexed_ruleset.pb ($(wc -c <"$DEST_DIR/unindexed_ruleset.pb") bytes)"
log "ruleset version $VERSION"
