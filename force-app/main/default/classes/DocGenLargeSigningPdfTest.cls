// CxSAST: Test class — SOQL/DML findings are test data operations, not production code paths
/**
 * #576 — the signing page fails on large documents.
 *
 * The page moved the whole PDF through ONE Visualforce remoting call each way, so
 * a large document failed against the remoting limits: "Remoting response size
 * exceeded maximum of 15 MB" on open, "Input too long." on sign. Covers:
 *   - getSourcePdfChunk: chunks rebuild the exact base64 getSourcePdfBase64 returns
 *   - stageSignedPdfChunk + saveStagedSignedPdf: chunked upload finalizes the same
 *     way the single-call path does, and cleans up its staged parts
 *   - the send-time / open-time size guard and its messages
 *   - DocGenChartCvReaper reaps abandoned upload parts
 * Chunk sizes are shrunk via @TestVisible statics so no test needs megabytes of heap.
 */
@isTest
private class DocGenLargeSigningPdfTest {
    private static final String TOKEN = 'fedcba9876543210fedcba9876543210fedcba9876543210fedcba9876543210';
    private static final String UPLOAD_ID = 'abcdef0123456789abcdef0123456789';
    private static final String SOURCE_TEXT = '%PDF-1.7 large source document bytes for chunking';
    // 31 bytes → 44 base64 chars ending "==": with 12-char chunks that is 12/12/12/8,
    // so only the last chunk carries padding — the shape the page produces.
    private static final String SIGNED_TEXT = '%PDF-1.4 large upload test body';

    @testSetup
    static void setup() {
        Account acc = new Account(Name = 'Large PDF Co');
        insert acc;
        ContentVersion src = new ContentVersion(
            Title = 'Large Agreement',
            PathOnClient = 'large.pdf',
            VersionData = Blob.valueOf(SOURCE_TEXT)
        );
        insert src;
        DocGen_Signature_Request__c req = new DocGen_Signature_Request__c(
            Source_Document_Id__c = src.Id,
            Related_Record_Id__c = acc.Id,
            Status__c = 'Sent',
            Signing_Order__c = 'Parallel'
        );
        Database.insert(req, AccessLevel.SYSTEM_MODE);
        DocGen_Signer__c signer = new DocGen_Signer__c(
            Signature_Request__c = req.Id,
            Signer_Name__c = 'Lee Large',
            Signer_Email__c = 'lee@test.com',
            Role_Name__c = 'Signer',
            Secure_Token__c = TOKEN,
            Status__c = 'Pending',
            Sort_Order__c = 1,
            PIN_Verified_At__c = System.now()
        );
        Database.insert(signer, AccessLevel.SYSTEM_MODE);
    }

    private static DocGen_Signer__c signer() {
        return [SELECT Id, Status__c, Signature_Request__c FROM DocGen_Signer__c WHERE Secure_Token__c = :TOKEN];
    }

    private static List<String> slices(String base64, Integer size) {
        List<String> out = new List<String>();
        for (Integer i = 0; i < base64.length(); i += size) {
            out.add(base64.substring(i, Math.min(base64.length(), i + size)));
        }
        return out;
    }

    private static Integer stagedCount() {
        return [SELECT COUNT() FROM ContentVersion WHERE Title LIKE 'docgen_sigupload_%'];
    }

    // ------------------------------------------------------------------ download

    @isTest
    static void sourceChunk_singleChunkMatchesLegacyEndpoint() {
        Test.startTest();
        Map<String, String> legacy = DocGenSignatureController.getSourcePdfBase64(TOKEN);
        Map<String, String> chunk = DocGenSignatureController.getSourcePdfChunk(TOKEN, 0);
        Test.stopTest();

        System.assertEquals(null, chunk.get('error'), 'No error for a valid token');
        System.assertEquals(legacy.get('base64'), chunk.get('base64'), 'A small PDF is one chunk = the full base64');
        System.assertEquals('1', chunk.get('chunkCount'), 'Small PDF needs one call');
        System.assertEquals('Large Agreement', chunk.get('fileName'));
        System.assert(String.isNotBlank(chunk.get('sourceKey')), 'sourceKey lets the page detect a swapped source');
    }

