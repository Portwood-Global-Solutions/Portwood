// DocGen E2E Test 06e — Signer Inputs on a multi-signer request (#601)
// Standalone: builds its own Account, template, request and signers, then deletes them.
// Expected: PASS: N  FAIL: 0
//
// WHY THIS SCRIPT EXISTS
// ----------------------
// Before #601 every signer on a request was served every signer input, their
// answers were merged last-writer-wins, the drawn path stamped all of them at the
// same {?key} spot, and writeback was skipped whenever there was more than one
// signer. This proves, through the public entry points, that:
//   1. validateToken serves each signer ONLY the inputs assigned to them, and
//      hides an input whose {?key} tag is not placed in the document, whatever
//      its Required, Write Back or On Certificate settings,
//   2. an input with a Mapped Field arrives pre-filled with the record value
//      (and never exposes the field API name),
//   3. collectValues takes each answer from its owning signer only, and
//   4. performWriteback writes each mapped field on a multi-signer request.

Integer pass = 0;
Integer fail = 0;

String cfg =
    '{"formFields":[' +
    '{"key":"seller_po","label":"Seller PO","type":"text","required":true,' +
    '"fieldApiName":"Description","writeback":true,"signerRole":"Seller"},' +
    '{"key":"buyer_site","label":"Buyer site","type":"text","validation":"website",' +
    '"fieldApiName":"Website","writeback":true,"signerRole":"Buyer"},' +
    '{"key":"shared_note","label":"Note","type":"text"},' +
    '{"key":"unplaced_all","label":"Unplaced","type":"text","required":true,' +
    '"fieldApiName":"Phone","writeback":true,"listOnCertificate":true,"signerRole":"Seller"}]}';

Account acct = new Account(Name = 'E2E 06e Signer Inputs', Description = 'On the record');
insert acct;
DocGen_Template__c tmpl = new DocGen_Template__c(
    Name = 'E2E 06e Signer Inputs Template',
    Base_Object_API__c = 'Account',
    Type__c = 'HTML',
    Output_Format__c = 'PDF',
    Form_Fields_Config__c = cfg
);
insert tmpl;
DocGen_Signature_Request__c req = new DocGen_Signature_Request__c(
    Status__c = 'Sent',
    Related_Record_Id__c = acct.Id,
    Template__c = tmpl.Id,
    Secure_Token__c = EncodingUtil.convertToHex(Crypto.generateDigest('SHA-256', Crypto.generateAesKey(256))),
    Expires_At__c = System.now().addDays(30),
    // The send-time frozen document: {?seller_po} and {?buyer_site} are placed,
    // {?shared_note} and {?unplaced_all} are not — so neither is shown to anyone,
    // even though unplaced_all has Required, Write Back and On Certificate on.
    Frozen_Document__c = '{"v":1,"docs":[{"combinedDocumentXml":"<p>PO {?seller_po}</p><p>Site {?buyer_site|n/a}</p>"}]}'
);
insert req;

String sellerTok = EncodingUtil.convertToHex(
    Crypto.generateDigest('SHA-256', Blob.valueOf('s' + Crypto.getRandomLong()))
);
String buyerTok = EncodingUtil.convertToHex(
    Crypto.generateDigest('SHA-256', Blob.valueOf('b' + Crypto.getRandomLong()))
);
DocGen_Signer__c seller = new DocGen_Signer__c(
    Signature_Request__c = req.Id,
    Signer_Name__c = 'E2E Seller',
    Signer_Email__c = 'seller@e2etest.example.com',
    Role_Name__c = 'Seller',
    Secure_Token__c = sellerTok,
    Status__c = 'Pending',
    Sort_Order__c = 1
);
DocGen_Signer__c buyer = new DocGen_Signer__c(
    Signature_Request__c = req.Id,
    Signer_Name__c = 'E2E Buyer',
    Signer_Email__c = 'buyer@e2etest.example.com',
    Role_Name__c = 'Buyer',
    Secure_Token__c = buyerTok,
    Status__c = 'Pending',
    Sort_Order__c = 2
);
insert new List<DocGen_Signer__c>{ seller, buyer };

