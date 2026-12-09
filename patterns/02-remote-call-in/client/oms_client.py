#!/usr/bin/env python3
"""
PATTERN 2: Remote Call-In -- the EXTERNAL system's side.

Pretends to be an Order Management System (OMS) that pushes orders into Salesforce.
Standard library only, so it runs anywhere with Python 3.

    python3 oms_client.py            # run every step
    python3 oms_client.py token      # only check that login works

Setup: create ~/.intdev_oms.json (chmod 600), never commit it:
    {"domain": "your-domain.my.salesforce.com",
     "client_id": "<External Client App consumer key>",
     "client_secret": "<consumer secret>"}

Learning points:
  1. OAuth 2.0 Client Credentials: system-to-system login. No user, no browser.
     Salesforce runs every call as the app's configured "run-as" integration user.
  2. Bearer token on every request. Tokens expire: on 401, get a new one and retry once.
  3. Idempotency: send the same order twice and you get 201 then 200, never a duplicate.
  4. Read the status code first, then the body.
"""
import json
import os
import sys
import time
import urllib.error
import urllib.parse
import urllib.request

API = "v68.0"
CONFIG = os.path.expanduser("~/.intdev_oms.json")

ORDER = {
    "orderNumber": "ORD-2001",
    "customer": {"externalId": "OMS-C-310", "name": "Chai Point Koramangala"},
    "amount": 1840.00,
    "status": "Paid",
    "orderDate": time.strftime("%Y-%m-%d"),
    "sourceSystem": "OMS",
}


def load_config():
    if not os.path.exists(CONFIG):
        sys.exit(f"Missing {CONFIG}. See the setup notes at the top of this file.")
    if os.stat(CONFIG).st_mode & 0o077:
        print(f"Warning: {CONFIG} is readable by others. Run: chmod 600 {CONFIG}")
    with open(CONFIG) as f:
        cfg = json.load(f)
    cfg["domain"] = cfg["domain"].replace("https://", "").rstrip("/")
    return cfg


def http(method, url, body=None, headers=None, form=False):
    """Returns (status, parsed_body, elapsed_ms). Never raises on HTTP errors."""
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
    ms = int((time.time() - start) * 1000)
    try:
        parsed = json.loads(raw) if raw else None
    except ValueError:
        parsed = raw.decode(errors="replace")
    return status, parsed, ms


def show(title, method, path, status, body, ms):
    print(f"\n=== {title}")
    print(f"{method} {path}")
    print(f"-> HTTP {status} in {ms} ms")
    if body is not None:
        print(json.dumps(body, indent=2) if not isinstance(body, str) else body)


def get_token(cfg):
    status, body, ms = http(
        "POST",
        f"https://{cfg['domain']}/services/oauth2/token",
        {"grant_type": "client_credentials", "client_id": cfg["client_id"], "client_secret": cfg["client_secret"]},
        form=True,
    )
    safe = {k: v for k, v in (body or {}).items() if k != "access_token"} if isinstance(body, dict) else body
    show("1. Get an access token (OAuth 2.0 Client Credentials)", "POST", "/services/oauth2/token", status, safe, ms)
    if status != 200:
        sys.exit("Token request failed. Check the External Client App setup (see README).")
    print("   access_token: <hidden> (send it as  Authorization: Bearer ...)")
    return body["access_token"], body["instance_url"]


def call(token, instance, method, path, body=None):
    return http(method, instance + path, body, {"Authorization": f"Bearer {token}"})


def main(only=None):
    cfg = load_config()
    token, instance = get_token(cfg)
    if only == "token":
        return
    apex = "/services/apexrest/orders/v1"

    s, b, ms = call(token, instance, "POST", apex, ORDER)
    show("2. Create an order (custom Apex REST)", "POST", apex, s, b, ms)

    retry = dict(ORDER, status="Shipped")
    s, b, ms = call(token, instance, "POST", apex, retry)
    show("3. Send the SAME order again, now Shipped (idempotent: 200, no duplicate)", "POST", apex, s, b, ms)

    s, b, ms = call(token, instance, "GET", f"{apex}/{ORDER['orderNumber']}")
    show("4. Read it back", "GET", f"{apex}/{ORDER['orderNumber']}", s, b, ms)

    bad = {"orderNumber": "", "customer": {"name": "No Id Ltd"}, "amount": -10, "status": "Lost"}
    s, b, ms = call(token, instance, "POST", apex, bad)
    show("5. Send a broken order (400 with every problem listed)", "POST", apex, s, b, ms)

    std = f"/services/data/{API}/sobjects/Customer_Order__c/Order_Number__c/ORD-2002"
    s, b, ms = call(token, instance, "PATCH", std, {
        "Name": "ORD-2002",
        "Amount__c": 560.00,
        "Status__c": "New",
        "Source_System__c": "OMS",
        "Account__r": {"External_Id__c": ORDER["customer"]["externalId"]},
    })
    show("6. Same idea with the STANDARD REST API: upsert by External ID (201 created / 204 updated)", "PATCH", std, s, b, ms)

    s, b, ms = http("GET", instance + f"{apex}/{ORDER['orderNumber']}")
    show("7. Call without a token (401: Salesforce rejects it before any Apex runs)", "GET", f"{apex}/{ORDER['orderNumber']}", s, b, ms)


if __name__ == "__main__":
    main(sys.argv[1] if len(sys.argv) > 1 else None)
