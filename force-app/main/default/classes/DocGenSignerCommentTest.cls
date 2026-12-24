/**
 * Tests for the optional signer comment box (#776): an org-wide "Allow Signer
 * Comments" switch and a per-template "Signer Comment Box" switch, both unchecked by
 * default, so nothing changes on upgrade. The org switch shows the box on every
 * template; while it is off, a template can turn the box on for itself. A request
 * with no template follows the org switch alone. Resolved live on every validateToken call, and
 * re-checked server-side by saveSignerComment.
 */
@IsTest
private class DocGenSignerCommentTest {
    private static Id createTemplate(Boolean commentEnabled) {
        DocGen_Template__c tmpl = new DocGen_Template__c(
            Name = 'Comment ' + Datetime.now().getTime() + Math.mod(Crypto.getRandomInteger(), 100000),
            Type__c = 'HTML',
            Output_Format__c = 'PDF',
            Base_Object_API__c = 'Account',
            Query_Config__c = 'Name',
            Signer_Comment_Enabled__c = commentEnabled
        );
        insert tmpl;
        return tmpl.Id;
    }

    private static String insertSignerFor(Id templateId, String status, Boolean requireVerification) {
        DocGen_Signature_Request__c req = new DocGen_Signature_Request__c(
            Status__c = 'Sent',
            Template__c = templateId,
            Require_Email_Verification__c = requireVerification
        );
        insert req;
        String token = EncodingUtil.convertToHex(Crypto.generateAesKey(256));
        insert new DocGen_Signer__c(
            Signature_Request__c = req.Id,
            Signer_Name__c = 'Signer',
            Signer_Email__c = 'signer@example.com',
            Role_Name__c = 'Signer',
            Secure_Token__c = token,
            Status__c = status,
            Sort_Order__c = 1
        );
        return token;
    }

    private static String insertSignerFor(Id templateId) {
        return insertSignerFor(templateId, 'Pending', false);
    }

    private static String savedComment(String token) {
        return [SELECT Signer_Comment__c FROM DocGen_Signer__c WHERE Secure_Token__c = :token].Signer_Comment__c;
    }

    // ---- Default state: nothing configured → no comment box (upgrade-safe) ----
    @IsTest
    static void defaultState_commentHidden() {
        String token = insertSignerFor(createTemplate(false));

        Test.startTest();
        DocGenSignatureController.SignatureInitResponse res = DocGenSignatureController.validateToken(token);
        Test.stopTest();

        System.assertEquals(false, res.commentEnabled, 'both switches are off by default, so no comment box');
    }

    @IsTest
    static void orgOnTemplateOff_commentShownForAll() {
        DocGenSetupController.saveCommentSettings(true);
        String token = insertSignerFor(createTemplate(false));

        Test.startTest();
        DocGenSignatureController.SignatureInitResponse res = DocGenSignatureController.validateToken(token);
        Test.stopTest();

        System.assertEquals(true, res.commentEnabled, 'the org switch shows the box on every template');
    }

    @IsTest
    static void orgOffTemplateOn_commentShownForThatTemplateOnly() {
        String onToken = insertSignerFor(createTemplate(true));
        String offToken = insertSignerFor(createTemplate(false));

        Test.startTest();
        Boolean onShown = DocGenSignatureController.validateToken(onToken).commentEnabled;
        Boolean offShown = DocGenSignatureController.validateToken(offToken).commentEnabled;
        Map<String, Object> saved = DocGenSignatureController.saveSignerComment(onToken, 'template only');
        Test.stopTest();

        System.assertEquals(true, onShown, 'a template can turn the box on while the org switch is off');
        System.assertEquals(false, offShown, 'other templates stay without the box');
        System.assertEquals(true, saved.get('success'), 'the save is allowed for that template');
        System.assertEquals('template only', savedComment(onToken));
    }

    @IsTest
    static void orgOnTemplateOn_commentShown() {
        DocGenSetupController.saveCommentSettings(true);
        String token = insertSignerFor(createTemplate(true));

        Test.startTest();
        DocGenSignatureController.SignatureInitResponse res = DocGenSignatureController.validateToken(token);
        Test.stopTest();

        System.assertEquals(true, res.commentEnabled, 'org on and template on shows the comment box');
        System.assertEquals(500, res.commentMaxLength, 'the server limit is sent to the page');
    }

    @IsTest
    static void noTemplate_orgSwitchAloneDecides() {
        String token = insertSignerFor(null);

        Test.startTest();
        Boolean before = DocGenSignatureController.validateToken(token).commentEnabled;
        DocGenSetupController.saveCommentSettings(true);
        Boolean after = DocGenSignatureController.validateToken(token).commentEnabled;
        Test.stopTest();

        System.assertEquals(false, before, 'no template and org off → hidden');
        System.assertEquals(true, after, 'no template and org on → shown');
    }

