// CxSAST: Test class — SOQL/DML findings are test data operations, not production code paths
@IsTest
private class DocGenSignatureControllerCoverageTest {
    private static final String PDF_B64 = EncodingUtil.base64Encode(Blob.valueOf('%PDF-1.4 coverage test'));

    @TestSetup
    static void setup() {
        TestDataFactory.createStandardTestData();
    }

    // =========================================================================
    // Helpers
    // =========================================================================

    private static String tok(String seed) {
        return EncodingUtil.convertToHex(Crypto.generateDigest('SHA-256', Blob.valueOf('cov-' + seed)));
    }

    private static Account acct() {
        return TestDataFactory.getTestAccount();
    }

    private static DocGen_Signature_Request__c buildRequest(String reqToken, Datetime expiresAt) {
        return new DocGen_Signature_Request__c(
            Signer_Name__c = 'Coverage Signer',
            Signer_Email__c = 'coverage@example.com',
            Related_Record_Id__c = acct().Id,
            Secure_Token__c = reqToken,
            Status__c = 'Sent',
            Expires_At__c = expiresAt
        );
    }

    private static DocGen_Signature_Request__c insertRequest(DocGen_Signature_Request__c req) {
        Database.insert(req, AccessLevel.SYSTEM_MODE);
        return req;
    }

    private static DocGen_Signer__c insertSigner(
        Id requestId,
        String token,
        String status,
        Integer sortOrder,
        Boolean verified
    ) {
        DocGen_Signer__c s = new DocGen_Signer__c(
            Signature_Request__c = requestId,
            Signer_Name__c = 'Signer ' + sortOrder,
            Signer_Email__c = 'signer' + sortOrder + '@example.com',
            Role_Name__c = 'Role ' + sortOrder,
            Secure_Token__c = token,
            Status__c = status,
            Sort_Order__c = sortOrder,
            PIN_Verified_At__c = verified ? System.now() : null
        );
        Database.insert(s, AccessLevel.SYSTEM_MODE);
        return s;
    }

    private static ContentVersion insertCv(String title, String path, Blob data) {
        ContentVersion cv = new ContentVersion(Title = title, PathOnClient = path, VersionData = data);
        insert cv;
        return [SELECT Id, ContentDocumentId, Title FROM ContentVersion WHERE Id = :cv.Id];
    }

    /** Returns the Id of a ContentVersion that no longer exists. */
    private static Id deletedCvId() {
        ContentVersion cv = insertCv('Gone', 'gone.png', Blob.valueOf('gone'));
        delete [SELECT Id FROM ContentDocument WHERE Id = :cv.ContentDocumentId];
        return cv.Id;
    }

    private static Blob buildDocx(String bodyText, String relsBody, Blob image) {
        Compression.ZipWriter zw = new Compression.ZipWriter();
        zw.addEntry(
            '[Content_Types].xml',
            Blob.valueOf(
                '<?xml version="1.0" encoding="UTF-8" standalone="yes"?>' +
                    '<Types xmlns="http://schemas.openxmlformats.org/package/2006/content-types">' +
                    '<Default Extension="xml" ContentType="application/xml"/></Types>'
            )
        );
        zw.addEntry(
            'word/_rels/document.xml.rels',
            Blob.valueOf(
                '<?xml version="1.0" encoding="UTF-8" standalone="yes"?>' +
                    '<Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships">' +
                    relsBody
            )
        );
        zw.addEntry(
            'word/document.xml',
            Blob.valueOf(
                '<?xml version="1.0" encoding="UTF-8" standalone="yes"?>' +
                    '<w:document xmlns:w="http://schemas.openxmlformats.org/wordprocessingml/2006/main" ' +
                    'xmlns:r="http://schemas.openxmlformats.org/officeDocument/2006/relationships">' +
                    '<w:body><w:p><w:r><w:t>' +
                    bodyText +
                    '</w:t></w:r></w:p></w:body></w:document>'
            )
        );
        if (image != null) {
            zw.addEntry('word/media/image1.png', image);
        }
        return zw.getArchive();
    }

    /**
     * AuraHandledException.getMessage() returns the generic "Script-thrown exception" in
     * Apex tests, so the guest-facing text is not observable here. Instead assert the
     * exception type and return the DocGenSignatureController method that threw it
     * (top stack frame), which pins the guard that rejected the call.
     */
    private static String expectAuraError(String label, Exception e) {
        System.assert(e instanceof AuraHandledException, label + ': expected AuraHandledException, got ' + e);
        String top = e.getStackTraceString().split('\n')[0];
        System.assert(top.contains('DocGenSignatureController.'), label + ': unexpected thrower ' + top);
        return top.substringBefore(':').substringAfterLast('.');
    }

    // =========================================================================
    // Legacy single-signer stamping (stampLegacySignerAndSavePdf + saveSignedDocument)
    // =========================================================================

