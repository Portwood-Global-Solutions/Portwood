// CxSAST: Test class — SOQL/DML findings are test data operations, not production code paths
/**
 * Targeted coverage for DocGenSignatureSenderController branches that the main
 * signature suites do not reach: classic per-role placement creation, DOCX role
 * scanning, packet routing/validation, snapshot/guided overload delegation,
 * verification cascade from the template, preview watermark + image helpers.
 */
@IsTest
private class DocGenSignatureSenderCoverageTest {
    @TestSetup
    static void setup() {
        insert new Account(Name = 'Sender Cov Co', Industry = 'Technology');
    }

    private static Account acct() {
        return [SELECT Id FROM Account WHERE Name = 'Sender Cov Co' LIMIT 1];
    }

    private static Id htmlTemplate(String body, String titleFormat) {
        DocGen_Template__c tmpl = new DocGen_Template__c(
            Name = 'SenderCov ' + Datetime.now().getTime() + Crypto.getRandomInteger(),
            Type__c = 'HTML',
            Output_Format__c = 'PDF',
            Base_Object_API__c = 'Account',
            Query_Config__c = 'Name, Industry',
            Document_Title_Format__c = titleFormat
        );
        insert tmpl;
        ContentVersion cv = new ContentVersion(
            Title = tmpl.Name + ' Body',
            PathOnClient = 'body.html',
            VersionData = Blob.valueOf(body),
            FirstPublishLocationId = tmpl.Id
        );
        insert cv;
        insert new DocGen_Template_Version__c(
            Template__c = tmpl.Id,
            Content_Version_Id__c = cv.Id,
            Is_Active__c = true
        );
        return tmpl.Id;
    }

    private static Id taggedTemplate() {
        return htmlTemplate(
            '<html><body><h1>{Name}</h1>' +
                '<p>Buyer: {@Signature_Buyer:1:Full}</p>' +
                '<p>Buyer initials: {@Signature_Buyer:2:Initials}</p>' +
                '<p>Seller date: {@Signature_Seller:3:Date}</p>' +
                '</body></html>',
            null
        );
    }

    private static String oneSigner(String role) {
        return JSON.serialize(
            new List<Map<String, Object>>{
                new Map<String, Object>{
                    'signerName' => 'Bea Buyer',
                    'signerEmail' => 'bea@example.com',
                    'roleName' => role
                }
            }
        );
    }

    private static Id deletedTemplateId() {
        DocGen_Template__c t = new DocGen_Template__c(
            Name = 'Gone ' + Crypto.getRandomInteger(),
            Type__c = 'HTML',
            Base_Object_API__c = 'Account'
        );
        insert t;
        Id tid = t.Id;
        delete t;
        return tid;
    }

    private static DocGen_Signature_Request__c latestRequest(Id templateId) {
        return [
            SELECT
                Id,
                Template__c,
                Template_Ids__c,
                Document_Title_Format__c,
                Source_Document_Id__c,
                Render_Data_Snapshot__c,
                Frozen_Document_CV_Id__c,
                Require_Email_Verification__c,
                Prefill_Signer_Email__c
            FROM DocGen_Signature_Request__c
            WHERE Template__c = :templateId
            ORDER BY CreatedDate DESC
            LIMIT 1
        ];
    }

    private static List<DocGen_Signature_Placement__c> placementsFor(Id requestId) {
        return [
            SELECT Tag_Text__c, Placement_Type__c, Document_Index__c, Signer__r.Role_Name__c
            FROM DocGen_Signature_Placement__c
            WHERE Signature_Request__c = :requestId
            ORDER BY Document_Index__c, Sequence_Order__c
        ];
    }

    private static Blob docx(String documentXml) {
        Compression.ZipWriter zw = new Compression.ZipWriter();
        zw.addEntry('[Content_Types].xml', Blob.valueOf('<Types/>'));
        if (documentXml != null) {
            zw.addEntry('word/document.xml', Blob.valueOf(documentXml));
        } else {
            zw.addEntry('word/other.xml', Blob.valueOf('<x/>'));
        }
        return zw.getArchive();
    }

    private static Id insertFile(String title, String path, Blob data, Id parentId) {
        ContentVersion cv = new ContentVersion(Title = title, PathOnClient = path, VersionData = data);
        if (parentId != null) {
            cv.FirstPublishLocationId = parentId;
        }
        insert cv;
        return cv.Id;
    }

