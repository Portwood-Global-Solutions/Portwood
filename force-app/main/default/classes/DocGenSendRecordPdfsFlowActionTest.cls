/**
 * #778 — "Portwood: Send Record PDFs for Signature" and the first-open build of its document.
 * The browser half (reading pages and combining files with pdf-lib) is covered by
 * scripts/qa/flow-record-pdfs-check.mjs; these tests cover the server: the Flow inputs, the
 * pending request, who may build the document, field positions, and the hand-over to the
 * ordinary prepared-PDF signing path.
 */
@IsTest
private class DocGenSendRecordPdfsFlowActionTest {
    private static final Blob PDF_BYTES = Blob.valueOf('%PDF-1.4\nflow fixture\n%%EOF');
    private static final String COMBINED = EncodingUtil.base64Encode(Blob.valueOf('%PDF-1.7\ncombined\n%%EOF'));

    @TestSetup
    static void site() {
        insert new DocGen_Settings__c(
            SetupOwnerId = UserInfo.getOrganizationId(),
            Experience_Site_Url__c = 'https://portwood-test.my.salesforce-sites.com'
        );
    }

    private static Account account(String name) {
        Account row = new Account(Name = name);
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
        return [SELECT Id, ContentDocumentId, Title FROM ContentVersion WHERE Id = :file.Id];
    }

    private static DocGenSigner signer(String name, String email) {
        DocGenSigner s = new DocGenSigner();
        s.name = name;
        s.email = email;
        return s;
    }

    private static DocGenSignatureField field(Integer signerNumber, String type, Integer fileNumber, Integer page) {
        DocGenSignatureField f = new DocGenSignatureField();
        f.signerNumber = signerNumber;
        f.fieldType = type;
        f.fileNumber = fileNumber;
        f.page = page;
        f.x = 100;
        f.y = 200;
        return f;
    }

    private static DocGenSendRecordPdfsFlowAction.Request request(Id recordId, List<String> fileIds, Integer signers) {
        DocGenSendRecordPdfsFlowAction.Request req = new DocGenSendRecordPdfsFlowAction.Request();
        req.relatedRecordId = recordId;
        req.fileIds = fileIds;
        req.signerRecords = new List<DocGenSigner>();
        for (Integer i = 1; i <= signers; i++)
            req.signerRecords.add(signer('Signer ' + i, 'signer' + i + '@example.invalid'));
        req.sendEmails = false;
        req.requireEmailVerification = false;
        return req;
    }

    private static DocGenSendRecordPdfsFlowAction.Result send(DocGenSendRecordPdfsFlowAction.Request req) {
        return DocGenSendRecordPdfsFlowAction.send(new List<DocGenSendRecordPdfsFlowAction.Request>{ req })[0];
    }

    private static String token(Id requestId, Integer sortOrder) {
        return [
            SELECT Secure_Token__c
            FROM DocGen_Signer__c
            WHERE Signature_Request__c = :requestId
            ORDER BY Sort_Order__c
        ][sortOrder]
        .Secure_Token__c;
    }

    private static String layout(List<Integer> pageCounts, Decimal left, Decimal bottom) {
        List<Object> pages = new List<Object>();
        List<Object> files = new List<Object>();
        Integer next = 1;
        for (Integer count : pageCounts) {
            files.add(new Map<String, Object>{ 'pageStart' => next, 'pageEnd' => next + count - 1 });
            for (Integer i = 0; i < count; i++)
                pages.add(
                    new Map<String, Object>{
                        'x' => left,
                        'y' => bottom,
                        'width' => 612,
                        'height' => 792,
                        'rotation' => 0
                    }
                );
            next += count;
        }
        return JSON.serialize(new Map<String, Object>{ 'pages' => pages, 'files' => files });
    }

    private static DocGen_Signature_Request__c requestRow(Id requestId) {
        return [
            SELECT
                Status__c,
                Signing_Order__c,
                Original_Document_CV_Id__c,
                Original_Content_Document_Id__c,
                Source_Document_Id__c,
                Snapshot_Hash__c,
                Source_Files_Manifest__c,
                Document_Title_Format__c,
                Template__c
            FROM DocGen_Signature_Request__c
            WHERE Id = :requestId
        ];
    }

