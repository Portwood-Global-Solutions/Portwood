// CxSAST: Test fixtures only; production permission boundaries are exercised below.
@IsTest
private class DocGenBrowserPdfTest {
    private static final String REVISION = '0123456789abcdef0123456789abcdef';

    @TestSetup
    static void setup() {
        TestDataFactory.assignAdminPermissionSet();
        DocGen_Template__c template = new DocGen_Template__c(
            Name = 'Browser PDF Test',
            Type__c = 'HTML',
            Output_Format__c = 'PDF',
            Base_Object_API__c = 'Account',
            Query_Config__c = 'Name',
            Is_Active__c = true
        );
        insert template;
        ContentVersion html = new ContentVersion(
            Title = 'Browser PDF Test HTML',
            PathOnClient = 'template.html',
            VersionData = Blob.valueOf('<html><body><h1>{Name}</h1></body></html>'),
            FirstPublishLocationId = template.Id
        );
        insert html;
        insert new DocGen_Template_Version__c(
            Template__c = template.Id,
            Content_Version_Id__c = html.Id,
            Is_Active__c = true
        );
        insert new List<Account>{ new Account(Name = 'Zulu'), new Account(Name = 'Alpha') };
    }

    private static DocGen_Job__c makeJob(String status, Integer count, Integer success) {
        DocGen_Job__c job = new DocGen_Job__c(
            Template__c = [SELECT Id FROM DocGen_Template__c LIMIT 1]
            .Id,
            Label__c = 'Statements & receipts',
            Status__c = status,
            Browser_Merge__c = true,
            Browser_Revision__c = REVISION,
            Total_Records__c = count,
            Success_Count__c = success,
            Error_Count__c = count - success
        );
        insert job;
        return job;
    }

    private static ContentVersion makePdf(String title, String text) {
        return new ContentVersion(
            Title = title,
            PathOnClient = title + '.pdf',
            VersionData = Blob.valueOf('%PDF-1.4 ' + text),
            SharingPrivacy = 'P',
            SharingOption = 'R'
        );
    }

    private static DocGen_Browser_Pdf_Block__c block(
        Id jobId,
        Integer firstOrdinal,
        List<Id> sources,
        List<Id> pins,
        Integer success
    ) {
        return new DocGen_Browser_Pdf_Block__c(
            Job__c = jobId,
            First_Ordinal__c = firstOrdinal,
            Last_Ordinal__c = firstOrdinal + sources.size() - 1,
            Source_Ids__c = JSON.serialize(sources),
            Version_Ids__c = JSON.serialize(pins),
            Success_Count__c = success,
            Complete__c = success == sources.size()
        );
    }

    @IsTest
    static void readsPinnedVersionsInOrdinalOrderAndRejectsUnavailableBytes() {
        DocGen_Job__c job = makeJob('Completed', 2, 2);
        List<Account> accounts = [SELECT Id FROM Account ORDER BY Name DESC];
        List<ContentVersion> files = new List<ContentVersion>{ makePdf('First', 'one'), makePdf('Second', 'two') };
        insert files;
        insert new List<DocGen_Browser_Pdf_Block__c>{
            block(job.Id, 2, new List<Id>{ accounts[1].Id }, new List<Id>{ files[1].Id }, 1),
            block(job.Id, 1, new List<Id>{ accounts[0].Id }, new List<Id>{ files[0].Id }, 1)
        };
        ContentVersion first = [
            SELECT ContentDocumentId, ContentSize, Checksum
            FROM ContentVersion
            WHERE Id = :files[0].Id
        ];
        ContentVersion latest = makePdf('Updated', 'different content');
        latest.ContentDocumentId = first.ContentDocumentId;
        insert latest;
        DocGenBrowserPdf.JobDescription description = DocGenBrowserPdf.describe(job.Id);
        System.assertEquals(true, description.ready);
        System.assertEquals(5767168, description.maxSourceBytes);
        System.assertEquals(1048576, description.maxBatchBytes);
        System.assert(DocGenBrowserPdf.downloadUrl(job.Id).contains('jobId=' + job.Id));
        System.assert(
            new DocGenBulkPdfDownloadController().backUrl.endsWith('DocGen_Bulk_Gen'),
            'The download page links back to the Bulk Generation tab.'
        );
        DocGenBrowserPdf.ManifestPage all = DocGenBrowserPdf.getManifestPage(job.Id, REVISION, 0);
        System.assertEquals(2, all.sources.size());
        System.assertEquals(1, all.sources[0].ordinal);
        System.assertEquals(files[0].Id, all.sources[0].versionId, 'A later version is not a replacement for the pin.');
        System.assertEquals(first.ContentSize, all.sources[0].bytes);
        System.assertEquals(first.Checksum.toLowerCase(), all.sources[0].checksum);
        System.assertEquals(files[1].Id, all.sources[1].versionId);
        System.assertEquals(2, all.nextAfterOrdinal);
        System.assertEquals(true, all.done);
        System.assertEquals(0, DocGenBrowserPdf.getManifestPage(job.Id, REVISION, 2).sources.size());
        System.assertEquals(
            EncodingUtil.base64Encode(Blob.valueOf('%PDF-1.4 two')),
            DocGenBrowserPdf.getSources(job.Id, REVISION, new List<Integer>{ 2 })[0]
        );

        System.assertEquals(
            new List<String>{
                EncodingUtil.base64Encode(Blob.valueOf('%PDF-1.4 two')),
                EncodingUtil.base64Encode(Blob.valueOf('%PDF-1.4 one'))
            },
            DocGenBrowserPdf.getSources(job.Id, REVISION, new List<Integer>{ 2, 1 }),
            'Batched bytes must follow the caller’s order and keep the historical version pin.'
        );

        Boolean rejectedDuplicateOrdinal = false;
        try {
            DocGenBrowserPdf.getSources(job.Id, REVISION, new List<Integer>{ 1, 1 });
        } catch (DocGenException e) {
            rejectedDuplicateOrdinal = e.getMessage().contains('duplicate');
        }
        System.assert(rejectedDuplicateOrdinal, 'A source cannot appear twice in one batch.');

        Boolean rejectedWrongRevision = false;
        try {
            DocGenBrowserPdf.getSources(job.Id, 'invalid-revision', new List<Integer>{ 1, 2 });
        } catch (DocGenException e) {
            rejectedWrongRevision = true;
        }
        System.assert(rejectedWrongRevision, 'A different revision may not read a completed job.');

        delete new ContentDocument(Id = first.ContentDocumentId);
        Boolean rejectedDeletedVersion = false;
        try {
            DocGenBrowserPdf.getSources(job.Id, REVISION, new List<Integer>{ 2, 1 });
        } catch (DocGenException e) {
            rejectedDeletedVersion = true;
        }
        System.assert(rejectedDeletedVersion, 'A missing original File must fail instead of silently dropping a page.');
    }

