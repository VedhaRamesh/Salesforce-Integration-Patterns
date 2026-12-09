/** Pattern 3: one trigger per object, logic lives in the handler class. */
trigger CustomerOrderTrigger on Customer_Order__c (before insert, before update, after insert, after update) {
    if (Trigger.isBefore) {
        ShipmentRequestPublisher.stamp(Trigger.new, Trigger.oldMap);
    } else {
        ShipmentRequestPublisher.publish(Trigger.new, Trigger.oldMap);
    }
}
