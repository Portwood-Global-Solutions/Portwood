/**
 * #777 — combine several PDFs attached to a record into one signing document in Prepare PDF.
 * The browser merges the files (pdf-lib, scripts/qa/combine-record-pdfs-check.mjs); these tests
 * cover the server: only readable PDFs attached to the record, 2 to 10 files, contiguous page
 * ranges, the audit list of source files, and the certificate lines built from it.
 */
@IsTest
private class DocGenCombinedRecordPdfTest {
    private static final Blob PDF_BYTES = Blob.valueOf('%PDF-1.4\ncombined fixture\n%%EOF');
    private static final String PDF = EncodingUtil.base64Encode(PDF_BYTES);

    private static Account account() {
        Account row = new Account(Name = 'Combined PDF Test');
        insert row;
        return row;
    }

    private static ContentVersion recordPdf(Id recordId, String title) {
        ContentVersion file = new ContentVersion(
            Title = title,
            PathOnClient = title + '.pdf',
            VersionData = PDF_BYTES,
            FirstPublishLocationId = recordId
        );
        insert file;
        return file;
    }

    private static String sources(List<ContentVersion> files, List<Integer> pageCounts) {
        List<Object> rows = new List<Object>();
        Integer next = 1;
        for (Integer i = 0; i < files.size(); i++) {
            rows.add(
                new Map<String, Object>{
                    'id' => files[i].Id,
                    'pageStart' => next,
                    'pageEnd' => next +
                    pageCounts[i] -
                    1
                }
            );
            next += pageCounts[i];
        }
        return JSON.serialize(rows);
    }

    private static String preparation(Map<String, Object> draft, Integer pageCount) {
        List<Object> pages = new List<Object>();
        for (Integer i = 0; i < pageCount; i++) {
            pages.add(new Map<String, Object>{ 'x' => 0, 'y' => 0, 'width' => 612, 'height' => 792, 'rotation' => 0 });
        }
        return JSON.serialize(
            new Map<String, Object>{
                'documentId' => draft.get('documentId'),
                'title' => 'Combined Agreement',
                'expirationDays' => 30,
                'delivery' => 'preview',
                'requireVerification' => false,
                'prefill' => true,
                'recipients' => new List<Object>{
                    new Map<String, Object>{ 'key' => 'one', 'name' => 'Only Signer', 'email' => 'one@example.invalid' }
                },
                'pages' => pages,
                'fields' => new List<Object>{
                    new Map<String, Object>{
                        'id' => 'sig',
                        'recipientKey' => 'one',
                        'type' => 'Full',
                        'page' => pageCount,
                        'x' => 50,
                        'y' => 50,
                        'width' => 160,
                        'height' => 40
                    }
                }
            }
        );
    }

    private static String failure(String recordIdText, String sourcesJson, String base64) {
        try {
            DocGenSignaturePreparationController.combinePdfs((Id) recordIdText, sourcesJson, 'Combined', base64);
        } catch (DocGenSignaturePreparationController.PreparationException ex) {
            return ex.getMessage();
        }
        return null;
    }

    @IsTest
    static void contextListsEveryRecordPdfForCombining() {
        Account record = account();
        recordPdf(record.Id, 'Master Agreement');
        recordPdf(record.Id, 'Schedule A');
        Map<String, Object> context = DocGenSignaturePreparationController.getContext(record.Id);
        System.assertEquals(2, ((List<ContentVersion>) context.get('files')).size());
    }

    @IsTest
    static void getRecordPdfReadsAttachedFileWithoutSavingAnything() {
        Account record = account();
        ContentVersion file = recordPdf(record.Id, 'Master Agreement');
        Integer versionsBefore = [SELECT COUNT() FROM ContentVersion];
        Map<String, Object> result = DocGenSignaturePreparationController.getRecordPdf(record.Id, file.Id);
        System.assertEquals(PDF, result.get('base64'));
        System.assertEquals('Master Agreement', result.get('title'));
        System.assertEquals(file.Id, result.get('id'));
        System.assertEquals(versionsBefore, [SELECT COUNT() FROM ContentVersion], 'Reading must not copy the file');
        System.assertEquals(0, [SELECT COUNT() FROM DocGen_Signature_Request__c], 'Reading must not create a draft');
    }

