/**
 * Keeps signed documents tamper-evident: blocks audit deletes and protected
 * audit field changes, locks sent and signed requests, and blocks editing,
 * versioning or deleting the protected original and signed PDF files.
 *
 * The class runs with sharing. Only the two operations that must see records
 * the running user may not share are in the inner Elevated class.
 */
public with sharing class DocGenSignatureImmutability {
    private static final String AUDIT_DELETE_LOCK_MESSAGE = 'Signature audit records cannot be deleted after creation.';
    private static final String AUDIT_HASH_LOCK_MESSAGE = 'Document Hash (SHA-256) cannot be changed after it is filled.';
    private static final String AUDIT_IP_LOCK_MESSAGE = 'IP Address cannot be changed after it is recorded.';
    private static final String AUDIT_CONSENT_LOCK_MESSAGE = 'Consent Text cannot be changed after it is recorded.';
    private static final String FILE_LOCK_MESSAGE = 'Signed document files are immutable after creation. Create a new signature request instead of editing, versioning, or deleting this file.';
    private static final String SNAPSHOT_LOCK_MESSAGE = 'Snapshot Hash cannot be changed after the signature request is finalized.';
    private static final String FROZEN_DOC_LOCK_MESSAGE = 'Frozen Document CV Id cannot be changed after the signature request is finalized.';
    private static final String SIGNED_STATUS_LOCK_MESSAGE = 'Signature request status cannot be changed after it is Signed.';
    private static Boolean internalHashFinalization = false;

    public static List<Database.SaveResult> updateFinalAuditHashes(List<DocGen_Signature_Audit__c> audits) {
        internalHashFinalization = true;
        try {
            return new Elevated().updateAudits(audits);
        } finally {
            internalHashFinalization = false;
        }
    }

    public static void blockAuditUpdates(
        List<DocGen_Signature_Audit__c> newRecords,
        Map<Id, DocGen_Signature_Audit__c> oldMap
    ) {
        for (DocGen_Signature_Audit__c audit : newRecords) {
            DocGen_Signature_Audit__c oldAudit = oldMap.get(audit.Id);
            if (internalHashFinalization && isInitialHashFinalization(audit, oldAudit)) {
                continue;
            }
            if (documentHashChanged(audit, oldAudit)) {
                audit.addError(AUDIT_HASH_LOCK_MESSAGE);
            }
            if (ipAddressChanged(audit, oldAudit)) {
                audit.addError(AUDIT_IP_LOCK_MESSAGE);
            }
            if (consentTextChanged(audit, oldAudit)) {
                audit.addError(AUDIT_CONSENT_LOCK_MESSAGE);
            }
        }
    }

    public static void blockAuditDeletes(List<DocGen_Signature_Audit__c> oldRecords) {
        for (DocGen_Signature_Audit__c audit : oldRecords) {
            audit.addError(AUDIT_DELETE_LOCK_MESSAGE);
        }
    }

    public static void blockFinalizedRequestSnapshotChanges(
        List<DocGen_Signature_Request__c> newRecords,
        Map<Id, DocGen_Signature_Request__c> oldMap
    ) {
        for (DocGen_Signature_Request__c req : newRecords) {
            DocGen_Signature_Request__c oldReq = oldMap.get(req.Id);
            if (oldReq == null) {
                continue;
            }
            if (
                String.isNotBlank(oldReq.Original_Document_CV_Id__c) &&
                oldReq.Status__c != 'Draft' &&
                (req.Original_Document_CV_Id__c != oldReq.Original_Document_CV_Id__c ||
                req.Original_Content_Document_Id__c != oldReq.Original_Content_Document_Id__c ||
                req.Preparation_Config_CV_Id__c != oldReq.Preparation_Config_CV_Id__c ||
                req.Related_Record_Id__c != oldReq.Related_Record_Id__c ||
                req.Snapshot_Hash__c != oldReq.Snapshot_Hash__c ||
                req.PDF_Internal_Preview__c != oldReq.PDF_Internal_Preview__c ||
                req.Signing_Order__c != oldReq.Signing_Order__c ||
                req.Status__c == 'Draft')
            ) {
                req.addError(
                    'A sent PDF request cannot change its original document or prepared fields. Create a new request.'
                );
            }
            Boolean finalized = isFinalized(req) || isFinalized(oldReq);
            if (req.Snapshot_Hash__c != oldReq.Snapshot_Hash__c && finalized) {
                req.addError(SNAPSHOT_LOCK_MESSAGE);
            }
            // The update that finalizes a request also clears its frozen-snapshot reference:
            // completion deletes the snapshot once the signed PDF exists (#156). Only that
            // transition may clear it, which grants nothing new (clearing before finalization
            // was always allowed); nothing may ever point it at a different file, and a
            // finalized request keeps whatever it holds.
            Boolean clearedByFinalizingUpdate = req.Frozen_Document_CV_Id__c == null && !isFinalized(oldReq);
            if (
                req.Frozen_Document_CV_Id__c != oldReq.Frozen_Document_CV_Id__c &&
                finalized &&
                !clearedByFinalizingUpdate
            ) {
                req.addError(FROZEN_DOC_LOCK_MESSAGE);
            }
        }
    }

    public static void blockSignedRequestStatusChanges(
        List<DocGen_Signature_Request__c> newRecords,
        Map<Id, DocGen_Signature_Request__c> oldMap
    ) {
        for (DocGen_Signature_Request__c req : newRecords) {
            DocGen_Signature_Request__c oldReq = oldMap.get(req.Id);
            if (oldReq == null || oldReq.Status__c != 'Signed' || req.Status__c == oldReq.Status__c) {
                continue;
            }
            req.addError(SIGNED_STATUS_LOCK_MESSAGE);
        }
    }

    public static void blockProtectedContentDocumentChanges(List<ContentDocument> documents) {
        Set<Id> docIds = new Set<Id>();
        for (ContentDocument doc : documents) {
            if (doc.Id != null) {
                docIds.add(doc.Id);
            }
        }
        Set<Id> protectedDocIds = getProtectedContentDocumentIds(docIds);
        for (ContentDocument doc : documents) {
            if (protectedDocIds.contains(doc.Id)) {
                doc.addError(FILE_LOCK_MESSAGE);
            }
        }
    }

    public static void blockProtectedContentVersionChanges(List<ContentVersion> versions) {
        Set<Id> docIds = new Set<Id>();
        for (ContentVersion version : versions) {
            if (version.ContentDocumentId != null) {
                docIds.add(version.ContentDocumentId);
            }
        }
        Set<Id> protectedDocIds = getProtectedContentDocumentIds(docIds);
        for (ContentVersion version : versions) {
            if (protectedDocIds.contains(version.ContentDocumentId)) {
                version.addError(FILE_LOCK_MESSAGE);
            }
        }
    }

    public static void blockProtectedContentDocumentLinkDeletes(List<ContentDocumentLink> links) {
        Set<Id> docIds = new Set<Id>();
        for (ContentDocumentLink link : links) {
            if (link.ContentDocumentId != null) {
                docIds.add(link.ContentDocumentId);
            }
        }
        Set<Id> protectedDocIds = getProtectedContentDocumentIds(docIds);
        for (ContentDocumentLink link : links) {
            if (protectedDocIds.contains(link.ContentDocumentId)) {
                link.addError(FILE_LOCK_MESSAGE);
            }
        }
    }

    private static Boolean isInitialHashFinalization(
        DocGen_Signature_Audit__c audit,
        DocGen_Signature_Audit__c oldAudit
    ) {
        if (oldAudit == null) {
            return false;
        }
        String oldHash = oldAudit.Document_Hash_SHA256__c;
        String newHash = audit.Document_Hash_SHA256__c;
        if (String.isNotBlank(oldHash) || !isSha256Hex(newHash)) {
            return false;
        }
        return true;
    }

    private static Boolean documentHashChanged(DocGen_Signature_Audit__c audit, DocGen_Signature_Audit__c oldAudit) {
        if (oldAudit == null) {
            return true;
        }
        return audit.Document_Hash_SHA256__c != oldAudit.Document_Hash_SHA256__c;
    }

    private static Boolean ipAddressChanged(DocGen_Signature_Audit__c audit, DocGen_Signature_Audit__c oldAudit) {
        if (oldAudit == null) {
            return true;
        }
        return audit.IP_Address__c != oldAudit.IP_Address__c;
    }

    // #719 — the consent text the signer agreed to is fixed once recorded. equals()
    // because Apex's != on Strings ignores case, and a case change is still a change.
    private static Boolean consentTextChanged(DocGen_Signature_Audit__c audit, DocGen_Signature_Audit__c oldAudit) {
        if (oldAudit == null || String.isBlank(oldAudit.Consent_Text__c)) {
            return false;
        }
        return !oldAudit.Consent_Text__c.equals(audit.Consent_Text__c);
    }

    private static Boolean isFinalized(DocGen_Signature_Request__c req) {
        return req != null &&
            (req.Status__c == 'Signed' || String.isNotBlank(req.Protected_Signed_Content_Document_Id__c));
    }

    private static Boolean isSha256Hex(String value) {
        return String.isNotBlank(value) && Pattern.matches('(?i)^[0-9a-f]{64}$', value);
    }

    private static Set<Id> getProtectedContentDocumentIds(Set<Id> docIds) {
        Set<Id> protectedDocIds = new Set<Id>();
        if (docIds == null || docIds.isEmpty()) {
            return protectedDocIds;
        }
        Set<String> docIdStrings = new Set<String>();
        for (Id docId : docIds) {
            docIdStrings.add(String.valueOf(docId));
        }
        for (DocGen_Signature_Request__c req : new Elevated().findProtectingRequests(docIdStrings)) {
            if (String.isNotBlank(req.Protected_Signed_Content_Document_Id__c))
                protectedDocIds.add((Id) req.Protected_Signed_Content_Document_Id__c);
            if (String.isNotBlank(req.Original_Content_Document_Id__c))
                protectedDocIds.add((Id) req.Original_Content_Document_Id__c);
        }
        return protectedDocIds;
    }

    /**
     * The only code in this class that ignores record sharing.
     *
     * findProtectingRequests: the file triggers must find every signature
     * request that protects a file, including requests the running user cannot
     * see. Under sharing, a user who can reach a signed PDF but not its request
     * could edit, version or delete the signed document. Reads two Id fields and
     * returns them only to the trigger guard; nothing reaches the user.
     *
     * updateAudits: the signed-PDF job stamps the final SHA-256 onto audit
     * records created during guest signing, which the running user may not
     * share. Callers check Document_Hash_SHA256__c update access first
     * (DocGenSignatureService), and blockAuditUpdates allows only the first
     * fill of an empty hash with a valid SHA-256.
     */
    private without sharing class Elevated {
        private List<DocGen_Signature_Request__c> findProtectingRequests(Set<String> docIdStrings) {
            return [
                SELECT Protected_Signed_Content_Document_Id__c, Original_Content_Document_Id__c
                FROM DocGen_Signature_Request__c
                WHERE
                    Protected_Signed_Content_Document_Id__c IN :docIdStrings
                    OR (Original_Content_Document_Id__c IN :docIdStrings
                    AND Status__c != 'Draft')
                WITH SYSTEM_MODE
            ];
        }

        private List<Database.SaveResult> updateAudits(List<DocGen_Signature_Audit__c> audits) {
            return Database.update(audits, false, AccessLevel.SYSTEM_MODE);
        }
    }
}
