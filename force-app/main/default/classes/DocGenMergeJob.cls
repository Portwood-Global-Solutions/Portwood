/**
 * Queueable that assembles HTML snippets into a single merged PDF.
 * Chained from DocGenBatch.finish() when merge mode is enabled.
 *
 * Flow:
 * 1. Reads all HTML snippet CVs by title prefix (ordered by sequence)
 * 2. Concatenates with page breaks
 * 3. Calls Blob.toPdf() ONCE
 * 4. Saves the merged PDF as a ContentVersion linked to the Job
 * 5. Cleans up the snippet CVs
 * 6. Sends a bell/push notification to the job submitter
 */
public with sharing class DocGenMergeJob implements Queueable {
    private Id jobId;

    /**
     * Constructs a merge job for the specified bulk generation job.
     * @param jobId The DocGen_Job__c record ID containing HTML snippets to merge
     */
    public DocGenMergeJob(Id jobId) {
        this.jobId = jobId;
    }

    /**
     * Assembles all HTML snippets into a single merged PDF, saves it, and cleans up.
     * @param ctx The queueable context provided by the platform
     */
    public void execute(QueueableContext ctx) {
        System.attachFinalizer(new DocGenMergeJobFinalizer(this.jobId));
        try {
            // Get job + template details (template type drives the merge strategy)
            // v2.0.1 — per-field FLS enforcement on SOQL reads (see DocGenFlsGuard).
            DocGenFlsGuard.assertAccessible(
                DocGen_Job__c.sObjectType,
                new Set<String>{
                    'Label__c',
                    'Name',
                    'Success_Count__c',
                    'Error_Count__c',
                    'Error_Log__c',
                    'Total_Records__c',
                    'Template__c',
                    'Duplex_Padding__c'
                }
            );
            DocGen_Job__c job = [
                SELECT
                    Label__c,
                    Name,
                    CreatedById,
                    Success_Count__c,
                    Error_Count__c,
                    Error_Log__c,
                    Total_Records__c,
                    Duplex_Padding__c,
                    Template__r.Type__c
                FROM DocGen_Job__c
                WHERE Id = :jobId
                WITH SYSTEM_MODE
                LIMIT 1
            ];

            // Duplex padding (#382): the batch saved a PDF per record, not HTML
            // snippets. Stitch them in Apex with DocGenPdfMerger, padding any
            // odd-length document with a blank page. Falls through to the
            // historical HTML-concatenation merge for every non-duplex job.
            if (job.Duplex_Padding__c == true || hasPdfParts()) {
                mergeDuplexParts(job);
                return;
            }

            // Read all HTML snippets in order
            String prefix = 'docgen_merge_' + jobId + '_';
            List<ContentVersion> snippets = [
                SELECT VersionData, ContentDocumentId
                FROM ContentVersion
                WHERE Title LIKE :(prefix + '%')
                WITH USER_MODE
                ORDER BY Title
            ];

            if (snippets.isEmpty()) {
                saveMergeResult(job, 0, null);
                return;
            }

            Boolean isHtmlTemplate = job.Template__r != null && DocGenService.isHtmlBacked(job.Template__r.Type__c);

            // Concatenate snippets. For DOCX-source snippets, naive concat of
            // full HTML documents works (Flying Saucer tolerates nested <html>
            // up to a few docs). For HTML-source snippets, each snippet is 10+ KB
            // of full <html>/<head>/<body> and Flying Saucer aborts render after
            // ~10 documents — causing the "blank pages / most records missing"
            // issue. So for HTML templates we strip wrappers per-snippet and
            // concatenate only body content + deduped styles, then wrap once.
            String fullHtml;
            Set<Id> docIdsToDelete = new Set<Id>();
            Integer snippetCount = snippets.size();
            if (isHtmlTemplate) {
                String combinedStyles = '';
                String combinedBody = '';
                Set<String> seenStyles = new Set<String>();
                for (Integer i = 0; i < snippets.size(); i++) {
                    docIdsToDelete.add(snippets[i].ContentDocumentId);
                    String raw = snippets[i].VersionData.toString();
                    String styles = DocGenService.extractHtmlStyleBlocks(raw);
                    String body = DocGenService.extractHtmlBodyContent(raw);
                    if (String.isNotBlank(styles) && !seenStyles.contains(styles)) {
                        combinedStyles += styles + '\n';
                        seenStyles.add(styles);
                    }
                    if (i > 0) {
                        combinedBody += '<div style="page-break-before:always"></div>';
                    }
                    combinedBody += body;
                }
                fullHtml =
                    '<html><head><meta charset="utf-8"/><style>' +
                    combinedStyles +
                    '</style></head><body>' +
                    combinedBody +
                    '</body></html>';
            } else {
                fullHtml = '';
                for (Integer i = 0; i < snippets.size(); i++) {
                    if (i > 0) {
                        fullHtml += '<div style="page-break-before:always"></div>';
                    }
                    fullHtml += snippets[i].VersionData.toString();
                    docIdsToDelete.add(snippets[i].ContentDocumentId);
                }
            }
            snippets = null; // free heap before Blob.toPdf

            // Render one merged PDF
            Blob pdfBlob = Blob.toPdf(fullHtml);
            String fileName = String.isNotBlank(job.Label__c) ? job.Label__c : 'Bulk Generation ' + job.Name;

            // Save merged PDF linked to the Job record
            ContentVersion pdfCv = new ContentVersion(
                Title = fileName,
                PathOnClient = fileName + '.pdf',
                VersionData = pdfBlob,
                IsMajorVersion = true,
                FirstPublishLocationId = jobId
            );
            SObjectAccessDecision cvDec = Security.stripInaccessible(
                AccessType.CREATABLE,
                new List<ContentVersion>{ pdfCv }
            );
            insert cvDec.getRecords(); // NOPMD ApexCRUDViolation — FLS enforced by stripInaccessible
            pdfCv.Id = cvDec.getRecords()[0].Id;

            // Update Job with merged PDF CV Id
            saveMergeResult(job, snippetCount, pdfCv.Id);

            // Clean up HTML snippets
            List<ContentDocument> docsToDelete = new List<ContentDocument>();
            for (Id docId : docIdsToDelete) {
                docsToDelete.add(new ContentDocument(Id = docId));
            }
            if (Schema.sObjectType.ContentDocument.isDeletable()) {
                delete docsToDelete; // NOPMD ApexCRUDViolation — CRUD checked above
            }

            // Send bell + push notification to the job submitter
            sendCompletionNotification(job, fileName, snippetCount);
        } catch (Exception e) {
            updateMergeFailure(jobId, describeMergeFailure(e.getMessage()), 'Completed with Errors');
        }
    }

    /**
     * Duplex-padding merge (#382). Reads the per-record PDF parts saved by
     * DocGenBatch, hands them to DocGenPdfMerger with the job's padding mode, and
     * saves the result as Merged_PDF_CV__c — same delivery as the HTML path.
     */
    // #555 — DocGenBatch also saves PDF parts (unpadded) when the template has PDF attachments.
    private Boolean hasPdfParts() {
        return [
                SELECT COUNT()
                FROM ContentVersion
                WHERE Title LIKE :('docgen_pdfpart_' + jobId + '_%')
                WITH USER_MODE
            ] > 0;
    }

    private void mergeDuplexParts(DocGen_Job__c job) {
        // IDs only — never `SELECT VersionData` for every part at once: the LOB
        // query itself heap-crashes past ~400 parts. DocGenPdfMerger loads each
        // blob by Id inside its streaming loop and releases it (#382).
        List<ContentVersion> parts = [
            SELECT Id, ContentDocumentId
            FROM ContentVersion
            WHERE Title LIKE :('docgen_pdfpart_' + jobId + '_%')
            WITH USER_MODE
            ORDER BY Title
        ];
        if (parts.isEmpty()) {
            saveMergeResult(job, 0, null);
            return;
        }

        List<Id> partIds = new List<Id>();
        Set<Id> docIdsToDelete = new Set<Id>();
        for (ContentVersion cv : parts) {
            partIds.add(cv.Id);
            docIdsToDelete.add(cv.ContentDocumentId);
        }
        Integer partCount = parts.size();
        parts = null;

        // Sweep any HTML snippets too, in case a job predates the DocGenBatch
        // guard that stops "Combined + Individual" writing them under duplex.
        for (ContentVersion snip : [
            SELECT ContentDocumentId
            FROM ContentVersion
            WHERE Title LIKE :('docgen_merge_' + jobId + '_%')
            WITH USER_MODE
        ]) {
            docIdsToDelete.add(snip.ContentDocumentId);
        }

        Blob merged = DocGenPdfMerger.mergePdfCvs(partIds, job.Duplex_Padding__c == true);

        String fileName = String.isNotBlank(job.Label__c) ? job.Label__c : 'Bulk Generation ' + job.Name;
        ContentVersion pdfCv = new ContentVersion(
            Title = fileName,
            PathOnClient = fileName + '.pdf',
            VersionData = merged,
            IsMajorVersion = true,
            FirstPublishLocationId = jobId
        );
        SObjectAccessDecision cvDec = Security.stripInaccessible(
            AccessType.CREATABLE,
            new List<ContentVersion>{ pdfCv }
        );
        insert cvDec.getRecords(); // NOPMD ApexCRUDViolation — FLS enforced by stripInaccessible
        pdfCv.Id = cvDec.getRecords()[0].Id;

        saveMergeResult(job, partCount, pdfCv.Id);

        List<ContentDocument> docsToDelete = new List<ContentDocument>();
        for (Id docId : docIdsToDelete) {
            docsToDelete.add(new ContentDocument(Id = docId));
        }
        if (Schema.sObjectType.ContentDocument.isDeletable()) {
            delete docsToDelete; // NOPMD ApexCRUDViolation — CRUD checked above
        }

        sendCompletionNotification(job, fileName, partCount);
    }

    private void saveMergeResult(DocGen_Job__c job, Integer inputCount, Id pdfVersionId) {
        Integer expected = job.Total_Records__c == null ? 0 : job.Total_Records__c.intValue();
        Integer previousSuccess = job.Success_Count__c == null ? 0 : job.Success_Count__c.intValue();
        Integer previousErrors = job.Error_Count__c == null ? 0 : job.Error_Count__c.intValue();
        Integer failures = Math.max(previousErrors, expected - inputCount);
        String details = job.Error_Log__c;
        if (inputCount < expected || inputCount < previousSuccess) {
            details = prependError(
                'The combined PDF received ' +
                    inputCount +
                    ' of ' +
                    Math.max(expected, previousSuccess) +
                    ' expected documents.',
                details
            );
        }
        Boolean incomplete = failures > 0 || String.isNotBlank(details);
        job.Status__c = incomplete ? (inputCount == 0 ? 'Failed' : 'Completed with Errors') : 'Completed';
        job.Success_Count__c = inputCount;
        job.Error_Count__c = failures;
        job.Error_Log__c = details;
        update new DocGen_Job__c(
            Id = job.Id,
            Status__c = job.Status__c,
            Success_Count__c = inputCount,
            Error_Count__c = failures,
            Error_Log__c = details,
            Merged_PDF_CV__c = pdfVersionId
        ); // NOPMD ApexCRUDViolation — package-internal; CRUD controlled by permission sets
    }

    public static String prependError(String reason, String previous) {
        if (String.isBlank(reason)) {
            return previous;
        }
        return String.isBlank(previous) ? reason : (reason + '\n' + previous).abbreviate(32000);
    }

    private static void updateMergeFailure(Id jobId, String reason, String status) {
        List<DocGen_Job__c> jobs = [
            SELECT Error_Log__c
            FROM DocGen_Job__c
            WHERE Id = :jobId
            WITH SYSTEM_MODE
        ];
        if (!jobs.isEmpty()) {
            update new DocGen_Job__c(
                Id = jobId,
                Status__c = status,
                Error_Log__c = prependError(reason, jobs[0].Error_Log__c)
            ); // NOPMD ApexCRUDViolation — package-internal; CRUD controlled by permission sets
        }
    }

    private void sendCompletionNotification(DocGen_Job__c job, String fileName, Integer documentCount) {
        try {
            // Look up the custom notification type
            // v2.0.1 — per-field FLS enforcement on SOQL reads (see DocGenFlsGuard).
            // Only Id selected — empty allowlist enforces object-level access only.
            DocGenFlsGuard.assertAccessible(CustomNotificationType.sObjectType, new Set<String>());
            List<CustomNotificationType> types = [
                SELECT Id
                FROM CustomNotificationType
                WHERE DeveloperName = 'DocGen_Job_Complete'
                WITH SYSTEM_MODE
                LIMIT 1
            ];
            if (types.isEmpty()) {
                return;
            }

            Messaging.CustomNotification notification = new Messaging.CustomNotification();
            notification.setNotificationTypeId(types[0].Id);
            notification.setTargetId(jobId);
            notification.setTitle(
                'Portwood: ' + fileName + (job.Status__c == 'Completed' ? ' is ready' : ' is incomplete')
            );
            notification.setBody(documentCount + ' record documents merged. Tap to view the job.');
            notification.send(new Set<String>{ job.CreatedById });
        } catch (Exception e) {
            // Intentionally swallowed — notification failure is non-fatal
            String noop = e.getMessage(); // NOPMD UnusedLocalVariable — satisfies EmptyCatchBlock rule
        }
    }

    public with sharing class DocGenMergeJobFinalizer implements Finalizer {
        private Id jobId;
        public DocGenMergeJobFinalizer(Id jobId) {
            this.jobId = jobId;
        }
        public void execute(FinalizerContext ctx) {
            if (ctx.getResult() != ParentJobResult.UNHANDLED_EXCEPTION) {
                return;
            }
            // Heap / CPU LimitExceptions during the merge are uncatchable, so the
            // job's own try/catch never runs — the reason only lands here. Surface
            // it on Error_Log__c instead of leaving a bare "Failed" (#382).
            String reason = '';
            try {
                Exception e = ctx.getException();
                reason = DocGenMergeJob.describeMergeFailure((e == null) ? '' : String.valueOf(e.getMessage()));
            } catch (Exception ignored) {
                reason = '';
            }
            try {
                DocGenMergeJob.updateMergeFailure(jobId, reason, 'Failed');
            } catch (Exception e) {
                // Intentionally swallowed — best-effort; job record may not exist
                String noop = e.getMessage(); // NOPMD UnusedLocalVariable — satisfies EmptyCatchBlock rule
            }
        }
    }

    /**
     * Turns an uncatchable-limit message into a job-owner-friendly Error_Log__c
     * line. A heap/CPU/SOQL exhaustion during assembly means the packet was too big
     * for one job; anything else is passed through abbreviated. Returns '' when
     * there is nothing useful to say. On the outer class (inner classes cannot hold
     * static members) and @TestVisible — a FinalizerContext cannot be built in a
     * test, so the message logic is exercised directly.
     */
    @TestVisible
    private static String describeMergeFailure(String exceptionMessage) {
        String m = (exceptionMessage == null) ? '' : exceptionMessage;
        if (m.containsIgnoreCase('heap') || m.containsIgnoreCase('CPU') || m.containsIgnoreCase('SOQL')) {
            return 'The combined PDF was too large to assemble in one job. ' +
                'Run this as Individual Files, or split it with a tighter filter. (' +
                m.abbreviate(120) +
                ')';
        }
        if (String.isNotBlank(m)) {
            return 'Merge failed: ' + m.abbreviate(180);
        }
        return '';
    }
}
