/**
 * #719 — configurable e-signature consent text.
 *
 * Resolution order: the request's template (Signer_Consent_Text__c), else the org
 * default (DocGen_Signature_Consent__mdt.Org_Default, set in tests through
 * DocGenSignerConsent.testOrgDefault because custom metadata can't be inserted),
 * else the built-in Custom Label. validateToken returns the text with its SHA-256
 * fingerprint; verifyConsentText confirms the page still shows the current text;
 * every save writes the server-resolved text to the audit, which then can't change.
 */
@IsTest
private class DocGenSignerConsentTest {
    private static final String TEMPLATE_TEXT = 'I agree to the Acme quote terms and sign electronically.';
    private static final String ORG_TEXT = 'Org-wide wording: I sign this document electronically.';

    private static Id createTemplate(String consentText) {
        DocGen_Template__c tmpl = new DocGen_Template__c(
            Name = 'Consent ' + Datetime.now().getTime() + Math.mod(Crypto.getRandomInteger(), 100000),
            Type__c = 'HTML',
            Output_Format__c = 'PDF',
            Base_Object_API__c = 'Account',
            Query_Config__c = 'Name',
            Signer_Consent_Text__c = consentText
        );
        insert tmpl;
        return tmpl.Id;
    }

    /** A verified signer on a request bound to a source PDF, ready to sign. */
    private static String insertSignerFor(Id templateId) {
        ContentVersion pdf = new ContentVersion(
            Title = 'Consent Agreement',
            PathOnClient = 'agreement.pdf',
            VersionData = Blob.valueOf('%PDF-1.7 consent test')
        );
        insert pdf;
        Account acc = new Account(Name = 'Consent Co');
        insert acc;
        DocGen_Signature_Request__c req = new DocGen_Signature_Request__c(
            Status__c = 'Sent',
            Template__c = templateId,
            Source_Document_Id__c = pdf.Id,
            Related_Record_Id__c = acc.Id,
            Signing_Order__c = 'Parallel'
        );
        insert req;
        String token = EncodingUtil.convertToHex(Crypto.generateAesKey(256));
        insert new DocGen_Signer__c(
            Signature_Request__c = req.Id,
            Signer_Name__c = 'Pat Signer',
            Signer_Email__c = 'pat@example.com',
            Role_Name__c = 'Signer',
            Secure_Token__c = token,
            Status__c = 'Viewed',
            Sort_Order__c = 1,
            PIN_Verified_At__c = System.now()
        );
        return token;
    }

    private static DocGen_Signature_Audit__c auditFor(String token) {
        Id signerId = [SELECT Id FROM DocGen_Signer__c WHERE Secure_Token__c = :token].Id;
        return [
            SELECT Id, Consent_Captured__c, Consent_Text__c
            FROM DocGen_Signature_Audit__c
            WHERE Signer__c = :signerId
            LIMIT 1
        ];
    }

    // ---- Resolution order ----

    @IsTest
    static void nothingSet_usesBuiltInLabelWordForWord() {
        String token = insertSignerFor(createTemplate(null));
        Test.startTest();
        DocGenSignatureController.SignatureInitResponse res = DocGenSignatureController.validateToken(token);
        Test.stopTest();
        System.assertEquals(
            'I agree to sign this document electronically. I understand that my typed name constitutes my legal ' +
            'electronic signature, and I consent to conducting this transaction electronically.',
            res.consentText,
            'with nothing configured, signers see the current sentence word for word (no regression)'
        );
        System.assertEquals(System.Label.DocGenSigner_ConsentDefault, res.consentText, 'it comes from the label');
        System.assertEquals(DocGenSignerConsent.hashOf(res.consentText), res.consentHash, 'fingerprint matches');
    }

    @IsTest
    static void orgDefault_appliesToTemplatesWithoutText() {
        DocGenSignerConsent.testOrgDefault = ORG_TEXT;
        String token = insertSignerFor(createTemplate(null));
        Test.startTest();
        DocGenSignatureController.SignatureInitResponse res = DocGenSignatureController.validateToken(token);
        Test.stopTest();
        System.assertEquals(ORG_TEXT, res.consentText, 'a template with no text of its own uses the org default');
    }

    @IsTest
    static void templateText_overridesOrgDefault() {
        DocGenSignerConsent.testOrgDefault = ORG_TEXT;
        String token = insertSignerFor(createTemplate(TEMPLATE_TEXT));
        Test.startTest();
        DocGenSignatureController.SignatureInitResponse res = DocGenSignatureController.validateToken(token);
        Test.stopTest();
        System.assertEquals(TEMPLATE_TEXT, res.consentText, 'the template\'s own text wins over the org default');
    }

    @IsTest
    static void noTemplate_usesOrgDefault() {
        DocGenSignerConsent.testOrgDefault = ORG_TEXT;
        String token = insertSignerFor(null);
        Test.startTest();
        DocGenSignatureController.SignatureInitResponse res = DocGenSignatureController.validateToken(token);
        Test.stopTest();
        System.assertEquals(ORG_TEXT, res.consentText, 'a raw source-document send uses the org default');
    }

