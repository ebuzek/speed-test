```
███ ███ ███ ███ ██     ███ ███ ███ ███
█   █ █ █   █   █ █     █  █   █    █
███ ███ ███ ███ █ █     █  ███ ███  █
  █ █   █   █   █ █     █  █     █  █
███ █   ███ ███ ██      █  ███ ███  █
```

**A retro terminal speed test and long-term speed monitor in a single command line script.**

The live dashboard (download measuring, upload showing its last result):

```
 ░▒▓ SPEEDTEST MONITOR ▓▒░  CF AMS · Amsterdam, NL · Example ISP      22:49:16

 ╔═ ▼ DOWNLOAD ═══════════════════════╗ ╔═ ▲ UPLOAD ═════════════════════════╗
 ║                                    ║ ║                                    ║
 ║       ███ ███ ███   ███            ║ ║       ███  █  ███   ███            ║
 ║       █ █   █ █ █     █            ║ ║         █ ██    █   █ █            ║
 ║       ███ ███ █ █   ███            ║ ║       ███  █    █   ███            ║
 ║         █ █   █ █   █              ║ ║       █    █    █     █            ║
 ║       ███ ███ ███ █ ███ Mbps       ║ ║       ███ ███   █ █ ███ Mbps       ║
 ║                                    ║ ║                                    ║
 ║ ▕███████████████████████████████▌▏ ║ ║ ▕████████████████████████▉░░░░░░░▏ ║
 ║  1         10        100        1G ║ ║  1         10        100        1G ║
 ║                                    ║ ║                                    ║
 ║ ● MEASURING ━━━━━━━━━━━───── 3.6s  ║ ║ LAST 22:49:08 · 7s ago             ║
 ║ MIN 919  AVG 919  MAX 919          ║ ║ MIN 218  AVG 218  MAX 218          ║
 ║ LOADED PING 40.7 ms                ║ ║ LOADED PING 43.5 ms                ║
 ╚════════════════════════════════════╝ ╚════════════════════════════════════╝
 ╔═ ● LATENCY ═══════════════════════════════════════════════════════════════╗
 ║ PING 27.1 ms   JITTER 8.07 ms   MIN 20.4 ms                               ║
 ║ ▅█▇█▇▇█▇▇█▇▅▅▅▅▇█▇███▇▇██▄▅▅▄▇▇█▇█▇                                       ║
 ╚═══════════════════════════════════════════════════════════════════════════╝
 ▼ SAMPLING  DATA 717 MB  [t] now [p] server [h] history [q] quit
```

The history view (`h`), here a week with evening slowdowns and a 4-hour gap
(the dotted baseline); the cursor `│` is on one evening:

```
 ░▒▓ SPEEDTEST MONITOR ▓▒░  CF AMS · Amsterdam, NL · Example ISP       22:49:26
 ╔═ ● HISTORY · 7d · live ════════════════════════════════════════════════════╗
 ║ ▼ DOWNLOAD                                  min 645  avg 899  max 955 Mbps ║
 ║  1000 ▄▅▅▅▅▅▅▄  ▅▅▅▅▅▅▅▂ ▃▅▅▅▅▅▅▅  ▄▅▅▅▅▅▅▅  ▅▅▅▅▅▅▅▄ ▅▅▅▅▅▅▅▅▁│▄▅▅▅▅▅▅▅   ║
 ║       ████████▄█████████▄█████████▄████████▅▇████████ █████████▄████████▆▅ ║
 ║       ███████████████████████████████████████████████ ████████████████████ ║
 ║       ███████████████████████████████████████████████ ████████████████████ ║
 ║     0 ███████████████████████████████████████████████·████████████████████ ║
 ║ ▲ UPLOAD                                    min 164  avg 210  max 223 Mbps ║
 ║   500                                                          │           ║
 ║                                                                │           ║
 ║       ▅▅▅▅▅▅▅▅▃▄▅▅▅▅▅▅▅▅▃▅▅▅▅▅▅▅▅▄▃▅▅▅▅▅▅▅▅▃▄▅▅▅▅▅▅▅▅ ▅▅▅▅▅▅▅▅▄▃▅▅▅▅▅▅▅▅▄▃ ║
 ║     0 ███████████████████████████████████████████████·████████████████████ ║
 ║ ● PING                                     min 17.0  avg 20.6  max 34.0 ms ║
 ║    50                                                          │           ║
 ║                                                                │           ║
 ║               █▃       ▁█        ▄▇        ▆▄                 ▂█        ▅▇ ║
 ║       █▆▇▇▆▇▇▇██▆▇▇▆▇▇▆███▇▇▆▇▇▆▇██▇▇▆▆▇▆▆▇██▇▇▆▇▇▆▇█ ▆▇▆▇▇▆▇▇███▆▇▇▆▇▇▆██ ║
 ║     0 ███████████████████████████████████████████████·████████████████████ ║
 ║       05.12       07.12       08.12       09.12       10.12       12.12    ║
 ╟════════════════════════════════════════════════════════════════════════════╢
 ║ 11.12 19:38-22:07  ▼ 704  ▲ 178 Mbps  ● 30.6 ms  jitter 3.38               ║
 ╚════════════════════════════════════════════════════════════════════════════╝
```

