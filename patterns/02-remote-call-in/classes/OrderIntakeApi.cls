/**
 * PATTERN 2: Remote Call-In — the REST "front door".
 *
 *   POST /services/apexrest/orders/v1          create or update an order (idempotent upsert)
 *   GET  /services/apexrest/orders/v1/{number} read an order back
 *
 * The external system authenticates with OAuth 2.0 (Client Credentials flow on an
 * External Client App), then sends:  Authorization: Bearer <access_token>
 *
 * Status codes the client can rely on:
 *   201 created · 200 updated / found · 400 validation failed · 404 not found
 *   409 conflict with a data rule · 500 unexpected (details only in Salesforce logs)
 *
 * Why a custom endpoint instead of the standard sObject API? It gives the caller ONE call
 * for account + order, business validation, a stable contract that doesn't change when
 * fields are renamed, and clean error messages. The standard API (PATCH by External ID)
 * is fine for simple single-object upserts: the client script shows both.
 */
@RestResource(urlMapping='/orders/v1/*')
global with sharing class OrderIntakeApi {
    @HttpPost
    global static void upsertOrder() {
        try {
            OrderIntakeService.OrderRequest req = OrderIntakeService.parse(
                RestContext.request.requestBody == null ? null : RestContext.request.requestBody.toString()
            );
            OrderIntakeService.validate(req);
            OrderIntakeService.OrderResult result = OrderIntakeService.upsertOrder(req);
            respond(result.created ? 201 : 200, result);
        } catch (OrderIntakeService.ValidationException e) {
            respondError(400, 'VALIDATION_FAILED', e.getMessage(), e.details);
        } catch (DmlException e) {
            respondError(409, 'DATA_RULE_FAILED', e.getDmlMessage(0), new List<String>{ String.valueOf(e.getDmlType(0)) });
        } catch (Exception e) {
            // Never leak stack traces to the caller; log them for the support team.
            System.debug(LoggingLevel.ERROR, 'OrderIntakeApi failure: ' + e.getMessage() + '\n' + e.getStackTraceString());
            respondError(500, 'INTERNAL_ERROR', 'Unexpected error. Check Salesforce debug logs.', new List<String>());
        }
    }

    @HttpGet
    global static void getOrder() {
        String orderNumber = EncodingUtil.urlDecode(
            RestContext.request.requestURI.substringAfterLast('/'), 'UTF-8'
        );
        if (String.isBlank(orderNumber) || orderNumber == 'v1') {
            respondError(400, 'MISSING_ORDER_NUMBER', 'Use GET /orders/v1/{orderNumber}.', new List<String>());
            return;
        }
        Customer_Order__c o = OrderIntakeService.getOrder(orderNumber);
        if (o == null) {
            respondError(404, 'NOT_FOUND', 'No order ' + orderNumber + '.', new List<String>());
            return;
        }
        respond(200, new Map<String, Object>{
            'orderNumber' => o.Order_Number__c,
            'orderId' => o.Id,
            'status' => o.Status__c,
            'amount' => o.Amount__c,
            'orderDate' => o.Order_Date__c,
            'sourceSystem' => o.Source_System__c,
            'lastSynced' => o.Last_Synced__c,
            'customer' => new Map<String, Object>{
                'accountId' => o.Account__c,
                'name' => o.Account__r?.Name,
                'externalId' => o.Account__r?.External_Id__c
            }
        });
    }

    private static void respond(Integer status, Object body) {
        RestResponse res = RestContext.response;
        res.statusCode = status;
        res.addHeader('Content-Type', 'application/json');
        res.responseBody = Blob.valueOf(JSON.serialize(body, true));
    }

    private static void respondError(Integer status, String code, String message, List<String> details) {
        respond(status, new Map<String, Object>{ 'errorCode' => code, 'message' => message, 'details' => details });
    }
}
