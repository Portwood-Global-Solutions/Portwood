// DocGen E2E Test 06f — Signer comment box (#776)
// Run: sf apex run --target-org <org> -f scripts/e2e-06f-signer-comments.apex
// Standalone. Everything it creates, including the settings change, rolls back.
// Expected: PASS: N  FAIL: 0
//
// Rule under test: the box shows when the org switch (Allow Signer Comments) is on,
// for every template, OR when a template's own Signer Comment Box is on. A request
// with no template follows the org switch or its own request switch. saveSignerComment re-checks it.

Savepoint sp = Database.setSavepoint();
Integer pass = 0;
Integer fail = 0;

try {
    List<DocGen_Template__c> tmpls = new List<DocGen_Template__c>();
    for (Boolean enabled : new List<Boolean>{ true, false }) {
        tmpls.add(
            new DocGen_Template__c(
                Name = 'E2E 776 ' + (enabled ? 'On' : 'Off') + ' ' + Crypto.getRandomInteger(),
                Type__c = 'HTML',
                Output_Format__c = 'PDF',
                Base_Object_API__c = 'Account',
                Query_Config__c = 'Name',
                Signer_Comment_Enabled__c = enabled
            )
        );
    }
    insert tmpls;
    List<Id> tmplIds = new List<Id>{ tmpls[0].Id, tmpls[1].Id, null };
    List<DocGen_Signature_Request__c> reqs = new List<DocGen_Signature_Request__c>();
    for (Id t : tmplIds) {
        reqs.add(
            new DocGen_Signature_Request__c(Status__c = 'Sent', Template__c = t, Require_Email_Verification__c = false)
        );
    }
    insert reqs;
    List<String> tokens = new List<String>();
    List<DocGen_Signer__c> signers = new List<DocGen_Signer__c>();
    for (Integer i = 0; i < reqs.size(); i++) {
        String tok = EncodingUtil.convertToHex(Crypto.generateAesKey(256));
        tokens.add(tok);
        signers.add(
            new DocGen_Signer__c(
                Signature_Request__c = reqs[i].Id,
                Signer_Name__c = 'E2E Signer ' + i,
                Signer_Email__c = 'e2e776-' + i + '@example.com',
                Role_Name__c = 'Signer',
                Secure_Token__c = tok,
                Status__c = 'Pending',
                Sort_Order__c = 1
            )
        );
    }
    insert signers;
    String onTok = tokens[0];
    String offTok = tokens[1];
    String noTplTok = tokens[2];

    // ===== 1. Org switch OFF: only the opted-in template shows the box =====
    DocGenSetupController.saveCommentSettings(false);
    Boolean a = DocGenSignatureController.validateToken(onTok).commentEnabled == true;
    Boolean b = DocGenSignatureController.validateToken(offTok).commentEnabled != true;
    Boolean c = DocGenSignatureController.validateToken(noTplTok).commentEnabled != true;
    if (a && b && c) {
        pass++;
    } else {
        fail++;
        System.debug('FAIL 1 org off: templateOn=' + a + ' templateOffHidden=' + b + ' noTemplateHidden=' + c);
    }

    // ===== 1b. Org switch OFF: the no-template request's own switch shows the box =====
    update new DocGen_Signature_Request__c(Id = reqs[2].Id, Signer_Comment_Enabled__c = true);
    Boolean g = DocGenSignatureController.validateToken(noTplTok).commentEnabled == true;
    update new DocGen_Signature_Request__c(Id = reqs[2].Id, Signer_Comment_Enabled__c = false);
    if (g && DocGenSignatureController.validateToken(noTplTok).commentEnabled != true) {
        pass++;
    } else {
        fail++;
        System.debug('FAIL 1b request switch: on=' + g);
    }

    // ===== 2. Server gate: a save is refused where the box is hidden =====
    Map<String, Object> refused = DocGenSignatureController.saveSignerComment(offTok, 'not allowed');
    if (refused.get('success') == false) {
        pass++;
    } else {
        fail++;
        System.debug('FAIL 2 save allowed while hidden: ' + refused);
    }

    // ===== 3. Org switch ON: every template and the no-template send show it =====
    DocGenSetupController.saveCommentSettings(true);
    Boolean d = DocGenSignatureController.validateToken(onTok).commentEnabled == true;
    Boolean e = DocGenSignatureController.validateToken(offTok).commentEnabled == true;
    Boolean f = DocGenSignatureController.validateToken(noTplTok).commentEnabled == true;
    if (d && e && f) {
        pass++;
    } else {
        fail++;
        System.debug('FAIL 3 org on: ' + d + ' ' + e + ' ' + f);
    }

    // ===== 4. Save trims and caps at 500, and a reload returns it =====
    Map<String, Object> saved = DocGenSignatureController.saveSignerComment(offTok, '  ' + 'y'.repeat(700) + '  ');
    DocGen_Signer__c row = [SELECT Signer_Comment__c FROM DocGen_Signer__c WHERE Secure_Token__c = :offTok];
    String reloaded = DocGenSignatureController.validateToken(offTok).signerComment;
    if (saved.get('success') == true && row.Signer_Comment__c.length() == 500 && reloaded == row.Signer_Comment__c) {
        pass++;
    } else {
        fail++;
        System.debug(
            'FAIL 4 save/cap/reload: ' +
                saved +
                ' len=' +
                (row.Signer_Comment__c == null ? 0 : row.Signer_Comment__c.length())
        );
    }

    // ===== 5. The drawn certificate's roster carries the comment =====
    DocGenSignatureController.saveSignerComment(onTok, 'Approved, revise page 2');
    Map<String, Object> cert = DocGenSignatureController.getSignatureCertificate(onTok);
    Map<String, Object> me = (Map<String, Object>) ((List<Object>) cert.get('signers'))[0];
    if (me.get('comment') == 'Approved, revise page 2') {
        pass++;
    } else {
        fail++;
        System.debug('FAIL 5 certificate roster comment: ' + me.get('comment'));
    }

    // ===== 6. The server certificate prints it, escaped =====
    DocGen_Signer__c htmlSigner = new DocGen_Signer__c(
        Signer_Name__c = 'E2E',
        Signer_Email__c = 'e2e776@example.com',
        Signer_Comment__c = '<b>ok</b>'
    );
    String block = DocGenSignatureService.buildVerificationBlockHtml(
        reqs[0].Id,
        new List<DocGen_Signer__c>{ htmlSigner }
    );
    if (block.contains('Comment: &quot;&lt;b&gt;ok&lt;/b&gt;&quot;')) {
        pass++;
    } else {
        fail++;
        System.debug('FAIL 6 server certificate comment line missing or unescaped');
    }

    // ===== 7. Sender email: the line is added when the template does not place it =====
    DocGenEmailTemplateService.RenderedEmail withComment = DocGenEmailTemplateService.render(
        DocGenEmailTemplateService.TYPE_SIGNER_COMPLETED,
        new Map<String, String>{
            'SignerName' => 'E2E',
            'RoleName' => 'Signer',
            'SignerComment' => 'Comment: "Looks good"'
        }
    );
    DocGenEmailTemplateService.RenderedEmail noComment = DocGenEmailTemplateService.render(
        DocGenEmailTemplateService.TYPE_SIGNER_COMPLETED,
        new Map<String, String>{ 'SignerName' => 'E2E', 'RoleName' => 'Signer' }
    );
    if (withComment.htmlBody.contains('Looks good') && !noComment.htmlBody.contains('Comment:')) {
        pass++;
    } else {
        fail++;
        System.debug('FAIL 7 sender email comment line');
    }

    // ===== 8. A signed signer cannot change the comment =====
    update new DocGen_Signer__c(Id = signers[0].Id, Status__c = 'Signed');
    Map<String, Object> late = DocGenSignatureController.saveSignerComment(onTok, 'changed after signing');
    DocGen_Signer__c after = [SELECT Signer_Comment__c FROM DocGen_Signer__c WHERE Id = :signers[0].Id];
    if (late.get('success') == false && after.Signer_Comment__c == 'Approved, revise page 2') {
        pass++;
    } else {
        fail++;
        System.debug('FAIL 8 comment changed after signing: ' + late);
    }
} catch (Exception ex) {
    fail++;
    System.debug('FAIL unexpected: ' + ex.getTypeName() + ' ' + ex.getMessage() + ' ' + ex.getStackTraceString());
}

Database.rollback(sp);
System.debug('========================================');
System.debug(
    'E2E-06F SIGNER COMMENTS — PASS: ' +
        pass +
        '  FAIL: ' +
        fail +
        (fail == 0 ? '  ALL TESTS PASSED' : '  FAILURES DETECTED')
);
System.debug('========================================');
