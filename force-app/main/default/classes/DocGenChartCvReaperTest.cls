// CxSAST: Test class — SOQL/DML findings are test data operations, not production code paths
@IsTest
private class DocGenChartCvReaperTest {
    @TestSetup
    static void setup() {
        TestDataFactory.createStandardTestData();
    }

    private static ContentVersion makeChartCv(String suffix) {
        ContentVersion cv = new ContentVersion(
            Title = 'docgen_chart_' + suffix,
            PathOnClient = 'chart.png',
            VersionData = Blob.valueOf('fake-png-bytes')
        );
        Database.insert(cv, AccessLevel.SYSTEM_MODE);
        return cv;
    }

    @IsTest
    static void freshChartCvsAreLeftAlone() {
        makeChartCv('fresh1');
        makeChartCv('fresh2');

        Test.startTest();
        Integer reaped = DocGenChartCvReaper.reap();
        Test.stopTest();

        // A CV created seconds ago may still be an in-flight render input. Reaping it
        // would blank the chart in a document that is mid-generation.
        System.assertEquals(0, reaped, 'Chart CVs younger than the age threshold must not be reaped');
        System.assertEquals(
            2,
            [SELECT COUNT() FROM ContentVersion WHERE Title LIKE 'docgen_chart_%'],
            'Both fresh chart CVs should survive'
        );
    }

    @IsTest
    static void nonChartFilesAreNeverTouched() {
        ContentVersion keep = new ContentVersion(
            Title = 'CustomerContract',
            PathOnClient = 'contract.pdf',
            VersionData = Blob.valueOf('not-a-chart')
        );
        Database.insert(keep, AccessLevel.SYSTEM_MODE);

        Test.startTest();
        DocGenChartCvReaper.reap();
        Test.stopTest();

        // The reaper deletes ContentDocuments. Scoping it to the docgen_chart_ prefix
        // is the only thing standing between it and a customer's real files.
        System.assertEquals(
            1,
            [SELECT COUNT() FROM ContentVersion WHERE Title = 'CustomerContract'],
            'A file without the docgen_chart_ prefix must never be reaped'
        );
    }

    private static ContentVersion makeAgedCv(String title) {
        ContentVersion cv = new ContentVersion(
            Title = title,
            PathOnClient = title + '.pdf',
            VersionData = Blob.valueOf('fake-pdf-bytes')
        );
        Database.insert(cv, AccessLevel.SYSTEM_MODE);
        // The reaper's age filter is on ContentVersion.CreatedDate; the parent
        // ContentDocument is only ever deleted by id, never date-filtered.
        Test.setCreatedDate(cv.Id, System.now().addMinutes(-120));
        return cv;
    }

    @IsTest
    static void oldPdfPartOfTerminalJobIsReaped() {
        DocGen_Job__c job = TestDataFactory.createTestJob();
        job.Status__c = 'Completed';
        Database.update(job, AccessLevel.SYSTEM_MODE);
        makeAgedCv('docgen_pdfpart_' + job.Id + '_00000');

        Test.startTest();
        Integer reaped = DocGenChartCvReaper.reap();
        Test.stopTest();

        System.assertEquals(1, reaped, 'A stale part whose job has finished is an orphan and must be reaped');
        System.assertEquals(
            0,
            [SELECT COUNT() FROM ContentVersion WHERE Title LIKE 'docgen_pdfpart_%'],
            'The orphaned part should be gone'
        );
    }

