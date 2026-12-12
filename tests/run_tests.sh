#!/usr/bin/env bash
#
#   run_tests.sh - end-to-end checks for speedtest.sh, fully offline.
#
#   A local mock server (mock_server.py) stands in for Cloudflare and
#   LibreSpeed, with every connection paced to a known speed. So besides
#   "does it run", the tests check that the measured Mbps are right.
#   No internet traffic is generated.
#
#   Needs: bash, curl, python3 (for the mock), script(1) (for the dashboard).
#   Takes about 1.5 minutes.   Usage: tests/run_tests.sh
#

HERE=$(cd "$(dirname "$0")" && pwd)
SCRIPT="$(cd "$HERE/.." && pwd)/speedtest.sh"
export LC_NUMERIC=C

# ----------------------------------------------------------- look & feel ---
if [ -t 1 ] && [ -z "${NO_COLOR:-}" ]; then
  G=$'\033[1;92m'; D=$'\033[2;32m'; R=$'\033[1;31m'; A=$'\033[1;38;5;214m'; X=$'\033[0m'; TTY=1
else
  G=; D=; R=; A=; X=; TTY=0
fi
OK='✔'; NO='✘'
case "${LC_ALL:-${LC_CTYPE:-${LANG:-}}}" in *UTF-8*|*utf-8*|*UTF8*|*utf8*) ;; *) OK='OK'; NO='XX' ;; esac

for tool in curl python3 script; do
  command -v $tool >/dev/null 2>&1 || { echo "run_tests: $tool is required"; exit 2; }
done

# ------------------------------------------------------------ test setup ---
# Everything goes into one scratch directory; the script under test also
# creates its temp dir there (TMPDIR), so we can check it cleans up after itself.
WORK=$(mktemp -d "${TMPDIR:-/tmp}/speedtest-tests.XXXXXX") || exit 2
export TMPDIR="$WORK"
python3 -I "$HERE/mock_server.py" "$WORK/port" 2>/dev/null &
MOCK=$!
i=0; while [ ! -s "$WORK/port" ] && [ $i -lt 50 ]; do sleep 0.1; i=$((i + 1)); done
PORT=$(cat "$WORK/port" 2>/dev/null)
[ -n "$PORT" ] || { echo "run_tests: mock server did not start"; kill $MOCK; exit 2; }
BASE="http://127.0.0.1:$PORT"
export SPEEDTEST_URL="$BASE/cf"                    # Cloudflare -> mock
export SPEEDTEST_LS_LIST="$BASE/ls/servers.php"    # LibreSpeed list -> mock
export SPEEDTEST_HISTORY="$WORK/history.csv"       # never touch the real history

