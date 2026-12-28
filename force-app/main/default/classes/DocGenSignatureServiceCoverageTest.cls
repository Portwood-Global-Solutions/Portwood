// CxSAST: Test class — SOQL/DML findings are test data operations, not production code paths
@IsTest
private class DocGenSignatureServiceCoverageTest {
    private static final String FIELD_HEADER_PREFIX = '<tr><td colspan="2" style="padding-top:8px;padding-bottom:2px;font-size:9pt;font-weight:bold;color:#333;">';
    private static final String VALUE_CELL = '</td><td style="padding:3px 0;">';

    // =========================================================================
    // Helpers
    // =========================================================================

    private static String token(String seed) {
        return EncodingUtil.convertToHex(Crypto.generateDigest('SHA-256', Blob.valueOf(seed)));
    }

    private static Blob buildDocx(String documentXml) {
        Compression.ZipWriter writer = new Compression.ZipWriter();
        writer.addEntry('[Content_Types].xml', Blob.valueOf('<Types/>'));
        writer.addEntry('word/document.xml', Blob.valueOf(documentXml));
        return writer.getArchive();
    }

    private static String readDocumentXml(Blob docx) {
        return new Compression.ZipReader(docx).extract('word/document.xml').toString();
    }

    private static ContentVersion insertCv(String title, String path, Blob data, Id firstPublishLocationId) {
        ContentVersion cv = new ContentVersion(Title = title, PathOnClient = path, VersionData = data);
        if (firstPublishLocationId != null) {
            cv.FirstPublishLocationId = firstPublishLocationId;
        }
        insert cv;
        return [SELECT Id, ContentDocumentId, Title FROM ContentVersion WHERE Id = :cv.Id];
    }

    private static DocGen_Signature_Request__c insertRequest(String relatedRecordId, Id sourceCvId, String status) {
        DocGen_Signature_Request__c req = new DocGen_Signature_Request__c(
            Signer_Name__c = 'Primary Signer',
            Signer_Email__c = 'primary@example.test',
            Related_Record_Id__c = relatedRecordId,
            Source_Document_Id__c = sourceCvId,
            Secure_Token__c = token('req-' + Crypto.getRandomInteger()),
            Status__c = status
        );
        insert req;
        return req;
    }

    private static DocGen_Signer__c newSigner(
        Id requestId,
        String name,
        String role,
        String status,
        Integer sortOrder
    ) {
        return new DocGen_Signer__c(
            Signature_Request__c = requestId,
            Signer_Name__c = name,
            Signer_Email__c = name.replace(' ', '.').toLowerCase() + '@example.test',
            Role_Name__c = role,
            Status__c = status,
            Sort_Order__c = sortOrder,
            Secure_Token__c = token('signer-' + name + Crypto.getRandomInteger())
        );
    }

    private static DocGenFieldWritebackService.FormFieldDef fieldDef(
        String key,
        String label,
        String type,
        Boolean listOnCertificate
    ) {
        DocGenFieldWritebackService.FormFieldDef def = new DocGenFieldWritebackService.FormFieldDef();
        def.key = key;
        def.label = label;
        def.type = type;
        def.listOnCertificate = listOnCertificate;
        return def;
    }

    private static List<DocGen_Signature_Audit__c> systemAudits(Id requestId) {
        return [
            SELECT Error_Message__c
            FROM DocGen_Signature_Audit__c
            WHERE Signature_Request__c = :requestId AND Signer_Name__c = 'SYSTEM'
        ];
    }

    // =========================================================================
    // stampAllSignaturesToBlob / stampSignature (DOCX typed-name stamping)
    // =========================================================================

    @IsTest
    static void stampAllSignaturesReplacesPlaceholdersAndAppendsFallback() {
        String docXml =
            '<w:document><w:body>' +
            '<w:p><w:r><w:t>Agent: {@Signature_Buyer_Agent}</w:t></w:r></w:p>' +
            '<w:p><w:r><w:t>Primary: {@Signature}</w:t></w:r></w:p>' +
            '</w:body></w:document>';
        ContentVersion src = insertCv('Stamp Source', 'stamp.docx', buildDocx(docXml), null);
        Datetime fixedDate = Datetime.newInstanceGmt(2026, 3, 4, 5, 6, 7);
        String fixedStr = fixedDate.format('yyyy-MM-dd HH:mm:ss z');
        List<DocGenSignatureService.SignerData> signers = new List<DocGenSignatureService.SignerData>{
            new DocGenSignatureService.SignerData('Buyer Agent', 'Ann & Co', fixedDate),
            new DocGenSignatureService.SignerData('Witness', 'Will <W>', fixedDate),
            new DocGenSignatureService.SignerData(null, null, null)
        };

        Test.startTest();
        Blob stamped = DocGenSignatureService.stampAllSignaturesToBlob(src.Id, signers);
        Test.stopTest();

        String outXml = readDocumentXml(stamped);
        System.assert(
            outXml.contains('Agent: Electronically signed by Ann &amp; Co on ' + fixedStr),
            'Role placeholder (spaces to underscores) must be replaced with the XML-escaped name: ' + outXml
        );
        System.assert(!outXml.contains('{@Signature_Buyer_Agent}'), 'Role placeholder must be consumed');
        System.assert(
            outXml.contains(
                'Electronically signed by Will &lt;W&gt; (Witness) on ' + fixedStr + '</w:t></w:r></w:p></w:body>'
            ),
            'A role with no placeholder must be appended as a fallback paragraph before </w:body>: ' + outXml
        );
        System.assert(
            outXml.contains('Primary: Electronically signed by  on '),
            'Blank-role signer stamps the legacy {@Signature} tag; a null typed name escapes to empty: ' + outXml
        );
        System.assert(!outXml.contains('{@Signature}'), 'Legacy placeholder must be consumed');
        System.assertEquals(
            '<Types/>',
            new Compression.ZipReader(stamped).extract('[Content_Types].xml').toString(),
            'Non-document entries must be copied through unchanged'
        );
    }

