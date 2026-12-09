#!/usr/bin/env python3
"""
PATTERN 2: Remote Call-In -- a small, working Order Management System (OMS).

This is the EXTERNAL system. It keeps its own orders and pushes them into Salesforce
through the Apex REST endpoint /services/apexrest/orders/v1.

    python3 server.py            # then open http://127.0.0.1:8080

Python standard library only. Reads the External Client App credentials from
~/.intdev_oms.json (same file as client/oms_client.py).

How a real integration keeps secrets safe, and so does this app:
  * The browser never sees the client secret or the access token. Only this backend does.
  * The token is cached in memory. On a 401 the backend gets a fresh token and retries ONCE.
  * The server listens on 127.0.0.1 only, and refuses cross-site POSTs.
"""
import json
import os
import re
import sys
import threading
import time
import urllib.error
import urllib.parse
import urllib.request
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer

HERE = os.path.dirname(os.path.abspath(__file__))
CONFIG = os.path.expanduser("~/.intdev_oms.json")
DATA = os.path.join(HERE, "data", "orders.json")
HOST, PORT = "127.0.0.1", int(os.environ.get("OMS_PORT", "8080"))
APEX = "/services/apexrest/orders/v1"

lock = threading.Lock()
state = {"token": None, "instance": None, "log": []}

SEED = [
    {"id": 1, "orderNumber": "ORD-2001", "customerExternalId": "OMS-C-310", "customerName": "Chai Point Koramangala",
     "amount": 1840.0, "status": "Shipped", "orderDate": "2026-12-08"},
    {"id": 2, "orderNumber": "ORD-3001", "customerExternalId": "OMS-C-500", "customerName": "Leaf & Ladle, Indiranagar",
     "amount": 2400.0, "status": "New", "orderDate": "2026-12-08"},
    {"id": 3, "orderNumber": "ORD-3002", "customerExternalId": "OMS-C-501", "customerName": "Brew Room, HSR Layout",
     "amount": 960.0, "status": "Paid", "orderDate": "2026-12-08"},
    {"id": 4, "orderNumber": "", "customerExternalId": "", "customerName": "No Id Ltd",
     "amount": -10.0, "status": "Lost", "orderDate": "2026-12-08", "note": "Draft with bad data, to see a 400"},
]


# ---------- local storage (the OMS's own database) ----------
def load_orders():
    if not os.path.exists(DATA):
        save_orders(SEED)
    with open(DATA) as f:
        return json.load(f)


def save_orders(orders):
    os.makedirs(os.path.dirname(DATA), exist_ok=True)
    tmp = DATA + ".tmp"
    with open(tmp, "w") as f:
        json.dump(orders, f, indent=1)
    os.replace(tmp, DATA)


# ---------- talking to Salesforce ----------
def load_config():
    if not os.path.exists(CONFIG):
        sys.exit(f"Missing {CONFIG}. See patterns/02-remote-call-in/README.md for the External Client App setup.")
    with open(CONFIG) as f:
        cfg = json.load(f)
    cfg["domain"] = cfg["domain"].replace("https://", "").rstrip("/")
    return cfg


CFG = None


def http(method, url, body=None, headers=None, form=False):
    headers = dict(headers or {})
    data = None
    if body is not None:
        if form:
            data = urllib.parse.urlencode(body).encode()
            headers["Content-Type"] = "application/x-www-form-urlencoded"
        else:
            data = json.dumps(body).encode()
            headers["Content-Type"] = "application/json"
    req = urllib.request.Request(url, data=data, method=method, headers=headers)
    start = time.time()
    try:
        with urllib.request.urlopen(req, timeout=30) as r:
            status, raw = r.status, r.read()
    except urllib.error.HTTPError as e:
        status, raw = e.code, e.read()
    except (urllib.error.URLError, TimeoutError) as e:
        return 0, {"errorCode": "NETWORK_ERROR", "message": str(e)}, int((time.time() - start) * 1000)
    ms = int((time.time() - start) * 1000)
    try:
        parsed = json.loads(raw) if raw else None
    except ValueError:
        parsed = raw.decode(errors="replace")
    return status, parsed, ms


