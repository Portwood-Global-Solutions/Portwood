// CxSAST: Test class — SOQL/DML findings are test data operations, not production code paths
@IsTest
private class DocGenBulkFlowActionTest {
    @TestSetup
    static void setup() {
        TestDataFactory.assignAdminPermissionSet();
        DocGen_Template__c temp = new DocGen_Template__c(
            Name = 'Test Bulk Template',
            Base_Object_API__c = 'Account',
            Type__c = 'Word'
        );
        Database.insert(temp, AccessLevel.SYSTEM_MODE);
        insert new Account(Name = 'Test Account 1', Website = 'https://test1.com');
        insert new Account(Name = 'Test Account 2', Website = 'https://test2.com');
    }

    @IsTest
    static void testGenerateBulkDocuments() {
        User u = [SELECT Id FROM User WHERE Id = :UserInfo.getUserId()];
        System.runAs(u) {
            DocGen_Template__c temp = [SELECT Id FROM DocGen_Template__c LIMIT 1];

            DocGenBulkFlowAction.Request req = new DocGenBulkFlowAction.Request();
            req.templateId = temp.Id;
            req.queryCondition = 'Name = \'Test Account 1\'';

            Test.startTest();
            List<DocGenBulkFlowAction.Response> responses = DocGenBulkFlowAction.generateBulkDocuments(
                new List<DocGenBulkFlowAction.Request>{ req }
            );
            Test.stopTest();

            System.assertEquals(1, responses.size(), 'Should have one response');
            System.assertNotEquals(null, responses[0].jobId, 'Should have a jobId');

            DocGen_Job__c job = [SELECT Status__c, Total_Records__c FROM DocGen_Job__c WHERE Id = :responses[0].jobId];
            // Note: Status might be Processing or Completed depending on execution speed in test
            System.assertNotEquals(null, job.Status__c, 'Job should have a status');
        }
    }

    @IsTest
    static void browserMergeReturnsAnAuthenticatedJobLink() {
        DocGen_Template__c template = [SELECT Id FROM DocGen_Template__c LIMIT 1];
        template.Type__c = 'HTML';
        template.Output_Format__c = 'PDF';
        template.Is_Active__c = true;
        update template;

        DocGenBulkFlowAction.Request request = new DocGenBulkFlowAction.Request();
        request.templateId = template.Id;
        request.queryCondition = 'Name = \'Test Account 1\'';
        request.browserMerge = true;
        request.sortOrder = 'Name ASC';
        DocGenBulkFlowAction.Response response = DocGenBulkFlowAction.generateBulkDocuments(
            new List<DocGenBulkFlowAction.Request>{ request }
        )[0];

        System.assertEquals(true, response.success);
        System.assert(response.downloadUrl.startsWith(URL.getOrgDomainUrl().toExternalForm()));
        System.assert(response.downloadUrl.endsWith('jobId=' + response.jobId));
        DocGen_Job__c job = [SELECT Browser_Merge__c, Merged_PDF_CV__c FROM DocGen_Job__c WHERE Id = :response.jobId];
        System.assertEquals(true, job.Browser_Merge__c);
        System.assertEquals(null, job.Merged_PDF_CV__c);
    }

    // #740 — Merge PDFs in Browser + Also Keep Individual Files used to drop the second
    // flag. Both must now land on ONE browser-merge job.
    @IsTest
    static void browserMergeWithKeepIndividualFilesCreatesOneJobThatKeepsFiles() {
        DocGen_Template__c template = [SELECT Id FROM DocGen_Template__c LIMIT 1];
        template.Type__c = 'HTML';
        template.Output_Format__c = 'PDF';
        template.Is_Active__c = true;
        update template;

        DocGenBulkFlowAction.Request both = new DocGenBulkFlowAction.Request();
        both.templateId = template.Id;
        both.queryCondition = 'Name = \'Test Account 1\'';
        both.browserMerge = true;
        both.keepIndividualFiles = true;

        DocGenBulkFlowAction.Request mergeOnly = new DocGenBulkFlowAction.Request();
        mergeOnly.templateId = template.Id;
        mergeOnly.queryCondition = 'Name = \'Test Account 2\'';
        mergeOnly.browserMerge = true;

        List<DocGenBulkFlowAction.Response> responses = DocGenBulkFlowAction.generateBulkDocuments(
            new List<DocGenBulkFlowAction.Request>{ both, mergeOnly }
        );

        System.assertEquals(true, responses[0].success, 'Both flags together must start: ' + responses[0].errorMessage);
        System.assertEquals(true, responses[1].success, 'Browser merge alone must start: ' + responses[1].errorMessage);
        System.assertEquals(2, [SELECT COUNT() FROM DocGen_Job__c], 'One job per request — never a second job.');
        DocGen_Job__c bothJob = [
            SELECT Browser_Merge__c, Keep_Individual_Files__c
            FROM DocGen_Job__c
            WHERE Id = :responses[0].jobId
        ];
        System.assertEquals(true, bothJob.Browser_Merge__c);
        System.assertEquals(true, bothJob.Keep_Individual_Files__c, 'Keep Individual Files must reach the job.');
        System.assertEquals(
            false,
            [SELECT Keep_Individual_Files__c FROM DocGen_Job__c WHERE Id = :responses[1].jobId]
            .Keep_Individual_Files__c,
            'Browser merge alone keeps its private-source behaviour.'
        );
    }

