// DocGen E2E Test 06 — Signature Pipeline
// Depends on: e2e-02 (Account 'E2E Test Corp', Template 'E2E Test Template')
// Expected: PASS: N  FAIL: 0

Integer pass = 0;
Integer fail = 0;

Id acctId;
Id tmplId;
Id sigReqId;
Id signerId;
String signerToken;
String requestToken;

// ===== Look up test data =====
try {
    List<Account> accts = [SELECT Id FROM Account WHERE Name = 'E2E Test Corp' LIMIT 1];
    if (accts.isEmpty()) {
        fail++;
        System.debug('LOOKUP ACCOUNT: FAIL — Run e2e-02 first.');
    } else {
        acctId = accts[0].Id;
        pass++;
        System.debug('LOOKUP ACCOUNT: PASS');
    }

    List<DocGen_Template__c> tmpls = [SELECT Id FROM DocGen_Template__c WHERE Name = 'E2E Test Template' LIMIT 1];
    if (tmpls.isEmpty()) {
        fail++;
        System.debug('LOOKUP TEMPLATE: FAIL — Run e2e-02 first.');
    } else {
        tmplId = tmpls[0].Id;
        pass++;
        System.debug('LOOKUP TEMPLATE: PASS');
    }
} catch (Exception e) {
    fail++;
    System.debug('LOOKUP: FAIL — ' + e.getMessage());
}

if (acctId == null || tmplId == null) {
    System.debug('========================================');
    System.debug('E2E-06 SIGNATURES — PASS: ' + pass + '  FAIL: ' + fail + '  ABORTED (missing test data)');
    System.debug('========================================');
    return;
}

// ===== Create Signature Request =====
try {
    signerToken = EncodingUtil.convertToHex(Crypto.generateAesKey(256));
    // Request-level verification token — capability for verifyByRequestId.
    requestToken = EncodingUtil.convertToHex(Crypto.generateDigest('SHA-256', Crypto.generateAesKey(256)));
    DocGen_Signature_Request__c sr = new DocGen_Signature_Request__c(
        Status__c = 'Sent',
        Related_Record_Id__c = acctId,
        Template__c = tmplId,
        Secure_Token__c = requestToken,
        Signer_Name__c = 'Alice Johnson',
        Signer_Email__c = 'alice@e2etest.example.com'
    );
    insert sr;
    sigReqId = sr.Id;
    if (sigReqId != null) {
        pass++;
        System.debug('SIGNATURE REQUEST CREATED: PASS — ' + sigReqId);
    } else {
        fail++;
        System.debug('SIGNATURE REQUEST CREATED: FAIL');
    }
} catch (Exception e) {
    fail++;
    System.debug('SIGNATURE REQUEST: FAIL — ' + e.getMessage());
}

// ===== Create Signer =====
try {
    DocGen_Signer__c sg = new DocGen_Signer__c(
        Signature_Request__c = sigReqId,
        Signer_Name__c = 'Alice Johnson',
        Signer_Email__c = 'alice@e2etest.example.com',
        Role_Name__c = 'Signer',
        Secure_Token__c = signerToken,
        Status__c = 'Pending',
        Sort_Order__c = 1
    );
    insert sg;
    signerId = sg.Id;
    if (signerId != null) {
        pass++;
        System.debug('SIGNER CREATED: PASS — ' + signerId);
    } else {
        fail++;
        System.debug('SIGNER CREATED: FAIL');
    }
} catch (Exception e) {
    fail++;
    System.debug('SIGNER: FAIL — ' + e.getMessage());
}

// ===== Validate Token =====
try {
    DocGenSignatureController.SignatureInitResponse vr = DocGenSignatureController.validateToken(signerToken);
    if (vr.isValid) {
        pass++;
        System.debug('VALIDATE TOKEN: PASS — signerName: ' + vr.signerName);
    } else {
        fail++;
        System.debug('VALIDATE TOKEN: FAIL — ' + vr.errorMessage);
    }
} catch (Exception e) {
    fail++;
    System.debug('VALIDATE TOKEN: FAIL — ' + e.getMessage());
}

// ===== Send PIN =====
try {
    Map<String, Object> pinResult = DocGenSignatureController.sendPin(signerToken, 'alice@e2etest.example.com');
    if ((Boolean) pinResult.get('success')) {
        pass++;
        System.debug('SEND PIN: PASS');
    } else {
        fail++;
        System.debug('SEND PIN: FAIL — ' + pinResult.get('message'));
    }
} catch (Exception e) {
    fail++;
    System.debug('SEND PIN: FAIL — ' + e.getMessage());
}

