// CxSAST: Test class — SOQL/DML findings are test data operations, not production code paths
/**
 * #819 — changing a template's Type with Save as New Version and no new file must
 * not carry a body that doesn't fit the new Type (an .html file on a Word, Excel,
 * PowerPoint or PDF version), and generation must name the missing file instead
 * of failing with "Could not load Zip".
 */
@IsTest
private class DocGenTemplateTypeChangeTest {
    private static final String HTML_BODY = '<html><body><p>Hello {Name}</p></body></html>';

    private static DocGen_Template__c createTemplate(String type) {
        DocGen_Template__c t = new DocGen_Template__c(
            Name = 'Issue819 ' + type,
            Type__c = type,
            Output_Format__c = 'PDF',
            Base_Object_API__c = 'Account',
            Query_Config__c = 'Name'
        );
        insert t;
        return t;
    }

    private static ContentVersion attachFile(Id templateId, String fileName, Blob data) {
        ContentVersion cv = new ContentVersion(
            Title = fileName.substringBeforeLast('.'),
            PathOnClient = fileName,
            VersionData = data,
            FirstPublishLocationId = templateId
        );
        insert cv;
        return cv;
    }

    private static void addActiveVersion(DocGen_Template__c t, Id contentVersionId) {
        insert new DocGen_Template_Version__c(
            Template__c = t.Id,
            Type__c = t.Type__c,
            Is_Active__c = true,
            Content_Version_Id__c = contentVersionId,
            Query_Config__c = 'Name'
        );
    }

    private static Map<String, Object> saveAs(DocGen_Template__c t, String newType, String contentVersionId) {
        Map<String, Object> fields = new Map<String, Object>{
            'Id' => t.Id,
            'Name' => t.Name,
            'Type__c' => newType,
            'Output_Format__c' => newType == 'Excel' || newType == 'PowerPoint' ? 'Native' : 'PDF',
            'Base_Object_API__c' => 'Account',
            'Query_Config__c' => 'Name'
        };
        return DocGenController.saveTemplate(fields, true, contentVersionId);
    }

    private static DocGen_Template_Version__c activeVersion(Id templateId) {
        return [
            SELECT Type__c, Content_Version_Id__c
            FROM DocGen_Template_Version__c
            WHERE Template__c = :templateId AND Is_Active__c = TRUE
            LIMIT 1
        ];
    }

    private static Blob zipBytes() {
        // A ZIP local-file header signature followed by filler.
        return EncodingUtil.base64Decode('UEsDBBQAAAAIAAAAAAAAAAAAAAAAAAAAAAAAAAAA');
    }

    @IsTest
    static void htmlToOfficeOrPdfWithoutFileLeavesNoBody() {
        Map<String, Id> templateByType = new Map<String, Id>();
        for (String target : new List<String>{ 'Word', 'Excel', 'PowerPoint', 'PDF' }) {
            DocGen_Template__c t = createTemplate('HTML');
            ContentVersion html = attachFile(t.Id, 'template.html', Blob.valueOf(HTML_BODY));
            addActiveVersion(t, html.Id);
            templateByType.put(target, t.Id);
        }

        Test.startTest();
        Integer queuedBefore = Limits.getQueueableJobs();
        Map<String, Map<String, Object>> results = new Map<String, Map<String, Object>>();
        for (String target : templateByType.keySet()) {
            DocGen_Template__c t = [
                SELECT Id, Name, Type__c
                FROM DocGen_Template__c
                WHERE Id = :templateByType.get(target)
            ];
            results.put(target, saveAs(t, target, null));
        }
        Integer queued = Limits.getQueueableJobs() - queuedBefore;
        Test.stopTest();

        for (String target : templateByType.keySet()) {
            DocGen_Template_Version__c v = activeVersion(templateByType.get(target));
            System.assertEquals(target, v.Type__c, 'The new version takes the new Type: ' + target);
            System.assertEquals(
                null,
                v.Content_Version_Id__c,
                'An .html file must not become the body of a ' + target + ' version'
            );
            System.assertEquals(
                true,
                results.get(target).get('bodyDropped'),
                'The save must tell the admin UI the body was dropped: ' + target
            );
        }
        System.assertEquals(0, queued, 'No image extraction is queued for a version without a body');
    }

    @IsTest
    static void wordToWordWithoutFileStillReusesTheDocx() {
        DocGen_Template__c t = createTemplate('Word');
        ContentVersion docx = attachFile(t.Id, 'letter.docx', zipBytes());
        addActiveVersion(t, docx.Id);

        Test.startTest();
        Map<String, Object> result = saveAs(t, 'Word', null);
        Test.stopTest();

        System.assertEquals(docx.Id, activeVersion(t.Id).Content_Version_Id__c, 'A metadata-only save keeps the .docx');
        System.assertNotEquals(true, result.get('bodyDropped'), 'Nothing is dropped when the file fits');
    }

