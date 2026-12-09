#!/usr/bin/env python3
"""
PATTERN 3: Fire and Forget -- a small, working Warehouse app (the RECEIVER).

Salesforce fires a Shipment_Request__e platform event when a Customer Order becomes Paid,
and moves on. This app subscribes to those events and puts each order on the pick list.

    python3 server.py            # then open http://127.0.0.1:8081

Python standard library only. How it receives events:
  * It connects OUT to Salesforce (Streaming API / CometD long polling on /cometd/68.0).
    Salesforce never calls the warehouse, so the warehouse needs no public URL or open port.
  * Every event has a Replay ID. The app saves the last one it processed. When it comes back
    after being offline it subscribes "from that Replay ID", and Salesforce sends what it missed
    (events are kept for 72 hours).
  * Delivery is at-least-once, so the app ignores an event it has already processed (EventUuid),
    and a second request for an order it already has.
  * Fire and forget has no reply. When the parcel ships, the warehouse tells Salesforce with a
    separate call (PATCH the order's Status to Shipped): that is Remote Call-In, pattern 2.

Login: OAuth Client Credentials with the External Client App from pattern 2 (~/.intdev_oms.json).
In production the warehouse would have its OWN External Client App and integration user, with the
Warehouse Integration permission set.
"""
from http.cookiejar import CookieJar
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
DATA = os.path.join(HERE, "data", "warehouse.json")
HOST, PORT = "127.0.0.1", int(os.environ.get("WAREHOUSE_PORT", "8081"))
API = "68.0"
CHANNEL = "/event/Shipment_Request__e"

lock = threading.RLock()
state = {
    "token": None, "instance": None, "log": [],
    "online": True,          # the warehouse wants to receive events
    "connected": False,      # the subscription is live right now
    "clientId": None,
    "resubscribe": None,     # replay value to use on the next subscribe (-1 new only, -2 all kept)
    "onlineSince": None,
    "session": 0,            # bumps on every go-offline, so an in-flight poll knows it is stale
}
CFG = None


# ---------- local storage (the warehouse's own database) ----------
def empty_db():
    return {"replayId": None, "seen": [], "shipments": []}


def load_db():
    if not os.path.exists(DATA):
        save_db(empty_db())
    with open(DATA) as f:
        return json.load(f)


def save_db(db):
    os.makedirs(os.path.dirname(DATA), exist_ok=True)
    tmp = DATA + ".tmp"
    with open(tmp, "w") as f:
        json.dump(db, f, indent=1)
    os.replace(tmp, DATA)


def log(kind, text, status=None, detail=None):
    entry = {"at": time.strftime("%H:%M:%S"), "kind": kind, "text": text, "status": status, "detail": detail}
    with lock:
        state["log"].append(entry)
        del state["log"][:-200]
    return entry


# ---------- talking to Salesforce ----------
def load_config():
    if not os.path.exists(CONFIG):
        sys.exit(f"Missing {CONFIG}. See patterns/02-remote-call-in/README.md for the External Client App setup.")
    with open(CONFIG) as f:
        cfg = json.load(f)
    cfg["domain"] = cfg["domain"].replace("https://", "").rstrip("/")
    return cfg


def http(method, url, body=None, headers=None, form=False, opener=None, timeout=30):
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
    try:
        with (opener or urllib.request.build_opener()).open(req, timeout=timeout) as r:
            status, raw = r.status, r.read()
    except urllib.error.HTTPError as e:
        status, raw = e.code, e.read()
    except (urllib.error.URLError, TimeoutError, OSError) as e:
        return 0, {"errorCode": "NETWORK_ERROR", "message": str(e)}
    try:
        return status, (json.loads(raw) if raw else None)
    except ValueError:
        return status, raw.decode(errors="replace")[:500]


