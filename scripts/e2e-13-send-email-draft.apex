// DocGen E2E Test 13 — Send Email subject and body prefill (#605)
// Run: sf apex run --target-org <org> -f scripts/e2e-13-send-email-draft.apex
// Depends on: nothing (creates its own data inside a savepoint and rolls it back)
// Expected: PASS: N  FAIL: 0
//
// The Send Email compose step is prefilled from the template's Send Email text, then
// the org default, then left blank — decided per field. "Send Email Default Overrides
// Templates" puts the org default first. Record values are merged with real sharing and
// FLS (USER_MODE), escaped in the HTML body, and tags that are not fields are left as
// written so CSS braces and typos survive.

Integer pass = 0;
Integer fail = 0;

void check(String name, Boolean ok, String detail) {
    if (ok) {
        pass++;
        System.debug(name + ': PASS — ' + detail);
    } else {
        fail++;
        System.debug(name + ': FAIL — ' + detail);
    }
}

void orgDefaults(String subject, String body, Boolean overrideTemplates) {
    DocGen_Settings__c s = DocGen_Settings__c.getOrgDefaults();
    s.Send_Email_Default_Subject__c = subject;
    s.Send_Email_Default_Body__c = body;
    s.Send_Email_Default_Override__c = overrideTemplates;
    upsert s;
}