    @IsTest
    static void wordToExcelWithoutFileDropsTheDocx() {
        DocGen_Template__c t = createTemplate('Word');
        ContentVersion docx = attachFile(t.Id, 'letter.docx', zipBytes());
        addActiveVersion(t, docx.Id);

        Test.startTest();
        Map<String, Object> result = saveAs(t, 'Excel', null);
        Test.stopTest();

        System.assertEquals(null, activeVersion(t.Id).Content_Version_Id__c, 'A .docx is not an Excel body');
        System.assertEquals(true, result.get('bodyDropped'), 'The save reports the dropped body');
    }

    @IsTest
    static void uploadedFileForTheNewTypeIsUsed() {
        DocGen_Template__c t = createTemplate('HTML');
        ContentVersion html = attachFile(t.Id, 'template.html', Blob.valueOf(HTML_BODY));
        addActiveVersion(t, html.Id);
        ContentVersion docx = attachFile(t.Id, 'letter.docx', zipBytes());

        Test.startTest();
        Map<String, Object> result = saveAs(t, 'Word', docx.Id);
        Test.stopTest();

        System.assertEquals(docx.Id, activeVersion(t.Id).Content_Version_Id__c, 'The uploaded .docx becomes the body');
        System.assertNotEquals(true, result.get('bodyDropped'), 'An uploaded file is never dropped');
    }

    @IsTest
    static void attachedFileFallbackIsCheckedToo() {
        // Legacy data: the active version has no body, so the save falls back to
        // the newest attached file — here the .html.
        DocGen_Template__c t = createTemplate('HTML');
        attachFile(t.Id, 'template.html', Blob.valueOf(HTML_BODY));
        addActiveVersion(t, null);

        Test.startTest();
        Map<String, Object> result = saveAs(t, 'Word', null);
        Test.stopTest();

        System.assertEquals(null, activeVersion(t.Id).Content_Version_Id__c, 'The attached .html is not adopted');
        System.assertEquals(true, result.get('bodyDropped'), 'The save reports the dropped body');
    }

    @IsTest
    static void generationNamesTheMissingFileInsteadOfZipError() {
        DocGen_Template__c t = createTemplate('HTML');
        ContentVersion html = attachFile(t.Id, 'template.html', Blob.valueOf(HTML_BODY));
        addActiveVersion(t, html.Id);
        saveAs(t, 'Word', null);

        String message;
        Test.startTest();
        try {
            DocGenTemplateManager.getTemplateFileContent(t.Id);
        } catch (DocGenException e) {
            message = e.getMessage();
        }
        Test.stopTest();

        System.assertNotEquals(null, message, 'Reading the missing Word body must fail');
        System.assert(message.contains('This Word template has no Word file'), 'Readable message, got: ' + message);
    }

    @IsTest
    static void generationStillFallsBackToAFittingAttachedFile() {
        DocGen_Template__c t = createTemplate('Word');
        ContentVersion docx = attachFile(t.Id, 'letter.docx', zipBytes());
        addActiveVersion(t, null);

        Test.startTest();
        String body = DocGenTemplateManager.getTemplateFileContent(t.Id);
        Test.stopTest();

        System.assertEquals(EncodingUtil.base64Encode(docx.VersionData), body, 'A fitting attached file is still used');
    }

    @IsTest
    static void isBodyFileForTypeDecidesByExtensionThenSignature() {
        Blob pdf = Blob.valueOf('%PDF-1.7\n%test');
        Blob html = Blob.valueOf(HTML_BODY);

        System.assert(DocGenController.isBodyFileForType('Word', 'docx', null), '.docx fits Word');
        System.assert(DocGenController.isBodyFileForType('Word', '.DOCX', null), 'Case and dot are ignored');
        System.assert(DocGenController.isBodyFileForType('Excel', 'xlsm', null), '.xlsm fits Excel');
        System.assert(DocGenController.isBodyFileForType('PPTX', 'pptx', null), 'Legacy PPTX means PowerPoint');
        System.assert(DocGenController.isBodyFileForType('PDF', 'pdf', null), '.pdf fits PDF');

        System.assert(!DocGenController.isBodyFileForType('Word', 'html', html), '.html never fits Word');
        System.assert(!DocGenController.isBodyFileForType('Excel', 'docx', zipBytes()), '.docx does not fit Excel');
        System.assert(!DocGenController.isBodyFileForType('PDF', 'docx', zipBytes()), '.docx does not fit PDF');

        System.assert(DocGenController.isBodyFileForType('Word', '', zipBytes()), 'No extension: ZIP bytes fit Word');
        System.assert(DocGenController.isBodyFileForType('PDF', null, pdf), 'No extension: %PDF- bytes fit PDF');
        System.assert(!DocGenController.isBodyFileForType('Word', '', html), 'No extension: HTML bytes do not fit');
        System.assert(!DocGenController.isBodyFileForType('PDF', 'bin', zipBytes()), 'ZIP bytes are not a PDF');
        System.assert(!DocGenController.isBodyFileForType('Word', null, null), 'Nothing to decide on');

        System.assert(DocGenController.isBodyFileForType('HTML', 'docx', null), 'HTML bodies are checked elsewhere');
        System.assert(DocGenController.isBodyFileForType('Canvas', 'pdf', null), 'Canvas bodies are checked elsewhere');
    }
}