    @IsTest
    static void legacyStampSavesSignedPdfToRecordAndWritesAudit() {
        ContentVersion source = insertCv('Legacy Lease', 'lease.docx', Blob.valueOf('legacy source'));
        String token = tok('legacy-stamp');
        DocGen_Signature_Request__c req = buildRequest(token, System.now().addDays(2));
        req.Source_Document_Id__c = source.Id;
        insertRequest(req);

        Test.startTest();
        DocGenSignatureController.saveLegacySignature(token, 'Jane Legacy');
        Map<String, String> res = DocGenSignatureController.stampAndReturnSource(token, null);
        Test.stopTest();

        System.assertEquals('complete', res.get('status'), 'Legacy stamp should report completion');
        System.assertEquals('Legacy Lease - Signed', res.get('title'), 'Title derives from the source document');

        DocGen_Signature_Request__c after = [
            SELECT Status__c, Signature_Data__c
            FROM DocGen_Signature_Request__c
            WHERE Id = :req.Id
        ];
        System.assertEquals('Signed', after.Status__c, 'Request must be marked Signed');
        System.assertEquals(null, after.Signature_Data__c, 'Typed name cache must be cleared');

        List<DocGen_Signature_Audit__c> audits = [
            SELECT IP_Address__c, Document_Hash_SHA256__c, Signer_Name__c
            FROM DocGen_Signature_Audit__c
            WHERE Signature_Request__c = :req.Id
        ];
        System.assertEquals(1, audits.size(), 'One server-side audit row expected');
        System.assertEquals('Server-Side', audits[0].IP_Address__c, 'Server-side stamping audit IP');
        System.assertEquals(64, audits[0].Document_Hash_SHA256__c.length(), 'SHA-256 hex hash recorded');
        System.assertEquals('Coverage Signer', audits[0].Signer_Name__c, 'Signer name copied from request');

        Id accId = acct().Id;
        Boolean found = false;
        for (ContentDocumentLink l : [
            SELECT ContentDocument.Title
            FROM ContentDocumentLink
            WHERE LinkedEntityId = :accId
        ]) {
            if (l.ContentDocument.Title == 'Legacy Lease - Signed') {
                found = true;
            }
        }
        System.assert(found, 'Signed PDF must be attached to the related record');
    }

    // =========================================================================
    // fetchDocumentData — live preview + legacy DOCX conversion
    // =========================================================================

    @IsTest
    static void fetchDocumentDataRendersLiveWordPreviewWhenNoCache() {
        TestDataFactory.attachRealDocxToTestTemplate();
        DocGen_Template__c tpl = TestDataFactory.getTestTemplate();
        DocGen_Signature_Request__c req = buildRequest(null, System.now().addDays(2));
        req.Template__c = tpl.Id;
        insertRequest(req);
        String token = tok('word-live');
        insertSigner(req.Id, token, 'Pending', 1, true);

        Test.startTest();
        DocGenSignatureController.SignatureInitResponse res = DocGenSignatureController.fetchDocumentData(token);
        Test.stopTest();

        System.assertEquals(true, res.isValid, 'Token should be valid');
        System.assertNotEquals(null, res.templateBase64, 'Live preview HTML expected');
        System.assert(
            !res.templateBase64.contains('Document preview unavailable'),
            'Live Word merge should succeed: ' + res.templateBase64.left(300)
        );
        System.assert(res.templateBase64.contains('DocGen Test Account'), 'Merged record name should appear');
    }

    @IsTest
    static void fetchDocumentDataRendersLiveHtmlPreviewWhenNoCache() {
        DocGen_Template__c tmpl = new DocGen_Template__c(
            Name = 'Coverage HTML Template',
            Base_Object_API__c = 'Account',
            Query_Config__c = 'Name, Industry',
            Type__c = 'HTML',
            Output_Format__c = 'PDF'
        );
        insert tmpl;
        ContentVersion bodyCv = new ContentVersion(
            Title = 'Coverage HTML Body',
            PathOnClient = 'template.html',
            VersionData = Blob.valueOf('<html><body><p>Hello {Name}</p></body></html>'),
            FirstPublishLocationId = tmpl.Id
        );
        insert bodyCv;
        insert new DocGen_Template_Version__c(
            Template__c = tmpl.Id,
            Is_Active__c = true,
            Content_Version_Id__c = bodyCv.Id
        );
        DocGen_Signature_Request__c req = buildRequest(null, System.now().addDays(2));
        req.Template__c = tmpl.Id;
        insertRequest(req);
        String token = tok('html-live');
        insertSigner(req.Id, token, 'Pending', 1, true);

        Test.startTest();
        DocGenSignatureController.SignatureInitResponse res = DocGenSignatureController.fetchDocumentData(token);
        Test.stopTest();

        System.assertEquals(true, res.isValid, 'Token should be valid');
        System.assert(
            res.templateBase64 != null && res.templateBase64.contains('Hello DocGen Test Account'),
            'HTML template should merge live: ' + res.templateBase64
        );
    }

    @IsTest
    static void fetchDocumentDataConvertsLegacyDocxAndReusesPublicLink() {
        Blob docx = buildDocx(
            'Legacy Body Text',
            '<Relationship Id="rId1" Target="media/image1.png"/></Relationships>',
            Blob.valueOf('png-bytes')
        );
        ContentVersion source = insertCv('Legacy Docx', 'legacy.docx', docx);
        String token = tok('legacy-docx');
        DocGen_Signature_Request__c req = buildRequest(token, System.now().addDays(2));
        req.Source_Document_Id__c = source.Id;
        insertRequest(req);

        Test.startTest();
        DocGenSignatureController.SignatureInitResponse first = DocGenSignatureController.fetchDocumentData(token);
        DocGenSignatureController.SignatureInitResponse second = DocGenSignatureController.validateToken(token);
        Test.stopTest();

        System.assertEquals(true, first.isValid, 'Legacy token should be valid');
        System.assert(
            first.templateBase64 != null && first.templateBase64.contains('Legacy Body Text'),
            'DOCX body should be converted to HTML: ' + first.templateBase64
        );
        System.assertNotEquals(null, first.documentUrl, 'First validation creates a public preview link');
        System.assertEquals(first.documentUrl, second.documentUrl, 'Existing distribution must be reused');
        System.assertEquals(
            1,
            [SELECT COUNT() FROM ContentDistribution WHERE ContentVersionId = :source.Id],
            'No duplicate distribution created'
        );
    }

