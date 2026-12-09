/**
 * PATTERN 2: Remote Call-In — the logic behind the REST endpoint.
 *
 * An external system (here: an Order Management System) calls INTO Salesforce
 * to create or update data. Key learning points:
 *  1. Idempotency with External IDs: upsert on Order_Number__c / External_Id__c means the
 *     caller can safely retry the same request. A retry updates, it never duplicates.
 *  2. Relationship by External ID: Account__r = new Account(External_Id__c = ...) links the
 *     order to its account without a SOQL query.
 *  3. Validate everything the caller sends and return ALL problems at once (a good API
 *     tells the client exactly what to fix).
 *  4. One transaction: a Savepoint so a failure on the order never leaves a half-written account.
 *  5. USER_MODE: object, field and sharing access of the integration (run-as) user are enforced,
 *     so the permission set decides what the external system may touch.
 */
public with sharing class OrderIntakeService {
    public static final Set<String> STATUSES = new Set<String>{ 'New', 'Paid', 'Shipped', 'Cancelled' };

    public class ValidationException extends Exception {
        public List<String> details = new List<String>();
    }

    // ---- Request contract (what the external system sends) ----
    public class OrderRequest {
        public String orderNumber;
        public CustomerInfo customer;
        public Decimal amount;
        public String status;
        public Date orderDate;
        public String sourceSystem;
    }

    public class CustomerInfo {
        public String externalId;
        public String name;
    }

    // ---- Response contract (what Salesforce answers) ----
    public class OrderResult {
        public String orderNumber;
        public Id orderId;
        public Id accountId;
        public String status;
        public Boolean created;
    }

    public static OrderRequest parse(String body) {
        if (String.isBlank(body)) {
            throw newValidation('Request body is empty.', new List<String>());
        }
        try {
            // Lenient: unknown fields are ignored, so the client can add fields without breaking us.
            // Use JSON.deserializeStrict to reject unknown fields instead.
            return (OrderRequest) JSON.deserialize(body, OrderRequest.class);
        } catch (JSONException e) {
            throw newValidation('Body is not valid JSON for an order.', new List<String>{ e.getMessage() });
        }
    }

    public static void validate(OrderRequest r) {
        List<String> problems = new List<String>();
        if (String.isBlank(r.orderNumber)) {
            problems.add('orderNumber is required.');
        } else if (r.orderNumber.length() > 40) {
            problems.add('orderNumber must be 40 characters or fewer.');
        }
        if (r.customer == null || String.isBlank(r.customer.externalId)) {
            problems.add('customer.externalId is required.');
        }
        if (r.customer == null || String.isBlank(r.customer.name)) {
            problems.add('customer.name is required.');
        }
        if (r.amount == null || r.amount < 0) {
            problems.add('amount is required and must be 0 or more.');
        }
        if (r.status != null && !STATUSES.contains(r.status)) {
            problems.add('status must be one of: ' + String.join(new List<String>(STATUSES), ', ') + '.');
        }
        if (!problems.isEmpty()) {
            throw newValidation('The order has ' + problems.size() + ' problem(s).', problems);
        }
    }

    public static OrderResult upsertOrder(OrderRequest r) {
        Savepoint sp = Database.setSavepoint();
        try {
            Account acc = new Account(External_Id__c = r.customer.externalId, Name = r.customer.name);
            Database.UpsertResult accResult = Database.upsert(acc, Account.External_Id__c, true, AccessLevel.USER_MODE);

            Customer_Order__c ord = new Customer_Order__c(
                Name = r.orderNumber,
                Order_Number__c = r.orderNumber,
                Amount__c = r.amount,
                Status__c = r.status == null ? 'New' : r.status,
                Order_Date__c = r.orderDate,
                Source_System__c = String.isBlank(r.sourceSystem) ? 'Unknown' : r.sourceSystem,
                Last_Synced__c = System.now(),
                // Link by the parent's External ID: no query needed.
                Account__r = new Account(External_Id__c = r.customer.externalId)
            );
            Database.UpsertResult ordResult = Database.upsert(ord, Customer_Order__c.Order_Number__c, true, AccessLevel.USER_MODE);

            OrderResult result = new OrderResult();
            result.orderNumber = r.orderNumber;
            result.orderId = ordResult.getId();
            result.accountId = accResult.getId();
            result.status = ord.Status__c;
            result.created = ordResult.isCreated();
            return result;
        } catch (Exception e) {
            Database.rollback(sp);
            throw e;
        }
    }

    public static Customer_Order__c getOrder(String orderNumber) {
        List<Customer_Order__c> rows = [
            SELECT Id, Order_Number__c, Amount__c, Status__c, Order_Date__c, Source_System__c,
                   Last_Synced__c, Account__c, Account__r.Name, Account__r.External_Id__c
            FROM Customer_Order__c
            WHERE Order_Number__c = :orderNumber
            WITH USER_MODE
            LIMIT 1
        ];
        return rows.isEmpty() ? null : rows[0];
    }

    private static ValidationException newValidation(String message, List<String> details) {
        ValidationException e = new ValidationException(message);
        e.details = details;
        return e;
    }
}
