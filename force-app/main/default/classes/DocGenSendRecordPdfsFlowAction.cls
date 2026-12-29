/**
 * #778 — Flow action that sends one or more PDFs attached to a record for signature.
 *
 * Flow passes the record, its files in order (1 to 10), the signers and, optionally, where
 * each signing field goes. Portwood creates a prepared-PDF signature request, signed in
 * order, and returns the signing links (and emails the first signer unless told not to).
 *
 * Apex cannot read a PDF's pages, so the signing document is built the first time the first
 * signer opens the link: their browser combines the pinned file versions (one file is used
 * as it is), the server checks the result and the field positions, and signing then runs
 * exactly as for a PDF prepared on the record page. See DocGenFlowPdfAssembly.
 *
 * Added as a new action: the released "Create Signature Request" action is unchanged.
 */
global with sharing class DocGenSendRecordPdfsFlowAction { // NOPMD AvoidGlobalModifier - required for @InvocableMethod visibility in subscriber orgs
    @TestVisible
    private static final Integer MAX_SIGNERS = 10;
    @TestVisible
    private static final Integer MAX_FIELDS = 100;
    private static final Decimal MAX_COORDINATE = 20000;

    global class Request {
        @InvocableVariable(
            required=true
            label='Related Record Id'
            description='The record the PDFs are attached to. In a record-triggered Flow, use {!$Record.Id}. The signed PDF is attached to this record when everyone has signed.'
        )
        global Id relatedRecordId;

        @InvocableVariable(
            required=true
            label='Files'
            description='A Text collection of 1 to 10 Salesforce File IDs attached to the record, in document order. Use ContentDocument IDs (069...) for the latest version or ContentVersion IDs (068...) for an exact version. PDFs only, 2 MB in total, 50 pages in total.'
        )
        global List<String> fileIds;

        @InvocableVariable(
            label='Document Title'
            description='Optional. The title signers and the certificate show. Defaults to the first file\'s title (and "and N others" for several files).'
        )
        global String documentTitle;

        @InvocableVariable(
            required=true
            label='Signers'
            description='A collection of Portwood Signers (DocGenSigner: Name and Email required; Role and Contact Id optional), in signing order. Up to 10. Signers sign one at a time.'
        )
        global List<DocGenSigner> signerRecords;

        @InvocableVariable(
            label='Signing Fields'
            description='Optional collection of Portwood Signature Fields (DocGenSignatureField): signer number, field type, page and position in points from the bottom-left corner. A signer with no Signature field gets one at the bottom of the last page.'
        )
        global List<DocGenSignatureField> fieldRecords;

        @InvocableVariable(
            label='Send Branded Emails'
            description='Leave blank or TRUE (default) to email the first signer a branded invitation (requires an Org-Wide Email Address in Portwood settings). Set to FALSE if your Flow sends its own email using the Signer URLs output.'
        )
        global Boolean sendEmails;

        @InvocableVariable(
            label='Custom Email Message'
            description='Optional. Replaces the default body message of the invitation email for this send only.'
        )
        global String emailMessage;

        @InvocableVariable(
            label='Custom Email Subject'
            description='Optional. Replaces the subject line of the invitation email for this send only.'
        )
        global String emailSubject;

        @InvocableVariable(
            label='Require Email Verification'
            description='Optional. TRUE forces the one-time email code before signing; FALSE skips it. Leave blank to use the org default.'
        )
        global Boolean requireEmailVerification;

        @InvocableVariable(
            label='Pre-fill Signer Email'
            description='Optional. TRUE sends the verification code to the known signer email without asking the signer to type it. Leave blank to use the org default.'
        )
        global Boolean prefillSignerEmail;

        @InvocableVariable(
            label='Link Expiration (Days)'
            description='Optional. Signing links expire this many days after sending (1-365). Leave blank to use the org default from Portwood Settings.'
        )
        global Integer expirationDays;

        @InvocableVariable(
            label='Allow Drawing Tools'
            description='Optional. TRUE lets signers mark up the document (pen, box, circle, arrow, line, text, highlight, stamps) before signing or declining. Leave blank or FALSE for no drawing tools on this request (they still show when Allow Signer Drawing Tools is on in Signature Settings, or the template of the request turns them on).'
        )
        global Boolean allowDrawingTools;
    }

    global class Result {
        @InvocableVariable(label='Signature Request Id' description='The Id of the created Portwood Signature Request.')
        global Id signatureRequestId;

        @InvocableVariable(
            label='Signer URLs'
            description='One signing URL per signer, in the same order as the Signers input. Signers sign in order: a later link opens once everyone before them has signed.'
        )
        global List<String> signerUrls;

        @InvocableVariable(label='Signer Names' description='The signer names, in order.')
        global List<String> signerNames;

        @InvocableVariable(label='Signer Emails' description='The signer emails, in order.')
        global List<String> signerEmails;

        @InvocableVariable(
            label='Email Status'
            description='The invitation email result. Blank when Send Branded Emails is FALSE.'
        )
        global String emailStatus;

        @InvocableVariable(
            label='Success'
            description='TRUE if the request was created. FALSE if something went wrong: see Error Message.'
        )
        global Boolean success;

        @InvocableVariable(
            label='Error Message'
            description='Why the request could not be created, when Success is FALSE.'
        )
        global String errorMessage;
    }

    @InvocableMethod(
        label='Portwood: Send Record PDFs for Signature'
        description='Sends 1 to 10 PDFs attached to a record for signature as one document, signed in order. Pass the files, a collection of Signers and, optionally, Signing Fields. Returns signing URLs.'
        category='Document Generation'
    )
    global static List<Result> send(List<Request> requests) {
        List<Result> results = new List<Result>();
        if (requests == null)
            return results;
        for (Request req : requests) {
            results.add(processOne(req));
        }
        return results;
    }

    private static Result processOne(Request req) {
        Result r = new Result();
        r.success = false;
        r.signerUrls = new List<String>();
        r.signerNames = new List<String>();
        r.signerEmails = new List<String>();

        // Missing required inputs stop the Flow, as in "Create Signature Request".
        if (req == null)
            throw new DocGenException('Request is null');
        if (req.relatedRecordId == null)
            throw new DocGenException('Related Record Id is required — pass the record the PDFs are attached to.');
        if (req.fileIds == null || req.fileIds.isEmpty())
            throw new DocGenException('Files is required — pass 1 to 10 Salesforce File IDs attached to the record.');
        if (req.signerRecords == null || req.signerRecords.isEmpty())
            throw new DocGenException('At least one signer is required. Pass a Signers collection.');

        // Everything else is returned to the Flow as Success = FALSE.
        Savepoint sp = Database.setSavepoint();
        try {
            String siteUrl = DocGenSignatureSenderController.getSiteBaseUrl();
            if (String.isBlank(siteUrl) || siteUrl.contains('<'))
                throw new DocGenException(
                    'Configure a public signing site in Portwood Signature Settings before sending from Flow.'
                );
            List<ContentVersion> files = DocGenSignaturePreparationController.assertSenderRecordPdfs(
                req.relatedRecordId,
                versionIds(req.fileIds)
            );
            Long total = 0;
            for (ContentVersion file : files)
                total += file.ContentSize;
            if (total > DocGenSignaturePreparationController.MAX_PDF_BYTES)
                throw new DocGenException('These files total more than 2 MB. Choose fewer or smaller PDFs.');
            List<Map<String, Object>> signerInputs = signerInputs(req.signerRecords);
            List<DocGen_Signature_Placement__c> fields = fieldRows(req.fieldRecords, signerInputs.size(), files.size());
            String title = documentTitle(req.documentTitle, files);

            DocGen_Signature_Request__c request = new DocGen_Signature_Request__c(
                Related_Record_Id__c = String.valueOf(req.relatedRecordId),
                Status__c = 'Draft',
                Document_Title_Format__c = title,
                PDF_Revision__c = 0,
                Source_Files_Manifest__c = JSON.serialize(manifest(files))
            );
            DocGenFlsGuard.assertCreateable(
                request,
                new Set<String>{
                    'Related_Record_Id__c',
                    'Status__c',
                    'Document_Title_Format__c',
                    'PDF_Revision__c',
                    'Source_Files_Manifest__c'
                }
            );
            Database.insert(request, AccessLevel.SYSTEM_MODE);

            List<DocGenSignatureSenderController.SignerResult> signers = DocGenSignatureSenderController.createPreparedPdfSigners(
                request.Id,
                title,
                signerInputs,
                req.requireEmailVerification,
                req.prefillSignerEmail
            );
            Integer sequence = 0;
            for (DocGen_Signature_Placement__c field : fields) {
                field.Signature_Request__c = request.Id;
                field.Signer__c = signers[field.Sequence_Order__c.intValue()].signerId;
                field.Sequence_Order__c = ++sequence;
            }
            DocGenFlsGuard.assertCreateable(
                fields,
                new Set<String>{
                    'Signature_Request__c',
                    'Signer__c',
                    'Sequence_Order__c',
                    'Document_Index__c',
                    'Status__c',
                    'Placement_Type__c',
                    'Render_Inline__c',
                    'PDF_Page__c',
                    'PDF_X__c',
                    'PDF_Y__c',
                    'PDF_Width__c',
                    'PDF_Height__c'
                }
            );
            Database.insert(fields, AccessLevel.SYSTEM_MODE);

            DocGen_Signature_Request__c sent = new DocGen_Signature_Request__c(
                Id = request.Id,
                Status__c = 'Sent',
                Secure_Token__c = DocGenSignatureSenderController.generateRequestVerificationToken(),
                Signing_Order__c = 'Sequential',
                PDF_Internal_Preview__c = false,
                Expires_At__c = DocGenSignatureExpiry.computeExpiry(req.expirationDays),
                Snapshot_Taken_At__c = System.now(),
                // #780 — signer drawing tools for this request (the org switch also turns them on).
                Signer_Drawing_Enabled__c = req.allowDrawingTools == true
            );
            DocGenFlsGuard.assertUpdateable(
                sent,
                new Set<String>{
                    'Status__c',
                    'Secure_Token__c',
                    'Signing_Order__c',
                    'PDF_Internal_Preview__c',
                    'Expires_At__c',
                    'Snapshot_Taken_At__c',
                    'Signer_Drawing_Enabled__c'
                }
            );
            Database.update(sent, AccessLevel.SYSTEM_MODE);

            if (req.sendEmails != false) {
                DocGenSignatureSenderController.SignerResult first = signers[0];
                DocGenSignatureEmailService.sendSignatureRequestEmails(
                    new List<DocGenSignatureEmailService.SignerEmail>{
                        new DocGenSignatureEmailService.SignerEmail(
                            first.signerName,
                            first.signerEmail,
                            first.roleName,
                            first.signerUrl,
                            null
                        )
                    },
                    title,
                    request.Id,
                    String.isBlank(req.emailMessage) ? null : req.emailMessage.left(2000),
                    String.isBlank(req.emailSubject) ? null : req.emailSubject.left(255)
                );
                DocGenFlsGuard.assertAccessible(
                    DocGen_Signature_Request__c.sObjectType,
                    new Set<String>{ 'Email_Status__c' }
                );
                /* code-analyzer-suppress ApexFlsViolation */
                r.emailStatus = [
                    SELECT Email_Status__c
                    FROM DocGen_Signature_Request__c
                    WHERE Id = :request.Id
                    WITH SYSTEM_MODE
                ]
                .Email_Status__c;
            }
            r.signatureRequestId = request.Id;
            for (DocGenSignatureSenderController.SignerResult signer : signers) {
                r.signerUrls.add(signer.signerUrl);
                r.signerNames.add(signer.signerName);
                r.signerEmails.add(signer.signerEmail);
            }
            r.success = true;
        } catch (Exception e) {
            Database.rollback(sp);
            r.errorMessage = e.getMessage();
            r.signerUrls.clear();
            r.signerNames.clear();
            r.signerEmails.clear();
        }
        return r;
    }

    /** File IDs → ContentVersion IDs, in order. A ContentDocument ID means its latest version. */
    @TestVisible
    private static List<Id> versionIds(List<String> fileIds) {
        if (fileIds.size() > DocGenSignaturePreparationController.MAX_COMBINED_FILES)
            throw new DocGenException(
                'Send at most ' + DocGenSignaturePreparationController.MAX_COMBINED_FILES + ' files.'
            );
        List<Id> parsed = new List<Id>();
        Set<Id> documentIds = new Set<Id>();
        for (String raw : fileIds) {
            Id fileId;
            try {
                fileId = Id.valueOf(raw == null ? '' : raw.trim());
            } catch (Exception ex) {
                throw new DocGenException('"' + raw + '" is not a Salesforce File ID.');
            }
            Schema.SObjectType kind = fileId.getSObjectType();
            if (kind == ContentDocument.SObjectType) {
                documentIds.add(fileId);
            } else if (kind != ContentVersion.SObjectType) {
                throw new DocGenException('"' + raw + '" is not a Salesforce File ID.');
            }
            parsed.add(fileId);
        }
        Map<Id, Id> latest = new Map<Id, Id>();
        if (!documentIds.isEmpty()) {
            for (ContentDocument doc : [
                SELECT Id, LatestPublishedVersionId
                FROM ContentDocument
                WHERE Id IN :documentIds
                WITH USER_MODE
            ])
                latest.put(doc.Id, doc.LatestPublishedVersionId);
        }
        List<Id> result = new List<Id>();
        for (Id fileId : parsed) {
            Id versionId = fileId.getSObjectType() == ContentDocument.SObjectType ? latest.get(fileId) : fileId;
            if (versionId == null)
                throw new DocGenException('Choose PDFs that are attached to this record.');
            if (result.contains(versionId))
                throw new DocGenException('Each file can be sent only once.');
            result.add(versionId);
        }
        return result;
    }

    @TestVisible
    private static List<Map<String, Object>> signerInputs(List<DocGenSigner> signers) {
        if (signers.size() > MAX_SIGNERS)
            throw new DocGenException('Send to at most ' + MAX_SIGNERS + ' signers.');
        List<Map<String, Object>> inputs = new List<Map<String, Object>>();
        for (Integer i = 0; i < signers.size(); i++) {
            DocGenSigner s = signers[i];
            if (s == null || String.isBlank(s.name))
                throw new DocGenException('Each signer must have a Name.');
            if (String.isBlank(s.email) || !Pattern.matches('^[^\\s@]+@[^\\s@]+\\.[^\\s@]+$', s.email.trim()))
                throw new DocGenException('Signer "' + s.name + '" needs a valid email address.');
            inputs.add(
                new Map<String, Object>{
                    'signerName' => s.name.trim().left(100),
                    'signerEmail' => s.email.trim().left(100),
                    'roleName' => String.isNotBlank(s.role) ? s.role.trim().left(80) : 'Signer ' + (i + 1),
                    'contactId' => s.contactId
                }
            );
        }
        return inputs;
    }

    /**
     * Unsaved placement rows. Until the first signer's browser builds the document, a row keeps
     * the position as Flow gave it: Document_Index__c 0 counts pages across the whole document,
     * N counts within file N; a blank PDF_Page__c means the last page; blank PDF_X__c means the
     * default spot. DocGenFlowPdfAssembly turns these into final positions. Sequence_Order__c
     * temporarily holds the signer's 0-based position.
     */
    @TestVisible
    private static List<DocGen_Signature_Placement__c> fieldRows(
        List<DocGenSignatureField> requested,
        Integer signerCount,
        Integer fileCount
    ) {
        List<DocGen_Signature_Placement__c> rows = new List<DocGen_Signature_Placement__c>();
        Set<Integer> signed = new Set<Integer>();
        List<DocGenSignatureField> fields = requested == null ? new List<DocGenSignatureField>() : requested;
        if (fields.size() > MAX_FIELDS)
            throw new DocGenException('Use at most ' + MAX_FIELDS + ' signing fields.');
        for (Integer i = 0; i < fields.size(); i++) {
            DocGenSignatureField field = fields[i];
            String label = 'Signing field ' + (i + 1);
            if (field == null)
                throw new DocGenException(label + ' is empty.');
            if (field.signerNumber == null || field.signerNumber < 1 || field.signerNumber > signerCount)
                throw new DocGenException(label + ': Signer Number must be between 1 and ' + signerCount + '.');
            String type = placementType(field.fieldType);
            if (type == null)
                throw new DocGenException(
                    label + ': Field Type must be Signature, Initials, Date, Date Picker or Title.'
                );
            if (field.fileNumber != null && (field.fileNumber < 1 || field.fileNumber > fileCount))
                throw new DocGenException(label + ': File Number must be between 1 and ' + fileCount + '.');
            if (field.page != null && (field.page < 1 || field.page > 50))
                throw new DocGenException(label + ': Page must be between 1 and 50.');
            Decimal width = field.width != null ? field.width : defaultWidth(type);
            Decimal height = field.height != null ? field.height : defaultHeight(type);
            if (
                field.x == null ||
                field.y == null ||
                field.x < 0 ||
                field.y < 0 ||
                width < 8 ||
                height < 8 ||
                field.x + width > MAX_COORDINATE ||
                field.y + height > MAX_COORDINATE
            )
                throw new DocGenException(
                    label + ': give X and Y (points from the bottom-left corner), and a width and height of at least 8.'
                );
            rows.add(row(field.signerNumber - 1, type, field.fileNumber, field.page, field.x, field.y, width, height));
            if (type == 'Full')
                signed.add(field.signerNumber - 1);
        }
        for (Integer s = 0; s < signerCount; s++) {
            if (!signed.contains(s))
                rows.add(row(s, 'Full', null, null, null, null, defaultWidth('Full'), defaultHeight('Full')));
        }
        return rows;
    }

    private static DocGen_Signature_Placement__c row(
        Integer signerIndex,
        String type,
        Integer fileNumber,
        Integer page,
        Decimal x,
        Decimal y,
        Decimal width,
        Decimal height
    ) {
        return new DocGen_Signature_Placement__c(
            Sequence_Order__c = signerIndex,
            Document_Index__c = fileNumber == null ? 0 : fileNumber,
            Status__c = 'Pending',
            Placement_Type__c = type,
            Render_Inline__c = true,
            PDF_Page__c = page,
            PDF_X__c = x,
            PDF_Y__c = y,
            PDF_Width__c = width,
            PDF_Height__c = height
        );
    }

    @TestVisible
    private static String placementType(String fieldType) {
        String value = String.isBlank(fieldType) ? 'signature' : fieldType.trim().toLowerCase().replace(' ', '');
        Map<String, String> types = new Map<String, String>{
            'signature' => 'Full',
            'full' => 'Full',
            'initials' => 'Initials',
            'date' => 'Date',
            'datepicker' => 'DatePick',
            'datepick' => 'DatePick',
            'title' => 'Title'
        };
        return types.get(value);
    }

    // Sizes match what the record-page editor places by default.
    public static Decimal defaultWidth(String type) {
        return type == 'Full' ? 180 : type == 'Initials' ? 60 : type == 'Title' ? 140 : 100;
    }

    public static Decimal defaultHeight(String type) {
        return type == 'Full' ? 44 : type == 'Initials' ? 30 : 20;
    }

    private static String documentTitle(String requested, List<ContentVersion> files) {
        if (String.isNotBlank(requested))
            return requested.trim().replaceAll('(?i)\\.pdf$', '').left(200);
        String title = files[0].Title;
        if (files.size() > 1)
            title += ' and ' + (files.size() - 1) + (files.size() == 2 ? ' other' : ' others');
        return title.left(200);
    }

    /** The same audit list a record-page combine saves (#777); page ranges are added once known. */
    private static List<Map<String, Object>> manifest(List<ContentVersion> files) {
        List<Map<String, Object>> entries = new List<Map<String, Object>>();
        for (Integer i = 0; i < files.size(); i++) {
            ContentVersion file = files[i];
            entries.add(
                new Map<String, Object>{
                    'order' => i + 1,
                    'contentVersionId' => file.Id,
                    'contentDocumentId' => file.ContentDocumentId,
                    'title' => file.Title,
                    'versionNumber' => file.VersionNumber,
                    'size' => file.ContentSize,
                    'checksum' => file.Checksum
                }
            );
        }
        return entries;
    }
}
