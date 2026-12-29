/**
 * #780 — signer drawing tools: the three switches (org AND (template OR request)), the
 * server check of the marks a signer sends, saving them, declining with a markup PDF,
 * the certificate line, and the senders that set the request switch (Prepare PDF is
 * covered by its own JS QA; the Flow action here). The browser drawing itself is
 * covered by scripts/qa/signer-markup-check.mjs.
 */
@IsTest
private class DocGenSignerMarkupTest {
    private static final String BOX = '[0,0,595,842]';

    private static String markupJson(String marksJson) {
        return '{"v":1,"pages":{"1":' + BOX + '},"marks":' + marksJson + '}';
    }

    private static final String TWO_MARKS = markupJson(
        '[{"t":"box","p":1,"c":"red","w":2,"pts":[100,100,200,150],"extra":"dropped"},' +
        '{"t":"stamp","p":1,"c":"green","fs":16,"r":0,"pts":[300,700],"s":"Approved"}]'
    );

    private static void orgAllows(Boolean allow) {
        DocGenSetupController.saveDrawingSettings(allow);
    }

    private static Id template(Boolean drawing) {
        DocGen_Template__c tmpl = new DocGen_Template__c(
            Name = 'Markup Contract',
            Type__c = 'HTML',
            Output_Format__c = 'PDF',
            Base_Object_API__c = 'Account',
            Query_Config__c = 'Name',
            Signer_Drawing_Enabled__c = drawing
        );
        insert tmpl;
        return tmpl.Id;
    }

    private static String signerFor(Id templateId, Boolean requestDrawing) {
        DocGen_Signature_Request__c req = new DocGen_Signature_Request__c(
            Status__c = 'Sent',
            Template__c = templateId,
            Require_Email_Verification__c = false,
            Signer_Drawing_Enabled__c = requestDrawing
        );
        insert req;
        String token = EncodingUtil.convertToHex(Crypto.generateAesKey(256));
        insert new DocGen_Signer__c(
            Signature_Request__c = req.Id,
            Signer_Name__c = 'Pat Reviewer',
            Signer_Email__c = 'pat@example.invalid',
            Role_Name__c = 'Signer',
            Secure_Token__c = token,
            Status__c = 'Pending',
            Sort_Order__c = 1
        );
        return token;
    }

    private static DocGen_Signer__c signerRow(String token) {
        return [
            SELECT Id, Status__c, Signer_Markup_Json__c, Signature_Request__c
            FROM DocGen_Signer__c
            WHERE Secure_Token__c = :token
        ];
    }

    private static String rejection(String json) {
        try {
            DocGenSignerMarkup.normalize(json);
        } catch (DocGenSignerMarkup.MarkupException ex) {
            return ex.getMessage();
        }
        return null;
    }

    /** Stages a markup PDF the way the page does and returns its part Ids. */
    private static List<String> stage(String token, String uploadId) {
        String b64 = EncodingUtil.base64Encode(Blob.valueOf('%PDF-1.4\nmarkup fixture\n%%EOF'));
        Map<String, Object> staged = DocGenSignatureController.stageSignedPdfChunk(token, uploadId, 0, 1, b64);
        return new List<String>{ String.valueOf(staged.get('partId')) };
    }

    // ---- Switches ----

    @IsTest
    static void anySwitchTurnsDrawingOnLikeTheCommentBox() {
        System.assertEquals(false, DocGenSignerMarkup.isEnabled(false, false), 'all off by default');
        System.assertEquals(false, DocGenSignerMarkup.isEnabled(null, null), 'blank switches stay off');
        System.assertEquals(true, DocGenSignerMarkup.isEnabled(true, false), 'template alone turns it on');
        System.assertEquals(true, DocGenSignerMarkup.isEnabled(false, true), 'request alone turns it on');
        orgAllows(true);
        System.assertEquals(true, DocGenSignerMarkup.isEnabled(false, false), 'org switch turns it on everywhere');
        System.assertEquals(true, DocGenSignerMarkup.isEnabled(null, null));
        orgAllows(false);
        System.assertEquals(false, DocGenSignerMarkup.isEnabled(false, false), 'org switch off again');
    }