    @IsTest
    static void oneFileCreatesAPendingRequestWithADefaultSignature() {
        Account record = account('Flow PDF');
        ContentVersion file = recordPdf(record.Id, 'Master Agreement');
        Test.startTest();
        DocGenSendRecordPdfsFlowAction.Result result = send(request(record.Id, new List<String>{ file.Id }, 1));
        Test.stopTest();
        System.assert(result.success, result.errorMessage);
        System.assertEquals(1, result.signerUrls.size());
        System.assert(result.signerUrls[0].contains('portwood-test.my.salesforce-sites.com'), result.signerUrls[0]);
        System.assertEquals(null, result.emailStatus, 'No email was asked for');
        DocGen_Signature_Request__c row = requestRow(result.signatureRequestId);
        System.assertEquals('Sent', row.Status__c);
        System.assertEquals('Sequential', row.Signing_Order__c);
        System.assertEquals(null, row.Original_Document_CV_Id__c, 'The document is built on first open');
        System.assertEquals('Master Agreement', row.Document_Title_Format__c);
        List<Object> manifest = (List<Object>) JSON.deserializeUntyped(row.Source_Files_Manifest__c);
        System.assertEquals(1, manifest.size());
        System.assertEquals(file.Id, ((Map<String, Object>) manifest[0]).get('contentVersionId'));
        DocGen_Signature_Placement__c placement = [
            SELECT Placement_Type__c, PDF_Page__c, PDF_X__c, Document_Index__c, Status__c
            FROM DocGen_Signature_Placement__c
            WHERE Signature_Request__c = :result.signatureRequestId
        ];
        System.assertEquals('Full', placement.Placement_Type__c);
        System.assertEquals(null, placement.PDF_Page__c, 'Blank page means the last page');
        System.assertEquals(null, placement.PDF_X__c, 'Blank position means the default spot');
        System.assertEquals(0, placement.Document_Index__c);

        DocGenSignatureController.SignatureInitResponse init = DocGenSignatureController.validateToken(
            token(result.signatureRequestId, 0)
        );
        System.assert(init.isValid, init.errorMessage);
        System.assertEquals(true, init.needsAssembly);
        System.assertEquals('Master Agreement', init.documentTitle);
    }