    @IsTest
    static void legacyRequest_getsResolvedText() {
        DocGenSignerConsent.testOrgDefault = ORG_TEXT;
        String token = EncodingUtil.convertToHex(Crypto.generateAesKey(256));
        insert new DocGen_Signature_Request__c(
            Status__c = 'Sent',
            Signer_Name__c = 'Legacy Signer',
            Secure_Token__c = token,
            Expires_At__c = System.now().addDays(7)
        );
        Test.startTest();
        DocGenSignatureController.SignatureInitResponse res = DocGenSignatureController.validateToken(token);
        Map<String, Object> check = DocGenSignatureController.verifyConsentText(token, res.consentHash);
        Test.stopTest();
        System.assertEquals(true, res.isValid);
        System.assertEquals(ORG_TEXT, res.consentText, 'the legacy signing page shows the resolved text too');
        System.assertEquals(true, check.get('current'), 'verifyConsentText resolves legacy tokens');
    }

    // ---- verifyConsentText ----

    @IsTest
    static void verify_currentWhenUnchanged_staleAfterAdminEdit() {
        Id tplId = createTemplate(TEMPLATE_TEXT);
        String token = insertSignerFor(tplId);
        DocGenSignatureController.SignatureInitResponse res = DocGenSignatureController.validateToken(token);

        Test.startTest();
        Map<String, Object> before = DocGenSignatureController.verifyConsentText(token, res.consentHash);
        update new DocGen_Template__c(Id = tplId, Signer_Consent_Text__c = 'Revised wording.');
        Map<String, Object> after = DocGenSignatureController.verifyConsentText(token, res.consentHash);
        Test.stopTest();

        System.assertEquals(true, before.get('current'), 'the page shows the current text');
        System.assertEquals(false, after.get('current'), 'an admin edit after the page loaded is detected');
        System.assertEquals('Revised wording.', after.get('consentText'), 'the new text comes back to show');
        System.assertEquals(DocGenSignerConsent.hashOf('Revised wording.'), after.get('consentHash'));
    }

    @IsTest
    static void verify_blankHashIsNotCurrent() {
        String token = insertSignerFor(createTemplate(TEMPLATE_TEXT));
        Test.startTest();
        Map<String, Object> res = DocGenSignatureController.verifyConsentText(token, '');
        Test.stopTest();
        System.assertEquals(false, res.get('current'), 'no fingerprint never counts as agreeing to the text');
    }

    @IsTest
    static void verify_rejectsBadToken() {
        Boolean threw = false;
        Test.startTest();
        try {
            DocGenSignatureController.verifyConsentText('not-a-token', 'abc');
        } catch (AuraHandledException e) {
            threw = true;
        }
        Test.stopTest();
        System.assert(threw, 'a malformed token is refused');
    }

    // ---- Audit: the server-resolved text is stored, then locked ----

    @IsTest
    static void savePdfSignature_storesTemplateText() {
        String token = insertSignerFor(createTemplate(TEMPLATE_TEXT));
        Test.startTest();
        DocGenSignatureController.SavePdfSignatureResult r = DocGenSignatureController.savePdfSignature(
            token,
            'Pat Signer',
            true,
            '203.0.113.7',
            'UA',
            '{}'
        );
        Test.stopTest();
        System.assertEquals(true, r.success, 'save failed: ' + r.message);
        DocGen_Signature_Audit__c audit = auditFor(token);
        System.assertEquals(true, audit.Consent_Captured__c);
        System.assertEquals(TEMPLATE_TEXT, audit.Consent_Text__c, 'the audit records the exact text agreed to');
    }

    @IsTest
    static void saveCompositedSignedPdf_storesBuiltInText() {
        String token = insertSignerFor(createTemplate(null));
        Test.startTest();
        DocGenSignatureController.SavePdfSignatureResult r = DocGenSignatureController.saveCompositedSignedPdf(
            token,
            EncodingUtil.base64Encode(Blob.valueOf('%PDF-1.4 composited')),
            true,
            '203.0.113.7',
            'UA',
            '{}'
        );
        Test.stopTest();
        System.assertEquals(true, r.success, 'save failed: ' + r.message);
        System.assertEquals(
            System.Label.DocGenSigner_ConsentDefault,
            auditFor(token).Consent_Text__c,
            'the drawn/composited path records the text too'
        );
    }

    @IsTest
    static void auditConsentText_cannotChange() {
        String token = insertSignerFor(createTemplate(TEMPLATE_TEXT));
        DocGenSignatureController.savePdfSignature(token, 'Pat Signer', true, '203.0.113.7', 'UA', '{}');
        DocGen_Signature_Audit__c audit = auditFor(token);
        audit.Consent_Text__c = 'i agree to the acme quote terms and sign electronically.';
        Test.startTest();
        Database.SaveResult sr = Database.update(audit, false);
        Test.stopTest();
        System.assertEquals(false, sr.isSuccess(), 'even a case-only change to the stored text is blocked');
        System.assertEquals(TEMPLATE_TEXT, auditFor(token).Consent_Text__c);
    }