    @isTest
    static void sourceChunk_chunksRebuildExactBase64() {
        DocGenSignatureController.sourceChunkChars = 8;
        String expected = EncodingUtil.base64Encode(Blob.valueOf(SOURCE_TEXT));
        Integer expectedCount = (expected.length() + 7) / 8;

        Test.startTest();
        Map<String, String> first = DocGenSignatureController.getSourcePdfChunk(TOKEN, 0);
        Integer count = Integer.valueOf(first.get('chunkCount'));
        List<String> parts = new List<String>{ first.get('base64') };
        for (Integer i = 1; i < count; i++) {
            Map<String, String> next = DocGenSignatureController.getSourcePdfChunk(TOKEN, i);
            System.assertEquals(first.get('sourceKey'), next.get('sourceKey'), 'Same source across chunks');
            parts.add(next.get('base64'));
        }
        Map<String, String> past = DocGenSignatureController.getSourcePdfChunk(TOKEN, count);
        Map<String, String> negative = DocGenSignatureController.getSourcePdfChunk(TOKEN, -1);
        Test.stopTest();

        System.assertEquals(expectedCount, count, 'Chunk count = ceil(chars / chunk size)');
        System.assertEquals(expected, String.join(parts, ''), 'Joined chunks = exact original base64');
        System.assertEquals(String.valueOf(expected.length()), first.get('totalChars'));
        System.assertEquals('Invalid chunk', past.get('error'), 'Index past the end is rejected');
        System.assertEquals('Invalid chunk', negative.get('error'), 'Negative index is rejected');
    }

    @isTest
    static void sourceChunk_invalidTokenGetsNoBytes() {
        Map<String, String> r = DocGenSignatureController.getSourcePdfChunk('not-a-token', 0);
        System.assertEquals('Invalid token', r.get('error'));
        System.assertEquals(null, r.get('base64'));
    }

    // ------------------------------------------------------------------ size guard

    @isTest
    static void sizeGuard_sendTimeRejectsOverLimitWithReadableMessage() {
        DocGenSignatureController.assertSigningDocumentSize(null);
        DocGenSignatureController.assertSigningDocumentSize((Long) DocGenSignatureController.MAX_SIGNING_PDF_BYTES);
        String message;
        try {
            DocGenSignatureController.assertSigningDocumentSize(12L * 1024 * 1024);
        } catch (AuraHandledException e) {
            message = e.getMessage();
        }
        System.assertNotEquals(null, message, 'A 12 MB document must be refused at send time');
        System.assert(message.contains('12.0 MB'), 'Message names the document size: ' + message);
        System.assert(message.contains('8.0 MB'), 'Message names the limit: ' + message);
    }

    @isTest
    static void sizeGuard_signerGetsTooLargeInsteadOfGuestFileHint() {
        Map<String, String> under = new Map<String, String>();
        System.assertEquals(false, DocGenSignatureController.putTooLargeError(under, 1024));
        System.assert(under.isEmpty(), 'Under the limit: nothing reported');

        Map<String, String> over = new Map<String, String>();
        System.assertEquals(true, DocGenSignatureController.putTooLargeError(over, 9 * 1024 * 1024));
        System.assertEquals('TOO_LARGE', over.get('errorCode'), 'Page keys its message off errorCode');
        System.assert(over.get('error').contains('too large to sign online'), over.get('error'));
        System.assertEquals(null, over.get('base64'));
    }

    // ------------------------------------------------------------------ upload

