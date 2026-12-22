// CxSAST: Test class — SOQL/DML findings are test data operations, not production code paths
/**
 * Behavioural coverage for DocGenSignatureService.TemplateSignaturePdfQueueable.execute():
 * the success path (signed PDF attached, audit hash stamped, request marked Signed,
 * per-execution statics reset) and every failure path that routes through the
 * catch block (request reverted to Viewed + SYSTEM error audit, no signed file).
 *
 * Note: under Test.isRunningTest() execute() substitutes a stub Blob.toPdf for the
 * real render, so renderTemplateSignaturePdf / renderPacketSignaturePdf are never
 * invoked from a test context.
 */
@IsTest
private class DocGenTemplateSigQueueableCoverageTest {
    private static final String TEMPLATE_NAME = 'TSQ Coverage Template';

    @TestSetup
    static void setup() {
        insert new Account(Name = 'TSQ Coverage Account');
        insert new DocGen_Template__c(Name = TEMPLATE_NAME, Base_Object_API__c = 'Account');
    }

    // ---------------------------------------------------------------------
    // Helpers
    // ---------------------------------------------------------------------

    private static Id templateId() {
        return [SELECT Id FROM DocGen_Template__c WHERE Name = :TEMPLATE_NAME LIMIT 1].Id;
    }

    private static Account account() {
        return [SELECT Id, Name FROM Account WHERE Name = 'TSQ Coverage Account' LIMIT 1];
    }

    private static DocGen_Signature_Request__c createRequest(String relatedRecordId, String titleFormat) {
        DocGen_Signature_Request__c req = new DocGen_Signature_Request__c(
            Template__c = templateId(),
            Related_Record_Id__c = relatedRecordId,
            Document_Title_Format__c = titleFormat,
            Signature_Data__c = '{"imageMap":{}}',
            Status__c = 'In Progress'
        );
        Database.insert(req, AccessLevel.SYSTEM_MODE);
        return req;
    }

    private static DocGen_Signer__c createSignedSigner(Id requestId, String token) {
        DocGen_Signer__c signer = new DocGen_Signer__c(
            Signature_Request__c = requestId,
            Signer_Name__c = 'TSQ Signer',
            Signer_Email__c = 'tsq.signer@example.com',
            Role_Name__c = 'Buyer',
            Secure_Token__c = token,
            Status__c = 'Signed',
            Signature_Data__c = 'TSQ Signer',
            Sort_Order__c = 1
        );
        Database.insert(signer, AccessLevel.SYSTEM_MODE);
        return signer;
    }

    private static DocGen_Signature_Placement__c createPlacement(Id requestId, Id signerId, String status) {
        DocGen_Signature_Placement__c plc = new DocGen_Signature_Placement__c(
            Signature_Request__c = requestId,
            Signer__c = signerId,
            Placement_Type__c = 'Full',
            Sequence_Order__c = 1,
            Document_Index__c = 0,
            Tag_Text__c = '{@Signature_Buyer}',
            Status__c = status,
            Signed_Value__c = status == 'Signed' ? 'TSQ Signer' : null,
            Signed_At__c = status == 'Signed' ? System.now() : null
        );
        Database.insert(plc, AccessLevel.SYSTEM_MODE);
        return plc;
    }

    private static DocGen_Signature_Audit__c createUnhashedAudit(Id requestId) {
        DocGen_Signature_Audit__c audit = new DocGen_Signature_Audit__c(
            Signature_Request__c = requestId,
            Signer_Name__c = 'TSQ Signer',
            Signed_Date__c = System.now()
        );
        Database.insert(audit, AccessLevel.SYSTEM_MODE);
        return audit;
    }

    private static DocGen_Signature_Request__c reload(Id requestId) {
        return [
            SELECT Id, Status__c, Signature_Data__c, Protected_Signed_Content_Document_Id__c, Frozen_Document_CV_Id__c
            FROM DocGen_Signature_Request__c
            WHERE Id = :requestId
        ];
    }