    @IsTest
    static void standardPortwoodUserCannotReadAnotherUsersSources() {
        Profile standard = [SELECT Id FROM Profile WHERE Name = 'Standard User' LIMIT 1];
        User requester = new User(
            Alias = 'docgpdf',
            Email = 'docgen-pdf-test@example.com',
            EmailEncodingKey = 'UTF-8',
            LastName = 'DocGen Browser PDF Test',
            LanguageLocaleKey = 'en_US',
            LocaleSidKey = 'en_US',
            ProfileId = standard.Id,
            TimeZoneSidKey = 'America/Los_Angeles',
            Username = 'docgen-pdf-test.' +
                UserInfo.getOrganizationId() +
                '.' +
                System.currentTimeMillis() +
                '@example.com'
        );
        PermissionSet downloadUser = [
            SELECT Id
            FROM PermissionSet
            WHERE Name IN ('DocGen_User', 'portwoodglobal__DocGen_User')
            LIMIT 1
        ];
        insert requester;
        insert new PermissionSetAssignment(AssigneeId = requester.Id, PermissionSetId = downloadUser.Id);
        User owner = new User(Id = UserInfo.getUserId());
        DocGen_Job__c job;
        System.runAs(owner) {
            job = makeJob('Completed', 1, 1);
        }

        System.runAs(requester) {
            System.assertEquals(true, DocGen_Job__c.sObjectType.getDescribe().isAccessible());
            Boolean denied = false;
            try {
                DocGenBrowserPdf.getSources(job.Id, REVISION, new List<Integer>{ 1 });
            } catch (DocGenException e) {
                denied = e.getMessage().contains('unavailable');
            }
            System.assert(denied, 'Read access to Portwood Jobs does not authorize another user’s browser PDF.');
        }
    }

    @IsTest
    static void rejectsReadWhoseCombinedSizeExceedsOneMiB() {
        DocGen_Job__c job = makeJob('Completed', 2, 2);
        List<Account> accounts = [SELECT Id FROM Account ORDER BY Name];
        String tail = 'x'.leftPad(525000, 'x');
        List<ContentVersion> files = new List<ContentVersion>{ makePdf('First', tail), makePdf('Second', tail) };
        insert files;
        insert block(
            job.Id,
            1,
            new List<Id>{ accounts[0].Id, accounts[1].Id },
            new List<Id>{ files[0].Id, files[1].Id },
            2
        );

        Test.startTest();
        DocGenBrowserPdf.ManifestPage page = DocGenBrowserPdf.getManifestPage(job.Id, REVISION, 0);
        System.assertEquals(2, page.sources.size());
        System.assert(page.sources[0].bytes < DocGenBrowserPdf.MAX_SOURCE_BYTES);
        System.assert(page.sources[1].bytes < DocGenBrowserPdf.MAX_SOURCE_BYTES);
        Boolean rejectedOverBudget = false;
        try {
            DocGenBrowserPdf.getSources(job.Id, REVISION, new List<Integer>{ 1, 2 });
        } catch (DocGenException e) {
            rejectedOverBudget = e.getMessage().contains('up to 1 MiB');
        }
        Test.stopTest();
        System.assert(rejectedOverBudget, 'Two individually supported sources may exceed the combined byte budget.');
    }

