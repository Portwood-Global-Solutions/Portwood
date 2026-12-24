// CxSAST: Test fixtures only; production permission boundaries are exercised below.
@IsTest
private class DocGenJobCancelTest {
    @TestSetup
    static void setup() {
        TestDataFactory.createStandardTestData();
    }

    private static DocGen_Job__c bulkJob(String status) {
        DocGen_Job__c job = new DocGen_Job__c(
            Template__c = TestDataFactory.getTestTemplate().Id,
            Status__c = status,
            Query_Condition__c = 'Name = \'DocGen Test Account\''
        );
        insert job;
        return job;
    }

    private static String statusOf(Id jobId) {
        return [SELECT Status__c FROM DocGen_Job__c WHERE Id = :jobId].Status__c;
    }

    private static String cancelError(Id jobId) {
        try {
            DocGenJobCancel.cancel(jobId);
        } catch (DocGenException e) {
            return e.getMessage();
        }
        return null;
    }

    @IsTest
    static void ownerCancelsARunningJob() {
        DocGen_Job__c job = bulkJob('Processing');

        Test.startTest();
        DocGenBulkController.cancelJob(job.Id);
        Test.stopTest();

        System.assertEquals('Cancelled', statusOf(job.Id), 'The owner cancels their own running job.');
    }

    @IsTest
    static void cancellingTwiceIsHarmless() {
        DocGen_Job__c job = bulkJob('Queued');
        DocGenJobCancel.cancel(job.Id);

        System.assertEquals(null, cancelError(job.Id), 'A second cancel of the same job is a no-op.');
        System.assertEquals('Cancelled', statusOf(job.Id));
    }

    @IsTest
    static void finishedAndMergingJobsCannotBeCancelled() {
        assertNotCancellable('Completed');
        assertNotCancellable('Completed with Errors');
        assertNotCancellable('Failed');
        assertNotCancellable('Merging');
    }

    private static void assertNotCancellable(String status) {
        DocGen_Job__c job = bulkJob(status);
        String error = cancelError(job.Id);
        System.assertNotEquals(null, error, status + ' must not be cancellable.');
        System.assert(error.contains(status), 'The message names the status: ' + error);
        System.assertEquals(status, statusOf(job.Id), 'A refused cancel changes nothing.');
    }

    @IsTest
    static void giantQueryJobCannotBeCancelled() {
        DocGen_Job__c job = bulkJob('Processing');
        job.Parent_Record_Id__c = TestDataFactory.getTestAccount().Id;
        update job;

        System.assertNotEquals(null, cancelError(job.Id), 'Only bulk jobs can be cancelled.');
        System.assertEquals('Processing', statusOf(job.Id));
    }

    @IsTest
    static void anotherUserCannotCancelSomeoneElsesJob() {
        DocGen_Job__c job = bulkJob('Processing');
        Profile standard = [SELECT Id FROM Profile WHERE Name = 'Standard User' LIMIT 1];
        User other = new User(
            Alias = 'dgcancel',
            Email = 'docgen-cancel-test@example.com',
            EmailEncodingKey = 'UTF-8',
            LastName = 'DocGen Cancel Test',
            LanguageLocaleKey = 'en_US',
            LocaleSidKey = 'en_US',
            ProfileId = standard.Id,
            TimeZoneSidKey = 'America/Los_Angeles',
            Username = 'docgen-cancel-test.' +
                UserInfo.getOrganizationId() +
                '.' +
                System.currentTimeMillis() +
                '@example.com'
        );
        PermissionSet portwoodUser = [
            SELECT Id
            FROM PermissionSet
            WHERE Name IN ('DocGen_User', 'portwoodglobal__DocGen_User')
            LIMIT 1
        ];
        // Setup-object DML (User, PermissionSetAssignment) runs in its own runAs block:
        // mixing it with the job insert above in one transaction is MIXED_DML_OPERATION.
        System.runAs(new User(Id = UserInfo.getUserId())) {
            insert other;
            insert new PermissionSetAssignment(AssigneeId = other.Id, PermissionSetId = portwoodUser.Id);
        }

        System.runAs(other) {
            String error = cancelError(job.Id);
            System.assertNotEquals(null, error, 'A user who did not start the job cannot cancel it.');
            System.assert(error.contains('Only the person'), error);
            System.assertEquals(false, DocGenBulkController.getJobActions(job.Id).canCancel);
        }
        System.assertEquals('Processing', statusOf(job.Id));
    }

    @IsTest
    static void batchRunsNothingForAJobCancelledWhileQueued() {
        DocGen_Job__c job = bulkJob('Cancelled');

        Test.startTest();
        Database.executeBatch(new DocGenBatch(job.Id), 1);
        Test.stopTest();

        DocGen_Job__c after = [
            SELECT Status__c, Success_Count__c, Total_Records__c
            FROM DocGen_Job__c
            WHERE Id = :job.Id
        ];
        System.assertEquals('Cancelled', after.Status__c, 'start() must not flip a cancelled job to Processing.');
        System.assertEquals(0, after.Total_Records__c, 'start() must not select records for a cancelled job.');
        System.assertEquals(0, after.Success_Count__c, 'No record is generated for a cancelled job.');
    }