    @IsTest
    static void stampSignatureSavesSignedCopyLinkedToRecord() {
        Account acc = new Account(Name = 'Stamp Co');
        insert acc;
        ContentVersion src = insertCv(
            'Lease',
            'lease.docx',
            buildDocx('<w:document><w:body><w:p><w:r><w:t>Sign: {@Signature}</w:t></w:r></w:p></w:body></w:document>'),
            null
        );

        Test.startTest();
        Id signedCvId = DocGenSignatureService.stampSignature(src.Id, 'Pat Signer', 'REQ-1', acc.Id);
        Test.stopTest();

        ContentVersion signed = [
            SELECT Title, PathOnClient, ContentDocumentId, VersionData
            FROM ContentVersion
            WHERE Id = :signedCvId
        ];
        System.assertEquals('Lease - Signed', signed.Title, 'Signed copy is titled after the source');
        System.assertEquals('Lease - Signed.docx', signed.PathOnClient, 'Signed copy stays a .docx');
        System.assert(
            readDocumentXml(signed.VersionData).contains('Sign: Electronically signed by Pat Signer on '),
            'Typed name must be stamped into the saved DOCX'
        );
        System.assertEquals(
            1,
            [
                SELECT COUNT()
                FROM ContentDocumentLink
                WHERE ContentDocumentId = :signed.ContentDocumentId AND LinkedEntityId = :acc.Id
            ],
            'Signed copy must be linked to the related record'
        );
    }

    @IsTest
    static void stampSignatureWithoutRelatedRecordCreatesNoRecordLink() {
        ContentVersion src = insertCv(
            'Unlinked',
            'unlinked.docx',
            buildDocx('<w:document><w:body><w:p><w:r><w:t>{@Signature}</w:t></w:r></w:p></w:body></w:document>'),
            null
        );

        Test.startTest();
        Id signedCvId = DocGenSignatureService.stampSignature(src.Id, 'Solo', 'REQ-2', null);
        Test.stopTest();

        ContentVersion signed = [SELECT Title, ContentDocumentId FROM ContentVersion WHERE Id = :signedCvId];
        System.assertEquals('Unlinked - Signed', signed.Title, 'Signed copy is still saved');
        for (ContentDocumentLink link : [
            SELECT LinkedEntityId
            FROM ContentDocumentLink
            WHERE ContentDocumentId = :signed.ContentDocumentId
        ]) {
            System.assert(
                !String.valueOf(link.LinkedEntityId).startsWith('001'),
                'No record link should be created when relatedRecordId is blank'
            );
        }
    }

    // =========================================================================
    // handleSignatureSubmission
    // =========================================================================

    @IsTest
    static void handleSignatureSubmissionRejectsExpiredLink() {
        DocGen_Signature_Request__c req = insertRequest(null, null, 'Sent');
        req.Expires_At__c = System.now().addHours(-1);
        update req;
        String reqToken = [SELECT Secure_Token__c FROM DocGen_Signature_Request__c WHERE Id = :req.Id].Secure_Token__c;

        Test.startTest();
        String message;
        try {
            DocGenSignatureService.handleSignatureSubmission(reqToken, 'Too Late');
        } catch (DocGenSignatureService.SignatureException e) {
            message = e.getMessage();
        }
        Test.stopTest();

        System.assertEquals('This signature link has expired.', message, 'Expired request must be rejected');
        DocGen_Signature_Request__c after = [
            SELECT Status__c, Signature_Data__c
            FROM DocGen_Signature_Request__c
            WHERE Id = :req.Id
        ];
        System.assertEquals('Sent', after.Status__c, 'Expired request status must not change');
        System.assertEquals(null, after.Signature_Data__c, 'Expired request must not capture the signature');
    }

    @IsTest
    static void handleSignatureSubmissionKeepsInProgressWhenSaveFails() {
        // An unusable related-record id makes the (test-path) signed-PDF save fail;
        // the error is swallowed and the request is left In Progress, not Signed.
        DocGen_Signature_Request__c req = insertRequest('not-a-record-id', null, 'Sent');
        String reqToken = [SELECT Secure_Token__c FROM DocGen_Signature_Request__c WHERE Id = :req.Id].Secure_Token__c;

        Test.startTest();
        DocGenSignatureService.handleSignatureSubmission(reqToken, 'Typed Name');
        Test.stopTest();

        DocGen_Signature_Request__c after = [
            SELECT Status__c, Signature_Data__c
            FROM DocGen_Signature_Request__c
            WHERE Id = :req.Id
        ];
        System.assertEquals('In Progress', after.Status__c, 'Failed finalize must not mark the request Signed');
        System.assertEquals('Typed Name', after.Signature_Data__c, 'Captured typed name is kept for retry');
    }

    // =========================================================================
    // SignaturePdfQueueable (document-based finalize)
    // =========================================================================

    private class QueueableFixture {
        Account acc;
        DocGen_Signature_Request__c req;
        DocGen_Signer__c signer;
        DocGen_Signature_Audit__c audit;
        ContentVersion tempImage;
    }