    private static Id pinSizedFile(Integer size) {
        DocGen_Job__c job = makeJob('Completed', 1, 1);
        ContentVersion file = makePdf('Boundary', '');
        file.VersionData = Blob.valueOf('x'.leftPad(size, 'x'));
        insert file;
        insert block(job.Id, 1, new List<Id>{ [SELECT Id FROM Account LIMIT 1].Id }, new List<Id>{ file.Id }, 1);
        return job.Id;
    }

    @IsTest
    static void readsOnePinnedPdfAtTheSourceLimit() {
        Integer size = DocGenBrowserPdf.MAX_SOURCE_BYTES;
        Id jobId = pinSizedFile(size);
        Test.startTest();
        System.assertEquals(size, DocGenBrowserPdf.getManifestPage(jobId, REVISION, 0).sources[0].bytes);
        List<String> result = DocGenBrowserPdf.getSources(jobId, REVISION, new List<Integer>{ 1 });
        System.assertEquals(1, result.size());
        System.assertEquals(((size + 2) / 3) * 4, result[0].length());
        Test.stopTest();
    }

    @IsTest
    static void rejectsPinnedPdfOneByteOverTheSourceLimit() {
        Id jobId = pinSizedFile(DocGenBrowserPdf.MAX_SOURCE_BYTES + 1);
        Test.startTest();
        try {
            DocGenBrowserPdf.getManifestPage(jobId, REVISION, 0);
            System.assert(false, 'An oversized pin must fail the manifest.');
        } catch (DocGenException e) {
            System.assert(e.getMessage().contains('unavailable'));
        }
        try {
            DocGenBrowserPdf.getSources(jobId, REVISION, new List<Integer>{ 1 });
            System.assert(false, 'An oversized pin must fail before its body is read.');
        } catch (DocGenException e) {
            System.assert(e.getMessage().contains('unavailable'));
        }
        Test.stopTest();
    }

    // #740 — the 5.5 MiB cap covers Merge in Browser + Individual Files too: a kept file is
    // attached to its record (not private), and a 3 MiB one is still served by the single read.
    @IsTest
    static void keepIndividualFilesServesARecordFileLargerThanOneMiB() {
        DocGen_Job__c job = makeJob('Completed', 1, 1);
        update new DocGen_Job__c(Id = job.Id, Keep_Individual_Files__c = true);
        Account account = [SELECT Id FROM Account LIMIT 1];
        Integer size = 3 * 1048576;
        ContentVersion kept = new ContentVersion(
            Title = 'Kept record PDF',
            PathOnClient = 'Kept record PDF.pdf',
            VersionData = Blob.valueOf('x'.leftPad(size, 'x')),
            FirstPublishLocationId = account.Id
        );
        insert kept;
        insert block(job.Id, 1, new List<Id>{ account.Id }, new List<Id>{ kept.Id }, 1);

        Test.startTest();
        System.assertEquals(size, DocGenBrowserPdf.getManifestPage(job.Id, REVISION, 0).sources[0].bytes);
        List<String> result = DocGenBrowserPdf.getSources(job.Id, REVISION, new List<Integer>{ 1 });
        Test.stopTest();
        System.assertEquals(((size + 2) / 3) * 4, result[0].length(), 'The whole 3 MiB record file is returned.');
    }

    @IsTest
    static void rendersOnlyMissingSourceAndSavesAStandalonePrivatePdf() {
        DocGen_Job__c job = makeJob('Processing', 2, 1);
        List<Account> accounts = [SELECT Id FROM Account ORDER BY Name DESC];
        ContentVersion completed = makePdf('Already completed', 'keep me');
        insert completed;
        insert block(job.Id, 1, new List<Id>{ accounts[0].Id, accounts[1].Id }, new List<Id>{ completed.Id, null }, 1);

        Test.startTest();
        Id batchId = Database.executeBatch(new DocGenBrowserPdfBatch(job.Id), 1);
        update new DocGen_Job__c(Id = job.Id, Browser_Batch_Id__c = String.valueOf(batchId));
        Test.stopTest();

        DocGenBrowserPdf.JobDescription result = DocGenBrowserPdf.describe(job.Id);
        System.assertEquals('Completed', result.status, 'The remaining source should render successfully.');
        System.assertEquals(2, result.successCount);
        DocGenBrowserPdf.ManifestPage page = DocGenBrowserPdf.getManifestPage(job.Id, REVISION, 0);
        System.assertEquals(
            completed.Id,
            page.sources[0].versionId,
            'The successful source should not be rendered twice.'
        );
        Id newPdf = page.sources[1].versionId;
        ContentVersion cv = [
            SELECT SharingPrivacy, SharingOption, FirstPublishLocationId
            FROM ContentVersion
            WHERE Id = :newPdf
        ];
        System.assertEquals('P', cv.SharingPrivacy);
        System.assertEquals('R', cv.SharingOption);
        System.assertNotEquals(job.Id, cv.FirstPublishLocationId, 'No File should be attached to the public job.');
        System.assertNotEquals(
            accounts[1].Id,
            cv.FirstPublishLocationId,
            'No File should be attached to the source record.'
        );
    }