    @IsTest
    static void duplexPaddingInputReachesTheJob() {
        User u = [SELECT Id FROM User WHERE Id = :UserInfo.getUserId()];
        System.runAs(u) {
            DocGen_Template__c temp = [SELECT Id FROM DocGen_Template__c LIMIT 1];

            // Combined PDF + duplex on → the flag is persisted.
            DocGenBulkFlowAction.Request mergeReq = new DocGenBulkFlowAction.Request();
            mergeReq.templateId = temp.Id;
            mergeReq.queryCondition = 'Name = \'Test Account 1\'';
            mergeReq.combinedPdfOnly = true;
            mergeReq.duplexPadding = true;

            // Individual Files only (no combined bundle) + duplex on → forced off.
            DocGenBulkFlowAction.Request indivReq = new DocGenBulkFlowAction.Request();
            indivReq.templateId = temp.Id;
            indivReq.queryCondition = 'Name = \'Test Account 2\'';
            indivReq.combinedPdfOnly = false;
            indivReq.keepIndividualFiles = false;
            indivReq.duplexPadding = true;

            Test.startTest();
            List<DocGenBulkFlowAction.Response> res = DocGenBulkFlowAction.generateBulkDocuments(
                new List<DocGenBulkFlowAction.Request>{ mergeReq, indivReq }
            );
            Test.stopTest();

            DocGen_Job__c onJob = [SELECT Duplex_Padding__c FROM DocGen_Job__c WHERE Id = :res[0].jobId];
            DocGen_Job__c offJob = [SELECT Duplex_Padding__c FROM DocGen_Job__c WHERE Id = :res[1].jobId];
            System.assertEquals(true, onJob.Duplex_Padding__c, 'Combined PDF job should carry the duplex flag');
            System.assertNotEquals(
                true,
                offJob.Duplex_Padding__c,
                'Individual Files job must not carry the duplex flag'
            );
        }
    }

    @IsTest
    static void testGenerateBulkDocumentsErrorPath() {
        User u = [SELECT Id FROM User WHERE Id = :UserInfo.getUserId()];
        System.runAs(u) {
            // Use a null templateId to trigger the error/catch branch
            DocGenBulkFlowAction.Request req = new DocGenBulkFlowAction.Request();
            req.templateId = null;
            req.queryCondition = 'Name = \'Test\'';

            Test.startTest();
            List<DocGenBulkFlowAction.Response> responses = DocGenBulkFlowAction.generateBulkDocuments(
                new List<DocGenBulkFlowAction.Request>{ req }
            );
            Test.stopTest();

            System.assertEquals(1, responses.size(), 'Should have one response');
            System.assertNotEquals(null, responses[0].errorMessage, 'Should have an error message');
            System.assertEquals(null, responses[0].jobId, 'Should not have a jobId on error');

            List<DocGen_Error_Log__c> logs = [
                SELECT Context__c, Operation__c, Message__c
                FROM DocGen_Error_Log__c
                WHERE Context__c = 'DocGenBulkFlowAction'
            ];
            System.assertEquals(1, logs.size(), 'Bulk Flow failures should create a diagnostic log');
            System.assertEquals('Generate Bulk Documents', logs[0].Operation__c);
            System.assert(logs[0].Message__c != null, 'Diagnostic log should preserve the failure message');
        }
    }

    // ─── Template API Name addressing ────────────────────────────────────
    // Mirrors DocGenFlowAction so a Flow can reference a bulk template by its
    // stable API Name instead of an environment-specific record Id.

    @IsTest
    static void testGenerateBulk_byTemplateApiName() {
        User u = [SELECT Id FROM User WHERE Id = :UserInfo.getUserId()];
        System.runAs(u) {
            DocGen_Template__c temp = [SELECT Id FROM DocGen_Template__c LIMIT 1];
            temp.API_Name__c = 'Bulk_Template_Api_Key';
            Database.update(temp, AccessLevel.SYSTEM_MODE);

            DocGenBulkFlowAction.Request req = new DocGenBulkFlowAction.Request();
            req.templateApiName = 'Bulk_Template_Api_Key';
            req.queryCondition = 'Name = \'Test Account 1\'';

            Test.startTest();
            List<DocGenBulkFlowAction.Response> responses = DocGenBulkFlowAction.generateBulkDocuments(
                new List<DocGenBulkFlowAction.Request>{ req }
            );
            Test.stopTest();

            System.assertEquals(true, responses[0].success, 'API Name should resolve: ' + responses[0].errorMessage);
            System.assertNotEquals(null, responses[0].jobId, 'Should have a jobId when addressed by API Name');

            DocGen_Job__c job = [SELECT Template__c FROM DocGen_Job__c WHERE Id = :responses[0].jobId];
            System.assertEquals(temp.Id, job.Template__c, 'Job should target the template matched by API Name');
        }
    }