    private static QueueableFixture buildQueueableFixture(String relatedRecordId) {
        QueueableFixture f = new QueueableFixture();
        f.acc = new Account(Name = 'Finalize Co');
        insert f.acc;
        ContentVersion src = insertCv('Master Agreement', 'ma.pdf', Blob.valueOf('source'), null);
        f.req = insertRequest(relatedRecordId == null ? f.acc.Id : relatedRecordId, src.Id, 'In Progress');
        f.signer = newSigner(f.req.Id, 'Jane Doe', 'Buyer', 'Signed', 1);
        f.signer.Signature_Data__c = 'Jane Typed';
        insert f.signer;
        f.audit = new DocGen_Signature_Audit__c(
            Signature_Request__c = f.req.Id,
            Signer__c = f.signer.Id,
            Signer_Name__c = 'Jane Doe',
            Signed_Date__c = System.now()
        );
        insert f.audit;
        f.tempImage = insertCv('docgen_sig_img_rId9', 'docgen_sig_img_rId9.png', Blob.valueOf('img'), f.req.Id);
        return f;
    }

    @IsTest
    static void signaturePdfQueueableFinalizesRequest() {
        QueueableFixture f = buildQueueableFixture(null);
        insert new DocGen_Signature_Placement__c(
            Signature_Request__c = f.req.Id,
            Signer__c = f.signer.Id,
            Status__c = 'Signed',
            Placement_Type__c = 'Full',
            Tag_Text__c = '@@SIG-1@@',
            Signed_Value__c = 'Jane Typed'
        );

        Test.startTest();
        new DocGenSignatureService.SignaturePdfQueueable(f.req.Id).execute(null);
        Test.stopTest();

        DocGen_Signature_Request__c after = [
            SELECT Status__c, Protected_Signed_Content_Document_Id__c
            FROM DocGen_Signature_Request__c
            WHERE Id = :f.req.Id
        ];
        System.assertEquals('Signed', after.Status__c, 'Request must be marked Signed');
        List<ContentDocumentLink> links = [
            SELECT ContentDocumentId, ContentDocument.Title
            FROM ContentDocumentLink
            WHERE LinkedEntityId = :f.acc.Id
        ];
        System.assertEquals(1, links.size(), 'Exactly one signed PDF must be attached to the related record');
        System.assertEquals(
            'Master Agreement - Signed',
            links[0].ContentDocument.Title,
            'Signed PDF is named after the source document'
        );
        System.assertEquals(
            String.valueOf(links[0].ContentDocumentId),
            after.Protected_Signed_Content_Document_Id__c,
            'The signed PDF must be registered as the protected signed document'
        );
        String hash = [SELECT Document_Hash_SHA256__c FROM DocGen_Signature_Audit__c WHERE Id = :f.audit.Id]
        .Document_Hash_SHA256__c;
        System.assert(
            hash != null && Pattern.matches('[0-9a-f]{64}', hash),
            'Signer audit must receive the SHA-256 of the signed PDF, got: ' + hash
        );
        System.assertEquals(
            0,
            [SELECT COUNT() FROM ContentDocument WHERE Id = :f.tempImage.ContentDocumentId],
            'Temporary docgen_sig_img_ files linked to the request must be cleaned up'
        );
        System.assert(systemAudits(f.req.Id).isEmpty(), 'No SYSTEM error audit on success');
    }

    @IsTest
    static void signaturePdfQueueableRejectsUnsignedPlacements() {
        QueueableFixture f = buildQueueableFixture(null);
        insert new DocGen_Signature_Placement__c(
            Signature_Request__c = f.req.Id,
            Signer__c = f.signer.Id,
            Status__c = 'Pending',
            Placement_Type__c = 'Initials',
            Tag_Text__c = '@@SIG-2@@'
        );

        Test.startTest();
        new DocGenSignatureService.SignaturePdfQueueable(f.req.Id).execute(null);
        Test.stopTest();

        System.assertEquals(
            'Viewed',
            [SELECT Status__c FROM DocGen_Signature_Request__c WHERE Id = :f.req.Id].Status__c,
            'A request with unsigned placements must be reset to Viewed, never Signed'
        );
        List<DocGen_Signature_Audit__c> errs = systemAudits(f.req.Id);
        System.assertEquals(1, errs.size(), 'The finalize failure must be recorded as a SYSTEM audit');
        System.assert(
            errs[0].Error_Message__c.contains('Signature request contains unsigned required placements.'),
            'Audit must carry the placement-guard message: ' + errs[0].Error_Message__c
        );
        System.assertEquals(0, [SELECT COUNT() FROM ContentDocumentLink WHERE LinkedEntityId = :f.acc.Id]);
        System.assertEquals(
            null,
            [SELECT Document_Hash_SHA256__c FROM DocGen_Signature_Audit__c WHERE Id = :f.audit.Id]
            .Document_Hash_SHA256__c,
            'Signer audit hash must stay empty when finalize fails'
        );
    }

    @IsTest
    static void signaturePdfQueueableSurfacesFailedPdfSave() {
        // Well-formed but non-existent record id: the signed-PDF ContentVersion insert
        // fails, which must be surfaced (SYSTEM audit + Viewed), not silently dropped.
        String missingRecordId = '001000000000000AAA';
        QueueableFixture f = buildQueueableFixture(missingRecordId);

        Test.startTest();
        new DocGenSignatureService.SignaturePdfQueueable(f.req.Id).execute(null);
        Test.stopTest();

        System.assertEquals(
            'Viewed',
            [SELECT Status__c FROM DocGen_Signature_Request__c WHERE Id = :f.req.Id].Status__c,
            'A request whose signed PDF could not be saved must not be Signed'
        );
        List<DocGen_Signature_Audit__c> errs = systemAudits(f.req.Id);
        System.assertEquals(1, errs.size(), 'Save failure must be recorded as a SYSTEM audit');
        System.assert(
            errs[0].Error_Message__c.contains('Signed PDF could not be saved to ' + missingRecordId),
            'Audit must name the failed save target: ' + errs[0].Error_Message__c
        );
    }

