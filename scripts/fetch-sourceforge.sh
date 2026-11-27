#!/usr/bin/env bash
# Download a file from SourceForge through the fastest mirror.
#
# Usage: fetch-sourceforge.sh <project> <path-in-project> <output> [min-bytes-per-second]
#
# 1. Read the project's mirror list from SourceForge (fallback: a static
#    list). "auto" (SourceForge's own choice, the old behaviour) and "master"
#    are always candidates. Mirrors are addressed through SourceForge's
#    use_mirror parameter, so its redirects and signed URLs keep working.
# 2. Probe every mirror in parallel by fetching the first 2 MiB with a
#    15-second limit, and rank them by measured speed.
# 3. Download from the fastest mirror that answered. If min-bytes-per-second
#    is given, the transfer must finish within size / min-bytes-per-second
#    seconds; otherwise it is treated as too slow and the script exits 3.
#
# Exit codes: 0 ok, 2 no usable mirror, 3 too slow, other: curl error.
set -euo pipefail

PROJECT="$1"
FILE_PATH="$2"
OUT="$3"
MIN_BPS="${4:-0}"

PROBE_BYTES=2097152
PROBE_SECONDS=15
FALLBACK_MIRRORS="master netix phoenixnap cfhcable pilotfiber gigenet versaweb
newcontinuum onboardcloud altushost-swe deac-ams deac-fra deac-riga kumisystems
freefr jaist nchc tenet ufpr liquidtelecom excellmedia sitsa yer zenlayer"

summary() { [ -n "${GITHUB_STEP_SUMMARY:-}" ] && echo "$*" >> "$GITHUB_STEP_SUMMARY" || true; }

echo "::group::Mirror list"
LIST_URL="https://sourceforge.net/settings/mirror_choices?projectname=${PROJECT}&filename=${FILE_PATH}"
MIRRORS=$(curl -fsSL --max-time 30 "$LIST_URL" 2>/dev/null \
  | grep -oE '<li id="[a-z0-9-]+"' | sed -E 's/<li id="([^"]+)"/\1/' | sort -u || true)
# The page layout is not a stable API: it has returned only a few ids
# (e.g. "autoselect"). Always merge in the static list, and drop ids that
# are page elements rather than mirrors.
echo "Parsed from mirror page: $(echo $MIRRORS)"
MIRRORS=$(printf '%s\n' auto master $MIRRORS $FALLBACK_MIRRORS \
  | grep -vxE 'autoselect' | awk 'NF && !seen[$0]++')
echo "$MIRRORS" | tr '\n' ' '; echo
echo "::endgroup::"

mirror_url() {
  if [ "$1" = auto ]; then
    echo "https://sourceforge.net/projects/${PROJECT}/files/${FILE_PATH}/download"
  else
    echo "https://downloads.sourceforge.net/project/${PROJECT}/${FILE_PATH}?use_mirror=$1"
  fi
}

probe() {
  local m="$1" url res
  url=$(mirror_url "$m")
  res=$(curl -sS -L -r "0-$((PROBE_BYTES - 1))" --max-time "$PROBE_SECONDS" \
          -o /dev/null -w '%{http_code} %{size_download} %{speed_download} %{content_type}' \
          "$url" 2>/dev/null || true)
  # shellcheck disable=SC2086
  set -- $res
  local code="${1:-000}" size="${2:-0}" speed="${3:-0}" ctype="${4:-}"
  # A mirror counts if it served file data (not an HTML page), even if it was
  # slow; ranking by speed decides, and the real download enforces MIN_BPS.
  if { [ "$code" = 206 ] || [ "$code" = 200 ]; } && [ "${size%.*}" -gt 0 ] \
     && [[ "$ctype" != text/* ]]; then
    printf '%s %s\n' "${speed%.*}" "$m"
  else
    printf '0 %s (code=%s size=%s)\n' "$m" "$code" "$size" >&2
  fi
}
export -f probe mirror_url
export PROJECT FILE_PATH PROBE_BYTES PROBE_SECONDS

echo "::group::Mirror probe"
RANKED=$(printf '%s\n' $MIRRORS | xargs -P 8 -I{} bash -c 'probe "$@"' _ {} | sort -rn)
echo "$RANKED"
echo "::endgroup::"

BEST=$(echo "$RANKED" | awk 'NF==2 && $1>0 {print $2; exit}')
if [ -z "$BEST" ]; then
  echo "::error::no SourceForge mirror served ${FILE_PATH}"
  exit 2
fi
BEST_PROBE=$(echo "$RANKED" | awk -v m="$BEST" '$2==m {print $1; exit}')
echo "Selected mirror: $BEST (probe ${BEST_PROBE} B/s)"
summary "- SourceForge mirror for \`$(basename "$FILE_PATH")\`: \`$BEST\` (probe ${BEST_PROBE} B/s)"

URL=$(mirror_url "$BEST")
SIZE=$(curl -sSIL --max-time 30 "$URL" | tr -d '\r' \
       | awk 'tolower($1)=="content-length:" {n=$2} END {print n+0}')
LIMIT=()
if [ "$MIN_BPS" -gt 0 ] && [ "$SIZE" -gt 0 ]; then
  MAX_SECONDS=$(( SIZE / MIN_BPS + 15 ))
  LIMIT=(--max-time "$MAX_SECONDS")
  echo "Size ${SIZE} bytes; must finish within ${MAX_SECONDS}s (>= ${MIN_BPS} B/s average)"
fi

echo "DOWNLOAD_STARTED mirror=$BEST"
START=$(date +%s)
set +e
# No --retry: curl would retry after a --max-time timeout, multiplying the
# time limit and hiding a too-slow mirror.
curl -sS -L --fail "${LIMIT[@]}" -o "$OUT" "$URL"
RC=$?
set -e
ELAPSED=$(( $(date +%s) - START )); [ "$ELAPSED" -gt 0 ] || ELAPSED=1
GOT=$(stat -c %s "$OUT" 2>/dev/null || echo 0)
SPEED=$(( GOT / ELAPSED ))
echo "DOWNLOAD_RESULT rc=$RC bytes=$GOT seconds=$ELAPSED speed=${SPEED}B/s"
summary "- Download: ${GOT} bytes in ${ELAPSED}s (${SPEED} B/s, threshold ${MIN_BPS} B/s, curl rc=${RC})"

if [ "$RC" -eq 28 ]; then
  echo "::error::download too slow: ${SPEED} B/s average, below ${MIN_BPS} B/s (previous successful download)"
  exit 3
fi
if [ "$RC" -ne 0 ]; then
  echo "::error::download from mirror $BEST failed (curl rc=$RC)"
  exit "$RC"
fi
if [ "$MIN_BPS" -gt 0 ] && [ "$SPEED" -lt "$MIN_BPS" ]; then
  echo "::error::download too slow: ${SPEED} B/s average, below ${MIN_BPS} B/s (previous successful download)"
  exit 3
fi