    @IsTest
    static void testGenerateBulk_unknownTemplateApiNameReturnsError() {
        User u = [SELECT Id FROM User WHERE Id = :UserInfo.getUserId()];
        System.runAs(u) {
            DocGenBulkFlowAction.Request req = new DocGenBulkFlowAction.Request();
            req.templateApiName = 'No_Such_Template_Api_Name';

            Test.startTest();
            List<DocGenBulkFlowAction.Response> responses = DocGenBulkFlowAction.generateBulkDocuments(
                new List<DocGenBulkFlowAction.Request>{ req }
            );
            Test.stopTest();

            System.assertEquals(false, responses[0].success, 'Unknown API Name should fail the request');
            System.assertEquals(null, responses[0].jobId, 'No job should be created for an unknown API Name');
            System.assert(
                responses[0].errorMessage.contains('No_Such_Template_Api_Name'),
                'Error should name the API Name that failed to resolve: ' + responses[0].errorMessage
            );
        }
    }

    // ─── Record-IDs collection input ─────────────────────────────────────
    // Lets a Flow that has already filtered records (e.g. via decision logic
    // or a Get Records collection) hand them directly to bulk generation
    // without saving a Query Filter or building a WHERE clause manually.

    @IsTest
    static void testBuildEffectiveCondition_idsOnly() {
        Account a = TestDataFactory.accountByName('Test Account 1');
        String result = DocGenBulkFlowAction.buildEffectiveCondition('Account', null, new List<String>{ a.Id });
        System.assert(result.startsWith('Id IN ('), 'Should start with Id IN, got: ' + result);
        System.assert(result.contains(a.Id), 'Should include the supplied ID');
    }

    @IsTest
    static void testBuildEffectiveCondition_idsAndCondition_combine() {
        Account a = TestDataFactory.accountByName('Test Account 1');
        String result = DocGenBulkFlowAction.buildEffectiveCondition(
            'Account',
            'Industry = \'Tech\'',
            new List<String>{ a.Id }
        );
        // Preserve both filters regardless of their normalized grouping.
        System.assert(result.contains('Industry'), 'Should preserve user condition');
        System.assert(result.contains(' AND ') && result.contains('Id IN ('), 'Should AND-combine, got: ' + result);
    }

    @IsTest
    static void testBuildEffectiveCondition_userOnly() {
        String result = DocGenBulkFlowAction.buildEffectiveCondition('Account', 'Industry = \'Tech\'', null);
        System.assertEquals('Industry = \'Tech\'', result);
    }

    @IsTest
    static void testBuildEffectiveCondition_invalidIdRejected() {
        try {
            DocGenBulkFlowAction.buildEffectiveCondition('Account', null, new List<String>{ 'not-an-id-haha' });
            System.assert(false, 'Should have thrown for invalid ID');
        } catch (DocGenException e) {
            System.assert(e.getMessage().contains('Invalid record ID'), 'Got: ' + e.getMessage());
        }
    }

    @IsTest
    static void testBuildEffectiveCondition_blanksSkipped() {
        Account a = TestDataFactory.accountByName('Test Account 1');
        String result = DocGenBulkFlowAction.buildEffectiveCondition(
            'Account',
            null,
            new List<String>{ '', null, a.Id, '   ' }
        );
        System.assertEquals('Id IN (\'' + a.Id + '\')', result, 'Blanks should be skipped silently');
    }

    @IsTest
    static void testEmptyRecordCollectionFailsClosedWithoutCreatingJob() {
        User u = [SELECT Id FROM User WHERE Id = :UserInfo.getUserId()];
        System.runAs(u) {
            DocGen_Template__c temp = [SELECT Id FROM DocGen_Template__c LIMIT 1];
            Integer jobsBefore = [SELECT COUNT() FROM DocGen_Job__c];

            DocGenBulkFlowAction.Request req = new DocGenBulkFlowAction.Request();
            req.templateId = temp.Id;
            req.recordIds = new List<String>();

            Test.startTest();
            List<DocGenBulkFlowAction.Response> responses = DocGenBulkFlowAction.generateBulkDocuments(
                new List<DocGenBulkFlowAction.Request>{ req }
            );
            Test.stopTest();

            System.assertEquals(false, responses[0].success, 'An empty selection must fail closed.');
            System.assertEquals(null, responses[0].jobId, 'An empty selection must not create a job.');
            System.assert(
                responses[0].errorMessage.contains('At least one record ID'),
                'The Flow should receive a useful empty-selection error.'
            );
            System.assertEquals(jobsBefore, [SELECT COUNT() FROM DocGen_Job__c], 'No job should be inserted.');
        }
    }

    @IsTest
    static void testUnscopedRequestFailsClosedWithoutCreatingJob() {
        User u = [SELECT Id FROM User WHERE Id = :UserInfo.getUserId()];
        System.runAs(u) {
            DocGen_Template__c temp = [SELECT Id FROM DocGen_Template__c LIMIT 1];
            DocGenBulkFlowAction.Request req = new DocGenBulkFlowAction.Request();
            req.templateId = temp.Id;

            Test.startTest();
            List<DocGenBulkFlowAction.Response> responses = DocGenBulkFlowAction.generateBulkDocuments(
                new List<DocGenBulkFlowAction.Request>{ req }
            );
            Test.stopTest();

            System.assertEquals(false, responses[0].success, 'An unscoped request must fail closed.');
            System.assertEquals(null, responses[0].jobId, 'An unscoped request must not create a job.');
        }
    }

