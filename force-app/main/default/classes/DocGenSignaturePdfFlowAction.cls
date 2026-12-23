/**
 * Flow-invocable action to send a Portwood TEMPLATE for signature.
 *
 * As of v3.18 this action is template-only. Portwood snapshots the record data at
 * send-time and, on completion, re-renders the document from that snapshot and
 * appends a signing-certificate page to the related record's Files. The legacy
 * "send a pre-generated ContentVersion" path was removed: a flat PDF has no
 * parseable {@Signature_*} tags, so it can't drive guided signing or stamp
 * signatures back into the document (the contentVersionId input is now ignored).
 *
 * PREREQUISITES:
 * 1. A Portwood Template with an active version (HTML or Word) — ideally carrying
 *    {@Signature_Role:Order:Type} placement tags for guided signing.
 * 2. An Org-Wide Email Address configured in Portwood > Signatures settings.
 * 3. A Salesforce Site configured for the signing page.
 *
 * QUICK START:
 * 1. Find the template (Get Records) and capture its Id.
 * 2. Build a collection of Portwood Signers (Name + Email + optional Role/Contact Id).
 * 3. Drag this action into your Flow, set Template Id + Related Record Id + Signers.
 * 4. The action returns signing URLs and a request Id for downstream automation.
 */
global with sharing class DocGenSignaturePdfFlowAction { // NOPMD AvoidGlobalModifier - required for @InvocableMethod visibility in subscriber orgs
    global class Request {
        @InvocableVariable(
            label='Template Id'
            description='Snapshot signing (recommended): the Portwood Template Id to send. Portwood snapshots the record data at send-time and, on completion, re-renders the document from that snapshot and appends a signing-certificate page to the related record\'s Files. Provide EITHER Template Id (with Related Record Id) OR Content Version Id.'
        )
        global Id templateId;

        @InvocableVariable(
            label='Content Version Id (DEPRECATED — ignored)'
            description='DEPRECATED and ignored as of v3.18. Sending a pre-generated PDF for signature is no longer supported — a flat PDF has no signature tags to place or stamp. Provide a Template Id instead; Portwood renders and tags the document at send time.'
        )
        global Id contentVersionId;

        @InvocableVariable(
            required=true
            label='Related Record Id'
            description='The record this signature request is for. In a record-triggered Flow, use {!$Record.Id}.'
        )
        global Id relatedRecordId;

        @InvocableVariable(
            label='Signers'
            description='A collection of Portwood Signers. Create an Apex-Defined variable of type DocGenSigner (Name + Email required; Role and Contact Id optional), add each to a collection with an Assignment element, and pass it here.'
        )
        global List<DocGenSigner> signerRecords;

        @InvocableVariable(
            label='Signing Order'
            description='Enter "Parallel" (default) to email all signers at once, or "Sequential" to send one at a time — each signer is emailed only after the previous one completes.'
        )
        global String signingOrder;

        @InvocableVariable(
            label='Document Title Format'
            description='Optional. Overrides the title shown on the signing page and signed-document records. Leave blank to use the source document title.'
        )
        global String documentTitleFormat;
    }

    global class Result {
        @InvocableVariable(
            label='Signature Request Id'
            description='The Id of the created Portwood Signature Request record. Use this to track status or link in downstream Flow elements.'
        )
        global Id signatureRequestId;

        @InvocableVariable(
            label='Signer URLs'
            description='A collection of unique signing URLs — one per signer, in the same order as the Signers input. Each URL is valid for 48 hours.'
        )
        global List<String> signerUrls;

        @InvocableVariable(label='Signer Names' description='The resolved signer names, in order.')
        global List<String> signerNames;

        @InvocableVariable(label='Signer Emails' description='The resolved signer emails, in order.')
        global List<String> signerEmails;

        @InvocableVariable(
            label='Signer Roles'
            description='The resolved role names per signer. Shows "Signer" for any role not specified.'
        )
        global List<String> signerRoles;

        @InvocableVariable(
            label='Success'
            description='TRUE if the signature request was created successfully. FALSE if there was an error — check Error Message.'
        )
        global Boolean success;

        @InvocableVariable(
            label='Error Message'
            description='Error details if Success is FALSE. Common: missing document, missing signer data, or permission issues.'
        )
        global String errorMessage;

        @InvocableVariable(
            label='Queued'
            description='TRUE when this request was too many for one transaction and is being created by a background job a moment later. Its Signature Request Id and Signer URLs are not returned to this Flow; Portwood emails the signers itself. FALSE when it was created immediately.'
        )
        global Boolean queued;
    }

    @InvocableMethod(
        label='Portwood: Send Existing Document for Signature (Deprecated — use "Portwood: Create Signature Request")'
        description='DEPRECATED: use "Portwood: Create Signature Request" instead. Kept for existing Flows; now routes through the same unified signing path, so signature placement tags ({@Signature_Role:Order:Type[:inline]}) are honored and the {#Signatures} loop still populates. Pass a Template Id, Related Record Id, and a Signers collection. Returns signing URLs.'
        category='Document Generation'
    )
    global static List<Result> send(List<Request> requests) {
        List<Result> results = new List<Result>();
        if (requests == null)
            return results;
        // Same transaction budget as "Portwood: Create Signature Request": requests
        // that fit are created now, the rest by DocGenSignatureFlowQueueable.
        List<DocGenSignatureFlowAction.Request> queuedRequests = new List<DocGenSignatureFlowAction.Request>();
        Map<String, Id> templateIdsByApiName = new Map<String, Id>();
        Set<Id> existingTemplateIds = new Set<Id>();
        for (Request req : requests) {
            if (
                !results.isEmpty() &&
                (!queuedRequests.isEmpty() || !DocGenSignatureFlowAction.hasRoomForAnotherRequest())
            ) {
                DocGenSignatureFlowAction.Request converted = toUnifiedRequest(req);
                DocGenSignatureFlowAction.Result queuedResult = DocGenSignatureFlowAction.prepareQueued(
                    converted,
                    templateIdsByApiName,
                    existingTemplateIds
                );
                if (queuedResult.queued == true) {
                    queuedRequests.add(converted);
                }
                results.add(fromUnifiedResult(queuedResult));
                continue;
            }
            results.add(processMeasured(req));
        }
        if (!queuedRequests.isEmpty()) {
            System.enqueueJob(new DocGenSignatureFlowQueueable(queuedRequests));
        }
        return results;
    }

    /** Validates a queued request with this action's rules, then converts it. */
    private static DocGenSignatureFlowAction.Request toUnifiedRequest(Request req) {
        validateInputs(req);
        DocGenSignatureFlowAction.Request u = new DocGenSignatureFlowAction.Request();
        u.templateId = req.templateId;
        u.relatedRecordId = req.relatedRecordId;
        u.signerRecords = req.signerRecords;
        u.signingOrder = req.signingOrder;
        u.documentTitleFormat = req.documentTitleFormat;
        return u;
    }

    private static Result fromUnifiedResult(DocGenSignatureFlowAction.Result u) {
        Result r = new Result();
        r.signatureRequestId = u.signatureRequestId;
        r.signerUrls = u.signerUrls;
        r.signerNames = u.signerNames;
        r.signerEmails = u.signerEmails;
        r.signerRoles = u.signerRoles;
        r.success = u.success;
        r.errorMessage = u.errorMessage;
        r.queued = u.queued;
        return r;
    }

    /** Input validation. Throws, which deliberately stops the Flow on bad input. */
    private static List<Map<String, Object>> validateInputs(Request req) {
        if (req == null) {
            throw new DocGenException('Request is null');
        }
        if (req.templateId == null) {
            // Pre-generated PDF (Content Version) signing was removed (v3.18): a flat PDF
            // has no parseable signature tags, so it can't drive guided signing or
            // stamp-back. E-signature always starts from a template now.
            throw new DocGenException(
                'Template Id is required. Sending a pre-generated document (Content Version) for signature is no ' +
                'longer supported — provide a Template Id and Portwood will render and tag the document for signing.'
            );
        }
        if (req.relatedRecordId == null) {
            throw new DocGenException('Related Record Id is required — pass the record this signature is for.');
        }

        // Build signer inputs from the standalone DocGenSigner collection — the only
        // signer type Flow can expose as an Apex-Defined variable (inner classes never appear).
        List<Map<String, Object>> signerInputs = buildSignerInputs(req);
        if (signerInputs.isEmpty()) {
            throw new DocGenException('At least one signer is required. Pass a Signers collection.');
        }
        return signerInputs;
    }

    /** Runs processOne and records its cost in the shared room check. */
    private static Result processMeasured(Request req) {
        List<Integer> before = DocGenSignatureFlowAction.usageSnapshot();
        try {
            return processOne(req);
        } finally {
            DocGenSignatureFlowAction.recordRequestCost(before);
        }
    }

    private static Result processOne(Request req) {
        Result r = new Result();
        r.success = false;
        r.queued = false;
        r.signerUrls = new List<String>();
        r.signerNames = new List<String>();
        r.signerEmails = new List<String>();
        r.signerRoles = new List<String>();

        // Validation throws (preserves existing Flow behavior where bad input stops the Flow)
        List<Map<String, Object>> signerInputs = validateInputs(req);

        // Runtime errors (DML failures, deleted CV) are caught and returned in Result
        try {
            String signingOrder = String.isNotBlank(req.signingOrder) ? req.signingOrder : 'Parallel';
            if (signingOrder != 'Parallel' && signingOrder != 'Sequential' && signingOrder != 'Single') {
                signingOrder = 'Parallel';
            }

            String signersJson = JSON.serialize(signerInputs);
            // DEPRECATED action — routed through the single canonical entry point so its
            // behavior is identical to "Portwood: Create Signature Request": placement tags
            // ({@Signature_Role:Order:Type[:inline]}) are positioned/inline-composited, and
            // a {#Signatures}-loop template is dispatched to the snapshot render strategy
            // internally. Previously this called createTemplateSnapshotRequest directly,
            // which silently dropped {@Signature_*} tags (and :inline). See #NNN.
            List<DocGenSignatureSenderController.SignerResult> signerResults = DocGenSignatureSenderController.createGuidedPdfSignatureRequest(
                req.templateId,
                req.relatedRecordId,
                signersJson,
                signingOrder,
                req.documentTitleFormat
            );

            // Resolve the created request Id from the first signer (works for both paths).
            if (!signerResults.isEmpty() && signerResults[0].signerId != null) {
                // v2.0.1 — per-field FLS enforcement on SOQL reads. SYSTEM_MODE sidesteps
                // the package-build @TestSetup FLS-propagation issue (see DocGenFlsGuard.cls).
                DocGenFlsGuard.assertAccessible(
                    DocGen_Signer__c.sObjectType,
                    new Set<String>{ 'Signature_Request__c' }
                );
                /* code-analyzer-suppress ApexFlsViolation */
                List<DocGen_Signer__c> createdSigners = [
                    SELECT Signature_Request__c
                    FROM DocGen_Signer__c
                    WHERE Id = :signerResults[0].signerId
                    WITH SYSTEM_MODE
                    LIMIT 1
                ]; // NOPMD ApexCRUDViolation - package-internal
                if (!createdSigners.isEmpty()) {
                    r.signatureRequestId = createdSigners[0].Signature_Request__c;
                }
            }

            // Populate result
            for (DocGenSignatureSenderController.SignerResult sr : signerResults) {
                r.signerUrls.add(sr.signerUrl);
                r.signerNames.add(sr.signerName);
                r.signerEmails.add(sr.signerEmail);
                r.signerRoles.add(sr.roleName);
            }

            r.success = true;
        } catch (Exception e) {
            r.errorMessage = e.getMessage();
            r.success = false;
        }

        return r;
    }

    /**
     * Builds signer input maps from the standalone DocGenSigner collection.
     */
    private static List<Map<String, Object>> buildSignerInputs(Request req) {
        List<Map<String, Object>> inputs = new List<Map<String, Object>>();
        if (req.signerRecords == null || req.signerRecords.isEmpty()) {
            return inputs;
        }
        for (DocGenSigner s : req.signerRecords) {
            if (String.isBlank(s.name)) {
                throw new DocGenException('Each signer must have a Name.');
            }
            if (String.isBlank(s.email)) {
                throw new DocGenException(
                    'Each signer must have an Email. Signer "' + s.name + '" is missing an email.'
                );
            }
            inputs.add(
                new Map<String, Object>{
                    'signerName' => s.name,
                    'signerEmail' => s.email,
                    'roleName' => String.isNotBlank(s.role) ? s.role : 'Signer',
                    'contactId' => s.contactId
                }
            );
        }
        return inputs;
    }
}