    @IsTest
    static void batchFinishKeepsTheCancelledStatus() {
        DocGen_Job__c job = bulkJob('Processing');
        DocGenBatch batch = new DocGenBatch(job.Id);
        DocGenJobCancel.cancel(job.Id);

        Test.startTest();
        batch.finish(null);
        Test.stopTest();

        System.assertEquals('Cancelled', statusOf(job.Id), 'finish() must not overwrite Cancelled with Completed.');
    }

    /** A batch context with no Apex job behind it, to drive execute() directly. */
    private class DetachedContext implements Database.BatchableContext {
        public Id getJobId() {
            return null;
        }
        public Id getChildJobId() {
            return null;
        }
    }

    @IsTest
    static void runningChunkStopsAndDiscardsStagedFilesOnceCancelled() {
        DocGen_Job__c job = bulkJob('Processing');
        DocGenBatch batch = new DocGenBatch(job.Id, true, true);
        ContentVersion staged = new ContentVersion(
            Title = 'docgen_merge_' + job.Id + '_00000',
            PathOnClient = 'docgen_merge_' + job.Id + '_00000.html',
            VersionData = Blob.valueOf('<p>staged</p>')
        );
        insert staged;
        DocGenJobCancel.cancel(job.Id);

        Test.startTest();
        batch.execute(new DetachedContext(), new List<SObject>{ TestDataFactory.getTestAccount() });
        Test.stopTest();

        DocGen_Job__c after = [SELECT Status__c, Success_Count__c FROM DocGen_Job__c WHERE Id = :job.Id];
        System.assertEquals('Cancelled', after.Status__c);
        System.assertEquals(0, after.Success_Count__c, 'A chunk that starts after the cancel generates nothing.');
        System.assertEquals(
            0,
            [SELECT COUNT() FROM ContentVersion WHERE Title LIKE :('docgen_merge_' + job.Id + '_%')],
            'The staged merge inputs of a cancelled job are deleted.'
        );
    }

    @IsTest
    static void browserBatchFinishKeepsTheCancelledStatus() {
        DocGen_Job__c job = bulkJob('Cancelled');
        job.Browser_Merge__c = true;
        update job;

        Test.startTest();
        new DocGenBrowserPdfBatch(job.Id).finish(null);
        Test.stopTest();

        System.assertEquals('Cancelled', statusOf(job.Id));
    }

    @IsTest
    static void browserPlannerStopsForACancelledJob() {
        DocGen_Job__c job = bulkJob('Cancelled');
        job.Browser_Merge__c = true;
        update job;

        Test.startTest();
        DocGenBrowserPdfPlanner.enqueue(job.Id, 'Account', null, 'Name ASC, Id ASC', 1);
        Test.stopTest();

        System.assertEquals(0, [SELECT COUNT() FROM DocGen_Browser_Pdf_Block__c WHERE Job__c = :job.Id]);
        System.assertEquals('Cancelled', statusOf(job.Id), 'The planner must not start a batch for a cancelled job.');
    }

    @IsTest
    static void cancelledBrowserJobCannotBeRetried() {
        DocGen_Job__c job = bulkJob('Cancelled');
        job.Browser_Merge__c = true;
        job.Total_Records__c = 2;
        job.Browser_Batch_Id__c = '707000000000001AAA';
        update job;

        Boolean refused = false;
        try {
            DocGenBrowserPdf.retry(job.Id);
        } catch (DocGenException e) {
            refused = true;
        }
        System.assert(refused, 'Retry must not restart a job the user cancelled.');
        System.assertEquals('Cancelled', statusOf(job.Id));
    }

    @IsTest
    static void oversizedRecordFallbackStopsForACancelledJob() {
        DocGen_Job__c job = bulkJob('Cancelled');

        Test.startTest();
        System.enqueueJob(new DocGenBulkGiantFallbackJob(job.Id, job.Template__c, new List<Id>()));
        Test.stopTest();

        System.assertEquals('Cancelled', statusOf(job.Id), 'The fallback must not mark a cancelled job Completed.');
    }