    @IsTest
    static void setupSavesAndReturnsTheOrgSwitch() {
        System.assertEquals(false, DocGenSetupController.getSettingsFresh().get('Signature_Allow_Drawing__c'));
        orgAllows(true);
        System.assertEquals(true, DocGen_Settings__c.getOrgDefaults().Signature_Allow_Drawing__c);
        System.assertEquals(true, DocGenSetupController.getSettingsFresh().get('Signature_Allow_Drawing__c'));
    }

    @IsTest
    static void signingPageGetsTheSwitchLive() {
        String neither = signerFor(template(false), false);
        System.assertEquals(
            false,
            DocGenSignatureController.validateToken(neither).allowDrawing,
            'upgrade-safe: nothing changes until an admin turns a switch on'
        );
        String templateOnly = signerFor(template(true), false);
        System.assertEquals(true, DocGenSignatureController.validateToken(templateOnly).allowDrawing);
        String requestOnly = signerFor(template(false), true);
        System.assertEquals(true, DocGenSignatureController.validateToken(requestOnly).allowDrawing);

        orgAllows(true);
        System.assertEquals(
            true,
            DocGenSignatureController.validateToken(neither).allowDrawing,
            'org switch reaches requests already sent'
        );
    }

    // ---- Checking the marks ----

    @IsTest
    static void normalizeRebuildsTheMarksFromCheckedValues() {
        System.assertEquals(null, DocGenSignerMarkup.normalize(null));
        System.assertEquals(null, DocGenSignerMarkup.normalize('  '));
        System.assertEquals(null, DocGenSignerMarkup.normalize(markupJson('[]')), 'no marks, nothing to save');

        String clean = DocGenSignerMarkup.normalize(
            markupJson(
                '[{"t":"pen","p":1,"c":"blue","w":1.234,"pts":[10.005,20,30,40,50,60]},' +
                    '{"t":"text","p":1,"c":"black","fs":12,"pts":[100,700],"s":"Check <b>clause</b> 4"},' +
                    '{"t":"box","p":1,"c":"red","w":2,"pts":[100,100,200,150],"onclick":"x"}]'
            )
        );
        Map<String, Object> root = (Map<String, Object>) JSON.deserializeUntyped(clean);
        List<Object> marks = (List<Object>) root.get('marks');
        System.assertEquals(3, marks.size());
        Map<String, Object> pen = (Map<String, Object>) marks[0];
        System.assertEquals(1.23, (Decimal) pen.get('w'), 'numbers rounded to 2 decimals');
        System.assertEquals(10.01, (Decimal) ((List<Object>) pen.get('pts'))[0]);
        Map<String, Object> text = (Map<String, Object>) marks[1];
        System.assertEquals(0, text.get('r'), 'missing rotation means upright');
        System.assertEquals('Check <b>clause</b> 4', text.get('s'), 'text is kept as data, never rendered here');
        System.assert(!clean.contains('onclick'), 'unknown keys never reach the database');
        System.assertEquals(new Set<String>{ '1' }, ((Map<String, Object>) root.get('pages')).keySet());
        System.assertEquals(3, DocGenSignerMarkup.countMarks(clean));
    }