    private static DocGen_Template__c makeWordTemplate(String outputFormat) {
        DocGen_Template__c wordTpl = new DocGen_Template__c(
            Name = 'Browser Word Test ' + outputFormat,
            Type__c = 'Word',
            Output_Format__c = outputFormat,
            Base_Object_API__c = 'Account',
            Query_Config__c = 'Name',
            Is_Active__c = true
        );
        insert wordTpl;
        ContentVersion docx = TestDataFactory.createValidDocxFile(
            wordTpl.Id,
            '<?xml version="1.0" encoding="UTF-8" standalone="yes"?>' +
                '<w:document xmlns:w="http://schemas.openxmlformats.org/wordprocessingml/2006/main">' +
                '<w:body><w:p><w:r><w:t>Letter for {Name}</w:t></w:r></w:p></w:body></w:document>'
        );
        insert new DocGen_Template_Version__c(
            Template__c = wordTpl.Id,
            Content_Version_Id__c = docx.Id,
            Is_Active__c = true
        );
        return wordTpl;
    }

    @IsTest
    static void submitWordOutputTemplateAcceptsWordAndIgnoresDuplexPadding() {
        DocGen_Template__c wordTpl = makeWordTemplate('Native');
        DocGen_Template__c unsupported = new DocGen_Template__c(
            Name = 'Unsupported Excel Template',
            Type__c = 'Excel',
            Output_Format__c = 'Native',
            Base_Object_API__c = 'Account',
            Query_Config__c = 'Name',
            Is_Active__c = true
        );
        insert unsupported;

        Test.startTest();
        Id jobId = DocGenBrowserPdf.submit(wordTpl.Id, null, 'Donor Word Batch', 10, 'Name ASC', true);
        Boolean rejectedExcel = false;
        try {
            DocGenBrowserPdf.submit(unsupported.Id, null, 'Excel Batch', 10, null, false);
        } catch (DocGenException e) {
            rejectedExcel = e.getMessage().contains('PDF') || e.getMessage().contains('Word');
        }
        Test.stopTest();

        System.assert(rejectedExcel, 'Excel templates must be rejected from browser merge.');
        DocGen_Job__c job = [
            SELECT Browser_Merge__c, Duplex_Padding__c
            FROM DocGen_Job__c
            WHERE Id = :jobId
        ];
        System.assertEquals(true, job.Browser_Merge__c);
        System.assertEquals(false, job.Duplex_Padding__c, 'Duplex padding only applies to PDF browser merge.');

        DocGenBrowserPdf.JobDescription details = DocGenBrowserPdf.describe(jobId);
        System.assertEquals('Word', details.outputFormat);
        System.assertEquals('Donor Word Batch.docx', details.filename);
        System.assertEquals(false, details.duplexPadding);
    }

    @IsTest
    static void rendersWordOutputTemplateIntoStandalonePrivateDocxAndServesSources() {
        DocGen_Template__c wordTpl = makeWordTemplate('Native');
        DocGen_Job__c job = new DocGen_Job__c(
            Template__c = wordTpl.Id,
            Label__c = 'Word Letters',
            Status__c = 'Processing',
            Browser_Merge__c = true,
            Browser_Revision__c = REVISION,
            Total_Records__c = 2,
            Success_Count__c = 0,
            Error_Count__c = 0
        );
        insert job;
        List<Account> accounts = [SELECT Id, Name FROM Account ORDER BY Name ASC];
        insert block(job.Id, 1, new List<Id>{ accounts[0].Id, accounts[1].Id }, new List<Id>{ null, null }, 0);

        Test.startTest();
        Id batchId = Database.executeBatch(new DocGenBrowserPdfBatch(job.Id), 1);
        update new DocGen_Job__c(Id = job.Id, Browser_Batch_Id__c = String.valueOf(batchId));
        Test.stopTest();

        DocGenBrowserPdf.JobDescription details = DocGenBrowserPdf.describe(job.Id);
        System.assertEquals('Completed', details.status);
        System.assertEquals(true, details.ready);
        System.assertEquals('Word', details.outputFormat);
        System.assertEquals('Word Letters.docx', details.filename);
        System.assertEquals(2, details.successCount);

        DocGenBrowserPdf.ManifestPage page = DocGenBrowserPdf.getManifestPage(job.Id, REVISION, 0);
        System.assertEquals(2, page.sources.size());

        List<ContentVersion> versions = [
            SELECT Id, FileExtension, SharingPrivacy, SharingOption, FirstPublishLocationId
            FROM ContentVersion
            WHERE Id IN :new List<Id>{ page.sources[0].versionId, page.sources[1].versionId }
        ];
        System.assertEquals(2, versions.size());
        for (ContentVersion cv : versions) {
            System.assertEquals('docx', cv.FileExtension);
            System.assertEquals('P', cv.SharingPrivacy);
            System.assertEquals('R', cv.SharingOption);
            System.assertNotEquals(job.Id, cv.FirstPublishLocationId);
        }

        List<String> payloads = DocGenBrowserPdf.getSources(job.Id, REVISION, new List<Integer>{ 1, 2 });
        System.assertEquals(2, payloads.size());
        for (Integer i = 0; i < payloads.size(); i++) {
            Compression.ZipReader zr = new Compression.ZipReader(EncodingUtil.base64Decode(payloads[i]));
            Blob docXml = zr.getEntry('word/document.xml').getContent();
            System.assert(
                docXml.toString().contains('Letter for ' + accounts[i].Name),
                'Merged DOCX payload should contain the record name: ' + accounts[i].Name
            );
        }
    }