    @IsTest
    static void extractDocxPartsSkipsMalformedRelationships() {
        Blob png = Blob.valueOf('image-bytes');
        String rels =
            '<Relationship Id="rId1" Target="media/image1.png"/>' +
            '<Relationship Target="media/orphan.png"/>' +
            '<Relationship Id="rIdBroken/>' +
            '<Relationship Id="rIdOpen" Target="media/image1.png"';
        Blob docx = buildDocx('Malformed Rels Body', rels, png);

        Test.startTest();
        Map<String, Object> parts = DocGenSignatureController.extractDocxParts(docx);
        Test.stopTest();

        Map<String, String> images = (Map<String, String>) parts.get('imagesByRelId');
        System.assertEquals(1, images.size(), 'Only the well-formed relationship resolves: ' + images.keySet());
        System.assertEquals(EncodingUtil.base64Encode(png), images.get('rId1'), 'Image bytes keyed by relId');
        System.assert(
            ((String) parts.get('documentXml')).contains('Malformed Rels Body'),
            'document.xml must still be extracted'
        );
    }

    // =========================================================================
    // Expired links — every signer endpoint must refuse
    // =========================================================================

    @IsTest
    static void expiredLinkIsRejectedByEverySignerEndpoint() {
        DocGen_Signature_Request__c req = insertRequest(buildRequest(null, System.now().addHours(-1)));
        String token = tok('expired-signer');
        DocGen_Signer__c signer = insertSigner(req.Id, token, 'Viewed', 1, true);
        String expired = 'This signature link has expired.';

        Test.startTest();
        Map<String, Object> pin = DocGenSignatureController.sendPin(token, 'signer1@example.com');
        System.assertEquals(false, pin.get('success'), 'sendPin must fail on an expired link');
        System.assertEquals(expired, pin.get('message'), 'sendPin expiry message');

        Map<String, Object> decline = DocGenSignatureController.declineSignature(token, 'no', null, null);
        System.assertEquals(false, decline.get('success'), 'decline must fail on an expired link');
        System.assertEquals(expired, decline.get('message'), 'decline expiry message');

        Map<String, String> img = DocGenSignatureController.getImageBase64(token, '068000000000000AAA');
        System.assertEquals('Invalid or expired token', img.get('error'), 'image fetch must fail when expired');

        try {
            DocGenSignatureController.saveSignature(token, 'Name', true, null, null, null);
            System.assert(false, 'saveSignature should throw');
        } catch (Exception e) {
            System.assertEquals('saveSignature', expectAuraError('saveSignature', e), 'expiry guard in saveSignature');
        }
        try {
            DocGenSignatureController.savePdfSignature(token, 'Name', true, null, null, null);
            System.assert(false, 'savePdfSignature should throw');
        } catch (Exception e) {
            System.assertEquals(
                'savePdfSignature',
                expectAuraError('savePdfSignature', e),
                'expiry guard in savePdfSignature'
            );
        }
        try {
            DocGenSignatureController.saveCompositedSignedPdf(token, PDF_B64, true, null, null, null);
            System.assert(false, 'saveCompositedSignedPdf should throw');
        } catch (Exception e) {
            System.assertEquals(
                'saveCompositedSignedPdf',
                expectAuraError('saveCompositedSignedPdf', e),
                'expiry guard in saveCompositedSignedPdf'
            );
        }
        try {
            DocGenSignatureController.getSignerPlacements(token);
            System.assert(false, 'getSignerPlacements should throw');
        } catch (Exception e) {
            System.assertEquals(
                'getSignerPlacements',
                expectAuraError('getSignerPlacements', e),
                'expiry guard in getSignerPlacements'
            );
        }
        try {
            DocGenSignatureController.signPlacement(token, null, 'x');
            System.assert(false, 'signPlacement should throw');
        } catch (Exception e) {
            System.assertEquals('signPlacement', expectAuraError('signPlacement', e), 'expiry guard in signPlacement');
        }
        Test.stopTest();

        DocGen_Signer__c after = [SELECT Status__c, PIN_Hash__c FROM DocGen_Signer__c WHERE Id = :signer.Id];
        System.assertEquals('Viewed', after.Status__c, 'Expired signer status must be untouched');
        System.assertEquals(null, after.PIN_Hash__c, 'No PIN may be issued for an expired link');
    }

    @IsTest
    static void expiredLegacyRequestTokenIsInvalid() {
        String token = tok('legacy-expired');
        DocGen_Signature_Request__c req = insertRequest(buildRequest(token, System.now().addHours(-2)));

        Test.startTest();
        DocGenSignatureController.SignatureInitResponse res = DocGenSignatureController.validateToken(token);
        Test.stopTest();

        System.assertEquals(false, res.isValid, 'Expired legacy link must be invalid');
        System.assertEquals('This signature link has expired. Please request a new one.', res.errorMessage);
        System.assertEquals(
            'Sent',
            [SELECT Status__c FROM DocGen_Signature_Request__c WHERE Id = :req.Id].Status__c,
            'Expired request must not be flipped to Viewed'
        );
    }

    // =========================================================================
    // Terminal signer states + input validation
    // =========================================================================