    @IsTest
    static void oneFileIsCopiedOnTheServerAndBecomesAPreparedPdf() {
        Account record = account('Flow PDF');
        ContentVersion file = recordPdf(record.Id, 'Master Agreement');
        DocGenSendRecordPdfsFlowAction.Result result = send(
            request(record.Id, new List<String>{ file.ContentDocumentId }, 1)
        );
        System.assert(result.success, result.errorMessage);
        String signerToken = token(result.signatureRequestId, 0);
        Test.startTest();
        Map<String, Object> plan = DocGenSignatureController.getFlowAssemblyPlan(signerToken);
        Map<String, Object> source = DocGenSignatureController.getFlowAssemblySource(signerToken, 0);
        Map<String, Object> refused = DocGenSignatureController.saveFlowAssembly(
            signerToken,
            COMBINED,
            layout(new List<Integer>{ 2 }, 0, 0)
        );
        Map<String, Object> saved = DocGenSignatureController.saveFlowAssembly(
            signerToken,
            '',
            layout(new List<Integer>{ 2 }, 0, 0)
        );
        Test.stopTest();
        System.assertEquals(false, plan.get('ready'));
        System.assertEquals(1, plan.get('fileCount'));
        System.assertEquals(EncodingUtil.base64Encode(PDF_BYTES), source.get('base64'));
        System.assert(String.valueOf(refused.get('error')).contains('could not be prepared'), refused);
        System.assertEquals(true, saved.get('ready'), saved);

        DocGen_Signature_Request__c row = requestRow(result.signatureRequestId);
        ContentVersion original = [
            SELECT VersionData, Title
            FROM ContentVersion
            WHERE Id = :row.Original_Document_CV_Id__c
        ];
        System.assertEquals(EncodingUtil.base64Encode(PDF_BYTES), EncodingUtil.base64Encode(original.VersionData));
        System.assertEquals('Master Agreement - Original', original.Title);
        System.assertEquals(row.Original_Document_CV_Id__c, row.Source_Document_Id__c);
        System.assertEquals(
            EncodingUtil.convertToHex(Crypto.generateDigest('SHA-256', PDF_BYTES)),
            row.Snapshot_Hash__c
        );
        Map<String, Object> entry = (Map<String, Object>) ((List<Object>) JSON.deserializeUntyped(
            row.Source_Files_Manifest__c
        ))[0];
        System.assertEquals(1, entry.get('pageStart'));
        System.assertEquals(2, entry.get('pageEnd'));
        DocGen_Signature_Placement__c placement = [
            SELECT PDF_Page__c, PDF_X__c, PDF_Y__c, PDF_Width__c, PDF_Height__c, PDF_Rotation__c
            FROM DocGen_Signature_Placement__c
            WHERE Signature_Request__c = :result.signatureRequestId
        ];
        System.assertEquals(2, placement.PDF_Page__c, 'Default goes on the last page');
        System.assertEquals(36, placement.PDF_X__c);
        System.assertEquals(36, placement.PDF_Y__c);
        System.assertEquals(180, placement.PDF_Width__c);
        System.assertEquals(44, placement.PDF_Height__c);
        System.assertEquals(0, placement.PDF_Rotation__c);

        DocGenSignatureController.SignatureInitResponse init = DocGenSignatureController.validateToken(signerToken);
        System.assert(init.isValid, init.errorMessage);
        System.assertEquals(null, init.needsAssembly, 'Now an ordinary prepared PDF');
        System.assertEquals(
            0,
            DocGenSignatureController.certificateSourceFiles(row.Source_Files_Manifest__c).size(),
            'One file is not "combined"'
        );
    }