    @IsTest
    static void testGenerateBulk_withRecordIdsInput_endToEnd() {
        User u = [SELECT Id FROM User WHERE Id = :UserInfo.getUserId()];
        System.runAs(u) {
            DocGen_Template__c temp = [SELECT Id FROM DocGen_Template__c LIMIT 1];
            // Two records cause Apex's batch framework to fire 2 chunks at the
            // default batchSize=1, which trips the test-mode "no more than one
            // executeBatch" governor. Two record IDs at batchSize=200 is the
            // valid shape — one Id IN clause, one chunk, one batch invocation.
            List<Account> accts = [SELECT Id FROM Account LIMIT 2];

            DocGenBulkFlowAction.Request req = new DocGenBulkFlowAction.Request();
            req.templateId = temp.Id;
            req.recordIds = new List<String>{ accts[0].Id, accts[1].Id };
            req.batchSize = 200;

            Test.startTest();
            List<DocGenBulkFlowAction.Response> responses = DocGenBulkFlowAction.generateBulkDocuments(
                new List<DocGenBulkFlowAction.Request>{ req }
            );
            Test.stopTest();

            System.assertEquals(
                true,
                responses[0].success,
                'IDs-only path should succeed: ' + responses[0].errorMessage
            );
            DocGen_Job__c job = [SELECT Query_Condition__c FROM DocGen_Job__c WHERE Id = :responses[0].jobId];
            System.assert(
                job.Query_Condition__c.startsWith('Id IN ('),
                'Job should be scoped by Id IN, got: ' + job.Query_Condition__c
            );
            System.assert(job.Query_Condition__c.contains(accts[0].Id), 'Should target first Account');
            System.assert(job.Query_Condition__c.contains(accts[1].Id), 'Should target second Account');
        }
    }

    @IsTest
    static void testGenerateBulk_combinesSemiJoinRecordIdsAndTemplateFilter() {
        User user = [SELECT Id FROM User WHERE Id = :UserInfo.getUserId()];
        System.runAs(user) {
            DocGen_Template__c template = [SELECT Id FROM DocGen_Template__c LIMIT 1];
            template.Record_Filter__c = 'Name LIKE \'Included %\'';
            Database.update(template, AccessLevel.SYSTEM_MODE);

            Account accepted = new Account(Name = 'Included and selected');
            Account noContact = new Account(Name = 'Included without matching Contact');
            Account differentTemplate = new Account(Name = 'Excluded by template');
            Account unselected = new Account(Name = 'Included outside supplied IDs');
            insert new List<Account>{ accepted, noContact, differentTemplate, unselected };
            insert new List<Contact>{
                new Contact(LastName = 'Eligible accepted', AccountId = accepted.Id),
                new Contact(LastName = 'Eligible outside template', AccountId = differentTemplate.Id),
                new Contact(LastName = 'Eligible outside IDs', AccountId = unselected.Id)
            };

            DocGenBulkFlowAction.Request request = new DocGenBulkFlowAction.Request();
            request.templateId = template.Id;
            request.queryCondition = 'Id IN (SELECT AccountId FROM Contact WHERE LastName LIKE \'Eligible %\')';
            request.recordIds = new List<String>{ accepted.Id, noContact.Id, differentTemplate.Id };
            request.combinedPdfOnly = false;
            request.batchSize = 200;

            Test.startTest();
            DocGenBulkFlowAction.Response result = DocGenBulkFlowAction.generateBulkDocuments(
                new List<DocGenBulkFlowAction.Request>{ request }
            )[0];
            Test.stopTest();

            System.assertEquals(true, result.success, 'Flow submission failed: ' + result.errorMessage);
            DocGen_Job__c job = [
                SELECT Query_Condition__c, Total_Records__c
                FROM DocGen_Job__c
                WHERE Id = :result.jobId
            ];
            System.assert(job.Query_Condition__c.toLowerCase().contains('select accountid from contact'));
            System.assertEquals(1, job.Total_Records__c, 'All three filters must restrict the selected Accounts.');
        }
    }

    @IsTest
    static void testGenerateBulk_sortOrderReachesTheJob() {
        User u = [SELECT Id FROM User WHERE Id = :UserInfo.getUserId()];
        System.runAs(u) {
            DocGen_Template__c temp = [SELECT Id FROM DocGen_Template__c LIMIT 1];

            DocGenBulkFlowAction.Request req = new DocGenBulkFlowAction.Request();
            req.templateId = temp.Id;
            // Scoped to one record: an unfiltered set spans more than one batch
            // execution, and a test method may only trigger executeBatch once.
            req.queryCondition = 'Name = \'Test Account 1\'';
            req.sortOrder = 'name desc';

            Test.startTest();
            List<DocGenBulkFlowAction.Response> responses = DocGenBulkFlowAction.generateBulkDocuments(
                new List<DocGenBulkFlowAction.Request>{ req }
            );
            Test.stopTest();

            System.assertEquals(
                true,
                responses[0].success,
                'Sorted Flow job should start: ' + responses[0].errorMessage
            );
            DocGen_Job__c job = [SELECT Sort_Order__c FROM DocGen_Job__c WHERE Id = :responses[0].jobId];
            System.assertEquals(
                'Name DESC NULLS LAST',
                job.Sort_Order__c,
                'The Flow input should be validated and canonicalized like the runner\'s.'
            );
        }
    }