    @IsTest
    static void signedOrDeclinedSignersCannotActAgain() {
        DocGen_Signature_Request__c req = insertRequest(buildRequest(null, System.now().addDays(2)));
        String signedTok = tok('already-signed');
        String declinedTok = tok('already-declined');
        insertSigner(req.Id, signedTok, 'Signed', 1, true);
        DocGen_Signer__c declined = insertSigner(req.Id, declinedTok, 'Declined', 2, true);

        Test.startTest();
        Map<String, Object> again = DocGenSignatureController.declineSignature(declinedTok, 'again', null, null);
        try {
            DocGenSignatureController.savePdfSignature(signedTok, 'Name', true, null, null, null);
            System.assert(false, 'savePdfSignature should throw');
        } catch (Exception e) {
            System.assertEquals('savePdfSignature', expectAuraError('savePdf', e), 'already-signed guard');
        }
        try {
            DocGenSignatureController.saveCompositedSignedPdf(signedTok, PDF_B64, true, null, null, null);
            System.assert(false, 'saveCompositedSignedPdf should throw');
        } catch (Exception e) {
            System.assertEquals('saveCompositedSignedPdf', expectAuraError('composited', e), 'already-signed guard');
        }
        Test.stopTest();

        System.assertEquals(false, again.get('success'), 'Second decline must fail');
        System.assertEquals('You have already declined this request.', again.get('message'));
        System.assertEquals(
            0,
            [SELECT COUNT() FROM DocGen_Signature_Audit__c WHERE Signer__c = :declined.Id],
            'No duplicate decline audit'
        );
    }

    @IsTest
    static void saveEndpointsRejectBadInputAndUnknownTokens() {
        DocGen_Signature_Request__c req = insertRequest(buildRequest(null, System.now().addDays(2)));
        String token = tok('input-validation');
        insertSigner(req.Id, token, 'Viewed', 1, true);
        String unknown = tok('nobody-has-this-token');

        Map<String, String> expectations = new Map<String, String>();
        Test.startTest();
        try {
            DocGenSignatureController.savePdfSignature(token, '  ', true, null, null, null);
        } catch (Exception e) {
            expectations.put('blankName', expectAuraError('blankName', e));
        }
        try {
            DocGenSignatureController.saveCompositedSignedPdf(token, '', true, null, null, null);
        } catch (Exception e) {
            expectations.put('blankPdf', expectAuraError('blankPdf', e));
        }
        try {
            DocGenSignatureController.saveCompositedSignedPdf(token, PDF_B64, false, null, null, null);
        } catch (Exception e) {
            expectations.put('noConsent', expectAuraError('noConsent', e));
        }
        try {
            DocGenSignatureController.signPlacement('short', null, 'x');
        } catch (Exception e) {
            expectations.put('badToken', expectAuraError('badToken', e));
        }
        try {
            DocGenSignatureController.savePdfSignature(unknown, 'Name', true, null, null, null);
        } catch (Exception e) {
            expectations.put('pdfUnknown', expectAuraError('pdfUnknown', e));
        }
        try {
            DocGenSignatureController.saveCompositedSignedPdf(unknown, PDF_B64, true, null, null, null);
        } catch (Exception e) {
            expectations.put('compositedUnknown', expectAuraError('compositedUnknown', e));
        }
        try {
            DocGenSignatureController.getSignatureCertificate(unknown);
        } catch (Exception e) {
            expectations.put('certUnknown', expectAuraError('certUnknown', e));
        }
        try {
            DocGenSignatureController.savePreparedSignedPdf('not-a-token', PDF_B64, true, null, null, null, 1);
        } catch (Exception e) {
            expectations.put('preparedBadToken', expectAuraError('preparedBadToken', e));
        }
        Test.stopTest();

        System.assertEquals('savePdfSignature', expectations.get('blankName'));
        System.assertEquals('saveCompositedSignedPdf', expectations.get('blankPdf'));
        System.assertEquals('saveCompositedSignedPdf', expectations.get('noConsent'));
        System.assertEquals('signPlacement', expectations.get('badToken'));
        System.assertEquals('savePdfSignature', expectations.get('pdfUnknown'));
        System.assertEquals('saveCompositedSignedPdf', expectations.get('compositedUnknown'));
        System.assertEquals('getSignatureCertificate', expectations.get('certUnknown'));
        System.assertEquals('assertPreparedPdfSigner', expectations.get('preparedBadToken'));
        System.assertEquals(
            0,
            [SELECT COUNT() FROM DocGen_Signature_Audit__c WHERE Signature_Request__c = :req.Id],
            'Rejected saves must not write audits'
        );
    }

    @IsTest
    static void compositedSaveRequiresEmailVerification() {
        DocGen_Signature_Request__c base = buildRequest(null, System.now().addDays(2));
        base.Require_Email_Verification__c = true;
        DocGen_Signature_Request__c req = insertRequest(base);
        String token = tok('unverified');
        DocGen_Signer__c signer = insertSigner(req.Id, token, 'Viewed', 1, false);

        Test.startTest();
        String msg;
        try {
            DocGenSignatureController.saveCompositedSignedPdf(token, PDF_B64, true, null, null, null);
        } catch (Exception e) {
            msg = expectAuraError('unverified', e);
        }
        Test.stopTest();

        System.assertEquals('saveCompositedSignedPdf', msg, 'verification guard rejected the save');
        System.assertEquals('Viewed', [SELECT Status__c FROM DocGen_Signer__c WHERE Id = :signer.Id].Status__c);
    }

    @IsTest
    static void signPlacementRequiresAValueForNonDateFields() {
        DocGen_Signature_Request__c req = insertRequest(buildRequest(null, System.now().addDays(2)));
        String token = tok('blank-placement');
        DocGen_Signer__c signer = insertSigner(req.Id, token, 'Viewed', 1, true);
        DocGen_Signature_Placement__c plc = new DocGen_Signature_Placement__c(
            Signer__c = signer.Id,
            Signature_Request__c = req.Id,
            Document_Index__c = 0,
            Sequence_Order__c = 1,
            Placement_Type__c = 'Full',
            Status__c = 'Pending',
            Tag_Text__c = '@@SIG-0@@'
        );
        insert plc;

        Test.startTest();
        String msg;
        try {
            DocGenSignatureController.signPlacement(token, plc.Id, '');
        } catch (Exception e) {
            msg = expectAuraError('blank value', e);
        }
        Test.stopTest();

        System.assertEquals('signPlacement', msg, 'blank-value guard rejected the placement');
        System.assertEquals(
            'Pending',
            [SELECT Status__c FROM DocGen_Signature_Placement__c WHERE Id = :plc.Id].Status__c,
            'Placement must stay pending'
        );
    }

