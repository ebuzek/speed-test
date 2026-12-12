#!/usr/bin/env bash
#
#   speedtest.sh - a retro terminal internet speed monitor
#
#   Default: a full-screen dashboard that samples continuously. It alternates
#   short download and upload bursts (never both at once, since they would
#   disturb each other) with pauses in between, so the line is only loaded a
#   fraction of the time (the "duty cycle"). Latency is pinged every second.
#   The layout adapts to the terminal size, down to a 4-line mini view.
#   --once runs a single full test and prints a report instead.
#
#   Server: the nearest Cloudflare edge (speed.cloudflare.com).
#   Needs only bash (3.2+), curl and awk (and perl on stock macOS for the clock).
#
#   How it gets numbers you can trust:
#     * several parallel TCP streams (default 4) so one stream's TCP window
#       can't cap the result
#     * a short calibration probe picks the request size, so each request is
#       short enough for a live readout but long enough that per-request
#       overhead stays small
#     * HTTP/1.1 keep-alive: each stream opens one TCP+TLS connection and
#       keeps reusing it, with no repeated handshakes
#     * the start of every test (TCP slow start, TLS setup) is dropped
#     * throughput = bytes actually delivered / wall-clock time, per stream,
#       summed across streams
#     * latency = request round trip on an already open connection, minus the
#       server's own processing time (taken from its Server-Timing header)
#

VERSION="3.0"
BASE_URL="${SPEEDTEST_URL:-https://speed.cloudflare.com}"
DURATION=10        # once: seconds per direction
BURST=5            # monitor: seconds per sample burst
DUTY=25            # monitor: % of the time the line is loaded
GAP=""             # monitor: explicit pause between bursts (overrides DUTY)
STREAMS=4          # parallel connections
PINGS=20           # once: idle latency samples
MAX_CHUNK=25000000 # bytes; largest single request
MIN_CHUNK=65536
CHUNK_SECS=1.5     # target duration of one request per stream
WARM_MIN=2         # seconds dropped at the start of a test (at least) ...
WARM_FRAC=0.2      # ... or this fraction of it, whichever is larger
DO_DOWN=1
DO_UP=1
JSON=0
COLOR=1
ONCE=0
PROVIDER=cloudflare   # cloudflare | librespeed
LS_SERVER_URL=""      # custom LibreSpeed server (implies librespeed)
LS_LIST_URL="${SPEEDTEST_LS_LIST:-https://librespeed.org/backend-servers/servers.php}"
HIST_FILE="${SPEEDTEST_HISTORY:-}"  # history CSV (default: next to this script)
HIST_ON=1
REC_INT=300           # seconds per history row
HIST_MAX=""           # rotate above this many bytes (default: ~1 week of rows)

usage() {
  cat <<EOF
speedtest.sh v$VERSION - retro CLI internet speed monitor (Cloudflare edge)

usage: $0 [options]

  (default)           live dashboard, samples continuously until you quit
      --once          run a single full test and print a report
  -b, --burst SEC     dashboard: length of each sample burst (default $BURST)
  -d, --duty PCT      dashboard: % of time spent measuring (default $DUTY)
  -i, --gap SEC       dashboard: fixed pause between bursts (overrides --duty)
  -t, --time SEC      --once: seconds per direction (default $DURATION)
  -p, --provider P    cloudflare (default) or librespeed (lowest-ping public
                      LibreSpeed server)
      --server URL    use your own LibreSpeed server, e.g. https://speed.example.com
  -s, --streams N     parallel connections (default $STREAMS)
      --single        one connection; same method as Google / M-Lab NDT7
      --no-download   skip download
      --no-upload     skip upload
      --history FILE  history CSV (default: history.csv next to the script)
      --no-history    don't record history
      --record-every SEC  one history row per SEC seconds (default $REC_INT)
      --history-size KB   rotate the CSV above this size (default: ~1 week of rows)
  -j, --json          print results as JSON on stdout (implies --once)
  -n, --no-color      turn off colors (--once only)
  -h, --help          show this help

dashboard keys: t = sample now, p = switch provider/server, h = history, q = quit
history keys:   left/right = move (scrolls at the edges), +/- = zoom,
                g/G = oldest/latest, esc = back

History: every --record-every seconds the dashboard appends one CSV row (the
average of that window's samples). Restarting continues the same file, and you
can delete it at any time. When it grows past --history-size it is renamed to
*.1.csv (replacing the previous one) and a new file starts, so 1-2 weeks are kept.

Data use: measuring means filling the line, so average traffic is roughly
  (average of download and upload Mbps) x duty% / 8  MB per second.
At 500/100 Mbps and 25% duty that is ~34 GB per hour. The dashboard shows the
running total and the hourly rate. Lower --duty to use less.

env: SPEEDTEST_URL      Cloudflare-style server base URL (default https://speed.cloudflare.com)
     SPEEDTEST_LS_LIST  LibreSpeed server list URL (default: the public list)
EOF
}

die() { printf 'speedtest: %s\n' "$*" >&2; exit 1; }
is_int() { case "$1" in ''|*[!0-9]*) return 1 ;; *) return 0 ;; esac; }

while [ $# -gt 0 ]; do
  case "$1" in
    -t|--time)    is_int "${2:-}" && [ "$2" -ge 3 ] || die "--time needs an integer >= 3"; DURATION=$2; shift 2 ;;
    -b|--burst)   is_int "${2:-}" && [ "$2" -ge 3 ] || die "--burst needs an integer >= 3"; BURST=$2; shift 2 ;;
    -d|--duty)    is_int "${2:-}" && [ "$2" -ge 1 ] && [ "$2" -le 100 ] || die "--duty needs an integer 1-100"; DUTY=$2; shift 2 ;;
    -i|--gap|--interval) is_int "${2:-}" || die "--gap needs an integer >= 0"; GAP=$2; shift 2 ;;
    -s|--streams) is_int "${2:-}" && [ "$2" -ge 1 ] && [ "$2" -le 32 ] || die "--streams needs an integer 1-32"; STREAMS=$2; shift 2 ;;
    --single)     STREAMS=1; shift ;;
    -p|--provider)
      case "${2:-}" in
        cloudflare|cf) PROVIDER=cloudflare ;;
        librespeed|ls) PROVIDER=librespeed ;;
        *) die "--provider must be cloudflare or librespeed" ;;
      esac; shift 2 ;;
    --server)     [ -n "${2:-}" ] || die "--server needs a URL"; LS_SERVER_URL=$2; PROVIDER=librespeed; shift 2 ;;
    --history)    [ -n "${2:-}" ] || die "--history needs a file name"; HIST_FILE=$2; shift 2 ;;
    --no-history) HIST_ON=0; shift ;;
    --record-every) is_int "${2:-}" && [ "$2" -ge 10 ] || die "--record-every needs an integer >= 10"; REC_INT=$2; shift 2 ;;
    --history-size) is_int "${2:-}" && [ "$2" -ge 1 ] || die "--history-size needs a size in KB >= 1"; HIST_MAX=$(( $2 * 1024 )); shift 2 ;;
    --once)       ONCE=1; shift ;;
    --no-download) DO_DOWN=0; shift ;;
    --no-upload)  DO_UP=0; shift ;;
    -j|--json)    JSON=1; ONCE=1; shift ;;
    -n|--no-color) COLOR=0; shift ;;
    -h|--help)    usage; exit 0 ;;
    *) printf 'speedtest: unknown option: %s\n\n' "$1" >&2; usage >&2; exit 2 ;;
  esac
done
[ $DO_DOWN = 0 ] && [ $DO_UP = 0 ] && die "nothing to do: both directions disabled"

command -v curl >/dev/null 2>&1 || die "curl is required"
command -v awk  >/dev/null 2>&1 || die "awk is required"
SITE=""

# ---------------------------------------------------------------- locale ---
# Decide on Unicode before touching locale vars, then force '.' as decimal
# separator so printf/awk agree on number formats (e.g. cs_CZ uses ',').
case "${LC_ALL:-${LC_CTYPE:-${LANG:-}}}" in
  *UTF-8*|*utf-8*|*UTF8*|*utf8*) UNICODE=1 ;;
  *) UNICODE=0 ;;
esac
if [ -n "${LC_ALL:-}" ]; then export LC_CTYPE="$LC_ALL"; unset LC_ALL; fi
export LC_NUMERIC=C

# ---------------------------------------------------------------- output ---
# UI goes to fd 3: stdout normally, stderr in JSON mode.
if [ $JSON = 1 ]; then exec 3>&2; else exec 3>&1; fi
LIVE=0; [ -t 3 ] && LIVE=1
if [ $ONCE = 0 ] && { [ $LIVE = 0 ] || [ ! -t 0 ]; }; then
  die "the dashboard needs an interactive terminal; use --once (or --json) for a single report"
fi
[ -n "${NO_COLOR:-}" ] && [ $ONCE = 1 ] && COLOR=0
[ $LIVE = 0 ] && COLOR=0
[ $ONCE = 0 ] && COLOR=1

CSI=$'\033['
if [ $COLOR = 1 ]; then
  C_HI=$'\033[1;92m'; C_G=$'\033[32m'; C_DIM=$'\033[2;32m'
  C_AMB=$'\033[1;38;5;214m'; C_RED=$'\033[1;31m'; C_RST=$'\033[0m'
  BANNER_COLORS=($'\033[38;5;46m' $'\033[38;5;40m' $'\033[38;5;34m' $'\033[38;5;28m' $'\033[38;5;22m')
else
  C_HI=; C_G=; C_DIM=; C_AMB=; C_RED=; C_RST=
  BANNER_COLORS=('' '' '' '' '')
fi

if [ $UNICODE = 1 ]; then
  FULL='█'; EMPTY='░'; LCAP='▕'; RCAP='▏'; DN='▼'; UPA='▲'; DOT='·'; PIX='█'; BULLET='●'
  SPARK=('▁' '▂' '▃' '▄' '▅' '▆' '▇' '█'); SPIN=('◐' '◓' '◑' '◒')
  PART=('▏' '▎' '▍' '▌' '▋' '▊' '▉')
  BX_TL='╔'; BX_TR='╗'; BX_BL='╚'; BX_BR='╝'; BX_H='═'; BX_V='║'
  BX_ML='╟'; BX_MR='╢'; BX_M='─'