    @IsTest
    static void signaturePdfQueueableToleratesTempCleanupFailure() {
        QueueableFixture f = buildQueueableFixture(null);
        // Another (signed) request protects the temp file, so deleting it is blocked by
        // the immutability trigger. Cleanup is best-effort and must not undo the finalize.
        DocGen_Signature_Request__c guard = insertRequest(null, null, 'Signed');
        guard.Protected_Signed_Content_Document_Id__c = f.tempImage.ContentDocumentId;
        update guard;

        Test.startTest();
        new DocGenSignatureService.SignaturePdfQueueable(f.req.Id).execute(null);
        Test.stopTest();

        System.assertEquals(
            'Signed',
            [SELECT Status__c FROM DocGen_Signature_Request__c WHERE Id = :f.req.Id].Status__c,
            'Cleanup failure must not reset the signed request'
        );
        System.assertEquals(
            1,
            [SELECT COUNT() FROM ContentDocument WHERE Id = :f.tempImage.ContentDocumentId],
            'Protected file must survive the failed cleanup'
        );
        System.assert(systemAudits(f.req.Id).isEmpty(), 'Cleanup failure is not a finalize failure');
    }

    // =========================================================================
    // buildVerificationBlockHtml (signing certificate)
    // =========================================================================

    @IsTest
    static void certificateShowsSnapshotIntegrityBrandingAndVerifyLink() {
        insert new DocGen_Settings__c(
            SetupOwnerId = UserInfo.getOrganizationId(),
            Experience_Site_Url__c = 'https://portwood-test.my.site.com/s',
            Company_Name__c = 'Acme Signing',
            Signature_Email_Brand_Color__c = '#123456'
        );
        DocGen_Signature_Request__c req = insertRequest(null, null, 'Sent');
        String snapHash = token('snapshot-body');
        req.Snapshot_Hash__c = snapHash;
        req.Snapshot_Taken_At__c = Datetime.newInstanceGmt(2026, 1, 2, 3, 4, 5);
        update req;
        String reqToken = [SELECT Secure_Token__c FROM DocGen_Signature_Request__c WHERE Id = :req.Id].Secure_Token__c;
        DocGen_Signer__c s = newSigner(req.Id, 'Cert Signer', 'Buyer', 'Signed', 1);
        insert s;

        Test.startTest();
        String html = DocGenSignatureService.buildVerificationBlockHtml(req.Id, new List<DocGen_Signer__c>{ s });
        Test.stopTest();

        System.assert(html.contains('Document frozen:'), 'Frozen timestamp row expected when Snapshot_Taken_At__c set');
        System.assert(html.contains('Snapshot hash:'), 'Snapshot hash row expected');
        System.assert(html.contains(snapHash), 'Snapshot hash value must be printed');
        System.assert(html.contains('border-top:3px solid #123456'), 'Brand color from settings must be applied');
        System.assert(html.contains('electronically signed using Acme Signing.'), 'Company name from settings');
        System.assert(
            html.contains(
                'Verify this document at: https://portwood-test.my.site.com' + verifyPagePath() + '?token=' + reqToken
            ),
            'Verify link must use the normalized site URL and the request secure token: ' + html
        );
        System.assert(!html.contains('Form Field Responses'), 'No form-field section without cert fields');
    }

    @IsTest
    static void certificateOmitsFrozenRowWithoutSnapshotTimestamp() {
        DocGen_Signature_Request__c req = insertRequest(null, null, 'Sent');
        req.Snapshot_Hash__c = token('hash-only');
        update req;
        DocGen_Signer__c s = newSigner(req.Id, 'No Time', null, 'Signed', 1);

        Test.startTest();
        String html = DocGenSignatureService.buildVerificationBlockHtml(req.Id, new List<DocGen_Signer__c>{ s });
        Test.stopTest();

        System.assert(html.contains('Snapshot hash:'), 'Hash row still rendered');
        System.assert(!html.contains('Document frozen:'), 'No frozen row without Snapshot_Taken_At__c');
        System.assert(html.contains('No Time'), 'Signer details still rendered');
        System.assert(html.contains('>Signer</span>'), 'Blank role is shown as the default Signer badge');
    }