    @IsTest
    static void saveComment_trimsCapsAndReturnsOnReload() {
        DocGenSetupController.saveCommentSettings(true);
        String token = insertSignerFor(createTemplate(true));

        Test.startTest();
        Map<String, Object> result = DocGenSignatureController.saveSignerComment(token, '  ' + 'x'.repeat(600) + '  ');
        DocGenSignatureController.SignatureInitResponse res = DocGenSignatureController.validateToken(token);
        Test.stopTest();

        System.assertEquals(true, result.get('success'), 'the comment saves while the box is enabled');
        System.assertEquals(500, savedComment(token).length(), 'the server caps the comment at 500 characters');
        System.assertEquals(savedComment(token), res.signerComment, 'a reload shows the saved comment');
    }

    @IsTest
    static void saveComment_caseOnlyEditSaves() {
        DocGenSetupController.saveCommentSettings(true);
        String token = insertSignerFor(createTemplate(true));

        Test.startTest();
        DocGenSignatureController.saveSignerComment(token, 'looks good');
        DocGenSignatureController.saveSignerComment(token, 'Looks Good');
        Test.stopTest();

        System.assertEquals('Looks Good', savedComment(token), 'a case-only change is not treated as unchanged');
    }

    @IsTest
    static void saveComment_blankClears() {
        DocGenSetupController.saveCommentSettings(true);
        String token = insertSignerFor(createTemplate(true));

        Test.startTest();
        DocGenSignatureController.saveSignerComment(token, 'first');
        Map<String, Object> result = DocGenSignatureController.saveSignerComment(token, '   ');
        Test.stopTest();

        System.assertEquals(true, result.get('success'));
        System.assertEquals(null, savedComment(token), 'a blank comment clears the field');
    }

    // ---- Server-side gate, not just a hidden box ----
    @IsTest
    static void saveComment_refusedWhenDisabled() {
        String token = insertSignerFor(createTemplate(false));

        Test.startTest();
        Map<String, Object> result = DocGenSignatureController.saveSignerComment(token, 'sneaky');
        Test.stopTest();

        System.assertEquals(false, result.get('success'), 'refused while both switches are off');
        System.assertEquals(null, savedComment(token), 'nothing is written');
    }

    @IsTest
    static void saveComment_refusedAfterSigning() {
        DocGenSetupController.saveCommentSettings(true);
        String token = insertSignerFor(createTemplate(true), 'Signed', false);

        Test.startTest();
        Map<String, Object> result = DocGenSignatureController.saveSignerComment(token, 'too late');
        Test.stopTest();

        System.assertEquals(false, result.get('success'), 'a signed signer cannot change the comment');
        System.assertEquals(null, savedComment(token));
    }

    @IsTest
    static void saveComment_refusedBeforeEmailVerification() {
        DocGenSetupController.saveCommentSettings(true);
        String token = insertSignerFor(createTemplate(true), 'Pending', true);

        Test.startTest();
        Map<String, Object> result = DocGenSignatureController.saveSignerComment(token, 'hello');
        Test.stopTest();

        System.assertEquals(false, result.get('success'), 'nothing is written before the email code is verified');
        System.assertEquals(null, savedComment(token));
    }

    @IsTest
    static void saveComment_invalidToken() {
        Test.startTest();
        Map<String, Object> result = DocGenSignatureController.saveSignerComment('not-a-token', 'hi');
        Test.stopTest();

        System.assertEquals(false, result.get('success'));
    }

    @IsTest
    static void certificateRoster_includesOwnComment() {
        DocGenSetupController.saveCommentSettings(true);
        String token = insertSignerFor(createTemplate(true));
        DocGenSignatureController.saveSignerComment(token, 'Approved with notes');

        Test.startTest();
        Map<String, Object> cert = DocGenSignatureController.getSignatureCertificate(token);
        Test.stopTest();

        List<Object> signers = (List<Object>) cert.get('signers');
        Map<String, Object> me = (Map<String, Object>) signers[0];
        System.assertEquals('Approved with notes', me.get('comment'), 'the drawn certificate gets the comment');
    }

    @IsTest
    static void serverCertificate_printsEscapedComment() {
        DocGen_Signature_Request__c req = new DocGen_Signature_Request__c(Status__c = 'Sent');
        insert req;
        DocGen_Signer__c s = new DocGen_Signer__c(
            Signature_Request__c = req.Id,
            Signer_Name__c = 'Signer',
            Signer_Email__c = 'signer@example.com',
            Signer_Comment__c = '<b>ok</b>'
        );

        Test.startTest();
        String html = DocGenSignatureService.buildVerificationBlockHtml(req.Id, new List<DocGen_Signer__c>{ s });
        Test.stopTest();

        System.assert(
            html.contains('Comment: &quot;&lt;b&gt;ok&lt;/b&gt;&quot;'),
            'comment is printed as escaped text'
        );
    }

