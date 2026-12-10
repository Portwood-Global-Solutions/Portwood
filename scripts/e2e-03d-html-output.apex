// DocGen E2E Test 03d — HTML output (#718)
// Run: sf apex run --target-org <org> -f scripts/e2e-03d-html-output.apex
// Depends on: e2e-02 (Account 'E2E Test Corp', template 'E2E Test Template')
// An HTML template set to Output Format = HTML downloads the merged .html (no
// Blob.toPdf); every path that would save or bulk-produce it refuses by name.
// Expected: PASS: N  FAIL: 0

Integer pass = 0;
Integer fail = 0;

Id acctId;
String acctName;
Id wordTmplId;
try {
    List<Account> accts = [SELECT Id, Name FROM Account WHERE Name = 'E2E Test Corp' LIMIT 1];
    List<DocGen_Template__c> words = [SELECT Id FROM DocGen_Template__c WHERE Name = 'E2E Test Template' LIMIT 1];
    if (accts.isEmpty() || words.isEmpty()) {
        System.debug('========================================');
        System.debug('E2E-03D HTML OUTPUT — PASS: 0  FAIL: 1  ABORTED (missing test data — run e2e-02 first)');
        System.debug('========================================');
        return;
    }
    acctId = accts[0].Id;
    acctName = accts[0].Name;
    wordTmplId = words[0].Id;
    pass++;
    System.debug('LOOKUP TEST DATA: PASS');
} catch (Exception e) {
    System.debug('E2E-03D LOOKUP: FAIL — ' + e.getMessage());
    return;
}

String imgPath = '/sfc/servlet.shepherd/version/download/068000000000001AAA';
DocGen_Template__c tmpl = new DocGen_Template__c(
    Name = 'E2E HTML Output ' + Datetime.now().getTime(),
    Type__c = 'HTML',
    Output_Format__c = 'HTML',
    Base_Object_API__c = 'Account',
    Query_Config__c = 'Name'
);
try {
    insert tmpl;
    ContentVersion cv = new ContentVersion(
        Title = tmpl.Name,
        PathOnClient = 'b.html',
        VersionData = Blob.valueOf('<html><body><h1>{Name}</h1><img src="' + imgPath + '" alt="logo"/></body></html>'),
        FirstPublishLocationId = tmpl.Id
    );
    insert cv;
    insert new DocGen_Template_Version__c(
        Template__c = tmpl.Id,
        Content_Version_Id__c = cv.Id,
        Is_Active__c = true,
        Output_Format__c = 'HTML'
    );
    pass++;
    System.debug('CREATE HTML-OUTPUT TEMPLATE: PASS');
} catch (Exception e) {
    fail++;
    System.debug('CREATE HTML-OUTPUT TEMPLATE: FAIL — ' + e.getMessage());
}

// 1. The download: merged HTML, every tag resolved, images absolute, no PDF render.
try {
    DocGenService.lastRenderedHtml = null;
    Map<String, Object> res = DocGenController.generateHtmlDocument(tmpl.Id, acctId, null, null);
    String html = EncodingUtil.base64Decode((String) res.get('base64')).toString();
    String org = URL.getOrgDomainUrl().toExternalForm();
    Boolean ok =
        html.contains(acctName) &&
        !html.contains('{Name}') &&
        html.contains('src="' + org + imgPath + '"') &&
        DocGenService.lastRenderedHtml == null &&
        acctName.equals(res.get('title'));
    if (ok) {
        pass++;
        System.debug('HTML DOWNLOAD (merged, absolute images, no PDF): PASS');
    } else {
        fail++;
        System.debug('HTML DOWNLOAD: FAIL — title=' + res.get('title') + ' html=' + html.left(400));
    }
} catch (Exception e) {
    fail++;
    System.debug('HTML DOWNLOAD: FAIL — ' + e.getMessage());
}

// 2. Saving (Flow, button, bulk Individual Files, queueable) refuses by name.
try {
    DocGenService.generateDocument(tmpl.Id, acctId);
    fail++;
    System.debug('SAVE REFUSED: FAIL — a file was generated');
} catch (DocGenException e) {
    if (e.getMessage() == DocGenService.HTML_OUTPUT_ONLY_MESSAGE) {
        pass++;
        System.debug('SAVE REFUSED: PASS');
    } else {
        fail++;
        System.debug('SAVE REFUSED: FAIL — ' + e.getMessage());
    }
}

// 3. An explicit PDF override still produces a PDF.
try {
    Id docId = DocGenService.generateDocument(tmpl.Id, acctId, 'PDF');
    if (docId != null) {
        pass++;
        System.debug('EXPLICIT PDF OVERRIDE: PASS');
    } else {
        fail++;
        System.debug('EXPLICIT PDF OVERRIDE: FAIL — no document');
    }
} catch (Exception e) {
    fail++;
    System.debug('EXPLICIT PDF OVERRIDE: FAIL — ' + e.getMessage());
}

// 4. Bulk refuses at submit, before a job exists.
try {
    DocGenBulkController.submitJobInternal(tmpl.Id, null, 'E2E HTML bulk', false, 1, false);
    fail++;
    System.debug('BULK REFUSED: FAIL — job submitted');
} catch (DocGenException e) {
    if (e.getMessage().contains(DocGenService.HTML_OUTPUT_ONLY_MESSAGE)) {
        pass++;
        System.debug('BULK REFUSED: PASS');
    } else {
        fail++;
        System.debug('BULK REFUSED: FAIL — ' + e.getMessage());
    }
}

// 5. A Word template cannot be asked for HTML.
try {
    DocGenService.generateDocument(wordTmplId, acctId, 'HTML');
    fail++;
    System.debug('WORD HTML OVERRIDE REFUSED: FAIL — generated');
} catch (DocGenException e) {
    if (e.getMessage() == DocGenService.HTML_OUTPUT_TYPES_MESSAGE) {
        pass++;
        System.debug('WORD HTML OVERRIDE REFUSED: PASS');
    } else {
        fail++;
        System.debug('WORD HTML OVERRIDE REFUSED: FAIL — ' + e.getMessage());
    }
}

// 6. A template locked to PDF refuses an HTML override.
try {
    tmpl.Output_Format__c = 'PDF';
    tmpl.Lock_Output_Format__c = true;
    update tmpl;
    DocGenService.generateDocument(tmpl.Id, acctId, 'HTML');
    fail++;
    System.debug('LOCK BLOCKS HTML OVERRIDE: FAIL — generated');
} catch (DocGenException e) {
    if (e.getMessage().contains('locks its output format')) {
        pass++;
        System.debug('LOCK BLOCKS HTML OVERRIDE: PASS');
    } else {
        fail++;
        System.debug('LOCK BLOCKS HTML OVERRIDE: FAIL — ' + e.getMessage());
    }
}

// Delete the template only. Deleting the generated ContentDocument in the same
// anonymous transaction trips a SOAP "entity is deleted" fault (see e2e-03b);
// the PDF stays on the test account, which e2e-08 removes with it.
try {
    delete tmpl;
} catch (Exception e) {
    System.debug('CLEANUP: ' + e.getMessage());
}

System.debug('========================================');
System.debug(
    'E2E-03D HTML OUTPUT — PASS: ' +
        pass +
        '  FAIL: ' +
        fail +
        (fail == 0 ? '  ALL TESTS PASSED' : '  FAILURES DETECTED')
);
System.debug('========================================');