def get_token():
    status, body = http("POST", f"https://{CFG['domain']}/services/oauth2/token",
                        {"grant_type": "client_credentials", "client_id": CFG["client_id"],
                         "client_secret": CFG["client_secret"]}, form=True)
    if status == 200:
        with lock:
            state["token"], state["instance"] = body["access_token"], body["instance_url"]
        log("token", "Logged in (Client Credentials). Token kept on this server only.", 200)
        return True
    log("error", "Login failed", status, body if isinstance(body, dict) else None)
    return False


# ---------- the subscriber (CometD / Bayeux long polling) ----------
cookies = CookieJar()
opener = urllib.request.build_opener(urllib.request.HTTPCookieProcessor(cookies))


def bayeux(messages, timeout=30):
    return http("POST", f"{state['instance']}/cometd/{API}", messages,
                {"Authorization": f"Bearer {state['token']}"}, opener=opener, timeout=timeout)


def handshake_and_subscribe():
    with lock:
        session = state["session"]
    if not state["token"] and not get_token():
        return False
    cookies.clear()
    msg = [{"channel": "/meta/handshake", "version": "1.0", "supportedConnectionTypes": ["long-polling"],
            "ext": {"replay": True}}]
    status, resp = bayeux(msg)
    if status == 401:
        log("token", "Token rejected (401). Getting a new one.", 401)
        if not get_token():
            return False
        status, resp = bayeux(msg)
    if status != 200 or not resp or not resp[0].get("successful"):
        log("error", "Handshake failed", status, resp if isinstance(resp, (dict, list)) else None)
        return False
    client_id = resp[0]["clientId"]

    db = load_db()
    with lock:
        replay = state["resubscribe"]
        state["resubscribe"] = None
    if replay is None:
        replay = db["replayId"] if db["replayId"] is not None else -1
    status, resp = bayeux([{"channel": "/meta/subscribe", "clientId": client_id, "subscription": CHANNEL,
                            "ext": {"replay": {CHANNEL: replay}}}])
    ok = status == 200 and resp and resp[0].get("successful")
    if not ok and replay not in (-1, -2):
        # The saved Replay ID is older than the 72-hour window: take everything still kept.
        log("error", f"Replay ID {replay} is no longer available. Taking all events still kept (-2).", status,
            resp if isinstance(resp, list) else None)
        replay = -2
        status, resp = bayeux([{"channel": "/meta/subscribe", "clientId": client_id, "subscription": CHANNEL,
                                "ext": {"replay": {CHANNEL: -2}}}])
        ok = status == 200 and resp and resp[0].get("successful")
    if not ok:
        log("error", "Subscribe failed", status, resp if isinstance(resp, (dict, list)) else None)
        return False

    with lock:
        cancelled = state["session"] != session or not state["online"]
    if cancelled:
        # The user went offline while we were subscribing: drop this subscription.
        bayeux([{"channel": "/meta/disconnect", "clientId": client_id}], timeout=10)
        return False

    meaning = {-1: "new events only", -2: "every event Salesforce still keeps (last 72 h)"}.get(
        replay, f"everything after Replay ID {replay}")
    with lock:
        state["clientId"], state["connected"] = client_id, True
        state["onlineSince"] = time.time()
    log("subscribe", f"Subscribed to {CHANNEL} from {replay}: {meaning}.", 200,
        {"channel": "/meta/subscribe", "subscription": CHANNEL, "ext": {"replay": {CHANNEL: replay}}})
    return True