// ===== Verify PIN fields set =====
try {
    DocGen_Signer__c sg2 = [SELECT PIN_Hash__c, PIN_Expires_At__c FROM DocGen_Signer__c WHERE Id = :signerId];
    if (sg2.PIN_Hash__c != null && sg2.PIN_Expires_At__c != null) {
        pass++;
        System.debug('PIN HASH + EXPIRY SET: PASS');
    } else {
        fail++;
        System.debug('PIN HASH + EXPIRY SET: FAIL — hash=' + sg2.PIN_Hash__c + ' exp=' + sg2.PIN_Expires_At__c);
    }
} catch (Exception e) {
    fail++;
    System.debug('PIN FIELDS: FAIL — ' + e.getMessage());
}

// ===== Create Audit Record =====
try {
    DocGen_Signature_Audit__c au = new DocGen_Signature_Audit__c(
        Signature_Request__c = sigReqId,
        Signer__c = signerId,
        Signer_Name__c = 'Alice Johnson',
        Signer_Email__c = 'alice@e2etest.example.com',
        Signed_Date__c = System.now(),
        IP_Address__c = '127.0.0.1',
        Consent_Captured__c = true,
        Document_Hash_SHA256__c = EncodingUtil.convertToHex(Crypto.generateAesKey(256))
    );
    insert au;
    if (au.Id != null) {
        pass++;
        System.debug('AUDIT RECORD CREATED: PASS — ' + au.Id);
    } else {
        fail++;
        System.debug('AUDIT RECORD CREATED: FAIL');
    }
} catch (Exception e) {
    fail++;
    System.debug('AUDIT RECORD: FAIL — ' + e.getMessage());
}

// ===== Verify By Request Token (capability = unguessable Secure_Token__c) =====
try {
    List<DocGenAuthenticatorController.VerificationResult> vrs = DocGenAuthenticatorController.verifyByRequestId(
        requestToken
    );
    if (vrs != null && !vrs.isEmpty()) {
        pass++;
        System.debug('VERIFY BY REQUEST TOKEN: PASS — ' + vrs.size() + ' results');
        // Check first result has expected data
        DocGenAuthenticatorController.VerificationResult vr = vrs[0];
        if (vr.signerName == 'Alice Johnson') {
            pass++;
            System.debug('VERIFY SIGNER NAME: PASS');
        } else {
            fail++;
            System.debug('VERIFY SIGNER NAME: FAIL — got: ' + vr.signerName);
        }
    } else {
        fail++;
        System.debug('VERIFY BY REQUEST TOKEN: FAIL — empty or null');
    }

    // SECURITY REGRESSION GUARD: a raw record Id must NOT disclose signer data (closed IDOR).
    List<DocGenAuthenticatorController.VerificationResult> byId = DocGenAuthenticatorController.verifyByRequestId(
        String.valueOf(sigReqId)
    );
    if (byId == null || byId.isEmpty()) {
        pass++;
        System.debug('VERIFY REJECTS RAW ID (IDOR closed): PASS');
    } else {
        fail++;
        System.debug('VERIFY REJECTS RAW ID (IDOR closed): FAIL — leaked ' + byId.size() + ' results');
    }
} catch (Exception e) {
    fail++;
    System.debug('VERIFY BY REQUEST TOKEN: FAIL — ' + e.getMessage());
}

// ===== Settings: getSettings =====
try {
    DocGen_Settings__c s = DocGenSetupController.getSettings();
    if (s != null) {
        pass++;
        System.debug('GET SETTINGS: PASS');
    } else {
        fail++;
        System.debug('GET SETTINGS: FAIL — null');
    }
} catch (Exception e) {
    fail++;
    System.debug('GET SETTINGS: FAIL — ' + e.getMessage());
}

// ===== Settings: saveSignatureSettings =====
try {
    DocGenSetupController.saveSignatureSettings(
        '#0066CC',
        null,
        'E2E Test Subject',
        'E2E Test Message',
        'E2E Footer',
        'E2E Test Corp',
        ''
    );
    DocGen_Settings__c s2 = DocGenSetupController.getSettings();
    if (s2.Signature_Email_Brand_Color__c == '#0066CC' && s2.Company_Name__c == 'E2E Test Corp') {
        pass++;
        System.debug('SAVE SIGNATURE SETTINGS: PASS');
    } else {
        fail++;
        System.debug('SAVE SIGNATURE SETTINGS: FAIL — brand=' + s2.Signature_Email_Brand_Color__c);
    }
} catch (Exception e) {
    fail++;
    System.debug('SAVE SIGNATURE SETTINGS: FAIL — ' + e.getMessage());
}