    @IsTest
    static void savePdfSignatureReportsRemainingSigners() {
        DocGen_Signature_Request__c req = insertRequest(buildRequest(null, System.now().addDays(2)));
        String firstTok = tok('pdf-first');
        DocGen_Signer__c first = insertSigner(req.Id, firstTok, 'Viewed', 1, true);
        insertSigner(req.Id, tok('pdf-second'), 'Pending', 2, false);

        Test.startTest();
        DocGenSignatureController.SavePdfSignatureResult res = DocGenSignatureController.savePdfSignature(
            firstTok,
            'First Signer',
            true,
            '198.51.100.20',
            'UnitTest UA',
            null
        );
        Test.stopTest();

        System.assertEquals(true, res.success, 'First signer save succeeds');
        System.assertEquals(false, res.isComplete, 'Envelope is not complete');
        System.assertEquals(1, res.remaining, 'One signer remains');
        System.assertEquals('Signed', [SELECT Status__c FROM DocGen_Signer__c WHERE Id = :first.Id].Status__c);
        System.assertEquals(
            'In Progress',
            [SELECT Status__c FROM DocGen_Signature_Request__c WHERE Id = :req.Id].Status__c
        );
        DocGen_Signature_Audit__c audit = [
            SELECT IP_Address__c, Verification_Method__c
            FROM DocGen_Signature_Audit__c
            WHERE Signer__c = :first.Id
        ];
        System.assertEquals('198.51.100.20', audit.IP_Address__c, 'Client IP used when server has none');
        System.assertEquals('Email PIN', audit.Verification_Method__c);
    }

    // =========================================================================
    // Branding + PIN email
    // =========================================================================

    @IsTest
    static void validateTokenAppliesActiveBrandAndCountsSignedSiblings() {
        DocGen_Brand__c brand = new DocGen_Brand__c(
            Name = 'Coverage Brand',
            Is_Active__c = true,
            Company_Name__c = 'Acme Signing Co',
            Brand_Color__c = '#123456',
            Logo_Url__c = 'https://example.com/logo.png',
            Footer_Text__c = 'Acme footer'
        );
        insert brand;
        DocGen_Signature_Request__c base = buildRequest(null, System.now().addDays(2));
        base.Brand__c = brand.Id;
        DocGen_Signature_Request__c req = insertRequest(base);
        insertSigner(req.Id, tok('brand-first'), 'Signed', 1, true);
        String token = tok('brand-second');
        insertSigner(req.Id, token, 'Pending', 2, false);

        Test.startTest();
        DocGenSignatureController.SignatureInitResponse res = DocGenSignatureController.validateToken(token);
        Test.stopTest();

        System.assertEquals(true, res.isValid, 'Second signer token valid');
        System.assertEquals('Acme Signing Co', res.brandName);
        System.assertEquals('#123456', res.brandColor);
        System.assertEquals('https://example.com/logo.png', res.brandLogoUrl, 'Falls back to Logo_Url__c');
        System.assertEquals('Acme footer', res.brandFooterText);
        System.assertEquals(2, res.totalSigners);
        System.assertEquals(1, res.signedCount, 'Already-signed sibling is counted');
    }

    @IsTest
    static void sendPinReportsFailureWhenBrandSenderAddressIsUnusable() {
        DocGen_Brand__c brand = new DocGen_Brand__c(
            Name = 'Bad OWA Brand',
            Is_Active__c = true,
            OWA_Id__c = '0D2000000000001AAA'
        );
        insert brand;
        DocGen_Signature_Request__c base = buildRequest(null, System.now().addDays(2));
        base.Brand__c = brand.Id;
        DocGen_Signature_Request__c req = insertRequest(base);
        String token = tok('owa-pin');
        insertSigner(req.Id, token, 'Viewed', 1, false);

        Test.startTest();
        Map<String, Object> res = DocGenSignatureController.sendPin(token, 'SIGNER1@example.com');
        Test.stopTest();

        System.assertEquals(false, res.get('success'), 'Unusable sender address must surface as failure');
        System.assertEquals(
            'Failed to send verification email. Please contact the sender.',
            res.get('message'),
            'Generic failure message shown to signer'
        );
    }

    // =========================================================================
    // getImageBase64 / getSourcePdfBase64
    // =========================================================================