    private static List<DocGen_Signature_Audit__c> systemErrorAudits(Id requestId) {
        return [
            SELECT Id, Error_Message__c, Signed_Date__c
            FROM DocGen_Signature_Audit__c
            WHERE Signature_Request__c = :requestId AND Signer_Name__c = 'SYSTEM'
        ];
    }

    private static Integer filesOn(Id recordId) {
        return [SELECT COUNT() FROM ContentDocumentLink WHERE LinkedEntityId = :recordId];
    }

    // ---------------------------------------------------------------------
    // Success path
    // ---------------------------------------------------------------------

    @IsTest
    static void finalizeClearsAndPurgesTheFrozenSnapshot() {
        // Every guided send stores a frozen snapshot (#156). Completion marks the request
        // Signed and clears that reference in one update, which the immutability guard
        // rejected: the signer saw "complete" while the request stayed In Progress with no
        // signed PDF.
        Account acc = account();
        Id frozenCvId = DocGenSignatureService.saveFrozenSnapshotCv('{"docs":[]}');
        DocGen_Signature_Request__c req = createRequest(acc.Id, null);
        Database.update(
            new DocGen_Signature_Request__c(Id = req.Id, Frozen_Document_CV_Id__c = frozenCvId),
            AccessLevel.SYSTEM_MODE
        );
        DocGen_Signer__c signer = createSignedSigner(
            req.Id,
            'aa11000000000000000000000000000000000000000000000000000000000007'
        );
        createPlacement(req.Id, signer.Id, 'Signed');

        Test.startTest();
        new DocGenSignatureService.TemplateSignaturePdfQueueable(req.Id).execute(null);
        Test.stopTest();

        DocGen_Signature_Request__c after = reload(req.Id);
        System.assertEquals(
            'Signed',
            after.Status__c,
            'A request with a frozen snapshot completes: ' + systemErrorAudits(req.Id)
        );
        System.assertEquals(null, after.Frozen_Document_CV_Id__c, 'The snapshot reference is cleared');
        System.assert(String.isNotBlank(after.Protected_Signed_Content_Document_Id__c), 'The signed PDF is recorded');
        System.assertEquals(
            0,
            [SELECT COUNT() FROM ContentVersion WHERE Id = :frozenCvId],
            'The snapshot file is deleted once the signed PDF exists'
        );
        System.assertEquals(0, systemErrorAudits(req.Id).size(), 'No completion error is recorded');
    }

    @IsTest
    static void rejectedCompletionUpdateRevertsToViewed() {
        // Force the final update to be rejected: a request that already holds a protected
        // document counts as finalized, so its snapshot reference can't be cleared. The
        // catch used to write Viewed together with the rejected completion fields, which
        // was rejected too and left the request In Progress.
        Account acc = account();
        Id frozenCvId = DocGenSignatureService.saveFrozenSnapshotCv('{"docs":[]}');
        DocGen_Signature_Request__c req = createRequest(acc.Id, null);
        Database.update(
            new DocGen_Signature_Request__c(Id = req.Id, Frozen_Document_CV_Id__c = frozenCvId),
            AccessLevel.SYSTEM_MODE
        );
        Database.update(
            new DocGen_Signature_Request__c(
                Id = req.Id,
                Protected_Signed_Content_Document_Id__c = '069000000000001AAA'
            ),
            AccessLevel.SYSTEM_MODE
        );
        DocGen_Signer__c signer = createSignedSigner(
            req.Id,
            'aa11000000000000000000000000000000000000000000000000000000000008'
        );
        createPlacement(req.Id, signer.Id, 'Signed');

        Test.startTest();
        new DocGenSignatureService.TemplateSignaturePdfQueueable(req.Id).execute(null);
        Test.stopTest();

        DocGen_Signature_Request__c after = reload(req.Id);
        System.assertEquals('Viewed', after.Status__c, 'A failed completion returns the request to Viewed');
        System.assertEquals(frozenCvId, after.Frozen_Document_CV_Id__c, 'The rejected completion changed nothing else');
        List<DocGen_Signature_Audit__c> errors = systemErrorAudits(req.Id);
        System.assertEquals(1, errors.size(), 'The failure is recorded');
        System.assert(errors[0].Error_Message__c.contains('Frozen Document CV Id'), errors[0].Error_Message__c);
    }

