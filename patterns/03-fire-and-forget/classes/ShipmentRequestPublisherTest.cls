@IsTest
private class ShipmentRequestPublisherTest {
    @TestSetup
    static void data() {
        insert new Account(Name = 'Leaf & Ladle', External_Id__c = 'T-ACC-1');
    }

    static Id accountId;

    static Customer_Order__c order(String num, String status) {
        if (accountId == null) {
            accountId = [SELECT Id FROM Account WHERE External_Id__c = 'T-ACC-1'].Id;
        }
        return new Customer_Order__c(Order_Number__c = num, Account__c = accountId, Amount__c = 2400, Status__c = status);
    }

    @IsTest
    static void newOrderThatIsAlreadyPaidFiresOneEvent() {
        Customer_Order__c o = order('T-1', 'Paid');
        Test.startTest();
        insert o;
        Test.stopTest(); // delivers the published events

        System.assertEquals(1, ShipmentRequestPublisher.lastPublished.size());
        Shipment_Request__e e = ShipmentRequestPublisher.lastPublished[0];
        System.assertEquals('T-1', e.Order_Number__c);
        System.assertEquals('Leaf & Ladle', e.Customer_Name__c);
        System.assertEquals(2400, e.Amount__c);
        System.assertEquals(o.Id, e.Order_Id__c);
        System.assertNotEquals(null, [SELECT Sent_To_Warehouse__c FROM Customer_Order__c WHERE Id = :o.Id].Sent_To_Warehouse__c);
    }

    @IsTest
    static void newOrderThatIsNotPaidFiresNothing() {
        Customer_Order__c o = order('T-2', 'New');
        insert o;
        System.assertEquals(0, ShipmentRequestPublisher.lastPublished.size());
        System.assertEquals(null, [SELECT Sent_To_Warehouse__c FROM Customer_Order__c WHERE Id = :o.Id].Sent_To_Warehouse__c);
    }

    @IsTest
    static void changingToPaidFiresOnce() {
        Customer_Order__c o = order('T-3', 'New');
        insert o;
        Test.startTest();
        o.Status__c = 'Paid';
        update o;
        Test.stopTest();
        System.assertEquals(1, ShipmentRequestPublisher.lastPublished.size());
    }

    @IsTest
    static void editingAnOrderThatIsAlreadyPaidDoesNotFireAgain() {
        Customer_Order__c o = order('T-4', 'Paid');
        insert o;
        ShipmentRequestPublisher.lastPublished.clear();
        o.Amount__c = 2500;
        update o;
        System.assertEquals(0, ShipmentRequestPublisher.lastPublished.size());
    }

    @IsTest
    static void bulkSaveFiresOnePublishForTheWholeBatch() {
        List<Customer_Order__c> orders = new List<Customer_Order__c>();
        for (Integer i = 0; i < 200; i++) {
            orders.add(order('B-' + i, 'Paid'));
        }
        Test.startTest();
        insert orders;
        Test.stopTest();
        System.assertEquals(200, ShipmentRequestPublisher.lastPublished.size(), 'one publish call carries all 200 events');
    }
}
