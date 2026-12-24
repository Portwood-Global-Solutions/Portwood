/**
 * Backend of the public document verifier (DocGenVerify page on the Site, and the
 * docGenAuthenticator LWC). Anyone holding a signed PDF can check it and see who signed it.
 *
 * With sharing: input checks and the result mapping follow the caller. Only the three reads
 * in AuditStore below run without sharing (see the comment there).
 */
public with sharing class DocGenAuthenticatorController {
    // SHA-256 hex digest = 64 lowercase/uppercase hex characters.
    // Both capabilities in this class are 64-hex: the document hash (verifyDocument)
    // and the request verification token (verifyByRequestId).
    private static final Pattern SHA256_HEX = Pattern.compile('^[a-fA-F0-9]{64}$');

    /**
     * Verifies a document by its SHA-256 hash.
     */
    @AuraEnabled
    @RemoteAction
    public static List<VerificationResult> verifyDocument(String fileHash) {
        List<VerificationResult> results = new List<VerificationResult>();

        // Strict input validation: must be a 64-char hex string (SHA-256 digest).
        // Reject early with empty list if the input is malformed — never reach SOQL.
        if (String.isBlank(fileHash) || fileHash.length() != 64 || !SHA256_HEX.matcher(fileHash).matches()) {
            return results;
        }

        // Public document verifier — the capability is holding the SHA-256 hash
        // of the signed PDF. Describe check below is the explicit CRUD/FLS
        // enforcement signal documented in DocGenSignatureGuestSecurity.
        DocGenSignatureGuestSecurity.assertAuditReadable();
        // Field allowlist: Signature_Request__c, Signed_Date__c, IP_Address__c,
        // Signer_Name__c, Signer_Email__c, Consent_Captured__c, PIN_Verified_At__c,
        // Document_Hash_SHA256__c, Signer__r.Role_Name__c — only verification-
        // contract fields are returned.
        DocGenFlsGuard.guestAssertAccessible(
            DocGen_Signature_Audit__c.sObjectType,
            new Set<String>{
                'Signed_Date__c',
                'IP_Address__c',
                'Signer_Name__c',
                'Signer_Email__c',
                'Consent_Captured__c',
                'PIN_Verified_At__c',
                'Document_Hash_SHA256__c',
                'Signature_Request__c',
                'Signer__c'
            }
        );

        // For chained guided signing, earlier signer audits retain the hash of
        // the document as it existed when they signed. First find the request
        // that owns the uploaded hash, then return every signer audit for that
        // request without mutating historical hashes.
        AuditStore store = new AuditStore();
        Set<Id> requestIds = new Set<Id>();
        for (DocGen_Signature_Audit__c audit : store.auditsForHash(fileHash)) {
            if (audit.Signature_Request__c != null) {
                requestIds.add(audit.Signature_Request__c);
            }
        }
        if (requestIds.isEmpty()) {
            return results;
        }

        for (DocGen_Signature_Audit__c audit : store.signerAuditsForRequests(requestIds)) {
            VerificationResult res = new VerificationResult();
            res.isValid = true;
            res.signerName = audit.Signer_Name__c;
            res.signerEmail = audit.Signer_Email__c;
            res.roleName = audit.Signer__r != null ? audit.Signer__r.Role_Name__c : null;
            res.signedDate = audit.Signed_Date__c;
            res.ipAddress = audit.IP_Address__c;
            res.documentHash = audit.Document_Hash_SHA256__c;
            res.consentCaptured = audit.Consent_Captured__c;
            res.pinVerifiedAt = audit.PIN_Verified_At__c;
            res.message = 'Authentic Document Verified';
            results.add(res);
        }
        return results;
    }

    /**
     * Looks up all audit records for a signature request via the request's
     * unguessable Secure_Token__c (the verify link printed on the certificate
     * carries ?token=...). The token IS the capability — possession of the
     * signed document (which displays the link) is what authorizes viewing the
     * audit roster. The previous version keyed on the raw record Id, which is
     * enumerable, allowing anonymous PII harvest; that IDOR is closed here.
     * The method name is retained for managed-package/binary compatibility.
     */
    @AuraEnabled
    @RemoteAction
    public static List<VerificationResult> verifyByRequestId(String requestToken) {
        List<VerificationResult> results = new List<VerificationResult>();

        // SECURITY (hotfix): the capability is now the request's unguessable
        // 64-hex Secure_Token__c, NOT the raw Signature_Request__c Id. Salesforce
        // record Ids are enumerable (fixed key-prefix, appear in URLs, partially
        // sequential), so the previous Id-keyed lookup let any anonymous guest
        // harvest every signer's name/email/IP for a guessed request. The verify
        // link printed on the certificate now carries this token (?token=...).
        // Legacy ?id= links (15/18-char Ids) fail this 64-hex check and return
        // empty — those documents are still verifiable by upload (verifyDocument).
        if (
            String.isBlank(requestToken) ||
            requestToken.length() != 64 ||
            !SHA256_HEX.matcher(requestToken).matches()
        ) {
            return results;
        }

        // Public verifier — capability is holding the request Secure_Token__c.
        // Describe check below is the explicit CRUD/FLS enforcement signal
        // documented in DocGenSignatureGuestSecurity.
        DocGenSignatureGuestSecurity.assertAuditReadable();
        // Field allowlist matches the documented verification contract.
        DocGenFlsGuard.guestAssertAccessible(
            DocGen_Signature_Audit__c.sObjectType,
            new Set<String>{
                'Signed_Date__c',
                'IP_Address__c',
                'Signer_Name__c',
                'Signer_Email__c',
                'Consent_Captured__c',
                'PIN_Verified_At__c',
                'Document_Hash_SHA256__c',
                'Signer__c'
            }
        );

        for (DocGen_Signature_Audit__c audit : new AuditStore().signerAuditsForToken(requestToken)) {
            VerificationResult res = new VerificationResult();
            res.isValid = true;
            res.signerName = audit.Signer_Name__c;
            res.signerEmail = audit.Signer_Email__c;
            res.roleName = audit.Signer__r.Role_Name__c;
            res.signedDate = audit.Signed_Date__c;
            res.ipAddress = audit.IP_Address__c;
            res.documentHash = audit.Document_Hash_SHA256__c;
            res.consentCaptured = audit.Consent_Captured__c;
            res.pinVerifiedAt = audit.PIN_Verified_At__c;
            res.message = 'Signature verified';
            results.add(res);
        }
        return results;
    }

    // Security review (Checkmarx tasks 406, 407, 408, 409): without sharing and system mode on
    // purpose, narrowed to these three read-only queries. The verifier's main caller is the Site
    // guest (DocGenVerify page, from the link on the signature certificate). Audit rows are
    // controlled by their parent DocGen_Signature_Request__c, whose external sharing is Private,
    // and nothing is shared to the guest: with sharing or USER_MODE every read returns no rows,
    // and every authentic document would be reported as not found. The capability is the input:
    // the signed PDF's SHA-256 hash, or the request's unguessable 64-hex Secure_Token__c, both
    // checked as 64 hex before any query runs. The reads are exact-match, return only the fixed
    // verification fields, skip SYSTEM rows, and change nothing.
    private without sharing class AuditStore {
        /** Audits whose document hash matches; only the owning request Id is read. */
        public List<DocGen_Signature_Audit__c> auditsForHash(String fileHash) {
            /* code-analyzer-suppress ApexFlsViolation, DatabaseOperationsMustUseWithSharing */
            return [
                SELECT Signature_Request__c
                FROM DocGen_Signature_Audit__c
                WHERE Document_Hash_SHA256__c = :fileHash AND Signer_Name__c != 'SYSTEM'
                WITH SYSTEM_MODE
            ];
        }

        /** Every signer audit of the requests found by the hash, oldest first. */
        public List<DocGen_Signature_Audit__c> signerAuditsForRequests(Set<Id> requestIds) {
            /* code-analyzer-suppress ApexFlsViolation, DatabaseOperationsMustUseWithSharing */
            return [
                SELECT
                    Id,
                    Signature_Request__c,
                    Signed_Date__c,
                    IP_Address__c,
                    Signer_Name__c,
                    Signer_Email__c,
                    Consent_Captured__c,
                    PIN_Verified_At__c,
                    Document_Hash_SHA256__c,
                    Signer__r.Role_Name__c
                FROM DocGen_Signature_Audit__c
                WHERE Signature_Request__c IN :requestIds AND Signer_Name__c != 'SYSTEM'
                WITH SYSTEM_MODE
                ORDER BY Signed_Date__c ASC
            ];
        }

        /** Every signer audit of the request holding this secure token, oldest first. */
        public List<DocGen_Signature_Audit__c> signerAuditsForToken(String requestToken) {
            /* code-analyzer-suppress ApexFlsViolation, DatabaseOperationsMustUseWithSharing */
            return [
                SELECT
                    Id,
                    Signed_Date__c,
                    IP_Address__c,
                    Signer_Name__c,
                    Signer_Email__c,
                    Consent_Captured__c,
                    PIN_Verified_At__c,
                    Document_Hash_SHA256__c,
                    Signer__r.Role_Name__c
                FROM DocGen_Signature_Audit__c
                WHERE Signature_Request__r.Secure_Token__c = :requestToken AND Signer_Name__c != 'SYSTEM'
                WITH SYSTEM_MODE
                ORDER BY Signed_Date__c ASC
            ];
        }
    }

    public class VerificationResult {
        @AuraEnabled
        public Boolean isValid { get; set; }
        @AuraEnabled
        public String message { get; set; }
        @AuraEnabled
        public String signerName { get; set; }
        @AuraEnabled
        public String signerEmail { get; set; }
        @AuraEnabled
        public String roleName { get; set; }
        @AuraEnabled
        public Datetime signedDate { get; set; }
        @AuraEnabled
        public String ipAddress { get; set; }
        @AuraEnabled
        public String documentHash { get; set; }
        @AuraEnabled
        public Boolean consentCaptured { get; set; }
        @AuraEnabled
        public Datetime pinVerifiedAt { get; set; }
    }
}
