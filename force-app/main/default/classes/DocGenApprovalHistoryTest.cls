@IsTest
private class DocGenApprovalHistoryTest {
    private static User userWithPermissionSet(String permissionSetName, String alias) {
        Profile standard = [SELECT Id FROM Profile WHERE Name = 'Standard User' LIMIT 1];
        User u = new User(
            Alias = alias,
            Email = alias + '@example.com',
            EmailEncodingKey = 'UTF-8',
            LastName = 'DocGen Approval History Test',
            LanguageLocaleKey = 'en_US',
            LocaleSidKey = 'en_US',
            ProfileId = standard.Id,
            TimeZoneSidKey = 'America/Los_Angeles',
            Username = alias + '.' + UserInfo.getOrganizationId() + '.' + System.currentTimeMillis() + '@example.com'
        );
        List<String> names = new List<String>{ permissionSetName, 'portwoodglobal__' + permissionSetName };
        PermissionSet permissions = [SELECT Id FROM PermissionSet WHERE Name IN :names LIMIT 1];
        // Setup-object DML runs in its own runAs block to avoid MIXED_DML_OPERATION.
        System.runAs(new User(Id = UserInfo.getUserId())) {
            insert u;
            insert new PermissionSetAssignment(AssigneeId = u.Id, PermissionSetId = permissions.Id);
        }
        return u;
    }

    @IsTest
    static void approvalsTokenIsAStandaloneOptIn() {
        System.assertEquals(true, DocGenApprovalHistory.queryConfigMentionsApprovals('Name, Approvals'));
        System.assertEquals(true, DocGenApprovalHistory.queryConfigMentionsApprovals('approvals'));
        System.assertEquals(false, DocGenApprovalHistory.queryConfigMentionsApprovals('Name, MyApprovalsList'));
        System.assertEquals(false, DocGenApprovalHistory.queryConfigMentionsApprovals('Approvals__c'));
        System.assertEquals(false, DocGenApprovalHistory.queryConfigMentionsApprovals(null));
    }

    @IsTest
    static void stepsBecomeMergeRowsAcrossSubmissions() {
        // Approval records cannot be created without an approval process in the org, so the
        // query result is built from JSON: a submission with two acted-on steps, then a
        // resubmission whose submitter and approver are missing.
        String json =
            '[{"attributes":{"type":"ProcessInstance"},"Id":"04g000000000001","Status":"Approved",' +
            '"SubmittedBy":{"attributes":{"type":"User"},"Name":"Sam Submitter","Title":"Sales Rep"},' +
            '"Steps":{"totalSize":2,"done":true,"records":[' +
            '{"attributes":{"type":"ProcessInstanceStep"},"Id":"04h000000000001","StepStatus":"Started",' +
            '"Actor":{"attributes":{"type":"Name"},"Name":"Sam Submitter","Title":"Sales Rep",' +
            '"Email":"sam@example.com"}},' +
            '{"attributes":{"type":"ProcessInstanceStep"},"Id":"04h000000000002","StepStatus":"Approved",' +
            '"Comments":"Looks good","Actor":{"attributes":{"type":"Name"},"Name":"Ana Approver"},' +
            '"OriginalActor":{"attributes":{"type":"Name"},"Name":"Queue Owner"}}]}},' +
            '{"attributes":{"type":"ProcessInstance"},"Id":"04g000000000002","Status":"Rejected",' +
            '"Steps":{"totalSize":1,"done":true,"records":[' +
            '{"attributes":{"type":"ProcessInstanceStep"},"Id":"04h000000000003","StepStatus":"Rejected"}]}}]';
        List<ProcessInstance> instances = (List<ProcessInstance>) System.JSON.deserialize(
            json,
            List<ProcessInstance>.class
        );

        List<Object> rows = DocGenApprovalHistory.toRows(instances);

        System.assertEquals(3, rows.size(), 'One row per acted-on step, across both submissions');
        Map<String, Object> started = (Map<String, Object>) rows[0];
        System.assertEquals('Sam Submitter', started.get('ActorName'));
        System.assertEquals('Sales Rep', started.get('ActorTitle'));
        System.assertEquals('sam@example.com', started.get('ActorEmail'));
        System.assertEquals('Started', started.get('StepStatus'));
        System.assertEquals('', started.get('Comments'), 'Missing comments become blank');
        System.assertEquals('Approved', started.get('ProcessStatus'));
        System.assertEquals('Sam Submitter', started.get('SubmittedByName'));
        System.assertEquals('Sales Rep', started.get('SubmittedByTitle'));

        Map<String, Object> approved = (Map<String, Object>) rows[1];
        System.assertEquals('Ana Approver', approved.get('ActorName'));
        System.assertEquals('', approved.get('ActorTitle'), 'Missing title becomes blank');
        System.assertEquals('', approved.get('ActorEmail'), 'Missing email becomes blank');
        System.assertEquals('Queue Owner', approved.get('OriginalActorName'));
        System.assertEquals('Looks good', approved.get('Comments'));

        Map<String, Object> rejected = (Map<String, Object>) rows[2];
        System.assertEquals('Rejected', rejected.get('StepStatus'));
        System.assertEquals('Rejected', rejected.get('ProcessStatus'));
        System.assertEquals('', rejected.get('ActorName'), 'A step with no actor gives blanks');
        System.assertEquals('', rejected.get('OriginalActorName'));
        System.assertEquals('', rejected.get('SubmittedByName'), 'A submission with no submitter gives blanks');
        System.assertEquals('', rejected.get('SubmittedByTitle'));
    }

    @IsTest
    static void noRecordMeansNoRows() {
        Map<String, Object> result = DocGenApprovalHistory.load(null);
        System.assertEquals(0, result.get('totalSize'));
        System.assertEquals(null, DocGenApprovalHistory.lastLoadError);
    }

    @IsTest
    static void portwoodUserReadsApprovalHistoryInUserMode() {
        // The query runs in user mode, so it must not be refused for a user whose only Portwood
        // access is DocGen_User. load() swallows errors, so the test reads lastLoadError.
        User portwoodUser = userWithPermissionSet('DocGen_User', 'dgapprus');
        System.runAs(portwoodUser) {
            Account account = new Account(Name = 'Approval History Test');
            insert account;

            Map<String, Object> result = DocGenApprovalHistory.load(account.Id);

            System.assertEquals(
                null,
                DocGenApprovalHistory.lastLoadError,
                'A DocGen_User can read approval history in user mode'
            );
            System.assertEquals(0, result.get('totalSize'), 'A record never submitted has no approval steps');
        }
    }

    @IsTest
    static void portwoodAdminReadsApprovalHistoryInUserMode() {
        User admin = userWithPermissionSet('DocGen_Admin', 'dgapprad');
        System.runAs(admin) {
            Account account = new Account(Name = 'Approval History Admin Test');
            insert account;

            DocGenApprovalHistory.load(account.Id);

            System.assertEquals(
                null,
                DocGenApprovalHistory.lastLoadError,
                'A DocGen_Admin can read approval history in user mode'
            );
        }
    }
}