    @IsTest
    static void finalizeAttachesSignedPdfStampsAuditHashAndMarksSigned() {
        Account acc = account();
        DocGen_Signature_Request__c req = createRequest(acc.Id, null);
        DocGen_Signer__c signer = createSignedSigner(
            req.Id,
            'aa11000000000000000000000000000000000000000000000000000000000001'
        );
        createPlacement(req.Id, signer.Id, 'Signed');
        DocGen_Signature_Audit__c audit = createUnhashedAudit(req.Id);

        Test.startTest();
        new DocGenSignatureService.TemplateSignaturePdfQueueable(req.Id).execute(null);
        Test.stopTest();

        DocGen_Signature_Request__c after = reload(req.Id);
        System.assertEquals('Signed', after.Status__c, 'Completed request must be marked Signed');
        System.assertEquals(null, after.Signature_Data__c, 'Cached signature data is cleared on completion');
        System.assert(
            String.isNotBlank(after.Protected_Signed_Content_Document_Id__c),
            'Signed ContentDocument id must be recorded for immutability protection'
        );

        List<ContentDocumentLink> links = [
            SELECT ContentDocumentId, ContentDocument.Title
            FROM ContentDocumentLink
            WHERE LinkedEntityId = :acc.Id
        ];
        System.assertEquals(1, links.size(), 'Exactly one signed PDF must be attached to the related record');
        System.assertEquals(
            TEMPLATE_NAME + ' - Signed',
            links[0].ContentDocument.Title,
            'Without a title format the file is named after the template'
        );
        System.assertEquals(
            String.valueOf(links[0].ContentDocumentId),
            after.Protected_Signed_Content_Document_Id__c,
            'Protected document id must point at the attached signed PDF'
        );

        DocGen_Signature_Audit__c auditAfter = [
            SELECT Document_Hash_SHA256__c
            FROM DocGen_Signature_Audit__c
            WHERE Id = :audit.Id
        ];
        System.assert(
            auditAfter.Document_Hash_SHA256__c != null &&
            Pattern.matches('[0-9a-f]{64}', auditAfter.Document_Hash_SHA256__c),
            'Audit must be stamped with the SHA-256 hex of the signed PDF: ' + auditAfter.Document_Hash_SHA256__c
        );
        System.assertEquals(0, systemErrorAudits(req.Id).size(), 'No SYSTEM error audit on success');
        System.assertEquals(false, DocGenService.resolveFormFields, 'resolveFormFields must be reset after execute');
        System.assertEquals(null, DocGenService.reservedMergeData, 'reservedMergeData must be reset after execute');
    }

    @IsTest
    static void unparseableTitleFormatFallsBackToTemplateName() {
        // {Now:Q} reaches generateDocTitle as a Datetime with an illegal pattern
        // letter, which throws; execute() must swallow it and keep the default name.
        Account acc = account();
        DocGen_Signature_Request__c req = createRequest(acc.Id, '{Name} {Now:Q}');
        DocGen_Signer__c signer = createSignedSigner(
            req.Id,
            'aa11000000000000000000000000000000000000000000000000000000000002'
        );
        createPlacement(req.Id, signer.Id, 'Signed');

        Test.startTest();
        System.enqueueJob(new DocGenSignatureService.TemplateSignaturePdfQueueable(req.Id));
        Test.stopTest();

        System.assertEquals('Signed', reload(req.Id).Status__c, 'Title failure must not fail the finalize');
        ContentDocumentLink link = [
            SELECT ContentDocument.Title
            FROM ContentDocumentLink
            WHERE LinkedEntityId = :acc.Id
            LIMIT 1
        ];
        System.assertEquals(
            TEMPLATE_NAME + ' - Signed',
            link.ContentDocument.Title,
            'A failed title resolution falls back to the default "<template> - Signed" name'
        );
        System.assertEquals(0, systemErrorAudits(req.Id).size(), 'Title failure is best-effort, not an error');
    }

    // ---------------------------------------------------------------------
    // Failure paths (outer catch: revert to Viewed + SYSTEM error audit)
    // ---------------------------------------------------------------------