def handle_event(data, caught_up):
    event, p = data.get("event", {}), data.get("payload", {})
    replay_id, uuid = event.get("replayId"), event.get("EventUuid") or str(event.get("replayId"))
    num = p.get("Order_Number__c") or "(no number)"
    db = load_db()
    if uuid in db["seen"]:
        verdict = "duplicate"
        log("event", f"{num}: same event delivered again (Replay ID {replay_id}). Ignored, already processed.",
            None, {"event": event, "payload": p})
    elif any(s["orderNumber"] == num for s in db["shipments"]):
        verdict = "repeat"
        log("event", f"{num}: a second shipment request for an order already on the pick list. Not packed twice.",
            None, {"event": event, "payload": p})
    else:
        verdict = "caught-up" if caught_up else "live"
        db["shipments"].insert(0, {
            "orderNumber": num, "orderId": p.get("Order_Id__c"), "customer": p.get("Customer_Name__c"),
            "amount": p.get("Amount__c"), "requestedAt": p.get("Requested_At__c"),
            "receivedAt": time.strftime("%H:%M:%S"), "replayId": replay_id, "eventUuid": event.get("EventUuid"),
            "delivery": verdict, "status": "To pick",
        })
        log("event", f"{num}: shipment request received ({'caught up after being offline' if caught_up else 'live'}). "
            f"Added to the pick list.", None, {"event": event, "payload": p})
    db["seen"] = (db["seen"] + [uuid])[-2000:]
    if replay_id is not None:
        db["replayId"] = replay_id
    save_db(db)
    return verdict


def subscriber_loop():
    catching_up_until = 0
    while True:
        with lock:
            online, client_id, session = state["online"], state["clientId"], state["session"]
            want_resub = state["resubscribe"] is not None
        if not online:
            time.sleep(0.3)
            continue
        if client_id is None or want_resub:
            if want_resub and client_id:
                bayeux([{"channel": "/meta/disconnect", "clientId": client_id}], timeout=10)
                with lock:
                    state["clientId"] = None
            if not handshake_and_subscribe():
                time.sleep(5)
                continue
            catching_up_until = time.time() + 3  # events in the first seconds are the backlog
            continue
        # Long poll: Salesforce holds this request open (up to ~110 s) until events arrive.
        status, resp = bayeux([{"channel": "/meta/connect", "clientId": client_id,
                                "connectionType": "long-polling"}], timeout=130)
        with lock:
            stale = state["session"] != session or not state["online"]
        if stale:
            # We went offline while the poll was open. Do NOT process: we keep the old Replay ID,
            # so Salesforce sends these again when we come back.
            continue
        if status == 401 or status == 403:
            log("token", f"Stream said {status}. Logging in again and re-subscribing.", status)
            with lock:
                state["clientId"], state["connected"], state["token"] = None, False, None
            continue
        if status != 200 or not isinstance(resp, list):
            log("error", "Connection to the stream dropped. Reconnecting.", status)
            with lock:
                state["clientId"], state["connected"] = None, False
            time.sleep(2)
            continue
        for m in resp:
            ch = m.get("channel")
            if ch == "/meta/connect" and not m.get("successful"):
                advice = (m.get("advice") or {}).get("reconnect")
                log("error", f"Stream asked us to {advice or 'reconnect'} ({m.get('error', '')}).", None)
                with lock:
                    state["clientId"], state["connected"] = None, False
            elif ch == CHANNEL:
                handle_event(m.get("data", {}), caught_up=time.time() < catching_up_until)


def go_offline():
    with lock:
        if not state["online"]:
            return
        state["online"], state["connected"] = False, False
        state["session"] += 1
        client_id, state["clientId"] = state["clientId"], None
    if client_id:
        bayeux([{"channel": "/meta/disconnect", "clientId": client_id}], timeout=10)
    db = load_db()
    log("offline", f"Warehouse went offline. Last processed Replay ID: {db['replayId']}. "
        "Salesforce keeps firing events; they wait for us (72 h).", None)


def go_online(replay=None):
    with lock:
        was_online = state["online"]
        state["online"] = True
        client_id = None
        if replay is not None:
            state["resubscribe"] = replay
            if was_online:
                # A long poll may be open for up to 110 s. End it so we re-subscribe now.
                state["session"] += 1
                client_id, state["clientId"], state["connected"] = state["clientId"], None, False
    if client_id:
        bayeux([{"channel": "/meta/disconnect", "clientId": client_id}], timeout=10)
    if not was_online:
        log("online", "Warehouse is back online. Re-subscribing.", None)


