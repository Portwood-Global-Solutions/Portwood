/**
 * Resolves the Portwood Brand (#369) a signature email should use — the sender
 * identity a Template optionally points at via DocGen_Template__c.Brand__c.
 * Per-transaction cached so a bulk send issues at most one query per distinct
 * request and one per distinct brand, regardless of recipient count.
 *
 * Inherited sharing: the caching and the "active brand" rule follow the caller.
 * Only the two reads in BrandStore below run without sharing (see the comment there).
 */
public inherited sharing class DocGenBrandResolver {
    private static Map<Id, Id> requestBrandCache = new Map<Id, Id>();
    private static Map<Id, DocGen_Brand__c> brandCache = new Map<Id, DocGen_Brand__c>();

    /**
     * The Brand Id for the given signature request: the request's own
     * Brand__c (set directly for a customer-uploaded-PDF request — #482 —
     * which has no Template__c to derive one from) when present, otherwise
     * the Brand its Template points at, otherwise null. Does NOT check
     * Is_Active__c — getBrand() below is where "active" is enforced, so a
     * brand deactivated after being assigned still resolves here but getBrand()
     * returns null for it, falling through to the org default exactly the same
     * way as if no brand had ever been assigned.
     */
    public static Id resolveBrandForRequest(Id requestId) {
        if (requestId == null) {
            return null;
        }
        if (requestBrandCache.containsKey(requestId)) {
            return requestBrandCache.get(requestId);
        }

        List<DocGen_Signature_Request__c> reqs = new BrandStore().requestBrandRow(requestId);
        if (reqs.isEmpty()) {
            requestBrandCache.put(requestId, null);
            return null;
        }

        Id brandId = reqs[0].Brand__c != null
            ? reqs[0].Brand__c
            : (reqs[0].Template__c != null ? reqs[0].Template__r.Brand__c : null);
        requestBrandCache.put(requestId, brandId);
        return brandId;
    }

    /**
     * The Brand row for a Brand Id, or null when brandId is null, the record no
     * longer exists, or Is_Active__c is false — the single place "is this brand
     * usable right now" is decided.
     */
    public static DocGen_Brand__c getBrand(Id brandId) {
        if (brandId == null) {
            return null;
        }
        if (brandCache.containsKey(brandId)) {
            return brandCache.get(brandId);
        }

        List<DocGen_Brand__c> rows = new BrandStore().activeBrandRow(brandId);
        DocGen_Brand__c brand = rows.isEmpty() ? null : rows[0];
        brandCache.put(brandId, brand);
        return brand;
    }

    @TestVisible
    private static void clearCache() {
        requestBrandCache = new Map<Id, Id>();
        brandCache = new Map<Id, DocGen_Brand__c>();
    }

    // Security review (Checkmarx tasks 425, 426): without sharing and system mode on purpose,
    // narrowed to these two read-only queries. Brand emails (next-signer, completion, PIN) are
    // sent inside the GUEST signer's own transaction, where DocGen_Signature_Request__c and
    // DocGen_Brand__c (both external sharing Private) are not shared to the guest; with sharing,
    // both reads return no rows and the email silently falls back to the org-default sender and
    // logo. Platform-event and async sends run as the Automated Process user, which has no
    // Portwood permission set, so a USER_MODE read would fail. The reads return branding only
    // (sender address Id, colors, logo, company name, footer) for one request or one active
    // brand, by Id.
    private without sharing class BrandStore {
        public List<DocGen_Signature_Request__c> requestBrandRow(Id requestId) {
            // Advisory only (#390 shape) — a throwing guard under the Automated
            // Process user (platform-event trigger / async finalizer, no permission
            // set and not 'Guest' either) abandoned brand resolution entirely rather
            // than falling back to the org default, dropping the sequential
            // next-signer email in the caller that doesn't catch it locally.
            DocGenFlsGuard.advisoryAssertAccessible(
                DocGen_Signature_Request__c.sObjectType,
                new Set<String>{ 'Template__c', 'Brand__c' }
            );
            DocGenFlsGuard.advisoryAssertAccessible(DocGen_Template__c.sObjectType, new Set<String>{ 'Brand__c' });
            /* code-analyzer-suppress ApexFlsViolation */
            return [
                SELECT Brand__c, Template__c, Template__r.Brand__c
                FROM DocGen_Signature_Request__c
                WHERE Id = :requestId
                WITH SYSTEM_MODE
                LIMIT 1
            ];
        }

        public List<DocGen_Brand__c> activeBrandRow(Id brandId) {
            // Advisory only — same #390 shape as requestBrandRow above.
            DocGenFlsGuard.advisoryAssertAccessible(
                DocGen_Brand__c.sObjectType,
                new Set<String>{
                    'OWA_Id__c',
                    'Brand_Color__c',
                    'Logo_Url__c',
                    'Logo_Url_Extended__c',
                    'Logo_Asset_Key__c',
                    'Logo_Height__c',
                    'Company_Name__c',
                    'Footer_Text__c',
                    'Is_Active__c'
                }
            );
            /* code-analyzer-suppress ApexFlsViolation */
            return [
                SELECT
                    Id,
                    Name,
                    OWA_Id__c,
                    Brand_Color__c,
                    Logo_Url__c,
                    Logo_Url_Extended__c,
                    Logo_Asset_Key__c,
                    Logo_Height__c,
                    Company_Name__c,
                    Footer_Text__c,
                    Is_Active__c
                FROM DocGen_Brand__c
                WHERE Id = :brandId AND Is_Active__c = TRUE
                WITH SYSTEM_MODE
                LIMIT 1
            ];
        }
    }
}