Both screenshots are real output (colours stripped), recorded at 80x24 against
the offline mock server with synthetic history data. In a terminal everything
is in colour: cyan-to-magenta for download, sunset tones for upload, green to
red for ping.

## Quick start

```sh
./speedtest.sh                 # live dashboard (quit with q)
./speedtest.sh --once          # one full test, printed report
./speedtest.sh --once --json   # one test, JSON on stdout
tests/run_tests.sh             # offline self-check (~3 minutes)
```

## Overview

One bash script, no installation: it measures download, upload, ping and
jitter against Cloudflare's speed-test network or a LibreSpeed server, shows
everything on a live full-screen dashboard, and records a history you can
browse as animated charts.

Highlights:

- Accurate numbers: parallel streams, warm-up discarded, only delivered bytes
  counted. Results line up with Ookla/Cloudflare-style tests; `--single` uses
  the same single-connection method as Google's test (M-Lab NDT7).
- Live dashboard with gauges, sparklines and animations; adapts to any
  terminal size down to 20x4.
- Continuous sampling with a tunable duty cycle, so you choose how much data
  it uses.
- Providers: Cloudflare (default), the public LibreSpeed servers, or your own
  LibreSpeed server, switchable at runtime.
- History in a CSV file with size-based rotation, and an animated, zoomable
  history view.
- Offline test suite with a mock server.

Requirements: bash 3.2+ (the stock macOS bash is fine), curl, awk, and on
macOS perl (for a sub-second clock; preinstalled). The tests also need
python3 and `script`.

## Manual

### Modes

**Dashboard** (default). Runs until you quit. It alternates short download
and upload *bursts* with pauses in between; download and upload are never
measured at the same time, because they would disturb each other. Ping runs
once a second the whole time (twice a second during a burst).

**One-shot** (`--once`). Pings 20 times, then measures download and upload
for `--time` seconds each and prints a results box. `--json` prints the
result as JSON on stdout and the UI on stderr. It also adds one history row.

### Options

| Option | Meaning | Default |
|---|---|---|
| `--once` | single test and report instead of the dashboard | |
| `-b, --burst SEC` | dashboard: length of each burst (min 3) | 5 |
| `-d, --duty PCT` | dashboard: share of time spent measuring | 25 |
| `-i, --gap SEC` | dashboard: fixed pause between bursts (overrides `--duty`) | |
| `-t, --time SEC` | `--once`: seconds per direction | 10 |
| `-p, --provider P` | `cloudflare` or `librespeed` (lowest-ping public server) | cloudflare |
| `--server URL` | use your own LibreSpeed server | |
| `-s, --streams N` | parallel connections (1-32) | 4 |
| `--single` | one connection, like Google's speed test | |
| `--no-download`, `--no-upload` | skip a direction | |
| `--history FILE` | history CSV | `history.csv` next to the script |
| `--no-history` | don't record history | |
| `--record-every SEC` | one history row per SEC seconds (min 10) | 300 |
| `--history-size KB` | rotate the CSV above this size | about one week of rows |
| `-j, --json` | JSON result on stdout (implies `--once`) | |
| `-n, --no-color` | plain output (`--once` only) | |
| `-h, --help` | help | |