    // #740 — Merge in Browser + Individual Files: one job renders each record once, saves
    // that PDF to the record and the job's Files, and merges those same pinned versions.
    @IsTest
    static void keepIndividualFilesAttachesEachPdfToItsRecordAndTheJob() {
        DocGen_Job__c job = makeJob('Processing', 2, 0);
        update new DocGen_Job__c(Id = job.Id, Keep_Individual_Files__c = true);
        List<Account> accounts = [SELECT Id, Name FROM Account ORDER BY Name];
        insert block(job.Id, 1, new List<Id>{ accounts[0].Id, accounts[1].Id }, new List<Id>{ null, null }, 0);

        Test.startTest();
        Id batchId = Database.executeBatch(new DocGenBrowserPdfBatch(job.Id), 1);
        update new DocGen_Job__c(Id = job.Id, Browser_Batch_Id__c = String.valueOf(batchId));
        Test.stopTest();

        DocGenBrowserPdf.JobDescription result = DocGenBrowserPdf.describe(job.Id);
        System.assertEquals('Completed', result.status, 'Both records should render.');
        System.assertEquals(true, result.ready, 'The merged download must still be available.');
        DocGenBrowserPdf.ManifestPage page = DocGenBrowserPdf.getManifestPage(job.Id, REVISION, 0);
        System.assertEquals(2, page.sources.size());

        Set<Id> pinned = new Set<Id>{ page.sources[0].versionId, page.sources[1].versionId };
        Map<Id, ContentVersion> versions = new Map<Id, ContentVersion>(
            [
                SELECT Id, Title, FirstPublishLocationId, SharingPrivacy, ContentDocumentId
                FROM ContentVersion
                WHERE Id IN :pinned
            ]
        );
        System.assertEquals(2, versions.size(), 'Each record is rendered exactly once.');
        for (Integer i = 0; i < 2; i++) {
            ContentVersion cv = versions.get(page.sources[i].versionId);
            System.assertEquals(
                accounts[i].Id,
                cv.FirstPublishLocationId,
                'The merged source is the file attached to its own record.'
            );
            System.assertNotEquals('P', cv.SharingPrivacy, 'A record file follows the record\'s sharing.');
            System.assert(
                !cv.Title.startsWith('Portwood bulk PDF'),
                'A kept file uses the template\'s document title, not the internal source name: ' + cv.Title
            );
            System.assertEquals(
                1,
                [
                    SELECT COUNT()
                    FROM ContentDocumentLink
                    WHERE ContentDocumentId = :cv.ContentDocumentId AND LinkedEntityId = :job.Id
                ],
                'Each individual file is listed under the job\'s Files.'
            );
            System.assertEquals(
                1,
                [
                    SELECT COUNT()
                    FROM ContentDocumentLink
                    WHERE ContentDocumentId = :cv.ContentDocumentId AND LinkedEntityId = :accounts[i].Id
                ],
                'Each individual file is in its record\'s Notes & Attachments.'
            );
        }
    }