    @IsTest
    static void getRecordPdfRefusesFilesFromAnotherRecord() {
        Account record = account();
        Account other = account();
        ContentVersion elsewhere = recordPdf(other.Id, 'Other Record File');
        Boolean rejected = false;
        try {
            DocGenSignaturePreparationController.getRecordPdf(record.Id, elsewhere.Id);
        } catch (DocGenSignaturePreparationController.PreparationException ex) {
            rejected = ex.getMessage().contains('attached to this record');
        }
        System.assert(rejected, 'Only PDFs attached to the open record can be combined');
    }

    @IsTest
    static void combineCreatesDraftWithOrderedSourceManifest() {
        Account record = account();
        ContentVersion first = recordPdf(record.Id, 'Master Agreement');
        ContentVersion second = recordPdf(record.Id, 'Schedule A');
        ContentVersion third = recordPdf(record.Id, 'Price List');
        Map<String, Object> draft = DocGenSignaturePreparationController.combinePdfs(
            record.Id,
            sources(new List<ContentVersion>{ second, first, third }, new List<Integer>{ 2, 1, 3 }),
            'Schedule A and 2 others.pdf',
            PDF
        );
        Id requestId = (Id) draft.get('draftId');
        DocGen_Signature_Request__c row = [
            SELECT
                Status__c,
                Document_Title_Format__c,
                Original_Document_CV_Id__c,
                Snapshot_Hash__c,
                Related_Record_Id__c,
                Source_Files_Manifest__c
            FROM DocGen_Signature_Request__c
            WHERE Id = :requestId
        ];
        System.assertEquals('Draft', row.Status__c);
        System.assertEquals('Schedule A and 2 others', row.Document_Title_Format__c);
        System.assertEquals(String.valueOf(record.Id), row.Related_Record_Id__c);
        System.assertEquals(draft.get('documentId'), (Id) row.Original_Document_CV_Id__c);
        System.assertEquals(
            EncodingUtil.convertToHex(Crypto.generateDigest('SHA-256', PDF_BYTES)),
            row.Snapshot_Hash__c,
            'The combined original is fingerprinted like any prepared PDF'
        );
        List<Object> manifest = (List<Object>) JSON.deserializeUntyped(row.Source_Files_Manifest__c);
        System.assertEquals(3, manifest.size());
        Map<String, Object> entry = (Map<String, Object>) manifest[0];
        ContentVersion secondRow = [
            SELECT ContentDocumentId, VersionNumber, ContentSize, Checksum
            FROM ContentVersion
            WHERE Id = :second.Id
        ];
        System.assertEquals(1, entry.get('order'));
        System.assertEquals(String.valueOf(second.Id), entry.get('contentVersionId'));
        System.assertEquals(String.valueOf(secondRow.ContentDocumentId), entry.get('contentDocumentId'));
        System.assertEquals('Schedule A', entry.get('title'));
        System.assertEquals(secondRow.VersionNumber, entry.get('versionNumber'));
        System.assertEquals(secondRow.ContentSize, entry.get('size'));
        System.assertEquals(secondRow.Checksum, entry.get('checksum'), 'Salesforce checksum pins the exact file');
        System.assertEquals(1, entry.get('pageStart'));
        System.assertEquals(2, entry.get('pageEnd'));
        Map<String, Object> last = (Map<String, Object>) manifest[2];
        System.assertEquals('Price List', last.get('title'));
        System.assertEquals(4, last.get('pageStart'));
        System.assertEquals(6, last.get('pageEnd'));
        System.assertEquals(3, ((List<Object>) draft.get('sources')).size(), 'The editor shows the source list');
        System.assertEquals(
            3,
            [SELECT COUNT() FROM ContentDocumentLink WHERE LinkedEntityId = :record.Id],
            'The combined original stays private: no new file on the record'
        );
        Map<String, Object> loaded = DocGenSignaturePreparationController.loadDraft(record.Id, requestId);
        System.assertEquals(3, ((List<Object>) loaded.get('sources')).size(), 'Reopened drafts keep the list');
    }

