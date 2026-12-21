/**
 * #605 — prefilled subject and body for the Send Email record action.
 *
 * Source order (decided separately for subject and body): the template's Send Email text,
 * else the org default (DocGen_Settings__c), else blank. {Field} tags merge against the
 * record; values are HTML-escaped in the body only; tags that are not fields stay as written.
 */
@IsTest
private class DocGenSendEmailComposerTest {
    private static final String TRICKY_NAME = 'Acme & <Harbor> "Repair"';

    private static Id createTemplate(String subject, String body) {
        DocGen_Template__c tpl = new DocGen_Template__c(
            Name = 'Statement',
            Type__c = 'HTML',
            Output_Format__c = 'PDF',
            Base_Object_API__c = 'Account',
            Query_Config__c = 'Name',
            Is_Active__c = true,
            API_Name__c = 'Statement_605',
            Send_Email_Subject__c = subject,
            Send_Email_Body__c = body
        );
        Database.insert(tpl, AccessLevel.SYSTEM_MODE);
        return tpl.Id;
    }

    private static Account createAccount() {
        Account a = new Account(Name = TRICKY_NAME, Rating = 'Hot');
        insert a;
        return a;
    }

    private static void setOrgDefaults(String subject, String body) {
        setOrgDefaults(subject, body, false);
    }

    private static void setOrgDefaults(String subject, String body, Boolean overrideTemplates) {
        DocGen_Settings__c s = DocGen_Settings__c.getOrgDefaults();
        s.Send_Email_Default_Override__c = overrideTemplates;
        s.Send_Email_Default_Subject__c = subject;
        s.Send_Email_Default_Body__c = body;
        upsert s;
    }

    @IsTest
    static void templateTextWinsAndMergesRecordFields() {
        Account a = createAccount();
        setOrgDefaults('Org subject', 'Org body');
        Id tplId = createTemplate('{Name} - Monthly Statement', '<p>Hi team at {Name},</p><p>Rating: {Rating}</p>');

        Test.startTest();
        DocGenSendEmailComposer.Draft d = DocGenSendEmailComposer.compose(a.Id, tplId);
        Test.stopTest();

        System.assertEquals(DocGenSendEmailComposer.SOURCE_TEMPLATE, d.subjectSource, 'template subject wins');
        System.assertEquals(DocGenSendEmailComposer.SOURCE_TEMPLATE, d.bodySource, 'template body wins');
        System.assertEquals(TRICKY_NAME + ' - Monthly Statement', d.subject, 'subject is plain text, not escaped');
        System.assert(
            d.body.contains('Hi team at Acme &amp; &lt;Harbor&gt; &quot;Repair&quot;,'),
            'record values are HTML-escaped in the body: ' + d.body
        );
        System.assert(d.body.contains('Rating: Hot'), 'a second field merges too: ' + d.body);
        System.assert(d.body.startsWith('<p>'), 'the template markup itself is kept');
    }

    @IsTest
    static void fallsBackToOrgDefaultPerField() {
        Account a = createAccount();
        setOrgDefaults('Your document: {Name}', 'Hello <team>,\nAttached for {Name}.');
        // Subject on the template, body left as an empty rich-text editor.
        Id tplId = createTemplate('Template subject', '<p><br></p>');

        DocGenSendEmailComposer.Draft d = DocGenSendEmailComposer.compose(a.Id, tplId);

        System.assertEquals(DocGenSendEmailComposer.SOURCE_TEMPLATE, d.subjectSource, 'subject from the template');
        System.assertEquals('Template subject', d.subject);
        System.assertEquals(
            DocGenSendEmailComposer.SOURCE_ORG_DEFAULT,
            d.bodySource,
            'an editor holding only an empty paragraph counts as blank'
        );
        System.assertEquals(
            'Hello &lt;team&gt;,<br>Attached for Acme &amp; &lt;Harbor&gt; &quot;Repair&quot;.',
            d.body,
            'org default is plain text: its own text is escaped, line breaks kept, values escaped'
        );
    }

    @IsTest
    static void overrideMakesOrgDefaultWinOverTemplate() {
        Account a = createAccount();
        // Override on, but only a subject is set at org level.
        setOrgDefaults('Standard: {Name}', null, true);
        Id tplId = createTemplate('Template subject', '<p>Template body for {Name}</p>');

        DocGenSendEmailComposer.Draft d = DocGenSendEmailComposer.compose(a.Id, tplId);

        System.assertEquals(DocGenSendEmailComposer.SOURCE_ORG_DEFAULT, d.subjectSource, 'org default wins');
        System.assertEquals('Standard: ' + TRICKY_NAME, d.subject);
        System.assertEquals(
            DocGenSendEmailComposer.SOURCE_TEMPLATE,
            d.bodySource,
            'a blank org default still falls back to the template, never to an empty body'
        );
        System.assert(d.body.startsWith('<p>Template body for Acme &amp;'), d.body);
    }