    @IsTest
    static void severalFilesAreCombinedAndFieldsLandOnTheRightPages() {
        Account record = account('Flow PDF');
        ContentVersion first = recordPdf(record.Id, 'Master Agreement');
        ContentVersion second = recordPdf(record.Id, 'Schedule A');
        DocGenSendRecordPdfsFlowAction.Request req = request(record.Id, new List<String>{ first.Id, second.Id }, 2);
        req.fieldRecords = new List<DocGenSignatureField>{
            field(2, 'Initials', 2, 1),
            field(1, 'Signature', 1, null),
            field(1, 'Date Picker', null, 1)
        };
        DocGenSendRecordPdfsFlowAction.Result result = send(req);
        System.assert(result.success, result.errorMessage);
        System.assertEquals(
            'Master Agreement and 1 other',
            requestRow(result.signatureRequestId).Document_Title_Format__c
        );
        String signerToken = token(result.signatureRequestId, 0);
        Integer versionsBefore = [SELECT COUNT() FROM ContentVersion];
        Test.startTest();
        Map<String, Object> saved = DocGenSignatureController.saveFlowAssembly(
            signerToken,
            COMBINED,
            layout(new List<Integer>{ 2, 1 }, 10, 20)
        );
        Map<String, Object> again = DocGenSignatureController.saveFlowAssembly(
            signerToken,
            COMBINED,
            layout(new List<Integer>{ 2, 1 }, 10, 20)
        );
        Test.stopTest();
        System.assertEquals(true, saved.get('ready'), saved);
        System.assertEquals(true, again.get('ready'), again);
        System.assertEquals(versionsBefore + 1, [SELECT COUNT() FROM ContentVersion], 'Saved once');

        DocGen_Signature_Request__c row = requestRow(result.signatureRequestId);
        System.assertEquals(
            'combined',
            [SELECT VersionData FROM ContentVersion WHERE Id = :row.Original_Document_CV_Id__c]
                .VersionData.toString()
                .substringAfter('\n')
                .substringBefore('\n')
        );
        List<String> lines = DocGenSignatureController.certificateSourceFiles(row.Source_Files_Manifest__c);
        System.assertEquals('1. Master Agreement (v1, pages 1-2)', lines[0]);
        System.assertEquals('2. Schedule A (v1, page 3)', lines[1]);

        Map<Decimal, DocGen_Signature_Placement__c> bySequence = new Map<Decimal, DocGen_Signature_Placement__c>();
        for (DocGen_Signature_Placement__c p : [
            SELECT
                Sequence_Order__c,
                Placement_Type__c,
                Signer__r.Sort_Order__c,
                PDF_Page__c,
                PDF_X__c,
                PDF_Y__c,
                PDF_Width__c,
                Document_Index__c
            FROM DocGen_Signature_Placement__c
            WHERE Signature_Request__c = :result.signatureRequestId
        ])
            bySequence.put(p.Sequence_Order__c, p);
        System.assertEquals(4, bySequence.size(), 'Three from Flow, one default for signer 2');
        System.assertEquals('Initials', bySequence.get(1).Placement_Type__c);
        System.assertEquals(3, bySequence.get(1).PDF_Page__c, 'File 2, page 1');
        System.assertEquals(110, bySequence.get(1).PDF_X__c, 'Positions are from the page corner');
        System.assertEquals(220, bySequence.get(1).PDF_Y__c);
        System.assertEquals(2, bySequence.get(2).PDF_Page__c, 'Last page of file 1');
        System.assertEquals('DatePick', bySequence.get(3).Placement_Type__c);
        System.assertEquals(1, bySequence.get(3).PDF_Page__c);
        System.assertEquals('Full', bySequence.get(4).Placement_Type__c);
        System.assertEquals(3, bySequence.get(4).PDF_Page__c, 'Default: last page of the document');
        System.assertEquals(46, bySequence.get(4).PDF_X__c);
        System.assertEquals(56, bySequence.get(4).PDF_Y__c);
        for (DocGen_Signature_Placement__c p : bySequence.values())
            System.assertEquals(0, p.Document_Index__c);
    }

    @IsTest
    static void twoDefaultSignaturesSitSideBySide() {
        Account record = account('Flow PDF');
        ContentVersion file = recordPdf(record.Id, 'Master Agreement');
        DocGenSendRecordPdfsFlowAction.Result result = send(request(record.Id, new List<String>{ file.Id }, 3));
        System.assert(result.success, result.errorMessage);
        Test.startTest();
        DocGenSignatureController.saveFlowAssembly(
            token(result.signatureRequestId, 0),
            '',
            layout(new List<Integer>{ 1 }, 0, 0)
        );
        Test.stopTest();
        List<DocGen_Signature_Placement__c> rows = [
            SELECT PDF_X__c, PDF_Y__c
            FROM DocGen_Signature_Placement__c
            WHERE Signature_Request__c = :result.signatureRequestId
            ORDER BY Sequence_Order__c
        ];
        System.assertEquals(36, rows[0].PDF_X__c);
        System.assertEquals(36 + 180 + 16, rows[1].PDF_X__c);
        System.assertEquals(36, rows[1].PDF_Y__c);
        System.assertEquals(36, rows[2].PDF_X__c);
        System.assertEquals(36 + 44 + 16, rows[2].PDF_Y__c);
    }