    // ---- Certificate: the agreed text is printed, as plain text ----

    @IsTest
    static void certificate_printsAgreedTextEscaped() {
        String scripted = 'I agree <script>alert(1)</script> & sign.';
        String token = insertSignerFor(createTemplate(scripted));
        DocGenSignatureController.savePdfSignature(token, 'Pat Signer', true, '203.0.113.7', 'UA', '{}');
        DocGen_Signer__c signer = [
            SELECT
                Id,
                Signature_Request__c,
                Signer_Name__c,
                Signer_Email__c,
                Role_Name__c,
                PIN_Verified_At__c,
                Signature_Data__c
            FROM DocGen_Signer__c
            WHERE Secure_Token__c = :token
        ];
        Test.startTest();
        String html = DocGenSignatureService.buildVerificationBlockHtml(
            signer.Signature_Request__c,
            new List<DocGen_Signer__c>{ signer }
        );
        Test.stopTest();
        System.assertEquals(scripted, auditFor(token).Consent_Text__c, 'stored exactly as written');
        System.assert(html.contains('Agreed to:'), 'the certificate shows the agreed text');
        System.assert(!html.contains('<script>'), 'admin-entered HTML is never emitted as markup');
        System.assert(html.contains('&lt;script&gt;alert(1)&lt;/script&gt; &amp; sign.'), 'it is escaped as text');
    }

    // ---- Admin: template editor and org default ----

    @IsTest
    static void templateEditor_savesAndClearsConsentText() {
        Id tplId = createTemplate(null);
        Map<String, Object> fields = new Map<String, Object>{
            'Id' => tplId,
            'Name' => 'Consent Edit',
            'Type__c' => 'HTML',
            'Base_Object_API__c' => 'Account',
            'Query_Config__c' => 'Name',
            'Signer_Consent_Text__c' => '  ' +
            TEMPLATE_TEXT +
            '  '
        };
        Test.startTest();
        DocGenController.saveTemplate(fields, false, null);
        String saved = [SELECT Signer_Consent_Text__c FROM DocGen_Template__c WHERE Id = :tplId].Signer_Consent_Text__c;
        fields.put('Signer_Consent_Text__c', '   ');
        DocGenController.saveTemplate(fields, false, null);
        Test.stopTest();
        System.assertEquals(TEMPLATE_TEXT, saved, 'the editor saves the text, trimmed');
        System.assertEquals(
            null,
            [SELECT Signer_Consent_Text__c FROM DocGen_Template__c WHERE Id = :tplId].Signer_Consent_Text__c,
            'blank clears it, so the org default applies again'
        );
    }

    @IsTest
    static void normalize_rejectsOverLimit() {
        Boolean threw = false;
        try {
            DocGenSignerConsent.normalize('x'.repeat(DocGenSignerConsent.MAX_LENGTH + 1));
        } catch (DocGenException e) {
            threw = e.getMessage().contains(String.valueOf(DocGenSignerConsent.MAX_LENGTH));
        }
        System.assert(threw, 'text over the field limit is refused with the limit in the message');
        System.assertEquals(null, DocGenSignerConsent.normalize('  '), 'blank means use the fallback');
    }

    @IsTest
    static void orgDefault_saveAndReadBack() {
        DocGenButtonAdminController.testMetadataOverride = true;
        Test.startTest();
        Id jobId = DocGenSetupController.saveConsentDefault('  ' + ORG_TEXT + '  ');
        Map<String, Object> settings = DocGenSetupController.getConsentSettings();
        Test.stopTest();
        System.assertEquals(null, jobId, 'no Metadata deploy runs in a test');
        System.assertEquals(ORG_TEXT, settings.get('orgDefault'), 'the saved org default reads back, trimmed');
        System.assertEquals(System.Label.DocGenSigner_ConsentDefault, settings.get('builtIn'));
        System.assertEquals(true, settings.get('canEdit'));
        System.assertEquals(ORG_TEXT, DocGenSignerConsent.resolveText(null), 'and it now applies');
    }

    @IsTest
    static void orgDefault_saveNeedsMetadataPermission() {
        DocGenButtonAdminController.testMetadataOverride = false;
        Boolean threw = false;
        Test.startTest();
        try {
            DocGenSetupController.saveConsentDefault(ORG_TEXT);
        } catch (AuraHandledException e) {
            threw = true;
        }
        Test.stopTest();
        System.assert(threw, 'saving without Customize Application / Modify Metadata is refused');
        System.assertEquals(false, DocGenSetupController.getConsentSettings().get('canEdit'));
    }

    @IsTest
    static void orgDefault_realRecordReadIsSafeWhenAbsent() {
        // No testOrgDefault: reads the custom metadata table. Whatever the org holds,
        // the resolved text is never blank.
        Test.startTest();
        String text = DocGenSignerConsent.resolveText(null);
        Test.stopTest();
        System.assert(String.isNotBlank(text), 'falls back to the built-in sentence when no record exists');
    }
}