    @IsTest
    static void singleFileDraftsHaveNoManifest() {
        Account record = account();
        ContentVersion file = recordPdf(record.Id, 'Only File');
        Map<String, Object> draft = DocGenSignaturePreparationController.selectPdf(record.Id, file.Id);
        Id requestId = (Id) draft.get('draftId');
        System.assertEquals(
            null,
            [SELECT Source_Files_Manifest__c FROM DocGen_Signature_Request__c WHERE Id = :requestId]
            .Source_Files_Manifest__c
        );
        System.assert(!draft.containsKey('sources'));
        System.assert(!DocGenSignaturePreparationController.loadDraft(record.Id, requestId).containsKey('sources'));
        Map<String, Object> uploaded = DocGenSignaturePreparationController.uploadPdf(record.Id, 'Upload.pdf', PDF);
        System.assert(!uploaded.containsKey('sources'), 'Uploads keep their single-file behavior');
    }

    @IsTest
    static void combineRefusesBadSourceLists() {
        Account record = account();
        Account other = account();
        ContentVersion a = recordPdf(record.Id, 'A');
        ContentVersion b = recordPdf(record.Id, 'B');
        ContentVersion foreign = recordPdf(other.Id, 'Foreign');
        String recordId = record.Id;
        List<Integer> twoPages = new List<Integer>{ 1, 1 };

        System.assert(
            failure(recordId, sources(new List<ContentVersion>{ a }, new List<Integer>{ 1 }), PDF)
                .contains('between 2 and 10'),
            'One file is not a combination'
        );
        System.assert(
            failure(recordId, sources(new List<ContentVersion>{ a, a }, twoPages), PDF).contains('only once'),
            'The same file cannot appear twice'
        );
        System.assert(
            failure(recordId, sources(new List<ContentVersion>{ a, foreign }, twoPages), PDF)
                .contains('attached to this record'),
            'Files from another record are refused'
        );
        System.assert(failure(recordId, 'not json', PDF).contains('could not be read'));
        System.assert(failure(recordId, '{"id":"x"}', PDF).contains('could not be read'));
        String gap = JSON.serialize(
            new List<Object>{
                new Map<String, Object>{ 'id' => a.Id, 'pageStart' => 1, 'pageEnd' => 2 },
                new Map<String, Object>{ 'id' => b.Id, 'pageStart' => 4, 'pageEnd' => 5 }
            }
        );
        System.assert(failure(recordId, gap, PDF).contains('50 pages'), 'Page ranges must be contiguous');
        System.assert(
            failure(recordId, sources(new List<ContentVersion>{ a, b }, new List<Integer>{ 30, 21 }), PDF)
                .contains('50 pages'),
            'At most 50 combined pages'
        );
        System.assert(
            failure(recordId, sources(new List<ContentVersion>{ a, b }, twoPages), 'bm90IGEgcGRm')
                .contains('valid PDF'),
            'The combined upload must be a PDF'
        );
        System.assertEquals(0, [SELECT COUNT() FROM DocGen_Signature_Request__c], 'Refusals create nothing');
    }

    @IsTest
    static void combineRefusesMoreThanTenFiles() {
        Account record = account();
        List<ContentVersion> files = new List<ContentVersion>();
        List<Integer> pages = new List<Integer>();
        for (Integer i = 0; i < 11; i++) {
            files.add(
                new ContentVersion(
                    Title = 'File ' + i,
                    PathOnClient = 'file' + i + '.pdf',
                    VersionData = PDF_BYTES,
                    FirstPublishLocationId = record.Id
                )
            );
            pages.add(1);
        }
        insert files;
        System.assert(failure(record.Id, sources(files, pages), PDF).contains('between 2 and 10'));
    }