# ---------- the warehouse tells Salesforce it shipped (a separate Remote Call-In) ----------
def mark_shipped(num):
    if not state["token"] and not get_token():
        return 0, {"message": "login failed"}
    path = f"/services/data/v{API}/sobjects/Customer_Order__c/Order_Number__c/{urllib.parse.quote(num, safe='')}"
    body = {"Status__c": "Shipped"}
    for attempt in (1, 2):
        status, resp = http("PATCH", state["instance"] + path, body, {"Authorization": f"Bearer {state['token']}"})
        if status == 401 and attempt == 1 and get_token():
            continue
        break
    log("api", f"PATCH {path}  Status__c = Shipped", status, {"request": body, "response": resp})
    return status, resp


# ---------- the web app ----------
class Handler(BaseHTTPRequestHandler):
    server_version = "SwiftPackWarehouse/1.0"

    def log_message(self, fmt, *args):
        pass

    def send_json(self, code, obj):
        raw = json.dumps(obj).encode()
        self.send_response(code)
        self.send_header("Content-Type", "application/json")
        self.send_header("Content-Length", str(len(raw)))
        self.send_header("Cache-Control", "no-store")
        self.end_headers()
        self.wfile.write(raw)

    def same_origin(self):
        return self.headers.get("Origin") in (None, f"http://{HOST}:{PORT}", f"http://localhost:{PORT}")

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
            db = load_db()
            with lock:
                s = {k: state[k] for k in ("online", "connected")}
                s["log"] = state["log"][-100:]
            s.update(shipments=db["shipments"], replayId=db["replayId"], channel=CHANNEL,
                     org=CFG["domain"].split(".")[0],
                     lightning="https://" + CFG["domain"].replace(".my.salesforce.com", ".lightning.force.com"))
            self.send_json(200, s)
        else:
            self.send_json(404, {"error": "not found"})

    def do_POST(self):
        if not self.same_origin():
            return self.send_json(403, {"error": "cross-site request refused"})
        path = urllib.parse.urlparse(self.path).path
        if path == "/api/offline":
            threading.Thread(target=go_offline, daemon=True).start()
            return self.send_json(200, {"ok": True})
        if path == "/api/online":
            go_online()
            return self.send_json(200, {"ok": True})
        if path == "/api/replay-all":
            go_online(replay=-2)
            log("demo", "Asked Salesforce for every event it still keeps (-2). Already-processed ones must be ignored.")
            return self.send_json(200, {"ok": True})
        if path == "/api/reset":
            db = load_db()
            fresh = empty_db()
            fresh["replayId"] = db["replayId"]  # keep our place in the stream
            save_db(fresh)
            with lock:
                state["log"].clear()
            return self.send_json(200, {"ok": True})
        m = re.fullmatch(r"/api/shipments/([^/]+)/ship", path)
        if m:
            num = urllib.parse.unquote(m.group(1))
            db = load_db()
            s = next((x for x in db["shipments"] if x["orderNumber"] == num), None)
            if not s:
                return self.send_json(404, {"error": "no such shipment"})
            status, resp = mark_shipped(num)
            db = load_db()
            for x in db["shipments"]:
                if x["orderNumber"] == num:
                    x["status"] = "Shipped" if status in (200, 201, 204) else x["status"]
                    x["callback"] = {"status": status, "at": time.strftime("%H:%M:%S")}
            save_db(db)
            return self.send_json(200, {"status": status, "response": resp})
        return self.send_json(404, {"error": "not found"})


def main():
    global CFG
    CFG = load_config()
    if os.stat(CONFIG).st_mode & 0o077:
        print(f"Warning: {CONFIG} is readable by others. Run: chmod 600 {CONFIG}")
    threading.Thread(target=subscriber_loop, daemon=True).start()
    srv = ThreadingHTTPServer((HOST, PORT), Handler)
    print(f"SwiftPack Warehouse running at http://{HOST}:{PORT}  (Ctrl+C to stop)")
    print(f"Listening for {CHANNEL} on {CFG['domain']}")
    try:
        srv.serve_forever()
    except KeyboardInterrupt:
        print("\nStopped.")


if __name__ == "__main__":
    main()