    @isTest
    static void stagedUpload_roundTripFinalizesAndCleansUp() {
        DocGenSignatureController.uploadChunkChars = 12;
        Blob signedPdf = Blob.valueOf(SIGNED_TEXT);
        List<String> parts = slices(EncodingUtil.base64Encode(signedPdf), 12);
        System.assertEquals(4, parts.size(), 'Fixture shape: 12/12/12/8');

        Test.startTest();
        List<String> partIds = new List<String>();
        for (Integer i = 0; i < parts.size(); i++) {
            Map<String, Object> staged = DocGenSignatureController.stageSignedPdfChunk(
                TOKEN,
                UPLOAD_ID,
                i,
                parts.size(),
                parts[i]
            );
            System.assertEquals(true, staged.get('success'));
            partIds.add(String.valueOf(staged.get('partId')));
        }
        System.assertEquals(4, stagedCount(), 'Every chunk staged');
        DocGenSignatureController.SavePdfSignatureResult r = DocGenSignatureController.saveStagedSignedPdf(
            TOKEN,
            UPLOAD_ID,
            partIds,
            true,
            '1.2.3.4',
            'JUnit/1.0',
            '{}',
            null
        );
        Test.stopTest();

        System.assertEquals(true, r.success, 'Staged finalize succeeds: ' + r.message);
        System.assertEquals(true, r.isComplete, 'Single signer completes the request');
        System.assertEquals('Signed', signer().Status__c);
        System.assertEquals(0, stagedCount(), 'Staged parts deleted on finalize');

        // The reassembled bytes are exactly what the browser sent: the audit hash
        // and the saved signed file both match the original PDF.
        DocGen_Signature_Audit__c audit = [
            SELECT Document_Hash_SHA256__c
            FROM DocGen_Signature_Audit__c
            WHERE Signer__c = :signer().Id
        ];
        System.assertEquals(
            EncodingUtil.convertToHex(Crypto.generateDigest('SHA-256', signedPdf)),
            audit.Document_Hash_SHA256__c,
            'Hash is over the exact reassembled bytes'
        );
        DocGen_Signature_Request__c req = [
            SELECT Protected_Signed_Content_Document_Id__c
            FROM DocGen_Signature_Request__c
            WHERE Id = :signer().Signature_Request__c
        ];
        ContentVersion saved = [
            SELECT VersionData
            FROM ContentVersion
            WHERE ContentDocumentId = :req.Protected_Signed_Content_Document_Id__c AND IsLatest = TRUE
        ];
        System.assertEquals(SIGNED_TEXT, saved.VersionData.toString(), 'Signed file = uploaded bytes');
    }

    @isTest
    static void stagedUpload_missingChunkIsRejected() {
        DocGenSignatureController.uploadChunkChars = 12;
        List<String> parts = slices(EncodingUtil.base64Encode(Blob.valueOf(SIGNED_TEXT)), 12);
        List<String> partIds = new List<String>();
        partIds.add(
            String.valueOf(
                DocGenSignatureController.stageSignedPdfChunk(TOKEN, UPLOAD_ID, 0, parts.size(), parts[0]).get('partId')
            )
        );
        partIds.add(
            String.valueOf(
                DocGenSignatureController.stageSignedPdfChunk(TOKEN, UPLOAD_ID, 1, parts.size(), parts[1]).get('partId')
            )
        );
        // Chunks 2 and 3 never arrived; naming an earlier part in their slots is refused.
        partIds.add(partIds[1]);
        partIds.add(partIds[1]);

        Boolean threw = false;
        try {
            DocGenSignatureController.saveStagedSignedPdf(TOKEN, UPLOAD_ID, partIds, true, '', 'ua', '{}', null);
        } catch (AuraHandledException e) {
            threw = true;
        }
        System.assert(threw, 'An incomplete upload must never be finalized');
        System.assertEquals('Pending', signer().Status__c, 'Signer is not marked signed');
    }

    @isTest
    static void stagedUpload_chunkZeroReplacesAnEarlierAttempt() {
        DocGenSignatureController.uploadChunkChars = 12;
        List<String> parts = slices(EncodingUtil.base64Encode(Blob.valueOf(SIGNED_TEXT)), 12);
        DocGenSignatureController.stageSignedPdfChunk(TOKEN, 'oldupload0000000000', 0, parts.size(), parts[0]);
        DocGenSignatureController.stageSignedPdfChunk(TOKEN, 'oldupload0000000000', 1, parts.size(), parts[1]);
        System.assertEquals(2, stagedCount());

        DocGenSignatureController.stageSignedPdfChunk(TOKEN, UPLOAD_ID, 0, parts.size(), parts[0]);
        System.assertEquals(1, stagedCount(), 'A new upload drops the abandoned one');
        // Retrying the same chunk replaces it rather than duplicating it.
        DocGenSignatureController.stageSignedPdfChunk(TOKEN, UPLOAD_ID, 1, parts.size(), parts[1]);
        DocGenSignatureController.stageSignedPdfChunk(TOKEN, UPLOAD_ID, 1, parts.size(), parts[1]);
        System.assertEquals(2, stagedCount(), 'Retried chunk is not duplicated');
    }