else
  FULL='#'; EMPTY='.'; LCAP='['; RCAP=']'; DN='v'; UPA='^'; DOT='-'; PIX='#'; BULLET='*'
  SPARK=('_' '.' '-' '~' '=' '+' '*' '#'); SPIN=('|' '/' '-' '\')
  PART=('#' '#' '#' '#' '#' '#' '#')
  BX_TL='+'; BX_TR='+'; BX_BL='+'; BX_BR='+'; BX_H='='; BX_V='|'
  BX_ML='+'; BX_MR='+'; BX_M='-'
fi
BARW=24
SPARKW=20
# 256-colour gradients: download = cyan -> blue -> magenta (synthwave),
# upload = yellow -> orange -> red -> pink (sunset). Sparkline bars are
# coloured by height: red (low) -> yellow -> green (high).
GRAD_DN=(51 50 45 44 39 38 33 69 63 99 135 171 207 201)
GRAD_UP=(226 220 214 208 202 196 197 161 162 198 199 200 201)
SPARK_COL=(196 202 208 214 220 190 118 46)

ui() { printf "$@" >&3; }
rep() { local s="" i=0; while [ $i -lt "$2" ]; do s="$s$1"; i=$((i+1)); done; printf '%s' "$s"; }
plural() { [ "$1" = 1 ] && printf '%s %s' "$1" "$2" || printf '%s %ss' "$1" "$2"; }

# ----------------------------------------------------------------- clock ---
if [ "${BASH_VERSINFO[0]}" -ge 5 ] 2>/dev/null; then
  now() { local t="$EPOCHREALTIME"; printf '%s\n' "${t/,/.}"; }
elif date +%s.%N 2>/dev/null | grep -q '^[0-9]*\.[0-9][0-9]*$'; then
  now() { date +%s.%N; }
elif command -v perl >/dev/null 2>&1; then
  now() { perl -MTime::HiRes=time -e 'printf "%.6f\n", time'; }
else
  die "need bash 5, GNU date or perl for a sub-second clock"
fi
# sets NOWF (epoch seconds, float string) and NOWMS (integer milliseconds)
tick_time() {
  NOWF=$(now)
  local s=${NOWF%.*} f="${NOWF#*.}000"
  NOWMS=$(( s * 1000 + 10#${f:0:3} ))
}

# --------------------------------------------------------- temp & cleanup ---
TMP=$(mktemp -d "${TMPDIR:-/tmp}/speedtest.XXXXXX") || die "cannot create temp dir"
PIDS=()
PINGER=""
CALPID=""
STTY_SAVED=""
IN_DASH=0

stop_workers() {
  {
    [ ${#PIDS[@]} -gt 0 ] && kill "${PIDS[@]}"
    [ ${#PIDS[@]} -gt 0 ] && wait "${PIDS[@]}"
  } 2>/dev/null
  PIDS=()
}

stop_pinger() {
  : > "$TMP/pinger.stop"
  { [ -n "$PINGER" ] && kill "$PINGER" && wait "$PINGER"; } 2>/dev/null
  PINGER=""
}

cleanup() {
  stop_workers
  stop_pinger
  { [ -n "$CALPID" ] && kill "$CALPID" && wait "$CALPID"; } 2>/dev/null
  { [ -n "$BUSY_PID" ] && kill "$BUSY_PID" && wait "$BUSY_PID"; } 2>/dev/null
  if [ $IN_DASH = 1 ]; then
    tick_time; rec_flush   # keep the partial history window
    [ -n "$STTY_SAVED" ] && stty "$STTY_SAVED" 2>/dev/null
    printf '\033[0m\033[?25h\033[?1049l' >&3
    session_summary
  elif [ $LIVE = 1 ]; then
    printf '\033[?25h' >&3
  fi
  rm -f "$TMP"/*.log "$TMP"/*.bin "$TMP"/*.txt "$TMP"/*.out "$TMP/pinger.stop" "$TMP/phase"
  rmdir "$TMP" 2>/dev/null
}
trap cleanup EXIT
if [ $ONCE = 1 ]; then
  trap 'ui "\r\033[K\n  %sABORTED%s\n" "$C_RED" "$C_RST"; exit 130' INT TERM
  trap 'exit 129' HUP   # terminal closed: still clean up
else
  trap 'exit 130' INT TERM; trap 'exit 129' HUP
fi

# ------------------------------------------------------------- curl bits ---
# %header{} needs curl >= 7.84; without it we just skip the server-time fix.
CURL_VER=$(curl --version 2>/dev/null | awk 'NR==1{print $2}')
if printf '%s\n' "$CURL_VER" | awk -F. '{ exit !($1>7 || ($1==7 && $2>=84)) }'; then
  LATFMT='%{http_code} %{time_pretransfer} %{time_starttransfer} %header{server-timing}\n'
else
  LATFMT='%{http_code} %{time_pretransfer} %{time_starttransfer}\n'
fi
XFERFMT_DN='%{stderr}%{http_code} %{size_download} %{time_total} %{time_pretransfer} %{time_starttransfer}\n'
XFERFMT_UP='%{stderr}%{http_code} %{size_upload} %{time_total} %{time_pretransfer} %{time_starttransfer}\n'
# ------------------------------------------------------------- providers ---
# The measurement method is the same for every provider; a provider only
# supplies four URLs (download of N bytes, upload sink, ping, client info).
#   cf : Cloudflare's speed test edge. speed.cloudflare.com is anycast, so it
#        lands on the nearest Cloudflare data centre.
#          download  GET  /__down?bytes=N     upload  POST /__up
#          ping      GET  /__down?bytes=0     info    GET  /meta
#   ls : a LibreSpeed server (public list, or your own).
#          download  GET  garbage.php?ckSize=N   (N x 1 MiB of random data)
#          upload    POST empty.php              ping  GET empty.php
#          info      GET  getIP.php?isp          (paths come from the server list)
PROV=cf
LS_NAME=""; LS_DL=""; LS_UL=""; LS_PING=""; LS_IP=""
SCAN_CURL=(-s --http1.1 -A "speedtest.sh/$VERSION")

set_curl_common() {
  CURL_COMMON=(-s --http1.1 -H 'Cache-Control: no-store' -A "speedtest.sh/$VERSION")
  # Cloudflare refuses (403) speed-test requests that don't look like they
  # come from its own test page, so send the same Referer that page sends.
  [ $PROV = cf ] && CURL_COMMON+=(-e "$BASE_URL/")
  return 0
}
set_cf() { PROV=cf; set_curl_common; }
set_ls() { # "name<TAB>dl<TAB>ul<TAB>ping<TAB>ip"
  IFS=$'\t' read -r LS_NAME LS_DL LS_UL LS_PING LS_IP <<< "$1"
  PROV=ls; set_curl_common
}
set_curl_common

dl_url() { # bytes extra_query
  if [ $PROV = cf ]; then printf '%s/__down?bytes=%s%s' "$BASE_URL" "$1" "$2"
  else
    local mib=$(( ($1 + 524288) / 1048576 )); [ $mib -lt 1 ] && mib=1
    printf '%s?ckSize=%s%s' "$LS_DL" "$mib" "$2"
  fi
}
ul_url()   { if [ $PROV = cf ]; then printf '%s/__up?u=1%s' "$BASE_URL" "$1"; else printf '%s?u=1%s' "$LS_UL" "$1"; fi; }
ping_url() { if [ $PROV = cf ]; then printf '%s/__down?bytes=0%s' "$BASE_URL" "$1"; else printf '%s?p=1%s' "$LS_PING" "$1"; fi; }
# LibreSpeed servers accept uploads up to 20 MB per request
chunk_max() { if [ $PROV = ls ] && [ "$1" = up ]; then echo 20000000; else echo $MAX_CHUNK; fi; }

# LibreSpeed public servers -> $TMP/ls_scan.txt, sorted by ping:
#   "rtt_ms<TAB>name<TAB>dl<TAB>ul<TAB>ping<TAB>ip"   (rtt 99999 = unreachable)
ls_scan() {
  local js n=0 name dl ul pg ip
  js=$(curl "${SCAN_CURL[@]}" --max-time 10 "$LS_LIST_URL") || { echo "ERR list"; return 1; }
  printf '%s' "$js" | awk '
    function f(s, k,   v) {
      if (!match(s, "\"" k "\"[ ]*:[ ]*\"[^\"]*\"")) return ""
      v = substr(s, RSTART, RLENGTH); sub(/^"[^"]*"[ ]*:[ ]*"/, "", v); sub(/"$/, "", v)
      gsub(/\\\//, "/", v); return v
    }
    function j(b, p) { sub(/\/+$/, "", b); sub(/^\/+/, "", p); return b "/" p }
    BEGIN { RS = "}" }
    {
      srv = f($0, "server"); dl = f($0, "dlURL"); if (srv == "" || dl == "") next
      ul = f($0, "ulURL"); pg = f($0, "pingURL"); ip = f($0, "getIpURL")
      if (ul == "") ul = "empty.php"; if (pg == "") pg = ul; if (ip == "") ip = "getIP.php"
      if (srv ~ /^\/\//) srv = "https:" srv
      printf "%s\t%s\t%s\t%s\t%s\n", f($0, "name"), j(srv, dl), j(srv, ul), j(srv, pg), j(srv, ip)
    }' > "$TMP/ls_list.txt"
  [ -s "$TMP/ls_list.txt" ] || { echo "ERR list"; return 1; }
  # ping every server at once: 3 requests on one connection, keep the best
  while IFS=$'\t' read -r name dl ul pg ip; do
    n=$((n + 1))
    ( curl "${SCAN_CURL[@]}" --max-time 4 -w '%{http_code} %{time_pretransfer} %{time_starttransfer}\n' \
        "$pg?p=[1-3]" 2>/dev/null |
      awk -v l="$name"$'\t'"$dl"$'\t'"$ul"$'\t'"$pg"$'\t'"$ip" '
        $1 ~ /^2/ { r = ($3 - $2) * 1000; if (r > 0 && (b == "" || r < b)) b = r }
        END { printf "%s\t%s\n", (b == "") ? 99999 : sprintf("%.1f", b), l }' > "$TMP/scan_$n.txt" ) &
  done < "$TMP/ls_list.txt"
  wait
  cat "$TMP"/scan_*.txt | sort -t $'\t' -k1,1n > "$TMP/ls_scan.txt"
  rm -f "$TMP"/scan_*.txt
  echo "OK $n"
}

# custom LibreSpeed URL -> "name<TAB>dl<TAB>ul<TAB>ping<TAB>ip" (or "ERR code")
ls_custom() {
  local u=$1 base code=""
  case $u in http://*|https://*) ;; *) u="https://$u" ;; esac
  u=${u%%\?*}; u=${u%/}
  u=${u%/garbage.php}; u=${u%/empty.php}; u=${u%/getIP.php}; u=${u%/index.html}; u=${u%/}
  for base in "$u/backend" "$u"; do
    code=$(curl "${SCAN_CURL[@]}" --max-time 6 -o /dev/null -w '%{http_code}' "$base/empty.php?p=1")
    case $code in
      2*) printf '%s\t%s\t%s\t%s\t%s\n' "${u#*://}" "$base/garbage.php" "$base/empty.php" \
            "$base/empty.php" "$base/getIP.php"; return 0 ;;
    esac
  done
  echo "ERR ${code:-000}"; return 1
}

# Resolve --provider / --server at startup, in the main shell (so the choice
# sticks). On failure sets INIT_ERR and returns 1. $1 = message printer.
init_provider() {
  local out line say=${1:-true}
  INIT_ERR=""
  if [ "$PROVIDER" = cloudflare ]; then set_cf; return 0; fi
  if [ -n "$LS_SERVER_URL" ]; then
    $say "CHECKING LIBRESPEED SERVER"
    out=$(ls_custom "$LS_SERVER_URL") || { INIT_ERR="no LibreSpeed backend at $LS_SERVER_URL ($out)"; return 1; }
    set_ls "$out"; return 0
  fi
  $say "FINDING NEAREST LIBRESPEED SERVER"
  out=$(ls_scan) || { INIT_ERR="could not load the LibreSpeed server list"; return 1; }
  line=$(head -1 "$TMP/ls_scan.txt")
  case $line in 99999*|'') INIT_ERR="no public LibreSpeed server answered"; return 1 ;; esac
  set_ls "${line#*$'\t'}"
}
say_line() { ui '  %s%s %s ...%s\n' "$C_AMB" "$BULLET" "$1" "$C_RST"; }

# ------------------------------------------------------------ accounting ---
# Each worker log: line 1 "S <epoch start>", then one line per finished
# request: "code bytes time_total time_pretransfer time_starttransfer".
# Requests on one connection run back to back, so a running sum of
# time_total places every request on the wall clock. Bytes of a request are
# spread evenly over its data phase; a request crossing the window start is
# counted pro rata. Per-stream rate = bytes in [from, last end] / duration;
# streams run concurrently, so the total is the sum of stream rates.
#   mode=live : window = trailing `win` seconds of each stream
#   mode=final: window starts at `warm` (slow start dropped)
# A refused request (e.g. HTTP 429) leaves the connection idle. That pause is
# an artifact of the server, not of your line, so its time is taken out of
# the stream's measurement window.
AWK_RATE='
FNR == 1 { if ($1 == "S") { w++; t0[w] = $2 + 0; cum = 0; n[w] = 0; m[w] = 0 }; next }
NF >= 5 {
  code = $1 + 0; sz = $2 + 0; tot = $3 + 0; pre = $4 + 0; tt = $5 + 0
  s = t0[w] + cum; e = s + tot; cum += tot
  if (code < 200 || code >= 300) {
    errs++; ec[sprintf("%03d", code)]++
    j = ++m[w]; XS[w, j] = s; XE[w, j] = e
    next
  }
  ds = s + (up ? pre : tt); if (ds >= e) ds = s
  k = ++n[w]; S[w, k] = ds; E[w, k] = e; B[w, k] = sz; tb += sz
}
END {
  total = 0
  for (i = 1; i <= w; i++) {
    if (n[i] == 0) continue
    last = E[i, n[i]]; first = S[i, 1]
    from = (mode == "live") ? last - win : warm
    if (from < first) from = first
    if (last - from < 0.25) from = first
    if (last <= from) continue
    bytes = 0
    for (k = 1; k <= n[i]; k++) {
      a = S[i, k]; b = E[i, k]
      if (b <= from) continue
      bytes += (a >= from) ? B[i, k] : B[i, k] * (b - from) / (b - a)
    }
    span = last - from
    for (j = 1; j <= m[i]; j++) {
      a = (XS[i, j] > from) ? XS[i, j] : from
      b = (XE[i, j] < last) ? XE[i, j] : last
      if (b > a) span -= b - a
    }
    if (span > 0.05) total += bytes / span
  }
  mbps = total * 8 / 1e6
  codes = ""
  for (c in ec) codes = codes (codes == "" ? "" : ",") "HTTP_" c "x" ec[c]
  if (codes == "") codes = "-"
  printf "%.3f %d %d %d %d %s\n", mbps, tb, errs, (nowt - start) * 1000, mbps * 10, codes
}'

# Latency log -> "median jitter min samples" (ms). Jitter = mean absolute
# difference between consecutive samples, as most speed tests report it
# (RFC 3550, used by VoIP, smooths the same differences with a running filter).
lat_stats() { # file skip_first_n
  awk -v skip="$2" '
    NR <= skip { next }
    $1 ~ /^2/ {
      rtt = ($3 - $2) * 1000
      if (match($0, /cfRequestDuration;dur=[0-9.]+/)) {
        d = substr($0, RSTART + 22, RLENGTH - 22) + 0
        if (d < rtt) rtt -= d
      }
      if (rtt > 0) printf "%.3f\n", rtt
    }' "$1" > "$TMP/rtt.txt"
  local jit med
  jit=$(awk '{ if (NR > 1) j += ($1 > p) ? $1 - p : p - $1; p = $1 }
             END { if (NR > 1) printf "%.2f", j / (NR - 1); else printf "0" }' "$TMP/rtt.txt")
  med=$(sort -n "$TMP/rtt.txt" | awk '{ a[NR] = $1 }
             END { if (NR == 0) { print "- - - 0"; exit }
                   m = (NR % 2) ? a[(NR + 1) / 2] : (a[NR / 2] + a[NR / 2 + 1]) / 2
                   printf "%.1f %.1f %d", m, a[1], NR }')
  set -- $med
  printf '%s %s %s %s\n' "$1" "$jit" "$2" "$3"
}

# ----------------------------------------------------------------- tasks ---
# -> "site|city|country|client_ip|isp"
get_meta() {
  local m
  if [ $PROV = ls ]; then
    # getIP.php answers {"processedString":"<ip> - <isp>, <country>", ...}
    m=$(curl "${CURL_COMMON[@]}" --max-time 6 "$LS_IP?isp=1" 2>/dev/null)
    local ps ip rest isp
    ps=$(printf '%s' "$m" | sed -n 's/.*"processedString"[[:space:]]*:[[:space:]]*"\([^"]*\)".*/\1/p' | head -1)
    ip=${ps%% - *}; rest=""; [ "$ps" != "$ip" ] && rest=${ps#* - }
    isp=${rest%, *}; isp=${isp% (*}
    printf '%s|%s|%s|%s|%s\n' "LibreSpeed" "$LS_NAME" "" "$ip" "$isp"
    return 0
  fi
  # /meta has the city and ISP; /cdn-cgi/trace is plain "key=value" text and
  # always has the data-centre code, so it backs up anything /meta lacks.
  local colo="" city="" country="" ip="" isp="" t=""
  m=$(curl "${CURL_COMMON[@]}" --max-time 6 "$BASE_URL/meta")
  # string values only: "key": "value" (objects and numbers are skipped)
  jstr() { printf '%s' "$m" | sed -n "s/.*\"$1\"[[:space:]]*:[[:space:]]*\"\([^\"]*\)\".*/\1/p" | head -1; }
  if printf '%s' "$m" | grep -q '"colo"'; then
    colo=$(jstr colo)
    # newer format nests it: "colo": {"iata": "PRG", ...}
    [ -z "$colo" ] && colo=$(printf '%s' "$m" |
      sed -n 's/.*"colo"[[:space:]]*:[[:space:]]*{[^}]*"iata"[[:space:]]*:[[:space:]]*"\([^"]*\)".*/\1/p' | head -1)
    city=$(jstr city); country=$(jstr country); ip=$(jstr clientIp); isp=$(jstr asOrganization)
  fi
  if [ -z "$colo" ] || [ -z "$ip" ]; then
    t=$(curl "${CURL_COMMON[@]}" --max-time 6 "$BASE_URL/cdn-cgi/trace")
    tget() { printf '%s\n' "$t" | sed -n "s/^$1=//p" | head -1; }
    [ -z "$colo" ] && colo=$(tget colo)
    [ -z "$ip" ] && ip=$(tget ip)
    [ -z "$country" ] && country=$(tget loc)
  fi
  [ -n "$colo" ] || return 1
  printf '%s|%s|%s|%s|%s\n' "$colo" "$city" "$country" "$ip" "$isp"
}

measure_ping() {
  curl "${CURL_COMMON[@]}" --max-time 20 -w "%{stderr}$LATFMT" \
    "$(ping_url "&r=[0-$PINGS]")" >/dev/null 2>"$TMP/ping.log"
  lat_stats "$TMP/ping.log" 1   # first request carries connection setup
}

# curl exit code -> short reason (for "no HTTP response" failures)
curl_reason() {
  case $1 in
    6) echo "cannot resolve host" ;;   7) echo "cannot connect" ;;
    28) echo "timed out" ;;            35) echo "TLS handshake failed" ;;
    52) echo "empty reply" ;;          55|56) echo "connection reset" ;;
    60) echo "certificate problem" ;;  *) echo "curl error $1" ;;
  esac
}

# Calibration: grow the request until one takes >0.4 s, then size chunks.
# Prints "chunk_bytes rate_Bps".
probe() { # down|up
  local sz out code got tt tot pre rate=0 dt sizes
  if [ "$1" = up ]; then sizes="100000 1000000 10000000 $(chunk_max up)"
  elif [ $PROV = ls ]; then sizes="1048576 4194304 16777216"   # whole MiB only
  else sizes="100000 1000000 10000000 $MAX_CHUNK"; fi
  for sz in $sizes; do
    if [ "$1" = up ]; then
      head -c "$sz" "$TMP/rand.bin" > "$TMP/probe.bin"
      out=$(curl "${CURL_COMMON[@]}" --max-time 15 -o /dev/null -H 'Expect:' \
            -H 'Content-Type: application/octet-stream' --data-binary "@$TMP/probe.bin" \
            -w '%{http_code} %{size_upload} %{time_pretransfer} %{time_total}' "$(ul_url)")
    else
      out=$(curl "${CURL_COMMON[@]}" --max-time 15 -o /dev/null \
            -w '%{http_code} %{size_download} %{time_starttransfer} %{time_total}' "$(dl_url "$sz")")
    fi
    local rc=$?
    read -r code got pre tot <<< "$out"
    case "$code" in
      2*) ;;
      000|'') echo "ERR $(curl_reason $rc)"; return 1 ;;   # no HTTP response at all
      *) echo "ERR HTTP $code"; return 1 ;;
    esac
    dt=$(awk -v a="$pre" -v b="$tot" 'BEGIN { printf "%.4f", b - a }')
    rate=$(awk -v g="$got" -v d="$dt" 'BEGIN { if (d <= 0) d = 0.001; printf "%.0f", g / d }')
    awk -v d="$dt" 'BEGIN { exit !(d > 0.4) }' && break
  done
  chunk_for "$rate" "$1"
}

