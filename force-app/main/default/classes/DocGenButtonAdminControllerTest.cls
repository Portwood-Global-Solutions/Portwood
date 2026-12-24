/**
 * Tests for DocGenButtonAdminController — the Command Hub button builder's
 * server side. The Metadata API deploy itself is a no-op in test context
 * (custom metadata can't be deployed during a test), so saveButtonConfig is
 * exercised for validation + build-up only; the read/describe helpers and the
 * dev-name sanitizer are covered directly.
 */
@IsTest
private class DocGenButtonAdminControllerTest {
    @TestSetup
    static void setup() {
        TestDataFactory.createStandardTestData(); // assigns DocGen_Admin to the running user
    }

    @IsTest
    static void getters_returnDataWithoutError() {
        Test.startTest();
        List<DocGenButtonAdminController.ButtonConfigDTO> cfgs = DocGenButtonAdminController.getButtonConfigs(
            'Document'
        );
        List<DocGenButtonAdminController.Option> tpls = DocGenButtonAdminController.getTemplateOptions();
        List<DocGenButtonAdminController.Option> rts = DocGenButtonAdminController.getObjectRecordTypes('Account');
        List<DocGenButtonAdminController.Option> none = DocGenButtonAdminController.getObjectRecordTypes(null);
        List<DocGenButtonAdminController.Option> bogus = DocGenButtonAdminController.getObjectRecordTypes(
            'No_Such_Obj__x'
        );
        Test.stopTest();

        System.assertNotEquals(null, cfgs, 'Button configs list should be returned');
        System.assertNotEquals(null, tpls, 'Template options should be returned');
        Set<String> expectedRecordTypes = new Set<String>();
        for (Schema.RecordTypeInfo recordType : Account.SObjectType.getDescribe().getRecordTypeInfos()) {
            if (recordType.isActive() && !recordType.isMaster()) {
                expectedRecordTypes.add(recordType.getDeveloperName());
            }
        }
        Set<String> listedRecordTypes = new Set<String>();
        for (DocGenButtonAdminController.Option recordType : rts) {
            listedRecordTypes.add(recordType.value);
        }
        System.assertEquals(expectedRecordTypes, listedRecordTypes, 'List all active non-master Account record types');
        System.assertEquals(0, none.size(), 'A blank object yields no record types');
        System.assertEquals(0, bogus.size(), 'An unknown object yields no record types');
    }

    @IsTest
    static void saveButtonConfig_validDto_deployIsNoOpInTest() {
        DocGenButtonAdminController.testMetadataOverride = true; // has metadata-write permission
        // Map param (as the LWC sends it) — sortOrder deliberately a STRING to prove
        // it no longer breaks the whole bind (the "An object is required" bug).
        Map<String, Object> cfg = new Map<String, Object>{
            'label' => 'Test Invoice Button',
            'objectApiName' => 'Account',
            'templateApiName' => 'Some_Template_Key',
            'documentTitle' => 'Invoice for {Name}',
            'saveToRecord' => true,
            'active' => true,
            'sortOrder' => '3',
            'recordTypeDeveloperNames' => 'Standard'
        };

        Test.startTest();
        Id jobId = DocGenButtonAdminController.saveButtonConfig(cfg);
        Test.stopTest();

        System.assertEquals(null, jobId, 'Metadata deploy is skipped in test context (returns null)');
    }

    @IsTest
    static void canManageButtons_reflectsMetadataPermission() {
        DocGenButtonAdminController.testMetadataOverride = true;
        System.assertEquals(true, DocGenButtonAdminController.canManageButtons(), 'true with metadata permission');
        DocGenButtonAdminController.testMetadataOverride = false;
        System.assertEquals(false, DocGenButtonAdminController.canManageButtons(), 'false without it');
        // Real evaluation path (querying the running user's permissions) — coverage.
        DocGenButtonAdminController.testMetadataOverride = null;
        System.assertNotEquals(null, DocGenButtonAdminController.canManageButtons(), 'returns a real verdict');
    }

    @IsTest
    static void saveButtonConfig_withoutMetadataPermission_throws() {
        DocGenButtonAdminController.testMetadataOverride = false; // lacks Customize Application
        Boolean threw = false;
        try {
            DocGenButtonAdminController.saveButtonConfig(
                new Map<String, Object>{ 'label' => 'X', 'objectApiName' => 'Account', 'templateApiName' => 'K' }
            );
        } catch (Exception e) {
            threw = true;
        }
        System.assert(threw, 'Save must be blocked when the user cannot modify metadata');
    }

    @IsTest
    static void saveButtonConfig_missingObject_throws() {
        assertThrows(new Map<String, Object>{ 'label' => 'X', 'templateApiName' => 'K' }, 'object');
    }

    @IsTest
    static void saveButtonConfig_missingTemplate_throws() {
        assertThrows(new Map<String, Object>{ 'label' => 'X', 'objectApiName' => 'Account' }, 'template');
    }

    @IsTest
    static void saveButtonConfig_missingLabel_throws() {
        assertThrows(new Map<String, Object>{ 'objectApiName' => 'Account', 'templateApiName' => 'K' }, 'label');
    }

