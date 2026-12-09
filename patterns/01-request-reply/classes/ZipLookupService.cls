/**
 * PATTERN 1: Remote Process Invocation — Request and Reply
 *
 * Salesforce calls an external system SYNCHRONOUSLY and waits for the answer
 * before continuing. Use it when the user (or the next step) needs the result now.
 *
 * Key learning points in this class:
 *  1. Named Credential ("callout:ZipLookup") — no hard-coded URL, no Remote Site Setting,
 *     auth handled by the External Credential + Permission Set principal mapping.
 *  2. Explicit timeout — default is 10s, max 120s per callout.
 *  3. Handle every outcome: 2xx, 404 (business "not found"), other HTTP errors,
 *     and CalloutException (network/timeout).
 *  4. Typed response parsing — JSON.deserialize into Apex classes, not untyped maps.
 *  5. Limits to remember: 100 callouts per transaction, 120s total, and NO callout
 *     after uncommitted DML in the same transaction ("You have uncommitted work pending").
 */
public with sharing class ZipLookupService {
    @TestVisible
    private static final String NAMED_CREDENTIAL = 'callout:ZipLookup';
    private static final Integer TIMEOUT_MS = 10000;

    public class ZipLookupException extends Exception {}

    // ---- Response model (mirrors the external API's JSON) ----
    public class LookupResult {
        @AuraEnabled public String postalCode;
        @AuraEnabled public String country;
        @AuraEnabled public List<Place> places = new List<Place>();
        @AuraEnabled public Boolean found = false;
    }

    public class Place {
        @AuraEnabled public String city;
        @AuraEnabled public String state;
        @AuraEnabled public String stateCode;
    }

    public static LookupResult lookup(String countryCode, String postalCode) {
        if (String.isBlank(countryCode) || String.isBlank(postalCode)) {
            throw new ZipLookupException('Country code and postal code are required.');
        }

        HttpRequest req = new HttpRequest();
        req.setEndpoint(
            NAMED_CREDENTIAL + '/' +
            EncodingUtil.urlEncode(countryCode.trim().toLowerCase(), 'UTF-8') + '/' +
            EncodingUtil.urlEncode(postalCode.trim(), 'UTF-8')
        );
        req.setMethod('GET');
        req.setHeader('Accept', 'application/json');
        req.setTimeout(TIMEOUT_MS);

        HttpResponse res;
        try {
            res = new Http().send(req);
        } catch (CalloutException e) {
            // Network failure, DNS, timeout, or missing principal access.
            throw new ZipLookupException('Address service unreachable: ' + e.getMessage());
        }

        LookupResult result = new LookupResult();
        result.postalCode = postalCode.trim();

        Integer status = res.getStatusCode();
        if (status == 404) {
            return result; // A valid "not found" business outcome, not an error.
        }
        if (status < 200 || status >= 300) {
            throw new ZipLookupException(
                'Address service returned HTTP ' + status + ': ' + res.getStatus()
            );
        }

        return parse(res.getBody(), result);
    }

    // The API uses keys with spaces ("place name"), so we parse untyped once
    // and map into our clean model. For well-named JSON, prefer JSON.deserialize(body, MyType.class).
    private static LookupResult parse(String body, LookupResult result) {
        Map<String, Object> root = (Map<String, Object>) JSON.deserializeUntyped(body);
        result.country = (String) root.get('country');
        for (Object o : (List<Object>) root.get('places')) {
            Map<String, Object> p = (Map<String, Object>) o;
            Place place = new Place();
            place.city = (String) p.get('place name');
            place.state = (String) p.get('state');
            place.stateCode = (String) p.get('state abbreviation');
            result.places.add(place);
        }
        result.found = !result.places.isEmpty();
        return result;
    }
}
