// Standalone empty-lookup regression (#644). All demo data rolls back.
// sf apex run --target-org <scratch-alias> -f scripts/e2e-07-syntax8.apex
// Kept out of syntax7, which already uses about 97 of the 100 synchronous SOQL queries.
Savepoint sp = Database.setSavepoint();
Integer pass = 0, fail = 0;
// #644 — an empty lookup renders blank in the body, the title and the giant-query
// parent path; it never falls through to the record's own field of the same name.
try {
    Contact c644 = new Contact(FirstName = 'Nina', LastName = 'E2E644', Phone = '555-111-1111');
    insert c644;
    DocGen_Template__c t644 = new DocGen_Template__c(
        Name = 'E2E 644 Template',
        Type__c = 'HTML',
        Output_Format__c = 'PDF',
        Base_Object_API__c = 'Contact',
        Query_Config__c = 'Name, Phone, Account.Name, Account.Phone'
    );
    insert t644;
    DocGenController.saveHtmlTemplateBody(
        t644.Id,
        'e2e644.html',
        '<html><body><p>[{Account.Name}][{Account.Phone}][{Contact.Name}]</p></body></html>'
    );
    String h644 = DocGenService.generateHtmlForRecord(t644.Id, c644.Id, null);
    if (h644.contains('[][][Nina E2E644]')) {
        pass++;
        System.debug('EMPTY LOOKUP BODY (#644): PASS');
    } else {
        fail++;
        System.debug('EMPTY LOOKUP BODY (#644): FAIL — ' + h644.left(300));
    }
    String g644 = new DocGenGiantQueryAssembler(null, t644.Id, c644.Id, 'Cases')
        .resolveParentMergeTags('<p>[{Account.Name}][{Account.Phone}][{Name}]</p>');
    if (g644 == '<p>[][][Nina E2E644]</p>') {
        pass++;
        System.debug('EMPTY LOOKUP GIANT PARENT (#644): PASS');
    } else {
        fail++;
        System.debug('EMPTY LOOKUP GIANT PARENT (#644): FAIL — ' + g644);
    }
    String f644 = '[{Account.Name}]{LastName}';
    String title644 = DocGenService.generateDocTitle(f644, DocGenService.loadRecordDataForTitle(c644.Id, f644));
    if (title644 == '[]E2E644') {
        pass++;
        System.debug('EMPTY LOOKUP TITLE (#644): PASS');
    } else {
        fail++;
        System.debug('EMPTY LOOKUP TITLE (#644): FAIL — ' + title644);
    }
} catch (Exception e) {
    fail++;
    System.debug('EMPTY LOOKUP (#644): FAIL — ' + e.getMessage() + ' ' + e.getStackTraceString());
}
Database.rollback(sp);
System.debug(
    'E2E-07-SYNTAX8 — PASS: ' + pass + '  FAIL: ' + fail + (fail == 0 ? '  ALL TESTS PASSED' : '  FAILURES DETECTED')
);
