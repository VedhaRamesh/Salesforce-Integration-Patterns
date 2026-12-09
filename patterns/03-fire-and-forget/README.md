# Pattern 3: Fire and Forget

When a Customer Order becomes **Paid**, Salesforce tells the warehouse "ship this" and moves on.
It does not wait for an answer, and the user's save never depends on the warehouse being up.

```
User / OMS sets Status = Paid
  -> CustomerOrderTrigger -> ShipmentRequestPublisher
       before: stamps Sent_To_Warehouse__c
       after:  EventBus.publish(Shipment_Request__e)   (Publish After Commit)
  -> save commits -> event goes on the event bus (kept 72 h, each with a Replay ID)
  -> SwiftPack Warehouse (warehouse-app/) is subscribed over the Streaming API (CometD)
       -> adds the order to its pick list
  -> later, "Pack & ship": the warehouse PATCHes Status = Shipped   (a separate Remote Call-In)
```

| Piece | What it does |
|---|---|
| `Shipment_Request__e` | The message. High-volume platform event, **Publish After Commit**. |
| `Customer_Order__c.Sent_To_Warehouse__c` | When we fired it. Proves it was *sent*, not that it was *processed*. |
| `CustomerOrderTrigger` + `ShipmentRequestPublisher` | Fires one event per order that *becomes* Paid. One publish call per batch. Checks the SaveResults. |
| `ShipmentRequestPublisherTest` | 5 tests: paid on insert, not paid, change to paid, edit when already paid, 200-record bulk. |
| `Warehouse_Integration` | Permission set for the warehouse's integration user: read the event. |
| `warehouse-app/` | The receiver. Python standard library. Subscribes, stores the last Replay ID, ignores duplicates. |

## Run the warehouse

```
python3 patterns/03-fire-and-forget/warehouse-app/server.py     # http://127.0.0.1:8081
```
It logs in with the pattern 2 External Client App (`~/.intdev_oms.json`). In production the warehouse
would get its own External Client App and integration user with `Warehouse_Integration`.

## What to try (all tested against intdev)

| Try | What happens |
|---|---|
| In Salesforce, set an order's Status to Paid | It appears on the pick list in about a second ("Live"). |
| Go offline, mark orders Paid, come back online | Salesforce saved them without waiting. On return the warehouse subscribes from its last Replay ID and gets every missed event ("Caught up after offline"). |
| Replay all events kept (72 h) | Every event arrives again. The warehouse ignores the ones it already processed (EventUuid). |
| Set a Paid order to New and back to Paid | A second request for the same order. The warehouse does not pack it twice. |
| Pack & ship | The warehouse updates the Salesforce order to Shipped (REST PATCH upsert by Order Number). The answer comes back as a *new* call, never as a reply. |
| Run `rollback.apex` style code: make an order Paid, then `Database.rollback` | No event leaves Salesforce, because the event is Publish After Commit. |

## Deploy

```
sf project deploy start --source-dir patterns/03-fire-and-forget --target-org intdev --test-level RunSpecifiedTests --tests ShipmentRequestPublisherTest --tests OrderIntakeApiTest
```