    // #740 — objects such as Pricebook2 reject FirstPublishLocationId. The kept file must
    // still save, be pinned for the merge, and reach the job's Files.
    @IsTest
    static void keepIndividualFilesSurvivesAnObjectThatRejectsPublishLocation() {
        DocGen_Template__c template = new DocGen_Template__c(
            Name = 'Browser PDF Pricebook',
            Type__c = 'HTML',
            Output_Format__c = 'PDF',
            Base_Object_API__c = 'Pricebook2',
            Query_Config__c = 'Name',
            Is_Active__c = true
        );
        insert template;
        ContentVersion html = new ContentVersion(
            Title = 'Pricebook HTML',
            PathOnClient = 'pricebook.html',
            VersionData = Blob.valueOf('<html><body><h1>{Name}</h1></body></html>'),
            FirstPublishLocationId = template.Id
        );
        insert html;
        insert new DocGen_Template_Version__c(
            Template__c = template.Id,
            Content_Version_Id__c = html.Id,
            Is_Active__c = true
        );
        Pricebook2 book = new Pricebook2(Name = 'Browser PDF Book', IsActive = true);
        insert book;
        DocGen_Job__c job = new DocGen_Job__c(
            Template__c = template.Id,
            Label__c = 'Pricebooks',
            Status__c = 'Processing',
            Browser_Merge__c = true,
            Keep_Individual_Files__c = true,
            Browser_Revision__c = REVISION,
            Total_Records__c = 1,
            Success_Count__c = 0,
            Error_Count__c = 0
        );
        insert job;
        insert block(job.Id, 1, new List<Id>{ book.Id }, new List<Id>{ null }, 0);

        Test.startTest();
        Id batchId = Database.executeBatch(new DocGenBrowserPdfBatch(job.Id), 1);
        update new DocGen_Job__c(Id = job.Id, Browser_Batch_Id__c = String.valueOf(batchId));
        Test.stopTest();

        DocGenBrowserPdf.JobDescription result = DocGenBrowserPdf.describe(job.Id);
        System.assertEquals('Completed', result.status, 'The kept file must save even without a publish location.');
        Id pinned = DocGenBrowserPdf.getManifestPage(job.Id, REVISION, 0).sources[0].versionId;
        Id documentId = [SELECT ContentDocumentId FROM ContentVersion WHERE Id = :pinned].ContentDocumentId;
        System.assertEquals(
            1,
            [
                SELECT COUNT()
                FROM ContentDocumentLink
                WHERE ContentDocumentId = :documentId AND LinkedEntityId = :job.Id
            ],
            'The kept file is listed under the job\'s Files.'
        );
    }

    @IsTest
    static void submitPersistsKeepIndividualFilesOnTheSingleBrowserJob() {
        Id templateId = [SELECT Id FROM DocGen_Template__c LIMIT 1].Id;
        Test.startTest();
        Id withFiles = DocGenBulkController.submitBrowserMergeJobWithIndividualFiles(
            templateId,
            'Name = \'Alpha\'',
            'With files',
            1,
            null,
            false,
            true
        );
        Id withoutFiles = DocGenBulkController.submitBrowserMergeJobWithPadding(
            templateId,
            'Name = \'Zulu\'',
            'Without files',
            1,
            null,
            false
        );
        Test.stopTest();
        System.assertEquals(
            true,
            [SELECT Keep_Individual_Files__c FROM DocGen_Job__c WHERE Id = :withFiles].Keep_Individual_Files__c
        );
        System.assertEquals(
            false,
            [SELECT Keep_Individual_Files__c FROM DocGen_Job__c WHERE Id = :withoutFiles].Keep_Individual_Files__c,
            'The existing browser merge entry point is unchanged.'
        );
    }

    // #759 — a block stopped by an error Apex can't catch (a CPU or heap LimitException)
    // rolls back its own writes. The job log used to say only "Sources 6–6: batch
    // transaction failed." Now the BatchApexErrorEvent names the record and the reason.

    // BatchApexErrorEvent fields are read-only; JSON builds one the way the platform delivers it.
    private static BatchApexErrorEvent stoppedBlock(Id blockId, String message) {
        return (BatchApexErrorEvent) JSON.deserialize(
            JSON.serialize(
                new Map<String, Object>{
                    'AsyncApexJobId' => String.valueOf(Id.valueOf('707000000000001')),
                    'JobScope' => String.valueOf(blockId),
                    'ExceptionType' => 'System.LimitException',
                    'Message' => message,
                    'Phase' => 'EXECUTE'
                }
            ),
            BatchApexErrorEvent.class
        );
    }

    @IsTest
    static void stoppedBlockIsNamedWithRecordAndReasonThroughTheBatchErrorEvent() {
        DocGen_Job__c job = makeJob('Processing', 1, 0);
        Account account = [SELECT Id FROM Account LIMIT 1];
        DocGen_Browser_Pdf_Block__c stopped = block(job.Id, 1, new List<Id>{ account.Id }, new List<Id>{ null }, 0);
        insert stopped;
        DocGenBrowserPdfBatch.failBlockForTest = true;

        Test.startTest();
        Id batchId = Database.executeBatch(new DocGenBrowserPdfBatch(job.Id), 1);
        update new DocGen_Job__c(Id = job.Id, Browser_Batch_Id__c = String.valueOf(batchId));
        try {
            Test.stopTest();
        } catch (Exception e) {
            System.debug(LoggingLevel.INFO, 'Block stopped as intended: ' + e.getMessage());
        }
        Test.getEventBus().deliver();

        // In a test the platform does not run finish() after execute() throws; finish()
        // copies this block log into the job log, and the next test covers the other order.
        String blockLog = [SELECT Error_Log__c FROM DocGen_Browser_Pdf_Block__c WHERE Id = :stopped.Id].Error_Log__c;
        System.assert(
            blockLog != null &&
                blockLog.startsWith('Sources 1–1 (' + account.Id + ')' + DocGenBatchFailureLog.BLOCK_MARKER) &&
                blockLog.contains('block stopped before any source was logged'),
            'The block names the record and the real error: ' + blockLog
        );
        System.assertEquals(false, DocGenBrowserPdf.describe(job.Id).ready, 'Download stays all-or-nothing.');
    }