    @IsTest
    static void certificateListsSingleSignerFormFieldResponses() {
        DocGen_Signature_Request__c req = insertRequest(null, null, 'Sent');
        DocGen_Signer__c s = newSigner(req.Id, 'Form Filler', 'Buyer', 'Signed', 1);
        s.Field_Data_Json__c = '{"agree":true,"company":"Acme <Co>","nolabel":null,"hidden":"top-secret","optin":"false"}';
        insert s;
        List<DocGenFieldWritebackService.FormFieldDef> defs = new List<DocGenFieldWritebackService.FormFieldDef>{
            fieldDef('agree', 'Agree to terms', 'checkbox', true),
            fieldDef('company', 'Company', 'text', true),
            fieldDef('nolabel', null, 'text', true),
            fieldDef('hidden', 'Hidden', 'text', false),
            fieldDef('optin', 'Opt in', 'checkbox', true),
            // On Certificate, but never given to the signer (e.g. its {?key} tag is not
            // placed), so it is not in their saved answers.
            fieldDef('unplaced', 'Unplaced', 'text', true)
        };

        Test.startTest();
        String html = DocGenSignatureService.buildVerificationBlockHtml(
            req.Id,
            new List<DocGen_Signer__c>{ s },
            defs,
            new Map<String, Object>()
        );
        Test.stopTest();

        System.assert(html.contains('Form Field Responses'), 'Form-field section expected');
        System.assert(html.contains('>Agree to terms:' + VALUE_CELL + 'Yes</td>'), 'Boolean true checkbox shows Yes');
        System.assert(html.contains('>Opt in:' + VALUE_CELL + 'No</td>'), 'String "false" checkbox shows No');
        System.assert(html.contains('>Company:' + VALUE_CELL + 'Acme &lt;Co&gt;</td>'), 'Text value HTML-escaped');
        System.assert(
            html.contains('>nolabel:' + VALUE_CELL + '</td>'),
            'Unlabelled field falls back to its key; blank answer renders blank'
        );
        System.assert(!html.contains('Unplaced:'), 'A field the signer was never given is not printed');
        System.assert(!html.contains('top-secret'), 'Fields not flagged listOnCertificate must not be printed');
        System.assert(!html.contains(FIELD_HEADER_PREFIX), 'Single signer: no per-signer sub-heading');
    }

    @IsTest
    static void certificateAttributesFormFieldsPerSigner() {
        DocGen_Signature_Request__c req = insertRequest(null, null, 'Sent');
        DocGen_Signer__c bob = newSigner(req.Id, 'Bob', 'Buyer', 'Signed', 1);
        bob.Field_Data_Json__c = '{"agree":"TRUE"}';
        DocGen_Signer__c quiet = newSigner(req.Id, 'Quiet Signer', 'Witness', 'Signed', 2);
        DocGen_Signer__c broken = newSigner(req.Id, 'Broken Json', 'Notary', 'Signed', 3);
        broken.Field_Data_Json__c = '{not json';
        DocGen_Signer__c carla = newSigner(req.Id, 'Carla', null, 'Signed', 4);
        carla.Field_Data_Json__c = '{"company":"Carla LLC"}';
        List<DocGen_Signer__c> signers = new List<DocGen_Signer__c>{ bob, quiet, broken, carla };
        insert signers;
        List<DocGenFieldWritebackService.FormFieldDef> defs = new List<DocGenFieldWritebackService.FormFieldDef>{
            fieldDef('agree', 'Agree to terms', 'checkbox', true),
            fieldDef('company', 'Company', 'text', true)
        };

        Test.startTest();
        String html = DocGenSignatureService.buildVerificationBlockHtml(req.Id, signers, defs, null);
        Test.stopTest();

        Integer bobIdx = html.indexOf(FIELD_HEADER_PREFIX + 'Bob (Buyer)</td></tr>');
        Integer carlaIdx = html.indexOf(FIELD_HEADER_PREFIX + 'Carla</td></tr>');
        System.assert(bobIdx > 0, 'Bob gets a sub-heading with his role: ' + html);
        System.assert(carlaIdx > bobIdx, 'Carla (no role) gets a plain sub-heading after Bob');
        System.assert(!html.contains(FIELD_HEADER_PREFIX + 'Quiet Signer'), 'Signer with no answers is skipped');
        System.assert(!html.contains(FIELD_HEADER_PREFIX + 'Broken Json'), 'Unparseable payload is skipped');
        String bobSection = html.substring(bobIdx, carlaIdx);
        System.assert(bobSection.contains('>Agree to terms:' + VALUE_CELL + 'Yes</td>'), 'Bob answered agree');
        System.assert(!bobSection.contains('Company:'), 'Only inputs the signer owns are listed under them');
        System.assert(
            html.substring(carlaIdx).contains('>Company:' + VALUE_CELL + 'Carla LLC</td>'),
            'Carla answered company'
        );
    }

    @IsTest
    static void certificateOmitsFormSectionWhenNothingToList() {
        DocGen_Signature_Request__c req = insertRequest(null, null, 'Sent');
        DocGen_Signer__c a = newSigner(req.Id, 'Alpha', 'A', 'Signed', 1);
        a.Field_Data_Json__c = '{"other":"x"}';
        DocGen_Signer__c b = newSigner(req.Id, 'Beta', 'B', 'Signed', 2);
        List<DocGen_Signer__c> signers = new List<DocGen_Signer__c>{ a, b };
        insert signers;

        Test.startTest();
        String unlisted = DocGenSignatureService.buildVerificationBlockHtml(
            req.Id,
            signers,
            new List<DocGenFieldWritebackService.FormFieldDef>{ fieldDef('other', 'Other', 'text', false) },
            null
        );
        String unanswered = DocGenSignatureService.buildVerificationBlockHtml(
            req.Id,
            signers,
            new List<DocGenFieldWritebackService.FormFieldDef>{ fieldDef('agree', 'Agree', 'checkbox', true) },
            null
        );
        // A single signer who was given no inputs (e.g. every {?key} tag removed from
        // the document) has no saved answers: no empty rows, no section.
        String singleNoInputs = DocGenSignatureService.buildVerificationBlockHtml(
            req.Id,
            new List<DocGen_Signer__c>{ b },
            new List<DocGenFieldWritebackService.FormFieldDef>{ fieldDef('agree', 'Agree', 'checkbox', true) },
            null
        );
        Test.stopTest();

        System.assert(!unlisted.contains('Form Field Responses'), 'No section when no field is listOnCertificate');
        System.assert(!unanswered.contains('Form Field Responses'), 'No section when no signer answered');
        System.assert(!singleNoInputs.contains('Form Field Responses'), 'No section for a signer given no inputs');
    }