    // Classic template request: placements are created per role from the template tags,
    // a role with no assigned signer is skipped, and the template title format is inherited.
    @IsTest
    static void classicTemplateRequest_createsRoleScopedPlacementsAndInheritsTitle() {
        Id tplId = htmlTemplate(
            '<html><body><p>{Name}</p><p>{@Signature_Buyer:1:Full}</p><p>{@Signature_Buyer:2:Initials}</p>' +
            '<p>{@Signature_Seller:3:Date}</p></body></html>',
            'Contract - {Name}'
        );
        Test.startTest();
        List<DocGenSignatureSenderController.SignerResult> res = DocGenSignatureSenderController.createTemplateSignerRequestWithTitle(
            tplId,
            acct().Id,
            oneSigner('Buyer'),
            'Parallel',
            null
        );
        Test.stopTest();

        System.assertEquals(1, res.size(), 'One signer result');
        System.assertNotEquals(null, res[0].signerId, 'Signer Id back-filled onto the result');
        DocGen_Signature_Request__c req = latestRequest(tplId);
        System.assertEquals('Contract - {Name}', req.Document_Title_Format__c, 'Template title format inherited');
        List<DocGen_Signature_Placement__c> plcs = placementsFor(req.Id);
        System.assertEquals(2, plcs.size(), 'Only the Buyer tags get placements; the unassigned Seller tag is skipped');
        System.assertEquals('{@Signature_Buyer:1:Full}', plcs[0].Tag_Text__c, 'Classic placement keeps the raw tag');
        System.assertEquals('Full', plcs[0].Placement_Type__c, 'First placement is Full');
        System.assertEquals('Initials', plcs[1].Placement_Type__c, 'Second placement is Initials');
        System.assertEquals('Buyer', plcs[1].Signer__r.Role_Name__c, 'Placement bound to the Buyer signer');
    }

    @IsTest
    static void getTemplateSignatureRoles_dedupesRolesInSequenceOrder() {
        Id tplId = taggedTemplate();
        Test.startTest();
        List<String> roles = DocGenSignatureSenderController.getTemplateSignatureRoles(tplId);
        Test.stopTest();
        System.assertEquals(new List<String>{ 'Buyer', 'Seller' }, roles, 'Roles deduplicated in sequence order');
    }

    @IsTest
    static void getTemplateSignaturePlacements_htmlVersionWithoutBodyCv_returnsEmpty() {
        DocGen_Template__c tmpl = new DocGen_Template__c(
            Name = 'NoBody ' + Crypto.getRandomInteger(),
            Type__c = 'HTML',
            Base_Object_API__c = 'Account'
        );
        insert tmpl;
        insert new DocGen_Template_Version__c(Template__c = tmpl.Id, Is_Active__c = true);
        Test.startTest();
        List<DocGenSignatureSenderController.PlacementInfo> plcs = DocGenSignatureSenderController.getTemplateSignaturePlacements(
            tmpl.Id
        );
        Test.stopTest();
        System.assertEquals(0, plcs.size(), 'An HTML version with no body CV has no placements');
    }

    @IsTest
    static void getDocumentSignatureRoles_readsRunSplitRolesFromDocx() {
        String xml =
            '<w:document><w:body><w:p><w:r><w:t>{@Signature_</w:t></w:r><w:r><w:t>Buyer_Rep}</w:t></w:r>' +
            '<w:r><w:t xml:space="preserve">{@Signature_Buyer_Rep}</w:t></w:r>' +
            '<w:r><w:t>{@Signature_Seller}</w:t></w:r></w:p></w:body></w:document>';
        Id cvId = insertFile('Roles Docx', 'roles.docx', docx(xml), null);
        Id docId = [SELECT ContentDocumentId FROM ContentVersion WHERE Id = :cvId].ContentDocumentId;
        Test.startTest();
        List<String> roles = DocGenSignatureSenderController.getDocumentSignatureRoles(docId);
        Test.stopTest();
        System.assertEquals(
            new List<String>{ 'Buyer Rep', 'Seller' },
            roles,
            'Run-split tags are reassembled, underscores become spaces, duplicates dropped'
        );
    }