    @IsTest
    static void overrideOffKeepsTemplateFirst() {
        Account a = createAccount();
        setOrgDefaults('Standard subject', 'Standard body', false);
        Id tplId = createTemplate('Template subject', '<p>Template body</p>');

        DocGenSendEmailComposer.Draft d = DocGenSendEmailComposer.compose(a.Id, tplId);

        System.assertEquals('Template subject', d.subject, 'default behaviour: the template wins');
        System.assertEquals('<p>Template body</p>', d.body);
    }

    @IsTest
    static void orgDefaultUsedWhenNoTemplate() {
        Account a = createAccount();
        setOrgDefaults('Your document: {Name}', null);

        DocGenSendEmailComposer.Draft d = DocGenSendEmailComposer.compose(a.Id, null);

        System.assertEquals(DocGenSendEmailComposer.SOURCE_ORG_DEFAULT, d.subjectSource);
        System.assertEquals('Your document: ' + TRICKY_NAME, d.subject);
        System.assertEquals(DocGenSendEmailComposer.SOURCE_NONE, d.bodySource, 'no body configured anywhere');
        System.assertEquals('', d.body);
    }

    @IsTest
    static void nothingConfiguredLeavesComposeBlank() {
        Account a = createAccount();
        Id tplId = createTemplate(null, null);

        DocGenSendEmailComposer.Draft d = DocGenSendEmailComposer.compose(a.Id, tplId);

        System.assertEquals(DocGenSendEmailComposer.SOURCE_NONE, d.subjectSource);
        System.assertEquals(DocGenSendEmailComposer.SOURCE_NONE, d.bodySource);
        System.assertEquals('', d.subject, 'unchanged pre-#605 behaviour: empty subject');
        System.assertEquals('', d.body, 'unchanged pre-#605 behaviour: empty body');
    }

    @IsTest
    static void unknownTagsAndCssBracesAreLeftAsWritten() {
        Account a = createAccount();
        String text = '<style>p{color:red}</style><p>{Not_A_Field__x} / {Name} / {Bad Tag!}</p>';

        String merged = DocGenSendEmailComposer.mergeText(text, a.Id, true);

        System.assert(merged.contains('p{color:red}'), 'CSS braces survive: ' + merged);
        System.assert(merged.contains('{Not_A_Field__x}'), 'a typo stays visible to the sender: ' + merged);
        System.assert(merged.contains('{Bad Tag!}'), 'non-field text in braces is untouched: ' + merged);
        System.assert(merged.contains('Acme &amp; &lt;Harbor&gt;'), 'the real field still merges: ' + merged);
    }

    @IsTest
    static void builtInsRelationshipsAndFormats() {
        Account a = createAccount();
        Contact c = new Contact(LastName = 'Rivera', FirstName = 'Ana', AccountId = a.Id);
        insert c;

        String merged = DocGenSendEmailComposer.mergeText(
            'Hi {FirstName} of {Account.Name} ({Account.Rating:label}) - {Today:yyyy} - {RunningUser.LastName} - {account.name}',
            c.Id,
            false
        );

        System.assert(merged.startsWith('Hi Ana of ' + TRICKY_NAME + ' (Hot)'), 'relationship + label: ' + merged);
        System.assert(merged.contains(String.valueOf(Date.today().year())), '{Today:yyyy} formats: ' + merged);
        System.assert(merged.contains(UserInfo.getLastName()), '{RunningUser.X} resolves: ' + merged);
        System.assert(merged.endsWith(' - ' + TRICKY_NAME), 'tag paths are case-insensitive: ' + merged);

        System.assertEquals(
            Date.today().format(),
            DocGenSendEmailComposer.mergeText('{Today}', c.Id, false),
            'a bare {Today} is the reader\'s date, not a GMT timestamp'
        );
    }

    @IsTest
    static void blankFieldRendersEmptyNotTheTag() {
        Account a = new Account(Name = 'No Phone Co');
        insert a;

        String merged = DocGenSendEmailComposer.mergeText('Call [{Phone}]', a.Id, false);

        System.assertEquals('Call []', merged, 'a real field with no value renders blank');
    }

    @IsTest
    static void emptyInputsAreSafe() {
        System.assertEquals(null, DocGenSendEmailComposer.mergeText(null, null, true));
        System.assertEquals('Plain {Name}', DocGenSendEmailComposer.mergeText('Plain {Name}', null, true), 'no record');
        System.assertEquals(false, DocGenSendEmailComposer.hasVisibleText('<p>&nbsp;</p>'));
        System.assertEquals(true, DocGenSendEmailComposer.hasVisibleText('<p>x</p>'));
    }