    @IsTest
    static void combineRefusesNonPdfRecordFiles() {
        Account record = account();
        ContentVersion realPdf = recordPdf(record.Id, 'Real PDF');
        ContentVersion text = new ContentVersion(
            Title = 'Notes',
            PathOnClient = 'notes.txt',
            VersionData = Blob.valueOf('notes'),
            FirstPublishLocationId = record.Id
        );
        insert text;
        System.assert(
            failure(record.Id, sources(new List<ContentVersion>{ realPdf, text }, new List<Integer>{ 1, 1 }), PDF)
                .contains('attached to this record')
        );
    }

    @IsTest
    static void combinedRequestSendsAndCertificateListsSources() {
        Account record = account();
        ContentVersion first = recordPdf(record.Id, 'Master Agreement');
        ContentVersion second = recordPdf(record.Id, 'Schedule A');
        Map<String, Object> draft = DocGenSignaturePreparationController.combinePdfs(
            record.Id,
            sources(new List<ContentVersion>{ first, second }, new List<Integer>{ 2, 1 }),
            'Master Agreement and 1 other',
            PDF
        );
        Id requestId = (Id) draft.get('draftId');
        DocGenSignaturePreparationController.sendDraft(record.Id, requestId, 0, preparation(draft, 3));
        DocGen_Signer__c signer = [
            SELECT Secure_Token__c
            FROM DocGen_Signer__c
            WHERE Signature_Request__c = :requestId
            LIMIT 1
        ];
        List<Map<String, Object>> fields = DocGenSignatureController.getSignerPlacements(signer.Secure_Token__c);
        System.assertEquals(1, fields.size());
        System.assertEquals('3', String.valueOf(fields[0].get('pdfPage')), 'Fields keep their combined page');
        Map<String, Object> certificate = DocGenSignatureController.getSignatureCertificate(signer.Secure_Token__c);
        List<String> lines = (List<String>) certificate.get('sourceFiles');
        System.assertEquals(2, lines.size());
        System.assertEquals('1. Master Agreement (v1, pages 1-2)', lines[0]);
        System.assertEquals('2. Schedule A (v1, page 3)', lines[1]);
        System.assertEquals('Combined Agreement', certificate.get('documentTitle'));
    }

    @IsTest
    static void singleDocumentCertificateHasNoSourceLines() {
        Account record = account();
        Map<String, Object> draft = DocGenSignaturePreparationController.uploadPdf(record.Id, 'Agreement.pdf', PDF);
        Id requestId = (Id) draft.get('draftId');
        DocGenSignaturePreparationController.sendDraft(record.Id, requestId, 0, preparation(draft, 1));
        DocGen_Signer__c signer = [
            SELECT Secure_Token__c
            FROM DocGen_Signer__c
            WHERE Signature_Request__c = :requestId
        ];
        Map<String, Object> certificate = DocGenSignatureController.getSignatureCertificate(signer.Secure_Token__c);
        System.assertEquals(0, ((List<String>) certificate.get('sourceFiles')).size());
    }

    @IsTest
    static void certificateSourceLinesTolerateOddData() {
        System.assertEquals(0, DocGenSignatureController.certificateSourceFiles(null).size());
        System.assertEquals(0, DocGenSignatureController.certificateSourceFiles('not json').size());
        System.assertEquals(0, DocGenSignatureController.certificateSourceFiles('{"title":"x"}').size());
        List<String> lines = DocGenSignatureController.certificateSourceFiles(
            '[{"title":"Plain"},{"pageStart":2,"pageEnd":2}]'
        );
        System.assertEquals('1. Plain', lines[0]);
        System.assertEquals('2. Document (page 2)', lines[1]);
    }
}