    @IsTest
    static void jobActionsOfferCancelWhileRunningAndDownloadWhenReady() {
        DocGen_Job__c running = bulkJob('Processing');
        DocGenBulkController.JobActions whileRunning = DocGenBulkController.getJobActions(running.Id);
        System.assertEquals(true, whileRunning.isRunning);
        System.assertEquals(true, whileRunning.canCancel, 'The owner can cancel a running job.');
        System.assertEquals(false, whileRunning.downloadReady);

        DocGen_Job__c ready = bulkJob('Completed');
        ready.Browser_Merge__c = true;
        ready.Total_Records__c = 2;
        ready.Success_Count__c = 2;
        ready.Error_Count__c = 0;
        update ready;
        DocGenBulkController.JobActions done = DocGenBulkController.getJobActions(ready.Id);
        System.assertEquals(false, done.isRunning);
        System.assertEquals(false, done.canCancel, 'A finished job has no Cancel.');
        System.assertEquals(true, done.downloadReady, 'A complete browser merge offers the download.');
        System.assertEquals(false, done.retryReady);

        DocGen_Job__c partial = bulkJob('Completed with Errors');
        partial.Browser_Merge__c = true;
        partial.Total_Records__c = 2;
        partial.Success_Count__c = 1;
        partial.Error_Count__c = 1;
        update partial;
        DocGenBulkController.JobActions incomplete = DocGenBulkController.getJobActions(partial.Id);
        System.assertEquals(false, incomplete.downloadReady);
        System.assertEquals(true, incomplete.retryReady, 'Missing PDFs can be retried.');

        DocGenJobCancel.cancel(running.Id);
        DocGenBulkController.JobActions cancelled = DocGenBulkController.getJobActions(running.Id);
        System.assertEquals(false, cancelled.isRunning, 'A cancelled job is finished.');
        System.assertEquals(false, cancelled.canCancel);
    }

    private static ContentVersion savedTo(Id recordId, String title) {
        ContentVersion version = new ContentVersion(
            Title = title,
            PathOnClient = title + '.pdf',
            VersionData = Blob.valueOf('%PDF-1.4 ' + title),
            FirstPublishLocationId = recordId
        );
        // Security review: not DML in a loop. Each call inserts one file. The scanner traces this
        // path from the loop in TestDataFactory.accountByName, which only reads Accounts.
        insert version;
        return [SELECT Id, ContentDocumentId FROM ContentVersion WHERE Id = :version.Id];
    }

    private static Boolean exists(Id documentId) {
        return [SELECT COUNT() FROM ContentDocument WHERE Id = :documentId] == 1;
    }

    @IsTest
    static void cancelDeletesTheDocumentsTheJobGenerated() {
        DocGen_Job__c job = bulkJob('Processing');
        Account account = TestDataFactory.getTestAccount();
        ContentVersion generated = savedTo(account.Id, 'Generated statement');
        // Security review: not DML in a loop. This test inserts one link, outside any loop; the
        // scanner traces the path from the read-only loop in TestDataFactory.accountByName.
        insert new ContentDocumentLink(
            ContentDocumentId = generated.ContentDocumentId,
            LinkedEntityId = job.Id,
            ShareType = 'V',
            Visibility = 'AllUsers'
        );
        ContentVersion unrelated = savedTo(account.Id, 'Signed contract');

        Test.startTest();
        DocGenBulkController.cancelJob(job.Id);
        Test.stopTest();

        System.assertEquals(
            false,
            exists(generated.ContentDocumentId),
            'The job’s document is deleted, record included.'
        );
        System.assertEquals(true, exists(unrelated.ContentDocumentId), 'Files the job did not generate stay.');
    }

    @IsTest
    static void cancelDeletesPinnedBrowserPdfsAndTheirBlocks() {
        DocGen_Job__c job = bulkJob('Processing');
        job.Browser_Merge__c = true;
        update job;
        Account account = TestDataFactory.getTestAccount();
        ContentVersion pdf = new ContentVersion(
            Title = 'Private statement',
            PathOnClient = 'Private statement.pdf',
            VersionData = Blob.valueOf('%PDF-1.4 private'),
            SharingPrivacy = 'P'
        );
        insert pdf;
        Id documentId = [SELECT ContentDocumentId FROM ContentVersion WHERE Id = :pdf.Id].ContentDocumentId;
        insert new DocGen_Browser_Pdf_Block__c(
            Job__c = job.Id,
            First_Ordinal__c = 1,
            Last_Ordinal__c = 1,
            Source_Ids__c = JSON.serialize(new List<Id>{ account.Id }),
            Version_Ids__c = JSON.serialize(new List<Id>{ pdf.Id }),
            Success_Count__c = 1,
            Complete__c = true
        );

        Test.startTest();
        DocGenJobCancel.cancel(job.Id);
        Test.stopTest();

        System.assertEquals(false, exists(documentId), 'A pinned browser-merge PDF is deleted.');
        System.assertEquals(0, [SELECT COUNT() FROM DocGen_Browser_Pdf_Block__c WHERE Job__c = :job.Id]);
    }

    @IsTest
    static void cleanupLeavesAJobThatIsNotCancelledAlone() {
        DocGen_Job__c job = bulkJob('Processing');
        ContentVersion generated = savedTo(job.Id, 'Still running');

        Test.startTest();
        System.enqueueJob(new DocGenJobCleanup(job.Id));
        Test.stopTest();

        System.assertEquals(true, exists(generated.ContentDocumentId), 'Only a cancelled job’s files are deleted.');
    }

    @IsTest
    static void canCancelAnyJobMatchesTheAdministratorCheck() {
        System.assertEquals(DocGenBrowserPdf.isAdministrator(), DocGenBulkController.canCancelAnyJob());
    }
}