finish() {
  kill $MOCK 2>/dev/null; wait $MOCK 2>/dev/null
  rm -f "$WORK"/port "$WORK"/case.log "$WORK"/*.json "$WORK"/*.err "$WORK"/*.rec "$WORK"/*.txt "$WORK"/*.csv
  rmdir "$WORK" 2>/dev/null
}
trap finish EXIT
trap 'exit 130' INT TERM

# --------------------------------------------------------------- helpers ---
PASS=0; FAIL=0; T_START=$SECONDS; DETAIL=""

run_case() { # title function
  local t0=$SECONDS
  DETAIL=""
  [ $TTY = 1 ] && printf '  %s…%s %s' "$D" "$X" "$1"
  if "$2" > "$WORK/case.log" 2>&1; then
    PASS=$((PASS + 1))
    [ $TTY = 1 ] && printf '\r\033[K'
    printf '  %s%s%s %s %s%s(%ds)%s\n' "$G" "$OK" "$X" "$1" "$D" "${DETAIL:+$DETAIL  }" $((SECONDS - t0)) "$X"
  else
    FAIL=$((FAIL + 1))
    [ $TTY = 1 ] && printf '\r\033[K'
    printf '  %s%s %s%s %s(%ds)%s\n' "$R" "$NO" "$1" "$X" "$D" $((SECONDS - t0)) "$X"
    [ -n "$DETAIL" ] && printf '      %s%s%s\n' "$R" "$DETAIL" "$X"
  fi
}
section() { printf '\n  %s%s%s\n' "$A" "$1" "$X"; }

# read a field from the --json output: json FILE KEY [SUBKEY]
json() { python3 -I -c 'import json,sys; d=json.load(open(sys.argv[1]))
for k in sys.argv[2:]: d=d[k]
print(d)' "$@" 2>/dev/null; }

# is $1 within [$2, $3]?
between() { awk -v v="$1" -v lo="$2" -v hi="$3" 'BEGIN { exit !(v != "" && v >= lo && v <= hi) }'; }

# check a one-shot JSON result: file provider expected_mbps
check_speeds() {
  local f=$1 dl ul ping prov
  prov=$(json "$f" server provider); dl=$(json "$f" download_mbps)
  ul=$(json "$f" upload_mbps); ping=$(json "$f" ping_ms)
  DETAIL="down ${dl:-?} / up ${ul:-?} Mbps, expected ~$3"
  [ "$prov" = "$2" ] || { DETAIL="provider is '${prov:-?}', expected '$2'"; return 1; }
  # within -15% / +5% of the paced rate (request gaps can only make it slower)
  between "$dl" "$(awk -v e="$3" 'BEGIN{print e*0.85}')" "$(awk -v e="$3" 'BEGIN{print e*1.05}')" || return 1
  between "$ul" "$(awk -v e="$3" 'BEGIN{print e*0.85}')" "$(awk -v e="$3" 'BEGIN{print e*1.05}')" || return 1
  between "$ping" 0.01 1000 || { DETAIL="ping is '${ping:-?}'"; return 1; }
}

# run the dashboard in a pseudo-terminal: rec_file cols rows keys_fn args...
# keys_fn prints the key presses (with sleeps) that drive the session.
pty_run() {
  local rec=$1 cols=$2 rows=$3 keys=$4; shift 4
  local cmd="stty rows $rows cols $cols; exec bash '$SCRIPT' $*"
  if script --version 2>/dev/null | grep -q util-linux; then
    $keys | script -q -e -c "$cmd" "$rec" >/dev/null 2>&1     # Linux
  else
    $keys | script -q "$rec" bash -c "$cmd" >/dev/null 2>&1   # macOS / BSD
  fi
}
screen() { python3 -I "$HERE/screen.py" "$@"; }   # rec cols rows -> plain text
keys_quit_8()  { sleep 8;  printf q; }
keys_quit_13() { sleep 13; printf q; }
keys_menu()    { sleep 5; printf p; sleep 1; printf 2; sleep 7; printf q; }
keys_quit_25() { sleep 25; printf q; }
# history view: open, zoom out, scroll left, zoom in twice, oldest, latest, back, quit
keys_history() {
  sleep 4; printf h; sleep 2; printf -- -; sleep 1.5
  printf '\033[D\033[D\033[D\033[D\033[D'; sleep 1
  printf +; sleep 0.5; printf +; sleep 1.5; printf g; sleep 1.5; printf G; sleep 1
  printf '\033'; sleep 1; printf q
}
keys_history_small() { sleep 4; printf h; sleep 3; printf q; sleep 1; printf q; }

# one CSV field: csv_field FILE LINE_NO FIELD_NO
csv_field() { awk -F, -v l="$2" -v f="$3" 'NR == l { print $f }' "$1"; }

# a synthetic week of history: 5-minute rows with wavy speeds and a 6 h gap
make_history() {
  awk -v now="$(date +%s)" 'BEGIN {
    print "timestamp,epoch,interval_s,download_mbps,upload_mbps,ping_ms,jitter_ms,loaded_down_ms,loaded_up_ms,down_samples,up_samples,provider,server"
    for (i = 2000; i >= 1; i--) {
      t = now - i * 300
      if (t > now - 86400 - 21600 && t < now - 86400) continue
      printf "2026-01-01T00:00:00+0000,%d,300,%.2f,%.2f,%.1f,2.50,40,35,4,4,cloudflare,\"Cloudflare MCK\"\n",
             t, 600 + 300 * sin(i / 40), 150 + 50 * cos(i / 30), 25 + 10 * sin(i / 17)
    }
  }' > "$1"
}

# ----------------------------------------------------------------- cases ---
t_syntax() { bash -n "$SCRIPT"; }

t_help() {
  local out; out=$(bash "$SCRIPT" -h) || return 1
  printf '%s' "$out" | grep -q -- '--provider' && printf '%s' "$out" | grep -q -- '--duty'
}

t_bad_options() {
  bash "$SCRIPT" --bogus >/dev/null 2>&1;        [ $? = 2 ] || { DETAIL="--bogus not rejected"; return 1; }
  bash "$SCRIPT" --duty 0 >/dev/null 2>&1;       [ $? = 1 ] || { DETAIL="--duty 0 not rejected"; return 1; }
  bash "$SCRIPT" --streams 99 >/dev/null 2>&1;   [ $? = 1 ] || { DETAIL="--streams 99 not rejected"; return 1; }
  bash "$SCRIPT" --provider foo >/dev/null 2>&1; [ $? = 1 ] || { DETAIL="--provider foo not rejected"; return 1; }
}

t_needs_terminal() {
  bash "$SCRIPT" < /dev/null > "$WORK/out.txt" 2>&1
  [ $? = 1 ] && grep -q 'interactive terminal' "$WORK/out.txt"
}

t_cf_once() {
  bash "$SCRIPT" --once --json -t 3 > "$WORK/cf.json" 2> "$WORK/cf.err" || { DETAIL=$(tail -1 "$WORK/cf.err"); return 1; }
  check_speeds "$WORK/cf.json" cloudflare 200     # 4 streams x 50 Mbit/s
}

t_cf_single() {
  bash "$SCRIPT" --once --json -t 3 --single > "$WORK/single.json" 2> "$WORK/single.err" || { DETAIL=$(tail -1 "$WORK/single.err"); return 1; }
  check_speeds "$WORK/single.json" cloudflare 50  # 1 stream x 50 Mbit/s
}

t_cf_meta_formats() {
  # Cloudflare's /meta has changed shape over time; all variants must give "MCK"
  local site colo isp
  for site in cf cfobj cfnometa; do
    SPEEDTEST_URL="$BASE/$site" bash "$SCRIPT" --once --json -t 3 --no-upload > "$WORK/meta.json" 2> "$WORK/meta.err" ||
      { DETAIL="$site: $(tail -1 "$WORK/meta.err")"; return 1; }
    colo=$(json "$WORK/meta.json" server colo)
    [ "$colo" = MCK ] || { DETAIL="$site: data centre parsed as '$colo', expected 'MCK'"; return 1; }
  done
  isp=$(SPEEDTEST_URL="$BASE/cfobj" bash "$SCRIPT" --once --json -t 3 --no-upload 2>/dev/null > "$WORK/meta.json"; json "$WORK/meta.json" client isp)
  [ "$isp" = "Mock ISP" ] || { DETAIL="cfobj: ISP parsed as '$isp'"; return 1; }
  DETAIL="flat, nested (\"colo\": {\"iata\": ...}) and trace-only all give MCK"
}

t_ls_auto() {
  bash "$SCRIPT" --once --json -t 3 --provider librespeed > "$WORK/ls.json" 2> "$WORK/ls.err" || { DETAIL=$(tail -1 "$WORK/ls.err"); return 1; }
  local name; name=$(json "$WORK/ls.json" server city)
  [ "$name" = "Fast (mock)" ] || { DETAIL="picked '${name:-?}', expected the lowest-ping 'Fast (mock)'"; return 1; }
  check_speeds "$WORK/ls.json" librespeed 120     # 4 x 30 Mbit/s
}

t_ls_custom() {
  bash "$SCRIPT" --once --json -t 3 --server "$BASE/ls/custom" > "$WORK/custom.json" 2> "$WORK/custom.err" || { DETAIL=$(tail -1 "$WORK/custom.err"); return 1; }
  check_speeds "$WORK/custom.json" librespeed 80  # 4 x 20 Mbit/s
}

t_ls_no_backend() {
  bash "$SCRIPT" --once -t 3 --server "$BASE/nothing" > "$WORK/out.txt" 2>&1
  [ $? = 1 ] && grep -q 'no LibreSpeed backend' "$WORK/out.txt" || { DETAIL=$(tail -1 "$WORK/out.txt"); return 1; }
}

t_broken_server() {
  SPEEDTEST_URL="$BASE/broken" bash "$SCRIPT" --once -t 3 > "$WORK/out.txt" 2>&1
  [ $? = 1 ] && grep -q 'calibration failed - empty reply' "$WORK/out.txt" || { DETAIL=$(tail -1 "$WORK/out.txt"); return 1; }
  DETAIL="reports: $(grep -o 'calibration failed.*' "$WORK/out.txt")"
}

t_unreachable() {
  SPEEDTEST_URL="http://127.0.0.1:1" bash "$SCRIPT" --once -t 3 > "$WORK/out.txt" 2>&1
  [ $? = 1 ] && grep -q 'cannot reach' "$WORK/out.txt" || { DETAIL=$(tail -1 "$WORK/out.txt"); return 1; }
}

t_dash_measures() {
  # also sends ~20 resize signals a second: they used to break screen writes
  pty_run "$WORK/dash.rec" 100 24 keys_quit_13 -b 3 -d 50 --streams 4 &
  local job=$! pid="" i=0
  while [ -z "$pid" ] && [ $i -lt 30 ]; do sleep 0.2; pid=$(pgrep -f "speedtest.sh -b 3 -d 50 --streams 4" | head -1); i=$((i + 1)); done
  while kill -0 $job 2>/dev/null; do [ -n "$pid" ] && kill -WINCH "$pid" 2>/dev/null; sleep 0.05; done
  screen "$WORK/dash.rec" 100 24 > "$WORK/dash.txt"
  local frames; frames=$(head -1 "$WORK/dash.txt")
  grep -q 'MIN [0-9]' "$WORK/dash.txt"       || { DETAIL="no measurement shown ($frames)"; return 1; }
  grep -q 'session ended' "$WORK/dash.txt"   || { DETAIL="no session summary after quitting"; return 1; }
  grep -Eq 'Interrupted|line [0-9]+:|command not found|syntax error' "$WORK/dash.txt" && { DETAIL="shell errors in output"; return 1; }
  grep -q 'oversize=0' "$WORK/dash.txt"      || { DETAIL="frame overflowed 100x24 ($frames)"; return 1; }
  DETAIL="${frames%% *}, $(grep -o 'DOWNLOAD  MIN [^(]*' "$WORK/dash.txt" | head -1)"
}

t_dash_layouts() {
  local s jobs=""
  for s in 60x16 30x24 22x4; do
    pty_run "$WORK/lay_$s.rec" ${s%x*} ${s#*x} keys_quit_8 -b 3 -d 50 &
    jobs="$jobs $!"
  done
  wait $jobs   # only these three; a bare `wait` would also wait for the mock server
  for s in 60x16 30x24 22x4; do
    screen "$WORK/lay_$s.rec" ${s%x*} ${s#*x} > "$WORK/lay_$s.txt"
    grep -q 'oversize=0' "$WORK/lay_$s.txt" || { DETAIL="$s: $(head -1 "$WORK/lay_$s.txt")"; return 1; }
    grep -q 'frames=[1-9]' "$WORK/lay_$s.txt" || { DETAIL="$s: nothing drawn"; return 1; }
  done
  DETAIL="60x16, 30x24 and 22x4 all fit"
}

t_dash_menu() {
  pty_run "$WORK/menu.rec" 90 24 keys_menu -b 3 -d 50
  screen "$WORK/menu.rec" 90 24 > "$WORK/menu.txt"
  grep -q 'SELECT PROVIDER' "$WORK/menu.txt" || { DETAIL="menu did not open"; return 1; }
  grep -q 'LS · Fast (mock)\|LS - Fast (mock)' "$WORK/menu.txt" || { DETAIL="did not switch to LibreSpeed"; return 1; }
  grep -q 'via LibreSpeed Fast (mock)' "$WORK/menu.txt" || { DETAIL="session summary does not name the new provider"; return 1; }
  DETAIL="Cloudflare -> LibreSpeed 'Fast (mock)'"
}

t_hist_once() {
  local h="$WORK/once.csv"
  SPEEDTEST_HISTORY="$h" bash "$SCRIPT" --once -t 3 --no-upload > /dev/null 2>&1 || { DETAIL="first run failed"; return 1; }
  SPEEDTEST_HISTORY="$h" bash "$SCRIPT" --once -t 3 --no-upload > /dev/null 2>&1 || { DETAIL="second run failed"; return 1; }
  [ "$(grep -c '^timestamp,' "$h")" = 1 ] || { DETAIL="header written more than once"; return 1; }
  [ "$(wc -l < "$h" | tr -d ' ')" = 3 ] || { DETAIL="expected header + 2 rows, got $(wc -l < "$h" | tr -d ' ') lines"; return 1; }
  local dn; dn=$(csv_field "$h" 3 4)
  between "$dn" 170 210 || { DETAIL="download in CSV is '$dn', expected ~200"; return 1; }
  [ "$(csv_field "$h" 3 12)" = cloudflare ] || { DETAIL="provider column wrong"; return 1; }
  rm -f "$h"   # deleting the file at any time must be fine
  SPEEDTEST_HISTORY="$h" bash "$SCRIPT" --once -t 3 --no-upload > /dev/null 2>&1
  [ "$(head -1 "$h" | cut -d, -f1)" = timestamp ] && [ "$(wc -l < "$h" | tr -d ' ')" = 2 ] ||
    { DETAIL="not recreated after delete"; return 1; }
  DETAIL="appends across restarts, recreated after delete, down $dn Mbps"
}

t_hist_rotation() {
  local h="$WORK/rot.csv" i=0
  echo "timestamp,epoch,x" > "$h"
  while [ $i -lt 30 ]; do echo "2026-01-01T00:00:00+0000,1767225600,300,1,1,1,1,1,1,1,1,cloudflare,\"filler row for the rotation test\"" >> "$h"; i=$((i + 1)); done
  SPEEDTEST_HISTORY="$h" bash "$SCRIPT" --once -t 3 --no-upload --history-size 1 > /dev/null 2>&1
  [ -s "$WORK/rot.1.csv" ] || { DETAIL="no rotated file rot.1.csv"; return 1; }
  [ "$(grep -c filler "$WORK/rot.1.csv")" = 30 ] || { DETAIL="old rows not in the rotated file"; return 1; }
  [ "$(wc -l < "$h" | tr -d ' ')" = 2 ] || { DETAIL="new file should hold header + 1 row"; return 1; }
  DETAIL="$(wc -c < "$WORK/rot.1.csv" | tr -d ' ') bytes > 1 KB limit -> rot.1.csv, fresh file started"
}

t_hist_dashboard() {
  local h="$WORK/dash_hist.csv" rows dn
  SPEEDTEST_HISTORY="$h" pty_run "$WORK/hist.rec" 100 24 keys_quit_25 -b 3 -d 50 --record-every 10
  rows=$(( $(wc -l < "$h" 2>/dev/null || echo 1) - 1 ))
  [ "$rows" -ge 2 ] || { DETAIL="expected >= 2 rows in 25 s at --record-every 10, got $rows"; return 1; }
  dn=$(awk -F, 'NR > 1 && $4 != "" { print $4; exit }' "$h")
  between "$dn" 170 210 || { DETAIL="download in CSV is '$dn', expected ~200"; return 1; }
  DETAIL="$rows rows in 25 s, down $dn Mbps"
}

t_hist_view() {
  local h="$WORK/week.csv"
  make_history "$h"
  SPEEDTEST_HISTORY="$h" pty_run "$WORK/view.rec" 100 30 keys_history -b 3 -d 50
  screen "$WORK/view.rec" 100 30 > "$WORK/view.txt"
  local z
  for z in "HISTORY · 7d · live" "HISTORY · 14d" "HISTORY · 3d"; do
    grep -q "$z" "$WORK/view.txt" || { DETAIL="never showed '$z'"; return 1; }
  done
  grep -q "until" "$WORK/view.txt"            || { DETAIL="scrolling back never left live mode"; return 1; }
  grep -q 'DOWNLOAD.*min .* avg .* max' "$WORK/view.txt" || { DETAIL="no min/avg/max stats"; return 1; }
  grep -q 'oversize=0' "$WORK/view.txt"       || { DETAIL="$(head -1 "$WORK/view.txt")"; return 1; }
  grep -q 'SAMPLING\|NEXT' "$WORK/view.txt"   || { DETAIL="did not return to the dashboard"; return 1; }
  DETAIL="7d -> 14d -> 3d zoom, scroll, oldest/latest, back"
}

t_hist_small() {
  local h="$WORK/week2.csv" s
  make_history "$h"
  for s in 50x14 30x8; do
    SPEEDTEST_HISTORY="$h" pty_run "$WORK/hs_$s.rec" ${s%x*} ${s#*x} keys_history_small -b 3 -d 50 &
    local j=$!; wait $j
    screen "$WORK/hs_$s.rec" ${s%x*} ${s#*x} > "$WORK/hs_$s.txt"
    grep -q 'oversize=0' "$WORK/hs_$s.txt" || { DETAIL="$s: $(head -1 "$WORK/hs_$s.txt")"; return 1; }
  done
  grep -q 'HISTORY' "$WORK/hs_50x14.txt" || { DETAIL="50x14: history view not shown"; return 1; }
  DETAIL="50x14 (boxed) and 30x8 (sparklines) fit"
}

t_hist_unwritable() {
  bash "$SCRIPT" --once -t 3 --no-upload --history /nonexistent-dir/h.csv > "$WORK/out.txt" 2>&1 ||
    { DETAIL="run failed: $(tail -1 "$WORK/out.txt")"; return 1; }
  grep -q 'history off: cannot write' "$WORK/out.txt" || { DETAIL="no warning shown"; return 1; }
}

t_hangup_cleanup() {
  # closing the terminal mid-test (SIGHUP) must still remove the temp files
  bash "$SCRIPT" --once -t 3 > /dev/null 2>&1 &
  local p=$! left
  sleep 4; kill -HUP $p; wait $p 2>/dev/null
  left=$(ls -d "$WORK"/speedtest.* 2>/dev/null)
  [ -z "$left" ] || { DETAIL="left behind: $left"; return 1; }
}

t_cleanup() {
  local left; left=$(ls -d "$WORK"/speedtest.* 2>/dev/null)
  [ -z "$left" ] || { DETAIL="left behind: $left"; return 1; }
}

# ------------------------------------------------------------------ main ---
printf '\n  %s░▒▓ SPEEDTEST.SH TEST SUITE ▓▒░%s  %soffline, mock server on port %s%s\n' "$G" "$X" "$D" "$PORT" "$X"

section "BASICS"
run_case "script has no syntax errors"                 t_syntax
run_case "--help lists the options"                    t_help
run_case "bad options are rejected"                    t_bad_options
run_case "dashboard refuses to run without a terminal" t_needs_terminal

section "MEASUREMENT (one-shot mode)"
run_case "Cloudflare, 4 streams: correct speeds"       t_cf_once
run_case "Cloudflare, single stream: correct speeds"   t_cf_single
run_case "server info: every Cloudflare format parses" t_cf_meta_formats
run_case "LibreSpeed auto: picks lowest-ping server"   t_ls_auto
run_case "LibreSpeed custom --server URL"              t_ls_custom

section "ERRORS"
run_case "custom URL without LibreSpeed: clear error"  t_ls_no_backend
run_case "server hangs up: reason is reported"         t_broken_server
run_case "server unreachable: clear error"             t_unreachable

section "DASHBOARD"
run_case "measures, survives resizes, quits cleanly"   t_dash_measures
run_case "small terminals: every layout fits"          t_dash_layouts
run_case "provider menu switches to LibreSpeed"        t_dash_menu

section "HISTORY"
run_case "one-shot rows: append, restart, delete"      t_hist_once
run_case "file rotates past the size limit"            t_hist_rotation
run_case "dashboard writes a row per interval"         t_hist_dashboard
run_case "history view: zoom, scroll, back"            t_hist_view
run_case "history view fits small terminals"           t_hist_small
run_case "unwritable history file: warns, still runs"  t_hist_unwritable

section "CLEANUP"
run_case "terminal closed mid-test: temp files removed" t_hangup_cleanup
run_case "temp files are cleaned up"                   t_cleanup

TOTAL=$((PASS + FAIL))
printf '\n  %s%s%s\n' "$D" "──────────────────────────────────────────────────" "$X"
if [ $FAIL = 0 ]; then
  printf '  %s%s ALL %d CHECKS PASSED%s  %s(%ds)%s\n\n' "$G" "$OK" "$TOTAL" "$X" "$D" $((SECONDS - T_START)) "$X"
else
  printf '  %s%s %d of %d checks failed%s  %s(%ds)%s\n\n' "$R" "$NO" "$FAIL" "$TOTAL" "$X" "$D" $((SECONDS - T_START)) "$X"
fi
[ $FAIL = 0 ]