Environment: `SPEEDTEST_URL` (Cloudflare-style base URL),
`SPEEDTEST_LS_LIST` (LibreSpeed server list URL), `SPEEDTEST_HISTORY`
(history file), `NO_COLOR` (plain `--once` output).

### Keys

| Where | Key | Action |
|---|---|---|
| dashboard | `t` / space | start the next burst now |
| | `p` | provider menu |
| | `h` | history view |
| | `q` | quit (prints a session summary) |
| provider menu | arrows or `j`/`k`, Enter, `1`-`4` | choose |
| | `r` | rescan LibreSpeed servers (in the server list) |
| | `esc` / `q` | back |
| history view | left/right | move the cursor (scrolls at the edges) |
| | `+` / `-` | zoom: 1h, 3h, 12h, 24h, 3d, 7d, 14d |
| | `g` / `G` | jump to the oldest / latest data |
| | `esc` / `h` / `q` | back to the dashboard |

### Reading the dashboard

- **Big number + gauge**: the speed (log scale, 1 Mbps to 1 Gbps, extends to
  10 Gbps). While a burst runs it shows the last ~2 s; afterwards, the
  measured result.
- **Status line**: a progress bar while measuring, a wave in the gauge while
  calibrating, a countdown bar before the next burst, or when the last result
  was taken.
- **MIN/AVG/MAX**: over this session (reset when you switch provider).
- **LOADED PING**: latency while the line was busy. Much higher than idle
  ping means bufferbloat.
- **Latency panel**: median ping and jitter of the last 30 idle samples, and
  a sparkline coloured green (low) to red (high).
- **Jitter** is the average change between consecutive pings. Under 5 ms is
  excellent; over 30 ms makes calls choppy.
- **Footer**: what happens next, data used (and the hourly rate), recording
  status.
- A red panel note such as `CALIBRATION FAILED: connection reset` or
  `3 REFUSED (HTTP_429x3)` means the server refused or dropped requests.
  `HTTP 429` is rate limiting. The time lost to refused requests is not
  counted against your speed.

### Providers

- **Cloudflare** (default): `speed.cloudflare.com` is anycast, so you reach
  the nearest Cloudflare data centre. These are the endpoints Cloudflare's own
  test page uses; they are not a documented API and may rate-limit.
- **LibreSpeed auto**: downloads the public server list (about 20 volunteer
  servers), pings all of them and uses the fastest. Public servers vary in
  capacity and may cap a fast line.
- **LibreSpeed custom**: any LibreSpeed server, e.g. your own Docker instance.
  `--server https://speed.example.com` works whether the backend sits under
  `/backend/` or at the root.

Switching provider resets the session statistics.

### History

Every `--record-every` seconds the dashboard appends one row with the averages
of that window to the history CSV. Windows without samples are skipped, so
restarts and pauses simply leave gaps. Restarting continues the same file.
You can delete the file at any time; the next write recreates it.

Rotation is by size, not age, because gaps make age meaningless: when the file
exceeds `--history-size` (by default about one week of rows, ~260 KB at 5
minutes) it is renamed to `history.1.csv`, replacing the previous one,
and a new file starts. The history view reads both files, so you always have
one to two weeks.

Columns:

```
timestamp,epoch,interval_s,download_mbps,upload_mbps,ping_ms,jitter_ms,
loaded_down_ms,loaded_up_ms,down_samples,up_samples,provider,server
2026-12-12T21:05:00+0100,1765569900,300,927.40,201.20,37.7,8.85,47.7,36.3,8,7,cloudflare,"Cloudflare PRG"
```

`timestamp` is local time with offset, `epoch` is Unix time, and the row
covers the `interval_s` seconds before it (0 for `--once` runs). Empty fields
mean "not measured in that window".

### Data usage

Measuring speed means filling the line, so data use is set by how often and
how long you measure, not by the tool:

```
data per hour ≈ (download + upload Mbps) / 2 × duty% / 8 × 3600 MB
```

