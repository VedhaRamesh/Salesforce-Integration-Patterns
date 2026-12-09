/**
 * Inbound REST is tested by filling RestContext.request / response yourself:
 * no HTTP happens in a test, you call the @HttpPost / @HttpGet method directly.
 *
 * The API runs in USER_MODE, so every test runs as a user shaped like the real
 * integration user: Standard User profile + the Order_Intake_API_Access permission set.
 */
@IsTest
private class OrderIntakeApiTest {
    private static final String GOOD =
        '{"orderNumber":"ORD-1001","customer":{"externalId":"OMS-C-77","name":"Bluebird Cafe"},' +
        '"amount":249.50,"status":"Paid","orderDate":"2026-12-08","sourceSystem":"OMS"}';

    @TestSetup
    static void makeIntegrationUser() {
        Profile p = [SELECT Id FROM Profile WHERE Name = 'Standard User' LIMIT 1];
        User u = new User(
            Alias = 'omsint', Email = 'oms.integration@example.com', EmailEncodingKey = 'UTF-8',
            LastName = 'OMS Integration', LanguageLocaleKey = 'en_US', LocaleSidKey = 'en_US',
            ProfileId = p.Id, TimeZoneSidKey = 'Asia/Kolkata',
            Username = 'oms.integration.' + System.currentTimeMillis() + '@example.com'
        );
        insert u;
        insert new PermissionSetAssignment(
            AssigneeId = u.Id,
            PermissionSetId = [SELECT Id FROM PermissionSet WHERE Name = 'Order_Intake_API_Access'].Id
        );
    }

    private static User integrationUser() {
        return [SELECT Id FROM User WHERE Alias = 'omsint' LIMIT 1];
    }

    private static RestResponse post(String body) {
        RestRequest req = new RestRequest();
        req.requestURI = '/services/apexrest/orders/v1';
        req.httpMethod = 'POST';
        req.requestBody = body == null ? null : Blob.valueOf(body);
        RestContext.request = req;
        RestContext.response = new RestResponse();
        OrderIntakeApi.upsertOrder();
        return RestContext.response;
    }

    private static RestResponse get(String path) {
        RestRequest req = new RestRequest();
        req.requestURI = '/services/apexrest/orders/v1' + path;
        req.httpMethod = 'GET';
        RestContext.request = req;
        RestContext.response = new RestResponse();
        OrderIntakeApi.getOrder();
        return RestContext.response;
    }

    private static Map<String, Object> json(RestResponse res) {
        return (Map<String, Object>) JSON.deserializeUntyped(res.responseBody.toString());
    }

    @IsTest
    static void createsAccountAndOrder() {
        System.runAs(integrationUser()) {
            RestResponse res = post(GOOD);
            Assert.areEqual(201, res.statusCode);
            Assert.isTrue((Boolean) json(res).get('created'));

            Customer_Order__c o = [SELECT Amount__c, Status__c, Account__r.Name, Account__r.External_Id__c FROM Customer_Order__c];
            Assert.areEqual(249.50, o.Amount__c);
            Assert.areEqual('Paid', o.Status__c);
            Assert.areEqual('Bluebird Cafe', o.Account__r.Name);
            Assert.areEqual('OMS-C-77', o.Account__r.External_Id__c);
        }
    }

    @IsTest
    static void retryIsIdempotent() {
        System.runAs(integrationUser()) {
            post(GOOD);
            RestResponse second = post(GOOD.replace('"Paid"', '"Shipped"'));
            Assert.areEqual(200, second.statusCode, 'Same order number must update, not create');
            Assert.isFalse((Boolean) json(second).get('created'));
            Assert.areEqual(1, [SELECT COUNT() FROM Customer_Order__c]);
            Assert.areEqual(1, [SELECT COUNT() FROM Account]);
            Assert.areEqual('Shipped', [SELECT Status__c FROM Customer_Order__c].Status__c);
        }
    }

    @IsTest
    static void reportsEveryValidationProblem() {
        System.runAs(integrationUser()) {
            RestResponse res = post('{"orderNumber":"","customer":{},"amount":-5,"status":"Lost"}');
            Assert.areEqual(400, res.statusCode);
            Map<String, Object> body = json(res);
            Assert.areEqual('VALIDATION_FAILED', body.get('errorCode'));
            Assert.areEqual(5, ((List<Object>) body.get('details')).size());
            Assert.areEqual(0, [SELECT COUNT() FROM Account], 'Nothing may be written on a bad request');
        }
    }

    @IsTest
    static void rejectsBrokenJson() {
        System.runAs(integrationUser()) {
            RestResponse res = post('{"orderNumber": ');
            Assert.areEqual(400, res.statusCode);
            Assert.areEqual('VALIDATION_FAILED', json(res).get('errorCode'));
        }
    }

    @IsTest
    static void rejectsEmptyBody() {
        System.runAs(integrationUser()) {
            Assert.areEqual(400, post(null).statusCode);
        }
    }

    @IsTest
    static void getReturnsOrder() {
        System.runAs(integrationUser()) {
            post(GOOD);
            RestResponse res = get('/ORD-1001');
            Assert.areEqual(200, res.statusCode);
            Map<String, Object> body = json(res);
            Assert.areEqual('Paid', body.get('status'));
            Assert.areEqual('Bluebird Cafe', ((Map<String, Object>) body.get('customer')).get('name'));
        }
    }

    @IsTest
    static void getUnknownIs404() {
        System.runAs(integrationUser()) {
            Assert.areEqual(404, get('/NOPE-1').statusCode);
        }
    }

    @IsTest
    static void getWithoutNumberIs400() {
        System.runAs(integrationUser()) {
            Assert.areEqual(400, get('').statusCode);
        }
    }

    @IsTest
    static void dataRuleFailureIs409AndRollsBack() {
        System.runAs(integrationUser()) {
            // Passes our validation but breaks a database rule: Account.Name holds at most 255 characters.
            RestResponse res = post(GOOD.replace('Bluebird Cafe', 'x'.repeat(300)));
            Assert.areEqual(409, res.statusCode);
            Assert.areEqual('DATA_RULE_FAILED', json(res).get('errorCode'));
            Assert.areEqual(0, [SELECT COUNT() FROM Customer_Order__c]);
        }
    }
}