// ===== 1. Each signer is served only the inputs assigned to them =====
Map<String, Map<String, Object>> sellerFields = new Map<String, Map<String, Object>>();
Map<String, Map<String, Object>> buyerFields = new Map<String, Map<String, Object>>();
try {
    for (Object o : DocGenSignatureController.validateToken(sellerTok).formFields) {
        Map<String, Object> f = (Map<String, Object>) o;
        sellerFields.put((String) f.get('key'), f);
    }
    for (Object o : DocGenSignatureController.validateToken(buyerTok).formFields) {
        Map<String, Object> f = (Map<String, Object>) o;
        buyerFields.put((String) f.get('key'), f);
    }
    if (sellerFields.keySet().equals(new Set<String>{ 'seller_po' })) {
        pass++;
        System.debug('SELLER SEES OWN INPUTS ONLY: PASS');
    } else {
        fail++;
        System.debug('SELLER SEES OWN INPUTS ONLY: FAIL — ' + sellerFields.keySet());
    }
    if (buyerFields.keySet().equals(new Set<String>{ 'buyer_site' })) {
        pass++;
        System.debug('BUYER SEES OWN INPUTS ONLY: PASS');
    } else {
        fail++;
        System.debug('BUYER SEES OWN INPUTS ONLY: FAIL — ' + buyerFields.keySet());
    }
} catch (Exception e) {
    fail++;
    System.debug('PER-SIGNER INPUTS: FAIL — ' + e.getMessage());
}

// ===== 1b. An input whose {?key} tag is not placed in the document is not shown =====
if (!sellerFields.containsKey('shared_note') && !buyerFields.containsKey('shared_note')) {
    pass++;
    System.debug('UNPLACED INPUT HIDDEN: PASS');
} else {
    fail++;
    System.debug('UNPLACED INPUT HIDDEN: FAIL — shared_note was served to a signer');
}
if (!sellerFields.containsKey('unplaced_all') && !buyerFields.containsKey('unplaced_all')) {
    pass++;
    System.debug('UNPLACED INPUT HIDDEN WHATEVER ITS TOGGLES: PASS');
} else {
    fail++;
    System.debug('UNPLACED INPUT HIDDEN WHATEVER ITS TOGGLES: FAIL — unplaced_all was served to a signer');
}

// ===== 2. A Mapped Field pre-fills from the record; the API name never leaves =====
Map<String, Object> sellerPo = sellerFields.get('seller_po');
if (sellerPo != null && sellerPo.get('value') == 'On the record' && !sellerPo.containsKey('fieldApiName')) {
    pass++;
    System.debug('PREFILL FROM MAPPED FIELD: PASS');
} else {
    fail++;
    System.debug('PREFILL FROM MAPPED FIELD: FAIL — ' + sellerPo);
}
Map<String, Object> buyerSite = buyerFields.get('buyer_site');
if (buyerSite != null && !buyerSite.containsKey('value')) {
    pass++;
    System.debug('BLANK RECORD FIELD LEFT FOR SIGNER: PASS');
} else {
    fail++;
    System.debug('BLANK RECORD FIELD LEFT FOR SIGNER: FAIL — ' + buyerSite);
}