    @IsTest
    static void normalizeRefusesWhatThePageCouldNotHaveSent() {
        System.assertNotEquals(null, rejection('not json'), 'unreadable JSON');
        System.assertNotEquals(null, rejection('{"marks":"x"}'), 'marks not a list');
        System.assertNotEquals(null, rejection(markupJson('[{"t":"laser","p":1,"c":"red","w":2,"pts":[1,1,2,2]}]')));
        System.assertNotEquals(null, rejection(markupJson('[{"t":"box","p":1,"c":"pink","w":2,"pts":[1,1,2,2]}]')));
        System.assertNotEquals(null, rejection(markupJson('[{"t":"box","p":2,"c":"red","w":2,"pts":[1,1,2,2]}]')));
        System.assertNotEquals(null, rejection(markupJson('[{"t":"box","p":1,"c":"red","w":99,"pts":[1,1,2,2]}]')));
        System.assertNotEquals(null, rejection(markupJson('[{"t":"box","p":1,"c":"red","w":2,"pts":[1,1,2]}]')));
        System.assertNotEquals(null, rejection(markupJson('[{"t":"pen","p":1,"c":"red","w":2,"pts":[1,1,"a",2]}]')));
        System.assertNotEquals(
            null,
            rejection(markupJson('[{"t":"box","p":1,"c":"red","w":2,"pts":[1,1,900,2]}]')),
            'outside the page'
        );
        System.assertNotEquals(
            null,
            rejection(markupJson('[{"t":"stamp","p":1,"c":"red","fs":16,"r":0,"pts":[1,1],"s":"<script>"}]')),
            'only the listed stamps'
        );
        System.assertNotEquals(
            null,
            rejection(markupJson('[{"t":"stamp","p":1,"c":"red","fs":16,"r":45,"pts":[1,1],"s":"Revise"}]')),
            'rotation must be a quarter turn'
        );
        System.assertNotEquals(
            null,
            rejection(markupJson('[{"t":"text","p":1,"c":"red","fs":12,"r":0,"pts":[1,1],"s":"  "}]'))
        );
        System.assertNotEquals(
            null,
            rejection(
                markupJson('[{"t":"text","p":1,"c":"red","fs":12,"r":0,"pts":[1,1],"s":"' + 'x'.repeat(501) + '"}]')
            ),
            'text at most 500 characters'
        );
        System.assertNotEquals(null, rejection('{"pages":{"0":' + BOX + '},"marks":[{}]}'), 'page 0');
        System.assertNotEquals(null, rejection('{"pages":{"1":[0,0,0,842]},"marks":[{}]}'), 'empty page box');

        List<String> many = new List<String>();
        for (Integer i = 0; i < 501; i++) {
            many.add('{"t":"line","p":1,"c":"red","w":1,"pts":[1,1,2,2]}');
        }
        System.assert(rejection(markupJson('[' + String.join(many, ',') + ']')).contains('500'), 'at most 500 marks');
        System.assert(rejection('x'.repeat(102401)).contains('too large'), 'at most 100 KB');
    }

    @IsTest
    static void summaryListsCountsPagesAndStampsOnly() {
        System.assertEquals(null, DocGenSignerMarkup.summary(null));
        System.assertEquals(null, DocGenSignerMarkup.summary('garbage'));
        System.assertEquals(0, DocGenSignerMarkup.countMarks('garbage'));
        String json =
            '{"v":1,"pages":{"1":' +
            BOX +
            ',"4":' +
            BOX +
            '},"marks":[' +
            '{"t":"box","p":4,"c":"red","w":2,"pts":[1,1,2,2]},' +
            '{"t":"text","p":1,"c":"red","fs":12,"r":0,"pts":[1,1],"s":"secret note"},' +
            '{"t":"stamp","p":1,"c":"red","fs":16,"r":0,"pts":[5,5],"s":"Approved"}]}';
        String line = DocGenSignerMarkup.summary(DocGenSignerMarkup.normalize(json));
        System.assertEquals('3 marks on pages 1, 4. Stamp: Approved', line);
        System.assert(!line.contains('secret'), 'free text never reaches the certificate');
    }

    // ---- Saving the marks ----

    @IsTest
    static void signerMarksAreSavedCheckedAndCanBeCleared() {
        orgAllows(true);
        String token = signerFor(template(true), false);
        Test.startTest();
        Map<String, Object> saved = DocGenSignatureController.saveSignerMarkup(token, TWO_MARKS);
        Test.stopTest();
        System.assertEquals(true, saved.get('success'));
        System.assertEquals(2, saved.get('marks'));
        String stored = signerRow(token).Signer_Markup_Json__c;
        System.assert(stored.contains('"Approved"'), stored);
        System.assert(!stored.contains('extra'), 'stored copy is the rebuilt one');

        Map<String, Object> bad = DocGenSignatureController.saveSignerMarkup(token, markupJson('[{"t":"x"}]'));
        System.assertEquals(false, bad.get('success'));
        System.assertNotEquals(
            null,
            signerRow(token).Signer_Markup_Json__c,
            'a refused save keeps the last good marks'
        );

        DocGenSignatureController.saveSignerMarkup(token, '');
        System.assertEquals(null, signerRow(token).Signer_Markup_Json__c, 'blank clears marks from an earlier try');
    }