    @IsTest
    static void getImageBase64ReturnsMimeTypeByExtensionAndHandlesMissingFile() {
        ContentVersion jpg = insertCv('Photo', 'photo.jpg', Blob.valueOf('jpg'));
        ContentVersion gif = insertCv('Anim', 'anim.gif', Blob.valueOf('gif'));
        ContentVersion svg = insertCv('Vector', 'vector.svg', Blob.valueOf('<svg/>'));
        Id missing = deletedCvId();
        Map<String, Id> cvByExt = new Map<String, Id>{
            'jpg' => jpg.Id,
            'gif' => gif.Id,
            'svg' => svg.Id,
            'missing' => missing
        };
        Map<String, String> tokenByExt = new Map<String, String>();
        for (String ext : cvByExt.keySet()) {
            DocGen_Signature_Request__c base = buildRequest(null, System.now().addDays(2));
            base.Source_Document_Id__c = cvByExt.get(ext);
            DocGen_Signature_Request__c req = insertRequest(base);
            String token = tok('img-' + ext);
            insertSigner(req.Id, token, 'Viewed', 1, true);
            tokenByExt.put(ext, token);
        }

        Test.startTest();
        Map<String, String> jpgRes = DocGenSignatureController.getImageBase64(tokenByExt.get('jpg'), jpg.Id);
        Map<String, String> gifRes = DocGenSignatureController.getImageBase64(tokenByExt.get('gif'), gif.Id);
        Map<String, String> svgRes = DocGenSignatureController.getImageBase64(tokenByExt.get('svg'), svg.Id);
        Map<String, String> missingRes = DocGenSignatureController.getImageBase64(
            tokenByExt.get('missing'),
            String.valueOf(missing)
        );
        Test.stopTest();

        System.assertEquals('image/jpeg', jpgRes.get('mimeType'));
        System.assertEquals(EncodingUtil.base64Encode(Blob.valueOf('jpg')), jpgRes.get('base64'));
        System.assertEquals('image/gif', gifRes.get('mimeType'));
        System.assertEquals('image/svg+xml', svgRes.get('mimeType'));
        System.assertEquals('Image not found', missingRes.get('error'), 'Deleted file reports not found');
        System.assertEquals(null, missingRes.get('base64'));
    }

    @IsTest
    static void getSourcePdfBase64HandlesMissingAndPreparedDocuments() {
        DocGen_Signature_Request__c noSource = insertRequest(buildRequest(null, System.now().addDays(2)));
        String noSourceTok = tok('src-none');
        insertSigner(noSource.Id, noSourceTok, 'Viewed', 1, true);

        DocGen_Signature_Request__c goneBase = buildRequest(null, System.now().addDays(2));
        goneBase.Source_Document_Id__c = deletedCvId();
        DocGen_Signature_Request__c gone = insertRequest(goneBase);
        String goneTok = tok('src-gone');
        insertSigner(gone.Id, goneTok, 'Viewed', 1, true);

        ContentVersion pdf = insertCv('Prepared Contract', 'prepared.pdf', EncodingUtil.base64Decode(PDF_B64));
        DocGen_Signature_Request__c prepBase = buildRequest(null, System.now().addDays(2));
        prepBase.Source_Document_Id__c = pdf.Id;
        prepBase.Original_Document_CV_Id__c = pdf.Id;
        prepBase.PDF_Revision__c = 3;
        DocGen_Signature_Request__c prepared = insertRequest(prepBase);
        String prepTok = tok('src-prepared');
        insertSigner(prepared.Id, prepTok, 'Viewed', 1, true);

        Test.startTest();
        Map<String, String> none = DocGenSignatureController.getSourcePdfBase64(noSourceTok);
        Map<String, String> missing = DocGenSignatureController.getSourcePdfBase64(goneTok);
        Map<String, String> prep = DocGenSignatureController.getSourcePdfBase64(prepTok);
        Test.stopTest();

        System.assertEquals('No source document for this signing session', none.get('error'));
        System.assertEquals('Document not found', missing.get('error'));
        System.assertEquals(PDF_B64, prep.get('base64'), 'Prepared PDF bytes returned');
        System.assertEquals('Prepared Contract', prep.get('fileName'));
        System.assertEquals('3', prep.get('pdfRevision'), 'Prepared PDFs expose their working revision');
    }

    // =========================================================================
    // Prepared-PDF guards
    // =========================================================================

    private static String insertPreparedSigner(String seed, String requestStatus, Datetime expiresAt) {
        ContentVersion pdf = insertCv('Prepared ' + seed, seed + '.pdf', EncodingUtil.base64Decode(PDF_B64));
        DocGen_Signature_Request__c base = buildRequest(null, expiresAt);
        base.Source_Document_Id__c = pdf.Id;
        base.Original_Document_CV_Id__c = pdf.Id;
        base.PDF_Revision__c = 1;
        base.Status__c = requestStatus;
        DocGen_Signature_Request__c req = insertRequest(base);
        String token = tok('prepared-' + seed);
        insertSigner(req.Id, token, 'Viewed', 1, true);
        return token;
    }

    @IsTest
    static void preparedPdfGuardsRejectInvalidSaves() {
        DocGen_Signature_Request__c plain = insertRequest(buildRequest(null, System.now().addDays(2)));
        String plainTok = tok('not-prepared');
        insertSigner(plain.Id, plainTok, 'Viewed', 1, true);
        String liveTok = insertPreparedSigner('live', 'Sent', System.now().addDays(2));
        String cancelledTok = insertPreparedSigner('cancelled', 'Cancelled', System.now().addDays(2));
        String expiredTok = insertPreparedSigner('expired', 'Sent', System.now().addHours(-1));

        Map<String, String> msgs = new Map<String, String>();
        Test.startTest();
        try {
            DocGenSignatureController.savePreparedSignedPdf(plainTok, PDF_B64, true, null, null, null, 1);
        } catch (Exception e) {
            msgs.put('plain', expectAuraError('plain', e));
        }
        try {
            DocGenSignatureController.savePreparedSignedPdf(liveTok, 'bm90IGEgcGRm', true, null, null, null, 1);
        } catch (Exception e) {
            msgs.put('badPdf', expectAuraError('badPdf', e));
        }
        try {
            DocGenSignatureController.savePreparedSignedPdf(cancelledTok, PDF_B64, true, null, null, null, 1);
        } catch (Exception e) {
            msgs.put('cancelled', expectAuraError('cancelled', e));
        }
        try {
            DocGenSignatureController.savePreparedSignedPdf(expiredTok, PDF_B64, true, null, null, null, 1);
        } catch (Exception e) {
            msgs.put('expired', expectAuraError('expired', e));
        }
        try {
            DocGenSignatureController.saveSignature(liveTok, 'Typed', true, null, null, null);
        } catch (Exception e) {
            msgs.put('legacySave', expectAuraError('legacySave', e));
        }
        Test.stopTest();

        System.assertEquals('savePreparedSignedPdf', msgs.get('plain'));
        System.assertEquals('savePreparedSignedPdf', msgs.get('badPdf'));
        System.assertEquals('assertPreparedPdfSigner', msgs.get('cancelled'));
        System.assertEquals('assertPreparedPdfSigner', msgs.get('expired'));
        System.assertEquals('rejectPreparedLegacySave', msgs.get('legacySave'));
        System.assertEquals(
            0,
            [SELECT COUNT() FROM DocGen_Signer__c WHERE Status__c = 'Signed'],
            'No signer may be finalized by a rejected save'
        );
    }

