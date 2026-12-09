# ChaiLeaf OMS: the external system for Pattern 2

A small, working Order Management System that pushes its orders into Salesforce
through the Apex REST endpoint `/services/apexrest/orders/v1` (Remote Call-In).

```bash
python3 patterns/02-remote-call-in/oms-app/server.py
# open http://127.0.0.1:8080
```

Needs `~/.intdev_oms.json` (chmod 600) with the External Client App's `domain`,
`client_id` and `client_secret`: see `../README.md`. Python standard library only.

What to try:

| Do this | Salesforce answers |
|---|---|
| Send a new order | 201 Created, with the record ID |
| Send the same order again (or edit it, then send) | 200 Updated, same record, no duplicate |
| Send the draft with bad data | 400 VALIDATION_FAILED, every problem listed |
| Simulate an expired token, then send | 401, the OMS gets a new token and retries once |
| Call with no token | 401 INVALID_SESSION_ID, no Apex runs |
| Read back | GET /orders/v1/{orderNumber}: what Salesforce holds |

How it keeps secrets: the browser never sees the client secret or the token; only
`server.py` does, in memory. It listens on 127.0.0.1 only and refuses cross-site POSTs.
OMS orders are stored in `data/orders.json` (local only).