# chunk size for a total rate in bytes/s, so each stream's request lasts
# about CHUNK_SECS. LibreSpeed downloads come in whole MiB.
chunk_for() { # rate_Bps down|up
  local mib=0; [ $PROV = ls ] && [ "$2" = down ] && mib=1
  awk -v r="$1" -v n="$STREAMS" -v t="$CHUNK_SECS" -v lo=$MIN_CHUNK -v hi="$(chunk_max "$2")" -v mib=$mib \
    'BEGIN { c = r * t / n; if (c < lo) c = lo; if (c > hi) c = hi
             if (mib) { c = int(c / 1048576 + 0.5); if (c < 1) c = 1; c *= 1048576 }
             printf "%d %d\n", c, r }'
}

# Launch the parallel transfer streams; each logs to w_<n>.log.
start_workers() { # down|up chunk_bytes
  local i=1 log
  rm -f "$TMP"/w_*.log
  while [ $i -le "$STREAMS" ]; do
    log="$TMP/w_$i.log"
    echo "S $(now)" > "$log"
    if [ "$1" = up ]; then
      curl "${CURL_COMMON[@]}" -H 'Expect:' -H 'Content-Type: application/octet-stream' \
        --data-binary "@$TMP/chunk.bin" -w "$XFERFMT_UP" \
        "$(ul_url "&s=$i&r=[1-1000000]")" >/dev/null 2>>"$log" &
    else
      curl "${CURL_COMMON[@]}" -w "$XFERFMT_DN" \
        "$(dl_url "$2" "&s=$i&r=[1-1000000]")" >/dev/null 2>>"$log" &
    fi
    PIDS+=($!)
    i=$((i + 1))
  done
}

rate_stats() { # live|final up(0|1) start_float [warm_float] -> AWK_RATE line
  awk -v mode="$1" -v win=2 -v up="$2" -v start="$3" -v warm="${4:-0}" -v nowt="$(now)" \
      "$AWK_RATE" "$TMP"/w_*.log
}

warm_point() { # start_float -> start + max(WARM_MIN, WARM_FRAC of the test)
  awk -v s="$1" -v d="$DURATION" -v m="$WARM_MIN" -v f="$WARM_FRAC" \
    'BEGIN { w = d * f; if (w < m) w = m; printf "%.6f", s + w }'
}

# =============================================================== ONCE ======

# Run a command in the background with a spinner; its stdout ends in TASK_OUT.
task() { # message cmd...
  local msg=$1 i=0 pid; shift
  "$@" > "$TMP/task.out" 2>/dev/null &
  pid=$!
  if [ $LIVE = 1 ]; then
    while kill -0 $pid 2>/dev/null; do
      ui '\r\033[K  %s%s%s %s%s%s' "$C_AMB" "${SPIN[$((i % 4))]}" "$C_RST" "$C_G" "$msg" "$C_RST"
      i=$((i + 1)); sleep 0.1
    done
    ui '\r\033[K'
  fi
  wait $pid
  TASK_RC=$?
  TASK_OUT=$(cat "$TMP/task.out")
}

