/**
 * Thin LWC-facing controller. Keeps the integration logic in ZipLookupService
 * so it can be reused from Flow, triggers (via async) or other services.
 */
public with sharing class ZipLookupController {
    @AuraEnabled
    public static ZipLookupService.LookupResult lookup(String countryCode, String postalCode) {
        try {
            return ZipLookupService.lookup(countryCode, postalCode);
        } catch (ZipLookupService.ZipLookupException e) {
            throw new AuraHandledException(e.getMessage());
        }
    }

    // Callout happens FIRST (above, in a separate server call), DML happens here.
    // Doing the callout after DML in the same transaction would fail.
    // Full country/state NAMES are used: they match picklist labels when State & Country
    // picklists are enabled, and are plain text when they are not.
    @AuraEnabled
    public static void applyToAccount(Id accountId, String city, String state, String country, String postalCode) {
        update new Account(
            Id = accountId,
            BillingCity = city,
            BillingState = state,
            BillingCountry = country,
            BillingPostalCode = postalCode
        );
    }
}