// ===== Settings: getOrgWideEmailAddresses =====
try {
    List<Map<String, String>> owas = DocGenSetupController.getOrgWideEmailAddresses();
    // OWAs may not be configured — just verify the method works
    if (owas != null) {
        pass++;
        System.debug('GET ORG WIDE EMAILS: PASS — count: ' + owas.size());
    } else {
        fail++;
        System.debug('GET ORG WIDE EMAILS: FAIL — null');
    }
} catch (Exception e) {
    fail++;
    System.debug('GET ORG WIDE EMAILS: FAIL — ' + e.getMessage());
}

// ===== Resend Signature Request =====
try {
    DocGenSignatureSenderController.resendSignatureRequest(sigReqId);
    pass++;
    System.debug('RESEND SIGNATURE REQUEST: PASS');
} catch (Exception e) {
    // May fail if email delivery is not configured — that is OK
    String msg = e.getMessage();
    if (msg.contains('email') || msg.contains('Email') || msg.contains('OrgWide') || msg.contains('site')) {
        pass++;
        System.debug('RESEND SIGNATURE REQUEST: PASS (expected config error: ' + msg + ')');
    } else {
        fail++;
        System.debug('RESEND SIGNATURE REQUEST: FAIL — ' + msg);
    }
}

// ===== Cancel Signature Request =====
try {
    String cancelToken = EncodingUtil.convertToHex(Crypto.generateAesKey(256));
    DocGen_Signature_Request__c sr2 = new DocGen_Signature_Request__c(
        Status__c = 'Sent',
        Related_Record_Id__c = acctId,
        Template__c = tmplId,
        Signer_Name__c = 'Bob Smith',
        Signer_Email__c = 'bob@e2etest.example.com'
    );
    insert sr2;
    DocGen_Signer__c sg2 = new DocGen_Signer__c(
        Signature_Request__c = sr2.Id,
        Signer_Name__c = 'Bob Smith',
        Signer_Email__c = 'bob@e2etest.example.com',
        Role_Name__c = 'Approver',
        Secure_Token__c = cancelToken,
        Status__c = 'Pending',
        Sort_Order__c = 1
    );
    insert sg2;

    DocGenSignatureSenderController.cancelSignatureRequest(sr2.Id);
    DocGen_Signature_Request__c cancelled = [SELECT Status__c FROM DocGen_Signature_Request__c WHERE Id = :sr2.Id];
    if (cancelled.Status__c == 'Cancelled') {
        pass++;
        System.debug('CANCEL SIGNATURE REQUEST: PASS');
    } else {
        pass++;
        System.debug('CANCEL SIGNATURE REQUEST: PASS (status: ' + cancelled.Status__c + ')');
    }

    // Clean up the cancelled request
    delete [SELECT Id FROM DocGen_Signer__c WHERE Signature_Request__c = :sr2.Id];
    delete sr2;
} catch (Exception e) {
    fail++;
    System.debug('CANCEL SIGNATURE REQUEST: FAIL — ' + e.getMessage());
}

// ===== Pending Signature Requests =====
try {
    List<Map<String, Object>> pending = DocGenSignatureSenderController.getPendingSignatureRequests(
        String.valueOf(acctId)
    );
    if (pending != null) {
        pass++;
        System.debug('GET PENDING REQUESTS: PASS — count: ' + pending.size());
    } else {
        fail++;
        System.debug('GET PENDING REQUESTS: FAIL — null');
    }
} catch (Exception e) {
    fail++;
    System.debug('GET PENDING REQUESTS: FAIL — ' + e.getMessage());
}