def log(kind, method, path, status, ms, request=None, response=None, note=""):
    entry = {"at": time.strftime("%H:%M:%S"), "kind": kind, "method": method, "path": path,
             "status": status, "ms": ms, "request": request, "response": response, "note": note}
    with lock:
        state["log"].append(entry)
        del state["log"][:-200]
    return entry


def get_token():
    status, body, ms = http("POST", f"https://{CFG['domain']}/services/oauth2/token",
                            {"grant_type": "client_credentials", "client_id": CFG["client_id"],
                             "client_secret": CFG["client_secret"]}, form=True)
    safe = {k: v for k, v in body.items() if k not in ("access_token", "signature", "id")} if isinstance(body, dict) else body
    log("token", "POST", "/services/oauth2/token", status, ms,
        request={"grant_type": "client_credentials", "client_id": "(hidden)", "client_secret": "(hidden)"},
        response=dict(safe or {}, access_token="(hidden, kept on the server)") if status == 200 else safe)
    if status == 200:
        with lock:
            state["token"], state["instance"] = body["access_token"], body["instance_url"]
        return True
    return False


def sf_call(method, path, body=None, note="", use_token=True):
    """Call Salesforce with the cached token. On 401: new token, retry once."""
    if use_token and not state["token"] and not get_token():
        return 0, {"errorCode": "LOGIN_FAILED", "message": "Could not get a token. See the log."}, 0
    instance = state["instance"] or f"https://{CFG['domain']}"
    for attempt in (1, 2):
        headers = {"Authorization": f"Bearer {state['token']}"} if use_token else {}
        status, resp, ms = http(method, instance + path, body, headers)
        retry = use_token and status == 401 and attempt == 1
        log("api", method, path, status, ms, request=body, response=resp,
            note=(note + (" · token rejected, getting a new one and retrying once" if retry else "")).strip(" ·"))
        if not retry:
            return status, resp, ms
        if not get_token():
            return status, resp, ms
    return status, resp, ms


def to_payload(o):
    p = {"orderNumber": o.get("orderNumber", ""), "status": o.get("status", ""),
         "amount": o.get("amount"), "orderDate": o.get("orderDate") or None, "sourceSystem": "OMS",
         "customer": {"name": o.get("customerName", "")}}
    if o.get("customerExternalId"):
        p["customer"]["externalId"] = o["customerExternalId"]
    return p


# ---------- the web app ----------
def clean_order(src, existing=None):
    o = dict(existing or {})
    for k in ("orderNumber", "customerExternalId", "customerName", "status", "orderDate", "note"):
        if k in src:
            o[k] = str(src[k] or "").strip()[:120]
    if "amount" in src:
        try:
            o["amount"] = float(src["amount"])
        except (TypeError, ValueError):
            o["amount"] = None
    return o