    @IsTest
    static void aFieldOffThePageStopsWithAReasonAndSavesNothing() {
        Account record = account('Flow PDF');
        ContentVersion file = recordPdf(record.Id, 'Master Agreement');
        DocGenSendRecordPdfsFlowAction.Request req = request(record.Id, new List<String>{ file.Id }, 1);
        DocGenSignatureField tooFar = field(1, 'Signature', null, 5);
        DocGenSignatureField tooWide = field(1, 'Initials', null, 1);
        tooWide.x = 600;
        req.fieldRecords = new List<DocGenSignatureField>{ tooFar };
        DocGenSendRecordPdfsFlowAction.Result result = send(req);
        System.assert(result.success, result.errorMessage);
        String signerToken = token(result.signatureRequestId, 0);
        Test.startTest();
        Map<String, Object> pageError = DocGenSignatureController.saveFlowAssembly(
            signerToken,
            '',
            layout(new List<Integer>{ 2 }, 0, 0)
        );
        Test.stopTest();
        String message = String.valueOf(pageError.get('error'));
        System.assert(message.contains('field 1') && message.contains('page 5'), message);
        System.assertEquals(null, requestRow(result.signatureRequestId).Original_Document_CV_Id__c);
        System.assertEquals(
            5,
            [
                SELECT PDF_Page__c
                FROM DocGen_Signature_Placement__c
                WHERE Signature_Request__c = :result.signatureRequestId
            ]
            .PDF_Page__c,
            'The field keeps the position Flow gave'
        );

        DocGenSendRecordPdfsFlowAction.Request wide = request(record.Id, new List<String>{ file.Id }, 1);
        wide.fieldRecords = new List<DocGenSignatureField>{ tooWide };
        DocGenSendRecordPdfsFlowAction.Result wideResult = send(wide);
        Map<String, Object> fitError = DocGenSignatureController.saveFlowAssembly(
            token(wideResult.signatureRequestId, 0),
            '',
            layout(new List<Integer>{ 1 }, 0, 0)
        );
        System.assert(String.valueOf(fitError.get('error')).contains('does not fit on page 1'), fitError);
    }

    @IsTest
    static void onlyTheFirstSignerBuildsTheDocument() {
        Account record = account('Flow PDF');
        ContentVersion file = recordPdf(record.Id, 'Master Agreement');
        DocGenSendRecordPdfsFlowAction.Result result = send(request(record.Id, new List<String>{ file.Id }, 2));
        String second = token(result.signatureRequestId, 1);
        Test.startTest();
        DocGenSignatureController.SignatureInitResponse init = DocGenSignatureController.validateToken(second);
        Map<String, Object> plan = DocGenSignatureController.getFlowAssemblyPlan(second);
        Map<String, Object> saved = DocGenSignatureController.saveFlowAssembly(
            second,
            '',
            layout(new List<Integer>{ 1 }, 0, 0)
        );
        Test.stopTest();
        System.assertEquals(false, init.isValid);
        System.assert(init.errorMessage.contains('waiting for a previous recipient'), init.errorMessage);
        System.assert(String.valueOf(plan.get('error')).contains('previous recipient'), plan);
        System.assert(String.valueOf(saved.get('error')).contains('previous recipient'), saved);
        System.assertEquals(null, requestRow(result.signatureRequestId).Original_Document_CV_Id__c);
    }

    @IsTest
    static void theEmailCodeComesBeforeTheFiles() {
        Account record = account('Flow PDF');
        ContentVersion file = recordPdf(record.Id, 'Master Agreement');
        DocGenSendRecordPdfsFlowAction.Request req = request(record.Id, new List<String>{ file.Id }, 1);
        req.requireEmailVerification = true;
        DocGenSendRecordPdfsFlowAction.Result result = send(req);
        String signerToken = token(result.signatureRequestId, 0);
        Test.startTest();
        DocGenSignatureController.SignatureInitResponse init = DocGenSignatureController.validateToken(signerToken);
        Map<String, Object> source = DocGenSignatureController.getFlowAssemblySource(signerToken, 0);
        Test.stopTest();
        System.assert(init.isValid, init.errorMessage);
        System.assertEquals(true, init.requiresPin);
        System.assertEquals(true, init.needsAssembly);
        System.assert(String.valueOf(source.get('error')).contains('Email verification'), source);
        System.assertEquals(null, source.get('base64'));
    }

