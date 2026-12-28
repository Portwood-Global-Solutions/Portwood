/**
 * #778 — builds the signing document of a request sent by "Portwood: Send Record PDFs for
 * Signature" the first time its first signer opens the link.
 *
 * Such a request is Sent with a source manifest (the pinned file versions) but no original
 * document yet, and its placements still hold the positions Flow gave (see
 * DocGenSendRecordPdfsFlowAction.fieldRows). The signer's browser reads the pinned files,
 * combines them (one file is used as it is) and reports each page's size. This class then
 * checks every field fits its page, stores the final positions, saves the original and
 * points the request at it. From then on the request is an ordinary prepared PDF.
 *
 * Runs for the guest signer: every read is bound to the signer's token, like the rest of
 * DocGenSignatureController. Errors are DocGenException; the controller returns their message.
 */
public without sharing class DocGenFlowPdfAssembly {
    private static final Integer MAX_PAGES = 50;
    private static final Decimal DEFAULT_MARGIN = 36;
    private static final Decimal DEFAULT_GAP = 16;

    /** True when this request still waits for its signing document. */
    public static Boolean isPending(Id requestId) {
        if (requestId == null)
            return false;
        DocGenFlsGuard.guestAssertAccessible(
            DocGen_Signature_Request__c.sObjectType,
            new Set<String>{ 'Template__c', 'Original_Document_CV_Id__c', 'Source_Files_Manifest__c' }
        );
        /* code-analyzer-suppress ApexFlsViolation, DatabaseOperationsMustUseWithSharing */
        List<DocGen_Signature_Request__c> rows = [
            SELECT Template__c, Original_Document_CV_Id__c, Source_Files_Manifest__c
            FROM DocGen_Signature_Request__c
            WHERE Id = :requestId
            WITH SYSTEM_MODE
            LIMIT 1
        ];
        return !rows.isEmpty() && isPending(rows[0]);
    }

    private static Boolean isPending(DocGen_Signature_Request__c request) {
        return request.Template__c == null &&
            String.isBlank(request.Original_Document_CV_Id__c) &&
            String.isNotBlank(request.Source_Files_Manifest__c);
    }

    /**
     * The signer, when this token may build the document now: the request is pending and
     * still open, the link has not expired, and everyone before this signer has signed.
     * lock=true locks the request row so two tabs cannot both save a document; verified=true
     * also requires the email code when the request asks for one (false only for the token check).
     */
    public static DocGen_Signer__c assembler(String token, Boolean lock, Boolean verified) {
        if (!DocGenSignatureGuestSecurity.isValidTokenShape(token))
            throw new DocGenException('Invalid security token.');
        DocGenSignatureGuestSecurity.assertSignerReadable(token);
        DocGenFlsGuard.guestAssertAccessible(
            DocGen_Signer__c.sObjectType,
            new Set<String>{
                'Status__c',
                'Sort_Order__c',
                'CreatedDate',
                'PIN_Verified_At__c',
                'Signature_Request__c',
                'Secure_Token__c'
            }
        );
        /* code-analyzer-suppress ApexFlsViolation, DatabaseOperationsMustUseWithSharing */
        List<DocGen_Signer__c> people = [
            SELECT Id, Status__c, Sort_Order__c, CreatedDate, PIN_Verified_At__c, Signature_Request__c
            FROM DocGen_Signer__c
            WHERE Secure_Token__c = :token
            WITH SYSTEM_MODE
            LIMIT 1
        ];
        if (people.isEmpty())
            throw new DocGenException('Signer not found.');
        DocGen_Signer__c signer = people[0];
        DocGen_Signature_Request__c request = lock
            ? lockedRequest(signer.Signature_Request__c)
            : request(signer.Signature_Request__c);
        signer.Signature_Request__r = request;
        if (!isPending(request))
            return signer;
        String status = request.Status__c;
        if (status == 'Draft' || status == 'Cancelled' || status == 'Declined' || status == 'Signed')
            throw new DocGenException('This signature request is no longer available.');
        if (signer.Status__c == 'Signed')
            throw new DocGenException('You have already signed this document.');
        if (DocGenSignatureExpiry.isExpired(request.Expires_At__c, signer.CreatedDate))
            throw new DocGenException('This signature link has expired.');
        // Blank means required, as everywhere else in signing. The files are not served before.
        if (verified && request.Require_Email_Verification__c != false && signer.PIN_Verified_At__c == null)
            throw new DocGenException('Email verification is required before signing.');
        /* code-analyzer-suppress ApexFlsViolation, DatabaseOperationsMustUseWithSharing */
        Integer earlier = [
            SELECT COUNT()
            FROM DocGen_Signer__c
            WHERE
                Signature_Request__c = :signer.Signature_Request__c
                AND Sort_Order__c < :signer.Sort_Order__c
                AND Status__c != 'Signed'
            WITH SYSTEM_MODE
        ];
        if (earlier > 0)
            throw new DocGenException('A previous recipient must sign before you can continue.');
        return signer;
    }

    /** What the browser needs: how many files to read. Titles stay on the server. */
    public static Map<String, Object> plan(String token) {
        DocGen_Signer__c signer = assembler(token, false, true);
        if (!isPending(signer.Signature_Request__r))
            return new Map<String, Object>{ 'ready' => true };
        return new Map<String, Object>{
            'ready' => false,
            'fileCount' => manifest(signer.Signature_Request__r).size(),
            'maxBytes' => DocGenSignaturePreparationController.MAX_PDF_BYTES,
            'maxPages' => MAX_PAGES
        };
    }

    /** One pinned source file (0-based index), as base64. Only the files on this request. */
    public static Map<String, Object> source(String token, Integer index) {
        DocGen_Signer__c signer = assembler(token, false, true);
        if (!isPending(signer.Signature_Request__r))
            throw new DocGenException('This document is already prepared. Reload the page.');
        List<Map<String, Object>> files = manifest(signer.Signature_Request__r);
        if (index == null || index < 0 || index >= files.size())
            throw new DocGenException('Invalid file.');
        ContentVersion file = pinnedFile(files[index]);
        return new Map<String, Object>{
            'index' => index,
            'title' => file.Title,
            'base64' => EncodingUtil.base64Encode(file.VersionData)
        };
    }

    /**
     * Saves the signing document. layoutJson is {"pages":[{x,y,width,height,rotation}...],
     * "files":[{pageStart,pageEnd}...]} as the browser measured it. base64Pdf is the combined
     * PDF, or blank for one file (the server copies the pinned file itself). Safe to call twice.
     */
    public static Map<String, Object> save(String token, String base64Pdf, String layoutJson) {
        DocGen_Signer__c signer = assembler(token, true, true);
        DocGen_Signature_Request__c request = signer.Signature_Request__r;
        if (!isPending(request))
            return new Map<String, Object>{ 'ready' => true };

        List<Map<String, Object>> files = manifest(request);
        Layout layout = parseLayout(layoutJson, files.size());
        Blob bytes;
        if (files.size() == 1) {
            if (String.isNotBlank(base64Pdf))
                throw new DocGenException('This document could not be prepared. Reload the page.');
            bytes = pinnedFile(files[0]).VersionData;
        } else {
            bytes = decodePdf(base64Pdf);
        }

        List<DocGen_Signature_Placement__c> placements = resolvePlacements(request.Id, layout);
        DocGenFlsGuard.guestAssertUpdateable(
            placements,
            new Set<String>{ 'Document_Index__c', 'PDF_Page__c', 'PDF_X__c', 'PDF_Y__c', 'PDF_Rotation__c' }
        );
        /* code-analyzer-suppress ApexFlsViolation, DatabaseOperationsMustUseWithSharing */
        Database.update(placements, AccessLevel.SYSTEM_MODE);

        ContentVersion original = new ContentVersion(
            Title = (String.isBlank(request.Document_Title_Format__c) ? 'Document' : request.Document_Title_Format__c)
                    .left(240) + ' - Original',
            PathOnClient = 'original.pdf',
            VersionData = bytes
        );
        DocGenFlsGuard.guestAssertCreateable(original, new Set<String>{ 'Title', 'PathOnClient', 'VersionData' });
        /* code-analyzer-suppress ApexFlsViolation, DatabaseOperationsMustUseWithSharing */
        Database.insert(original, AccessLevel.SYSTEM_MODE);
        original = [SELECT Id, ContentDocumentId FROM ContentVersion WHERE Id = :original.Id WITH SYSTEM_MODE];

        for (Integer i = 0; i < files.size(); i++) {
            files[i].put('pageStart', layout.starts[i]);
            files[i].put('pageEnd', layout.ends[i]);
        }
        DocGen_Signature_Request__c ready = new DocGen_Signature_Request__c(
            Id = request.Id,
            Original_Document_CV_Id__c = original.Id,
            Original_Content_Document_Id__c = original.ContentDocumentId,
            Source_Document_Id__c = original.Id,
            Snapshot_Hash__c = EncodingUtil.convertToHex(Crypto.generateDigest('SHA-256', bytes)),
            Source_Files_Manifest__c = JSON.serialize(files)
        );
        DocGenFlsGuard.guestAssertUpdateable(
            ready,
            new Set<String>{
                'Original_Document_CV_Id__c',
                'Original_Content_Document_Id__c',
                'Source_Document_Id__c',
                'Snapshot_Hash__c',
                'Source_Files_Manifest__c'
            }
        );
        /* code-analyzer-suppress ApexFlsViolation, DatabaseOperationsMustUseWithSharing */
        Database.update(ready, AccessLevel.SYSTEM_MODE);
        return new Map<String, Object>{ 'ready' => true };
    }

    public class Layout {
        public List<Map<String, Object>> pages = new List<Map<String, Object>>();
        public List<Integer> starts = new List<Integer>();
        public List<Integer> ends = new List<Integer>();
    }

    @TestVisible
    private static Layout parseLayout(String layoutJson, Integer fileCount) {
        Map<String, Object> data;
        try {
            data = (Map<String, Object>) JSON.deserializeUntyped(layoutJson);
        } catch (Exception ex) {
            throw new DocGenException('This document could not be prepared. Reload the page.');
        }
        if (
            data == null ||
            !(data.get('pages') instanceof List<Object>) ||
            !(data.get('files') instanceof List<Object>)
        )
            throw new DocGenException('This document could not be prepared. Reload the page.');
        Layout layout = new Layout();
        for (Object entry : (List<Object>) data.get('pages')) {
            Map<String, Object> page = (Map<String, Object>) entry;
            Decimal width = number(page, 'width'), height = number(page, 'height');
            number(page, 'x');
            number(page, 'y');
            Decimal rotation = number(page, 'rotation');
            if (
                width <= 0 ||
                height <= 0 ||
                width > 20000 ||
                height > 20000 ||
                rotation != rotation.setScale(0) ||
                !new Set<Integer>{ 0, 90, 180, 270 }.contains(rotation.intValue())
            )
                throw new DocGenException('This PDF has a page size Portwood cannot sign.');
            layout.pages.add(page);
        }
        if (layout.pages.isEmpty() || layout.pages.size() > MAX_PAGES)
            throw new DocGenException('The document can have at most ' + MAX_PAGES + ' pages.');
        List<Object> ranges = (List<Object>) data.get('files');
        if (ranges.size() != fileCount)
            throw new DocGenException('This document could not be prepared. Reload the page.');
        Integer expected = 1;
        for (Object entry : ranges) {
            Map<String, Object> range = (Map<String, Object>) entry;
            Integer pageStart = number(range, 'pageStart').intValue(), pageEnd = number(range, 'pageEnd').intValue();
            if (pageStart != expected || pageEnd < pageStart)
                throw new DocGenException('This document could not be prepared. Reload the page.');
            layout.starts.add(pageStart);
            layout.ends.add(pageEnd);
            expected = pageEnd + 1;
        }
        if (expected - 1 != layout.pages.size())
            throw new DocGenException('This document could not be prepared. Reload the page.');
        return layout;
    }

    /** Final positions for every field; the message names the field the sender has to fix. */
    @TestVisible
    private static List<DocGen_Signature_Placement__c> resolvePlacements(Id requestId, Layout layout) {
        DocGenFlsGuard.guestAssertAccessible(
            DocGen_Signature_Placement__c.sObjectType,
            new Set<String>{
                'Signature_Request__c',
                'Sequence_Order__c',
                'Document_Index__c',
                'PDF_Page__c',
                'PDF_X__c',
                'PDF_Y__c',
                'PDF_Width__c',
                'PDF_Height__c'
            }
        );
        /* code-analyzer-suppress ApexFlsViolation, DatabaseOperationsMustUseWithSharing */
        List<DocGen_Signature_Placement__c> rows = [
            SELECT
                Id,
                Sequence_Order__c,
                Document_Index__c,
                PDF_Page__c,
                PDF_X__c,
                PDF_Y__c,
                PDF_Width__c,
                PDF_Height__c
            FROM DocGen_Signature_Placement__c
            WHERE Signature_Request__c = :requestId
            WITH SYSTEM_MODE
            ORDER BY Sequence_Order__c
        ];
        Integer defaults = 0;
        for (DocGen_Signature_Placement__c row : rows) {
            Integer fileNumber = row.Document_Index__c == null ? 0 : row.Document_Index__c.intValue();
            Integer first = 1, last = layout.pages.size();
            if (fileNumber > 0) {
                if (fileNumber > layout.starts.size())
                    throw fieldError(row, 'its file is not in this document');
                first = layout.starts[fileNumber - 1];
                last = layout.ends[fileNumber - 1];
            }
            Integer page = row.PDF_Page__c == null ? last : first + row.PDF_Page__c.intValue() - 1;
            if (page > last)
                throw fieldError(
                    row,
                    'it is on page ' + row.PDF_Page__c.intValue() + ', but there are only ' + (last - first + 1)
                );
            Map<String, Object> geometry = layout.pages[page - 1];
            Decimal left = number(geometry, 'x'), bottom = number(geometry, 'y');
            Decimal pageWidth = number(geometry, 'width'), pageHeight = number(geometry, 'height');
            Decimal x, y;
            if (row.PDF_X__c == null) {
                // A signer with no Signature field: bottom of the page, two per row.
                row.PDF_Width__c = Math.min(row.PDF_Width__c, ((pageWidth - DEFAULT_MARGIN * 2 - DEFAULT_GAP) / 2));
                Integer column = Math.mod(defaults, 2), line = defaults / 2;
                x = DEFAULT_MARGIN + column * (row.PDF_Width__c + DEFAULT_GAP);
                y = DEFAULT_MARGIN + line * (row.PDF_Height__c + DEFAULT_GAP);
                defaults++;
            } else {
                x = row.PDF_X__c;
                y = row.PDF_Y__c;
            }
            if (
                row.PDF_Width__c < 8 ||
                x + row.PDF_Width__c >
                pageWidth + 0.1 ||
                y + row.PDF_Height__c >
                pageHeight + 0.1
            )
                throw fieldError(row, 'it does not fit on page ' + page);
            row.PDF_X__c = left + x;
            row.PDF_Y__c = bottom + y;
            row.PDF_Page__c = page;
            row.Document_Index__c = 0;
            row.PDF_Rotation__c = number(geometry, 'rotation');
        }
        return rows;
    }

    private static DocGenException fieldError(DocGen_Signature_Placement__c row, String why) {
        return new DocGenException(
            'This document cannot be prepared for signing: field ' +
                row.Sequence_Order__c.intValue() +
                ' from the sender\'s Flow is placed wrongly (' +
                why +
                '). Ask the sender to correct it and send the request again.'
        );
    }

    private static Blob decodePdf(String base64Pdf) {
        Integer maxBytes = DocGenSignaturePreparationController.MAX_PDF_BYTES;
        if (
            String.isBlank(base64Pdf) ||
            base64Pdf.length() > ((maxBytes + 2) / 3) * 4 ||
            !base64Pdf.startsWith('JVBERi0')
        )
            throw new DocGenException('The combined document is larger than 2 MB or is not a PDF.');
        Blob bytes;
        try {
            bytes = EncodingUtil.base64Decode(base64Pdf);
        } catch (Exception ex) {
            throw new DocGenException('The combined document could not be read. Reload the page.');
        }
        if (bytes.size() > maxBytes)
            throw new DocGenException('The combined document is larger than 2 MB.');
        return bytes;
    }

    private static DocGen_Signature_Request__c request(Id requestId) {
        DocGenFlsGuard.guestAssertAccessible(DocGen_Signature_Request__c.sObjectType, requestFields());
        /* code-analyzer-suppress ApexFlsViolation, DatabaseOperationsMustUseWithSharing */
        return [
            SELECT
                Id,
                Status__c,
                Template__c,
                Original_Document_CV_Id__c,
                Source_Files_Manifest__c,
                Document_Title_Format__c,
                Expires_At__c,
                Require_Email_Verification__c
            FROM DocGen_Signature_Request__c
            WHERE Id = :requestId
            WITH SYSTEM_MODE
            LIMIT 1
        ];
    }

    private static DocGen_Signature_Request__c lockedRequest(Id requestId) {
        DocGenFlsGuard.guestAssertAccessible(DocGen_Signature_Request__c.sObjectType, requestFields());
        // SFGE also reports the FOR UPDATE keyword as a field named UPDATE.
        /* code-analyzer-suppress ApexFlsViolation, DatabaseOperationsMustUseWithSharing */
        return [
            SELECT
                Id,
                Status__c,
                Template__c,
                Original_Document_CV_Id__c,
                Source_Files_Manifest__c,
                Document_Title_Format__c,
                Expires_At__c,
                Require_Email_Verification__c
            FROM DocGen_Signature_Request__c
            WHERE Id = :requestId
            WITH SYSTEM_MODE
            LIMIT 1
            FOR UPDATE
        ];
    }

    private static Set<String> requestFields() {
        return new Set<String>{
            'Status__c',
            'Template__c',
            'Original_Document_CV_Id__c',
            'Source_Files_Manifest__c',
            'Document_Title_Format__c',
            'Expires_At__c',
            'Require_Email_Verification__c'
        };
    }

    private static List<Map<String, Object>> manifest(DocGen_Signature_Request__c request) {
        List<Map<String, Object>> files = new List<Map<String, Object>>();
        try {
            for (Object entry : (List<Object>) JSON.deserializeUntyped(request.Source_Files_Manifest__c))
                files.add((Map<String, Object>) entry);
        } catch (Exception ex) {
            files.clear();
        }
        if (files.isEmpty() || files.size() > DocGenSignaturePreparationController.MAX_COMBINED_FILES)
            throw new DocGenException('This signature request has no documents. Contact the sender.');
        return files;
    }

    /** The exact version Flow sent, unchanged since (checksum). */
    private static ContentVersion pinnedFile(Map<String, Object> entry) {
        Id versionId;
        try {
            versionId = Id.valueOf(String.valueOf(entry.get('contentVersionId')));
        } catch (Exception ex) {
            throw new DocGenException('This signature request has no documents. Contact the sender.');
        }
        DocGenFlsGuard.guestAssertAccessible(
            ContentVersion.sObjectType,
            new Set<String>{ 'Title', 'ContentSize', 'Checksum', 'VersionData' }
        );
        /* code-analyzer-suppress ApexFlsViolation, DatabaseOperationsMustUseWithSharing */
        List<ContentVersion> rows = [
            SELECT Id, Title, ContentSize, Checksum, VersionData
            FROM ContentVersion
            WHERE Id = :versionId
            WITH SYSTEM_MODE
            LIMIT 1
        ]; // NOPMD ApexCRUDViolation - token-bound read of a file pinned on this request
        if (
            rows.isEmpty() ||
            rows[0].ContentSize > DocGenSignaturePreparationController.MAX_PDF_BYTES ||
            (entry.get('checksum') != null &&
            rows[0].Checksum != String.valueOf(entry.get('checksum')))
        )
            throw new DocGenException('A document in this request is no longer available. Contact the sender.');
        return rows[0];
    }

    private static Decimal number(Map<String, Object> data, String key) {
        try {
            return Decimal.valueOf(String.valueOf(data.get(key)));
        } catch (Exception ex) {
            throw new DocGenException('This document could not be prepared. Reload the page.');
        }
    }
}