    @IsTest
    static void certificateFailsClosedForUserWithoutPortwoodAccess() {
        DocGen_Signature_Request__c req = insertRequest(null, null, 'Sent');
        DocGen_Signer__c s = newSigner(req.Id, 'Some Signer', 'Buyer', 'Signed', 1);
        insert s;
        User noAccess = new User(
            Alias = 'noacc',
            Email = 'noaccess@example.test',
            EmailEncodingKey = 'UTF-8',
            LastName = 'NoAccess',
            LanguageLocaleKey = 'en_US',
            LocaleSidKey = 'en_US',
            TimeZoneSidKey = 'America/Los_Angeles',
            ProfileId = [SELECT Id FROM Profile WHERE Name = 'Standard User' LIMIT 1]
            .Id,
            Username = 'docgen.noaccess.' + System.now().getTime() + '@example.test'
        );
        insert noAccess;

        String message;
        Test.startTest();
        System.runAs(noAccess) {
            try {
                DocGenSignatureService.buildVerificationBlockHtml(req.Id, new List<DocGen_Signer__c>{ s });
            } catch (Exception e) {
                message = e.getMessage();
            }
        }
        Test.stopTest();

        System.assertNotEquals(null, message, 'A user without Portwood object access must not get a certificate');
        System.assert(message.contains('Insufficient access to read'), 'CRUD guard message expected: ' + message);
    }

    // The verify page carries the package namespace in an installed org
    // (/apex/portwoodglobal__DocGenVerify) and none in an unnamespaced one. Read the
    // prefix from an object's API name, independently of the code under test.
    private static String verifyPagePath() {
        String prefix = DocGen_Signature_Request__c.sObjectType.getDescribe()
            .getName()
            .removeEnd('DocGen_Signature_Request__c');
        return '/apex/' + prefix + 'DocGenVerify';
    }

    @IsTest
    static void buildVerifyUrlRejectsUnsafeInputs() {
        DocGen_Signature_Request__c req = insertRequest(null, null, 'Sent');
        String reqToken = [SELECT Secure_Token__c FROM DocGen_Signature_Request__c WHERE Id = :req.Id].Secure_Token__c;

        System.assertEquals(
            'https://verify.example.test' + verifyPagePath() + '?token=' + reqToken,
            DocGenSignatureService.buildVerifyUrl(req.Id, 'verify.example.test/'),
            'Scheme-less site URL is normalized to https and trailing slash removed'
        );
        System.assertEquals(null, DocGenSignatureService.buildVerifyUrl(null, 'https://verify.example.test'));
        System.assertEquals(null, DocGenSignatureService.buildVerifyUrl(req.Id, 'ftp://verify.example.test'));
        System.assertEquals(null, DocGenSignatureService.buildVerifyUrl(req.Id, 'https://x.test/<script>'));
        System.assertEquals(null, DocGenSignatureService.buildVerifyUrl(req.Id, ''));
    }

    // =========================================================================
    // Frozen snapshot (de)serialization
    // =========================================================================

    @IsTest
    static void frozenDocumentJsonRoundTrips() {
        Id templateId = UserInfo.getUserId();
        List<Map<String, Object>> outputs = new List<Map<String, Object>>{
            new Map<String, Object>{
                'templateType' => 'Word',
                'combinedDocumentXml' => '',
                'documentXml' => '<doc1/>',
                'docTitle' => 'One',
                'stylesXml' => '<styles/>'
            },
            new Map<String, Object>{ 'combinedDocumentXml' => '<doc2/>', 'relsXml' => '<rels/>' }
        };

        String frozenJson = DocGenSignatureService.buildFrozenDocumentJson(outputs, new List<Id>{ templateId });
        Map<String, Object> snap = (Map<String, Object>) JSON.deserializeUntyped(frozenJson);
        List<Object> docs = (List<Object>) snap.get('docs');
        Map<String, Object> d0 = (Map<String, Object>) docs[0];
        Map<String, Object> d1 = (Map<String, Object>) docs[1];
        System.assertEquals('Word', snap.get('templateType'), 'templateType taken from the first output');
        System.assertEquals('<doc1/>', d0.get('combinedDocumentXml'), 'Blank combined body falls back to documentXml');
        System.assertEquals(String.valueOf(templateId), d0.get('templateId'), 'templateId aligned by index');
        System.assertEquals(null, d1.get('templateId'), 'No templateId when the id list is shorter');

        List<Map<String, Object>> loaded = DocGenSignatureService.loadFrozenMergeData(frozenJson);
        System.assertEquals(2, loaded.size(), 'Both frozen documents load back');
        System.assertEquals('<doc1/>', loaded[0].get('documentXml'));
        System.assertEquals('<styles/>', loaded[0].get('stylesXml'));
        System.assertEquals('<rels/>', loaded[1].get('relsXml'));
        System.assertEquals('Word', loaded[1].get('templateType'), 'Snapshot templateType applied to every doc');
        System.assert(((Map<String, String>) loaded[0].get('pdfImageMap')).isEmpty(), 'Image map starts empty');

        System.assertEquals(
            null,
            DocGenSignatureService.buildFrozenDocumentJson(new List<Map<String, Object>>{ null }, null),
            'A missing merge output aborts the snapshot'
        );
    }