    @IsTest
    static void marksAreRefusedWhenDrawingIsOff() {
        String token = signerFor(template(false), false); // no switch on anywhere
        Boolean refused = false;
        try {
            DocGenSignatureController.saveSignerMarkup(token, TWO_MARKS);
        } catch (AuraHandledException ex) {
            refused = true;
        }
        System.assert(refused, 'drawing off: marks are refused on the server too');
        System.assertEquals(null, signerRow(token).Signer_Markup_Json__c);
    }

    @IsTest
    static void marksAreRefusedOnceTheSignerHasSigned() {
        orgAllows(true);
        String token = signerFor(template(true), false);
        DocGen_Signer__c row = signerRow(token);
        row.Status__c = 'Signed';
        update row;
        Boolean refused = false;
        try {
            DocGenSignatureController.saveSignerMarkup(token, TWO_MARKS);
        } catch (AuraHandledException ex) {
            refused = true;
        }
        System.assert(refused, 'a signed signer cannot change their marks');
        Boolean badToken = false;
        try {
            DocGenSignatureController.saveSignerMarkup('nope', TWO_MARKS);
        } catch (AuraHandledException ex) {
            badToken = true;
        }
        System.assert(badToken, 'malformed token refused');
    }

    @IsTest
    static void certificateListsEachSignersMarks() {
        orgAllows(true);
        String token = signerFor(template(true), false);
        DocGenSignatureController.saveSignerMarkup(token, TWO_MARKS);
        Test.startTest();
        Map<String, Object> cert = DocGenSignatureController.getSignatureCertificate(token);
        Test.stopTest();
        List<Object> roster = (List<Object>) cert.get('signers');
        Map<String, Object> me = (Map<String, Object>) roster[0];
        System.assertEquals('2 marks on page 1. Stamp: Approved', me.get('markup'));
    }

    // ---- Declining with marks ----

    @IsTest
    static void declineWithMarksSavesAProtectedMarkupFile() {
        orgAllows(true);
        String token = signerFor(template(true), false);
        String uploadId = 'abcdef0123456789abcdef0123456789';
        List<String> parts = stage(token, uploadId);
        Test.startTest();
        Map<String, Object> result = DocGenSignatureController.declineSignatureWithMarkup(
            token,
            'Clause 4 is wrong',
            '1.1.1.1',
            'ua',
            TWO_MARKS,
            uploadId,
            parts
        );
        Test.stopTest();
        System.assertEquals(true, result.get('success'), String.valueOf(result));
        System.assertEquals(true, result.get('markupSaved'));

        DocGen_Signer__c row = signerRow(token);
        System.assertEquals('Declined', row.Status__c);
        System.assert(row.Signer_Markup_Json__c.contains('Approved'), 'marks kept on the signer');
        DocGen_Signature_Request__c req = [
            SELECT Status__c, Protected_Markup_Content_Document_Id__c
            FROM DocGen_Signature_Request__c
            WHERE Id = :row.Signature_Request__c
        ];
        System.assertNotEquals(null, req.Protected_Markup_Content_Document_Id__c);
        ContentVersion file = [
            SELECT Title, ContentDocumentId
            FROM ContentVersion
            WHERE ContentDocumentId = :req.Protected_Markup_Content_Document_Id__c
        ];
        System.assertEquals('Markup Contract - Markup (declined) by Pat Reviewer', file.Title);
        System.assertEquals(
            0,
            [SELECT COUNT() FROM ContentVersion WHERE Title LIKE 'docgen_sigupload_%'],
            'staged parts are cleaned up'
        );

        Boolean blocked = false;
        try {
            delete new ContentDocument(Id = file.ContentDocumentId);
        } catch (DmlException ex) {
            blocked = true;
        }
        System.assert(blocked, 'the markup file is protected like a signed file');

        Boolean locked = false;
        try {
            update new DocGen_Signature_Request__c(Id = req.Id, Protected_Markup_Content_Document_Id__c = null);
        } catch (DmlException ex) {
            locked = true;
        }
        System.assert(locked, 'the reference that protects the file cannot be cleared');
    }

