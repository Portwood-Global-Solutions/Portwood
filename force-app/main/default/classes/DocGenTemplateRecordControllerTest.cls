@IsTest
private class DocGenTemplateRecordControllerTest {
    @TestSetup
    static void setup() {
        insert new DocGen_Template__c(
            Name = 'Record Page Template',
            Type__c = 'Word',
            Base_Object_API__c = 'Account',
            Output_Format__c = 'PDF'
        );
    }

    private static Id templateId() {
        return [SELECT Id FROM DocGen_Template__c WHERE Name = 'Record Page Template' LIMIT 1].Id;
    }

    /** A Standard User holding exactly one Portwood permission set. */
    private static User userWith(String permSetName, String alias) {
        User u;
        // Setup DML (User, PermissionSetAssignment) must not share a transaction with
        // the template DML above — MIXED_DML_OPERATION. runAs gives it its own context.
        System.runAs(new User(Id = UserInfo.getUserId())) {
            Profile std = [SELECT Id FROM Profile WHERE Name = 'Standard User' LIMIT 1];
            u = new User(
                Alias = alias,
                Email = alias + '@example.com',
                EmailEncodingKey = 'UTF-8',
                LastName = 'RecordEditor' + alias,
                LanguageLocaleKey = 'en_US',
                LocaleSidKey = 'en_US',
                ProfileId = std.Id,
                TimeZoneSidKey = 'America/Los_Angeles',
                UserName = alias + '_' + System.currentTimeMillis() + '@example.com.docgen'
            );
            insert u;
            PermissionSet ps = [SELECT Id FROM PermissionSet WHERE Name = :permSetName LIMIT 1];
            insert new PermissionSetAssignment(AssigneeId = u.Id, PermissionSetId = ps.Id);
        }
        return u;
    }

    @IsTest
    static void adminCanEdit() {
        User admin = userWith('DocGen_Admin', 'dgrpadm');
        Id tId = templateId();
        Map<String, Object> result;
        Test.startTest();
        System.runAs(admin) {
            result = DocGenTemplateRecordController.getTemplateAccess(tId);
        }
        Test.stopTest();
        System.assertEquals(true, result.get('canRead'), 'DocGen_Admin reads every template (View All)');
        System.assertEquals(true, result.get('canEdit'), 'DocGen_Admin edits every template (Modify All)');
    }

    @IsTest
    static void docGenUserIsReadOnly() {
        User reader = userWith('DocGen_User', 'dgrpusr');
        Id tId = templateId();
        Map<String, Object> result;
        Test.startTest();
        System.runAs(reader) {
            result = DocGenTemplateRecordController.getTemplateAccess(tId);
        }
        Test.stopTest();
        System.assertEquals(true, result.get('canRead'), 'DocGen_User can read templates (View All)');
        System.assertEquals(false, result.get('canEdit'), 'DocGen_User has no Edit on templates — read-only view');
    }

    @IsTest
    static void nullIdIsRejected() {
        Boolean threw = false;
        try {
            DocGenTemplateRecordController.getTemplateAccess(null);
        } catch (AuraHandledException e) {
            threw = true;
        }
        System.assert(threw, 'A missing template ID must be rejected, not answered');
    }

    @IsTest
    static void nonTemplateIdIsRejected() {
        Account acct = new Account(Name = 'Not a template');
        insert acct;
        Boolean threw = false;
        try {
            DocGenTemplateRecordController.getTemplateAccess(acct.Id);
        } catch (AuraHandledException e) {
            threw = true;
        }
        System.assert(threw, 'An Account ID must not be answered as if it were a template');
    }
}