    @IsTest
    static void loadFrozenMergeDataToleratesMalformedSnapshots() {
        List<Map<String, Object>> mixed = DocGenSignatureService.loadFrozenMergeData(
            '{"templateType":"HTML","docs":["junk",{"combinedDocumentXml":"<p>ok</p>","docTitle":"T"}]}'
        );
        System.assertEquals(1, mixed.size(), 'Non-object doc entries are skipped');
        System.assertEquals('<p>ok</p>', mixed[0].get('documentXml'));
        System.assertEquals('T', mixed[0].get('docTitle'));
        System.assertEquals(null, DocGenSignatureService.loadFrozenMergeData('{"docs":"nope"}'), 'docs not a list');
        System.assertEquals(null, DocGenSignatureService.loadFrozenMergeData('{"docs":["a",1]}'), 'no usable docs');
        System.assertEquals(null, DocGenSignatureService.loadFrozenMergeData('[1,2]'), 'corrupt shape');
        System.assertEquals(null, DocGenSignatureService.loadFrozenMergeData(''), 'blank snapshot');
    }

    // =========================================================================
    // Naming, signer loop data, HTML placement stamping
    // =========================================================================

    @IsTest
    static void resolveSignedFileNameFallsBackWhenTitleFormatFails() {
        DocGen_Signature_Request__c req = new DocGen_Signature_Request__c(
            Document_Title_Format__c = '{Name} Final',
            Related_Record_Id__c = 'not-a-record-id'
        );
        System.assertEquals(
            'Fallback - Signed',
            DocGenSignatureService.resolveSignedFileName(req, 'Fallback - Signed'),
            'An unresolvable title format must keep the fallback name, not throw'
        );
    }

    @IsTest
    static void signerLoopDataHandlesEmptyInputs() {
        DocGen_Signature_Request__c req = insertRequest(null, null, 'Sent');
        System.assert(
            DocGenSignatureService.buildSignerLoopData(req.Id).isEmpty(),
            'A request without signers yields no {#Signatures} rows'
        );
        System.assert(
            DocGenSignatureService.buildPendingSignerLoopData(null).isEmpty(),
            'Null pending inputs yield no rows'
        );
    }

    @IsTest
    static void stampSignaturesInHtmlStampsOnlySignedPlacements() {
        List<DocGen_Signature_Placement__c> placements = new List<DocGen_Signature_Placement__c>{
            new DocGen_Signature_Placement__c(Status__c = 'Pending', Tag_Text__c = '[[A]]', Placement_Type__c = 'Full'),
            new DocGen_Signature_Placement__c(
                Status__c = 'Signed',
                Tag_Text__c = '[[B]]',
                Placement_Type__c = 'Full',
                Signed_Value__c = 'Zed <Z>'
            ),
            new DocGen_Signature_Placement__c(Status__c = 'Signed', Tag_Text__c = '[[C]]', Signed_Value__c = 'Custom'),
            new DocGen_Signature_Placement__c(Status__c = 'Signed', Tag_Text__c = '[[D]]')
        };
        String html = '<p>[[A]]</p><p>[[B]]</p><p>[[C]]</p><p>[[D]]</p>';

        String stamped = DocGenSignatureService.stampSignaturesInHtml(html, placements);

        System.assert(stamped.contains('<p>[[A]]</p>'), 'Pending placement must stay unstamped');
        System.assert(
            stamped.contains('<p>Electronically signed by Zed &lt;Z&gt; on '),
            'Full placement without Signed_At__c is stamped with the current time, HTML-escaped: ' + stamped
        );
        System.assert(stamped.contains('<p>Custom</p>'), 'Untyped placement renders its raw value');
        System.assert(stamped.contains('<p></p>'), 'Untyped placement without a value renders empty');
        System.assertEquals('', DocGenSignatureService.stampSignaturesInHtml('', placements), 'Blank HTML unchanged');
    }
    // =========================================================================
    // Signer loop dates, frozen snapshot loaders, certificate form-field defs
    // =========================================================================

    private static User portwoodAdmin() {
        User u;
        System.runAs(new User(Id = UserInfo.getUserId())) {
            Profile std = [SELECT Id FROM Profile WHERE Name = 'Standard User' WITH USER_MODE LIMIT 1];
            String uniq = 'dgsvca' + String.valueOf(Datetime.now().getTime());
            u = new User(
                Alias = 'dgsvca',
                Email = uniq + '@example.com',
                EmailEncodingKey = 'UTF-8',
                LastName = 'SignatureServiceAdmin',
                LanguageLocaleKey = 'en_US',
                LocaleSidKey = 'en_US',
                ProfileId = std.Id,
                TimeZoneSidKey = 'America/Los_Angeles',
                Username = uniq + '@example.com.portwood'
            );
            Database.insert(u, AccessLevel.SYSTEM_MODE);
            PermissionSet ps = [
                SELECT Id
                FROM PermissionSet
                WHERE Name IN ('DocGen_Admin', 'portwoodglobal__DocGen_Admin')
                WITH USER_MODE
                LIMIT 1
            ];
            Database.insert(
                new PermissionSetAssignment(AssigneeId = u.Id, PermissionSetId = ps.Id),
                AccessLevel.SYSTEM_MODE
            );
        }
        return u;
    }

