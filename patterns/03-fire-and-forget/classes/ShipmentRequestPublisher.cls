/**
 * PATTERN 3: Fire and Forget.
 *
 * When a Customer Order becomes Paid, Salesforce tells the warehouse "ship this" and moves on.
 * It does not wait for the warehouse, and the user's save never depends on the warehouse being up.
 *
 * Key learning points:
 *  1. The message is a Platform Event (Shipment_Request__e). The warehouse SUBSCRIBES to it;
 *     Salesforce never calls the warehouse, so no endpoint, firewall hole or timeout on our side.
 *  2. Publish After Commit (set on the event): the event is only sent if the order save commits.
 *     If the transaction rolls back, no "ghost" shipment request ever leaves Salesforce.
 *  3. EventBus.publish() success means "accepted for delivery", NOT "the warehouse shipped it".
 *     Sent_To_Warehouse__c records that we sent it. Nothing records a reply, because there is none.
 *  4. Events are kept for 72 hours with a Replay ID, so a warehouse that was offline catches up.
 *  5. Delivery is at-least-once: the subscriber must ignore duplicates (by EventUuid / order number).
 *  6. One publish call for the whole trigger batch (bulk-safe: 200 orders = 1 publish).
 */
public with sharing class ShipmentRequestPublisher {
    public static final String READY_STATUS = 'Paid';

    @TestVisible
    private static List<Shipment_Request__e> lastPublished = new List<Shipment_Request__e>();

    /** before insert / before update: stamp when we fired the request. */
    public static void stamp(List<Customer_Order__c> orders, Map<Id, Customer_Order__c> oldMap) {
        Datetime now = System.now();
        for (Customer_Order__c o : orders) {
            if (becameReady(o, oldMap)) {
                o.Sent_To_Warehouse__c = now;
            }
        }
    }

    /** after insert / after update: publish one event per order that just became Paid. */
    public static void publish(List<Customer_Order__c> orders, Map<Id, Customer_Order__c> oldMap) {
        List<Customer_Order__c> ready = new List<Customer_Order__c>();
        Set<Id> accountIds = new Set<Id>();
        for (Customer_Order__c o : orders) {
            if (becameReady(o, oldMap)) {
                ready.add(o);
                accountIds.add(o.Account__c);
            }
        }
        if (ready.isEmpty()) {
            return;
        }

        Map<Id, Account> accounts = new Map<Id, Account>([SELECT Id, Name FROM Account WHERE Id IN :accountIds]);
        List<Shipment_Request__e> events = new List<Shipment_Request__e>();
        for (Customer_Order__c o : ready) {
            Account a = accounts.get(o.Account__c);
            events.add(new Shipment_Request__e(
                Order_Id__c = o.Id,
                Order_Number__c = o.Order_Number__c,
                Customer_Name__c = a == null ? null : a.Name,
                Amount__c = o.Amount__c,
                Requested_At__c = o.Sent_To_Warehouse__c
            ));
        }

        // Fire. With Publish After Commit this only queues the events; they leave when the order commits.
        List<Database.SaveResult> results = EventBus.publish(events);
        for (Integer i = 0; i < results.size(); i++) {
            if (!results[i].isSuccess()) {
                // Fire and forget still means "check that the message was accepted".
                // A real org would write this to a log object or raise an alert.
                for (Database.Error e : results[i].getErrors()) {
                    System.debug(LoggingLevel.ERROR, 'Shipment request for ' + events[i].Order_Number__c +
                        ' was not accepted: ' + e.getStatusCode() + ' ' + e.getMessage());
                }
            }
        }
        lastPublished = events;
    }

    private static Boolean becameReady(Customer_Order__c o, Map<Id, Customer_Order__c> oldMap) {
        if (o.Status__c != READY_STATUS) {
            return false;
        }
        Customer_Order__c old = oldMap == null ? null : oldMap.get(o.Id);
        return old == null || old.Status__c != READY_STATUS;
    }
}