    // ------------------------------------------------------------------
    // Entry points: the Send Email button, the template editor, org settings
    // ------------------------------------------------------------------

    @IsTest
    static void buttonDraftUsesTheButtonsTemplate() {
        Account a = createAccount();
        Id tplId = createTemplate('{Name} statement', '<p>Hi {Name}</p>');
        DocGen_Button__mdt emailCfg = new DocGen_Button__mdt(
            DeveloperName = 'Account_Email',
            MasterLabel = 'Account Email',
            Object_API_Name__c = 'Account',
            Template_Id__c = tplId,
            Action_Type__c = 'Email',
            Active__c = true
        );
        DocGenButtonController.configOverride = new List<DocGen_Button__mdt>{ emailCfg };

        Test.startTest();
        DocGenSendEmailComposer.Draft d = DocGenButtonController.getEmailDraft(a.Id, 'Account_Email', null);
        DocGenSendEmailComposer.Draft missing = DocGenButtonController.getEmailDraft(a.Id, 'No_Such_Button', null);
        Test.stopTest();

        System.assertEquals(TRICKY_NAME + ' statement', d.subject);
        System.assertEquals(DocGenSendEmailComposer.SOURCE_TEMPLATE, d.bodySource);
        System.assertEquals('', missing.subject, 'a draft that cannot be built is blank, never an error');
        System.assertEquals(DocGenSendEmailComposer.SOURCE_NONE, missing.subjectSource);
    }

    @IsTest
    static void templateEditorSavesAndClearsSendEmailText() {
        Id tplId = createTemplate(null, null);
        Map<String, Object> fields = new Map<String, Object>{
            'Id' => tplId,
            'Name' => 'Statement',
            'Type__c' => 'HTML',
            'Base_Object_API__c' => 'Account',
            'Query_Config__c' => 'Name',
            'Send_Email_Subject__c' => '  {Name}\nstatement  ',
            'Send_Email_Body__c' => '<p>Hi {Name}</p>'
        };

        Test.startTest();
        DocGenController.saveTemplate(fields, false, null);
        DocGen_Template__c saved = [
            SELECT Send_Email_Subject__c, Send_Email_Body__c
            FROM DocGen_Template__c
            WHERE Id = :tplId
        ];
        fields.put('Send_Email_Subject__c', '   ');
        fields.put('Send_Email_Body__c', '<p><br></p>');
        DocGenController.saveTemplate(fields, false, null);
        Test.stopTest();

        System.assertEquals('{Name} statement', saved.Send_Email_Subject__c, 'one line, trimmed');
        System.assertEquals('<p>Hi {Name}</p>', saved.Send_Email_Body__c);
        DocGen_Template__c cleared = [
            SELECT Send_Email_Subject__c, Send_Email_Body__c
            FROM DocGen_Template__c
            WHERE Id = :tplId
        ];
        System.assertEquals(null, cleared.Send_Email_Subject__c, 'blank clears it, so the org default applies');
        System.assertEquals(null, cleared.Send_Email_Body__c, 'an empty editor clears it');
    }

    @IsTest
    static void exportImportCarriesSendEmailText() {
        Id tplId = createTemplate('{Name} statement', '<p>Hi {Name}</p>');

        Test.startTest();
        String bundle = DocGenController.exportTemplate(tplId);
        delete [SELECT Id FROM DocGen_Template__c WHERE Id = :tplId];
        Id importedId = DocGenController.importTemplate(bundle);
        Test.stopTest();

        DocGen_Template__c imported = [
            SELECT Send_Email_Subject__c, Send_Email_Body__c
            FROM DocGen_Template__c
            WHERE Id = :importedId
        ];
        System.assertEquals('{Name} statement', imported.Send_Email_Subject__c, 'subject survives a migration');
        System.assertEquals('<p>Hi {Name}</p>', imported.Send_Email_Body__c, 'body survives a migration');
    }

    @IsTest
    static void orgDefaultsSaveAndRejectOverLongText() {
        Test.startTest();
        DocGenSetupController.saveSendEmailDefaults('  {Name}  ', 'Attached: {Name}', true);
        Map<String, Object> fresh = DocGenSetupController.getSettingsFresh();
        Boolean rejected = false;
        try {
            DocGenSetupController.saveSendEmailDefaults('ok', 'x'.repeat(256), false);
        } catch (AuraHandledException e) {
            rejected = true;
        }
        Test.stopTest();

        System.assertEquals('{Name}', fresh.get('Send_Email_Default_Subject__c'), 'trimmed and stored');
        System.assertEquals('Attached: {Name}', fresh.get('Send_Email_Default_Body__c'));
        System.assertEquals(true, fresh.get('Send_Email_Default_Override__c'), 'the override switch is stored');
        System.assert(rejected, 'text longer than the 255-character field is rejected, not cut');
    }
}