    @IsTest
    static void declineWithMarksNeedsMarks() {
        orgAllows(true);
        String token = signerFor(template(true), false);
        Map<String, Object> result = DocGenSignatureController.declineSignatureWithMarkup(
            token,
            'reason',
            '1.1.1.1',
            'ua',
            markupJson('[]'),
            'abcdef0123456789abcdef0123456789',
            new List<String>()
        );
        System.assertEquals(false, result.get('success'));
        System.assertEquals('Pending', signerRow(token).Status__c);
    }

    @IsTest
    static void aRefusedDeclineSavesNothing() {
        orgAllows(true);
        Id tplId = template(true);
        update new DocGen_Template__c(Id = tplId, Hide_Signer_Decline__c = true);
        String token = signerFor(tplId, false);
        String uploadId = 'fedcba9876543210fedcba9876543210';
        List<String> parts = stage(token, uploadId);
        Test.startTest();
        Map<String, Object> result = DocGenSignatureController.declineSignatureWithMarkup(
            token,
            'reason',
            '1.1.1.1',
            'ua',
            TWO_MARKS,
            uploadId,
            parts
        );
        Test.stopTest();
        System.assertEquals(false, result.get('success'), 'Decline is hidden for this template');
        DocGen_Signer__c row = signerRow(token);
        System.assertEquals('Pending', row.Status__c);
        System.assertEquals(null, row.Signer_Markup_Json__c, 'marks rolled back');
        System.assertEquals(
            0,
            [SELECT COUNT() FROM ContentVersion WHERE Title LIKE '%Markup (declined)%'],
            'markup file rolled back'
        );
    }

    // ---- Senders set the request switch ----

    @IsTest
    static void flowActionSetsTheRequestSwitch() {
        insert new DocGen_Settings__c(
            SetupOwnerId = UserInfo.getOrganizationId(),
            Experience_Site_Url__c = 'https://portwood-test.my.salesforce-sites.com'
        );
        Account record = new Account(Name = 'Markup Flow');
        insert record;
        ContentVersion file = new ContentVersion(
            Title = 'Drawing Set',
            PathOnClient = 'Drawing Set.pdf',
            VersionData = Blob.valueOf('%PDF-1.4\nflow fixture\n%%EOF'),
            FirstPublishLocationId = record.Id
        );
        insert file;

        List<DocGenSendRecordPdfsFlowAction.Request> reqs = new List<DocGenSendRecordPdfsFlowAction.Request>();
        for (Boolean drawing : new List<Boolean>{ true, null }) {
            DocGenSendRecordPdfsFlowAction.Request req = new DocGenSendRecordPdfsFlowAction.Request();
            req.relatedRecordId = record.Id;
            req.fileIds = new List<String>{ file.Id };
            DocGenSigner s = new DocGenSigner();
            s.name = 'Reviewer';
            s.email = 'reviewer@example.invalid';
            req.signerRecords = new List<DocGenSigner>{ s };
            req.sendEmails = false;
            req.requireEmailVerification = false;
            req.allowDrawingTools = drawing;
            reqs.add(req);
        }
        Test.startTest();
        List<DocGenSendRecordPdfsFlowAction.Result> results = DocGenSendRecordPdfsFlowAction.send(reqs);
        Test.stopTest();
        System.assert(results[0].success, results[0].errorMessage);
        System.assert(results[1].success, results[1].errorMessage);
        System.assertEquals(
            true,
            [
                SELECT Signer_Drawing_Enabled__c
                FROM DocGen_Signature_Request__c
                WHERE Id = :results[0].signatureRequestId
            ]
            .Signer_Drawing_Enabled__c
        );
        System.assertEquals(
            false,
            [
                SELECT Signer_Drawing_Enabled__c
                FROM DocGen_Signature_Request__c
                WHERE Id = :results[1].signatureRequestId
            ]
            .Signer_Drawing_Enabled__c,
            'blank input leaves drawing off'
        );
    }
}
