/**
 * Renders the frozen selection in bounded scopes and commits each group with its exact File versions.
 *
 * #759: Database.RaisesPlatformEvents — a block stopped by an error Apex can't catch (a CPU or
 * heap LimitException) rolls back everything it wrote, so the block itself can't log why.
 * The platform publishes a BatchApexErrorEvent carrying the block Id instead, and
 * DocGenBatchFailureLog writes the real error and the block's record Ids to its log.
 */
public with sharing class DocGenBrowserPdfBatch implements Database.Batchable<SObject>, Database.Stateful, Database.RaisesPlatformEvents {
    // Test-only: stop execute() with an exception no source handler catches, the way a
    // heap LimitException does, so tests can drive the BatchApexErrorEvent path (#759).
    @TestVisible
    private static Boolean failBlockForTest = false;

    private final Id jobId;
    private Id templateId;
    private String baseObject;
    private String queryConfig;
    private String outputFormat;
    private Boolean hasChartTags;
    // #740 — also deliver each PDF to its record and the job's Files.
    private Boolean keepIndividualFiles = false;
    private Integer total;
    private Integer successes = 0;
    private Integer failures = 0;
    private static final Integer MAX_STAGED_BYTES = 1536000;

    public DocGenBrowserPdfBatch(Id jobId) {
        this.jobId = jobId;
    }

    public Database.QueryLocator start(Database.BatchableContext context) {
        String batchId = String.valueOf(context.getJobId());
        Id userId = UserInfo.getUserId();
        /* code-analyzer-suppress ApexFlsViolation */
        List<DocGen_Job__c> jobs = [
            SELECT
                Template__c,
                Template__r.Base_Object_API__c,
                Template__r.Query_Config__c,
                Template__r.Type__c,
                Template__r.Output_Format__c,
                Total_Records__c,
                Keep_Individual_Files__c
            FROM DocGen_Job__c
            WHERE
                Id = :jobId
                AND Browser_Merge__c = TRUE
                AND Browser_Batch_Id__c = :batchId
                AND Status__c = 'Processing'
                AND OwnerId = :userId
                AND CreatedById = :userId
            WITH SYSTEM_MODE
        ];
        if (jobs.isEmpty()) {
            throw new DocGenException('The frozen job is unavailable to the original owner.');
        }
        DocGen_Job__c job = jobs[0];
        templateId = job.Template__c;
        baseObject = job.Template__r.Base_Object_API__c;
        queryConfig = job.Template__r.Query_Config__c;
        outputFormat = DocGenBrowserPdf.isWordOutput(job.Template__r.Type__c, job.Template__r.Output_Format__c)
            ? 'Word'
            : 'PDF';
        total = DocGenBrowserPdf.count(job.Total_Records__c);
        keepIndividualFiles = job.Keep_Individual_Files__c == true;
        successes = countSaved();
        try {
            hasChartTags = DocGenChartImageController.hasChartTags(templateId);
        } catch (Exception e) {
            hasChartTags = false;
        }
        /* code-analyzer-suppress ApexFlsViolation */
        return Database.getQueryLocator(
            [
                SELECT Id
                FROM DocGen_Browser_Pdf_Block__c
                WHERE Job__c = :jobId AND Complete__c = FALSE
                WITH SYSTEM_MODE
            ]
        );
    }

    public void execute(Database.BatchableContext context, List<SObject> scope) {
        // Cancelled (DocGenJobCancel) but the abort did not land: stop at this chunk.
        if (DocGenJobCancel.isCancelled(jobId)) {
            if (context != null) {
                DocGenJobCancel.abortQuietly(String.valueOf(context.getJobId()));
            }
            DocGenJobCleanup.start(jobId);
            return;
        }
        if (Test.isRunningTest() && failBlockForTest) {
            throw new DocGenException('Test: block stopped before any source was logged');
        }
        for (SObject row : scope) {
            renderBlock(row.Id);
        }
        updateJob(new DocGen_Job__c(Id = jobId, Success_Count__c = successes, Error_Count__c = failures));
        // Cancelled while this chunk was rendering: delete the PDFs it just saved too.
        if (DocGenJobCancel.isCancelled(jobId)) {
            DocGenJobCleanup.start(jobId);
        }
    }

    private void renderBlock(Id blockId) {
        /* code-analyzer-suppress ApexFlsViolation */
        DocGen_Browser_Pdf_Block__c block = [
            SELECT Id, First_Ordinal__c, Source_Ids__c, Version_Ids__c, Success_Count__c, Complete__c
            FROM DocGen_Browser_Pdf_Block__c
            WHERE Id = :blockId AND Job__c = :jobId
            WITH SYSTEM_MODE
            FOR UPDATE
        ];
        if (block.Complete__c) {
            return;
        }
        List<Id> sources = (List<Id>) JSON.deserialize(block.Source_Ids__c, List<Id>.class);
        List<Id> pins = new List<Id>();
        if (String.isNotBlank(block.Version_Ids__c)) {
            pins = (List<Id>) JSON.deserialize(block.Version_Ids__c, List<Id>.class);
        } else {
            for (Id source : sources) {
                pins.add(null);
            }
        }
        if (pins.size() != sources.size() || sources.size() > DocGenBrowserPdf.MAX_BLOCK_SIZE) {
            throw new DocGenException('The frozen PDF source block is invalid.');
        }

        Set<Id> pendingSources = new Set<Id>();
        for (Integer index = 0; index < sources.size(); index++) {
            if (pins[index] == null) {
                pendingSources.add(sources[index]);
            }
        }
        Set<Id> readableIds = readableSourceIds(pendingSources);
        Map<Id, Map<String, Object>> prefetched = prefetch(readableIds);
        List<String> errors = new List<String>();
        List<ContentVersion> files = new List<ContentVersion>();
        List<Integer> indexes = new List<Integer>();
        Integer stagedBytes = 0;
        Integer firstOrdinal = block.First_Ordinal__c.intValue();

        for (Integer index = 0; index < sources.size(); index++) {
            if (pins[index] != null) {
                continue;
            }
            Id source = sources[index];
            if (!readableIds.contains(source)) {
                errors.add(sourceLabel(firstOrdinal + index, source) + ': record access is unavailable.');
                continue;
            }
            if (!renderHeadroom()) {
                errors.add(sourceLabel(firstOrdinal + index, source) + ': transaction capacity was reached.');
                continue;
            }
            try {
                ContentVersion file = renderFile(source, firstOrdinal + index, prefetched.get(source));
                if (file.VersionData.size() > DocGenBrowserPdf.MAX_SOURCE_BYTES) {
                    errors.add(
                        sourceLabel(firstOrdinal + index, source) +
                            ': ' +
                            (outputFormat == 'Word' ? 'DOCX' : 'PDF') +
                            ' exceeds the 5.5 MiB per-source limit for browser downloads.'
                    );
                    continue;
                }
                files.add(file);
                indexes.add(index);
                stagedBytes += file.VersionData.size();
                if (stagedBytes >= MAX_STAGED_BYTES) {
                    saveFiles(files, indexes, pins, sources, firstOrdinal, errors);
                    stagedBytes = 0;
                }
            } catch (Exception e) {
                errors.add(
                    sourceLabel(firstOrdinal + index, source) +
                        ': ' +
                        (outputFormat == 'Word' ? 'Word' : 'PDF') +
                        ' rendering failed.'
                );
            }
        }
        saveFiles(files, indexes, pins, sources, firstOrdinal, errors);

        Integer completed = 0;
        for (Id pin : pins) {
            if (pin != null) {
                completed++;
            }
        }
        successes += completed - DocGenBrowserPdf.count(block.Success_Count__c);
        failures += sources.size() - completed;
        block.Success_Count__c = completed;
        block.Version_Ids__c = JSON.serialize(pins);
        block.Complete__c = completed == sources.size();
        block.Error_Log__c = String.join(errors, '\n').left(8192);
        // These block rows are internal. Access is tied to the verified batch, never to a client ID.
        /* code-analyzer-suppress ApexFlsViolation */
        Database.update(block, AccessLevel.SYSTEM_MODE);
    }

    private Set<Id> readableSourceIds(Set<Id> requested) {
        SObjectType sourceType = Schema.getGlobalDescribe().get(baseObject);
        if (sourceType == null || !sourceType.getDescribe().isAccessible()) {
            return new Set<Id>();
        }
        Set<Id> readable = new Set<Id>();
        String query = 'SELECT Id FROM ' + sourceType.getDescribe().getName() + ' WHERE Id IN :requested';
        for (SObject source : Database.query(query, AccessLevel.USER_MODE)) {
            readable.add(source.Id);
        }
        return readable;
    }

    private Map<Id, Map<String, Object>> prefetch(Set<Id> sources) {
        if (!sources.isEmpty() && DocGenDataRetriever.getConfigVersion(queryConfig) == 3) {
            try {
                Map<String, Object> config = (Map<String, Object>) JSON.deserializeUntyped(queryConfig);
                Map<Id, Map<String, Object>> data = DocGenDataRetriever.getRecordDataV3Bulk(sources, config);
                for (Map<String, Object> recordData : data.values()) {
                    DocGenController.resolveRichTextImages(recordData);
                }
                return data;
            } catch (Exception e) {
                return new Map<Id, Map<String, Object>>();
            }
        }
        return new Map<Id, Map<String, Object>>();
    }

    private ContentVersion renderFile(Id recordId, Integer ordinal, Map<String, Object> recordData) {
        List<Id> chartIds;
        try {
            if (hasChartTags == true) {
                Map<String, String> chartImages = DocGenChartImageController.prepareChartImagesServerSide(
                    templateId,
                    recordId
                );
                if (!chartImages.isEmpty()) {
                    chartIds = DocGenChartImageController.chartCvIdsFrom(chartImages);
                    DocGenService.beginChartContext(chartImages);
                }
            }
            Boolean isWord = outputFormat == 'Word';
            Map<String, Object> result = isWord
                ? DocGenService.generateDocxBlobFromData(templateId, recordId, recordData)
                : DocGenService.generatePdfBlobFromData(templateId, recordId, recordData);
            Blob rendered = (Blob) result.get('blob');
            if (rendered == null || rendered.size() == 0) {
                throw new DocGenException('The renderer returned an empty ' + (isWord ? 'Word document.' : 'PDF.'));
            }
            String title =
                (isWord ? 'Portwood bulk Word ' : 'Portwood bulk PDF ') +
                jobId +
                ' ' +
                String.valueOf(ordinal).leftPad(6, '0');
            if (keepIndividualFiles) {
                // #740 — a deliverable, not a private merge source: the template's document
                // title, published to the source record (Notes & Attachments) with the
                // record's normal file sharing. saveFiles() then links it to the job's Files.
                // The browser still merges this exact version, so it is rendered only once.
                String docTitle = (String) result.get('title');
                if (String.isNotBlank(docTitle)) {
                    title = docTitle;
                }
                return new ContentVersion(
                    Title = title,
                    PathOnClient = title + (isWord ? '.docx' : '.pdf'),
                    VersionData = rendered,
                    FirstPublishLocationId = recordId,
                    IsMajorVersion = true
                );
            }
            return new ContentVersion(
                Title = title,
                PathOnClient = title + (isWord ? '.docx' : '.pdf'),
                VersionData = rendered,
                SharingPrivacy = 'P',
                SharingOption = 'R',
                IsMajorVersion = true
            );
        } finally {
            DocGenService.lastRenderedHtml = null;
            DocGenService.endChartContext();
            if (chartIds != null && !chartIds.isEmpty()) {
                try {
                    DocGenChartImageController.deleteChartImages(chartIds);
                } catch (Exception e) {
                    // The chart reaper also removes transient render Files.
                    chartIds = null;
                }
            }
        }
    }

    private static Boolean renderHeadroom() {
        return Limits.getCpuTime() < Limits.getLimitCpuTime() - 4000 &&
            Limits.getHeapSize() < Limits.getLimitHeapSize() - 2300000 &&
            Limits.getQueries() < Limits.getLimitQueries() - 12 &&
            Limits.getDmlStatements() < Limits.getLimitDmlStatements() - 12;
    }

    private void saveFiles(
        List<ContentVersion> files,
        List<Integer> indexes,
        List<Id> pins,
        List<Id> sources,
        Integer firstOrdinal,
        List<String> errors
    ) {
        if (files.isEmpty()) {
            return;
        }
        List<Database.SaveResult> results = Database.insert(files, false, AccessLevel.USER_MODE);

        // #740 — some objects (e.g. Pricebook2) reject FirstPublishLocationId. Mirror
        // DocGenService.saveContentVersion: save unpublished, then link to the record.
        Map<Integer, Id> unpublishedRecords = new Map<Integer, Id>();
        List<ContentVersion> retryFiles = new List<ContentVersion>();
        List<Integer> retryPositions = new List<Integer>();
        if (keepIndividualFiles) {
            for (Integer index = 0; index < results.size(); index++) {
                if (!results[index].isSuccess() && rejectsPublishLocation(results[index])) {
                    ContentVersion file = files[index];
                    unpublishedRecords.put(index, file.FirstPublishLocationId);
                    retryFiles.add(
                        new ContentVersion(
                            Title = file.Title,
                            PathOnClient = file.PathOnClient,
                            VersionData = file.VersionData,
                            IsMajorVersion = true
                        )
                    );
                    retryPositions.add(index);
                }
            }
        }
        Map<Integer, Database.SaveResult> retried = new Map<Integer, Database.SaveResult>();
        if (!retryFiles.isEmpty()) {
            List<Database.SaveResult> retryResults = Database.insert(retryFiles, false, AccessLevel.USER_MODE);
            for (Integer i = 0; i < retryResults.size(); i++) {
                retried.put(retryPositions[i], retryResults[i]);
            }
        }

        Map<Id, Id> savedRecordByVersion = new Map<Id, Id>();
        for (Integer index = 0; index < results.size(); index++) {
            Integer sourceIndex = indexes[index];
            Database.SaveResult result = retried.containsKey(index) ? retried.get(index) : results[index];
            if (result.isSuccess()) {
                pins[sourceIndex] = result.getId();
                savedRecordByVersion.put(result.getId(), unpublishedRecords.get(index));
            } else {
                errors.add(
                    sourceLabel(firstOrdinal + sourceIndex, sources[sourceIndex]) +
                        ': File save failed (' +
                        result.getErrors()[0].getStatusCode() +
                        ').'
                );
            }
        }
        if (keepIndividualFiles && !savedRecordByVersion.isEmpty()) {
            linkIndividualFiles(savedRecordByVersion);
        }
        files.clear();
        indexes.clear();
    }

    private static Boolean rejectsPublishLocation(Database.SaveResult result) {
        for (Database.Error error : result.getErrors()) {
            List<String> fields = error.getFields() == null ? new List<String>() : error.getFields();
            String detail = error.getMessage() + ' ' + String.join(fields, ',');
            if (
                error.getStatusCode() == StatusCode.FIELD_INTEGRITY_EXCEPTION &&
                detail.containsIgnoreCase('FirstPublishLocationId')
            ) {
                return true;
            }
        }
        return false;
    }

    /**
     * #740 — files the job's operator collects: every kept PDF is linked to the job's
     * Files list (as DocGenBatch.linkGeneratedDocumentToJob does for Individual Files),
     * and a file saved unpublished is linked to its record as well. A link failure never
     * un-pins a saved source — the record file and the merge source are already committed.
     * @param savedRecordByVersion saved ContentVersion Id → record Id still to link (null
     *        when FirstPublishLocationId already attached it to the record)
     */
    private void linkIndividualFiles(Map<Id, Id> savedRecordByVersion) {
        List<ContentDocumentLink> links = new List<ContentDocumentLink>();
        for (ContentVersion version : [
            SELECT Id, ContentDocumentId
            FROM ContentVersion
            WHERE Id IN :savedRecordByVersion.keySet()
            WITH USER_MODE
        ]) {
            links.add(
                new ContentDocumentLink(
                    ContentDocumentId = version.ContentDocumentId,
                    LinkedEntityId = jobId,
                    ShareType = 'V',
                    Visibility = 'AllUsers'
                )
            );
            Id recordId = savedRecordByVersion.get(version.Id);
            if (recordId != null) {
                links.add(
                    new ContentDocumentLink(
                        ContentDocumentId = version.ContentDocumentId,
                        LinkedEntityId = recordId,
                        ShareType = 'V',
                        Visibility = 'AllUsers'
                    )
                );
            }
        }
        if (!links.isEmpty()) {
            // Partial success: an object without Files support must not fail the others.
            Database.insert(links, false, AccessLevel.USER_MODE);
        }
    }

    public void finish(Database.BatchableContext context) {
        // A cancelled job keeps its Cancelled status, sends no ready notification, and keeps no files.
        if (DocGenJobCancel.isCancelled(jobId)) {
            DocGenJobCleanup.start(jobId);
            return;
        }
        // #759: DocGenBatchFailureLog locks this row before it records a stopped block, so
        // the block logs read below and the job log written here can't miss its line.
        /* code-analyzer-suppress ApexFlsViolation */
        List<DocGen_Job__c> locked = [SELECT Id FROM DocGen_Job__c WHERE Id = :jobId WITH SYSTEM_MODE FOR UPDATE];
        Integer saved = countSaved();
        Integer failed = total - saved;
        String status = saved > 0 && failed == 0 ? 'Completed' : (saved == 0 ? 'Failed' : 'Completed with Errors');
        String errorLog = failed > 0 ? collectErrors(failed) : null;
        updateJob(
            new DocGen_Job__c(
                Id = jobId,
                Status__c = status,
                Success_Count__c = saved,
                Error_Count__c = failed,
                Error_Log__c = errorLog
            )
        );
        if (status == 'Completed' && !Test.isRunningTest()) {
            // A separate transaction keeps optional notification delivery outside the committed result.
            System.enqueueJob(new ReadyNotification(jobId, total));
        }
    }

    private Integer countSaved() {
        // COUNT consumes a queried row per result. SUM consumes every matching block.
        // Excluding the one- and two-source blocks puts SUM below 34,000 rows at 100,000 sources.
        /* code-analyzer-suppress ApexFlsViolation */
        Integer single = [
            SELECT COUNT()
            FROM DocGen_Browser_Pdf_Block__c
            WHERE Job__c = :jobId AND Success_Count__c = 1
            WITH SYSTEM_MODE
        ];
        /* code-analyzer-suppress ApexFlsViolation */
        Integer pairs = [
            SELECT COUNT()
            FROM DocGen_Browser_Pdf_Block__c
            WHERE Job__c = :jobId AND Success_Count__c = 2
            WITH SYSTEM_MODE
        ];
        /* code-analyzer-suppress ApexFlsViolation */
        AggregateResult larger = [
            SELECT SUM(Success_Count__c) saved
            FROM DocGen_Browser_Pdf_Block__c
            WHERE Job__c = :jobId AND Success_Count__c >= 3
            WITH SYSTEM_MODE
        ];
        return single + 2 * pairs + DocGenBrowserPdf.count((Decimal) larger.get('saved'));
    }

    private String collectErrors(Integer failed) {
        List<String> lines = new List<String>{
            failed + ' PDF source(s) could not be saved. Retry to render only the missing sources.'
        };
        /* code-analyzer-suppress ApexFlsViolation */
        for (DocGen_Browser_Pdf_Block__c row : [
            SELECT First_Ordinal__c, Last_Ordinal__c, Source_Ids__c, Version_Ids__c, Error_Log__c
            FROM DocGen_Browser_Pdf_Block__c
            WHERE Job__c = :jobId AND Complete__c = FALSE
            WITH SYSTEM_MODE
            ORDER BY First_Ordinal__c
            LIMIT 20
        ]) {
            lines.add(String.isBlank(row.Error_Log__c) ? transactionFailedLine(row) : row.Error_Log__c);
        }
        return String.join(lines, '\n').left(32768);
    }

    /** #759: names a source by its position in the job and its record Id. */
    private static String sourceLabel(Integer ordinal, Id recordId) {
        return 'Source ' + ordinal + (recordId == null ? '' : ' (' + idText(recordId) + ')');
    }

    // An Id read back from Source_Ids__c JSON prints in its 15-character form; re-parsing
    // gives the 18-character Id that the rest of Portwood's logs and reports use.
    private static String idText(Id recordId) {
        return String.valueOf(Id.valueOf(String.valueOf(recordId)));
    }

    /**
     * #759: "Sources 6–6 (001…)" — a block's positions and the record Ids still without a
     * saved file, the sources an error that stopped the whole block applies to.
     */
    public static String blockLabel(DocGen_Browser_Pdf_Block__c block) {
        String label = 'Sources ' + block.First_Ordinal__c.intValue() + '–' + block.Last_Ordinal__c.intValue();
        List<String> unsaved = new List<String>();
        for (Id recordId : unsavedSourceIds(block)) {
            unsaved.add(idText(recordId));
        }
        return unsaved.isEmpty() ? label : label + ' (' + String.join(unsaved, ', ') + ')';
    }

    /** #759: the line for a block whose transaction was rolled back with no logged reason. */
    public static String transactionFailedLine(DocGen_Browser_Pdf_Block__c block) {
        return blockLabel(block) + ': batch transaction failed.';
    }

    private static List<Id> unsavedSourceIds(DocGen_Browser_Pdf_Block__c block) {
        List<Id> unsaved = new List<Id>();
        try {
            List<Id> sources = (List<Id>) JSON.deserialize(block.Source_Ids__c, List<Id>.class);
            List<Id> pins = String.isBlank(block.Version_Ids__c)
                ? new List<Id>()
                : (List<Id>) JSON.deserialize(block.Version_Ids__c, List<Id>.class);
            for (Integer index = 0; index < sources.size(); index++) {
                if (pins.size() != sources.size() || pins[index] == null) {
                    unsaved.add(sources[index]);
                }
            }
        } catch (Exception e) {
            // A log line must never fail the job: fall back to the positions alone.
            unsaved.clear();
        }
        return unsaved;
    }

    private static void updateJob(DocGen_Job__c updateJob) {
        // Only an active job-bound Batch Apex attempt can reach these internal state updates.
        /* code-analyzer-suppress ApexFlsViolation */
        Database.update(updateJob, AccessLevel.SYSTEM_MODE);
    }

    private class ReadyNotification implements Queueable {
        private final Id jobId;
        private final Integer total;

        private ReadyNotification(Id jobId, Integer total) {
            this.jobId = jobId;
            this.total = total;
        }

        public void execute(QueueableContext context) {
            try {
                String url = DocGenBrowserPdf.downloadUrl(jobId);
                /* code-analyzer-suppress ApexFlsViolation */
                List<CustomNotificationType> types = [
                    SELECT Id
                    FROM CustomNotificationType
                    WHERE DeveloperName = 'DocGen_Job_Complete'
                    WITH SYSTEM_MODE
                    LIMIT 1
                ];
                if (!types.isEmpty()) {
                    Messaging.CustomNotification notification = new Messaging.CustomNotification();
                    notification.setNotificationTypeId(types[0].Id);
                    notification.setTargetPageRef(
                        JSON.serialize(
                            new Map<String, Object>{
                                'type' => 'standard__webPage',
                                'attributes' => new Map<String, String>{ 'url' => url }
                            }
                        )
                    );
                    notification.setTitle('Portwood: bulk document ready to download');
                    notification.setBody(total + ' documents are ready. Tap to open the combined download.');
                    notification.send(new Set<String>{ UserInfo.getUserId() });
                }
            } catch (Exception e) {
                System.debug(LoggingLevel.WARN, 'Could not deliver the bulk download notification.');
            }
        }
    }
}