    @IsTest
    static void getDocumentSignatureRoles_genericTagAndMissingDocumentXml() {
        Id genericCv = insertFile(
            'Generic Docx',
            'generic.docx',
            docx('<w:document><w:body><w:p><w:r><w:t>Sign: {@Signature}</w:t></w:r></w:p></w:body></w:document>'),
            null
        );
        Id noXmlCv = insertFile('NoXml Docx', 'noxml.docx', docx(null), null);
        Map<Id, Id> docIds = new Map<Id, Id>();
        for (ContentVersion cv : [
            SELECT Id, ContentDocumentId
            FROM ContentVersion
            WHERE Id IN :new Set<Id>{ genericCv, noXmlCv }
        ]) {
            docIds.put(cv.Id, cv.ContentDocumentId);
        }
        Test.startTest();
        List<String> generic = DocGenSignatureSenderController.getDocumentSignatureRoles(docIds.get(genericCv));
        List<String> none = DocGenSignatureSenderController.getDocumentSignatureRoles(docIds.get(noXmlCv));
        Test.stopTest();
        System.assertEquals(new List<String>{ 'Signer' }, generic, 'Bare {@Signature} maps to the generic Signer role');
        System.assertEquals(0, none.size(), 'A zip without word/document.xml yields no roles');
    }

    @IsTest
    static void packetEntryPoints_rejectEmptyTemplateList() {
        Account a = acct();
        String[] messages = new List<String>();
        Test.startTest();
        try {
            DocGenSignatureSenderController.createPacketSignerRequest('[]', a.Id, oneSigner('Buyer'), 'Parallel');
        } catch (AuraHandledException e) {
            messages.add(e.getMessage());
        }
        try {
            DocGenSignatureSenderController.createGuidedPacketSignatureRequest(
                '[]',
                a.Id,
                oneSigner('Buyer'),
                null,
                null
            );
        } catch (AuraHandledException e) {
            messages.add(e.getMessage());
        }
        Test.stopTest();
        System.assertEquals(2, messages.size(), 'Both packet entry points must reject an empty template list');
        for (String m : messages) {
            System.assertNotEquals(null, m, 'An AuraHandledException was raised');
        }
        System.assertEquals(0, [SELECT COUNT() FROM DocGen_Signature_Request__c], 'No request created');
    }

    @IsTest
    static void packetWithTitle_singleTemplate_routesToGuidedPath() {
        Id tplId = taggedTemplate();
        Test.startTest();
        List<DocGenSignatureSenderController.SignerResult> res = DocGenSignatureSenderController.createPacketSignerRequestWithTitle(
            JSON.serialize(new List<Id>{ tplId }),
            acct().Id,
            oneSigner('Buyer'),
            'Sequential',
            'Single - {Name}'
        );
        Test.stopTest();
        System.assertEquals(1, res.size(), 'One signer result');
        System.assert(res[0].signerUrl.contains('DocGenSignaturePdf'), 'Guided path routes to the PDF signing page');
        DocGen_Signature_Request__c req = latestRequest(tplId);
        System.assertEquals('Single - {Name}', req.Document_Title_Format__c, 'Explicit title format kept');
        System.assertEquals(null, req.Template_Ids__c, 'Single-template send is not a packet');
        System.assertNotEquals(null, req.Frozen_Document_CV_Id__c, 'Guided path freezes a sentinel body');
        // The Seller tag has no Seller signer, so it falls back to the first signer.
        System.assertEquals(3, placementsFor(req.Id).size(), 'All three tags become sentinel placements');
    }

    @IsTest
    static void guidedPacket_duplicateIdsDedupToSingleTemplate() {
        Id tplId = taggedTemplate();
        Test.startTest();
        DocGenSignatureSenderController.createGuidedPacketSignatureRequest(
            JSON.serialize(new List<Id>{ tplId, tplId }),
            acct().Id,
            oneSigner('Buyer'),
            null,
            null
        );
        Test.stopTest();
        List<DocGen_Signature_Request__c> reqs = [
            SELECT Template_Ids__c, Signing_Order__c
            FROM DocGen_Signature_Request__c
        ];
        System.assertEquals(1, reqs.size(), 'Duplicate ids collapse to one request');
        System.assertEquals(null, reqs[0].Template_Ids__c, 'Deduped single id uses the single-template guided path');
        System.assertEquals('Parallel', reqs[0].Signing_Order__c, 'Blank signing order defaults to Parallel');
    }