    @IsTest
    static void unsignedPlacementRevertsToViewedAndLogsError() {
        Account acc = account();
        DocGen_Signature_Request__c req = createRequest(acc.Id, null);
        DocGen_Signer__c signer = createSignedSigner(
            req.Id,
            'aa11000000000000000000000000000000000000000000000000000000000003'
        );
        createPlacement(req.Id, signer.Id, 'Signed');
        createPlacement(req.Id, signer.Id, 'Pending');
        DocGen_Signature_Audit__c audit = createUnhashedAudit(req.Id);

        Test.startTest();
        System.enqueueJob(new DocGenSignatureService.TemplateSignaturePdfQueueable(req.Id));
        Test.stopTest();

        DocGen_Signature_Request__c after = reload(req.Id);
        System.assertEquals('Viewed', after.Status__c, 'Failed finalize must revert the request to Viewed');
        System.assertEquals(
            null,
            after.Protected_Signed_Content_Document_Id__c,
            'No protected signed document on failure'
        );
        System.assertEquals(0, filesOn(acc.Id), 'No signed PDF may be attached when placements are incomplete');

        List<DocGen_Signature_Audit__c> errs = systemErrorAudits(req.Id);
        System.assertEquals(1, errs.size(), 'Exactly one SYSTEM error audit must be written');
        System.assert(
            errs[0].Error_Message__c.contains('unsigned required placements'),
            'Error audit must carry the placement failure: ' + errs[0].Error_Message__c
        );
        System.assertNotEquals(null, errs[0].Signed_Date__c, 'Error audit is timestamped');
        System.assertEquals(
            null,
            [SELECT Document_Hash_SHA256__c FROM DocGen_Signature_Audit__c WHERE Id = :audit.Id]
            .Document_Hash_SHA256__c,
            'Existing audits must not be hashed when finalize fails'
        );
        System.assertEquals(null, DocGenService.reservedMergeData, 'reservedMergeData is reset even on failure');
    }

    @IsTest
    static void signedPdfSaveFailureOnDeletedRecordRevertsToViewed() {
        Account doomed = new Account(Name = 'TSQ Deleted Account');
        insert doomed;
        Id deletedId = doomed.Id;
        delete doomed;

        DocGen_Signature_Request__c req = createRequest(deletedId, null);
        DocGen_Signer__c signer = createSignedSigner(
            req.Id,
            'aa11000000000000000000000000000000000000000000000000000000000004'
        );
        createPlacement(req.Id, signer.Id, 'Signed');

        Test.startTest();
        new DocGenSignatureService.TemplateSignaturePdfQueueable(req.Id).execute(null);
        Test.stopTest();

        DocGen_Signature_Request__c after = reload(req.Id);
        System.assertEquals('Viewed', after.Status__c, 'A failed signed-PDF save must not leave the request Signed');
        System.assertEquals(null, after.Protected_Signed_Content_Document_Id__c, 'No protected document recorded');

        List<DocGen_Signature_Audit__c> errs = systemErrorAudits(req.Id);
        System.assertEquals(1, errs.size(), 'The save failure must be surfaced as a SYSTEM error audit');
        System.assert(
            errs[0].Error_Message__c.contains('Signed PDF could not be saved to ' + String.valueOf(deletedId)),
            'Error audit must name the unreachable related record: ' + errs[0].Error_Message__c
        );
        System.assertEquals(false, DocGenService.resolveFormFields, 'resolveFormFields must be reset after failure');
    }