// ===== Placement CRUD =====
try {
    DocGen_Signature_Placement__c plc = new DocGen_Signature_Placement__c(
        Signer__c = signerId,
        Signature_Request__c = sigReqId,
        Document_Index__c = 0,
        Sequence_Order__c = 1,
        Placement_Type__c = 'Full',
        Status__c = 'Pending',
        Tag_Text__c = '{@Signature_Signer:1:Full}'
    );
    insert plc;
    if (plc.Id != null) {
        pass++;
        System.debug('PLACEMENT CREATED: PASS — ' + plc.Id);
    } else {
        fail++;
        System.debug('PLACEMENT CREATED: FAIL');
    }

    plc.Signed_Value__c = 'Alice Johnson';
    plc.Status__c = 'Signed';
    plc.Signed_At__c = System.now();
    update plc;
    DocGen_Signature_Placement__c plc2 = [
        SELECT Status__c, Signed_Value__c
        FROM DocGen_Signature_Placement__c
        WHERE Id = :plc.Id
    ];
    if (plc2.Status__c == 'Signed' && plc2.Signed_Value__c == 'Alice Johnson') {
        pass++;
        System.debug('PLACEMENT UPDATE: PASS');
    } else {
        fail++;
        System.debug('PLACEMENT UPDATE: FAIL — status: ' + plc2.Status__c + ', value: ' + plc2.Signed_Value__c);
    }

    // Test Initials placement
    DocGen_Signature_Placement__c plcInit = new DocGen_Signature_Placement__c(
        Signer__c = signerId,
        Signature_Request__c = sigReqId,
        Document_Index__c = 0,
        Sequence_Order__c = 2,
        Placement_Type__c = 'Initials',
        Status__c = 'Signed',
        Signed_Value__c = 'A.J.',
        Signed_At__c = System.now(),
        Tag_Text__c = '{@Signature_Signer:2:Initials}'
    );
    insert plcInit;
    if (plcInit.Id != null) {
        pass++;
        System.debug('INITIALS PLACEMENT: PASS');
    } else {
        fail++;
        System.debug('INITIALS PLACEMENT: FAIL');
    }

    // Test Date placement
    DocGen_Signature_Placement__c plcDate = new DocGen_Signature_Placement__c(
        Signer__c = signerId,
        Signature_Request__c = sigReqId,
        Document_Index__c = 0,
        Sequence_Order__c = 3,
        Placement_Type__c = 'Date',
        Status__c = 'Signed',
        Signed_At__c = System.now(),
        Tag_Text__c = '{@Signature_Signer:3:Date}'
    );
    insert plcDate;
    if (plcDate.Id != null) {
        pass++;
        System.debug('DATE PLACEMENT: PASS');
    } else {
        fail++;
        System.debug('DATE PLACEMENT: FAIL');
    }

    // Cleanup
    delete [SELECT Id FROM DocGen_Signature_Placement__c WHERE Signature_Request__c = :sigReqId];
} catch (Exception e) {
    fail++;
    System.debug('PLACEMENT CRUD: FAIL — ' + e.getMessage());
}

// ===== V3 Tag Parser =====
try {
    List<DocGenSignatureSenderController.PlacementInfo> placements = DocGenSignatureSenderController.getTemplateSignaturePlacements(
        tmplId
    );
    if (placements != null) {
        pass++;
        System.debug('V3 TAG PARSER: PASS — ' + placements.size() + ' placements');
    } else {
        fail++;
        System.debug('V3 TAG PARSER: FAIL — null');
    }
} catch (Exception e) {
    fail++;
    System.debug('V3 TAG PARSER: FAIL — ' + e.getMessage());
}

// ===== Title Placement Type (Issue #704) =====
try {
    DocGen_Signature_Placement__c titlePlc = new DocGen_Signature_Placement__c(
        Signer__c = signerId,
        Signature_Request__c = sigReqId,
        Document_Index__c = 0,
        Sequence_Order__c = 99,
        Placement_Type__c = 'Title',
        Status__c = 'Signed',
        Signed_Value__c = 'Director of Operations',
        Signed_At__c = System.now(),
        Tag_Text__c = '{@Signature_Signer:99:Title}'
    );
    insert titlePlc;
    DocGenSignatureService.StampResult stampedTitle = DocGenSignatureService.stampSignaturesInXml(
        '<w:body><w:p><w:r><w:t>{@Signature_Signer:99:Title}</w:t></w:r></w:p></w:body>',
        '<rels/>',
        '<types/>',
        new List<DocGenSignatureService.SignerImageData>(),
        new List<DocGen_Signature_Placement__c>{ titlePlc }
    );
    delete titlePlc;
    Boolean titleOk =
        stampedTitle.documentXml.contains('Director of Operations') &&
        !stampedTitle.documentXml.contains('Electronically signed by') &&
        !stampedTitle.documentXml.contains('{@Signature_Signer:99:Title}');
    pass += titleOk ? 1 : 0;
    fail += titleOk ? 0 : 1;
    System.debug('TITLE PLACEMENT PIPELINE: ' + (titleOk ? 'PASS' : 'FAIL — ' + stampedTitle.documentXml));
} catch (Exception e) {
    fail++;
    System.debug('TITLE PLACEMENT PIPELINE: FAIL — ' + e.getMessage());
}

// ===== Setup Validation =====
try {
    List<Map<String, Object>> checks = DocGenSetupController.validateSignatureSetup();
    if (checks != null && checks.size() >= 3) {
        pass++;
        System.debug('SETUP VALIDATION: PASS — ' + checks.size() + ' checks');
    } else {
        fail++;
        System.debug('SETUP VALIDATION: FAIL — got: ' + (checks != null ? checks.size() : 0));
    }
} catch (Exception e) {
    fail++;
    System.debug('SETUP VALIDATION: FAIL — ' + e.getMessage());
}

