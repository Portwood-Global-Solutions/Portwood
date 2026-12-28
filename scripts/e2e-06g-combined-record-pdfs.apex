// DocGen E2E Test 06g — Combine record PDFs into one signing document (#777)
// Standalone: builds its own Account and files, then rolls everything back.
// Expected: PASS: N  FAIL: 0
//
// WHY THIS SCRIPT EXISTS
// ----------------------
// Prepare PDF used to take one PDF. #777 lets the sender tick several PDFs on the record,
// set their order, and have the browser combine them (pdf-lib) into one document. This
// proves, through the public entry points, that:
//   1. getRecordPdf reads an attached file without saving anything,
//   2. combinePdfs saves the combined file as a private draft and records each source
//      (order, version, checksum, page range) from the server's own file details,
//   3. files from another record and broken page ranges are refused,
//   4. the combined request sends like any prepared PDF, and
//   5. the certificate data lists the source files in order.

Integer pass = 0;
Integer fail = 0;
Savepoint sp = Database.setSavepoint();

Blob pdfBytes = Blob.valueOf('%PDF-1.4\ne2e 06g fixture\n%%EOF');
String pdf = EncodingUtil.base64Encode(pdfBytes);
Account acct = new Account(Name = 'E2E 06g Combined PDFs');
Account other = new Account(Name = 'E2E 06g Other Record');
insert new List<Account>{ acct, other };
List<ContentVersion> files = new List<ContentVersion>{
    new ContentVersion(
        Title = 'E2E Master',
        PathOnClient = 'master.pdf',
        VersionData = pdfBytes,
        FirstPublishLocationId = acct.Id
    ),
    new ContentVersion(
        Title = 'E2E Schedule',
        PathOnClient = 'schedule.pdf',
        VersionData = pdfBytes,
        FirstPublishLocationId = acct.Id
    ),
    new ContentVersion(
        Title = 'E2E Foreign',
        PathOnClient = 'foreign.pdf',
        VersionData = pdfBytes,
        FirstPublishLocationId = other.Id
    )
};
insert files;

// 1. Read one attached file
Integer versionsBefore = [SELECT COUNT() FROM ContentVersion];
Map<String, Object> read = DocGenSignaturePreparationController.getRecordPdf(acct.Id, files[0].Id);
if (read.get('base64') == pdf && [SELECT COUNT() FROM ContentVersion] == versionsBefore) {
    pass++;
    System.debug('READ RECORD PDF: PASS');
} else {
    fail++;
    System.debug('READ RECORD PDF: FAIL');
}

// 2. Refusals
String foreign = JSON.serialize(
    new List<Object>{
        new Map<String, Object>{ 'id' => files[0].Id, 'pageStart' => 1, 'pageEnd' => 1 },
        new Map<String, Object>{ 'id' => files[2].Id, 'pageStart' => 2, 'pageEnd' => 2 }
    }
);
String gap = JSON.serialize(
    new List<Object>{
        new Map<String, Object>{ 'id' => files[0].Id, 'pageStart' => 1, 'pageEnd' => 1 },
        new Map<String, Object>{ 'id' => files[1].Id, 'pageStart' => 3, 'pageEnd' => 3 }
    }
);
Integer refused = 0;
for (String bad : new List<String>{ foreign, gap }) {
    try {
        DocGenSignaturePreparationController.combinePdfs(acct.Id, bad, 'Bad', pdf);
    } catch (DocGenSignaturePreparationController.PreparationException ex) {
        refused++;
    }
}
if (refused == 2) {
    pass++;
    System.debug('REFUSE FOREIGN FILE AND PAGE GAP: PASS');
} else {
    fail++;
    System.debug('REFUSE FOREIGN FILE AND PAGE GAP: FAIL — refused ' + refused + ' of 2');
}