    @IsTest
    static void saveButtonConfig_validDeliveryMode_accepted() {
        DocGenButtonAdminController.testMetadataOverride = true;
        Map<String, Object> cfg = new Map<String, Object>{
            'label' => 'Preview Button',
            'objectApiName' => 'Account',
            'templateApiName' => 'K',
            'deliveryMode' => 'preview_and_download' // lower-case: normalized on save
        };
        Test.startTest();
        Id jobId = DocGenButtonAdminController.saveButtonConfig(cfg);
        Test.stopTest();
        System.assertEquals(null, jobId, 'Valid delivery mode passes validation (deploy skipped in tests)');
    }

    @IsTest
    static void saveButtonConfig_invalidDeliveryMode_throws() {
        assertThrows(
            new Map<String, Object>{
                'label' => 'X',
                'objectApiName' => 'Account',
                'templateApiName' => 'K',
                'deliveryMode' => 'POPUP'
            },
            'a valid delivery mode'
        );
    }

    @IsTest
    static void sanitizeDevName_variants() {
        System.assertEquals('My_Button', DocGenButtonAdminController.sanitizeDevName('My Button'));
        System.assertEquals('B_123abc', DocGenButtonAdminController.sanitizeDevName('123abc'));
        System.assertEquals('A_b_c', DocGenButtonAdminController.sanitizeDevName('A!!b@@c'));
        System.assertEquals(null, DocGenButtonAdminController.sanitizeDevName('   '));
        System.assertEquals(null, DocGenButtonAdminController.sanitizeDevName(null));
    }

    /** A Standard User, with the Portwood permission set named, or none when blank. */
    private static User standardUser(String alias, String permissionSetName) {
        User u;
        System.runAs(new User(Id = UserInfo.getUserId())) {
            Profile std = [SELECT Id FROM Profile WHERE Name = 'Standard User' WITH USER_MODE LIMIT 1];
            String uniq = alias + String.valueOf(Datetime.now().getTime());
            u = new User(
                Alias = alias,
                Email = uniq + '@example.com',
                EmailEncodingKey = 'UTF-8',
                LastName = 'ButtonTest',
                LanguageLocaleKey = 'en_US',
                LocaleSidKey = 'en_US',
                ProfileId = std.Id,
                TimeZoneSidKey = 'America/Los_Angeles',
                Username = uniq + '@example.com.portwood'
            );
            Database.insert(u, AccessLevel.SYSTEM_MODE);
            if (String.isNotBlank(permissionSetName)) {
                List<String> names = new List<String>{ permissionSetName, 'portwoodglobal__' + permissionSetName };
                PermissionSet ps = [SELECT Id FROM PermissionSet WHERE Name IN :names WITH USER_MODE LIMIT 1];
                Database.insert(
                    new PermissionSetAssignment(AssigneeId = u.Id, PermissionSetId = ps.Id),
                    AccessLevel.SYSTEM_MODE
                );
            }
        }
        return u;
    }

    /**
     * Checkmarx tasks 482–484: the button and template reads run WITH USER_MODE. A Portwood
     * admin who is not a system administrator must still get the active templates and the
     * button list.
     */
    @IsTest
    static void portwoodAdminReadsButtonsAndTemplatesInUserMode() {
        Database.insert(
            new DocGen_Template__c(
                Name = 'Button Picker Template',
                API_Name__c = 'Button_Picker_Template',
                Base_Object_API__c = 'Account',
                Type__c = 'Word',
                Is_Active__c = true
            ),
            AccessLevel.SYSTEM_MODE
        );
        User portwoodAdmin = standardUser('dgbtna', 'DocGen_Admin');

        List<DocGenButtonAdminController.Option> options;
        List<DocGenButtonAdminController.ButtonConfigDTO> buttons;
        Test.startTest();
        System.runAs(portwoodAdmin) {
            options = DocGenButtonAdminController.getTemplateOptions();
            buttons = DocGenButtonAdminController.getButtonConfigs('Document');
        }
        Test.stopTest();

        Set<String> values = new Set<String>();
        for (DocGenButtonAdminController.Option o : options) {
            values.add(o.value);
        }
        System.assert(values.contains('key:Button_Picker_Template'), 'the active template is listed: ' + values);
        System.assertNotEquals(null, buttons, 'the button list loads in user mode');
    }

    /** USER_MODE is enforced: a user with no Portwood access cannot list the templates. */
    @IsTest
    static void userWithoutPortwoodAccessCannotListTemplates() {
        User outsider = standardUser('dgbtno', null);
        Boolean refused = false;
        Test.startTest();
        System.runAs(outsider) {
            try {
                DocGenButtonAdminController.getTemplateOptions();
            } catch (Exception e) {
                refused = true;
            }
        }
        Test.stopTest();
        System.assert(refused, 'the template read must be refused without template access');
    }

    private static void assertThrows(Map<String, Object> cfg, String context) {
        DocGenButtonAdminController.testMetadataOverride = true; // past the metadata gate to hit validation
        // NOTE: AuraHandledException.getMessage() returns "Script-thrown exception"
        // in test context, so we assert that a validation error is raised rather
        // than on its wording (the user-facing messages are asserted by hand-review).
        Boolean threw = false;
        try {
            DocGenButtonAdminController.saveButtonConfig(cfg);
        } catch (Exception e) {
            threw = true;
        }
        System.assert(threw, 'Expected a validation error for missing ' + context);
    }
}