At 500/100 Mbps and the default 25% duty that is about 34 GB per hour. The
dashboard footer shows the running total and the hourly rate.


## Long-running monitoring (e.g. one sample every 5 minutes for a week)

If you only care about one measurement per 5 minutes, don't use the duty
cycle; use a fixed pause sized so that one download and one upload burst
happen every 5 minutes:

```sh
./speedtest.sh -b 3 -i 147
```

- `-b 3`: the shortest burst (3 s; about 2 s of it is measured after warm-up).
- `-i 147`: pause 147 s between bursts. The cycle is
  download 3 s, pause 147 s, upload 3 s, pause 147 s = 300 s.
- History already records one row per 5 minutes (`--record-every 300`), so
  each row holds one download and one upload sample.

Keep it running without an open terminal, and stop the Mac from sleeping
(sleep would leave gaps):

```sh
tmux new -d -s speed 'caffeinate -i ./speedtest.sh -b 3 -i 147'
tmux attach -t speed     # look at it; detach again with Ctrl-b d
```

It still uses a lot of data, because each sample fills a fast line for a
moment. At about 930/220 Mbps:

| Setting | Per sample cycle | Per day | Per week |
|---|---|---|---|
| `-b 3 -i 147` (every 5 min) | ~430 MB | ~125 GB | ~870 GB |
| `-b 3 -i 447 --record-every 900` (every 15 min) | ~430 MB | ~40 GB | ~290 GB |
| default (`-b 5 -d 25`) | | ~1.3 TB | ~9 TB |

On top of that the once-a-second ping adds roughly 2-4 GB per week (an
estimate; each ping opens a new connection).

Without a terminal at all, loop the one-shot mode. It uses a bit more data
per sample, because it recalibrates and runs a 20-ping test every time:

```sh
while true; do ./speedtest.sh --once -t 3 > /dev/null; sleep 290; done
```


## Implementation notes (for picking this up later)

### Files

```
speedtest.sh           the whole program (~2000 lines of bash + awk)
tests/run_tests.sh     offline end-to-end test suite with a checkmark report
tests/mock_server.py   local mock of Cloudflare + LibreSpeed, paced to known speeds
tests/screen.py        turns a recorded dashboard session into plain text
```

### Constraints that shaped the code

- **bash 3.2** (stock macOS): no associative arrays, no fractional
  `read -t`, no `$EPOCHREALTIME`. The clock comes from bash 5's
  `$EPOCHREALTIME`, GNU `date +%N` or perl, whichever is available
  (`now`, `tick_time`).
- **macOS awk** counts bytes, not characters, so `length()` is never used on
  box-drawing or block characters; render code tracks visible widths itself
  (`L` = coloured text, `LW` = visible width, helpers `la`, `lf`, `lseg`,
  `lkv`, `lpad`).
- **Locale**: `LC_NUMERIC=C` is forced (Czech and other locales print `1,5`,
  which breaks awk and the CSV). `LC_ALL` is moved to `LC_CTYPE` for the same
  reason.
- **No signal-driven redraws**: a trapped `SIGWINCH` interrupting a write
  makes bash 3.2 fail with "Interrupted system call". The terminal size is
  polled once a second instead, `WINCH` is ignored, and a frame write is
  retried (frames always start at the top-left, so a resend is harmless).

### Measurement engine

- `start_workers` launches N `curl` processes. Each uses curl's URL globbing
  (`...&r=[1-1000000]`) to make back-to-back requests over one keep-alive
  HTTP/1.1 connection, and writes one line per finished request to
  `w_<n>.log`: status code, bytes, time_total, time_pretransfer,
  time_starttransfer.
- `AWK_RATE` turns the logs into a speed. Requests on a connection are laid
  end to end (running sum of time_total) to place them on a wall clock. Bytes
  are spread evenly over each request's data phase, the window start is cut
  pro rata, and per-stream rates are summed. `live` mode uses the trailing 2 s;
  `final` mode drops the warm-up (`warm_point`: max(2 s, 20%) for `--once`,
  1 s for bursts). Refused requests (non-2xx) are cut out of the window.
