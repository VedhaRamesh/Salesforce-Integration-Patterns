# Pattern 2: Remote Call-In

An external Order Management System (OMS) pushes orders **into** Salesforce.

```
OMS (client/oms_client.py)
  1. POST /services/oauth2/token   grant_type=client_credentials  -> access token
  2. POST /services/apexrest/orders/v1   Authorization: Bearer ...  -> 201 created / 200 updated
Salesforce runs the call as the External Client App's run-as user, limited by
the Order_Intake_API_Access permission set (the API runs in USER_MODE).
```

| Piece | What it does |
|---|---|
| `Account.External_Id__c` | Customer id from the OMS. Unique external ID: upsert key. |
| `Customer_Order__c` (+ `Order_Number__c` external ID) | The orders. |
| `OrderIntakeApi` | `@RestResource` front door: POST upsert, GET read, clear status codes. |
| `OrderIntakeService` | Parse, validate (all problems at once), upsert account + order in one transaction. |
| `OrderIntakeApiTest` | 9 tests, run as a permission-set integration user. |
| `Order_Intake_API_Access` | What the integration may touch. Assign to the run-as user. |
| `client/oms_client.py` | The external system: token, create, retry, read, bad request, standard-API upsert, no-token call. |

## One-time setup: External Client App (Client Credentials)

1. **Setup → External Client App Manager → New External Client App**
   - Name `OMS Integration`, contact email: yours, Distribution State: **Local**.
   - **API (Enable OAuth Settings)**: tick it.
     - Callback URL: `https://login.salesforce.com/services/oauth2/callback` (required, not used by this flow)
     - OAuth Scopes: **Manage user data via APIs (api)**
     - Flow Enablement: tick **Enable Client Credentials Flow**
   - Create.
2. **Policies tab → Edit → OAuth Policies**
   - Tick **Enable Client Credentials Flow**, set **Run As** to your user.
     (In production: a dedicated integration user with the *Salesforce Integration* license, API Only.)
   - Save.
3. Make sure the run-as user has the **Order Intake API Access** permission set (already assigned to you).
4. **Settings tab → OAuth Settings → Consumer Key and Secret** (Salesforce emails you a code), copy both.
5. Put them in `~/.intdev_oms.json` (already created with your domain, permissions 600). Never commit this file.
6. Run: `python3 patterns/02-remote-call-in/client/oms_client.py`
   A new app can take a few minutes before the token call works.

## Deploy

```
sf project deploy start --source-dir patterns/02-remote-call-in --target-org intdev --test-level RunSpecifiedTests --tests OrderIntakeApiTest
```