    @IsTest
    static void testGenerateBulk_badSortOrderFailsTheActionNotTheInterview() {
        User u = [SELECT Id FROM User WHERE Id = :UserInfo.getUserId()];
        System.runAs(u) {
            DocGen_Template__c temp = [SELECT Id FROM DocGen_Template__c LIMIT 1];

            DocGenBulkFlowAction.Request req = new DocGenBulkFlowAction.Request();
            req.templateId = temp.Id;
            req.sortOrder = 'Bogus__c ASC';

            Test.startTest();
            List<DocGenBulkFlowAction.Response> responses = DocGenBulkFlowAction.generateBulkDocuments(
                new List<DocGenBulkFlowAction.Request>{ req }
            );
            Test.stopTest();

            // Reported on the outputs — a fault would take the whole Flow down.
            System.assertEquals(false, responses[0].success, 'A bad sort field should fail the action.');
            System.assertNotEquals(null, responses[0].errorMessage, 'The Flow author needs to be told why.');
        }
    }

    // ── Saved report as the record source ───────────────────────────────────
    // Apex tests cannot create a Report, so these cover the Flow-side guards,
    // the catchable report path, and the report job submit. Report resolution
    // itself is shared with the Bulk Generation screen.

    private static DocGenBulkFlowAction.Response runSingle(DocGenBulkFlowAction.Request req) {
        return DocGenBulkFlowAction.generateBulkDocuments(new List<DocGenBulkFlowAction.Request>{ req })[0];
    }

    @IsTest
    static void testReportAndRecordIdsTogetherFailClosed() {
        User u = [SELECT Id FROM User WHERE Id = :UserInfo.getUserId()];
        System.runAs(u) {
            DocGen_Template__c temp = [SELECT Id FROM DocGen_Template__c LIMIT 1];
            Account acct = [SELECT Id FROM Account LIMIT 1];
            DocGenBulkFlowAction.Request req = new DocGenBulkFlowAction.Request();
            req.templateId = temp.Id;
            req.reportId = '00O000000000001';
            req.recordIds = new List<String>{ acct.Id };

            Test.startTest();
            DocGenBulkFlowAction.Response res = runSingle(req);
            Test.stopTest();

            System.assertEquals(false, res.success, 'Two record sources must be rejected.');
            System.assert(res.errorMessage.contains('not both'), 'Unexpected error: ' + res.errorMessage);
            System.assertEquals(0, [SELECT COUNT() FROM DocGen_Job__c], 'No job should be inserted.');
        }
    }

    @IsTest
    static void testMalformedReportIdReportsErrorWithoutJob() {
        User u = [SELECT Id FROM User WHERE Id = :UserInfo.getUserId()];
        System.runAs(u) {
            DocGen_Template__c temp = [SELECT Id FROM DocGen_Template__c LIMIT 1];
            DocGenBulkFlowAction.Request req = new DocGenBulkFlowAction.Request();
            req.templateId = temp.Id;
            req.reportId = 'not-a-report';

            Test.startTest();
            DocGenBulkFlowAction.Response res = runSingle(req);
            Test.stopTest();

            System.assertEquals(false, res.success, 'A malformed Report ID must fail the action.');
            System.assert(res.errorMessage.contains('Invalid Report ID'), 'Unexpected error: ' + res.errorMessage);
            System.assertEquals(0, [SELECT COUNT() FROM DocGen_Job__c], 'No job should be inserted.');
        }
    }

    @IsTest
    static void testNonReportIdIsRejected() {
        User u = [SELECT Id FROM User WHERE Id = :UserInfo.getUserId()];
        System.runAs(u) {
            DocGen_Template__c temp = [SELECT Id FROM DocGen_Template__c LIMIT 1];
            Account acct = [SELECT Id FROM Account LIMIT 1];
            DocGenBulkFlowAction.Request req = new DocGenBulkFlowAction.Request();
            req.templateId = temp.Id;
            req.reportId = acct.Id;

            Test.startTest();
            DocGenBulkFlowAction.Response res = runSingle(req);
            Test.stopTest();

            System.assertEquals(false, res.success, 'An Account ID is not a report.');
            System.assert(
                res.errorMessage.contains('saved Salesforce report'),
                'Unexpected error: ' + res.errorMessage
            );
            System.assertEquals(0, [SELECT COUNT() FROM DocGen_Job__c], 'No job should be inserted.');
        }
    }