class Handler(BaseHTTPRequestHandler):
    server_version = "ChaiLeafOMS/1.0"

    def log_message(self, fmt, *args):  # keep the terminal quiet
        pass

    def send_json(self, code, obj):
        raw = json.dumps(obj).encode()
        self.send_response(code)
        self.send_header("Content-Type", "application/json")
        self.send_header("Content-Length", str(len(raw)))
        self.send_header("Cache-Control", "no-store")
        self.end_headers()
        self.wfile.write(raw)

    def body(self):
        n = int(self.headers.get("Content-Length") or 0)
        if n > 100_000:
            return None
        try:
            return json.loads(self.rfile.read(n) or b"{}")
        except ValueError:
            return None

    def same_origin(self):
        origin = self.headers.get("Origin")
        return origin in (None, f"http://{HOST}:{PORT}", f"http://localhost:{PORT}")

    def do_GET(self):
        path = urllib.parse.urlparse(self.path).path
        if path in ("/", "/index.html"):
            with open(os.path.join(HERE, "index.html"), "rb") as f:
                raw = f.read()
            self.send_response(200)
            self.send_header("Content-Type", "text/html; charset=utf-8")
            self.send_header("Content-Length", str(len(raw)))
            self.end_headers()
            self.wfile.write(raw)
        elif path == "/api/state":
            self.send_json(200, {"orders": load_orders(), "log": state["log"][-80:],
                                 "connected": bool(state["token"]), "org": CFG["domain"].split(".")[0],
                                 "lightning": "https://" + CFG["domain"].replace(".my.salesforce.com", ".lightning.force.com")})
        else:
            self.send_json(404, {"error": "not found"})

    def do_POST(self):
        if not self.same_origin():
            return self.send_json(403, {"error": "cross-site request refused"})
        path = urllib.parse.urlparse(self.path).path
        data = self.body()
        if data is None:
            return self.send_json(400, {"error": "bad JSON"})
        orders = load_orders()
        m = re.fullmatch(r"/api/orders/(\d+)/(sync|readback|delete)", path)

        if path == "/api/orders":  # create or edit, in the OMS only
            oid = data.get("id")
            if oid:
                idx = next((i for i, o in enumerate(orders) if o["id"] == oid), None)
                if idx is None:
                    return self.send_json(404, {"error": "no such order"})
                orders[idx] = clean_order(data, orders[idx])
            else:
                o = clean_order(data)
                o["id"] = max([x["id"] for x in orders] + [0]) + 1
                orders.append(o)
            save_orders(orders)
            return self.send_json(200, {"ok": True})

        if m:
            oid, action = int(m.group(1)), m.group(2)
            idx = next((i for i, o in enumerate(orders) if o["id"] == oid), None)
            if idx is None:
                return self.send_json(404, {"error": "no such order"})
            o = orders[idx]
            if action == "delete":
                orders.pop(idx)
                save_orders(orders)
                return self.send_json(200, {"ok": True})
            if action == "sync":
                status, resp, ms = sf_call("POST", APEX, to_payload(o), note=f"send {o.get('orderNumber') or '(no number)'}")
                o["sync"] = {"status": status, "ms": ms, "at": time.strftime("%H:%M:%S")}
                if status in (200, 201) and isinstance(resp, dict):
                    o["sfId"], o["sync"]["created"] = resp.get("orderId"), resp.get("created")
                elif isinstance(resp, dict):
                    o["sync"]["error"] = resp.get("message") or resp.get("errorCode")
                    o["sync"]["details"] = resp.get("details")
                elif isinstance(resp, list) and resp:
                    o["sync"]["error"] = resp[0].get("message")
                save_orders(orders)
                return self.send_json(200, {"status": status, "response": resp})
            if action == "readback":
                num = urllib.parse.quote(o.get("orderNumber") or "", safe="")
                status, resp, ms = sf_call("GET", f"{APEX}/{num}", note="read back from Salesforce")
                return self.send_json(200, {"status": status, "response": resp})

        if path == "/api/login":
            ok = get_token()
            return self.send_json(200, {"ok": ok})
        if path == "/api/expire-token":  # simulate an expired token
            with lock:
                state["token"] = "00D_EXPIRED_TOKEN_FOR_DEMO" if state["token"] else None
            log("demo", "", "", None, 0, note="Token replaced with an invalid one. The next call gets 401, then retries.")
            return self.send_json(200, {"ok": True})
        if path == "/api/no-token":  # call with no Authorization header at all
            o = next((x for x in orders if x.get("orderNumber")), {"orderNumber": "ORD-2001"})
            status, resp, ms = sf_call("GET", f"{APEX}/{urllib.parse.quote(o['orderNumber'])}",
                                       note="no Authorization header", use_token=False)
            return self.send_json(200, {"status": status, "response": resp})
        if path == "/api/reset":
            save_orders(SEED)
            with lock:
                state["log"].clear()
            return self.send_json(200, {"ok": True})
        return self.send_json(404, {"error": "not found"})


def main():
    global CFG
    CFG = load_config()
    if os.stat(CONFIG).st_mode & 0o077:
        print(f"Warning: {CONFIG} is readable by others. Run: chmod 600 {CONFIG}")
    srv = ThreadingHTTPServer((HOST, PORT), Handler)
    print(f"ChaiLeaf OMS running at http://{HOST}:{PORT}  (Ctrl+C to stop)")
    print(f"Salesforce org: {CFG['domain']}")
    try:
        srv.serve_forever()
    except KeyboardInterrupt:
        print("\nStopped.")


if __name__ == "__main__":
    main()