// 3. Combine, in a chosen order (schedule first)
String order = JSON.serialize(
    new List<Object>{
        new Map<String, Object>{ 'id' => files[1].Id, 'pageStart' => 1, 'pageEnd' => 2 },
        new Map<String, Object>{ 'id' => files[0].Id, 'pageStart' => 3, 'pageEnd' => 3 }
    }
);
Map<String, Object> draft = DocGenSignaturePreparationController.combinePdfs(acct.Id, order, 'E2E Combined', pdf);
Id requestId = (Id) draft.get('draftId');
DocGen_Signature_Request__c row = [
    SELECT Status__c, Snapshot_Hash__c, Source_Files_Manifest__c
    FROM DocGen_Signature_Request__c
    WHERE Id = :requestId
];
List<Object> manifest = (List<Object>) JSON.deserializeUntyped(row.Source_Files_Manifest__c);
Map<String, Object> firstSource = (Map<String, Object>) manifest[0];
String checksum = [SELECT Checksum FROM ContentVersion WHERE Id = :files[1].Id].Checksum;
if (
    row.Status__c == 'Draft' &&
    row.Snapshot_Hash__c == EncodingUtil.convertToHex(Crypto.generateDigest('SHA-256', pdfBytes)) &&
    manifest.size() == 2 &&
    firstSource.get('title') == 'E2E Schedule' &&
    firstSource.get('checksum') == checksum &&
    firstSource.get('pageEnd') == 2
) {
    pass++;
    System.debug('COMBINED DRAFT + SOURCE LIST: PASS');
} else {
    fail++;
    System.debug('COMBINED DRAFT + SOURCE LIST: FAIL — ' + row);
}

// 4. Send it (preview delivery: no email)
List<Object> pages = new List<Object>();
for (Integer i = 0; i < 3; i++) {
    pages.add(new Map<String, Object>{ 'x' => 0, 'y' => 0, 'width' => 612, 'height' => 792, 'rotation' => 0 });
}
String config = JSON.serialize(
    new Map<String, Object>{
        'documentId' => draft.get('documentId'),
        'title' => 'E2E Combined Agreement',
        'expirationDays' => 7,
        'delivery' => 'preview',
        'requireVerification' => false,
        'prefill' => true,
        'recipients' => new List<Object>{
            new Map<String, Object>{ 'key' => 'one', 'name' => 'E2E Signer', 'email' => 'e2e06g@example.invalid' }
        },
        'pages' => pages,
        'fields' => new List<Object>{
            new Map<String, Object>{
                'id' => 'sig',
                'recipientKey' => 'one',
                'type' => 'Full',
                'page' => 3,
                'x' => 50,
                'y' => 50,
                'width' => 160,
                'height' => 40
            }
        }
    }
);
DocGenSignaturePreparationController.sendDraft(acct.Id, requestId, 0, config);
DocGen_Signer__c signer = [SELECT Secure_Token__c FROM DocGen_Signer__c WHERE Signature_Request__c = :requestId];
List<Map<String, Object>> placements = DocGenSignatureController.getSignerPlacements(signer.Secure_Token__c);
if (placements.size() == 1 && String.valueOf(placements[0].get('pdfPage')) == '3') {
    pass++;
    System.debug('SEND COMBINED REQUEST: PASS');
} else {
    fail++;
    System.debug('SEND COMBINED REQUEST: FAIL — ' + placements);
}

// 5. Certificate data lists the sources in order
List<String> lines = (List<String>) DocGenSignatureController.getSignatureCertificate(signer.Secure_Token__c)
    .get('sourceFiles');
if (lines.size() == 2 && lines[0] == '1. E2E Schedule (v1, pages 1-2)' && lines[1] == '2. E2E Master (v1, page 3)') {
    pass++;
    System.debug('CERTIFICATE SOURCE FILES: PASS');
} else {
    fail++;
    System.debug('CERTIFICATE SOURCE FILES: FAIL — ' + lines);
}

Database.rollback(sp);
System.debug('========================================');
System.debug(
    'E2E-06G COMBINED RECORD PDFS — PASS: ' +
        pass +
        '  FAIL: ' +
        fail +
        (fail == 0 ? '  ALL TESTS PASSED' : '  FAILURES DETECTED')
);
System.debug('========================================');