    @isTest
    static void stagedUpload_rejectsMalformedChunks() {
        DocGenSignatureController.uploadChunkChars = 12;
        List<String> parts = slices(EncodingUtil.base64Encode(Blob.valueOf(SIGNED_TEXT)), 12);
        Integer n = parts.size();
        List<String> failures = new List<String>();
        // label → call
        Map<String, List<Object>> bad = new Map<String, List<Object>>{
            'bad upload id' => new List<Object>{ TOKEN, 'x', 0, n, parts[0] },
            'chunk 0 not a PDF' => new List<Object>{ TOKEN, UPLOAD_ID, 0, n, 'QUFBQUFBQUFB' },
            'short non-final chunk' => new List<Object>{ TOKEN, UPLOAD_ID, 1, n, 'QUFB' },
            'index past count' => new List<Object>{ TOKEN, UPLOAD_ID, n, n, parts[0] },
            'count over the cap' => new List<Object>{ TOKEN, UPLOAD_ID, 0, 1000000000, parts[0] },
            'bad token' => new List<Object>{ 'nope', UPLOAD_ID, 0, n, parts[0] }
        };
        for (String label : bad.keySet()) {
            List<Object> a = bad.get(label);
            try {
                DocGenSignatureController.stageSignedPdfChunk(
                    (String) a[0],
                    (String) a[1],
                    (Integer) a[2],
                    (Integer) a[3],
                    (String) a[4]
                );
                failures.add(label);
            } catch (AuraHandledException e) {
                // expected
            }
        }
        System.assert(failures.isEmpty(), 'These malformed chunks were accepted: ' + failures);
        System.assertEquals(0, stagedCount(), 'Nothing staged from rejected calls');
    }

    @isTest
    static void stagedUpload_refusedOnceSigned() {
        DocGenSignatureController.uploadChunkChars = 12;
        DocGen_Signer__c s = signer();
        s.Status__c = 'Signed';
        Database.update(s, AccessLevel.SYSTEM_MODE);
        List<String> parts = slices(EncodingUtil.base64Encode(Blob.valueOf(SIGNED_TEXT)), 12);
        Boolean threw = false;
        try {
            DocGenSignatureController.stageSignedPdfChunk(TOKEN, UPLOAD_ID, 0, parts.size(), parts[0]);
        } catch (AuraHandledException e) {
            threw = true;
        }
        System.assert(threw, 'A signed signer cannot stage more uploads');
    }

    // ------------------------------------------------------------------ reaper

    @isTest
    static void reaper_removesAbandonedUploadParts() {
        ContentVersion old = new ContentVersion(
            Title = 'docgen_sigupload_a0B000000000001_' + UPLOAD_ID + '_000',
            PathOnClient = 'part.bin',
            VersionData = Blob.valueOf('JVBERi0')
        );
        ContentVersion fresh = new ContentVersion(
            Title = 'docgen_sigupload_a0B000000000001_' + UPLOAD_ID + '_001',
            PathOnClient = 'part.bin',
            VersionData = Blob.valueOf('fresh')
        );
        insert new List<ContentVersion>{ old, fresh };
        Test.setCreatedDate(old.Id, System.now().addMinutes(-120));

        Test.startTest();
        DocGenChartCvReaper.reap();
        Test.stopTest();

        System.assertEquals(0, [SELECT COUNT() FROM ContentVersion WHERE Id = :old.Id], 'Old part reaped');
        System.assertEquals(1, [SELECT COUNT() FROM ContentVersion WHERE Id = :fresh.Id], 'In-flight part kept');
    }
}
