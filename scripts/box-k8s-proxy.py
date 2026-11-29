#!/usr/bin/env python3
"""Local HTTP proxy to the k3s API server on the Amp Box, so kubectl and k9s in an orb can use the cluster.

Why: the Box's port 6443 is not reachable from an orb, and `amp boxes exec` is the only way in. It cannot stream
(output arrives when the command ends) and does not forward stdin. So each API request becomes one `curl` run on the Box
(about 0.7 s), authenticated there with the k3s admin client certificate; no credentials are stored in the orb.
The exec channel cuts output at 128 KiB, so replies travel gzipped and base64-encoded.
Watches and log follows are cut short (WATCH_SECONDS) and the client reconnects, so views update every few seconds.
Not supported: exec, attach and port-forward (they need a stream in both directions).

Usage: scripts/box-k8s-proxy.py [--port 16443] [--box namespace/name]      (see scripts/box-kubeconfig.sh)
"""
import argparse
import base64
import gzip
import shlex
import subprocess
import threading
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from urllib.parse import parse_qsl, urlencode, urlsplit

TLS = "/var/lib/rancher/k3s/server/tls"
WATCH_SECONDS = 5
MAX_PARALLEL = 8  # each request is one `amp boxes exec` process


class Proxy(BaseHTTPRequestHandler):
    protocol_version = "HTTP/1.1"
    box = ""
    slots = threading.Semaphore(MAX_PARALLEL)

    def log_message(self, fmt, *args):
        pass

    def handle_request(self):
        url = urlsplit(self.path)
        query = parse_qsl(url.query, keep_blank_values=True)
        streaming = any(k in ("watch", "follow") and v in ("true", "1") for k, v in query)
        if streaming:
            query = [(k, v) for k, v in query if k != "timeoutSeconds"] + [("timeoutSeconds", str(WATCH_SECONDS))]
        target = "https://127.0.0.1:6443" + url.path + ("?" + urlencode(query) if query else "")

        length = int(self.headers.get("Content-Length") or 0)
        body = self.rfile.read(length) if length else b""
        # The exec channel is text, so ask for JSON (protobuf would be corrupted) and send the reply as base64.
        cmd = ["sudo", "curl", "-sS", "--http1.1", "-i", "-m", str(WATCH_SECONDS + 5 if streaming else 50),
               "--cacert", f"{TLS}/server-ca.crt", "--cert", f"{TLS}/client-admin.crt", "--key", f"{TLS}/client-admin.key",
               "-X", self.command, "-H", "Accept: application/json"]
        if self.headers.get("Content-Type"):
            cmd += ["-H", "Content-Type: " + self.headers["Content-Type"]]
        if body:
            cmd += ["--data-binary", "@-"]
        cmd.append(target)
        script = " ".join(shlex.quote(c) for c in cmd) + " | gzip -c | base64 -w0"
        if body:
            script = f"echo {base64.b64encode(body).decode()} | base64 -d | {script}"

        with self.slots:
            run = subprocess.run(["amp", "boxes", "exec", self.box, script], stdin=subprocess.DEVNULL,
                                 capture_output=True, timeout=70, check=False)
        try:
            reply = gzip.decompress(base64.b64decode(run.stdout.strip()))
        except Exception:  # truncated or not a gzip stream
            reply = b""
        head, sep, payload = reply.partition(b"\r\n\r\n")
        lines = head.split(b"\r\n")
        if not sep or not lines[0].startswith(b"HTTP/"):
            self.send_error(502, "no reply from the Box", (run.stderr or run.stdout[:300]).decode("utf-8", "replace"))
            return
        status = int(lines[0].split()[1])
        self.send_response(status)
        for line in lines[1:]:
            name, _, value = line.partition(b":")
            if name.strip().lower() in (b"content-type", b"cache-control"):
                self.send_header(name.decode(), value.strip().decode())
        self.send_header("Content-Length", str(len(payload)))
        self.end_headers()
        self.wfile.write(payload)

    do_GET = do_POST = do_PUT = do_PATCH = do_DELETE = handle_request


if __name__ == "__main__":
    ap = argparse.ArgumentParser()
    ap.add_argument("--port", type=int, default=16443)
    ap.add_argument("--box", default="honeycomb/aws-reinvent-2026-workshop-box")
    args = ap.parse_args()
    Proxy.box = args.box
    ThreadingHTTPServer(("127.0.0.1", args.port), Proxy).serve_forever()