// ===== 2b. #371 — a text input's Validation format reaches its signer =====
// The rejection itself (an AuraHandledException) cannot be caught in anonymous
// Apex; DocGenFieldWritebackServiceTest covers it. This proves the format is
// served to the signing page and that a valid answer still saves.
if (
    buyerSite != null &&
    buyerSite.get('validation') == 'website' &&
    sellerPo != null &&
    !sellerPo.containsKey('validation')
) {
    pass++;
    System.debug('VALIDATION FORMAT SERVED TO SIGNER: PASS');
} else {
    fail++;
    System.debug('VALIDATION FORMAT SERVED TO SIGNER: FAIL — ' + buyerSite + ' / ' + sellerPo);
}
Map<String, Object> validSite = DocGenFieldWritebackService.validateAndClean(
    DocGenFieldWritebackService.parseConfig(cfg),
    '{"seller_po":"PO-1","unplaced_all":"x","buyer_site":" https://buyer.example.com "}'
);
if (validSite.get('buyer_site') == 'https://buyer.example.com') {
    pass++;
    System.debug('VALID FORMATTED ANSWER ACCEPTED: PASS');
} else {
    fail++;
    System.debug('VALID FORMATTED ANSWER ACCEPTED: FAIL — ' + validSite);
}

// ===== 3. Each answer comes from its owning signer only =====
// The buyer payload also carries seller_po: a pre-#601 payload shape. It must not win.
update new List<DocGen_Signer__c>{
    new DocGen_Signer__c(
        Id = seller.Id,
        Status__c = 'Signed',
        Field_Data_Json__c = '{"seller_po":"PO-SELLER-1","shared_note":"from seller"}'
    ),
    new DocGen_Signer__c(
        Id = buyer.Id,
        Status__c = 'Signed',
        Field_Data_Json__c = '{"buyer_site":"https://buyer.example.com","seller_po":"HIJACK"}'
    )
};
Map<String, Object> merged = DocGenFieldWritebackService.collectValues(req.Id);
if (
    merged.get('seller_po') == 'PO-SELLER-1' &&
    merged.get('buyer_site') == 'https://buyer.example.com' &&
    merged.get('shared_note') == 'from seller'
) {
    pass++;
    System.debug('ANSWERS DO NOT OVERWRITE EACH OTHER: PASS');
} else {
    fail++;
    System.debug('ANSWERS DO NOT OVERWRITE EACH OTHER: FAIL — ' + merged);
}

// ===== 4. Writeback runs on a multi-signer request =====
DocGenFieldWritebackService.performWriteback(req.Id);
// Phone belongs to the unplaced input: it was never shown, so it is not written.
Account after = [SELECT Description, Website, Phone FROM Account WHERE Id = :acct.Id];
if (after.Description == 'PO-SELLER-1' && after.Website == 'https://buyer.example.com' && after.Phone == null) {
    pass++;
    System.debug('MULTI-SIGNER WRITEBACK: PASS');
} else {
    fail++;
    System.debug('MULTI-SIGNER WRITEBACK: FAIL — ' + after);
}
Integer writebackErrors = [
    SELECT COUNT()
    FROM DocGen_Signature_Audit__c
    WHERE Signature_Request__c = :req.Id AND Signer_Name__c = 'SYSTEM (writeback)'
];
if (writebackErrors == 0) {
    pass++;
    System.debug('NO WRITEBACK SKIP LOGGED: PASS');
} else {
    fail++;
    System.debug('NO WRITEBACK SKIP LOGGED: FAIL — ' + writebackErrors + ' writeback audit rows');
}

// ===== Cleanup — the request (signers go with it), the template and the Account =====
Integer cleanupErrors = 0;
for (Database.DeleteResult dr : Database.delete(new List<Id>{ req.Id, tmpl.Id, acct.Id }, false)) {
    if (!dr.isSuccess()) {
        cleanupErrors++;
        System.debug('CLEANUP: ' + dr.getErrors()[0].getMessage());
    }
}
if (cleanupErrors == 0) {
    pass++;
    System.debug('CLEANUP: PASS');
} else {
    fail++;
    System.debug('CLEANUP: FAIL');
}

System.debug('========================================');
System.debug(
    'E2E-06E SIGNER INPUTS — PASS: ' +
        pass +
        '  FAIL: ' +
        fail +
        (fail == 0 ? '  ALL TESTS PASSED' : '  FAILURES DETECTED')
);
System.debug('========================================');
