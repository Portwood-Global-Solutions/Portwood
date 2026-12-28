// DocGen E2E Test 06h — Send record PDFs for signature from Flow (#778)
// Standalone: builds its own Account and files, then rolls everything back.
// Expected: PASS: N  FAIL: 0
//
// WHY THIS SCRIPT EXISTS
// ----------------------
// "Portwood: Send Record PDFs for Signature" sends 1 to 10 PDFs attached to a record. Apex
// cannot read PDF pages, so the signing document is built when the first signer opens the
// link (their browser combines the files; scripts/qa/flow-record-pdfs-check.mjs covers that
// half). This proves, through the public entry points, that:
//   1. the action creates a Sent request with the pinned files and a default signature,
//   2. only the first signer is asked to build the document; later signers wait,
//   3. the pinned files are served to that signer and the built document is saved once,
//      with every field moved to its final page,
//   4. the request then signs as an ordinary prepared PDF (its source is served), and
//   5. one file is copied by the server itself, with nothing uploaded.

Integer pass = 0;
Integer fail = 0;
Savepoint sp = Database.setSavepoint();

if (DocGenSignatureSenderController.getSiteBaseUrl().contains('<')) {
    DocGen_Settings__c settings = DocGen_Settings__c.getOrgDefaults();
    settings.Experience_Site_Url__c = 'https://e2e-06h.my.salesforce-sites.com';
    upsert settings;
}
Blob pdfBytes = Blob.valueOf('%PDF-1.4\ne2e 06h fixture\n%%EOF');
String combined = EncodingUtil.base64Encode(Blob.valueOf('%PDF-1.7\ne2e 06h combined\n%%EOF'));
Account acct = new Account(Name = 'E2E 06h Flow PDFs');
insert acct;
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
    )
};
insert files;
files = [SELECT Id, ContentDocumentId FROM ContentVersion WHERE Id IN :files ORDER BY Title];

DocGenSendRecordPdfsFlowAction.Request req = new DocGenSendRecordPdfsFlowAction.Request();
req.relatedRecordId = acct.Id;
req.fileIds = new List<String>{ files[0].Id, files[1].Id };
req.signerRecords = new List<DocGenSigner>();
for (Integer i = 1; i <= 2; i++) {
    DocGenSigner s = new DocGenSigner();
    s.name = 'E2E Signer ' + i;
    s.email = 'e2e06h-' + i + '@example.invalid';
    req.signerRecords.add(s);
}
DocGenSignatureField initials = new DocGenSignatureField();
initials.signerNumber = 2;
initials.fieldType = 'Initials';
initials.fileNumber = 1;
initials.page = 1;
initials.x = 100;
initials.y = 100;
req.fieldRecords = new List<DocGenSignatureField>{ initials };
req.sendEmails = false;
req.requireEmailVerification = false;
DocGenSendRecordPdfsFlowAction.Result result = DocGenSendRecordPdfsFlowAction.send(
    new List<DocGenSendRecordPdfsFlowAction.Request>{ req }
)[0];
Id requestId = result.signatureRequestId;
DocGen_Signature_Request__c row = requestId == null
    ? null
    : [SELECT Status__c, Original_Document_CV_Id__c FROM DocGen_Signature_Request__c WHERE Id = :requestId];
Integer pending = requestId == null
    ? 0
    : [
          SELECT COUNT()
          FROM DocGen_Signature_Placement__c
          WHERE Signature_Request__c = :requestId AND PDF_Page__c = NULL AND Placement_Type__c = 'Full'
      ];
if (
    result.success == true &&
    result.signerUrls.size() == 2 &&
    row.Status__c == 'Sent' &&
    row.Original_Document_CV_Id__c == null &&
    pending == 2
) {
    pass++;
    System.debug('FLOW SEND CREATES PENDING REQUEST: PASS');
} else {
    fail++;
    System.debug('FLOW SEND CREATES PENDING REQUEST: FAIL — ' + result.errorMessage + ' ' + row + ' ' + pending);
}

List<DocGen_Signer__c> signers = requestId == null
    ? new List<DocGen_Signer__c>()
    : [SELECT Secure_Token__c FROM DocGen_Signer__c WHERE Signature_Request__c = :requestId ORDER BY Sort_Order__c];
String firstToken = signers.isEmpty() ? null : signers[0].Secure_Token__c;
String secondToken = signers.size() < 2 ? null : signers[1].Secure_Token__c;
DocGenSignatureController.SignatureInitResponse firstInit = DocGenSignatureController.validateToken(firstToken);
DocGenSignatureController.SignatureInitResponse secondInit = DocGenSignatureController.validateToken(secondToken);
if (
    firstInit.isValid == true &&
    firstInit.needsAssembly == true &&
    secondInit.isValid == false &&
    String.valueOf(DocGenSignatureController.getFlowAssemblyPlan(secondToken).get('error')).contains('previous')
) {
    pass++;
    System.debug('ONLY FIRST SIGNER BUILDS: PASS');
} else {
    fail++;
    System.debug('ONLY FIRST SIGNER BUILDS: FAIL — ' + firstInit + ' / ' + secondInit);
}