    @IsTest
    static void aCancelledRequestIsNotBuilt() {
        Account record = account('Flow PDF');
        ContentVersion file = recordPdf(record.Id, 'Master Agreement');
        DocGenSendRecordPdfsFlowAction.Result result = send(request(record.Id, new List<String>{ file.Id }, 1));
        update new DocGen_Signature_Request__c(Id = result.signatureRequestId, Status__c = 'Cancelled');
        Test.startTest();
        Map<String, Object> plan = DocGenSignatureController.getFlowAssemblyPlan(token(result.signatureRequestId, 0));
        Map<String, Object> badIndex = DocGenSignatureController.getFlowAssemblySource('not-a-token', 0);
        Test.stopTest();
        System.assert(String.valueOf(plan.get('error')).contains('no longer available'), plan);
        System.assert(String.valueOf(badIndex.get('error')).contains('Invalid security token'), badIndex);
    }

    @IsTest
    static void brandedEmailIsTheDefault() {
        Account record = account('Flow PDF');
        ContentVersion file = recordPdf(record.Id, 'Master Agreement');
        DocGenSendRecordPdfsFlowAction.Request req = request(record.Id, new List<String>{ file.Id }, 1);
        req.sendEmails = null;
        req.emailSubject = 'Please sign';
        Test.startTest();
        DocGenSendRecordPdfsFlowAction.Result result = send(req);
        Test.stopTest();
        System.assert(result.success, result.errorMessage);
        System.assert(
            result.emailStatus != null && result.emailStatus.contains('Org-Wide Email Address'),
            'Without a sender address the status says so: ' + result.emailStatus
        );
    }

    @IsTest
    static void badInputsReturnAReason() {
        Account record = account('Flow PDF');
        Account other = account('Other');
        ContentVersion file = recordPdf(record.Id, 'Master Agreement');
        ContentVersion elsewhere = recordPdf(other.Id, 'Elsewhere');
        Map<String, DocGenSendRecordPdfsFlowAction.Request> cases = new Map<String, DocGenSendRecordPdfsFlowAction.Request>();
        cases.put('attached to this record', request(record.Id, new List<String>{ elsewhere.Id }, 1));
        cases.put('only once', request(record.Id, new List<String>{ file.Id, file.ContentDocumentId }, 1));
        cases.put('not a Salesforce File ID', request(record.Id, new List<String>{ record.Id }, 1));
        List<String> eleven = new List<String>();
        for (Integer i = 0; i < 11; i++)
            eleven.add(file.Id);
        cases.put('at most 10 files', request(record.Id, eleven, 1));
        DocGenSendRecordPdfsFlowAction.Request badEmail = request(record.Id, new List<String>{ file.Id }, 1);
        badEmail.signerRecords[0].email = 'nope';
        cases.put('valid email', badEmail);
        DocGenSendRecordPdfsFlowAction.Request badSigner = request(record.Id, new List<String>{ file.Id }, 1);
        badSigner.fieldRecords = new List<DocGenSignatureField>{ field(2, 'Signature', null, null) };
        cases.put('Signer Number must be between 1 and 1', badSigner);
        DocGenSendRecordPdfsFlowAction.Request badType = request(record.Id, new List<String>{ file.Id }, 1);
        badType.fieldRecords = new List<DocGenSignatureField>{ field(1, 'Stamp', null, null) };
        cases.put('Field Type must be', badType);
        DocGenSendRecordPdfsFlowAction.Request badFile = request(record.Id, new List<String>{ file.Id }, 1);
        badFile.fieldRecords = new List<DocGenSignatureField>{ field(1, 'Signature', 2, null) };
        cases.put('File Number must be between 1 and 1', badFile);
        DocGenSendRecordPdfsFlowAction.Request noPosition = request(record.Id, new List<String>{ file.Id }, 1);
        DocGenSignatureField floating = field(1, 'Signature', null, null);
        floating.x = null;
        noPosition.fieldRecords = new List<DocGenSignatureField>{ floating };
        cases.put('give X and Y', noPosition);
        Test.startTest();
        for (String expected : cases.keySet()) {
            DocGenSendRecordPdfsFlowAction.Result result = send(cases.get(expected));
            System.assertEquals(false, result.success, expected);
            System.assert(result.errorMessage.contains(expected), expected + ' → ' + result.errorMessage);
            System.assertEquals(0, result.signerUrls.size());
        }
        Test.stopTest();
        System.assertEquals(0, [SELECT COUNT() FROM DocGen_Signature_Request__c], 'Nothing is left behind');
    }

