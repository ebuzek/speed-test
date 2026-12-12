"""Local mock speed-test servers for the test suite (no internet needed).

Every connection is paced to a known speed, so tests can check that
speedtest.sh measures the right number, not just that it prints one.

  /cf/...       Cloudflare-style: __down?bytes=N, __up, meta     50 Mbit/s per connection
  /broken/...   like /cf, but hangs up on every transfer (ping and meta still work)
  /cfobj/...    like /cf, but meta nests the data centre: "colo": {"iata": ...}
  /cfnometa/... like /cf, but meta is missing (404); only cdn-cgi/trace answers
                (every Cloudflare-style site also serves cdn-cgi/trace)
  /ls/servers.php                LibreSpeed-style public server list:
      "Fast (mock)"   /ls/fast/    30 Mbit/s, quick ping
      "Slow (mock)"   /ls/slow/    30 Mbit/s, +40 ms ping
      "Dead (mock)"   port 1       unreachable
  /ls/custom/backend/...         a "custom" LibreSpeed server, 20 Mbit/s

usage: python3 mock_server.py PORT_FILE   (binds a free port, writes it to PORT_FILE)
"""
import json
import sys
import time
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from urllib.parse import parse_qs, urlparse

MBIT = 125_000  # bytes per second in one Mbit/s
RATE = {"cf": 50, "broken": 50, "cfobj": 50, "cfnometa": 50,
        "fast": 30, "slow": 30, "custom": 20}  # Mbit/s per connection
CF_SITES = ("cf", "broken", "cfobj", "cfnometa")
PING_DELAY = {"slow": 0.040}
BLOCK = bytes(65536)


class Handler(BaseHTTPRequestHandler):
    protocol_version = "HTTP/1.1"  # keep-alive, like the real servers

    def log_message(self, *args):
        pass

    def reply(self, code, body=b"", ctype="application/octet-stream"):
        self.send_response(code)
        self.send_header("Content-Type", ctype)
        self.send_header("Content-Length", str(len(body)))
        self.send_header("Server-Timing", "cfRequestDuration;dur=0.5")
        self.end_headers()
        if body:
            self.wfile.write(body)

    def send_bytes(self, n, mbit):
        """Send n bytes paced to mbit Mbit/s."""
        self.send_response(200)
        self.send_header("Content-Type", "application/octet-stream")
        self.send_header("Content-Length", str(n))
        self.end_headers()
        rate, t0, sent = mbit * MBIT, time.monotonic(), 0
        while sent < n:
            k = min(len(BLOCK), n - sent)
            self.wfile.write(BLOCK[:k])
            sent += k
            ahead = sent / rate - (time.monotonic() - t0)
            if ahead > 0:
                time.sleep(ahead)

    def read_body(self, mbit):
        """Read the request body paced to mbit Mbit/s."""
        n = int(self.headers.get("Content-Length", "0"))
        rate, t0, got = mbit * MBIT, time.monotonic(), 0
        while got < n:
            chunk = self.rfile.read(min(len(BLOCK), n - got))
            if not chunk:
                break
            got += len(chunk)
            ahead = got / rate - (time.monotonic() - t0)
            if ahead > 0:
                time.sleep(ahead)

    def hang_up(self):
        self.close_connection = True

    def server_list(self):
        base = "http://127.0.0.1:%d" % self.server.server_port
        servers = [
            {"name": "Fast (mock)", "server": base + "/ls/fast/", "id": 1, "dlURL": "backend/garbage.php",
             "ulURL": "backend/empty.php", "pingURL": "backend/empty.php", "getIpURL": "backend/getIP.php"},
            {"name": "Slow (mock)", "server": base + "/ls/slow/backend", "id": 2, "dlURL": "garbage.php",
             "ulURL": "empty.php", "pingURL": "empty.php", "getIpURL": "getIP.php"},
            {"name": "Dead (mock)", "server": "http://127.0.0.1:1", "id": 3, "dlURL": "backend/garbage.php",
             "ulURL": "backend/empty.php", "pingURL": "backend/empty.php", "getIpURL": "backend/getIP.php"},
        ]
        # the real list escapes slashes as \/ - do the same
        return json.dumps(servers).replace("/", "\\/").encode()

    def do_GET(self):
        url = urlparse(self.path)
        parts = url.path.strip("/").split("/")
        query = parse_qs(url.query)
        site, endpoint = parts[0], parts[-1]
        if site in CF_SITES:
            if endpoint == "trace":
                return self.reply(200, b"fl=1\nh=mock\nip=192.0.2.1\ncolo=MCK\nloc=XX\n", "text/plain")
            if endpoint == "meta" and site == "cfobj":
                return self.reply(200, b'{"clientIp": "192.0.2.1", "asn": 64500, "asOrganization": "Mock ISP", '
                                       b'"colo": {"iata": "MCK", "lat": 50.1, "lon": 14.4, "cca2": "XX", '
                                       b'"region": "Europe", "city": "Mocktown"}, '
                                       b'"country": "XX", "city": "Mocktown"}', "application/json")
            if endpoint == "meta" and site != "cfnometa":
                return self.reply(200, b'{"colo": "MCK", "city": "Mocktown", "country": "XX", '
                                       b'"clientIp": "192.0.2.1", "asOrganization": "Mock ISP"}', "application/json")
            if endpoint == "__down":
                n = int(query.get("bytes", ["0"])[0])
                if site == "broken" and n > 0:
                    return self.hang_up()
                return self.send_bytes(n, RATE[site])
        if site == "ls" and len(parts) >= 2:
            if parts[1] == "servers.php":
                return self.reply(200, self.server_list(), "application/json")
            name = parts[1]
            if name in RATE and len(parts) >= 3 and parts[-2] == "backend":
                if endpoint == "garbage.php":
                    return self.send_bytes(int(query.get("ckSize", ["4"])[0]) * 1048576, RATE[name])
                if endpoint == "empty.php":
                    time.sleep(PING_DELAY.get(name, 0))
                    return self.reply(200)
                if endpoint == "getIP.php":
                    return self.reply(200, b'{"processedString":"192.0.2.1 - Mock ISP, XX","rawIspInfo":""}',
                                      "application/json")
        self.reply(404)

    def do_POST(self):
        url = urlparse(self.path)
        parts = url.path.strip("/").split("/")
        site, endpoint = parts[0], parts[-1]
        if site == "broken":
            return self.hang_up()
        if site in CF_SITES and endpoint == "__up":
            self.read_body(RATE[site])
            return self.reply(200)
        if site == "ls" and len(parts) >= 3 and parts[1] in RATE and endpoint == "empty.php":
            self.read_body(RATE[parts[1]])
            return self.reply(200)
        self.read_body(1000)
        self.reply(404)


class Server(ThreadingHTTPServer):
    daemon_threads = True

    def handle_error(self, request, client_address):
        pass  # clients disconnecting mid-transfer is normal here


if __name__ == "__main__":
    srv = Server(("127.0.0.1", 0), Handler)
    with open(sys.argv[1], "w") as f:
        f.write(str(srv.server_port))
    srv.serve_forever()