    @IsTest
    static void stoppedBlockEventAfterFinishReplacesTheReasonlessJobLine() {
        DocGen_Job__c job = makeJob('Failed', 1, 0);
        Account account = [SELECT Id FROM Account LIMIT 1];
        DocGen_Browser_Pdf_Block__c stopped = block(job.Id, 6, new List<Id>{ account.Id }, new List<Id>{ null }, 0);
        insert stopped;
        String header = '1 PDF source(s) could not be saved. Retry to render only the missing sources.';
        String fallback = DocGenBrowserPdfBatch.transactionFailedLine(stopped);
        System.assertEquals('Sources 6–6 (' + account.Id + '): batch transaction failed.', fallback);
        update new DocGen_Job__c(Id = job.Id, Error_Log__c = header + '\n' + fallback);

        DocGenBatchFailureLog.record(
            new List<BatchApexErrorEvent>{ stoppedBlock(stopped.Id, 'Apex heap size too large: 30040639') }
        );

        System.assertEquals(
            header +
                '\nSources 6–6 (' +
                account.Id +
                ')' +
                DocGenBatchFailureLog.BLOCK_MARKER +
                'System.LimitException: Apex heap size too large: 30040639',
            [SELECT Error_Log__c FROM DocGen_Job__c WHERE Id = :job.Id].Error_Log__c,
            'The finished job log now names the record and the real error.'
        );
    }

    @IsTest
    static void stoppedBlockEventBeforeFinishLogsTheBlockOnceAndSkipsCompleteBlocks() {
        DocGen_Job__c job = makeJob('Processing', 3, 1);
        List<Account> accounts = [SELECT Id FROM Account ORDER BY Name];
        ContentVersion saved = makePdf('Saved', 'kept');
        insert saved;
        DocGen_Browser_Pdf_Block__c stopped = block(
            job.Id,
            1,
            new List<Id>{ accounts[0].Id, accounts[1].Id },
            new List<Id>{ saved.Id, null },
            1
        );
        DocGen_Browser_Pdf_Block__c complete = block(
            job.Id,
            3,
            new List<Id>{ accounts[0].Id },
            new List<Id>{ saved.Id },
            1
        );
        insert new List<DocGen_Browser_Pdf_Block__c>{ stopped, complete };

        BatchApexErrorEvent evt = stoppedBlock(stopped.Id, 'Apex heap size too large: 30040639');
        // Redelivery, and an event for a block that has since completed.
        DocGenBatchFailureLog.record(
            new List<BatchApexErrorEvent>{ evt, evt, stoppedBlock(complete.Id, 'Apex CPU time limit exceeded') }
        );

        String blockLog = [SELECT Error_Log__c FROM DocGen_Browser_Pdf_Block__c WHERE Id = :stopped.Id].Error_Log__c;
        System.assertEquals(
            'Sources 1–2 (' +
                accounts[1].Id +
                ')' +
                DocGenBatchFailureLog.BLOCK_MARKER +
                'System.LimitException: Apex heap size too large: 30040639',
            blockLog,
            'Names only the unsaved record, once, with the platform error.'
        );
        System.assertEquals(
            null,
            [SELECT Error_Log__c FROM DocGen_Browser_Pdf_Block__c WHERE Id = :complete.Id].Error_Log__c,
            'A completed block is untouched.'
        );
        System.assertEquals(
            null,
            [SELECT Error_Log__c FROM DocGen_Job__c WHERE Id = :job.Id].Error_Log__c,
            'Before finish() the job log is left for finish() to build from the block.'
        );
    }