    @IsTest
    static void packetWithTitle_twoTemplates_buildsCombinedPacketWithSyntheticBlock() {
        Id t1 = htmlTemplate(
            '<html><body><p>{Name}</p><p>{@Signature_Buyer:1:Full}</p></body></html>',
            'Packet - {Name}'
        );
        // Tag-less body with no closing body tag: the synthetic block is appended at the end.
        Id t2 = htmlTemplate('<p>Terms for {Name}</p>', null);
        String t1Name = [SELECT Name FROM DocGen_Template__c WHERE Id = :t1].Name;
        Test.startTest();
        List<DocGenSignatureSenderController.SignerResult> res = DocGenSignatureSenderController.createPacketSignerRequestWithTitle(
            JSON.serialize(new List<Id>{ t1, t2 }),
            acct().Id,
            oneSigner('Buyer'),
            'Parallel',
            null
        );
        Test.stopTest();
        System.assertEquals(1, res.size(), 'One signer result');
        DocGen_Signature_Request__c req = latestRequest(t1);
        System.assertEquals('Packet - {Name}', req.Document_Title_Format__c, 'First template title format inherited');
        List<Id> ids = (List<Id>) JSON.deserialize(req.Template_Ids__c, List<Id>.class);
        System.assertEquals(new List<Id>{ t1, t2 }, ids, 'Packet records both template ids in order');
        ContentVersion viewCv = [SELECT Title FROM ContentVersion WHERE Id = :req.Source_Document_Id__c];
        System.assertEquals(t1Name + ' (+1 more)', viewCv.Title, 'Combined viewing PDF title');
        List<DocGen_Signature_Placement__c> plcs = placementsFor(req.Id);
        System.assertEquals(3, plcs.size(), 'One tagged placement + synthetic Full/Date for the tag-less doc');
        System.assertEquals(0, plcs[0].Document_Index__c, 'Tagged placement on document 0');
        System.assertEquals(1, plcs[1].Document_Index__c, 'Synthetic placements on document 1');
        System.assertEquals(1, plcs[2].Document_Index__c, 'Synthetic placements on document 1');
        Set<String> tags = new Set<String>();
        for (DocGen_Signature_Placement__c p : plcs) {
            tags.add(p.Tag_Text__c);
        }
        System.assertEquals(
            new Set<String>{ '@@SIG-0@@', '@@SIG-1@@', '@@SIG-2@@' },
            tags,
            'Sentinels unique across packet'
        );
    }

    @IsTest
    static void guidedPacket_missingTemplateIsRejected() {
        Id t1 = taggedTemplate();
        Id gone = deletedTemplateId();
        String msg;
        Test.startTest();
        try {
            DocGenSignatureSenderController.createGuidedPacketSignatureRequest(
                JSON.serialize(new List<Id>{ t1, gone }),
                acct().Id,
                oneSigner('Buyer'),
                null,
                null
            );
        } catch (AuraHandledException e) {
            msg = e.getMessage();
        }
        Test.stopTest();
        System.assertNotEquals(null, msg, 'Missing packet template is named in the error');
        System.assertEquals(0, [SELECT COUNT() FROM DocGen_Signature_Request__c], 'No request created');
    }

    @IsTest
    static void guidedSendsWithNoSigners_createNoPlacements() {
        Id t1 = taggedTemplate();
        Id t2 = taggedTemplate();
        Account a = acct();
        Test.startTest();
        List<DocGenSignatureSenderController.SignerResult> single = DocGenSignatureSenderController.createGuidedPdfSignatureRequest(
            t1,
            a.Id,
            '[]',
            null,
            null
        );
        List<DocGenSignatureSenderController.SignerResult> packet = DocGenSignatureSenderController.createGuidedPacketSignatureRequest(
            JSON.serialize(new List<Id>{ t2, t1 }),
            a.Id,
            '[]',
            null,
            null
        );
        Test.stopTest();
        System.assertEquals(0, single.size(), 'No signer results for an empty signer list');
        System.assertEquals(0, packet.size(), 'No signer results for an empty packet signer list');
        System.assertEquals(2, [SELECT COUNT() FROM DocGen_Signature_Request__c], 'Both requests are still created');
        System.assertEquals(
            0,
            [SELECT COUNT() FROM DocGen_Signature_Placement__c],
            'Placements without any signer to own them are skipped'
        );
    }

    @IsTest
    static void guidedSingle_messageAndSubjectOverloads_delegateToCanonical() {
        Id t1 = taggedTemplate();
        Id t2 = taggedTemplate();
        Account a = acct();
        Test.startTest();
        List<DocGenSignatureSenderController.SignerResult> r1 = DocGenSignatureSenderController.createGuidedPdfSignatureRequest(
            t1,
            a.Id,
            oneSigner('Buyer'),
            'Parallel',
            'Msg - {Name}',
            'Please sign this'
        );
        List<DocGenSignatureSenderController.SignerResult> r2 = DocGenSignatureSenderController.createGuidedPdfSignatureRequest(
            t2,
            a.Id,
            oneSigner('Seller'),
            'Parallel',
            null,
            'Please sign this',
            'Signature needed'
        );
        Test.stopTest();
        System.assertEquals(1, r1.size(), 'Message overload returns the signer');
        System.assertEquals(1, r2.size(), 'Message + subject overload returns the signer');
        System.assertEquals('Msg - {Name}', latestRequest(t1).Document_Title_Format__c, 'Title format passed through');
        DocGen_Signature_Request__c req2 = latestRequest(t2);
        System.assertEquals(3, placementsFor(req2.Id).size(), 'Guided placements created via the 7-arg overload');
        System.assertEquals('Seller', r2[0].roleName, 'Role carried to the result');
    }

