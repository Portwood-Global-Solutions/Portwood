/**
 * #719 — the e-signature consent text a signer agrees to next to the consent
 * checkbox.
 *
 * Resolution order (the most specific text wins):
 *   1. the request's template — DocGen_Template__c.Signer_Consent_Text__c
 *   2. the org default — DocGen_Signature_Consent__mdt record Org_Default
 *   3. Portwood's built-in sentence — Custom Label DocGenSigner_ConsentDefault
 * A multi-template packet uses its request's own Template__c; a request with no
 * template (raw source-document send) uses the org default, the same way
 * "Hide Decline" works.
 *
 * The text is resolved on the server every time: when the signing page loads
 * (validateToken returns it with its SHA-256 fingerprint), when the page checks
 * it just before saving (verifyConsentText), and when the audit record is
 * written. The audit never takes the text from the browser.
 *
 * Without sharing: called from the guest signing pages, where the template must
 * be readable through the token-bound lookup (see DocGenSignatureGuestSecurity).
 */
public without sharing class DocGenSignerConsent {
    /** DeveloperName of the one custom metadata record Portwood reads. */
    public static final String ORG_DEFAULT_RECORD = 'Org_Default';

    /** Same cap as the three Long Text Area fields that hold the text. */
    public static final Integer MAX_LENGTH = 5000;

    // Custom metadata records can't be inserted in a test, so tests set the org
    // default here. Null means read the real record.
    @TestVisible
    private static String testOrgDefault;

    private static Boolean orgDefaultLoaded = false;
    private static String orgDefaultCache;

    /** Resolves the text for a template given the template's own field value. */
    public static String resolveText(String templateText) {
        if (String.isNotBlank(templateText)) {
            return templateText;
        }
        String orgText = orgDefaultText();
        if (String.isNotBlank(orgText)) {
            return orgText;
        }
        return builtInText();
    }

    /** Resolves the text for a template Id (null = no template). */
    public static String resolveForTemplate(Id templateId) {
        return resolveText(templateText(templateId));
    }

    /** Portwood's built-in sentence, in the running user's language. */
    public static String builtInText() {
        return System.Label.DocGenSigner_ConsentDefault;
    }

    /** SHA-256 fingerprint of the text, hex. The page sends it back to prove what it showed. */
    public static String hashOf(String text) {
        return EncodingUtil.convertToHex(Crypto.generateDigest('SHA-256', Blob.valueOf(text == null ? '' : text)));
    }

    /** The org default, or null when none is set. Read once per transaction. */
    public static String orgDefaultText() {
        if (testOrgDefault != null) {
            return testOrgDefault;
        }
        if (!orgDefaultLoaded) {
            orgDefaultLoaded = true;
            // getInstance() returns only the first 255 characters of a Long Text
            // Area field, so read the record with SOQL. Admin-authored, non-
            // confidential config shown to every signer.
            /* code-analyzer-suppress ApexCRUDViolation ApexFlsViolation */
            List<DocGen_Signature_Consent__mdt> rows = [
                SELECT Consent_Text__c
                FROM DocGen_Signature_Consent__mdt
                WHERE DeveloperName = :ORG_DEFAULT_RECORD
                LIMIT 1
            ]; // NOPMD ApexCRUDViolation - custom metadata config read
            orgDefaultCache = rows.isEmpty() ? null : rows[0].Consent_Text__c;
        }
        return orgDefaultCache;
    }

    /** The template's own text, or null (no template, or none set). */
    public static String templateText(Id templateId) {
        if (templateId == null) {
            return null;
        }
        // Advisory: a field added in an upgrade must never break signing for users
        // who get Portwood access through their own permission sets (#534).
        DocGenFlsGuard.advisoryAssertAccessible(
            DocGen_Template__c.sObjectType,
            new Set<String>{ 'Signer_Consent_Text__c' }
        );
        /* code-analyzer-suppress ApexFlsViolation, DatabaseOperationsMustUseWithSharing */
        List<DocGen_Template__c> rows = [
            SELECT Signer_Consent_Text__c
            FROM DocGen_Template__c
            WHERE Id = :templateId
            WITH SYSTEM_MODE
            LIMIT 1
        ]; // NOPMD ApexCRUDViolation - token-gated signer-facing config read
        return rows.isEmpty() ? null : rows[0].Signer_Consent_Text__c;
    }

    /**
     * Puts the resolved text on an audit record about to be inserted. Skipped only
     * for a non-guest signer whose own permission sets don't grant the field (the
     * packaged ones do), so a field added in an upgrade never blocks a signature.
     */
    public static void stamp(DocGen_Signature_Audit__c audit, String text) {
        if (audit == null || String.isBlank(text)) {
            return;
        }
        Boolean canWrite =
            UserInfo.getUserType() == 'Guest' ||
            Test.isRunningTest() ||
            DocGen_Signature_Audit__c.Consent_Text__c.getDescribe().isCreateable();
        if (!canWrite) {
            return;
        }
        audit.Consent_Text__c = text.left(MAX_LENGTH);
        // Guest signers write through the token-bound SYSTEM_MODE insert; see
        // DocGenSignatureGuestSecurity.assertAuditCreateable.
        DocGenFlsGuard.guestAssertCreateable(audit, new Set<String>{ 'Consent_Text__c' });
    }

    /** Validates admin-entered text: blank is allowed (falls back), otherwise capped. */
    public static String normalize(String text) {
        if (String.isBlank(text)) {
            return null;
        }
        String trimmed = text.trim();
        if (trimmed.length() > MAX_LENGTH) {
            throw new DocGenException(
                'The consent text is ' + trimmed.length() + ' characters. The limit is ' + MAX_LENGTH + '.'
            );
        }
        return trimmed;
    }

    /**
     * Saves the org default by deploying the Org_Default custom metadata record.
     * Custom metadata can't be written with DML, so this is an asynchronous
     * Metadata API deploy: the new text applies a few seconds later. Returns the
     * deploy job Id (null in tests, where Metadata deploys can't run).
     */
    public static Id saveOrgDefault(String text) {
        String value = normalize(text);
        Schema.DescribeSObjectResult dsr = DocGen_Signature_Consent__mdt.sObjectType.getDescribe();
        Metadata.CustomMetadata cmd = new Metadata.CustomMetadata();
        cmd.fullName = dsr.getName() + '.' + ORG_DEFAULT_RECORD; // namespaced type + record name
        cmd.label = 'Org Default';
        Metadata.CustomMetadataValue v = new Metadata.CustomMetadataValue();
        v.field = DocGen_Signature_Consent__mdt.Consent_Text__c.getDescribe().getName(); // namespaced
        v.value = value;
        cmd.values.add(v);

        Metadata.DeployContainer container = new Metadata.DeployContainer();
        container.addMetadata(cmd);
        if (Test.isRunningTest()) {
            testOrgDefault = value == null ? '' : value;
            return null;
        }
        return Metadata.Operations.enqueueDeployment(container, new DeployCallback());
    }

    public class DeployCallback implements Metadata.DeployCallback {
        public void handleResult(Metadata.DeployResult result, Metadata.DeployCallbackContext context) {
            // Fire-and-forget: the settings screen re-reads the record after the
            // deploy window. A failure leaves the previous text in place.
            if (result != null && result.status != Metadata.DeployStatus.Succeeded) {
                System.debug(LoggingLevel.ERROR, 'Portwood: consent text deploy failed: ' + result.errorMessage);
            }
        }
    }
}