    // #759 — like a Print-Ready Packet, a Completed with Errors job merges its saved
    // sources and leaves the failed ones out, numbered 1..saved without gaps.
    @IsTest
    static void completedWithErrorsDownloadsSavedSourcesWithoutTheFailedOnes() {
        DocGen_Job__c job = makeJob('Completed with Errors', 4, 3);
        List<Account> accounts = [SELECT Id FROM Account ORDER BY Name];
        List<ContentVersion> files = new List<ContentVersion>{
            makePdf('One', 'one'),
            makePdf('Three', 'three'),
            makePdf('Four', 'four')
        };
        insert files;
        insert new List<DocGen_Browser_Pdf_Block__c>{
            // Ordinals 1–2: one saved, one failed in the same block.
            block(job.Id, 1, new List<Id>{ accounts[0].Id, accounts[1].Id }, new List<Id>{ files[0].Id, null }, 1),
            block(job.Id, 3, new List<Id>{ accounts[0].Id }, new List<Id>{ files[1].Id }, 1),
            block(job.Id, 4, new List<Id>{ accounts[1].Id }, new List<Id>{ files[2].Id }, 1)
        };

        DocGenBrowserPdf.JobDescription description = DocGenBrowserPdf.describe(job.Id);
        System.assertEquals(true, description.ready, 'The saved PDFs can be downloaded.');
        System.assertEquals(3, description.totalSources, 'Only the saved PDFs are merged.');
        System.assert(DocGenBrowserPdf.downloadUrl(job.Id).contains('jobId=' + job.Id));

        DocGenBrowserPdf.ManifestPage page = DocGenBrowserPdf.getManifestPage(job.Id, REVISION, 0);
        System.assertEquals(3, page.sources.size());
        System.assertEquals(true, page.done);
        System.assertEquals(3, page.nextAfterOrdinal);
        for (Integer i = 0; i < 3; i++) {
            System.assertEquals(i + 1, page.sources[i].ordinal, 'Positions have no gap.');
            System.assertEquals(files[i].Id, page.sources[i].versionId, 'The failed source is skipped.');
        }
        System.assertEquals(
            new List<String>{
                EncodingUtil.base64Encode(Blob.valueOf('%PDF-1.4 three')),
                EncodingUtil.base64Encode(Blob.valueOf('%PDF-1.4 one')),
                EncodingUtil.base64Encode(Blob.valueOf('%PDF-1.4 four'))
            },
            DocGenBrowserPdf.getSources(job.Id, REVISION, new List<Integer>{ 2, 1, 3 }),
            'Positions map to the saved files in order.'
        );
        Boolean rejectedPastSaved = false;
        try {
            DocGenBrowserPdf.getSources(job.Id, REVISION, new List<Integer>{ 4 });
        } catch (DocGenException e) {
            rejectedPastSaved = true;
        }
        System.assert(rejectedPastSaved, 'There is no position for the failed source.');
    }

    @IsTest
    static void partialDownloadRefusesWhenTheFailuresDoNotAddUp() {
        DocGen_Job__c job = makeJob('Completed with Errors', 2, 1);
        List<Account> accounts = [SELECT Id FROM Account ORDER BY Name];
        ContentVersion saved = makePdf('Saved', 'saved');
        insert saved;
        // The job says one failed, but no block is missing a file.
        insert new List<DocGen_Browser_Pdf_Block__c>{
            block(job.Id, 1, new List<Id>{ accounts[0].Id }, new List<Id>{ saved.Id }, 1),
            block(job.Id, 2, new List<Id>{ accounts[1].Id }, new List<Id>{ saved.Id }, 1)
        };
        Boolean refused = false;
        try {
            DocGenBrowserPdf.getManifestPage(job.Id, REVISION, 0);
        } catch (DocGenException e) {
            refused = e.getMessage().contains('unavailable');
        }
        System.assert(refused, 'An inconsistent job never silently drops or repeats a page.');
    }

    @IsTest
    static void downloadReadinessRules() {
        System.assert(DocGenBrowserPdf.isDownloadable('Completed', 3, 3, 0));
        System.assert(!DocGenBrowserPdf.isDownloadable('Completed', 3, 2, 1));
        System.assert(DocGenBrowserPdf.isDownloadable('Completed with Errors', 3, 2, 1));
        System.assert(!DocGenBrowserPdf.isDownloadable('Completed with Errors', 3, 0, 3), 'Nothing saved.');
        System.assert(!DocGenBrowserPdf.isDownloadable('Completed with Errors', 3, 1, 1), 'Counts must add up.');
        System.assert(!DocGenBrowserPdf.isDownloadable('Failed', 3, 0, 3));
        System.assert(!DocGenBrowserPdf.isDownloadable('Processing', 3, 2, 0));
        Integer over = DocGenBrowserPdf.MAX_SKIPPED_SOURCES + 1;
        System.assert(
            !DocGenBrowserPdf.isDownloadable('Completed with Errors', over + 1, 1, over),
            'Too many to skip.'
        );
    }

    @IsTest
    static void caughtSourceFailureNamesTheRecord() {
        DocGen_Job__c job = makeJob('Processing', 1, 0);
        Account gone = new Account(Name = 'Deleted before render');
        insert gone;
        delete gone;
        insert block(job.Id, 1, new List<Id>{ gone.Id }, new List<Id>{ null }, 0);

        Test.startTest();
        Id batchId = Database.executeBatch(new DocGenBrowserPdfBatch(job.Id), 1);
        update new DocGen_Job__c(Id = job.Id, Browser_Batch_Id__c = String.valueOf(batchId));
        Test.stopTest();

        String log = [SELECT Error_Log__c FROM DocGen_Job__c WHERE Id = :job.Id].Error_Log__c;
        System.assert(
            log.contains('Source 1 (' + gone.Id + '): record access is unavailable.'),
            'A caught failure names the record, not only its position: ' + log
        );
    }
}