    @IsTest
    static void guidedSingle_missingTemplateIsRejected() {
        String msg;
        Test.startTest();
        try {
            DocGenSignatureSenderController.createGuidedPdfSignatureRequest(
                deletedTemplateId(),
                acct().Id,
                oneSigner('Buyer'),
                null,
                null
            );
        } catch (AuraHandledException e) {
            msg = e.getMessage();
        }
        Test.stopTest();
        System.assertNotEquals(null, msg, 'Missing template message');
    }

    @IsTest
    static void guided_verificationConfigInheritedFromTemplate() {
        Id tplId = taggedTemplate();
        update new DocGen_Template__c(Id = tplId, Signer_Verification__c = 'Required', Prefill_Signer_Email__c = 'No');
        Test.startTest();
        DocGenSignatureSenderController.createGuidedPdfSignatureRequest(
            tplId,
            acct().Id,
            oneSigner('Buyer'),
            null,
            null
        );
        Test.stopTest();
        DocGen_Signature_Request__c req = latestRequest(tplId);
        System.assertEquals(true, req.Require_Email_Verification__c, 'Template Required -> verification on');
        System.assertEquals(false, req.Prefill_Signer_Email__c, 'Template No -> no email prefill');
    }

    @IsTest
    static void snapshotRequest_validatesInputs() {
        Account a = acct();
        Id tplId = taggedTemplate();
        DocGen_Template__c noQuery = new DocGen_Template__c(
            Name = 'NoQuery ' + Crypto.getRandomInteger(),
            Type__c = 'HTML',
            Base_Object_API__c = 'Account'
        );
        insert noQuery;
        Id gone = deletedTemplateId();
        List<String> messages = new List<String>();
        Test.startTest();
        List<List<Object>> cases = new List<List<Object>>{
            new List<Object>{ null, (String) a.Id },
            new List<Object>{ tplId, '' },
            new List<Object>{ gone, (String) a.Id },
            new List<Object>{ noQuery.Id, (String) a.Id }
        };
        for (List<Object> c : cases) {
            try {
                DocGenSignatureSenderController.createTemplateSnapshotRequest(
                    (Id) c[0],
                    (String) c[1],
                    oneSigner('Buyer'),
                    null,
                    null
                );
                messages.add('no exception');
            } catch (AuraHandledException e) {
                messages.add(e.getMessage());
            }
        }
        Test.stopTest();
        // AuraHandledException text is masked in tests, so assert each case raised one.
        System.assertEquals(4, messages.size(), 'Every invalid input was evaluated');
        for (Integer i = 0; i < messages.size(); i++) {
            System.assertNotEquals('no exception', messages[i], 'Invalid snapshot input #' + i + ' must be rejected');
        }
        System.assertEquals(0, [SELECT COUNT() FROM DocGen_Signature_Request__c], 'No request created');
    }

    @IsTest
    static void snapshotRequest_messageAndSubjectOverloads() {
        Id t1 = htmlTemplate('<html><body><h1>{Name}</h1><p>{Industry}</p></body></html>', null);
        Id t2 = htmlTemplate('<html><body><h1>{Name}</h1></body></html>', null);
        Account a = acct();
        Test.startTest();
        List<DocGenSignatureSenderController.SignerResult> r1 = DocGenSignatureSenderController.createTemplateSnapshotRequest(
            t1,
            a.Id,
            oneSigner('Buyer'),
            'Sequential',
            'Snap - {Name}',
            'Custom message'
        );
        List<DocGenSignatureSenderController.SignerResult> r2 = DocGenSignatureSenderController.createTemplateSnapshotRequest(
            t2,
            a.Id,
            oneSigner('Buyer'),
            null,
            null,
            'Custom message',
            'Custom subject'
        );
        Test.stopTest();
        System.assertEquals(1, r1.size(), 'Message overload returns the signer');
        System.assertEquals(1, r2.size(), 'Message + subject overload returns the signer');
        DocGen_Signature_Request__c req1 = latestRequest(t1);
        System.assertEquals(
            'Snap - {Name}',
            req1.Document_Title_Format__c,
            'Title format stored on the snapshot request'
        );
        System.assert(req1.Render_Data_Snapshot__c.contains('Sender Cov Co'), 'Snapshot froze the record data');
        System.assert(req1.Render_Data_Snapshot__c.contains('Technology'), 'Snapshot froze the Industry');
        DocGen_Signature_Request__c req2 = latestRequest(t2);
        System.assertNotEquals(null, req2.Source_Document_Id__c, 'Viewing PDF bound to the 7-arg snapshot request');
        System.assertEquals(
            1,
            [SELECT COUNT() FROM ContentDocumentLink WHERE LinkedEntityId = :req2.Id],
            'Viewing document shared with the request for the guest signer'
        );
    }