    // =========================================================================
    // Certificate roster with audit details
    // =========================================================================

    @IsTest
    static void certificateRosterIncludesAuditOfCompletedSigner() {
        DocGen_Signature_Request__c req = insertRequest(buildRequest(null, System.now().addDays(2)));
        String firstTok = tok('cert-first');
        String secondTok = tok('cert-second');
        insertSigner(req.Id, firstTok, 'Viewed', 1, true);
        insertSigner(req.Id, secondTok, 'Viewed', 2, true);

        DocGenSignatureController.SaveSignatureResult saved = DocGenSignatureController.saveSignature(
            firstTok,
            'First Typed',
            true,
            '198.51.100.7',
            'Cert UA',
            null
        );
        System.assertEquals(true, saved.success, 'First signer saved');
        System.assertEquals(1, saved.remaining, 'One signer remains after the first save');

        Map<String, Object> cert = DocGenSignatureController.getSignatureCertificate(secondTok);

        System.assertEquals(true, cert.get('othersAllSigned'), 'The only other signer has signed');
        System.assertEquals('Document', cert.get('documentTitle'), 'No template means generic title');
        List<Map<String, Object>> roster = (List<Map<String, Object>>) cert.get('signers');
        System.assertEquals(2, roster.size());
        Map<String, Object> firstRow = roster[0];
        System.assertEquals('Signed', firstRow.get('status'));
        System.assertNotEquals(null, firstRow.get('signedAt'), 'Signed time formatted from audit');
        System.assertEquals('198.51.100.7', firstRow.get('ip'));
        System.assertEquals(true, firstRow.get('consent'));
        System.assertEquals('Cert UA', firstRow.get('userAgent'));
        System.assertEquals(false, firstRow.get('isMe'));
        System.assertEquals(null, roster[1].get('signedAt'), 'Unsigned signer has no audit time');
        System.assertEquals(true, roster[1].get('isMe'));

        // #773 — earlier signers' times read in the org's default zone, and that zone is
        // returned so the completing signer's browser formats its line in it too.
        String orgTz = [SELECT TimeZoneSidKey FROM Organization LIMIT 1].TimeZoneSidKey;
        System.assertEquals(orgTz, cert.get('timeZone'), 'Certificate zone is the org default zone');
        System.assertEquals(System.now().format('z', orgTz), cert.get('timeZoneLabel'), 'Zone label for the org zone');
        Datetime signedDate = [
            SELECT Signed_Date__c
            FROM DocGen_Signature_Audit__c
            WHERE Signature_Request__c = :req.Id
            LIMIT 1
        ]
        .Signed_Date__c;
        System.assertEquals(
            signedDate.format('MMMM d, yyyy h:mm a z', orgTz),
            firstRow.get('signedAt'),
            'Signed time formatted in the org zone'
        );
    }

    // #601 — the drawn certificate lists every signer's "On Certificate" answers, so the
    // completing signer's roster carries the other signers' saved answers.
    private static Id insertFormFieldTemplate() {
        DocGen_Template__c tmpl = new DocGen_Template__c(
            Name = 'Cert Answers Template',
            Base_Object_API__c = 'Account',
            Form_Fields_Config__c = '{"formFields":[' +
                '{"key":"po1","label":"Buyer PO","type":"text","listOnCertificate":true,"signerRole":"Role 1"},' +
                '{"key":"ok2","label":"Seller Agrees","type":"checkbox","listOnCertificate":true,"signerRole":"Role 2"},' +
                '{"key":"note1","label":"Internal Note","type":"text","listOnCertificate":false,"signerRole":"Role 1"},' +
                '{"key":"po3","label":"Witness PO","type":"text","listOnCertificate":true,"signerRole":"Role 3"}' +
                ']}'
        );
        Database.insert(tmpl, AccessLevel.SYSTEM_MODE);
        return tmpl.Id;
    }

    private static void setAnswers(Id signerId, String status, String json) {
        Database.update(
            new DocGen_Signer__c(Id = signerId, Status__c = status, Field_Data_Json__c = json),
            AccessLevel.SYSTEM_MODE
        );
    }