kv() { # label value [extra]
  local dots; dots=$(rep '.' $((14 - ${#1})))
  ui '  %s>%s %s%s %s%s %s%s%s %s%s%s\n' "$C_HI" "$C_RST" "$C_G" "$1" "$C_DIM" "$dots" \
     "$C_HI" "$2" "$C_RST" "$C_DIM" "${3:-}" "$C_RST"
}

type_out() { # retro typewriter
  local s=$1 i=0
  if [ $LIVE = 1 ]; then
    while [ $i -lt ${#s} ]; do ui '%s' "${s:$i:1}"; i=$((i + 1)); sleep 0.012; done
  else
    ui '%s' "$s"
  fi
}

banner() {
  local l=(
    '   ____  ____  _____ _____ ____    _____ _____ ____ _____ '
    '  / ___||  _ \| ____| ____|  _ \  |_   _| ____/ ___|_   _|'
    '  \___ \| |_) |  _| |  _| | | | |   | | |  _| \___ \ | |  '
    '   ___) |  __/| |___| |___| |_| |   | | | |___ ___) || |  '
    '  |____/|_|   |_____|_____|____/    |_| |_____|____/ |_|  '
  )
  local i
  ui '\n'
  for i in 0 1 2 3 4; do ui '%s%s%s\n' "${BANNER_COLORS[$i]}" "${l[$i]}" "$C_RST"; done
  ui '  %s%s%s\n' "$C_DIM" "$(rep "$BX_M" 57)" "$C_RST"
  ui '  %sv%s %s download %s upload %s latency %s %s x %ds%s\n\n' \
     "$C_DIM" "$VERSION" "$DOT" "$DOT" "$DOT" "$DOT" "$(plural "$STREAMS" stream)" "$DURATION" "$C_RST"
}

spark() { # prints sparkline of SAMP
  local n=${#SAMP[@]} st=0 max=1 s="" i v
  [ $n -gt $SPARKW ] && st=$((n - SPARKW))
  i=$st; while [ $i -lt $n ]; do v=${SAMP[$i]}; [ "$v" -gt $max ] && max=$v; i=$((i + 1)); done
  i=$st
  while [ $i -lt $n ]; do
    v=$((SAMP[$i] * 7 / max))
    if [ $COLOR = 1 ]; then s="$s"$'\033[38;5;'"${SPARK_COL[$v]}m${SPARK[$v]}"
    else s="$s${SPARK[$v]}"; fi
    i=$((i + 1))
  done
  printf '%s%s%s' "$s" "$C_RST" "$(rep ' ' $((SPARKW - n + st)))"   # fixed width
}

# Progress bar: every filled cell gets its own colour from the gradient, the
# leading edge glows white while the test runs, empty cells stay dark.
bar() { # filled grad_name running
  local f=$1 i=0 s="" g c
  if [ $COLOR = 0 ]; then
    printf '%s%s' "$(rep "$FULL" "$f")" "$(rep "$EMPTY" $((BARW - f)))"; return
  fi
  eval "g=(\"\${$2[@]}\")"
  while [ $i -lt $BARW ]; do
    if [ $i -lt "$f" ]; then
      c=${g[$((i * ${#g[@]} / BARW))]}
      if [ -n "$3" ] && [ $i = $((f - 1)) ]; then s="$s"$'\033[1;38;5;231m'"$FULL"
      else s="$s"$'\033[38;5;'"${c}m$FULL"; fi
    else
      s="$s"$'\033[38;5;238m'"$EMPTY"
    fi
    i=$((i + 1))
  done
  printf '%s%s' "$s" "$C_RST"
}

draw() { # arrow label mbps el_ms grad_name [final]
  local f=$(( $4 * BARW / (DURATION * 1000) )) running=1
  [ $f -gt $BARW ] && f=$BARW
  [ -n "${6:-}" ] && { f=$BARW; running=; }
  local secs="$(( $4 / 1000 )).$(( ($4 % 1000) / 100 ))s"
  [ -n "${6:-}" ] && secs="     "
  ui '\r\033[K  %s%s %-9s%s %s%s%s%s%s%s%s %s%9.2f%s %sMbps%s  %s %s%s%s' \
     "$C_AMB" "$1" "$2" "$C_RST" \
     "$C_DIM" "$LCAP" "$C_RST" "$(bar $f "$5" "$running")" "$C_DIM" "$RCAP" "$C_RST" \
     "$C_HI" "$3" "$C_RST" "$C_G" "$C_RST" \
     "$(spark)" "$C_DIM" "$secs" "$C_RST"
}

run_test() { # down|up chunk_bytes
  local kind=$1 chunk=$2 up=0 arrow=$DN label=DOWNLOAD grad=GRAD_DN
  [ "$kind" = up ] && { up=1; arrow=$UPA; label=UPLOAD; grad=GRAD_UP; }
  : > "$TMP/lat_$kind.log"
  rm -f "$TMP/pinger.stop"
  SAMP=()

  local start; start=$(now)
  start_workers "$kind" "$chunk"

  # loaded latency: a fresh request every ~0.4 s while the pipe is full
  local pu; pu=$(ping_url)
  ( while [ ! -f "$TMP/pinger.stop" ]; do
      curl "${CURL_COMMON[@]}" --max-time 5 -o /dev/null -w "$LATFMT" \
        "$pu" >> "$TMP/lat_$kind.log" 2>/dev/null
      sleep 0.4
    done ) &
  PINGER=$!

  local stats mbps tb errs el=0 m10 codes frame=0
  while :; do
    sleep 0.2
    stats=$(rate_stats live $up "$start")
    read -r mbps tb errs el m10 codes <<< "$stats"
    frame=$((frame + 1))
    [ $((frame % 2)) = 0 ] && [ "$tb" -gt 0 ] && SAMP+=("$m10")
    [ $LIVE = 1 ] && draw "$arrow" "$label" "$mbps" "$el" "$grad"
    [ "$el" -ge $((DURATION * 1000)) ] && break
  done
  stop_workers
  stop_pinger

  stats=$(rate_stats final $up "$start" "$(warm_point "$start")")
  read -r mbps tb errs el m10 codes <<< "$stats"

  local lat; lat=$(lat_stats "$TMP/lat_$kind.log" 0)
  set -- $lat
  local lmed=$1

  if [ $LIVE = 1 ]; then draw "$arrow" "$label" "$mbps" "$el" "$grad" final; ui '\n'
  else ui '  %s %-8s %9.2f Mbps\n' "$arrow" "$label" "$mbps"; fi
  local note=""
  [ "$errs" -gt 0 ] && note="  ${C_RED}$errs failed requests ($codes)${C_RST}"
  ui '  %s            loaded latency %s ms %s %s MB moved %s chunk %s MB%s%s\n\n' "$C_DIM" "$lmed" "$DOT" \
     "$(awk -v b="$tb" 'BEGIN { printf "%.0f", b / 1e6 }')" "$DOT" \
     "$(awk -v b="$chunk" 'BEGIN { printf "%.2g", b / 1e6 }')" "$C_RST" "$note"

  RES_MBPS=$mbps; RES_LAT=$lmed; RES_BYTES=$tb; RES_ERRS=$errs
}

verdict() { # download mbps
  awk -v d="$1" 'BEGIN {
    if (d < 5)        print "SLOW       basic browsing and email"
    else if (d < 25)  print "OK         HD streaming on one screen"
    else if (d < 100) print "FAST       4K streaming, video calls"
    else if (d < 500) print "VERY FAST  several 4K streams at once"
    else              print "BLAZING    gigabit class"
  }'
}

summary() {
  local w=50 line
  line=$(rep "$BX_H" $w)
  rowc() { # colored row: plain-text width is computed from $2
    local pad=$(( w - 2 - ${#2} ))
    ui '  %s%s%s %s%*s %s%s%s\n' "$C_DIM" "$BX_V" "$C_RST" "$1" $pad "" "$C_DIM" "$BX_V" "$C_RST"
  }
  ui '  %s%s%s%s%s\n' "$C_DIM" "$BX_TL" "$line" "$BX_TR" "$C_RST"
  local hdr; hdr=$(printf 'RESULTS %*s' $((w - 10)) "$(date '+%Y-%m-%d %H:%M')")
  rowc "${C_AMB}RESULTS${C_RST}${C_DIM}${hdr#RESULTS}${C_RST}" "$hdr"
  ui '  %s%s%s%s%s\n' "$C_DIM" "$BX_ML" "$(rep "$BX_M" $w)" "$BX_MR" "$C_RST"
  local t
  t=$(printf 'PING      %8s ms     JITTER %6s ms' "$PING_MED" "$PING_JIT")
  rowc "${C_G}PING${C_RST}      ${C_HI}$(printf '%8s' "$PING_MED")${C_RST} ms     ${C_G}JITTER${C_RST} ${C_HI}$(printf '%6s' "$PING_JIT")${C_RST} ms" "$t"
  if [ $DO_DOWN = 1 ]; then
    t=$(printf 'DOWNLOAD  %8.2f Mbps' "$DOWN_MBPS")
    rowc "${C_G}DOWNLOAD${C_RST}  ${C_HI}$(printf '%8.2f' "$DOWN_MBPS")${C_RST} Mbps" "$t"
  fi
  if [ $DO_UP = 1 ]; then
    t=$(printf 'UPLOAD    %8.2f Mbps' "$UP_MBPS")
    rowc "${C_G}UPLOAD${C_RST}    ${C_HI}$(printf '%8.2f' "$UP_MBPS")${C_RST} Mbps" "$t"
  fi
  if [ $DO_DOWN = 1 ]; then
    ui '  %s%s%s%s%s\n' "$C_DIM" "$BX_ML" "$(rep "$BX_M" $w)" "$BX_MR" "$C_RST"
    t=$(verdict "$DOWN_MBPS")
    rowc "${C_AMB}${t%%  *}${C_RST}  ${C_DIM}${t#*  }${C_RST}" "$t"
  fi
  ui '  %s%s%s%s%s\n\n' "$C_DIM" "$BX_BL" "$line" "$BX_BR" "$C_RST"
}

json_str() { printf '"%s"' "$(printf '%s' "$1" | sed 's/\\/\\\\/g; s/"/\\"/g')"; }
json_num() { case "$1" in ''|-) printf 'null' ;; *) printf '%s' "$1" ;; esac; }

run_once() {
  [ $LIVE = 1 ] && ui '\033[?25l'
  banner
  ui '  %s' "$C_DIM"; type_out "READY. RUN \"SPEEDTEST\""; ui '%s\n\n' "$C_RST"

  init_provider say_line || die "$INIT_ERR"
  task "LOCATING SERVER" get_meta
  [ $TASK_RC = 0 ] && [ -n "$TASK_OUT" ] || die "cannot reach $BASE_URL - check your connection"
  IFS='|' read -r COLO CITY COUNTRY CLIENT_IP ISP <<< "$TASK_OUT"
  local loc="$CITY"; [ -n "$COUNTRY" ] && loc="${loc:+$loc, }$COUNTRY"
  if [ $PROV = cf ]; then kv "SERVER" "Cloudflare $COLO" "${loc:+($loc)}"; SITE="Cloudflare $COLO"
  else kv "SERVER" "LibreSpeed" "$LS_NAME"; SITE="LibreSpeed $LS_NAME"; fi
  kv "CLIENT" "${ISP:-unknown ISP}" "${CLIENT_IP:+($CLIENT_IP)}"

  task "PINGING" measure_ping
  read -r PING_MED PING_JIT PING_MIN PING_N <<< "$TASK_OUT"
  [ "$PING_N" = 0 ] && die "latency test failed - is $BASE_URL reachable?"
  kv "PING" "$PING_MED ms" "jitter $PING_JIT ms $DOT min $PING_MIN ms $DOT $PING_N samples"
  ui '\n'

  DOWN_MBPS=; UP_MBPS=; DOWN_LAT=; UP_LAT=
  if [ $DO_DOWN = 1 ]; then
    task "CALIBRATING DOWNLOAD" probe down
    case "$TASK_OUT" in ERR*|'') die "download calibration failed - ${TASK_OUT#ERR }" ;; esac
    run_test down "${TASK_OUT%% *}"
    DOWN_MBPS=$RES_MBPS; DOWN_LAT=$RES_LAT
  fi
  if [ $DO_UP = 1 ]; then
    head -c $MAX_CHUNK /dev/urandom > "$TMP/rand.bin"   # incompressible payload
    task "CALIBRATING UPLOAD" probe up
    case "$TASK_OUT" in ERR*|'') die "upload calibration failed - ${TASK_OUT#ERR }" ;; esac
    head -c "${TASK_OUT%% *}" "$TMP/rand.bin" > "$TMP/chunk.bin"
    run_test up "${TASK_OUT%% *}"
    UP_MBPS=$RES_MBPS; UP_LAT=$RES_LAT
  fi

  summary

  # one history row for this run (interval 0: a single point in time)
  if [ "$HIST_ON" = 1 ]; then
    local nd=0 nu=0; [ -n "$DOWN_MBPS" ] && nd=1; [ -n "$UP_MBPS" ] && nu=1
    if hist_write 0 "$DOWN_MBPS" "$UP_MBPS" "$PING_MED" "$PING_JIT" "$DOWN_LAT" "$UP_LAT" $nd $nu; then
      ui '  %shistory: row added to %s%s\n\n' "$C_DIM" "$HIST_FILE" "$C_RST"
    else
      ui '  %s%s%s\n\n' "$C_RED" "$HIST_ERR" "$C_RST"
    fi
  fi

  if [ $JSON = 1 ]; then
    local pname=cloudflare; [ $PROV = ls ] && pname=librespeed
    printf '{"timestamp":%s,"server":{"provider":"%s","colo":%s,"city":%s,"country":%s},' \
      "$(json_str "$(date -u '+%Y-%m-%dT%H:%M:%SZ')")" "$pname" "$(json_str "$COLO")" "$(json_str "$CITY")" "$(json_str "$COUNTRY")"
    printf '"client":{"ip":%s,"isp":%s},' "$(json_str "$CLIENT_IP")" "$(json_str "$ISP")"
    printf '"ping_ms":%s,"jitter_ms":%s,"ping_min_ms":%s,' "$(json_num "$PING_MED")" "$(json_num "$PING_JIT")" "$(json_num "$PING_MIN")"
    printf '"download_mbps":%s,"upload_mbps":%s,' "$(json_num "$DOWN_MBPS")" "$(json_num "$UP_MBPS")"
    printf '"download_loaded_latency_ms":%s,"upload_loaded_latency_ms":%s,' "$(json_num "$DOWN_LAT")" "$(json_num "$UP_LAT")"
    printf '"streams":%d,"duration_s":%d}\n' "$STREAMS" "$DURATION"
  fi
}

# ============================================================ MONITOR ======
#
# Sampling: download burst, pause, upload burst, pause, ... forever. The pause
# is sized so the line is loaded only DUTY% of the time. Each burst drops its
# first second (TCP ramp-up) and uses short requests (~0.75 s per stream) so
# even a 5 s burst yields a solid measurement.
#
# Layouts, picked from the terminal size each frame (largest that fits):
#   A  2 columns, big digits      >= 63 x 22
#   B  1 column,  big digits      >= 32 x 36
#   C  2 columns, compact panels  >= 51 x 14
#   D  1 column,  compact panels  >= 28 x 22
#   E  mini: 4-5 plain lines      >= 20 x 4

# 3x5 pixel font for the big readouts ('#' = lit pixel). d = '.', m = '-'.
FONT_0=('###' '# #' '# #' '# #' '###')
FONT_1=(' # ' '## ' ' # ' ' # ' '###')
FONT_2=('###' '  #' '###' '#  ' '###')
FONT_3=('###' '  #' ' ##' '  #' '###')
FONT_4=('# #' '# #' '###' '  #' '  #')
FONT_5=('###' '#  ' '###' '  #' '###')
FONT_6=('###' '#  ' '###' '# #' '###')
FONT_7=('###' '  #' '  #' '  #' '  #')
FONT_8=('###' '# #' '###' '# #' '###')
FONT_9=('###' '# #' '###' '  #' '###')
FONT_d=(' ' ' ' ' ' ' ' '#')
FONT_m=('   ' '   ' '###' '   ' '   ')

SP=$(rep ' ' 400)
H2=$(rep "$BX_H" 400)
ACC_DN=39; ACC_UP=208; ACC_LAT=41

# --- line builder: L = coloured text, LW = its visible width ---
la() { L="$L$1$2"; [ -n "$1" ] && L="$L$C_RST"; LW=$((LW + ${#2})); }   # append
lf() { local r=$((PWID - 2 - LW)); [ $r -gt 0 ] && la "$1" "${2:0:$r}"; return 0; } # append, clipped to box
lseg() { [ $((LW + ${#2})) -le "$3" ] || return 1; la "$1" "$2"; }      # append only if it fits in $3
lkv() { # label value unit maxw: label+value+unit go in together or not at all
  [ $((LW + ${#1} + ${#2} + ${#3})) -le "$4" ] || return 1
  la "$C_G" "$1"; la "$C_HI" "$2"; la "$C_G" "$3"
}
lpad() { local n=$(( $1 - LW )); [ $n -gt 0 ] && { L="$L${SP:0:$n}"; LW=$1; }; return 0; }
rb() { L="${CSI}38;5;${PACC}m$BX_V$C_RST "; LW=2; }                      # box row begin
re() { lpad $((PWID - 2)); L="$L ${CSI}38;5;${PACC}m$BX_V$C_RST"; P+=("$L"); } # box row end
box_top() { # title
  L="${CSI}38;5;${PACC}m$BX_TL$BX_H"; LW=2
  la "${CSI}1;38;5;${PACC}m" " $1 "
  local n=$((PWID - LW - 1))
  L="$L${CSI}38;5;${PACC}m${H2:0:$n}$BX_TR$C_RST"; P+=("$L")
}
box_bot() { P+=("${CSI}38;5;${PACC}m$BX_BL${H2:0:$((PWID - 2))}$BX_BR$C_RST"); }

ago() { # seconds -> "42s" / "3m" / "2h"
  if [ "$1" -lt 60 ]; then printf '%ss' "$1"
  elif [ "$1" -lt 3600 ]; then printf '%sm' $(($1 / 60))
  else printf '%sh' $(($1 / 3600)); fi
}
mmss() { printf '%d:%02d' $(($1 / 60)) $(($1 % 60)); }

# tick labels for a log gauge of width bw (+ caps), cached
ticks() { # gmax bw
  local key="$1:$2"
  if [ "$TICK_KEY" != "$key" ]; then
    TICK_STR=$(awk -v m="$1" -v bw="$2" 'BEGIN {
      w = bw + 2; for (i = 1; i <= w; i++) c[i] = " "
      for (d = 1; d <= m; d *= 10) {
        lab = (d < 1000) ? d "" : (d / 1000) "G"
        p = 2 + int(log(d) / log(m) * (bw - 1))
        if (p + length(lab) - 1 > w) p = w - length(lab) + 1
        for (k = 1; k <= length(lab); k++) c[p + k - 1] = substr(lab, k, 1)
      }
      s = ""; for (i = 1; i <= w; i++) s = s c[i]; printf "%s", s }')
    TICK_KEY=$key
  fi
  TICKS=$TICK_STR
}

# Select direction: sets G (gradient), PACC, TITLE, VS (value text), FRAC
# (gauge fill, parts per million), GMAX, ON, LIVE_D, CAL_D, LMS, CLK, ST2,
# ST3, ST3C, ARROW
dir_vars() { # dn|up
  if [ $1 = dn ]; then
    G=("${GRAD_DN[@]}"); PACC=$ACC_DN; ARROW=$DN; TITLE="$DN DOWNLOAD"
    VS=$V_DN; FRAC=$F_DN; GMAX=$GM_DN; ON=$DO_DOWN
    LMS=$DN_LASTMS; CLK=$DN_CLOCK; ST2=$DN_STATS; ST3=$DN_NOTE; ST3C=$DN_NOTEC
  else
    G=("${GRAD_UP[@]}"); PACC=$ACC_UP; ARROW=$UPA; TITLE="$UPA UPLOAD"
    VS=$V_UP; FRAC=$F_UP; GMAX=$GM_UP; ON=$DO_UP
    LMS=$UP_LASTMS; CLK=$UP_CLOCK; ST2=$UP_STATS; ST3=$UP_NOTE; ST3C=$UP_NOTEC
  fi
  if [ $1 = dn ] && [ ${#ST2} -gt $((IW)) ]; then ST2="MIN/AVG/MAX $DN_STATSS"
  elif [ $1 = up ] && [ ${#ST2} -gt $((IW)) ]; then ST2="MIN/AVG/MAX $UP_STATSS"; fi
  [ ${#ST2} -gt $IW ] && ST2=${ST2#MIN/AVG/MAX }
  LIVE_D=0; CAL_D=0
  [ "$PHASE" = $1 ] && LIVE_D=1
  [ "$PHASE" = cal_$1 ] && CAL_D=1
  DIR=$1
}

# heights (0-7) of one wave period; shifted by the frame counter it travels
WAVE=(0 0 1 2 4 6 7 7 6 4 2 1 0 0 0 0)

# gauge: log scale, gradient fill with 1/8-cell precision, glowing tip.
# While calibrating it shows a travelling wave instead.
gauge() { # bw  (uses G, FRAC, LIVE_D, CAL_D) -> appends bw+2 cells to L
  local bw=$1 gl=${#G[@]} pos8 full part i=0 c lv
  L="$L${CSI}38;5;240m$LCAP"
  if [ "$CAL_D" = 1 ]; then
    while [ $i -lt $bw ]; do
      lv=${WAVE[$(( (i + FRAME) % 16 ))]}
      L="$L${CSI}38;5;${G[$((i * gl / bw))]}m${SPARK[$lv]}"
      i=$((i + 1))
    done
    L="$L${CSI}38;5;240m$RCAP$C_RST"; LW=$((LW + bw + 2)); return
  fi
  pos8=$(( FRAC * bw * 8 / 1000000 )); [ "$FRAC" -gt 0 ] && [ $pos8 -lt 1 ] && pos8=1
  full=$((pos8 / 8)); part=$((pos8 % 8))
  while [ $i -lt $bw ]; do
    c=${G[$((i * gl / bw))]}
    if [ $i -lt $full ]; then
      [ $LIVE_D = 1 ] && [ $part = 0 ] && [ $i = $((full - 1)) ] && c=231
      L="$L${CSI}38;5;${c}m$FULL"
    elif [ $i = $full ] && [ $part -gt 0 ]; then
      [ $LIVE_D = 1 ] && c=231
      L="$L${CSI}38;5;${c}m${PART[$((part - 1))]}"
    else
      L="$L${CSI}38;5;236m$EMPTY"
    fi
    i=$((i + 1))
  done
  L="$L${CSI}38;5;240m$RCAP$C_RST"; LW=$((LW + bw + 2))
}

# the value as bold text, one gradient colour per character
value_text() {
  local i=0 n=${#VS} gl=${#G[@]} c
  while [ $i -lt $n ]; do
    if [ "$VS" = "---" ]; then c=238; else c=${G[$((i * gl / n))]}; fi
    L="$L${CSI}1;38;5;${c}m${VS:$i:1}"; i=$((i + 1))
  done
  L="$L$C_RST"; LW=$((LW + n))
}

if [ $UNICODE = 1 ]; then PB_ON='━'; PB_OFF='─'; else PB_ON='='; PB_OFF='-'; fi

# thin progress bar: done part in the gradient with a bright head, rest dim
pbar() { # done_permille width [dim]
  local w=$2 f=$(( $1 * $2 / 1000 )) i=0 gl=${#G[@]} c
  [ $f -gt $w ] && f=$w
  while [ $i -lt $w ]; do
    if [ $i -lt $f ]; then
      if [ -n "${3:-}" ]; then c=240; elif [ $i = $((f - 1)) ]; then c=231; else c=${G[$((i * gl / w))]}; fi
      L="$L${CSI}38;5;${c}m$PB_ON"
    else
      L="$L${CSI}38;5;237m$PB_OFF"
    fi
    i=$((i + 1))
  done
  L="$L$C_RST"; LW=$((LW + w))
}

status_line() { # inside a box row
  local room w
  if [ $LIVE_D = 1 ]; then
    if [ $((FRAME % 4)) -lt 2 ]; then la "${CSI}1;38;5;196m" "$BULLET"; else la "${CSI}38;5;52m" "$BULLET"; fi
    lf "${CSI}1;38;5;${PACC}m" " MEASURING "
    # burst progress bar, then the elapsed time
    room=$((PWID - 2 - LW - 6)); w=$room; [ $w -gt 24 ] && w=24
    [ $w -ge 4 ] && pbar $(( TEST_EL * 1000 / (DURATION * 1000) )) $w
    lf "$C_G" " $(( TEST_EL / 1000 )).$(( (TEST_EL % 1000) / 100 ))s"
  elif [ $CAL_D = 1 ]; then
    la "$C_AMB" "${SPIN[$((FRAME % 4))]}"
    lf "${CSI}1;38;5;${PACC}m" " CALIBRATING"
  else
    if [ "$LMS" -gt 0 ]; then lf "$C_G" "LAST $CLK"; else lf "$C_DIM" "WAITING"; fi
    if [ "$PHASE" = gap ] && [ "$NEXT_DIR" = $DIR ]; then
      lf "$C_AMB" " $DOT NEXT $(mmss $(( (NEXTMS - NOWMS + 999) / 1000 ))) "
      # countdown bar filling up towards the next burst
      room=$((PWID - 2 - LW)); w=$room; [ $w -gt 16 ] && w=16
      if [ $w -ge 4 ] && [ "$GAP_MS" -gt 0 ]; then
        local left=$((NEXTMS - NOWMS)); [ $left -lt 0 ] && left=0
        pbar $(( (GAP_MS - left) * 1000 / GAP_MS )) $w dim
      fi
    elif [ "$LMS" -gt 0 ]; then
      lf "$C_DIM" " $DOT $(ago $(( (NOWMS - LMS) / 1000 ))) ago"
    fi
  fi
}

panel() { # dn|up big|compact -> P (lines PW wide)
  local style=$2 r i ch nm pix j gx tw lp c gl
  dir_vars $1
  PWID=$PW; P=()
  box_top "$TITLE"
  if [ $ON = 0 ]; then
    rb; lf "${CSI}38;5;240m" "disabled"; re
    r=2; local h=8; [ $style = big ] && h=15
    while [ $r -lt $((h - 1)) ]; do rb; re; r=$((r + 1)); done
    box_bot; return
  fi
  if [ $style = big ]; then
    rb; re
    # big digits, coloured column by column along the gradient
    gl=${#G[@]}; tw=0; i=0
    while [ $i -lt ${#VS} ]; do [ "${VS:$i:1}" = . ] && tw=$((tw + 1)) || tw=$((tw + 3)); i=$((i + 1)); done
    tw=$((tw + ${#VS} - 1))
    lp=$(( (IW - tw - 5) / 2 )); [ $lp -lt 0 ] && lp=0
    r=0
    while [ $r -lt 5 ]; do
      rb; lpad $((2 + lp)); gx=0; i=0
      while [ $i -lt ${#VS} ]; do
        ch=${VS:$i:1}
        case $ch in .) nm=d ;; -) nm=m ;; *) nm=$ch ;; esac
        eval "pix=\${FONT_$nm[$r]}"
        j=0
        while [ $j -lt ${#pix} ]; do
          if [ "${pix:$j:1}" = '#' ]; then
            if [ "$VS" = "---" ]; then c=238; else c=${G[$((gx * gl / tw))]}; fi
            L="$L${CSI}38;5;${c}m$PIX"
          else
            L="$L "
          fi
          LW=$((LW + 1)); gx=$((gx + 1)); j=$((j + 1))
        done
        i=$((i + 1))
        [ $i -lt ${#VS} ] && { L="$L "; LW=$((LW + 1)); gx=$((gx + 1)); }
      done
      L="$L$C_RST"
      [ $r = 4 ] && la "$C_G" " Mbps"
      re; r=$((r + 1))
    done
    rb; re
  else
    rb; value_text; la "$C_G" " Mbps"; re
  fi
  rb; gauge $BW; re
  ticks "$GMAX" $BW
  rb; la "${CSI}38;5;242m" "$TICKS"; re
  [ $style = big ] && { rb; re; }
  rb; status_line; re
  rb; lf "$C_DIM" "$ST2"; re
  rb; lf "$ST3C" "$ST3"; re
  box_bot
}

latency_panel() { # -> P (LPW wide)
  PACC=$ACC_LAT; PWID=$LPW; P=()
  local med jit mn n w=$((LPW - 2))
  read -r med jit mn n _ <<< "$LAT_LINE"
  box_top "$BULLET LATENCY"
  rb
  lkv "PING " "$med" " ms" $w && lkv "   JITTER " "$jit" " ms" $w && lkv "   MIN " "$mn" " ms" $w
  re
  rb; L="$L$LAT_SPARK$C_RST"; LW=$((LW + ${LAT_SPARKW:-0})); re
  box_bot
}

header_line() { # width -> L
  local w=$1 info
  L=" "; LW=1
  if [ $UNICODE = 1 ] && [ $w -ge 44 ]; then
    la "${CSI}38;5;22m" "░▒▓"; la "${CSI}1;38;5;46m" " SPEEDTEST MONITOR "; la "${CSI}38;5;22m" "▓▒░"
  else
    la "${CSI}1;38;5;46m" "SPEEDTEST"
  fi
  # whole segments only, so nothing is cut mid-word; leave 10 cols for the clock
  local room=$((w - 10))
  lseg "$C_DIM" "  $SITE_TAG" $room && { [ -z "$LOCS" ] || lseg "$C_DIM" " $DOT $LOCS" $room; } &&
    { [ -z "$ISP" ] || lseg "$C_DIM" " $DOT $ISP" $room; }
  if [ $((w - LW)) -ge 9 ]; then lpad $((w - 8)); la "$C_HI" "$(date +%H:%M:%S)"; fi
}

footer_line() { # width -> L ; segments are dropped from the end when narrow
  local w=$1 arrow
  L=" "; LW=1
  [ "$NEXT_DIR" = up ] && arrow=$UPA || arrow=$DN
  case $PHASE in
    gap)    lseg "$C_G" "NEXT $arrow " $w; lseg "$C_HI" "$(mmss $(( (NEXTMS - NOWMS + 999) / 1000 )))" $w ;;
    cal_*)  lseg "$C_AMB" "CALIBRATING" $w ;;
    dn)     lseg "${CSI}1;38;5;${ACC_DN}m" "$DN SAMPLING" $w ;;
    up)     lseg "${CSI}1;38;5;${ACC_UP}m" "$UPA SAMPLING" $w ;;
  esac
  lkv "  DATA " "$DATA_S" "" $w || return 0
  [ "$RATE_S" != "-" ] && { lseg "$C_DIM" " (~$RATE_S/h)" $w || return 0; }
  if [ $((LW + 41)) -le $w ]; then
    la "$C_G" "  "; la "$C_AMB" "[t]"; la "$C_DIM" " now "; la "$C_AMB" "[p]"; la "$C_DIM" " server "
    la "$C_AMB" "[h]"; la "$C_DIM" " history "; la "$C_AMB" "[q]"; la "$C_DIM" " quit"
  elif [ $((LW + 13)) -le $w ]; then
    la "$C_G" "  "; la "$C_AMB" "[p]"; la "" " "; la "$C_AMB" "[h]"; la "" " "; la "$C_AMB" "[q]"; return 0
  else
    return 0
  fi
  if [ "$HIST_ON" = 1 ]; then lseg "$C_DIM" "  $DOT REC $(plural "$HIST_ROWS" row)" $w || return 0
  else lseg "$C_RED" "  $DOT REC OFF" $w || return 0; fi
  lseg "$C_DIM" "  $DOT ${BURST}s bursts $DOT ${DUTY_REAL}% duty $DOT $(plural "$STREAMS" stream)" $w
  return 0
}

render() {
  # Poll the terminal size (about once a second) instead of trapping SIGWINCH:
  # a signal landing mid-write makes bash 3.2 abort the write with
  # "Interrupted system call".
  if [ $RESIZED = 1 ] || [ $((FRAME % 5)) = 0 ]; then
    local sz r c
    sz=$(stty size </dev/tty 2>/dev/null)
    r=${sz% *}; c=${sz#* }
    [ -z "$sz" ] && { c=$(tput cols); r=$(tput lines); }
    if [ "$r" != "$TROWS" ] || [ "$c" != "$TCOLS" ] || [ $RESIZED = 1 ]; then
      TROWS=$r; TCOLS=$c
      printf '\033[2J' >&3 2>/dev/null
    fi
    RESIZED=0
  fi
  local C=${TCOLS:-80} R=${TROWS:-24} lay
  if   [ $C -ge 63 ] && [ $R -ge 22 ]; then lay=A
  elif [ $C -ge 32 ] && [ $R -ge 36 ]; then lay=B
  elif [ $C -ge 51 ] && [ $R -ge 14 ]; then lay=C
  elif [ $C -ge 28 ] && [ $R -ge 22 ]; then lay=D
  elif [ $C -ge 20 ] && [ $R -ge 4 ];  then lay=E
  else
    printf '\033[H\033[2J%s<->%s' "$C_AMB" "$C_RST" >&3; return
  fi
  local DWT=$((C - 2)); [ $DWT -gt 120 ] && DWT=120
  case $lay in
    A|C) PW=$(( (DWT - 1) / 2 )); LPW=$((PW * 2 + 1)) ;;
    B|D) PW=$DWT; [ $PW -gt 72 ] && PW=72; LPW=$PW ;;
    E)   PW=$((C - 1)); LPW=$PW ;;
  esac
  IW=$((PW - 4)); BW=$((IW - 2))
  LATW=$((LPW - 4)); [ $lay = E ] && LATW=$((C - 22))
  [ $LATW -lt 0 ] && LATW=0

  # numbers: value strings, gauge fills (ppm), gauge scales, data
  local dv=-1 uv=-1 sess=$(( (NOWMS - SESSION_MS) / 1000 ))
  if [ "$PHASE" = dn ]; then dv=$LIVE_MBPS; elif [ "$DN_LASTMS" -gt 0 ]; then dv=$DN_LAST; fi
  if [ "$PHASE" = up ]; then uv=$LIVE_MBPS; elif [ "$UP_LASTMS" -gt 0 ]; then uv=$UP_LAST; fi
  read -r V_DN F_DN GM_DN V_UP F_UP GM_UP DATA_S RATE_S <<< "$(awk -v d="$dv" -v u="$uv" \
      -v pd="$DN_MAX" -v pu="$UP_MAX" -v db="$DATA_BYTES" -v el="$sess" '
    function f(v) { if (v < 0) return "---"; if (v < 10) return sprintf("%.2f", v)
                    if (v < 1000) return sprintf("%.1f", v); return sprintf("%.0f", v) }
    function sc(v, p) { return (v > 1000 || p > 1000) ? 10000 : 1000 }
    function g(v, m,  x) { if (v <= 1) return (v > 0) ? 1 : 0; x = log(v) / log(m)
                           if (x > 1) x = 1; return int(x * 1000000) }
    function b(x) { return (x >= 1e9) ? sprintf("%.2f_GB", x / 1e9) : sprintf("%.0f_MB", x / 1e6) }
    BEGIN { md = sc(d, pd); mu = sc(u, pu)
            r = (el >= 60 && db > 0) ? b(db / el * 3600) : "-"
            printf "%s %d %d %s %d %d %s %s\n", f(d), g(d, md), md, f(u), g(u, mu), mu, b(db), r }')"
  DATA_S=${DATA_S/_/ }; RATE_S=${RATE_S/_/ }

  OUT=()
  if [ -n "$MENU" ]; then render_menu "$C" "$R"; flush_out; return; fi
  if [ "$VIEW" = history ]; then render_history "$C" "$R"; flush_out; return; fi
  local LP RP k w=$((LPW + 1))
  case $lay in
    A|C)
      header_line $w; OUT+=("$L")
      [ $lay = A ] && OUT+=("")
      local st=big; [ $lay = C ] && st=compact
      panel dn $st; LP=("${P[@]}")
      panel up $st; RP=("${P[@]}")
      k=0; while [ $k -lt ${#LP[@]} ]; do OUT+=(" ${LP[$k]} ${RP[$k]}"); k=$((k + 1)); done
      latency_panel; for k in "${P[@]}"; do OUT+=(" $k"); done
      footer_line $w; OUT+=("$L") ;;
    B|D)
      local st=big; [ $lay = D ] && st=compact
      header_line $w; OUT+=("$L")
      panel dn $st; for k in "${P[@]}"; do OUT+=(" $k"); done
      panel up $st; for k in "${P[@]}"; do OUT+=(" $k"); done
      latency_panel; for k in "${P[@]}"; do OUT+=(" $k"); done
      footer_line $w; OUT+=("$L") ;;
    E)
      [ $R -ge 5 ] && { header_line $((C - 1)); OUT+=("$L"); }
      local d gw med jit
      for d in dn up; do
        dir_vars $d
        L=" "; LW=1
        la "${CSI}1;38;5;${PACC}m" "$ARROW "
        L="$L${SP:0:$((7 - ${#VS}))}"; LW=$((LW + 7 - ${#VS})); value_text
        la "$C_G" " Mbps "
        [ $LIVE_D = 1 ] && la "${CSI}1;38;5;196m" "$BULLET" || la "" " "
        gw=$((C - 1 - LW - 3))
        [ $ON = 1 ] && [ $gw -ge 4 ] && { la "" " "; gauge $gw; }
        OUT+=("$L")
      done
      read -r med jit _ <<< "$LAT_LINE"
      L=" "; LW=1
      la "${CSI}1;38;5;${ACC_LAT}m" "$BULLET "; la "$C_HI" "$(printf '%5s' "$med")"; la "$C_G" " ms "
      la "$C_DIM" "$(printf '%-6s' "±$jit")"
      [ $((C - 1 - LW - 1)) -ge 4 ] && { la "" " "; L="$L$LAT_SPARK$C_RST"; LW=$((LW + LAT_SPARKW)); }
      OUT+=("$L")
      footer_line $((C - 1)); OUT+=("$L") ;;
  esac
  flush_out
}

# print OUT[] as one frame from the top-left corner
flush_out() {
  local FR="${CSI}H" n=${#OUT[@]} k=0
  while [ $k -lt $n ]; do
    FR="$FR${OUT[$k]}${CSI}K"
    [ $k -lt $((n - 1)) ] && FR="$FR"$'\n'
    k=$((k + 1))
  done
  # A frame always starts at the top-left corner, so if a write is ever cut
  # short, sending the whole frame again is harmless.
  printf '%s%sJ' "$FR" "$CSI" >&3 2>/dev/null || printf '%s%sJ' "$FR" "$CSI" >&3 2>/dev/null
}

# --- latency: pinger logs "<phase> code pre ttfb [server-timing]" lines ---
start_monitor_pinger() {
  rm -f "$TMP/pinger.stop"
  local pu; pu=$(ping_url)
  ( while [ ! -f "$TMP/pinger.stop" ]; do
      ph=idle; read -r ph < "$TMP/phase" 2>/dev/null
      out=$(curl "${CURL_COMMON[@]}" --max-time 5 -o /dev/null -w "$LATFMT" "$pu" 2>/dev/null)
      [ -n "$out" ] && echo "$ph $out" >> "$TMP/lat.log"
      case $ph in idle) sleep 1 ;; *) sleep 0.5 ;; esac
    done ) &
  PINGER=$!
}

# idle ping stats over the last 30 idle samples, loaded medians for the
# given phases, and a coloured sparkline (green = low latency, red = high)
LAT_AWK='
function med(a, n,   b, i, j, t) {
  if (n == 0) return "-"
  for (i = 1; i <= n; i++) b[i] = a[i]
  for (i = 2; i <= n; i++) { t = b[i]; for (j = i - 1; j >= 1 && b[j] > t; j--) b[j + 1] = b[j]; b[j + 1] = t }
  return sprintf("%.1f", (n % 2) ? b[(n + 1) / 2] : (b[n / 2] + b[n / 2 + 1]) / 2)
}
$2 ~ /^2/ {
  r = ($4 - $3) * 1000
  if (match($0, /cfRequestDuration;dur=[0-9.]+/)) { d = substr($0, RSTART + 22, RLENGTH - 22) + 0; if (d < r) r -= d }
  if (r <= 0) next
  all[++na] = r
  if ($1 == "idle") idl[++ni] = r
  else if ($1 == dph) ld[++nd] = r
  else if ($1 == uph) lu[++nu] = r
}
END {
  k = 0; st = (ni > 30) ? ni - 29 : 1; mn = ""; j = 0; pv = ""
  for (i = st; i <= ni; i++) {
    w[++k] = idl[i]; if (mn == "" || idl[i] < mn) mn = idl[i]
    if (pv != "") j += (idl[i] > pv) ? idl[i] - pv : pv - idl[i]; pv = idl[i]
  }
  printf "%s %s %s %d %s %s\n", med(w, k), (k > 1) ? sprintf("%.2f", j / (k - 1)) : "-", \
         (mn == "") ? "-" : sprintf("%.1f", mn), k, med(ld, nd), med(lu, nu)
  split(chars, g, " ")
  # height scale: at least twice the best ping in view, so a steady line sits
  # mid-height and spikes (bufferbloat under load) stand out
  st = (na > sw) ? na - sw + 1 : 1; mx = 0; lo = ""
  for (i = st; i <= na; i++) { if (all[i] > mx) mx = all[i]; if (lo == "" || all[i] < lo) lo = all[i] }
  if (mx < 2 * lo) mx = 2 * lo; if (mx < 10) mx = 10
  s = ""; c = 0
  if (sw > 0) for (i = st; i <= na; i++) {
    v = all[i]; lv = int(v / mx * 7.999) + 1
    col = (v < 20) ? 46 : (v < 40) ? 118 : (v < 60) ? 190 : (v < 100) ? 220 : (v < 150) ? 208 : 196
    s = s E "[38;5;" col "m" g[lv]; c++
  }
  printf "%d %s\n", c, s
}'

update_latency() {
  local out
  out=$(tail -n 400 "$TMP/lat.log" 2>/dev/null | awk -v sw="${LATW:-60}" -v E=$'\033' \
        -v chars="${SPARK[*]}" -v dph="dn$DN_SAMPLE" -v uph="up$UP_SAMPLE" "$LAT_AWK")
  LAT_LINE=${out%%$'\n'*}
  local sp=${out#*$'\n'}
  LAT_SPARKW=${sp%% *}; LAT_SPARK=${sp#* }
  [ "$LAT_SPARKW" = "0" ] && LAT_SPARK=""
  local _a _b _c _d ldn lup
  read -r _a _b _c _d ldn lup <<< "$LAT_LINE"
  LOADED_DN=$ldn; LOADED_UP=$lup
}

# --- session stats per direction ---
update_stats() { # DN|UP mbps
  local p=$1 vn vs vl vh res n s lo hi rest
  vn=${p}_N; vs=${p}_SUM; vl=${p}_MIN; vh=${p}_MAX
  res=$(awk -v n="${!vn}" -v s="${!vs}" -v lo="${!vl}" -v hi="${!vh}" -v x="$2" '
    function f(v) { return (v < 100) ? sprintf("%.1f", v) : sprintf("%.0f", v) }
    BEGIN { n++; s += x; if (n == 1 || x < lo) lo = x; if (n == 1 || x > hi) hi = x
            printf "%d %.3f %.3f %.3f MIN %s  AVG %s  MAX %s|%s/%s/%s", n, s, lo, hi,
                   f(lo), f(s / n), f(hi), f(lo), f(s / n), f(hi) }')
  read -r n s lo hi rest <<< "$res"
  # long form for wide panels, "lo/avg/hi" short form for narrow ones
  eval "${p}_N=\$n; ${p}_SUM=\$s; ${p}_MIN=\$lo; ${p}_MAX=\$hi; ${p}_STATS=\${rest%%|*}; ${p}_STATSS=\${rest#*|}"
}

# --- state machine: gap -> [cal_x] -> x -> gap -> [cal_y] -> y -> gap ... ---
begin_dir() { # dn|up
  local chunk
  [ $1 = dn ] && chunk=$CHUNK_DN || chunk=$CHUNK_UP
  if [ "$chunk" = 0 ]; then
    PHASE=cal_$1; echo idle > "$TMP/phase"
    if [ $1 = dn ]; then probe down > "$TMP/cal.out" 2>/dev/null &
    else probe up > "$TMP/cal.out" 2>/dev/null & fi
    CALPID=$!
  else
    start_dir $1 "$chunk"
  fi
}

start_dir() { # dn|up chunk
  [ $1 = up ] && head -c "$2" "$TMP/rand.bin" > "$TMP/chunk.bin"
  [ $1 = dn ] && DN_SAMPLE=$SAMPLE || UP_SAMPLE=$SAMPLE
  echo "$1$SAMPLE" > "$TMP/phase"
  PHASE=$1; LIVE_MBPS=0; TEST_EL=0
  TEST_START=$(now)
  [ $1 = dn ] && start_workers down "$2" || start_workers up "$2"
}

finish_dir() { # dn|up
  local up=0 stats mbps tb errs el m10 codes p note= notec=
  [ $1 = up ] && up=1
  stop_workers
  stats=$(rate_stats final $up "$TEST_START" "$(warm_point "$TEST_START")")
  read -r mbps tb errs el m10 codes <<< "$stats"
  DATA_BYTES=$((DATA_BYTES + tb))
  echo idle > "$TMP/phase"
  update_latency
  [ $1 = dn ] && p=DN || p=UP
  if [ "$tb" -gt 0 ] && [ "$m10" -gt 0 ]; then
    update_stats $p "$mbps"
    [ $1 = dn ] && rec_add dn "$mbps" "$LOADED_DN" || rec_add up "$mbps" "$LOADED_UP"
    eval "${p}_LAST=\$mbps; ${p}_LASTMS=\$NOWMS; ${p}_CLOCK=\$(date +%H:%M:%S)"
    # keep requests ~CHUNK_SECS long as the line speed changes
    local c dirn=down; [ $1 = up ] && dirn=up
    c=$(chunk_for "$(awk -v m="$mbps" 'BEGIN { printf "%.0f", m * 1e6 / 8 }')" $dirn)
    eval "CHUNK_${p}=\${c%% *}"
    local ll; [ $1 = dn ] && ll=$LOADED_DN || ll=$LOADED_UP
    note="LOADED PING ${ll} ms"; notec=$C_DIM
  fi
  if [ "$errs" -gt 0 ]; then note="$errs REFUSED ($codes)"; notec=$C_RED; fi
  [ "$tb" = 0 ] && [ "$errs" = 0 ] && { note="NO DATA RECEIVED"; notec=$C_RED; }
  eval "${p}_NOTE=\$note; ${p}_NOTEC=\$notec"
}

after_dir() { # dn|up -> pause, then the other direction (if enabled)
  if [ $1 = dn ] && [ $DO_UP = 1 ]; then NEXT_DIR=up
  elif [ $1 = up ] && [ $DO_DOWN = 1 ]; then NEXT_DIR=dn
  else NEXT_DIR=$1; fi
  PHASE=gap; echo idle > "$TMP/phase"
  NEXTMS=$((NOWMS + GAP_MS))
}

session_summary() {
  [ "${SAMPLE:-0}" -gt 0 ] || return
  ui '\n  %s%s SPEEDTEST MONITOR %s session ended%s  %svia %s%s\n' "$C_HI" "$BULLET" "$DOT" "$C_RST" "$C_DIM" "$SITE" "$C_RST"
  [ "$DN_N" -gt 0 ] && ui '  %s%s DOWNLOAD%s  %s  %s(%s)%s\n' "${CSI}38;5;${ACC_DN}m" "$DN" "$C_RST" "$DN_STATS" "$C_DIM" "$(plural "$DN_N" sample)" "$C_RST"
  [ "$UP_N" -gt 0 ] && ui '  %s%s UPLOAD%s    %s  %s(%s)%s\n' "${CSI}38;5;${ACC_UP}m" "$UPA" "$C_RST" "$UP_STATS" "$C_DIM" "$(plural "$UP_N" sample)" "$C_RST"
  ui '  %sdata used: %s%s\n' "$C_DIM" "$DATA_S" "$C_RST"
  if [ "$HIST_ON" = 1 ]; then ui '  %shistory: %s written to %s%s\n\n' "$C_DIM" "$(plural "$HIST_ROWS" row)" "$HIST_FILE" "$C_RST"
  else ui '  %s%s%s\n\n' "$C_DIM" "${HIST_ERR:-history off}" "$C_RST"; fi
}

# ============================================================== HISTORY ====
#
# history.csv - one row per recording window:
#   timestamp,epoch,interval_s,download_mbps,upload_mbps,ping_ms,jitter_ms,
#   loaded_down_ms,loaded_up_ms,down_samples,up_samples,provider,server
# A row covers the interval_s seconds before its epoch. Empty fields mean
# "not measured in that window". Rows are appended, so restarts just leave a
# gap. Rotation is by size, since gaps make age a poor measure: past
# HIST_MAX bytes the file becomes *.1.csv and a new one starts.

HIST_HEADER="timestamp,epoch,interval_s,download_mbps,upload_mbps,ping_ms,jitter_ms,loaded_down_ms,loaded_up_ms,down_samples,up_samples,provider,server"
HIST_ROWS=0; HIST_ERR=""

hist_setup() {
  [ "$HIST_ON" = 1 ] || return 0
  if [ -z "$HIST_FILE" ]; then
    local d; d=$(cd "$(dirname "$0")" 2>/dev/null && pwd)
    if [ -n "$d" ] && [ -w "$d" ]; then HIST_FILE="$d/history.csv"
    else
      d="${XDG_DATA_HOME:-$HOME/.local/share}/speedtest-sh"
      mkdir -p "$d" 2>/dev/null
      HIST_FILE="$d/history.csv"
    fi
  fi
  case $HIST_FILE in *.csv) HIST_OLD="${HIST_FILE%.csv}.1.csv" ;; *) HIST_OLD="$HIST_FILE.1" ;; esac
  # ~130 bytes per row: a week of rows at the recording interval
  [ -z "$HIST_MAX" ] && { HIST_MAX=$(( 604800 / REC_INT * 130 )); [ $HIST_MAX -lt 16384 ] && HIST_MAX=16384; }
  return 0
}

# append one row: interval dn up ping jitter loaded_dn loaded_up n_dn n_up
hist_write() {
  [ "$HIST_ON" = 1 ] || return 0
  local size=0 ts ep pname=cloudflare server a
  [ -f "$HIST_FILE" ] && size=$(wc -c < "$HIST_FILE" 2>/dev/null | tr -d ' ')
  if [ "${size:-0}" -ge "$HIST_MAX" ]; then
    mv -f "$HIST_FILE" "$HIST_OLD" 2>/dev/null; size=0
  fi
  if [ "${size:-0}" = 0 ]; then
    printf '%s\n' "$HIST_HEADER" 2>/dev/null > "$HIST_FILE" ||
      { HIST_ON=0; HIST_ERR="history off: cannot write $HIST_FILE"; return 1; }
  fi
  read -r ep ts <<< "$(date '+%s %Y-%m-%dT%H:%M:%S%z')"
  [ "$PROV" = ls ] && pname=librespeed
  server=${SITE//\"/\'}
  local v=() ; for a in "$2" "$3" "$4" "$5" "$6" "$7"; do [ "$a" = - ] && a=""; v+=("$a"); done
  printf '%s,%s,%s,%s,%s,%s,%s,%s,%s,%s,%s,%s,"%s"\n' "$ts" "$ep" "$1" \
    "${v[0]}" "${v[1]}" "${v[2]}" "${v[3]}" "${v[4]}" "${v[5]}" "$8" "$9" "$pname" "$server" \
    2>/dev/null >> "$HIST_FILE" || { HIST_ON=0; HIST_ERR="history off: cannot write $HIST_FILE"; return 1; }
  HIST_ROWS=$((HIST_ROWS + 1))
}

# --- recorder: collects burst results, writes one row per REC_INT seconds ---
rec_reset() { REC_MS=$NOWMS; REC_DN_SUM=0; REC_DN_N=0; REC_UP_SUM=0; REC_UP_N=0; REC_LDN=""; REC_LUP=""; }
rec_add() { # dn|up mbps loaded_ping
  if [ $1 = dn ]; then
    REC_DN_SUM=$(awk -v a="$REC_DN_SUM" -v b="$2" 'BEGIN { printf "%.3f", a + b }'); REC_DN_N=$((REC_DN_N + 1)); REC_LDN=$3
  else
    REC_UP_SUM=$(awk -v a="$REC_UP_SUM" -v b="$2" 'BEGIN { printf "%.3f", a + b }'); REC_UP_N=$((REC_UP_N + 1)); REC_LUP=$3
  fi
}
rec_flush() { # write the current window (if it has samples) and start a new one
  [ -n "${REC_MS:-}" ] || return 0
  if [ "$HIST_ON" = 1 ] && { [ "$REC_DN_N" -gt 0 ] || [ "$REC_UP_N" -gt 0 ]; }; then
    local dn="" up="" med jit _r
    [ "$REC_DN_N" -gt 0 ] && dn=$(awk -v s="$REC_DN_SUM" -v n="$REC_DN_N" 'BEGIN { printf "%.2f", s / n }')
    [ "$REC_UP_N" -gt 0 ] && up=$(awk -v s="$REC_UP_SUM" -v n="$REC_UP_N" 'BEGIN { printf "%.2f", s / n }')
    read -r med jit _r <<< "$LAT_LINE"
    hist_write $(( (NOWMS - REC_MS) / 1000 )) "$dn" "$up" "$med" "$jit" "$REC_LDN" "$REC_LUP" "$REC_DN_N" "$REC_UP_N"
  fi
  rec_reset
}

# --- history view ---------------------------------------------------------
VIEW=""                                   # "" = live dashboard, history
HV_SPANS=(3600 10800 43200 86400 259200 604800 1209600)
HV_LABELS=(1h 3h 12h 24h 3d 7d 14d)
HV_Z=3; HV_END=live; HV_CUR=9999; HV_W=1; HV_ANIM=9; HV_FIRST=""; HV_FILES=()

hist_files() { HV_FILES=(); [ -s "$HIST_OLD" ] && HV_FILES+=("$HIST_OLD"); [ -s "$HIST_FILE" ] && HV_FILES+=("$HIST_FILE"); }
hist_extent() { # -> HV_FIRST (oldest epoch), HV_COUNT
  hist_files; HV_FIRST=""; HV_COUNT=0
  [ ${#HV_FILES[@]} -gt 0 ] || return 0
  read -r HV_FIRST HV_COUNT <<< "$(awk -F, '$2 ~ /^[0-9]+$/ { n++; if (f == "" || $2 < f) f = $2 }
                                          END { print f, n + 0 }' "${HV_FILES[@]}")"
}

open_history() {
  VIEW=history; HV_END=live; HV_CUR=9999; HV_ANIM=0
  hist_extent
  local age=0 i=0; [ -n "$HV_FIRST" ] && age=$(( NOWMS / 1000 - HV_FIRST ))
  # the smallest zoom level that shows everything recorded so far
  HV_Z=$(( ${#HV_SPANS[@]} - 1 ))
  while [ $i -lt ${#HV_SPANS[@]} ]; do [ ${HV_SPANS[$i]} -ge $age ] && { HV_Z=$i; break; }; i=$((i + 1)); done
}

hist_key() {
  local span=${HV_SPANS[$HV_Z]} now=$((NOWMS / 1000)) end
  [ "$HV_END" = live ] && end=$now || end=$HV_END
  case $1 in
    ESC|q|Q|h|H) VIEW="" ;;
    LEFT|a)
      if [ $HV_CUR -gt 0 ]; then HV_CUR=$((HV_CUR - 1))
      else HV_END=$((end - span / 4)); HV_ANIM=0; fi ;;
    RIGHT|d)
      if [ $HV_CUR -lt $((HV_W - 1)) ]; then HV_CUR=$((HV_CUR + 1))
      elif [ "$HV_END" != live ]; then
        end=$((end + span / 4)); if [ $end -ge $now ]; then HV_END=live; else HV_END=$end; fi; HV_ANIM=0
      fi ;;
    +|=|UP)   [ $HV_Z -gt 0 ] && { HV_Z=$((HV_Z - 1)); HV_ANIM=0; } ;;
    -|_|DOWN) [ $HV_Z -lt $(( ${#HV_SPANS[@]} - 1 )) ] && { HV_Z=$((HV_Z + 1)); HV_ANIM=0; } ;;
    g) hist_extent
       if [ -n "$HV_FIRST" ]; then
         HV_END=$((HV_FIRST + span)); [ $HV_END -ge $now ] && HV_END=live; HV_CUR=0; HV_ANIM=0
       fi ;;
    G) HV_END=live; HV_CUR=9999; HV_ANIM=0 ;;
  esac
}

# Renders the charts from the CSV files. Every output line is exactly
# lw + cw cells wide (lw = label column). First line: "@META <rows> <end label>".
# Each row is spread over the chart columns its time window covers; columns
# with no row are gaps (dotted baseline). Bars use 1/8-cell steps and grow in
# (factor `grow`) after the view changes.
HIST_AWK='
function fl(x) { return (x >= 0 || int(x) == x) ? int(x) : int(x) - 1 }
function nice(x,   e, p, m) {
  if (x <= 0) return 1
  e = fl(log(x) / log(10) + 1e-9); p = exp(e * log(10)); m = x / p
  m = (m <= 1.0001) ? 1 : (m <= 2) ? 2 : (m <= 5) ? 5 : 10
  return m * p
}
function lbl(v) { return (v >= 10) ? sprintf("%d", v + 0.5) : sprintf("%g", v) }
function num(v) { return (v >= 100) ? sprintf("%.0f", v) : sprintf("%.1f", v) }
# epoch (+ timezone offset) -> civil date/time in CY CM CD CH CN
function civil(t,   z, era, doe, yoe, doy, mp, s) {
  t += tz; s = t % 86400; z = int(t / 86400) + 719468
  era = int(z / 146097); doe = z - era * 146097
  yoe = int((doe - int(doe / 1460) + int(doe / 36524) - int(doe / 146096)) / 365)
  doy = doe - (365 * yoe + int(yoe / 4) - int(yoe / 100))
  mp = int((5 * doy + 2) / 153)
  CD = doy - int((153 * mp + 2) / 5) + 1; CM = (mp < 10) ? mp + 3 : mp - 9
  CY = yoe + era * 400 + (CM <= 2); CH = int(s / 3600); CN = int((s % 3600) / 60)
}
function hhmm(t) { civil(t); return sprintf("%02d:%02d", CH, CN) }
function ddmm(t) { civil(t); return sprintf("%02d.%02d", CD, CM) }
function stamp(t) { civil(t); return sprintf("%02d.%02d %02d:%02d", CD, CM, CH, CN) }
function sp(n,   s) { s = ""; while (n-- > 0) s = s " "; return s }
function pingcol(v) { return (v < 20) ? 46 : (v < 40) ? 118 : (v < 60) ? 190 : (v < 100) ? 220 : (v < 150) ? 208 : 196 }

BEGIN {
  nGD = split(gdn, GD, " "); nGU = split(gup, GU, " "); split(blocks, BL, " ")
  W = cw; start = end - span; bk = span / W; if (bk <= 0) bk = 1
}
{
  split($0, f, ",")
  if (f[2] !~ /^[0-9]+$/) next
  t = f[2] + 0; iv = f[3] + 0
  if (t < start || t - iv > end) next
  b0 = int((t - iv - start) / bk); b1 = int((t - start) / bk)
  if (b0 < 0) b0 = 0; if (b1 > W - 1) b1 = W - 1
  for (b = b0; b <= b1; b++) {
    has[b] = 1
    if (f[4] != "") { sD[b] += f[4]; cD[b]++ }
    if (f[5] != "") { sU[b] += f[5]; cU[b]++ }
    if (f[6] != "") { sP[b] += f[6]; cP[b]++ }
    if (f[7] != "") { sJ[b] += f[7]; cJ[b]++ }
    if (f[8] != "") { sL[b] += f[8]; cL[b]++ }
    if (f[9] != "") { sM[b] += f[9]; cM[b]++ }
  }
  if (t > end) next
  rows++
  if (f[4] != "") { v = f[4] + 0; nd++; td += v; if (nd == 1 || v < lod) lod = v; if (nd == 1 || v > hid) hid = v }
  if (f[5] != "") { v = f[5] + 0; nu++; tu += v; if (nu == 1 || v < lou) lou = v; if (nu == 1 || v > hiu) hiu = v }
  if (f[6] != "") { v = f[6] + 0; np++; tp += v; if (np == 1 || v < lop) lop = v; if (np == 1 || v > hip) hip = v }
}
function chart(kind, H, mx, label,   r, b, v, e, fill, ch, col, last, line, lvl, n, g, ok) {
  if (kind == "d") { n = nGD } else if (kind == "u") { n = nGU }
  for (r = 0; r < H; r++) {
    if (lw == 2) line = E "[1;38;5;" ((kind == "d") ? 39 : (kind == "u") ? 208 : 41) "m" label " "
    else line = E "[38;5;242m" sprintf("%5s", (r == 0) ? lbl(mx) : (r == H - 1 && H > 1) ? "0" : "") " "
    last = ""
    for (b = 0; b < W; b++) {
      ok = 0
      if (kind == "d" && cD[b]) { v = sD[b] / cD[b]; ok = 1 }
      if (kind == "u" && cU[b]) { v = sU[b] / cU[b]; ok = 1 }
      if (kind == "p" && cP[b]) { v = sP[b] / cP[b]; ok = 1 }
      lvl = (H - 1 - r) * 8
      if (!ok) { ch = (r == H - 1) ? DOT : " "; col = 238 }
      else {
        e = v / mx * H * 8 * grow; if (e > H * 8) e = H * 8; fill = e - lvl
        if (fill >= 8) ch = BL[8]; else if (fill >= 1) ch = BL[int(fill)]
        else if (r == H - 1 && v > 0) ch = BL[1]; else ch = " "
        if (kind == "p") col = pingcol(v)
        else if (H == 1) col = (kind == "d") ? GD[1 + int(v / mx * (n - 1))] : GU[1 + int(v / mx * (n - 1))]
        else col = (kind == "d") ? GD[1 + int((H - 1 - r) * n / H)] : GU[1 + int((H - 1 - r) * n / H)]
      }
      if (b == cur) { if (ch == " ") { ch = CURS; col = 240 } else col = 231 }
      if (col != last) { line = line E "[38;5;" col "m"; last = col }
      line = line ch
    }
    print line E "[0m"
  }
}
function title(arrow, col, name, n, lo, avg, hi, unit,   s, st, vis, pad) {
  s = E "[1;38;5;" col "m" arrow " " name E "[0m"; vis = 2 + length(name)
  st = (n > 0) ? sprintf("min %s  avg %s  max %s %s", num(lo), num(avg), num(hi), unit) : "no data in view"
  pad = lw + W - vis - length(st)
  if (pad < 2) { st = substr(st, 1, lw + W - vis - 2); pad = 2; if (length(st) < 1) { st = ""; pad = lw + W - vis } }
  print s sp(pad) E "[2;32m" st E "[0m"
}
END {
  for (b = 0; b < W; b++) {
    if (cD[b]) { v = sD[b] / cD[b]; if (v > mD) mD = v }
    if (cU[b]) { v = sU[b] / cU[b]; if (v > mU) mU = v }
    if (cP[b]) { v = sP[b] / cP[b]; if (v > mP) mP = v }
  }
  mD = nice(mD); mU = nice(mU); mP = nice(mP)
  printf "@META %d %s\n", rows, stamp(end)
  if (lw == 2) {
    chart("d", 1, mD, ADN); chart("u", 1, mU, AUP); chart("p", 1, mP, APG)
  } else {
    title(ADN, 39, "DOWNLOAD", nd, lod, (nd ? td / nd : 0), hid, "Mbps"); chart("d", hd, mD, "")
    title(AUP, 208, "UPLOAD", nu, lou, (nu ? tu / nu : 0), hiu, "Mbps");   chart("u", hu, mU, "")
    title(APG, 41, "PING", np, lop, (np ? tp / np : 0), hip, "ms");         chart("p", hp, mP, "")
    # time axis: a label every ~12 columns
    for (i = 0; i < W; i++) ax[i] = " "
    for (b = 0; b + 5 <= W; b += 12) {
      s = (span <= 86400) ? hhmm(start + b * bk) : ddmm(start + b * bk)
      for (k = 0; k < 5; k++) ax[b + k] = substr(s, k + 1, 1)
    }
    line = sp(lw); for (i = 0; i < W; i++) line = line ax[i]
    print E "[38;5;242m" line E "[0m"
    print "@SEP"
  }
  # cursor readout
  b = cur; s = stamp(start + b * bk) "-" hhmm(start + (b + 1) * bk)
  line = E "[1;38;5;231m" s E "[0m"; vis = length(s)
  if (!has[b]) { add = "  no data (gap)"; if (vis + length(add) <= lw + W) { line = line E "[2;32m" add E "[0m"; vis += length(add) } }
  else {
    if (cD[b]) { add = sprintf("  %s %s", ADN, num(sD[b] / cD[b])); w = length(add) - length(ADN) + 1
                 if (vis + w <= lw + W) { line = line E "[1;38;5;39m" add E "[0m"; vis += w } }
    if (cU[b]) { add = sprintf("  %s %s", AUP, num(sU[b] / cU[b])); w = length(add) - length(AUP) + 1
                 if (vis + w <= lw + W) { line = line E "[1;38;5;208m" add E "[0m"; vis += w } }
    add = " Mbps"; if (vis + 5 <= lw + W) { line = line E "[32m" add E "[0m"; vis += 5 }
    if (cP[b]) { add = sprintf("  %s %s ms", APG, num(sP[b] / cP[b])); w = length(add) - length(APG) + 1
                 if (vis + w <= lw + W) { line = line E "[1;38;5;41m" add E "[0m"; vis += w } }
    if (cJ[b]) { add = sprintf("  jitter %.2f", sJ[b] / cJ[b]); if (vis + length(add) <= lw + W) { line = line E "[2;32m" add E "[0m"; vis += length(add) } }
    if (cL[b]) { add = sprintf("  loaded %.0f/%s ms", sL[b] / cL[b], cM[b] ? sprintf("%.0f", sM[b] / cM[b]) : "-")
                 if (vis + length(add) <= lw + W) { line = line E "[2;32m" add E "[0m"; vis += length(add) } }
  }
  print line sp(lw + W - vis)
}'

render_history() { # cols rows -> OUT
  local C=$1 R=$2 boxed=1 lw=6 cw hd=1 hu=1 hp=1 rows tz off end span out l meta
  [ $R -lt 13 ] || [ $C -lt 40 ] && boxed=0
  hist_files
  span=${HV_SPANS[$HV_Z]}
  if [ "$HV_END" = live ]; then end=$((NOWMS / 1000)); else end=$HV_END; fi
  if [ $boxed = 1 ]; then
    PWID=$((C - 2)); [ $PWID -gt 160 ] && PWID=160; cw=$((PWID - 4 - lw))
    rows=$((R - 10)); hd=$((rows * 4 / 10)); hu=$((rows * 35 / 100)); hp=$((rows - hd - hu))
    [ $hd -lt 1 ] && hd=1; [ $hu -lt 1 ] && hu=1; [ $hp -lt 1 ] && hp=1
  else
    lw=2; cw=$((C - 1 - lw))
  fi
  [ $cw -lt 4 ] && cw=4
  HV_W=$cw; [ $HV_CUR -gt $((cw - 1)) ] && HV_CUR=$((cw - 1)); [ $HV_CUR -lt 0 ] && HV_CUR=0
  # timezone offset in seconds, for the time labels
  off=$(date +%z); tz=$(( ${off:0:1}1 * (10#${off:1:2} * 3600 + 10#${off:3:2} * 60) ))
  # bars grow in over ~5 frames after every view change (eased)
  local grow; grow=$(awk -v a="$HV_ANIM" 'BEGIN { x = (a + 1) / 6; if (x > 1) x = 1; printf "%.3f", 1 - (1 - x) * (1 - x) }')
  [ $HV_ANIM -lt 9 ] && HV_ANIM=$((HV_ANIM + 1))
  local blocks="${SPARK[*]}" dot='·' curs='│'
  [ $UNICODE = 0 ] && { dot='.'; curs='|'; }
  if [ ${#HV_FILES[@]} -gt 0 ]; then
    out=$(cat "${HV_FILES[@]}" | awk -v cw=$cw -v lw=$lw -v hd=$hd -v hu=$hu -v hp=$hp -v end=$end \
          -v span=$span -v cur=$HV_CUR -v grow="$grow" -v tz=$tz -v E="$E" -v blocks="$blocks" \
          -v gdn="${GRAD_DN[*]}" -v gup="${GRAD_UP[*]}" -v DOT="$dot" -v CURS="$curs" \
          -v ADN="$DN" -v AUP="$UPA" -v APG="$BULLET" "$HIST_AWK")
  else
    out="@META 0 -"
  fi
  meta=${out%%$'\n'*}; out=${out#*$'\n'}
  local nrows=${meta#@META }; nrows=${nrows%% *}
  local endl=${meta#@META * }

  PACC=$ACC_LAT; P=()
  if [ $boxed = 1 ]; then
    header_line $((C - 1)); OUT+=("$L")
    local t="$BULLET HISTORY $DOT ${HV_LABELS[$HV_Z]} $DOT "
    if [ "$HV_END" = live ]; then t="${t}live"; else t="${t}until $endl"; fi
    box_top "$t"
    if [ ${#HV_FILES[@]} = 0 ]; then
      rb; lf "$C_DIM" "No history yet. A row is written every ${REC_INT}s while the dashboard runs."; re
      rb; lf "$C_DIM" "File: $HIST_FILE"; re
      [ -n "$HIST_ERR" ] && { rb; lf "$C_RED" "$HIST_ERR"; re; }
      box_bot
    else
      while IFS= read -r l; do
        if [ "$l" = "@SEP" ]; then P+=("${CSI}38;5;${PACC}m$BX_ML${H2:0:$((PWID - 2))}$BX_MR$C_RST")
        else P+=("${CSI}38;5;${PACC}m$BX_V$C_RST $l ${CSI}38;5;${PACC}m$BX_V$C_RST"); fi
      done <<< "$out"
      box_bot
    fi
    local k; for k in "${P[@]}"; do OUT+=(" $k"); done
  else
    if [ ${#HV_FILES[@]} = 0 ]; then OUT+=(" no history yet")
    else while IFS= read -r l; do OUT+=(" $l"); done <<< "$out"; fi
    # tiny terminal: keep only what fits above the footer
    [ ${#OUT[@]} -gt $((R - 1)) ] && OUT=("${OUT[@]:0:$((R - 1))}")
  fi

  # footer: keys, then file info
  local w=$((C - 1)) arrows="←→" sz=""
  [ $UNICODE = 0 ] && arrows="<>"
  L=" "; LW=1
  lseg "$C_DIM" "$arrows move  +/- zoom  g/G oldest/latest  esc back" $w || lseg "$C_DIM" "$arrows +/- g/G esc" $w
  [ -s "$HIST_FILE" ] && sz=$(awk -v b="$(wc -c < "$HIST_FILE" | tr -d ' ')" 'BEGIN { printf (b >= 1048576) ? "%.1f MB" : "%.0f KB", (b >= 1048576) ? b / 1048576 : b / 1024 }')
  lseg "$C_DIM" "  $DOT $nrows rows in view" $w && lseg "$C_DIM" "  $DOT ${HIST_FILE##*/}${sz:+ $sz}" $w
  OUT+=("$L")
}

# ================================================================= MENU ====
# [p] opens the provider menu. Sampling pauses while it is open (a running
# burst is stopped), the latency pinger keeps going. Switching provider resets
# the session stats; mixing numbers from two servers would mean nothing.
MENU=""        # "" | main | list | input | busy | connect
MSEL=0; MTOP=0; MINPUT=""; MMSG=""; BUSY_PID=""; BUSY_KIND=""; BUSY_BACK=main
SRV=(); SCAN_MS=0; LAST_CUSTOM=""; PROV_ITEM=0
MAIN_LABEL=("Cloudflare" "LibreSpeed" "LibreSpeed" "LibreSpeed")
MAIN_DESC=("nearest edge (anycast)" "auto: lowest-ping public server" "pick a public server..." "custom server URL...")
E=$'\033'

# fetch server info for the current provider; sets SITE, SITE_TAG, LOCS, ...
apply_meta() {
  local meta; meta=$(get_meta) || meta=""
  IFS='|' read -r COLO CITY COUNTRY CLIENT_IP ISP <<< "$meta"
  if [ $PROV = cf ]; then
    SITE_TAG="CF ${COLO:-?}"; SITE="Cloudflare ${COLO:-?}"
    LOCS="$CITY"; [ -n "$COUNTRY" ] && LOCS="${LOCS:+$LOCS, }$COUNTRY"
  else
    SITE_TAG="LS"; SITE="LibreSpeed $LS_NAME"; LOCS=$LS_NAME
  fi
  [ -n "$meta" ]
}

reset_stats() {
  CHUNK_DN=0; CHUNK_UP=0; DN_SAMPLE=0; UP_SAMPLE=0
  DN_N=0; DN_SUM=0; DN_MIN=0; DN_MAX=0; DN_LAST=0; DN_LASTMS=0; DN_CLOCK=; DN_STATS=; DN_STATSS=; DN_NOTE=; DN_NOTEC=
  UP_N=0; UP_SUM=0; UP_MIN=0; UP_MAX=0; UP_LAST=0; UP_LASTMS=0; UP_CLOCK=; UP_STATS=; UP_STATSS=; UP_NOTE=; UP_NOTEC=
  LOADED_DN=-; LOADED_UP=-
  LAT_LINE="- - - 0 - -"; LAT_SPARK=""; LAT_SPARKW=0
  : > "$TMP/lat.log"
}

# stop a running burst or calibration (its bytes still count as data used)
abort_burst() {
  case $PHASE in
    dn|up)
      local stats mbps tb rest
      stats=$(rate_stats live $([ $PHASE = up ] && echo 1 || echo 0) "$TEST_START")
      read -r mbps tb rest <<< "$stats"; DATA_BYTES=$((DATA_BYTES + ${tb:-0}))
      stop_workers ;;
    cal_*) { kill "$CALPID" && wait "$CALPID"; } 2>/dev/null; CALPID="" ;;
  esac
  case $PHASE in dn|cal_dn) NEXT_DIR=dn ;; up|cal_up) NEXT_DIR=up ;; esac
  PHASE=gap; echo idle > "$TMP/phase"
}

switch_provider() { # cf | ls "<name TAB dl TAB ul TAB ping TAB ip>"
  abort_burst; stop_pinger
  rec_flush   # history rows never mix two providers
  if [ $1 = cf ]; then set_cf; else set_ls "$2"; fi
  MENU=connect; render
  apply_meta
  reset_stats
  start_monitor_pinger
  MENU=""; MMSG=""; NEXTMS=0
  NEXT_DIR=dn; [ $DO_DOWN = 0 ] && NEXT_DIR=up
}

open_menu()  { abort_burst; MENU=main; MSEL=$PROV_ITEM; MMSG=""; }
close_menu() { MENU=""; MMSG=""; [ $PHASE = gap ] && NEXTMS=$((NOWMS + 1000)); }
load_srv()   { SRV=(); local l; while IFS= read -r l; do SRV+=("$l"); done < "$TMP/ls_scan.txt"; }

scan_done() { # 1 = auto-pick, 2 = show list
  if [ "$1" = 1 ]; then
    local l=${SRV[0]}
    case $l in
      99999*|'') MENU=main; MMSG="no public LibreSpeed server answered" ;;
      *) PROV_ITEM=1; switch_provider ls "${l#*$'\t'}" ;;
    esac
  else
    MENU=list; MSEL=0; MTOP=0
  fi
}

start_busy() { # scan1 | scan2 | custom
  BUSY_KIND=$1; BUSY_BACK=$MENU; MENU=busy; MMSG=""
  if [ $1 = custom ]; then ls_custom "$MINPUT" > "$TMP/busy.out" 2>/dev/null &
  else ls_scan > "$TMP/busy.out" 2>/dev/null &
  fi
  BUSY_PID=$!
}

poll_busy() {
  kill -0 "$BUSY_PID" 2>/dev/null && return
  wait "$BUSY_PID" 2>/dev/null
  local rc=$? out
  BUSY_PID=""
  out=$(cat "$TMP/busy.out" 2>/dev/null)
  case $BUSY_KIND in
    scan1|scan2)
      if [ $rc = 0 ]; then load_srv; SCAN_MS=$NOWMS; scan_done ${BUSY_KIND#scan}
      else MENU=main; MMSG="could not load the LibreSpeed server list"; fi ;;
    custom)
      if [ $rc = 0 ]; then LAST_CUSTOM=$MINPUT; PROV_ITEM=3; switch_provider ls "$out"
      else MENU=input; MMSG="no LibreSpeed server answered there (${out#ERR })"; fi ;;
  esac
}

menu_pick() {
  case $MENU in
    main)
      case $MSEL in
        0) PROV_ITEM=0; switch_provider cf ;;
        1|2)
          if [ ${#SRV[@]} -gt 0 ] && [ $((NOWMS - SCAN_MS)) -lt 600000 ]; then scan_done $MSEL
          else start_busy scan$MSEL; fi ;;
        3) MENU=input; MINPUT=${LAST_CUSTOM:-https://}; MMSG="" ;;
      esac ;;
    list)
      local l=${SRV[$MSEL]}
      case $l in
        99999*) MMSG="that server did not answer the ping" ;;
        *) PROV_ITEM=2; switch_provider ls "${l#*$'\t'}" ;;
      esac ;;
    input) [ -n "$MINPUT" ] && start_busy custom ;;
  esac
}

on_key() { # one decoded key: UP DOWN ENTER ESC BS or a character
  local k=$1 n
  case $MENU in
    '')
      if [ "$VIEW" = history ]; then hist_key "$k"; return 0; fi
      case $k in
        q|Q) exit 0 ;;
        t|T|' ') [ $PHASE = gap ] && NEXTMS=0 ;;
        p|P|m|M) open_menu ;;
        h|H) open_history ;;
      esac ;;
    main|list)
      [ $MENU = main ] && n=4 || n=${#SRV[@]}
      case $k in
        UP|k)   [ $MSEL -gt 0 ] && MSEL=$((MSEL - 1)); MMSG="" ;;
        DOWN|j) [ $MSEL -lt $((n - 1)) ] && MSEL=$((MSEL + 1)); MMSG="" ;;
        ENTER)  menu_pick ;;
        ESC|q|Q|p|P) if [ $MENU = list ]; then MENU=main; MSEL=2; MMSG=""; else close_menu; fi ;;
        1|2|3|4) [ $MENU = main ] && { MSEL=$((k - 1)); menu_pick; } ;;
        r|R) [ $MENU = list ] && start_busy scan2 ;;
      esac ;;
    input)
      case $k in
        ENTER) menu_pick ;;
        ESC)   MENU=main; MSEL=3; MMSG="" ;;
        BS)    MINPUT=${MINPUT%?} ;;
        UP|DOWN) ;;
        *) case $k in [[:print:]]) [ ${#MINPUT} -lt 200 ] && MINPUT="$MINPUT$k" ;; esac ;;
      esac ;;
    busy)
      case $k in
        ESC|q|Q) { kill "$BUSY_PID" && wait "$BUSY_PID"; } 2>/dev/null; BUSY_PID=""; MENU=$BUSY_BACK ;;
      esac ;;
  esac
}

# split a burst of raw input bytes into keys (arrow keys arrive as ESC [ A)
handle_keys() {
  local s=$1
  while [ -n "$s" ]; do
    case $s in
      "$E[A"*|"${E}OA"*) on_key UP; s=${s:3} ;;
      "$E[B"*|"${E}OB"*) on_key DOWN; s=${s:3} ;;
      "$E[C"*|"${E}OC"*) on_key RIGHT; s=${s:3} ;;
      "$E[D"*|"${E}OD"*) on_key LEFT; s=${s:3} ;;
      "$E"*)  on_key ESC; s=${s:1} ;;
      $'\n'*|$'\r'*) on_key ENTER; s=${s:1} ;;
      $'\177'*|$'\b'*) on_key BS; s=${s:1} ;;
      *) on_key "${s:0:1}"; s=${s:1} ;;
    esac
  done
}

render_menu() { # cols rows -> OUT
  local C=$1 R=$2 boxed=1 maxb i n rows t lab mark
  [ $R -lt 9 ] || [ $C -lt 30 ] && boxed=0
  PWID=$((C - 2)); [ $PWID -gt 66 ] && PWID=66; PACC=214; P=()
  [ $boxed = 0 ] && PWID=$((C - 1))
  if [ $boxed = 1 ]; then header_line $((C - 1)); OUT+=("$L"); maxb=$((R - 5)); else maxb=$((R - 1)); fi
  [ -n "$MMSG" ] && maxb=$((maxb - 1))

  mb() { if [ $boxed = 1 ]; then rb; else L=" "; LW=1; fi; }
  me() { if [ $boxed = 1 ]; then re; else P+=("$L"); fi; }
  item() { # selected text desc marker
    mb
    if [ $1 = 1 ]; then la "${CSI}1;38;5;214m" "▸ "; lf "${CSI}1;38;5;231m" "$2"
    else la "" "  "; lf "$C_G" "$2"; fi
    [ -n "$4" ] && lf "${CSI}1;38;5;46m" " $BULLET"
    [ -n "$3" ] && lf "$C_DIM" "  $3"
    me
  }

  case $MENU in
    main)    t="SELECT PROVIDER" ;;
    list)    t="LIBRESPEED SERVERS (${#SRV[@]})" ;;
    input)   t="CUSTOM LIBRESPEED SERVER" ;;
    busy|connect) t="PLEASE WAIT" ;;
  esac
  [ $boxed = 1 ] && box_top "$t"

  case $MENU in
    main)
      i=0
      while [ $i -lt 4 ] && [ $i -lt $maxb ]; do
        mark=""; [ $PROV_ITEM = $i ] && mark=1
        item $([ $MSEL = $i ] && echo 1 || echo 0) "$((i + 1)) $(printf '%-11s' "${MAIN_LABEL[$i]}")" "${MAIN_DESC[$i]}" "$mark"
        i=$((i + 1))
      done ;;
    list)
      n=${#SRV[@]}; rows=$maxb; [ $rows -lt 1 ] && rows=1
      [ $MSEL -lt $MTOP ] && MTOP=$MSEL
      [ $MSEL -ge $((MTOP + rows)) ] && MTOP=$((MSEL - rows + 1))
      i=$MTOP
      while [ $i -lt $n ] && [ $i -lt $((MTOP + rows)) ]; do
        local rtt=${SRV[$i]%%$'\t'*} rest=${SRV[$i]#*$'\t'} name
        name=${rest%%$'\t'*}
        [ "$rtt" = 99999 ] && lab="    ---  " || lab="$(printf '%6s ms' "$rtt")"
        mark=""; [ $PROV = ls ] && [ "$name" = "$LS_NAME" ] && mark=1
        item $([ $MSEL = $i ] && echo 1 || echo 0) "$lab  $name" "" "$mark"
        i=$((i + 1))
      done ;;
    input)
      mb; lf "$C_DIM" "Address of a LibreSpeed server:"; me
      local room=$((PWID - 8)) shown=$MINPUT
      [ ${#shown} -gt $room ] && shown=${shown:$(( ${#shown} - room ))}
      mb; la "$C_AMB" "> "; la "$C_HI" "$shown"
      [ $((FRAME % 4)) -lt 2 ] && la "${CSI}38;5;231m" "$FULL" || la "" " "
      me
      [ $maxb -ge 3 ] && { mb; lf "$C_DIM" "e.g. https://speed.example.com"; me; } ;;
    busy)
      mb; la "$C_AMB" "${SPIN[$((FRAME % 4))]} "
      if [ "$BUSY_KIND" = custom ]; then lf "$C_G" "CHECKING ${MINPUT#*://}"
      else lf "$C_G" "PINGING PUBLIC LIBRESPEED SERVERS"; fi
      me ;;
    connect)
      mb; la "$C_AMB" "${SPIN[$((FRAME % 4))]} "; lf "$C_G" "CONNECTING"; me ;;
  esac
  [ -n "$MMSG" ] && { mb; lf "$C_RED" "$MMSG"; me; }
  [ $boxed = 1 ] && box_bot
  for t in "${P[@]}"; do OUT+=(" $t"); done

  # key hints, then a one-line live status
  L=" "; LW=1
  local up=$UPA dn=$DN; [ $UNICODE = 0 ] && { up="up"; dn="dn"; }
  case $MENU in
    main)  lseg "$C_DIM" "$up$dn move  enter select  esc close" $((C - 1)) || lseg "$C_DIM" "1-4/enter  esc" $((C - 1)) ;;
    list)  lseg "$C_DIM" "$up$dn move  enter select  r rescan  esc back" $((C - 1)) || lseg "$C_DIM" "enter  esc" $((C - 1)) ;;
    input) lseg "$C_DIM" "type the URL  enter connect  esc back" $((C - 1)) || lseg "$C_DIM" "enter  esc" $((C - 1)) ;;
    busy)  lseg "$C_DIM" "esc cancel" $((C - 1)) ;;
  esac
  OUT+=("$L")
  if [ $boxed = 1 ]; then
    local med; read -r med _ <<< "$LAT_LINE"
    L=" "; LW=1
    lkv "$DN " "$V_DN" "" $((C - 1)); lkv "  $UPA " "$V_UP" " Mbps" $((C - 1))
    lkv "  $BULLET " "$med" " ms" $((C - 1)); lseg "$C_DIM" "  $DOT sampling paused" $((C - 1))
    OUT+=("$L")
  fi
}

run_monitor() {
  # burst tuning: short requests and a 1 s warm-up suit 5 s bursts. With
  # several streams the brief pause between one stream's requests is filled by
  # the others; a single stream can't hide it, so it gets longer requests.
  DURATION=$BURST; CHUNK_SECS=0.75; WARM_MIN=1; WARM_FRAC=0.2
  [ "$STREAMS" = 1 ] && CHUNK_SECS=1.2
  if [ -n "$GAP" ]; then GAP_MS=$((GAP * 1000))
  else GAP_MS=$(( BURST * 1000 * (100 - DUTY) / DUTY )); fi
  DUTY_REAL=$(( BURST * 100000 / (BURST * 1000 + GAP_MS) ))

  init_provider say_line || die "$INIT_ERR"
  if [ $PROV = cf ]; then PROV_ITEM=0; elif [ -n "$LS_SERVER_URL" ]; then PROV_ITEM=3; LAST_CUSTOM=$LS_SERVER_URL; else PROV_ITEM=1; fi
  [ -s "$TMP/ls_scan.txt" ] && load_srv
  say_line "CONNECTING"
  if ! apply_meta && [ $PROV = cf ]; then die "cannot reach $BASE_URL - check your connection"; fi
  [ $DO_UP = 1 ] && head -c $MAX_CHUNK /dev/urandom > "$TMP/rand.bin"   # incompressible payload

  printf '\033[?1049h\033[?25l\033[2J\033[H' >&3
  IN_DASH=1
  STTY_SAVED=$(stty -g 2>/dev/null)
  stty -echo -icanon min 0 time 0 2>/dev/null
  RESIZED=1
  trap '' WINCH   # ignore resize signals; render() polls the size instead

  # state
  tick_time; SESSION_MS=$NOWMS; SCAN_MS=$NOWMS
  PHASE=gap; SAMPLE=0; FRAME=0; NEXTMS=0; LIVE_MBPS=0; TEST_EL=0; DATA_BYTES=0; DATA_S="0 MB"
  NEXT_DIR=dn; [ $DO_DOWN = 0 ] && NEXT_DIR=up
  reset_stats
  rec_reset          # first history window starts now
  echo idle > "$TMP/phase"
  start_monitor_pinger

  local keys stats mbps tb errs el m10 codes out d p
  while :; do
    tick_time
    FRAME=$((FRAME + 1))

    # read whatever bytes are waiting (several per arrow key, a whole URL
    # when pasting); the trailing x keeps $(...) from eating a newline
    keys=$(dd bs=256 count=1 2>/dev/null </dev/tty; echo x); keys=${keys%x}
    [ -n "$keys" ] && handle_keys "$keys"
    [ "$MENU" = busy ] && poll_busy

    case $PHASE in
      gap)
        if [ -z "$MENU" ] && [ $NOWMS -ge $NEXTMS ]; then
          SAMPLE=$((SAMPLE + 1))
          begin_dir $NEXT_DIR
        fi ;;
      cal_dn|cal_up)
        if ! kill -0 "$CALPID" 2>/dev/null; then
          wait "$CALPID" 2>/dev/null; CALPID=""
          out=$(cat "$TMP/cal.out" 2>/dev/null)
          d=${PHASE#cal_}; [ $d = dn ] && p=DN || p=UP
          case "$out" in
            ERR*|'')
              eval "${p}_NOTE=\"CALIBRATION FAILED: \${out#ERR }\"; ${p}_NOTEC=\$C_RED"
              after_dir $d ;;
            *) start_dir $d "${out%% *}" ;;
          esac
        fi ;;
      dn|up)
        stats=$(rate_stats live $([ $PHASE = up ] && echo 1 || echo 0) "$TEST_START")
        read -r mbps tb errs el m10 codes <<< "$stats"
        LIVE_MBPS=$mbps; TEST_EL=$el
        if [ "$el" -ge $((DURATION * 1000)) ]; then
          d=$PHASE
          finish_dir $d
          after_dir $d
        fi ;;
    esac

    [ $((NOWMS - REC_MS)) -ge $((REC_INT * 1000)) ] && rec_flush   # history row
    [ $((FRAME % 5)) = 1 ] && update_latency
    if [ $((FRAME % 300)) = 0 ]; then   # keep the latency log small
      tail -n 400 "$TMP/lat.log" > "$TMP/lat.tmp.log" 2>/dev/null && mv "$TMP/lat.tmp.log" "$TMP/lat.log"
    fi
    render
    sleep 0.2
  done
}

# ------------------------------------------------------------------ main ---
hist_setup
if [ $ONCE = 1 ]; then run_once; else run_monitor; fi