    @IsTest
    static void createSignatureRequest_deletedDocumentIsRejected() {
        Id cvId = insertFile('Temp Doc', 'temp.pdf', Blob.valueOf('pdf'), null);
        Id docId = [SELECT ContentDocumentId FROM ContentVersion WHERE Id = :cvId].ContentDocumentId;
        delete new ContentDocument(Id = docId);
        String msg;
        Test.startTest();
        try {
            DocGenSignatureSenderController.createSignatureRequest(docId, acct().Id, 'Sam', 'sam@example.com');
        } catch (AuraHandledException e) {
            msg = e.getMessage();
        }
        Test.stopTest();
        System.assertNotEquals(null, msg, 'Deleted document rejected');
    }

    @IsTest
    static void getRelatedDocuments_returnsOnlyLinkedDocx() {
        Account a = acct();
        Id docxCv = insertFile('Linked Docx', 'linked.docx', docx('<w:document/>'), a.Id);
        insertFile('Linked Pdf', 'linked.pdf', Blob.valueOf('pdf'), a.Id);
        Test.startTest();
        List<ContentVersion> docs = DocGenSignatureSenderController.getRelatedDocuments(a.Id);
        Test.stopTest();
        System.assertEquals(1, docs.size(), 'Only the .docx file is offered');
        System.assertEquals(docxCv, docs[0].Id, 'The linked docx version is returned');
        System.assertEquals('docx', docs[0].FileExtension, 'Extension filter applied');
    }

    private static User standardUser(String alias) {
        Profile p = [SELECT Id FROM Profile WHERE Name = 'Standard User' LIMIT 1];
        User u = new User(
            Alias = alias,
            Email = alias + '@example.com',
            EmailEncodingKey = 'UTF-8',
            LastName = 'Cov ' + alias,
            LanguageLocaleKey = 'en_US',
            LocaleSidKey = 'en_US',
            ProfileId = p.Id,
            TimeZoneSidKey = 'America/Los_Angeles',
            Username = alias + Crypto.getRandomInteger() + '@sendercov.example.com'
        );
        insert u;
        return u;
    }

    @IsTest
    static void markSignerVerifiedInPerson_rejectsNonAdmin() {
        User u = standardUser('sndrna');
        String msg;
        Test.startTest();
        System.runAs(u) {
            try {
                DocGenSignatureSenderController.markSignerVerifiedInPerson(null);
            } catch (AuraHandledException e) {
                msg = e.getMessage();
            }
        }
        Test.stopTest();
        System.assertNotEquals(null, msg, 'Users without DocGen_Admin cannot bypass the PIN');
    }

    @IsTest
    static void markSignerVerifiedInPerson_unknownSignerForAdmin() {
        User u = standardUser('sndrad');
        PermissionSet ps = [SELECT Id FROM PermissionSet WHERE Name = 'DocGen_Admin' LIMIT 1];
        insert new PermissionSetAssignment(AssigneeId = u.Id, PermissionSetId = ps.Id);
        Id missingSigner = Id.valueOf(DocGen_Signer__c.SObjectType.getDescribe().getKeyPrefix() + '000000000000');
        String msg;
        Test.startTest();
        System.runAs(u) {
            try {
                DocGenSignatureSenderController.markSignerVerifiedInPerson(missingSigner);
            } catch (AuraHandledException e) {
                msg = e.getMessage();
            }
        }
        Test.stopTest();
        System.assertNotEquals(null, msg, 'Admin gets a not-found error for an unknown signer');
    }

    @IsTest
    static void getPendingSignatureRequests_inaccessibleRecordReturnsEmpty() {
        Account gone = new Account(Name = 'Deleted Co');
        insert gone;
        Id goneId = gone.Id;
        delete gone;
        Test.startTest();
        List<Map<String, Object>> rows = DocGenSignatureSenderController.getPendingSignatureRequests(goneId);
        Test.stopTest();
        System.assertEquals(0, rows.size(), 'A deleted record has no visible requests');
    }