Savepoint sp = Database.setSavepoint();
try {
    Account acc = new Account(Name = 'E2E-13 Acme & <Harbor>', Rating = 'Hot');
    insert acc;
    Contact con = new Contact(LastName = 'E2E-13 Contact', AccountId = acc.Id);
    insert con;

    DocGen_Template__c full = new DocGen_Template__c(
        Name = 'E2E-13 Full',
        Type__c = 'HTML',
        Output_Format__c = 'PDF',
        Base_Object_API__c = 'Account',
        Query_Config__c = 'Name',
        Is_Active__c = true,
        API_Name__c = 'E2E_13_Full',
        Send_Email_Subject__c = '{Name} - Statement',
        Send_Email_Body__c = '<p>Hi {Name}, rating {Rating}. <style>p {color:red}</style> {Nope__c}</p>'
    );
    DocGen_Template__c subjectOnly = new DocGen_Template__c(
        Name = 'E2E-13 Subject Only',
        Type__c = 'HTML',
        Output_Format__c = 'PDF',
        Base_Object_API__c = 'Account',
        Query_Config__c = 'Name',
        Is_Active__c = true,
        API_Name__c = 'E2E_13_SubjectOnly',
        Send_Email_Subject__c = 'Only subject for {Name}',
        Send_Email_Body__c = '<p><br></p>'
    );
    DocGen_Template__c contactTpl = new DocGen_Template__c(
        Name = 'E2E-13 Contact',
        Type__c = 'HTML',
        Output_Format__c = 'PDF',
        Base_Object_API__c = 'Contact',
        Query_Config__c = 'LastName',
        Is_Active__c = true,
        API_Name__c = 'E2E_13_Contact',
        Send_Email_Subject__c = '{Account.Name} / {account.name} / {Account.Rating:label}',
        Send_Email_Body__c = '<p>{Account.Description}|</p>'
    );
    insert new List<DocGen_Template__c>{ full, subjectOnly, contactTpl };

    orgDefaults('Org: {Name}', 'Hello <team>,\nFor {Name}.', false);

    // 1. Template text wins and merges; the HTML body escapes record values, the subject does not.
    DocGenSendEmailComposer.Draft d = DocGenSendEmailComposer.compose(acc.Id, full.Id);
    check(
        'TEMPLATE SUBJECT',
        d.subject == 'E2E-13 Acme & <Harbor> - Statement' && d.subjectSource == 'template',
        d.subject + ' [' + d.subjectSource + ']'
    );
    check(
        'TEMPLATE BODY ESCAPED',
        d.body.contains('Hi E2E-13 Acme &amp; &lt;Harbor&gt;, rating Hot.') && d.bodySource == 'template',
        d.body + ' [' + d.bodySource + ']'
    );
    // 2. CSS braces and unknown tags are left as written.
    check('UNKNOWN TAGS KEPT', d.body.contains('p {color:red}') && d.body.contains('{Nope__c}'), d.body);

    // 3. Per-field fallback: an empty-looking template body falls back to the org default.
    d = DocGenSendEmailComposer.compose(acc.Id, subjectOnly.Id);
    check(
        'PER-FIELD FALLBACK',
        d.subjectSource == 'template' &&
            d.bodySource == 'orgDefault' &&
            d.body == 'Hello &lt;team&gt;,<br>For E2E-13 Acme &amp; &lt;Harbor&gt;.',
        d.subject + ' | ' + d.body + ' [' + d.subjectSource + '/' + d.bodySource + ']'
    );

    // 4. No template: the org default fills both.
    d = DocGenSendEmailComposer.compose(acc.Id, null);
    check(
        'ORG DEFAULT ONLY',
        d.subject == 'Org: E2E-13 Acme & <Harbor>' && d.subjectSource == 'orgDefault' && d.bodySource == 'orgDefault',
        d.subject + ' [' + d.subjectSource + '/' + d.bodySource + ']'
    );

    // 5. Override switch: the org default wins over the template's own text.
    orgDefaults('Org: {Name}', 'Org body', true);
    d = DocGenSendEmailComposer.compose(acc.Id, full.Id);
    check(
        'OVERRIDE ON',
        d.subject == 'Org: E2E-13 Acme & <Harbor>' && d.body == 'Org body' && d.subjectSource == 'orgDefault',
        d.subject + ' | ' + d.body
    );
    // ...and only for the fields the org default fills.
    orgDefaults('Org: {Name}', null, true);
    d = DocGenSendEmailComposer.compose(acc.Id, full.Id);
    check(
        'OVERRIDE PARTIAL',
        d.subjectSource == 'orgDefault' && d.bodySource == 'template',
        d.subjectSource + '/' + d.bodySource
    );

    // 6. Nothing configured leaves compose blank.
    orgDefaults(null, null, false);
    d = DocGenSendEmailComposer.compose(acc.Id, null);
    check(
        'NOTHING CONFIGURED',
        String.isBlank(d.subject) && String.isBlank(d.body) && d.subjectSource == 'none' && d.bodySource == 'none',
        '[' + d.subject + '|' + d.body + ']'
    );

    // 7. Relationship paths, mixed case and :label against real USER_MODE queries; a blank
    //    field renders empty, not as the tag.
    d = DocGenSendEmailComposer.compose(con.Id, contactTpl.Id);
    check('RELATIONSHIPS', d.subject == 'E2E-13 Acme & <Harbor> / E2E-13 Acme & <Harbor> / Hot', d.subject);
    check('BLANK FIELD', d.body.contains('<p>|</p>'), d.body);

    // 8. Built-ins.
    String merged = DocGenSendEmailComposer.mergeText('{Today}|{RunningUser.Name}', acc.Id, false);
    String today = Date.today().format();
    check('BUILT-INS', merged == today + '|' + UserInfo.getName(), merged);

    // 9. The record-page action never throws: an unknown button gives a blank draft.
    d = DocGenButtonController.getEmailDraft(acc.Id, 'E2E_13_No_Such_Button', null);
    check(
        'DRAFT SAFE',
        d != null && d.subject == '' && d.subjectSource == 'none',
        d == null ? 'null' : d.subjectSource
    );
} catch (Exception e) {
    check('UNEXPECTED', false, e.getTypeName() + ': ' + e.getMessage() + ' @ ' + e.getStackTraceString());
} finally {
    Database.rollback(sp);
}

System.debug('E2E-13 SEND EMAIL DRAFT - PASS: ' + pass + '  FAIL: ' + fail + (fail == 0 ? '  ALL TESTS PASSED' : ''));