    @IsTest
    static void invalidRelatedRecordIdFailsTitleAndSaveGracefully() {
        // A malformed Related_Record_Id__c breaks the (best-effort) title lookup,
        // which is swallowed, and then the ContentVersion publish location, which
        // is not: the request must revert to Viewed with the cause logged.
        DocGen_Signature_Request__c req = createRequest('not-a-record-id', '{Name} Signed');
        DocGen_Signer__c signer = createSignedSigner(
            req.Id,
            'aa11000000000000000000000000000000000000000000000000000000000005'
        );
        createPlacement(req.Id, signer.Id, 'Signed');

        Test.startTest();
        System.enqueueJob(new DocGenSignatureService.TemplateSignaturePdfQueueable(req.Id));
        Test.stopTest();

        System.assertEquals('Viewed', reload(req.Id).Status__c, 'Request must revert to Viewed');
        List<DocGen_Signature_Audit__c> errs = systemErrorAudits(req.Id);
        System.assertEquals(1, errs.size(), 'One SYSTEM error audit expected');
        System.assert(
            errs[0].Error_Message__c.contains('not-a-record-id'),
            'Error audit must reference the invalid related id: ' + errs[0].Error_Message__c
        );
        System.assert(
            !errs[0].Error_Message__c.contains('Signed PDF could not be saved'),
            'Failure happens before the insert, not as a DML error: ' + errs[0].Error_Message__c
        );
    }

    // ---------------------------------------------------------------------
    // Edge cases
    // ---------------------------------------------------------------------

    @IsTest
    static void missingRequestIsANoOp() {
        Account acc = account();
        DocGen_Signature_Request__c req = createRequest(acc.Id, null);
        Id requestId = req.Id;
        Database.delete(req, AccessLevel.SYSTEM_MODE);

        Test.startTest();
        new DocGenSignatureService.TemplateSignaturePdfQueueable(requestId).execute(null);
        Test.stopTest();

        System.assertEquals(0, filesOn(acc.Id), 'No file may be produced for a request that no longer exists');
        System.assertEquals(
            0,
            [SELECT COUNT() FROM DocGen_Signature_Audit__c WHERE Signature_Request__c = :requestId],
            'No error audit is written for a missing request'
        );
    }

    @IsTest
    static void titleFormatResolvesAgainstRelatedRecord() {
        Account acc = account();
        DocGen_Signature_Request__c req = createRequest(acc.Id, '  {Name} - Executed  ');
        DocGen_Signer__c signer = createSignedSigner(
            req.Id,
            'aa11000000000000000000000000000000000000000000000000000000000007'
        );
        createPlacement(req.Id, signer.Id, 'Signed');

        Test.startTest();
        System.enqueueJob(new DocGenSignatureService.TemplateSignaturePdfQueueable(req.Id));
        Test.stopTest();

        System.assertEquals('Signed', reload(req.Id).Status__c, 'Request must complete');
        ContentDocumentLink link = [
            SELECT ContentDocument.Title
            FROM ContentDocumentLink
            WHERE LinkedEntityId = :acc.Id
            LIMIT 1
        ];
        System.assertEquals(
            acc.Name + ' - Executed',
            link.ContentDocument.Title,
            'Signed file must use the resolved (trimmed) title format'
        );
    }

    @IsTest
    static void signerFormValuesDoNotBlockFinalize() {
        // Non-empty signer form values trigger the post-save writeback event publish.
        Account acc = account();
        DocGen_Signature_Request__c req = createRequest(acc.Id, null);
        DocGen_Signer__c signer = createSignedSigner(
            req.Id,
            'aa11000000000000000000000000000000000000000000000000000000000008'
        );
        signer.Field_Data_Json__c = '{"po_number":"PO-42"}';
        Database.update(signer, AccessLevel.SYSTEM_MODE);
        createPlacement(req.Id, signer.Id, 'Signed');

        Map<String, Object> collected = DocGenFieldWritebackService.collectValues(req.Id);
        System.assertEquals('PO-42', collected.get('po_number'), 'Precondition: form values are collected');

        Test.startTest();
        new DocGenSignatureService.TemplateSignaturePdfQueueable(req.Id).execute(null);
        Test.stopTest();

        DocGen_Signature_Request__c after = reload(req.Id);
        System.assertEquals('Signed', after.Status__c, 'Form values + writeback publish must not fail finalize');
        System.assertEquals(1, filesOn(acc.Id), 'Signed PDF attached');
        System.assertEquals(0, systemErrorAudits(req.Id).size(), 'No SYSTEM error audit');
        System.assertEquals(false, DocGenService.resolveFormFields, 'resolveFormFields reset after execute');
    }
}