    @IsTest
    static void testUnknownReportFailsOnOutputsNotTheInterview() {
        User u = [SELECT Id FROM User WHERE Id = :UserInfo.getUserId()];
        System.runAs(u) {
            DocGen_Template__c temp = [SELECT Id FROM DocGen_Template__c LIMIT 1];
            DocGenBulkFlowAction.Request req = new DocGenBulkFlowAction.Request();
            req.templateId = temp.Id;
            // Report ID alone is a valid record source: it must reach report
            // resolution rather than the "no filter supplied" guard.
            req.reportId = '00O000000000001';

            Test.startTest();
            DocGenBulkFlowAction.Response res = runSingle(req);
            Test.stopTest();

            System.assertEquals(false, res.success, 'A report that cannot be read must fail the action.');
            System.assertNotEquals(null, res.errorMessage, 'The Flow author needs to be told why.');
            System.assert(
                !res.errorMessage.contains('WHERE condition must be supplied'),
                'Report ID must count as a record source: ' + res.errorMessage
            );
            System.assertEquals(0, [SELECT COUNT() FROM DocGen_Job__c], 'No job should be inserted.');
        }
    }

    @IsTest
    static void testReportAfterPendingDmlReturnsErrorInsteadOfFaulting() {
        User u = [SELECT Id FROM User WHERE Id = :UserInfo.getUserId()];
        System.runAs(u) {
            DocGen_Template__c temp = [SELECT Id FROM DocGen_Template__c LIMIT 1];
            Test.startTest();
            // Same shape as a Flow that creates a record before calling the action.
            insert new Account(Name = 'Created earlier in the Flow');
            DocGenBulkFlowAction.Request req = new DocGenBulkFlowAction.Request();
            req.templateId = temp.Id;
            req.reportId = '00O000000000001';
            DocGenBulkFlowAction.Response res = runSingle(req);
            Test.stopTest();

            System.assertEquals(false, res.success, 'A report after DML must fail on the outputs.');
            System.assert(
                res.errorMessage.contains('cannot run after this Flow transaction'),
                'Unexpected error: ' + res.errorMessage
            );
        }
    }

    @IsTest
    static void testToReportIdAcceptsReportPrefix() {
        Id reportId = DocGenBulkFlowAction.toReportId('  00O000000000001  ');
        System.assertEquals(Report.SObjectType, reportId.getSObjectType(), 'Should resolve to a Report ID.');
    }

    @IsTest
    static void testCombineWithIdClause() {
        String idClause = 'Id IN (\'001000000000001AAA\')';
        System.assertEquals(
            '(Industry = \'Tech\') AND ' + idClause,
            DocGenBulkFlowAction.combineWithIdClause('Account', 'Industry = \'Tech\'', idClause),
            'A WHERE condition should be ANDed with the report clause.'
        );
        System.assertEquals(
            idClause,
            DocGenBulkFlowAction.combineWithIdClause('Account', null, idClause),
            'A report alone should use its clause as-is.'
        );
    }

    @IsTest
    static void testSubmitReportJobInternalCreatesScopedJob() {
        User u = [SELECT Id FROM User WHERE Id = :UserInfo.getUserId()];
        System.runAs(u) {
            DocGen_Template__c temp = [SELECT Id FROM DocGen_Template__c LIMIT 1];
            List<Account> accts = [SELECT Id FROM Account LIMIT 2];
            String condition = 'Id IN (\'' + accts[0].Id + '\',\'' + accts[1].Id + '\')';

            Test.startTest();
            Id jobId = DocGenBulkController.submitReportJobInternal(
                temp.Id,
                condition,
                'Report job',
                false,
                200,
                false,
                null,
                null
            );
            Test.stopTest();

            DocGen_Job__c job = [SELECT Query_Condition__c, Label__c FROM DocGen_Job__c WHERE Id = :jobId];
            System.assertEquals(condition, job.Query_Condition__c, 'The report clause should scope the job.');
            System.assertEquals('Report job', job.Label__c, 'The label should carry through.');
        }
    }

    @IsTest
    static void testBulkFlowActionResponseCoverage() {
        User u = [SELECT Id FROM User WHERE Id = :UserInfo.getUserId()];
        System.runAs(u) {
            DocGenBulkFlowAction.Response res = new DocGenBulkFlowAction.Response();
            res.jobId = null;
            res.errorMessage = 'test';
            System.assertEquals(null, res.jobId, 'jobId should be null when not set');
            System.assertEquals('test', res.errorMessage, 'errorMessage should match assigned value');
        }
    }

    // ─── #815: many requests in one transaction ──────────────────────────
    // These measure submission only. Each rolls back its queued jobs, because a test
    // cannot run this many batches.

    private static DocGenBulkFlowAction.Request requestFor(Id templateId) {
        DocGenBulkFlowAction.Request req = new DocGenBulkFlowAction.Request();
        req.templateId = templateId;
        req.queryCondition = 'Name = \'Test Account 1\'';
        return req;
    }

