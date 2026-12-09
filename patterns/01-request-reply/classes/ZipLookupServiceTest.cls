/**
 * Callouts are not allowed in tests: every outcome is simulated with HttpCalloutMock.
 * Covering success, not-found, server error and network failure is the habit to build.
 */
@IsTest
private class ZipLookupServiceTest {
    private class MockResponse implements HttpCalloutMock {
        Integer status;
        String body;
        Boolean throwError = false;
        String lastEndpoint;

        MockResponse(Integer status, String body) {
            this.status = status;
            this.body = body;
        }

        public HttpResponse respond(HttpRequest req) {
            lastEndpoint = req.getEndpoint();
            if (throwError) {
                throw new CalloutException('Read timed out');
            }
            HttpResponse res = new HttpResponse();
            res.setStatusCode(status);
            res.setBody(body);
            return res;
        }
    }

    private static final String OK_BODY =
        '{"country":"United States","post code":"90210","places":[' +
        '{"place name":"Beverly Hills","state":"California","state abbreviation":"CA"}]}';

    @IsTest
    static void returnsPlacesOnSuccess() {
        MockResponse mock = new MockResponse(200, OK_BODY);
        Test.setMock(HttpCalloutMock.class, mock);

        Test.startTest();
        ZipLookupService.LookupResult r = ZipLookupController.lookup('US', ' 90210 ');
        Test.stopTest();

        Assert.isTrue(r.found);
        Assert.areEqual('Beverly Hills', r.places[0].city);
        Assert.areEqual('CA', r.places[0].stateCode);
        Assert.areEqual('callout:ZipLookup/us/90210', mock.lastEndpoint);
    }

    @IsTest
    static void notFoundIsNotAnError() {
        Test.setMock(HttpCalloutMock.class, new MockResponse(404, '{}'));
        ZipLookupService.LookupResult r = ZipLookupService.lookup('US', '00000');
        Assert.isFalse(r.found);
    }

    @IsTest
    static void serverErrorSurfacesToUi() {
        Test.setMock(HttpCalloutMock.class, new MockResponse(503, ''));
        try {
            ZipLookupController.lookup('US', '90210');
            Assert.fail('Expected exception');
        } catch (AuraHandledException e) {
            Assert.isNotNull(e);
        }
    }

    @IsTest
    static void networkFailureIsWrapped() {
        MockResponse mock = new MockResponse(200, OK_BODY);
        mock.throwError = true;
        Test.setMock(HttpCalloutMock.class, mock);
        try {
            ZipLookupService.lookup('US', '90210');
            Assert.fail('Expected exception');
        } catch (ZipLookupService.ZipLookupException e) {
            Assert.isTrue(e.getMessage().contains('unreachable'));
        }
    }

    @IsTest
    static void blankInputRejected() {
        try {
            ZipLookupService.lookup('US', '');
            Assert.fail('Expected exception');
        } catch (ZipLookupService.ZipLookupException e) {
            Assert.isTrue(e.getMessage().contains('required'));
        }
    }

    @IsTest
    static void appliesAddressToAccount() {
        Account a = new Account(Name = 'Test');
        insert a;
        ZipLookupController.applyToAccount(a.Id, 'Beverly Hills', 'California', 'United States', '90210');
        a = [SELECT BillingCity, BillingPostalCode FROM Account WHERE Id = :a.Id];
        Assert.areEqual('Beverly Hills', a.BillingCity);
        Assert.areEqual('90210', a.BillingPostalCode);
    }
}