    @IsTest
    static void createPreparedPdfSigners_nullRequestAndNoSigners_returnsEmpty() {
        Test.startTest();
        List<DocGenSignatureSenderController.SignerResult> res = DocGenSignatureSenderController.createPreparedPdfSigners(
            null,
            'Prepared',
            new List<Map<String, Object>>(),
            null,
            null
        );
        Test.stopTest();
        System.assertEquals(0, res.size(), 'No signers in, none out');
        System.assertEquals(0, [SELECT COUNT() FROM DocGen_Signer__c], 'No signer records written');
    }

    @IsTest
    static void parseSignaturePlacements_unknownTypeNormalizesToFullAndKeepsInline() {
        List<DocGenSignatureSenderController.PlacementInfo> plcs = DocGenSignatureSenderController.parseSignaturePlacements(
            'A {@Signature_Lead_Buyer:2:Stamp:inline} B {@Signature_Lead_Buyer:1:Initials}'
        );
        System.assertEquals(2, plcs.size(), 'Two placements parsed');
        System.assertEquals('Initials', plcs[0].placementType, 'Sorted by sequence: Initials first');
        System.assertEquals('Full', plcs[1].placementType, 'Unknown type Stamp normalizes to Full');
        System.assertEquals(true, plcs[1].renderInline, 'inline suffix honored');
        System.assertEquals(false, plcs[0].renderInline, 'No inline suffix -> not inline');
        System.assertEquals('Lead Buyer', plcs[1].role, 'Underscores in role become spaces');
        System.assertEquals(2, plcs[1].sequence, 'Sequence parsed');
    }

    @IsTest
    static void injectPlacementSpans_unknownTypeGetsSignHereLabel() {
        String out = DocGenSignatureSenderController.injectPlacementSpans('<p>{@Signature_Buyer:4:Stamp}</p>');
        System.assert(out.contains('SIGN HERE'), 'Unknown type falls back to SIGN HERE label: ' + out);
        System.assert(out.contains('data-type="Stamp"'), 'Raw type kept on the span: ' + out);
        System.assert(out.contains('data-order="4"'), 'Order kept on the span: ' + out);
        System.assert(out.startsWith('<p><span class="docgen-sig"'), 'Tag replaced in place by the span: ' + out);
        System.assert(out.endsWith('Buyer</span></p>'), 'Span label ends with the role');
    }

    private static Id templateWithWatermark(String watermarkCvId) {
        DocGen_Template__c tmpl = new DocGen_Template__c(
            Name = 'WM ' + Crypto.getRandomInteger(),
            Type__c = 'HTML',
            Base_Object_API__c = 'Account'
        );
        insert tmpl;
        insert new DocGen_Template_Version__c(
            Template__c = tmpl.Id,
            Is_Active__c = true,
            Watermark_Image_CV_Id__c = watermarkCvId
        );
        return tmpl.Id;
    }

    @IsTest
    static void injectPreviewWatermarkOverlay_jpegMissingAndInvalidWatermarks() {
        Id jpgCv = insertFile('wm', 'wm.jpg', Blob.valueOf('jpeg-bytes'), null);
        Id jpgTpl = templateWithWatermark(jpgCv);
        Id missingTpl = templateWithWatermark('068000000000000AAA');
        Id invalidTpl = templateWithWatermark('not-an-id');
        Test.startTest();
        String jpgOut = DocGenSignatureSenderController.injectPreviewWatermarkOverlay(
            '<html><body><p>Doc</p></body></html>',
            jpgTpl
        );
        String missingOut = DocGenSignatureSenderController.injectPreviewWatermarkOverlay('<p>Doc</p>', missingTpl);
        String invalidOut = DocGenSignatureSenderController.injectPreviewWatermarkOverlay('<p>Doc</p>', invalidTpl);
        Test.stopTest();
        System.assert(jpgOut.contains('data:image/jpeg;base64,'), 'jpg watermark embedded as image/jpeg');
        System.assert(jpgOut.startsWith('<html><body><style>'), 'Overlay injected right after the body tag');
        System.assert(jpgOut.endsWith('</div></body></html>'), 'Wrapper closed before the body end');
        for (String out : new List<String>{ missingOut, invalidOut }) {
            System.assert(out.startsWith('<style>'), 'Body-less html gets the overlay prefixed');
            System.assert(
                out.endsWith('<div class="docgen-preview-wrap"><p>Doc</p></div>'),
                'Wrapped without an image'
            );
            System.assert(!out.contains('docgen-preview-watermark" aria-hidden'), 'No watermark div when unresolved');
        }
    }