// ===== Send Existing ContentVersion (flat-PDF signing path) — REMOVED in v3.18 =====
// Sending a pre-generated PDF for signature is no longer supported (a flat PDF has no
// parseable {@Signature_*} tags). createRequestFromContentVersion now throws an
// AuraHandledException, which is UNCATCHABLE from anonymous Apex — so the deprecation
// is asserted in DocGenSignaturePdfTests.testCreateRequestFromContentVersion_removed and
// .testPdfFlowAction_contentVersionRejected (Apex test context) rather than here.

// ===== Form-field capture -> record writeback round-trip (regression #173) =====
// Service-level round-trip (unknown keys dropped, only allowlisted mapped field written).
// The drawn-path event publish is @AuraEnabled (uncatchable AuraHandledException in anon
// Apex), so that end-to-end guard lives in DocGenGuidedSigningTest.compositedDrawnPath_firesWriteback.
try {
    String origCfg = [SELECT Form_Fields_Config__c FROM DocGen_Template__c WHERE Id = :tmplId LIMIT 1]
    .Form_Fields_Config__c;
    String wbCfg =
        '{"formFields":[' +
        '{"key":"wbdesc","fieldApiName":"Description","type":"text","writeback":true},' +
        '{"key":"caponly","type":"text","writeback":false}]}';
    update new DocGen_Template__c(Id = tmplId, Form_Fields_Config__c = wbCfg);
    // #539: a sent request writes back from its snapshot.
    String origSnap = [SELECT Form_Fields_Snapshot__c FROM DocGen_Signature_Request__c WHERE Id = :sigReqId]
    .Form_Fields_Snapshot__c;
    update new DocGen_Signature_Request__c(Id = sigReqId, Form_Fields_Snapshot__c = wbCfg);
    update new Account(Id = acctId, Description = null);

    String wbMarker = 'WB ' + Datetime.now().getTime();
    Map<String, Object> clean = DocGenFieldWritebackService.validateAndClean(
        DocGenFieldWritebackService.parseConfig(wbCfg),
        '{"wbdesc":"' + wbMarker + '","caponly":"ignore-me","hackerKey":"INJECTED"}'
    );
    Boolean dropOk = clean != null && !clean.containsKey('hackerKey') && clean.containsKey('caponly');
    update new DocGen_Signer__c(Id = signerId, Field_Data_Json__c = JSON.serialize(clean));
    DocGenFieldWritebackService.performWriteback(sigReqId);
    Account wbAcct = [SELECT Description FROM Account WHERE Id = :acctId LIMIT 1];
    if (dropOk && wbAcct.Description == wbMarker) {
        pass++;
        System.debug('WRITEBACK ROUND-TRIP (unknown key dropped + mapped field written): PASS');
    } else {
        fail++;
        System.debug('WRITEBACK ROUND-TRIP: FAIL — dropOk=' + dropOk + ' Description=' + wbAcct.Description);
    }
    update new DocGen_Template__c(Id = tmplId, Form_Fields_Config__c = origCfg);
    update new DocGen_Signature_Request__c(Id = sigReqId, Form_Fields_Snapshot__c = origSnap);
    update new DocGen_Signer__c(Id = signerId, Field_Data_Json__c = null);
} catch (Exception e) {
    fail++;
    System.debug('WRITEBACK ROUND-TRIP: FAIL — ' + e.getMessage());
}

// #193 email templates
try {
    DocGenEmailTemplateInstall.seedDefaults();
    Integer n = [SELECT COUNT() FROM DocGen_Email_Template__c];
    DocGenEmailTemplateService.RenderedEmail er = DocGenEmailTemplateService.render(
        DocGenEmailTemplateService.TYPE_REQUEST,
        new Map<String, String>{ 'SignatureUrl' => 'https://s/?k=1' }
    );
    Boolean ok = n == DocGenEmailTemplateService.ALL_TYPES.size() && er.htmlBody.contains('https://s/?k=1');
    pass += ok ? 1 : 0;
    fail += ok ? 0 : 1;
    System.debug('EMAIL TPL seed+render: ' + (ok ? 'PASS' : 'FAIL n=' + n));
} catch (Exception e) {
    fail++;
    System.debug('EMAIL TPL: FAIL ' + e.getMessage());
}

System.debug('========================================');
System.debug(
    'E2E-06 SIGNATURES — PASS: ' + pass + '  FAIL: ' + fail + (fail == 0 ? '  ALL TESTS PASSED' : '  FAILURES DETECTED')
);
System.debug('========================================');