    @IsTest
    static void manyRequestsInOneCallShareQueriesAndDml() {
        DocGen_Template__c template = [SELECT Id FROM DocGen_Template__c LIMIT 1];
        template.API_Name__c = 'Bulk_Shared_Template';
        Database.update(template, AccessLevel.SYSTEM_MODE);
        List<DocGenBulkFlowAction.Request> requests = new List<DocGenBulkFlowAction.Request>();
        for (Integer index = 0; index < 21; index++) {
            DocGenBulkFlowAction.Request req = requestFor(Math.mod(index, 2) == 0 ? template.Id : null);
            req.templateApiName = 'BULK_shared_template';
            req.sortOrder = 'Name ASC';
            requests.add(req);
        }

        Savepoint beforeSubmit = Database.setSavepoint();
        Integer queries = Limits.getQueries();
        Integer dml = Limits.getDmlStatements();
        List<DocGenBulkFlowAction.Response> responses = DocGenBulkFlowAction.generateBulkDocuments(requests);
        queries = Limits.getQueries() - queries;
        dml = Limits.getDmlStatements() - dml;
        Database.rollback(beforeSubmit);

        System.assertEquals(21, responses.size(), 'One response per request');
        Set<Id> jobIds = new Set<Id>();
        for (DocGenBulkFlowAction.Response response : responses) {
            System.assertEquals(true, response.success, 'Request failed: ' + response.errorMessage);
            jobIds.add(response.jobId);
        }
        System.assertEquals(21, jobIds.size(), 'Each request should have its own job');
        System.assertEquals(1, queries, 'Templates should be read once for the whole call');
        System.assert(dml < 21, 'Jobs should be inserted together, used ' + dml);
    }

    // A Flow loop calls the action once per item, so nothing can be shared between calls.
    @IsTest
    static void aFlowLoopUsesOneQueryPerCall() {
        Id templateId = [SELECT Id FROM DocGen_Template__c LIMIT 1].Id;
        Savepoint beforeSubmit = Database.setSavepoint();
        Integer queries = Limits.getQueries();
        List<DocGenBulkFlowAction.Response> responses = new List<DocGenBulkFlowAction.Response>();
        for (Integer index = 0; index < 21; index++) {
            responses.addAll(
                DocGenBulkFlowAction.generateBulkDocuments(
                    new List<DocGenBulkFlowAction.Request>{ requestFor(templateId) }
                )
            );
        }
        queries = Limits.getQueries() - queries;
        Database.rollback(beforeSubmit);

        for (DocGenBulkFlowAction.Response response : responses) {
            System.assertEquals(true, response.success, 'Call failed: ' + response.errorMessage);
        }
        System.assertEquals(21, queries, 'Each call should read its template once and nothing else');
    }

    @IsTest
    static void badRequestsFailAloneAndTheGoodJobRuns() {
        DocGen_Template__c template = [SELECT Id FROM DocGen_Template__c LIMIT 1];
        DocGen_Template__c deleted = new DocGen_Template__c(
            Name = 'Deleted Template',
            Base_Object_API__c = 'Account',
            Type__c = 'Word'
        );
        Database.insert(deleted, AccessLevel.SYSTEM_MODE);
        Database.delete(deleted, AccessLevel.SYSTEM_MODE);
        DocGenBulkFlowAction.Request unknownName = requestFor(null);
        unknownName.templateApiName = 'No_Such_Template';
        DocGenBulkFlowAction.Request badSort = requestFor(template.Id);
        badSort.sortOrder = 'NoSuchField__c ASC';

        Test.startTest();
        List<DocGenBulkFlowAction.Response> responses = DocGenBulkFlowAction.generateBulkDocuments(
            new List<DocGenBulkFlowAction.Request>{
                unknownName,
                requestFor(deleted.Id),
                null,
                requestFor(template.Id),
                badSort
            }
        );
        Test.stopTest();

        System.assertEquals(5, responses.size(), 'One response per request, in order');
        for (Integer index : new List<Integer>{ 0, 1, 2, 4 }) {
            System.assertEquals(false, responses[index].success, 'Request ' + index + ' should fail');
            System.assertNotEquals(null, responses[index].errorMessage, 'Request ' + index + ' needs a reason');
            System.assertEquals(null, responses[index].jobId, 'Request ' + index + ' should have no job');
        }
        System.assert(responses[0].errorMessage.contains('No_Such_Template'), responses[0].errorMessage);
        System.assert(responses[1].errorMessage.contains('Template not found'), responses[1].errorMessage);
        System.assertEquals(true, responses[3].success, 'The valid request should start: ' + responses[3].errorMessage);
        System.assertEquals(1, [SELECT COUNT() FROM DocGen_Job__c], 'Only the valid request creates a job');
        DocGen_Job__c job = [SELECT Total_Records__c FROM DocGen_Job__c WHERE Id = :responses[3].jobId];
        System.assertEquals(1, job.Total_Records__c, 'The batch should run the submitted condition');
        System.assertEquals(
            4,
            [SELECT COUNT() FROM DocGen_Error_Log__c WHERE Context__c = 'DocGenBulkFlowAction'],
            'Each failure should be logged'
        );
    }

    // One log insert per failure would pass the 150-statement DML limit, which faults the Flow.
    @IsTest
    static void aFullSaveOfFailingRequestsStillReturnsErrors() {
        List<DocGenBulkFlowAction.Request> requests = new List<DocGenBulkFlowAction.Request>();
        for (Integer index = 0; index < 200; index++) {
            DocGenBulkFlowAction.Request req = requestFor(null);
            req.templateApiName = 'No_Such_Template';
            requests.add(req);
        }
        Test.startTest();
        List<DocGenBulkFlowAction.Response> responses = DocGenBulkFlowAction.generateBulkDocuments(requests);
        System.assertEquals(1, Limits.getDmlStatements(), 'All failures should be logged in one statement');
        Test.stopTest();
        System.assertEquals(200, responses.size(), 'One response per request');
        System.assertEquals(false, responses[199].success, 'The last request should report its failure');
    }