    @IsTest
    static void certificateRosterCarriesOtherSignersAnswers() {
        DocGen_Signature_Request__c req = buildRequest(null, System.now().addDays(2));
        req.Template__c = insertFormFieldTemplate();
        insertRequest(req);
        DocGen_Signer__c first = insertSigner(req.Id, tok('ans-1'), 'Viewed', 1, true);
        DocGen_Signer__c second = insertSigner(req.Id, tok('ans-2'), 'Viewed', 2, true);
        String thirdTok = tok('ans-3');
        insertSigner(req.Id, thirdTok, 'Viewed', 3, true);
        setAnswers(first.Id, 'Signed', '{"po1":"PO-111","note1":"private"}');
        setAnswers(second.Id, 'Signed', '{"ok2":true}');

        Test.startTest();
        Map<String, Object> cert = DocGenSignatureController.getSignatureCertificate(thirdTok);
        Test.stopTest();

        System.assertEquals(true, cert.get('othersAllSigned'), 'Third signer completes the request');
        List<Map<String, Object>> roster = (List<Map<String, Object>>) cert.get('signers');
        List<Map<String, Object>> firstRows = (List<Map<String, Object>>) roster[0].get('formFields');
        System.assertEquals(1, firstRows.size(), 'Only the On Certificate answer is listed, not the internal note');
        System.assertEquals('Buyer PO', firstRows[0].get('label'));
        System.assertEquals('PO-111', firstRows[0].get('value'));
        List<Map<String, Object>> secondRows = (List<Map<String, Object>>) roster[1].get('formFields');
        System.assertEquals(1, secondRows.size(), 'Second signer lists only the input they own');
        System.assertEquals('Seller Agrees', secondRows[0].get('label'));
        System.assertEquals('Yes', secondRows[0].get('value'), 'Checkbox answers read Yes/No');
        System.assertEquals(
            false,
            roster[2].containsKey('formFields'),
            'The completing signer adds its own answers in the browser'
        );
    }

    @IsTest
    static void certificateRosterOmitsAnswersWhileOthersArePending() {
        DocGen_Signature_Request__c req = buildRequest(null, System.now().addDays(2));
        req.Template__c = insertFormFieldTemplate();
        insertRequest(req);
        DocGen_Signer__c first = insertSigner(req.Id, tok('pend-1'), 'Viewed', 1, true);
        insertSigner(req.Id, tok('pend-2'), 'Viewed', 2, true);
        String thirdTok = tok('pend-3');
        insertSigner(req.Id, thirdTok, 'Viewed', 3, true);
        setAnswers(first.Id, 'Signed', '{"po1":"PO-111"}');

        Test.startTest();
        Map<String, Object> cert = DocGenSignatureController.getSignatureCertificate(thirdTok);
        Test.stopTest();

        System.assertEquals(false, cert.get('othersAllSigned'), 'Second signer has not signed');
        for (Map<String, Object> row : (List<Map<String, Object>>) cert.get('signers')) {
            System.assertEquals(false, row.containsKey('formFields'), 'No answers before the certificate is drawn');
        }
    }

    @IsTest
    static void certificateAnswersHandlesMissingAndMalformedPayloads() {
        List<DocGenFieldWritebackService.FormFieldDef> defs = DocGenFieldWritebackService.parseConfig(
            '{"formFields":[{"key":"a","label":"","type":"checkbox","listOnCertificate":true},' +
            '{"key":"b","label":"B","type":"text","listOnCertificate":true}]}'
        );
        System.assertEquals(0, DocGenSignatureController.certificateAnswers(null, defs).size());
        System.assertEquals(
            0,
            DocGenSignatureController.certificateAnswers(new DocGen_Signer__c(Field_Data_Json__c = 'not json'), defs)
                .size()
        );
        System.assertEquals(
            0,
            DocGenSignatureController.certificateAnswers(new DocGen_Signer__c(Field_Data_Json__c = '[1,2]'), defs)
                .size()
        );
        List<Map<String, Object>> rows = DocGenSignatureController.certificateAnswers(
            new DocGen_Signer__c(Field_Data_Json__c = '{"a":"false","b":null}'),
            defs
        );
        System.assertEquals(2, rows.size());
        System.assertEquals('a', rows[0].get('label'), 'Blank label falls back to the key');
        System.assertEquals('No', rows[0].get('value'));
        System.assertEquals('', rows[1].get('value'), 'A null answer lists as empty');
    }

    // =========================================================================
    // Client IP resolution + defensive helpers
    // =========================================================================

    @IsTest
    static void resolveClientIpPrefersServerObservedHeaders() {
        PageReference forwardedPage = new PageReference('/apex/DocGenSignature');
        Test.setCurrentPage(forwardedPage);
        ApexPages.currentPage().getHeaders().put('X-Forwarded-For', '203.0.113.9, 10.0.0.1');
        String fromForwarded = DocGenSignatureController.resolveClientIp('198.51.100.1');

        PageReference trueClientPage = new PageReference('/apex/DocGenSignature');
        Test.setCurrentPage(trueClientPage);
        ApexPages.currentPage().getHeaders().put('True-Client-IP', ' 192.0.2.44 ');
        String fromTrueClient = DocGenSignatureController.resolveClientIp('198.51.100.1');

        System.assertEquals('203.0.113.9', fromForwarded, 'Leftmost X-Forwarded-For hop wins over client hint');
        System.assertEquals('192.0.2.44', fromTrueClient, 'True-Client-IP used when no X-Forwarded-For');
    }

    @IsTest
    static void defensiveHelpersHandleMissingInputs() {
        DocGen_Template__c tpl = TestDataFactory.getTestTemplate();
        Id missingCv = deletedCvId();
        Integer queriesBefore = Limits.getQueries();
        Integer dmlBefore = Limits.getDmlStatements();

        DocGenSignatureController.captureFormFieldData(null, null, null, '{"a":"b"}');

        System.assertEquals(queriesBefore, Limits.getQueries(), 'Null signer must short-circuit before any SOQL');
        System.assertEquals(dmlBefore, Limits.getDmlStatements(), 'Null signer must not write');
        System.assertEquals(null, DocGenSignatureController.lookupActiveTemplateVersionId(null));
        System.assertEquals(
            false,
            DocGenSignatureController.isAuthorizedSignatureImage(missingCv, null, tpl.Id),
            'A file that no longer exists is never authorized'
        );
    }
}