- `probe` calibrates the request size, growing requests until one takes
  over 0.4 s. `chunk_for` sizes requests so each stream's request lasts
  `CHUNK_SECS` (1.5 s once, 0.75 s in bursts, 1.2 s with `--single`). After
  each burst the size is re-derived from the measured speed.
- Latency is `time_starttransfer - time_pretransfer` on a zero-byte request,
  minus Cloudflare's `Server-Timing: cfRequestDuration` (LibreSpeed sends
  none). `lat_stats` (once) and `LAT_AWK` (dashboard) compute median, jitter
  and min.
- Upload bodies come from `/dev/urandom` (`rand.bin`), so nothing in the path
  can compress them; `-H 'Expect:'` avoids curl's 1 s 100-continue wait.

### Providers

A provider is just four URLs: `dl_url`, `ul_url`, `ping_url`, plus the
server-info request in `get_meta`. `set_cf` and `set_ls` switch between
them; `set_curl_common` adds the Referer header Cloudflare requires (without
it, Cloudflare answers 403). LibreSpeed specifics:

- downloads come in whole MiB (`garbage.php?ckSize=N`), so chunks are rounded
- uploads are capped at 20 MB
- `ls_scan` parses the server list (escaped `\/`, relative paths) and pings
  every server in parallel
- `ls_custom` finds `empty.php` under `/backend/` or the root

### Dashboard

- `run_monitor` is a ~5 fps loop: read keys (`dd` on a non-blocking tty), run
  the state machine, render.
- **State machine** (`PHASE`):
  `gap` → `cal_dn` (first time only) → `dn` → `gap` → `cal_up` → `up` →
  `gap` … Calibration runs in the background (`CALPID`). The pause length is
  `GAP_MS`, derived from `--duty` or set by `--gap`.
- **Overlays**: `MENU` (provider menu, pauses sampling) and `VIEW=history`
  (sampling continues). Keys are decoded in `handle_keys` and dispatched by
  `on_key`.
- **Rendering**: `render` picks one of five layouts from the terminal size,
  builds lines into `OUT[]`, and `flush_out` writes the frame in one go.
  Panels are built by `panel`, `gauge`, `status_line`, `latency_panel`,
  `header_line` and `footer_line`.
- **Pinger**: a background loop reads the current phase from `$TMP/phase` and
  appends tagged samples to `lat.log` (trimmed every minute).

### History

- `rec_add` collects burst results, `rec_flush` writes the window average
  through `hist_write`.
- `hist_write` creates the header when needed and rotates by size before
  writing.
- Flushes happen every `REC_INT`, before a provider switch, and on exit.
- `render_history` runs `HIST_AWK` once per frame over both CSV files. It
  buckets rows into chart columns (a row covers its whole `interval_s`, so
  zooming in doesn't fragment the chart) and draws 1/8-cell bars with
  gradients, gaps, axis labels and the cursor readout.
- Times are converted from epoch to local time in awk with integer calendar
  maths, because macOS awk has no `strftime`. The current UTC offset is used
  for every row.

### Temp files and cleanup

Everything temporary lives in one `mktemp -d` directory, removed by `cleanup`
on exit, Ctrl-C, kill (TERM) and closed terminal (HUP).

### Tests

`tests/run_tests.sh` starts the mock server on a free local port and points
the script at it through `SPEEDTEST_URL`, `SPEEDTEST_LS_LIST` and
`SPEEDTEST_HISTORY`. Nothing touches the internet. It checks:

- speeds are within -15% / +5% of the paced rates
- error messages
- dashboard rendering at several sizes (via `script` and `screen.py`),
  including resize signals and the provider menu
- history rows, rotation, the history view, and cleanup

Run it after every change.

### Known limitations and ideas

- Tested offline against mocks; real Cloudflare and LibreSpeed behaviour
  (rate limits, refused connections) is only seen in the wild. Refusal
  reasons are shown in the panels.
- History time labels use the current UTC offset, so rows recorded before a
  daylight-saving change appear one hour off (the stored data is correct).
- Ping cadence is not configurable yet (about 2-4 GB per week of overhead).
- Deferred providers: M-Lab NDT7 (needs `ndt7-client`), Ookla (`speedtest`
  CLI), iperf3. They would plug in as optional providers in the same menu.