    @IsTest
    static void missingRequiredInputsStopTheFlow() {
        Account record = account('Flow PDF');
        ContentVersion file = recordPdf(record.Id, 'Master Agreement');
        List<DocGenSendRecordPdfsFlowAction.Request> invalid = new List<DocGenSendRecordPdfsFlowAction.Request>{
            null,
            request(null, new List<String>{ file.Id }, 1),
            request(record.Id, new List<String>(), 1),
            request(record.Id, new List<String>{ file.Id }, 0)
        };
        Integer thrown = 0;
        for (DocGenSendRecordPdfsFlowAction.Request req : invalid) {
            try {
                send(req);
            } catch (DocGenException ex) {
                thrown++;
            }
        }
        System.assertEquals(4, thrown);
        System.assertEquals(0, DocGenSendRecordPdfsFlowAction.send(null).size());
    }

    @IsTest
    static void noSigningSiteMeansNoRequest() {
        delete [SELECT Id FROM DocGen_Settings__c];
        Account record = account('Flow PDF');
        ContentVersion file = recordPdf(record.Id, 'Master Agreement');
        DocGenSendRecordPdfsFlowAction.Result result = send(request(record.Id, new List<String>{ file.Id }, 1));
        if ([SELECT COUNT() FROM Site WHERE Status = 'Active'] == 0) {
            System.assertEquals(false, result.success);
            System.assert(result.errorMessage.contains('public signing site'), result.errorMessage);
        }
    }

    @IsTest
    static void signInFlowTreatsAPendingRequestAsAPreparedPdf() {
        Account record = account('Flow PDF');
        ContentVersion file = recordPdf(record.Id, 'Master Agreement');
        DocGenSendRecordPdfsFlowAction.Result result = send(request(record.Id, new List<String>{ file.Id }, 1));
        Test.startTest();
        Boolean prepared = DocGenFlowSigningController.getSignerStatus(token(result.signatureRequestId, 0))
            .isPreparedPdf;
        Test.stopTest();
        System.assertEquals(true, prepared, 'The Flow screen points the signer to the signing link');
    }

    @IsTest
    static void fieldTypeNamesFlowAuthorsUse() {
        System.assertEquals('Full', DocGenSendRecordPdfsFlowAction.placementType(null));
        System.assertEquals('Full', DocGenSendRecordPdfsFlowAction.placementType('Signature'));
        System.assertEquals('DatePick', DocGenSendRecordPdfsFlowAction.placementType('Date Picker'));
        System.assertEquals('Date', DocGenSendRecordPdfsFlowAction.placementType(' date '));
        System.assertEquals('Title', DocGenSendRecordPdfsFlowAction.placementType('Title'));
        System.assertEquals(null, DocGenSendRecordPdfsFlowAction.placementType('Stamp'));
    }

    @IsTest
    static void layoutMustMatchTheFiles() {
        List<String> errors = new List<String>();
        for (
            String bad : new List<String>{
                'not json',
                '{"pages":[],"files":[]}',
                layout(new List<Integer>{ 1, 1 }, 0, 0),
                '{"pages":[{"x":0,"y":0,"width":612,"height":792,"rotation":45}],"files":[{"pageStart":1,"pageEnd":1}]}',
                '{"pages":[{"x":0,"y":0,"width":612,"height":792,"rotation":0}],"files":[{"pageStart":1,"pageEnd":2}]}'
            }
        ) {
            try {
                DocGenFlowPdfAssembly.parseLayout(bad, 1);
            } catch (DocGenException ex) {
                errors.add(ex.getMessage());
            }
        }
        System.assertEquals(5, errors.size(), String.join(errors, ' | '));
        System.assert(DocGenFlowPdfAssembly.parseLayout(layout(new List<Integer>{ 3 }, 0, 0), 1).pages.size() == 3);
    }
}