    @IsTest
    static void oldPdfPartOfRunningJobIsLeftAlone() {
        DocGen_Job__c job = TestDataFactory.createTestJob();
        job.Status__c = 'Processing';
        Database.update(job, AccessLevel.SYSTEM_MODE);
        // Old enough to pass the age filter, but the job is still running — a large
        // bulk job's batch + merge can legitimately outlast ORPHAN_AGE_MINUTES.
        makeAgedCv('docgen_pdfpart_' + job.Id + '_00000');

        Test.startTest();
        Integer reaped = DocGenChartCvReaper.reap();
        Test.stopTest();

        System.assertEquals(0, reaped, 'A part whose job is still Processing must never be reaped');
        System.assertEquals(
            1,
            [SELECT COUNT() FROM ContentVersion WHERE Title LIKE 'docgen_pdfpart_%'],
            'The in-flight part should survive'
        );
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
                LastName = 'ReaperTest',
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

    private static DocGen_Job__c jobWithStatus(String status) {
        DocGen_Job__c job = TestDataFactory.createTestJob();
        job.Status__c = status;
        Database.update(job, AccessLevel.SYSTEM_MODE);
        return job;
    }

    // Checkmarx task 493: the running-job check is WITH USER_MODE. A Portwood admin who
    // schedules the reaper (not a system administrator) still gets the job protection:
    // a finished job's old part is reaped and a running job's old part is kept.
    @IsTest
    static void portwoodAdminSchedulerProtectsRunningJobParts() {
        DocGen_Job__c finished = jobWithStatus('Completed');
        DocGen_Job__c running = jobWithStatus('Processing');
        User scheduler = standardUser('dgreapa', 'DocGen_Admin');

        Integer reaped;
        Integer partsLeft;
        System.runAs(scheduler) {
            makeAgedCv('docgen_pdfpart_' + finished.Id + '_00000');
            makeAgedCv('docgen_pdfpart_' + running.Id + '_00000');
            Test.startTest();
            reaped = DocGenChartCvReaper.reap();
            Test.stopTest();
            partsLeft = [SELECT COUNT() FROM ContentVersion WHERE Title LIKE 'docgen_pdfpart_%' WITH USER_MODE];
        }

        System.assertEquals(1, reaped, 'only the finished job part is reaped');
        System.assertEquals(1, partsLeft, 'the running job part is kept');
    }

    // Checkmarx task 493: if the job check cannot run (a scheduler with no Portwood access),
    // every part is kept, even one whose job has finished. Chart files are still reaped by age.
    @IsTest
    static void schedulerWithoutJobAccessKeepsPartsButReapsCharts() {
        DocGen_Job__c finished = jobWithStatus('Completed');
        User scheduler = standardUser('dgreapo', null);

        Integer reaped;
        Integer partsLeft;
        Integer chartsLeft;
        System.runAs(scheduler) {
            makeAgedCv('docgen_pdfpart_' + finished.Id + '_00000');
            makeAgedCv('docgen_chart_stale');
            Test.startTest();
            reaped = DocGenChartCvReaper.reap();
            Test.stopTest();
            partsLeft = [SELECT COUNT() FROM ContentVersion WHERE Title LIKE 'docgen_pdfpart_%' WITH USER_MODE];
            chartsLeft = [SELECT COUNT() FROM ContentVersion WHERE Title LIKE 'docgen_chart_%' WITH USER_MODE];
        }

        System.assertEquals(1, reaped, 'only the chart file is reaped');
        System.assertEquals(1, partsLeft, 'the part is kept when job state cannot be read');
        System.assertEquals(0, chartsLeft, 'the stale chart file is still reaped');
    }

    @IsTest
    static void parseJobIdRejectsNonPartTitles() {
        System.assertEquals(null, DocGenChartCvReaper.parseJobId('docgen_chart_001abc_deadbeef'));
        System.assertEquals(null, DocGenChartCvReaper.parseJobId('CustomerContract'));
        System.assertEquals(null, DocGenChartCvReaper.parseJobId('docgen_pdfpart_notanid_00000'));
        System.assertEquals(null, DocGenChartCvReaper.parseJobId(null));
    }

    @IsTest
    static void schedulableEntryPointRuns() {
        Test.startTest();
        String cron = System.schedule('DocGen Chart CV Reaper Test', '0 0 0 1 1 ? 2099', new DocGenChartCvReaper());
        Test.stopTest();

        System.assertNotEquals(null, cron, 'Reaper should be schedulable');
        System.assertEquals(
            1,
            [SELECT COUNT() FROM CronTrigger WHERE Id = :cron],
            'A CronTrigger should exist for the scheduled reaper'
        );
    }
}