    @IsTest
    static void renderMergedSignatureHtml_handlesMissingBodies() {
        System.assertEquals(
            null,
            DocGenSignatureSenderController.renderMergedSignatureHtml(null, null, null),
            'Null merge'
        );
        Map<String, Object> onlyDocXml = new Map<String, Object>{
            'combinedDocumentXml' => '',
            'documentXml' => '<p>Body</p>',
            'templateType' => 'HTML'
        };
        System.assertEquals(
            '<p>Body</p>',
            DocGenSignatureSenderController.renderMergedSignatureHtml(onlyDocXml, null, null),
            'Falls back to documentXml for HTML templates'
        );
        Map<String, Object> empty = new Map<String, Object>{ 'templateType' => 'HTML' };
        System.assertEquals(
            null,
            DocGenSignatureSenderController.renderMergedSignatureHtml(empty, null, null),
            'No body -> null'
        );
    }

    @IsTest
    static void buildSignaturePreviewImageMap_reusesLinksAndSkipsBadSources() {
        Id cvId = insertFile('img', 'img.png', Blob.valueOf('png-bytes'), null);
        String url = '/sfc/servlet.shepherd/version/download/' + cvId;
        Map<String, String> pdfImageMap = new Map<String, String>{
            'rId1' => url,
            'rId2' => '',
            'rId3' => '/sfc/servlet.shepherd/version/download/068000000000000AAA'
        };
        String html =
            '<img alt="no src"><img src=  "' +
            url +
            '?v=1"><img src=bare.png><img src=><img src=""><img src="' +
            url +
            '"><img src="dangling"';
        Test.startTest();
        Map<String, String> m = DocGenSignatureSenderController.buildSignaturePreviewImageMap(pdfImageMap, html);
        Test.stopTest();
        // #384: public links need Content Deliveries; without it none are created.
        if (DocGenService.isContentDistributionAvailable()) {
            String publicUrl = m.get('rId1');
            System.assert(String.isNotBlank(publicUrl), 'Public link created for the real image');
            System.assertEquals(publicUrl, m.get(String.valueOf(cvId)), 'Keyed by version id as well');
            System.assertEquals(publicUrl, m.get(url + '?v=1'), 'Spaced src reuses the existing link');
            System.assertEquals(publicUrl, m.get(url), 'Shepherd URL maps to the same link');
        }
        System.assert(!m.containsKey('rId2'), 'Blank source skipped');
        System.assert(!m.containsKey('rId3'), 'Unknown version id cannot be distributed and is skipped');
        System.assert(!m.containsKey('bare.png'), 'Unquoted src ignored');
        // #384: dynamic so this class compiles with Content Deliveries off.
        if (DocGenService.isContentDistributionAvailable()) {
            System.assertEquals(
                1,
                Database.countQuery('SELECT COUNT() FROM ContentDistribution WHERE ContentVersionId = :cvId'),
                'Only one distribution per image'
            );
        }
    }

    @IsTest
    static void rewriteHtmlImageSources_replacesKnownAndKeepsUnknown() {
        String out = DocGenSignatureSenderController.rewriteHtmlImageSources(
            '<img src="a.png"><img src=\'b.png\'>',
            new Map<String, String>{ 'a.png' => 'https://cdn.example.com/x?a=1&b=2' }
        );
        System.assertEquals(
            '<img src="https://cdn.example.com/x?a=1&amp;b=2"><img src=\'b.png\'>',
            out,
            'Mapped src rewritten (HTML-escaped); unmapped src left untouched'
        );
    }

    @IsTest
    static void normalizeSiteBaseUrl_blankAndExperienceEntryPoint() {
        System.assertEquals(null, DocGenSignatureSenderController.normalizeSiteBaseUrl('  '), 'Blank -> null');
        System.assertEquals(
            'https://portal.example.com',
            DocGenSignatureSenderController.normalizeSiteBaseUrl(' portal.example.com//s '),
            'Scheme added, /s entry point and trailing slashes stripped'
        );
    }

    @IsTest
    static void getDocumentPreviewPdfBase64_wrapsMergeFailure() {
        Id gone = deletedTemplateId();
        String msg;
        Test.startTest();
        try {
            DocGenSignatureSenderController.getDocumentPreviewPdfBase64(gone, acct().Id);
        } catch (AuraHandledException e) {
            msg = e.getMessage();
        }
        Test.stopTest();
        System.assertNotEquals(null, msg, 'A failed merge surfaces as an AuraHandledException');
    }
}