    @IsTest
    static void aJobWhoseBatchCannotStartIsMarkedFailed() {
        Id templateId = [SELECT Id FROM DocGen_Template__c LIMIT 1].Id;
        DocGenBulkController.failBatchStartForTest = true;
        DocGenBulkFlowAction.Response response = DocGenBulkFlowAction.generateBulkDocuments(
            new List<DocGenBulkFlowAction.Request>{ requestFor(templateId) }
        )[0];

        System.assertEquals(false, response.success, 'The request should report the failure');
        System.assert(response.errorMessage.contains('batch could not start'), response.errorMessage);
        DocGen_Job__c job = [SELECT Status__c, Error_Log__c FROM DocGen_Job__c];
        System.assertEquals('Failed', job.Status__c, 'The job must not stay Queued forever');
        System.assert(job.Error_Log__c.contains('batch could not start'), job.Error_Log__c);
    }

    private static DocGen_Template__c browserTemplate(String name) {
        return new DocGen_Template__c(
            Name = name,
            Base_Object_API__c = 'Account',
            Type__c = 'HTML',
            Output_Format__c = 'PDF',
            Is_Active__c = true
        );
    }

    @IsTest
    static void manyBrowserMergeRequestsReturnErrorsInsteadOfFaulting() {
        DocGen_Template__c template = browserTemplate('Browser Template');
        Database.insert(template, AccessLevel.SYSTEM_MODE);
        Integer queueLimit = Limits.getLimitQueueableJobs();
        List<DocGenBulkFlowAction.Request> requests = new List<DocGenBulkFlowAction.Request>();
        for (Integer index = 0; index < queueLimit + 5; index++) {
            DocGenBulkFlowAction.Request req = requestFor(template.Id);
            req.browserMerge = true;
            requests.add(req);
        }

        Savepoint beforeSubmit = Database.setSavepoint();
        Integer queries = Limits.getQueries();
        List<DocGenBulkFlowAction.Response> responses = DocGenBulkFlowAction.generateBulkDocuments(requests);
        queries = Limits.getQueries() - queries;
        Integer jobs = [SELECT COUNT() FROM DocGen_Job__c];
        Database.rollback(beforeSubmit);

        System.assertEquals(3, queries, 'The template and access checks should run once for the whole call');
        for (Integer index = 0; index < responses.size(); index++) {
            DocGenBulkFlowAction.Response response = responses[index];
            if (index < queueLimit) {
                System.assertEquals(true, response.success, 'Request ' + index + ' failed: ' + response.errorMessage);
                System.assertNotEquals(null, response.downloadUrl, 'Request ' + index + ' needs its link');
            } else {
                System.assertEquals(false, response.success, 'Request ' + index + ' is over the queue limit');
                System.assert(response.errorMessage.contains('cannot start another'), response.errorMessage);
            }
        }
        System.assertEquals(queueLimit, jobs, 'A refused request must not leave a Queued job behind');
    }

    // Access is checked for all templates together; one allowed template must not let another through.
    @IsTest
    static void browserMergeStillRefusesTemplatesTheUserMayNotUse() {
        DocGen_Template__c allowed = browserTemplate('Allowed');
        DocGen_Template__c restricted = browserTemplate('Restricted');
        restricted.Required_Permission_Sets__c = 'No_Such_Permission_Set';
        DocGen_Template__c inactive = browserTemplate('Inactive');
        inactive.Is_Active__c = false;
        Database.insert(new List<DocGen_Template__c>{ allowed, restricted, inactive }, AccessLevel.SYSTEM_MODE);
        List<DocGenBulkFlowAction.Request> requests = new List<DocGenBulkFlowAction.Request>();
        for (DocGen_Template__c template : new List<DocGen_Template__c>{ restricted, allowed, inactive }) {
            DocGenBulkFlowAction.Request req = requestFor(template.Id);
            req.browserMerge = true;
            requests.add(req);
        }

        Savepoint beforeSubmit = Database.setSavepoint();
        List<DocGenBulkFlowAction.Response> responses = DocGenBulkFlowAction.generateBulkDocuments(requests);
        List<DocGen_Job__c> jobs = [SELECT Template__c FROM DocGen_Job__c];
        Database.rollback(beforeSubmit);

        System.assertEquals(false, responses[0].success, 'A missing permission set must refuse the template');
        System.assertEquals('Select an active PDF template.', responses[0].errorMessage);
        System.assertEquals(
            true,
            responses[1].success,
            'The allowed template should start: ' + responses[1].errorMessage
        );
        System.assertEquals(false, responses[2].success, 'An inactive template must be refused');
        System.assertEquals('Select an active PDF template.', responses[2].errorMessage);
        System.assertEquals(1, jobs.size(), 'Only the allowed template gets a job');
        System.assertEquals(allowed.Id, jobs[0].Template__c, 'Only the allowed template gets a job');
    }
}