Map<String, Object> plan = DocGenSignatureController.getFlowAssemblyPlan(firstToken);
Map<String, Object> source = DocGenSignatureController.getFlowAssemblySource(firstToken, 1);
String layout = '{"pages":[{"x":0,"y":0,"width":612,"height":792,"rotation":0},{"x":0,"y":0,"width":612,"height":792,"rotation":0},{"x":0,"y":0,"width":792,"height":612,"rotation":0}],"files":[{"pageStart":1,"pageEnd":2},{"pageStart":3,"pageEnd":3}]}';
Map<String, Object> saved = DocGenSignatureController.saveFlowAssembly(firstToken, combined, layout);
row = [
    SELECT Original_Document_CV_Id__c, Source_Files_Manifest__c
    FROM DocGen_Signature_Request__c
    WHERE Id = :requestId
];
Map<Decimal, Decimal> pageBySequence = new Map<Decimal, Decimal>();
for (DocGen_Signature_Placement__c p : [
    SELECT Sequence_Order__c, PDF_Page__c
    FROM DocGen_Signature_Placement__c
    WHERE Signature_Request__c = :requestId
])
    pageBySequence.put(p.Sequence_Order__c, p.PDF_Page__c);
if (
    plan.get('fileCount') == 2 &&
    source.get('base64') == EncodingUtil.base64Encode(pdfBytes) &&
    saved.get('ready') == true &&
    row.Original_Document_CV_Id__c != null &&
    row.Source_Files_Manifest__c.contains('"pageEnd":3') &&
    pageBySequence.get(1) == 1 &&
    pageBySequence.get(2) == 3 &&
    pageBySequence.get(3) == 3
) {
    pass++;
    System.debug('FIRST OPEN BUILDS AND SAVES DOCUMENT: PASS');
} else {
    fail++;
    System.debug('FIRST OPEN BUILDS AND SAVES DOCUMENT: FAIL — ' + plan + ' ' + saved + ' ' + pageBySequence);
}

DocGenSignatureController.SignatureInitResponse after = DocGenSignatureController.validateToken(firstToken);
Map<String, String> chunk = DocGenSignatureController.getSourcePdfChunk(firstToken, 0);
if (after.isValid == true && after.needsAssembly == null && chunk.get('base64') == combined) {
    pass++;
    System.debug('SIGNS AS PREPARED PDF: PASS');
} else {
    fail++;
    System.debug('SIGNS AS PREPARED PDF: FAIL — ' + after + ' ' + chunk.get('error'));
}

req.fileIds = new List<String>{ files[0].ContentDocumentId };
req.signerRecords = new List<DocGenSigner>{ req.signerRecords[0] };
req.fieldRecords = null;
DocGenSendRecordPdfsFlowAction.Result one = DocGenSendRecordPdfsFlowAction.send(
    new List<DocGenSendRecordPdfsFlowAction.Request>{ req }
)[0];
String oneToken = one.success == true
    ? [SELECT Secure_Token__c FROM DocGen_Signer__c WHERE Signature_Request__c = :one.signatureRequestId]
      .Secure_Token__c
    : null;
Map<String, Object> oneSaved = DocGenSignatureController.saveFlowAssembly(
    oneToken,
    '',
    '{"pages":[{"x":0,"y":0,"width":612,"height":792,"rotation":0}],"files":[{"pageStart":1,"pageEnd":1}]}'
);
DocGen_Signature_Request__c oneRow = one.signatureRequestId == null
    ? null
    : [SELECT Original_Document_CV_Id__c FROM DocGen_Signature_Request__c WHERE Id = :one.signatureRequestId];
Blob oneBytes = oneRow == null ||
    oneRow.Original_Document_CV_Id__c == null
    ? null
    : [SELECT VersionData FROM ContentVersion WHERE Id = :oneRow.Original_Document_CV_Id__c].VersionData;
if (oneSaved.get('ready') == true && oneBytes != null && oneBytes.toString() == pdfBytes.toString()) {
    pass++;
    System.debug('ONE FILE COPIED BY SERVER: PASS');
} else {
    fail++;
    System.debug('ONE FILE COPIED BY SERVER: FAIL — ' + one.errorMessage + ' ' + oneSaved);
}

Database.rollback(sp);
System.debug('========================================');
System.debug(
    'E2E-06H FLOW RECORD PDFS — PASS: ' +
        pass +
        '  FAIL: ' +
        fail +
        (fail == 0 ? '  ALL TESTS PASSED' : '  FAILURES DETECTED')
);
System.debug('========================================');