    @IsTest
    static void settingsAndTemplateEditorRoundTrip() {
        Id templateId = createTemplate(false);
        Test.startTest();
        DocGenSetupController.saveCommentSettings(true);
        System.assertEquals(true, DocGenSetupController.getSettingsFresh().get('Signature_Allow_Comment__c'));
        DocGenSetupController.saveCommentSettings(null);
        System.assertEquals(false, DocGenSetupController.getSettingsFresh().get('Signature_Allow_Comment__c'));
        for (Boolean enabled : new List<Boolean>{ true, false }) {
            DocGenController.saveTemplate(
                new Map<String, Object>{
                    'Id' => templateId,
                    'Name' => 'Comment Editor',
                    'Type__c' => 'HTML',
                    'Base_Object_API__c' => 'Account',
                    'Query_Config__c' => 'Name',
                    'Signer_Comment_Enabled__c' => enabled
                },
                false,
                null
            );
            System.assertEquals(enabled, DocGenController.getTemplateById(templateId).Signer_Comment_Enabled__c);
        }
        Test.stopTest();
    }

    // ---- #776 sender email: the per-signer "has signed" email carries the comment ----
    private static DocGen_Signer__c signerWithComment(String comment) {
        DocGen_Signature_Request__c req = new DocGen_Signature_Request__c(Status__c = 'Sent');
        insert req;
        DocGen_Signer__c s = new DocGen_Signer__c(
            Signature_Request__c = req.Id,
            Signer_Name__c = 'Ravi',
            Signer_Email__c = 'ravi@example.com',
            Role_Name__c = 'Approver',
            Status__c = 'Signed',
            Signer_Comment__c = comment
        );
        insert s;
        return s;
    }

    @IsTest
    static void senderEmail_includesComment() {
        DocGen_Signer__c s = signerWithComment('Looks good {RequestId}');

        Test.startTest();
        Map<String, String> tokens = DocGenSignatureEmailService.signerCompletedTokens(s.Signature_Request__c, s);
        DocGenEmailTemplateService.RenderedEmail email = DocGenEmailTemplateService.render(
            DocGenEmailTemplateService.TYPE_SIGNER_COMPLETED,
            tokens
        );
        Test.stopTest();

        System.assertEquals(
            'Comment: "Looks good (RequestId)"',
            tokens.get('SignerComment'),
            'braces cannot form a token'
        );
        System.assert(email.htmlBody.contains('Looks good (RequestId)'), 'the comment is added to the HTML email');
        System.assert(email.plainBody.contains('Looks good (RequestId)'), 'and to the plain-text part');
    }

    @IsTest
    static void senderEmail_noCommentNoLine() {
        DocGen_Signer__c s = signerWithComment(null);

        Test.startTest();
        Map<String, String> tokens = DocGenSignatureEmailService.signerCompletedTokens(s.Signature_Request__c, s);
        DocGenEmailTemplateService.RenderedEmail email = DocGenEmailTemplateService.render(
            DocGenEmailTemplateService.TYPE_SIGNER_COMPLETED,
            tokens
        );
        Test.stopTest();

        System.assertEquals('', tokens.get('SignerComment'));
        System.assert(!email.htmlBody.contains('Comment:'), 'no comment, no line');
    }

    @IsTest
    static void senderEmail_commentIsEscaped() {
        DocGen_Signer__c s = signerWithComment('<b>bold</b>');

        Test.startTest();
        DocGenEmailTemplateService.RenderedEmail email = DocGenEmailTemplateService.render(
            DocGenEmailTemplateService.TYPE_SIGNER_COMPLETED,
            DocGenSignatureEmailService.signerCompletedTokens(s.Signature_Request__c, s)
        );
        Test.stopTest();

        System.assert(email.htmlBody.contains('&lt;b&gt;bold&lt;/b&gt;'), 'comment HTML is escaped');
        System.assert(!email.htmlBody.contains('<b>bold</b>'), 'raw comment HTML never reaches the email');
    }

    @IsTest
    static void withSignerComment_placesLineOnlyWhenNeeded() {
        Map<String, String> v = new Map<String, String>{ 'SignerComment' => 'Comment: "x"' };
        System.assertEquals(
            '<p>Hi</p><p>{SignerComment}</p>',
            DocGenEmailTemplateService.withSignerComment('<p>Hi</p>', v, false, true),
            'appended when the template has no placeholder'
        );
        System.assertEquals(
            '<p>{SignerComment}</p><p>Hi</p>',
            DocGenEmailTemplateService.withSignerComment('<p>{SignerComment}</p><p>Hi</p>', v, false, true),
            'left alone when the admin placed it'
        );
        System.assertEquals(
            '<html><body><p>Hi</p><p>{SignerComment}</p></body></html>',
            DocGenEmailTemplateService.withSignerComment('<html><body><p>Hi</p></body></html>', v, true, true),
            'full custom HTML gets it before </body>'
        );
        System.assertEquals(
            '<p>Hi</p>',
            DocGenEmailTemplateService.withSignerComment('<p>Hi</p>', new Map<String, String>(), false, true),
            'other emails are unchanged'
        );
    }
}