    @IsTest
    static void signerLoopDataUsesAuditDatesAndSignerDatePlacements() {
        User admin = portwoodAdmin();
        List<Map<String, Object>> rows;
        Test.startTest();
        System.runAs(admin) {
            DocGen_Signature_Request__c req = new DocGen_Signature_Request__c(
                Signer_Name__c = 'Loop Signer',
                Signer_Email__c = 'loop@example.test',
                Status__c = 'In Progress'
            );
            Database.insert(req, AccessLevel.SYSTEM_MODE);
            DocGen_Signer__c signer = newSigner(req.Id, 'Loop Signer', 'Buyer', 'Signed', 1);
            Database.insert(signer, AccessLevel.SYSTEM_MODE);
            Database.insert(
                new DocGen_Signature_Audit__c(
                    Signature_Request__c = req.Id,
                    Signer__c = signer.Id,
                    Signer_Name__c = 'Loop Signer',
                    Signer_Email__c = 'loop@example.test',
                    Signed_Date__c = Datetime.newInstanceGmt(2026, 3, 4, 12, 0, 0)
                ),
                AccessLevel.SYSTEM_MODE
            );
            Database.insert(
                new List<DocGen_Signature_Placement__c>{
                    new DocGen_Signature_Placement__c(
                        Signature_Request__c = req.Id,
                        Signer__c = signer.Id,
                        Placement_Type__c = 'Date',
                        Signed_Value__c = '04/03/2026',
                        Date_Format__c = 'dd/MM/yyyy',
                        Sequence_Order__c = 1
                    ),
                    new DocGen_Signature_Placement__c(
                        Signature_Request__c = req.Id,
                        Signer__c = signer.Id,
                        Placement_Type__c = 'Date',
                        Signed_Value__c = 'March 4, 2026',
                        Sequence_Order__c = 2
                    )
                },
                AccessLevel.SYSTEM_MODE
            );
            rows = DocGenSignatureService.buildSignerLoopData(req.Id);
        }
        Test.stopTest();

        System.assertEquals(1, rows.size(), 'One row per signer');
        System.assertEquals(
            'March 4, 2026',
            rows[0].get('SignedDate'),
            'The default-format Date placement wins over a locale-formatted one'
        );
    }

    @IsTest
    static void frozenSnapshotLoadsFromContentVersionAndLegacyField() {
        User admin = portwoodAdmin();
        List<Map<String, Object>> fromNullCv;
        List<Map<String, Object>> fromCv;
        List<Map<String, Object>> viaRequestCv;
        List<Map<String, Object>> viaLegacyField;
        Test.startTest();
        System.runAs(admin) {
            String frozenJson = DocGenSignatureService.buildFrozenDocumentJson(
                new List<Map<String, Object>>{
                    new Map<String, Object>{
                        'combinedDocumentXml' => '<w:body><w:p/></w:body>',
                        'templateType' => 'Word',
                        'docTitle' => 'Frozen Agreement'
                    }
                },
                new List<Id>()
            );
            Id cvId = DocGenSignatureService.saveFrozenSnapshotCv(frozenJson);
            fromNullCv = DocGenSignatureService.loadFrozenMergeDataFromCv(null);
            fromCv = DocGenSignatureService.loadFrozenMergeDataFromCv(cvId);
            viaRequestCv = DocGenSignatureService.resolveFrozenMergeData(
                new DocGen_Signature_Request__c(Frozen_Document_CV_Id__c = String.valueOf(cvId))
            );
            viaLegacyField = DocGenSignatureService.resolveFrozenMergeData(
                new DocGen_Signature_Request__c(Frozen_Document__c = frozenJson)
            );
        }
        Test.stopTest();

        System.assertEquals(null, fromNullCv, 'No snapshot CV means no frozen data');
        System.assertEquals(1, fromCv.size(), 'The snapshot CV holds one document');
        System.assertEquals('Frozen Agreement', fromCv[0].get('docTitle'));
        System.assertEquals(1, viaRequestCv.size(), 'The request resolves its snapshot CV');
        System.assertEquals(1, viaLegacyField.size(), 'Older requests fall back to the inline field');
    }

    @IsTest
    static void certificateFieldDefsComeFromSnapshotThenTemplate() {
        User admin = portwoodAdmin();
        String cfg = '{"formFields":[{"key":"po","label":"PO Number","type":"text","listOnCertificate":true}]}';
        List<DocGenFieldWritebackService.FormFieldDef> noTemplate;
        List<DocGenFieldWritebackService.FormFieldDef> fromSnapshot;
        List<DocGenFieldWritebackService.FormFieldDef> fromTemplate;
        Test.startTest();
        System.runAs(admin) {
            DocGen_Template__c tpl = new DocGen_Template__c(
                Name = 'Cert Fields Template',
                Type__c = 'Word',
                Base_Object_API__c = 'Account',
                Form_Fields_Config__c = cfg
            );
            Database.insert(tpl, AccessLevel.SYSTEM_MODE);
            DocGen_Signature_Request__c withSnapshot = new DocGen_Signature_Request__c(
                Status__c = 'In Progress',
                Form_Fields_Snapshot__c = cfg
            );
            DocGen_Signature_Request__c withoutSnapshot = new DocGen_Signature_Request__c(Status__c = 'In Progress');
            Database.insert(
                new List<DocGen_Signature_Request__c>{ withSnapshot, withoutSnapshot },
                AccessLevel.SYSTEM_MODE
            );
            noTemplate = DocGenSignatureService.loadCertFieldDefs(withSnapshot.Id, null);
            fromSnapshot = DocGenSignatureService.loadCertFieldDefs(withSnapshot.Id, tpl.Id);
            fromTemplate = DocGenSignatureService.loadCertFieldDefs(withoutSnapshot.Id, tpl.Id);
        }
        Test.stopTest();

        System.assertEquals(0, noTemplate.size(), 'No template means no certificate fields');
        System.assertEquals(1, fromSnapshot.size(), 'The send-time snapshot is used first');
        System.assertEquals('po', fromSnapshot[0].key);
        System.assertEquals(1, fromTemplate.size(), 'Without a snapshot the template config is used');
    }
}
