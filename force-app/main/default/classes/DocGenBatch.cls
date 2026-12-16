// Database.RaisesPlatformEvents (#728): a chunk stopped by an error Apex can't catch
// publishes a BatchApexErrorEvent with its record Ids; see DocGenBatchFailureLog.
public with sharing class DocGenBatch implements Database.Batchable<SObject>, Database.Stateful, Database.AllowsCallouts, Database.RaisesPlatformEvents {
    public Id jobId;
    public Id templateId;
    public String baseObject;
    public String condition;
    public String queryConfig;
    // Validated ORDER BY clause for the bulk query (see DocGenBulkController
    // .normalizeSortOrder). Null for the historical unordered behaviour.
    public String sortOrder;
    public Boolean mergeMode;
    public Boolean mergeOnly;

    private Integer reportMergeBatchSize;

    public void setReportMergeBatchSize(Integer size) {
        reportMergeBatchSize = size;
    }

    public Integer successCount = 0;
    public Integer failCount = 0;

    // Per-record failure diagnostics (Stateful — accumulates across execute() chunks).
    // Previously failures were silently counted with no record Id or reason; this captures
    // both so a job's failures are actionable. Capped to keep heap + the field bounded.
    @TestVisible
    private List<String> errorLog = new List<String>();
    @TestVisible
    private Integer heapFailCount = 0;
    private static final Integer MAX_ERROR_LINES = 200;

    // #155 — IDs of records that failed with heap/oversize errors, captured so finish()
    // can enqueue a Queueable fallback that re-runs each through the giant-query path
    // (the bulk batch itself cannot launch a Batchable). Stateful — accumulates across
    // execute() chunks. Capped so a pathological filter can't grow this unbounded; the
    // overflow count is surfaced in the error log (never silently dropped).
    @TestVisible
    private List<Id> oversizedRecordIds = new List<Id>();
    @TestVisible
    private Integer oversizedOverflowCount = 0;
    @TestVisible
    private static final Integer MAX_FALLBACK_RECORDS = 100;

    // #728: lines DocGenBatchFailureLog wrote for chunks Salesforce stopped. Those
    // failures never reach errorLog, so they are read back from the job before each
    // log write; otherwise the write would erase them.
    private List<String> platformFailureLines = new List<String>();
    private Integer platformFailureRecords = 0;

    // Test-only: stop execute() with an exception no record handler catches, the way
    // a heap LimitException does, so tests can drive the BatchApexErrorEvent path.
    @TestVisible
    private static Boolean failChunkForTest = false;

    // Bulk data cache — populated in start(), read in execute()
    public Id dataCacheCvId;
    public String cachedDataJson;

    // Merge mode: sequence counter for HTML snippet / PDF part ordering
    public Integer htmlSequence = 0;

    // Duplex padding (#382). When true the batch renders each record as its own
    // PDF part instead of an HTML snippet, and DocGenMergeJob stitches the parts
    // with DocGenPdfMerger — appending one blank page to any odd-length document
    // so it starts on a sheet front under duplex printing. False keeps the
    // historical HTML-concatenation merge unchanged.
    public Boolean duplexPadding = false;

    // Chart rasterization (Stateful — resolved once, reused across execute() chunks).
    //
    // {Chart:...} image charts need a chartCvMap, which the interactive runner builds
    // by rasterizing SVG in a browser <canvas>. A batch has no DOM, so bulk rendered
    // those tags as "[Chart: rel.field]" text placeholders. DocGenChartRasterizer is a
    // pure-Apex PNG renderer built for exactly this; prepareChartImagesServerSide wraps
    // it and returns the same map shape the merge pipeline already consumes.
    //
    // The has-charts probe is cached because prepareChartImagesServerSide loads the
    // active template body to look for chart tags — a per-record SOQL that would be
    // pure waste on the overwhelming majority of templates, which have no charts.
    //
    // {#ChartBucket:...} loops and HTML CSS-bar charts are NOT affected by any of this:
    // they resolve server-side inside processXml and have always worked in bulk.
    @TestVisible
    private Boolean templateHasChartTags = null;

    // #555 — combined PDFs normally concatenate per-record HTML, which cannot carry a
    // template's supplemental PDFs. When the template has them, render each record as
    // its own PDF part (the duplex path) so every document keeps its attachments.
    @TestVisible
    private Boolean pdfParts = null;

    // #705 — post-generation field updates. Only records whose individual file was
    // saved to them are updated, once per execute() chunk (one read + one partial-
    // success DML), never per record. skipPostGenerationUpdates is the per-job off
    // switch (DocGen_Job__c.Skip_Post_Generation_Updates__c). postGenerationConfigured
    // is resolved once per job so templates without updates pay no per-chunk query.
    public Boolean skipPostGenerationUpdates = false;
    @TestVisible
    private Boolean postGenerationConfigured = null;
    // "Document saved, field update failed" lines. Kept apart from errorLog: these
    // records are successes, so they must not count toward the failure tally.
    @TestVisible
    private List<String> postGenerationErrorLog = new List<String>();
    @TestVisible
    private Integer postGenerationFailCount = 0;

    /**
     * Constructs a batch job in default (non-merge) mode.
     * @param jobId The DocGen_Job__c record ID
     */
    public DocGenBatch(Id jobId) {
        this(jobId, false, false);
    }

    /**
     * Constructs a batch job with optional merge mode.
     * @param jobId The DocGen_Job__c record ID
     * @param mergeMode Whether to merge all outputs into a single PDF
     */
    public DocGenBatch(Id jobId, Boolean mergeMode) {
        this(jobId, mergeMode, false);
    }

    /**
     * Constructs a batch job with merge mode and merge-only options.
     * @param jobId The DocGen_Job__c record ID
     * @param mergeMode Whether to merge all outputs into a single PDF
     * @param mergeOnly Whether to only generate merged PDF without individual files
     */
    public DocGenBatch(Id jobId, Boolean mergeMode, Boolean mergeOnly) {
        this.jobId = jobId;
        this.mergeMode = mergeMode || (mergeOnly == true);
        this.mergeOnly = (mergeOnly == true);
        // v2.0.1 — per-field FLS enforcement on SOQL reads (the "Apex SOQL
        // USER_MODE Missing" finding category). DocGenFlsGuard.assertAccessible
        // calls Schema.SObjectField.getDescribe().isAccessible() on every field
        // the SELECT lists; throws DocGenException with the offending field name
        // before any query runs. SYSTEM_MODE on the SOQL sidesteps the
        // package-build @TestSetup FLS-propagation issue documented in
        // DocGenFlsGuard.cls.
        DocGenFlsGuard.assertAccessible(
            DocGen_Job__c.sObjectType,
            new Set<String>{
                'Template__c',
                'Query_Condition__c',
                'Sort_Order__c',
                'Duplex_Padding__c',
                'Skip_Post_Generation_Updates__c'
            }
        );
        /* code-analyzer-suppress ApexFlsViolation */
        DocGen_Job__c job = [
            SELECT
                Template__c,
                Template__r.Base_Object_API__c,
                Template__r.Query_Config__c,
                Query_Condition__c,
                Sort_Order__c,
                Duplex_Padding__c,
                Skip_Post_Generation_Updates__c
            FROM DocGen_Job__c
            WHERE Id = :jobId
            WITH SYSTEM_MODE
        ];
        this.templateId = job.Template__c;
        this.baseObject = job.Template__r.Base_Object_API__c;
        this.condition = job.Query_Condition__c;
        this.queryConfig = job.Template__r.Query_Config__c;
        this.sortOrder = job.Sort_Order__c;
        this.duplexPadding = job.Duplex_Padding__c == true;
        this.skipPostGenerationUpdates = job.Skip_Post_Generation_Updates__c == true;
    }

    /**
     * Initializes the batch job: sets status, counts records, builds data cache, and returns query locator.
     * @param bc The batch context provided by the platform
     * @return QueryLocator for the records to process
     */
    /**
     * AND the template's Record_Filter__c onto the job's condition.
     *
     * Both fragments are parenthesised before joining: `A OR B` combined with
     * `C` as `A OR B AND C` would silently mean `A OR (B AND C)` and let
     * excluded records straight through — the exact bug this closes, reopened by
     * operator precedence.
     *
     * Passed through the same sanitizeCondition() as the job's own condition, so
     * the filter cannot widen what the query may reach.
     *
     * When either fragment carries a semi-join (#600) both go through
     * DocGenBulkCondition.combine() instead. Parenthesising would nest the
     * semi-join, and SOQL only allows one in the top-level WHERE expression, so
     * combine() keeps the ordinary terms grouped and hoists the semi-joins out:
     * `(A OR B) AND (C) AND Id IN (SELECT …)`.
     */
    // public, not @TestVisible private: the latter is unreachable from anonymous
    // Apex, which is where the e2e scripts verify behaviour. Still not global, so
    // it stays invisible to subscribers in the managed package.
    public String andTemplateFilter(String jobCondition) {
        return andTemplateFilter(templateId, baseObject, jobCondition);
    }

    public static String andTemplateFilter(Id templateId, String baseObject, String jobCondition) {
        String tf;
        try {
            List<DocGen_Template__c> ts = [
                SELECT Record_Filter__c
                FROM DocGen_Template__c
                WHERE Id = :templateId
                WITH SYSTEM_MODE
                LIMIT 1
            ];
            tf = ts.isEmpty() ? null : ts[0].Record_Filter__c;
        } catch (Exception e) {
            // A filter we cannot read must not silently become "no filter" —
            // but neither should it fail the whole job. Logged, and the job
            // proceeds on its own condition.
            DocGenErrorLogger.warn(
                'DocGenBatch',
                'Read template record filter',
                'Could not read Record_Filter__c; the bulk run may include records the template excludes: ' +
                e.getMessage(),
                templateId,
                null
            );
            DocGenErrorLogger.flush();
            return DocGenBulkCondition.hasSubquery(jobCondition)
                ? DocGenBulkCondition.validate(baseObject, jobCondition)
                : jobCondition;
        }
        if (DocGenBulkCondition.hasSubquery(jobCondition) || DocGenBulkCondition.hasSubquery(tf)) {
            return DocGenBulkCondition.combine(baseObject, jobCondition, tf);
        }
        if (String.isBlank(tf)) {
            return jobCondition;
        }
        String safeFilter = sanitizeCondition(tf);
        if (String.isBlank(safeFilter)) {
            return jobCondition;
        }
        if (String.isBlank(jobCondition)) {
            return '(' + safeFilter + ')';
        }
        return '(' + jobCondition + ') AND (' + safeFilter + ')';
    }

    public Database.QueryLocator start(Database.BatchableContext bc) {
        // Cancelled while still queued: run no records and keep the Cancelled status.
        if (DocGenJobCancel.isCancelled(jobId)) {
            return Database.getQueryLocator([SELECT Id FROM DocGen_Job__c WHERE Id = NULL WITH SYSTEM_MODE]);
        }
        // Update Status to Processing. The Apex job Id lets DocGenBatchFailureLog find
        // this job from a BatchApexErrorEvent (#728).
        update new DocGen_Job__c(
            Id = jobId,
            Status__c = 'Processing',
            Batch_Apex_Job_Id__c = bc == null ? null : bc.getJobId()
        ); // NOPMD ApexCRUDViolation — package-internal; CRUD controlled by permission sets

        // Validate object name against Schema to prevent injection
        if (Schema.getGlobalDescribe().get(baseObject) == null) {
            throw new DocGenException('Invalid object: ' + baseObject);
        }

        // A semi-join condition skips the keyword blocklist (which rejects every
        // SELECT) and is parsed and validated inside andTemplateFilter() instead (#600).
        String sanitizedCondition = DocGenBulkCondition.hasSubquery(condition)
            ? condition
            : sanitizeCondition(condition);
        // THE TEMPLATE'S OWN AUDIENCE FILTER, applied to the bulk query.
        //
        // Record_Filter__c was evaluated only on the per-record path in
        // DocGenController, and the batch never consulted it — so a bulk run
        // generated documents for records the template explicitly excludes. It
        // failed silently and at scale: the documents look correct, they are
        // simply for the wrong records.
        //
        // Applied to the WHERE clause rather than per record because the field
        // already IS a SOQL fragment. Filtering at the source costs one query
        // instead of one describe-and-check per record, and — importantly — the
        // job's Total_Records__c count below then reflects what will actually be
        // produced, instead of promising a total the run never reaches.
        sanitizedCondition = andTemplateFilter(sanitizedCondition);
        String query = 'SELECT Id FROM ' + baseObject;
        if (String.isNotBlank(sanitizedCondition)) {
            query += ' WHERE ' + sanitizedCondition;
        }
        query += ' WITH USER_MODE';

        // ORDER BY the parent records. Batch chunks are handed to execute() in
        // QueryLocator order, and merge mode stamps its sequence counter as it goes
        // (see buildMergeSnippet), so ordering the locator is the whole fix: the
        // merged PDF comes out in this order with no change to the merge pipeline.
        //
        // Re-validated here rather than trusted from the field: Sort_Order__c is
        // writable metadata, and this is the string that reaches the query.
        String safeSortOrder = DocGenBulkController.normalizeSortOrder(baseObject, sortOrder);
        if (String.isNotBlank(safeSortOrder)) {
            query += ' ORDER BY ' + safeSortOrder;
        }

        // Count total records for progress tracking
        String countQuery = 'SELECT Count() FROM ' + baseObject;
        if (String.isNotBlank(sanitizedCondition)) {
            countQuery += ' WHERE ' + sanitizedCondition;
        }
        Integer total = Database.countQuery(countQuery, AccessLevel.USER_MODE);
        update new DocGen_Job__c(Id = jobId, Status__c = 'Processing', Total_Records__c = total); // NOPMD ApexCRUDViolation — package-internal; CRUD controlled by permission sets

        // Bulk data pre-cache for V3 configs
        buildDataCache(query, sanitizedCondition);

        return Database.getQueryLocator(query);
    }

    /**
     * Bulk-queries all record data and saves as a JSON ContentVersion on the Job.
     * Only runs for V3 query configs. Gracefully falls back on any failure.
     */
    private void buildDataCache(String query, String sanitizedCondition) {
        try {
            Integer configVersion = DocGenDataRetriever.getConfigVersion(queryConfig);
            if (configVersion < 3) {
                return;
            }

            // Collect all record IDs
            String idQuery = 'SELECT Id FROM ' + String.escapeSingleQuotes(baseObject);
            if (String.isNotBlank(sanitizedCondition)) {
                idQuery += ' WHERE ' + sanitizedCondition;
            }
            idQuery += ' LIMIT 50000';

            Set<Id> recordIds = new Set<Id>();
            for (SObject rec : Database.query(idQuery, AccessLevel.USER_MODE)) {
                // NOPMD ApexSOQLInjection - baseObject validated by Schema.getGlobalDescribe() above; condition sanitized
                recordIds.add(rec.Id);
            }
            if (recordIds.isEmpty()) {
                return;
            }

            // Bulk query all record data in one pass
            Map<String, Object> config = (Map<String, Object>) JSON.deserializeUntyped(queryConfig.trim());
            Map<Id, Map<String, Object>> bulkData = DocGenDataRetriever.getRecordDataV3Bulk(recordIds, config);

            // Resolve rich text images on each record's data
            for (Map<String, Object> recordData : bulkData.values()) {
                DocGenController.resolveRichTextImages(recordData);
            }

            // Convert to String-keyed map for JSON serialization
            Map<String, Object> serializableMap = new Map<String, Object>();
            for (Id recId : bulkData.keySet()) {
                serializableMap.put(String.valueOf(recId), bulkData.get(recId));
            }

            String jsonStr = JSON.serialize(serializableMap);

            // Heap guard: skip caching if JSON is too large
            if (jsonStr.length() > 4000000) {
                return;
            }

            // Save as an internal temporary ContentVersion. Do not publish the
            // cache to the Job's Files related list; it is implementation data,
            // not user output. The cache is deleted in finish().
            ContentVersion cv = new ContentVersion(
                Title = 'docgen_cache_' + jobId,
                PathOnClient = 'docgen_cache_' + jobId + '.json',
                VersionData = Blob.valueOf(jsonStr),
                IsMajorVersion = false
            );
            SObjectAccessDecision cvDec = Security.stripInaccessible(
                AccessType.CREATABLE,
                new List<ContentVersion>{ cv }
            );
            insert cvDec.getRecords(); // NOPMD ApexCRUDViolation — FLS enforced by stripInaccessible
            cv.Id = cvDec.getRecords()[0].Id;

            // Store CV Id on Job and in Stateful memory
            dataCacheCvId = cv.Id;
            cachedDataJson = jsonStr;

            update new DocGen_Job__c(Id = jobId, Data_Cache_CV__c = cv.Id); // NOPMD ApexCRUDViolation — package-internal; CRUD controlled by permission sets
        } catch (Exception e) {
            // Graceful fallback: continue without cache
            dataCacheCvId = null;
            cachedDataJson = null;
        }
    }

    /**
     * Basic sanitization of dynamic WHERE conditions to prevent SOQL injection.
     */
    private static String sanitizeCondition(String condition) {
        if (String.isBlank(condition)) {
            return condition;
        }
        // Reject dangerous characters (statement termination, comments)
        if (condition.contains(';') || condition.contains('--') || condition.contains('/*')) {
            throw new DocGenException('Invalid filter condition.');
        }
        String upper = condition.toUpperCase().trim();
        List<String> disallowed = new List<String>{
            'SELECT ',
            'INSERT ',
            'UPDATE ',
            'DELETE ',
            'MERGE ',
            'UNDELETE ',
            'WITH ',
            'GROUP BY ',
            'ORDER BY ',
            'LIMIT ',
            'OFFSET ',
            'FOR UPDATE',
            'HAVING ',
            'TYPEOF '
        };
        for (String keyword : disallowed) {
            if (upper.contains(keyword)) {
                throw new DocGenException('Invalid filter condition.');
            }
        }
        return condition;
    }

    /**
     * Generates an individual document for a record, using cached data if available.
     * Also captures HTML snippet for merge mode.
     */
    private DocGenPostGenerationUpdates.SavedFile generateIndividualDocument(
        Id recordId,
        Map<String, Object> recordData
    ) {
        Id contentDocumentId;
        DocGenService.lastSavedContentVersionId = null;
        if (recordData != null) {
            contentDocumentId = DocGenService.generateDocumentFromData(templateId, recordId, recordData);
        } else {
            contentDocumentId = DocGenService.generateDocument(templateId, recordId);
        }
        DocGenPostGenerationUpdates.SavedFile saved = new DocGenPostGenerationUpdates.SavedFile(
            contentDocumentId,
            DocGenService.lastSavedContentVersionId
        );
        linkGeneratedDocumentToJob(recordId, contentDocumentId);

        // Merge mode (not merge-only): also capture HTML snippet for merged PDF.
        // Skipped under duplex padding — that path merges from per-record PDF
        // parts saved in execute(), so an HTML snippet here would just be an
        // orphaned ContentVersion the merge job never reads (#382).
        if (mergeMode && pdfParts != true && !duplexPadding && DocGenService.lastRenderedHtml != null) {
            saveHtmlSnippet(DocGenService.lastRenderedHtml);
            DocGenService.lastRenderedHtml = null;
        }
        return saved;
    }

    /**
     * Individual bulk generation saves each document to its source record. The
     * job record is the operator's collection point, so add a second file link
     * there as well. Combined-PDF artifacts already use FirstPublishLocationId =
     * jobId; this closes the gap for Individual Files and Combined + Individual.
     */
    private void linkGeneratedDocumentToJob(Id recordId, Id contentDocumentId) {
        if (jobId == null || contentDocumentId == null || recordId == jobId) {
            return;
        }
        ContentDocumentLink cdl = new ContentDocumentLink(
            ContentDocumentId = contentDocumentId,
            LinkedEntityId = jobId,
            ShareType = 'V',
            Visibility = 'AllUsers'
        );
        SObjectAccessDecision cdlDec = Security.stripInaccessible(
            AccessType.CREATABLE,
            new List<ContentDocumentLink>{ cdl }
        );
        insert cdlDec.getRecords(); // NOPMD ApexCRUDViolation — FLS enforced by stripInaccessible
    }

    /**
     * Writes one HTML snippet as a tiny ContentVersion linked to the Job.
     * No reads — just write. The Queueable assembles them all at the end.
     */
    private void saveHtmlSnippet(String html) {
        String seq = String.valueOf(htmlSequence++).leftPad(5, '0');
        ContentVersion cv = new ContentVersion(
            Title = 'docgen_merge_' + jobId + '_' + seq,
            PathOnClient = 'docgen_merge_' + jobId + '_' + seq + '.html',
            VersionData = Blob.valueOf(html),
            // Internal merge input only. Leaving FirstPublishLocationId unset
            // keeps the temporary HTML out of the Job's Files related list.
            IsMajorVersion = false
        );
        SObjectAccessDecision cvDec = Security.stripInaccessible(AccessType.CREATABLE, new List<ContentVersion>{ cv });
        insert cvDec.getRecords(); // NOPMD ApexCRUDViolation — FLS enforced by stripInaccessible
    }

    /**
     * Writes one rendered PDF as a tiny ContentVersion linked to the Job, ordered
     * by the same sequence counter as saveHtmlSnippet. DocGenMergeJob reads these
     * by title prefix and hands them to DocGenPdfMerger. Duplex-padding path only.
     */
    private void savePdfPart(Blob pdf) {
        String seq = String.valueOf(htmlSequence++).leftPad(5, '0');
        ContentVersion cv = new ContentVersion(
            Title = 'docgen_pdfpart_' + jobId + '_' + seq,
            PathOnClient = 'docgen_pdfpart_' + jobId + '_' + seq + '.pdf',
            VersionData = pdf,
            IsMajorVersion = false,
            FirstPublishLocationId = jobId
        );
        SObjectAccessDecision cvDec = Security.stripInaccessible(AccessType.CREATABLE, new List<ContentVersion>{ cv });
        insert cvDec.getRecords(); // NOPMD ApexCRUDViolation — FLS enforced by stripInaccessible
    }

    /**
     * Processes a batch of records: generates documents and optionally captures HTML snippets for merge.
     * @param bc The batch context provided by the platform
     * @param scope The list of records to process in this batch execution
     */
    public void execute(Database.BatchableContext bc, List<SObject> scope) {
        // Use the last committed counters. An uncatchable governor error can roll back
        // this scope's DML even when its in-memory counters have already advanced.
        if (bc != null) {
            DocGen_Job__c progress = readCommittedProgress();
            if (progress.Status__c == DocGenJobCancel.CANCELLED) {
                stopForCancel(bc.getJobId());
                return;
            }
            successCount = progress.Success_Count__c == null ? 0 : progress.Success_Count__c.intValue();
            failCount = progress.Error_Count__c == null ? 0 : progress.Error_Count__c.intValue();
        }
        if (Test.isRunningTest() && failChunkForTest) {
            throw new DocGenException('Test: chunk stopped before any record was logged');
        }

        // Lazy-load cache from ContentVersion if Stateful string was lost
        if (dataCacheCvId != null && cachedDataJson == null) {
            try {
                ContentVersion cv = [
                    SELECT VersionData
                    FROM ContentVersion
                    WHERE Id = :dataCacheCvId
                    WITH USER_MODE
                    LIMIT 1
                ];
                cachedDataJson = cv.VersionData.toString();
            } catch (Exception e) {
                // Intentionally swallowed: cached data CV not found or inaccessible — fall through to fresh query
                dataCacheCvId = null;
            }
        }

        // Deserialize cache once per execute
        Map<String, Object> dataCache = null;
        if (cachedDataJson != null) {
            try {
                dataCache = (Map<String, Object>) JSON.deserializeUntyped(cachedDataJson);
            } catch (Exception e) {
                // Intentionally swallowed: cached JSON deserialization failed (corrupted or schema mismatch) — fall through to fresh query
                dataCache = null;
            }
        }

        // Resolve once per job, not per record — see templateHasChartTags.
        if (templateHasChartTags == null) {
            try {
                templateHasChartTags = DocGenChartImageController.hasChartTags(templateId);
            } catch (Exception e) {
                // A failed probe must not sink the job; charts simply fall back to the
                // text placeholder they produced before this path existed.
                templateHasChartTags = false;
            }
        }

        if (pdfParts == null) {
            try {
                pdfParts = duplexPadding || (mergeMode && DocGenPdfAttachments.isConfigured(templateId));
            } catch (Exception e) {
                // A bad attachment list must surface per record, not vanish from the combined PDF.
                pdfParts = duplexPadding || mergeMode;
            }
        }

        // #705 — records whose own file was saved in this chunk, for the
        // post-generation update after the loop.
        Map<Id, DocGenPostGenerationUpdates.SavedFile> savedThisChunk = new Map<Id, DocGenPostGenerationUpdates.SavedFile>();

        for (SObject rec : scope) {
            List<Id> chartCvIds = null;
            DocGenPostGenerationUpdates.SavedFile savedFile = null;
            try {
                Map<String, Object> recordData = null;
                if (dataCache != null) {
                    recordData = (Map<String, Object>) dataCache.get(String.valueOf(rec.Id));
                }

                // Charts are per-record: each record's buckets differ, so the PNGs have
                // to be rasterized inside this record's iteration, not once per job.
                if (templateHasChartTags == true) {
                    Map<String, String> chartCvMap = DocGenChartImageController.prepareChartImagesServerSide(
                        templateId,
                        rec.Id
                    );
                    if (!chartCvMap.isEmpty()) {
                        chartCvIds = DocGenChartImageController.chartCvIdsFrom(chartCvMap);
                        DocGenService.beginChartContext(chartCvMap);
                    }
                }

                if (pdfParts == true) {
                    // Duplex padding (#382) or template PDF attachments (#555): render this record as its own PDF part.
                    // DocGenMergeJob stitches the parts and pads odd-length documents.
                    // In "Combined + Individual" mode the per-record file is still saved.
                    Map<String, Object> res = (recordData != null)
                        ? DocGenService.generatePdfBlobFromData(templateId, rec.Id, recordData)
                        : DocGenService.generatePdfBlob(templateId, rec.Id);
                    savePdfPart((Blob) res.get('blob'));
                    if (!mergeOnly) {
                        savedFile = generateIndividualDocument(rec.Id, recordData);
                    }
                } else if (mergeOnly) {
                    // Merge-only: generate HTML, save snippet — no Blob.toPdf(), no individual file
                    String html = DocGenService.generateHtmlForRecord(templateId, rec.Id, recordData);
                    saveHtmlSnippet(html);
                } else {
                    // Normal: generate + save individual PDF per record
                    savedFile = generateIndividualDocument(rec.Id, recordData);
                }

                successCount++;
                // Only now — after the record counts as a success — is it eligible
                // for the update. Merge-only records have no file of their own on
                // the record, so they never are.
                if (savedFile != null) {
                    savedThisChunk.put(rec.Id, savedFile);
                }
            } catch (Exception e) {
                failCount++;
                recordFailure(rec.Id, e);
            } finally {
                // The chart CVs are transient render inputs and this batch owns them —
                // deleteChartImages is caller-owned and there is no reaper watching a
                // batch. Reap per record so a long job never accumulates: N records x
                // M charts of orphaned ContentVersions is a storage complaint waiting
                // to happen. In the finally so a failed record cleans up too.
                DocGenService.endChartContext();
                if (chartCvIds != null && !chartCvIds.isEmpty()) {
                    try {
                        DocGenChartImageController.deleteChartImages(chartCvIds);
                    } catch (Exception cleanupEx) {
                        // Cleanup is best-effort — DocGenChartCvReaper is the backstop.
                        // Deliberately swallowed: never let a reap failure convert a
                        // successful render into a failed record. (No control-flow
                        // statement here — a continue/return inside finally would
                        // discard the in-flight exception from the try block.)
                        chartCvIds = null;
                    }
                }
            }
        }

        applyPostGenerationUpdates(savedThisChunk);

        // Update Job record incrementally for real-time progress tracking
        keepPlatformFailures();
        update new DocGen_Job__c( // NOPMD ApexCRUDViolation — package-internal; CRUD controlled by permission sets
            Id = jobId,
            Success_Count__c = successCount,
            Error_Count__c = failCount,
            Error_Log__c = buildErrorLog()
        );

        // Cancelled while this chunk was rendering: its files were saved after the
        // cancel, so queue the cleanup again to remove them too.
        if (bc != null && DocGenJobCancel.isCancelled(jobId)) {
            DocGenJobCleanup.start(jobId);
        }
    }

    /**
     * #705 — runs the template's post-generation updates for this chunk's saved
     * records. A failed update is logged on the job as "document saved, field update
     * failed" and the record stays a success: its document exists.
     */
    @TestVisible
    private void applyPostGenerationUpdates(Map<Id, DocGenPostGenerationUpdates.SavedFile> savedThisChunk) {
        if (skipPostGenerationUpdates || savedThisChunk == null || savedThisChunk.isEmpty()) {
            return;
        }
        if (postGenerationConfigured == null) {
            try {
                postGenerationConfigured = DocGenPostGenerationUpdates.isConfigured(templateId);
            } catch (Exception e) {
                postGenerationConfigured = true; // let apply() report the problem per record
            }
        }
        if (postGenerationConfigured != true) {
            return;
        }
        Map<Id, String> failures = DocGenPostGenerationUpdates.apply(templateId, savedThisChunk);
        for (Id recordId : failures.keySet()) {
            postGenerationFailCount++;
            if (postGenerationErrorLog.size() < MAX_ERROR_LINES) {
                postGenerationErrorLog.add(
                    String.valueOf(recordId) +
                        ' — ' +
                        DocGenPostGenerationUpdates.FAILURE_PREFIX +
                        failures.get(recordId)
                );
            }
        }
    }

    /**
     * Records a per-record failure with its reason instead of silently counting it.
     * Oversized records (the giant-query condition — too many related rows to render in
     * one transaction) are detected and flagged with actionable guidance, since the bulk
     * batch cannot itself launch the giant-query Batchable. Capped at MAX_ERROR_LINES.
     */
    @TestVisible
    private void recordFailure(Id recordId, Exception e) {
        String reason;
        if (e instanceof HeapPressureException || isHeapError(e)) {
            heapFailCount++;
            // #155 — capture the Id for the giant-query fallback (capped; overflow counted).
            if (oversizedRecordIds.size() < MAX_FALLBACK_RECORDS) {
                oversizedRecordIds.add(recordId);
            } else {
                oversizedOverflowCount++;
            }
            reason =
                'too large for standard bulk generation (too many related rows) — ' +
                'generate this record individually so it routes through the giant-query path';
        } else {
            reason = e.getTypeName() + ': ' + e.getMessage();
        }
        if (errorLog.size() < MAX_ERROR_LINES) {
            errorLog.add(String.valueOf(recordId) + ' — ' + reason);
        }
    }

    /**
     * Heap-pressure errors from Blob.toPdf() surface as generic exceptions (the platform
     * heap LimitException itself is uncatchable; what reaches here is the catchable
     * wrapper/secondary). Mirrors DocGenController.isHeapError, which is private there.
     */
    private static Boolean isHeapError(Exception e) {
        String msg = e.getMessage();
        return String.isNotBlank(msg) && msg.toLowerCase().contains('heap');
    }

    /**
     * Serializes the captured failures into the Error_Log__c field, prefixing an
     * oversized-record summary when present and appending a "+N more" note so a capped
     * log never reads as "these were the only failures".
     */
    @TestVisible
    private String buildErrorLog() {
        if (errorLog.isEmpty() && postGenerationErrorLog.isEmpty() && platformFailureLines.isEmpty()) {
            return null;
        }
        List<String> lines = new List<String>();
        if (heapFailCount > 0) {
            lines.add(
                heapFailCount +
                    ' record(s) were too large for standard bulk generation — these are being ' +
                    'queued automatically for individual giant-query generation (#155). Details below.'
            );
        }
        if (oversizedOverflowCount > 0) {
            // No silent caps: say plainly how many oversized records exceeded the
            // auto-recovery cap and still need a manual individual run.
            lines.add(
                'Note: only the first ' +
                    MAX_FALLBACK_RECORDS +
                    ' oversized record(s) were queued for automatic recovery; ' +
                    oversizedOverflowCount +
                    ' more must be generated individually by hand.'
            );
        }
        lines.addAll(platformFailureLines);
        lines.addAll(errorLog);
        Integer extra = failCount - errorLog.size() - platformFailureRecords;
        if (extra > 0) {
            lines.add('… and ' + extra + ' more failure(s) not shown.');
        }
        if (!postGenerationErrorLog.isEmpty()) {
            lines.add(
                postGenerationFailCount +
                    ' record(s) generated successfully but their post-generation field update failed. ' +
                    'Their documents are saved; fix the cause and update these records by hand.'
            );
            lines.addAll(postGenerationErrorLog);
            Integer extraUpdates = postGenerationFailCount - postGenerationErrorLog.size();
            if (extraUpdates > 0) {
                lines.add('… and ' + extraUpdates + ' more field update failure(s) not shown.');
            }
        }
        String log = String.join(lines, '\n');
        // Hard cap to the field length (32,768) — trim from the end, keeping the summary.
        if (log.length() > 32000) {
            log = log.substring(0, 32000) + '\n… (log truncated)';
        }
        return log;
    }

    /**
     * #728: reads back the lines DocGenBatchFailureLog wrote for chunks Salesforce
     * stopped, so the next log write keeps them. Locks the job row until this
     * transaction commits; the event handler takes the same lock, so whichever writes
     * second sees the other's lines.
     */
    @TestVisible
    private void keepPlatformFailures() {
        platformFailureLines = new List<String>();
        platformFailureRecords = 0;
        List<DocGen_Job__c> jobs = [
            SELECT Error_Log__c
            FROM DocGen_Job__c
            WHERE Id = :jobId
            WITH SYSTEM_MODE
            FOR UPDATE
        ];
        if (jobs.isEmpty() || String.isBlank(jobs[0].Error_Log__c)) {
            return;
        }
        for (String line : jobs[0].Error_Log__c.split('\n')) {
            if (line.contains(DocGenBatchFailureLog.MARKER)) {
                platformFailureLines.add(line);
                platformFailureRecords += line.substringBefore(DocGenBatchFailureLog.MARKER).split(',').size();
            }
        }
    }

    /**
     * The job was cancelled (DocGenJobCancel): abort the batch so no further chunk
     * runs, and queue the deletion of every file this job generated (DocGenJobCleanup).
     */
    private void stopForCancel(Id batchJobId) {
        DocGenJobCleanup.start(jobId);
        if (batchJobId != null) {
            DocGenJobCancel.abortQuietly(String.valueOf(batchJobId));
        }
    }

    private DocGen_Job__c readCommittedProgress() {
        return [
            SELECT Status__c, Success_Count__c, Error_Count__c, Total_Records__c
            FROM DocGen_Job__c
            WHERE Id = :jobId
            WITH SYSTEM_MODE
        ];
    }

    private String reconcileBatchFailures(AsyncApexJob batchJob) {
        if (batchJob.NumberOfErrors == 0) {
            return buildErrorLog();
        }
        DocGen_Job__c progress = readCommittedProgress();
        successCount = progress.Success_Count__c == null ? 0 : progress.Success_Count__c.intValue();
        failCount = progress.Error_Count__c == null ? 0 : progress.Error_Count__c.intValue();
        if (progress.Total_Records__c != null) {
            failCount = Math.max(failCount, progress.Total_Records__c.intValue() - successCount);
        }
        String reason = batchJob.NumberOfErrors + ' Salesforce batch chunk(s) failed.';
        if (String.isNotBlank(batchJob.ExtendedStatus)) {
            reason += ' ' + batchJob.ExtendedStatus;
        }
        return DocGenMergeJob.prependError(reason, buildErrorLog());
    }

    @TestVisible
    private static Integer smallerReportScope(Integer previousSize, String error) {
        if (
            previousSize == null ||
            previousSize <= 1 ||
            String.isBlank(error) ||
            !error.containsIgnoreCase('Too many SOQL queries')
        ) {
            return null;
        }
        return previousSize / 2;
    }

    private void restartReportMerge(Integer nextSize, String reason) {
        Savepoint beforeRestart = Database.setSavepoint();
        try {
            // A report job keeps its original record IDs in Query_Condition__c.
            // Discard only this job's staged documents before regenerating them.
            String prefix = (duplexPadding ? 'docgen_pdfpart_' : 'docgen_merge_') + jobId + '_%';
            Set<Id> stagedDocumentIds = new Set<Id>();
            for (ContentVersion version : [
                SELECT ContentDocumentId
                FROM ContentVersion
                WHERE (Title LIKE :prefix OR Id = :dataCacheCvId) AND IsLatest = TRUE
                WITH USER_MODE
            ]) {
                stagedDocumentIds.add(version.ContentDocumentId);
            }
            List<ContentDocument> stagedDocuments = new List<ContentDocument>();
            for (Id documentId : stagedDocumentIds) {
                stagedDocuments.add(new ContentDocument(Id = documentId));
            }
            if (!stagedDocuments.isEmpty()) {
                Database.delete(stagedDocuments, AccessLevel.USER_MODE);
            }
            update new DocGen_Job__c(
                Id = jobId,
                Status__c = 'Recovering',
                Success_Count__c = 0,
                Error_Count__c = 0,
                Error_Log__c = reason,
                Data_Cache_CV__c = null
            ); // NOPMD ApexCRUDViolation — package-internal; CRUD controlled by permission sets

            DocGenBatch retry = new DocGenBatch(jobId, true, true);
            retry.setReportMergeBatchSize(nextSize);
            Database.executeBatch(retry, nextSize);
        } catch (Exception e) {
            Database.rollback(beforeRestart);
            throw e;
        }
    }

    /**
     * Finalizes the batch job: updates status, chains merge Queueable if needed, sends notification.
     * @param bc The batch context provided by the platform
     */
    public void finish(Database.BatchableContext bc) {
        // Cancelled: keep the Cancelled status, chain nothing, and delete what was generated.
        if (DocGenJobCancel.isCancelled(jobId)) {
            DocGenJobCleanup.start(jobId);
            return;
        }
        keepPlatformFailures();
        String finalErrorLog = buildErrorLog();
        if (bc != null) {
            AsyncApexJob batchJob = [
                SELECT NumberOfErrors, ExtendedStatus
                FROM AsyncApexJob
                WHERE Id = :bc.getJobId()
                WITH SYSTEM_MODE
            ];
            finalErrorLog = reconcileBatchFailures(batchJob);
            Integer nextSize = smallerReportScope(reportMergeBatchSize, batchJob.ExtendedStatus);
            if (mergeOnly && batchJob.NumberOfErrors > 0 && nextSize != null) {
                try {
                    restartReportMerge(
                        nextSize,
                        'Retrying with batch size ' + nextSize + '. ' + batchJob.ExtendedStatus
                    );
                    return;
                } catch (Exception e) {
                    finalErrorLog = DocGenMergeJob.prependError(
                        'Could not retry with batch size ' + nextSize + ': ' + e.getMessage(),
                        finalErrorLog
                    );
                }
            }
        }
        String status;
        if (successCount == 0 && failCount > 0) {
            status = 'Failed';
        } else if (failCount > 0 || String.isNotBlank(finalErrorLog)) {
            status = 'Completed with Errors';
        } else {
            status = 'Completed';
        }

        // Merge mode: chain Queueable to assemble snippets + render one PDF
        if (mergeMode && htmlSequence > 0) {
            try {
                status = 'Merging';

                update new DocGen_Job__c( // NOPMD ApexCRUDViolation — package-internal; CRUD controlled by permission sets
                    Id = jobId,
                    Status__c = status,
                    Success_Count__c = successCount,
                    Error_Count__c = failCount,
                    Error_Log__c = finalErrorLog
                );

                // Chain the merge Queueable — it reads all snippets by title prefix
                System.enqueueJob(new DocGenMergeJob(jobId));
            } catch (Exception e) {
                status = 'Completed with Errors';
                finalErrorLog = DocGenMergeJob.prependError(
                    'Could not queue the combined PDF: ' + e.getMessage(),
                    finalErrorLog
                );
                update new DocGen_Job__c(
                    Id = jobId,
                    Status__c = status,
                    Success_Count__c = successCount,
                    Error_Count__c = failCount,
                    Error_Log__c = finalErrorLog
                ); // NOPMD ApexCRUDViolation — package-internal; CRUD controlled by permission sets
            }
        } else if (!oversizedRecordIds.isEmpty()) {
            // #155 — some records were too large for standard bulk generation. A batch
            // can't launch a batch, but it can enqueue a Queueable that does: dispatch each
            // oversized record through the giant-query path. The parent stays 'Recovering'
            // until DocGenBulkGiantFallbackJob has dispatched them all, then it flips the
            // job to 'Completed with Errors'. (Merge-mode oversized records are out of
            // scope — they remain flagged in the log, as before.)
            status = 'Recovering';
            update new DocGen_Job__c( // NOPMD ApexCRUDViolation — package-internal; CRUD controlled by permission sets
                Id = jobId,
                Status__c = status,
                Success_Count__c = successCount,
                Error_Count__c = failCount,
                Error_Log__c = finalErrorLog
            );
            System.enqueueJob(new DocGenBulkGiantFallbackJob(jobId, templateId, oversizedRecordIds));
        } else {
            update new DocGen_Job__c( // NOPMD ApexCRUDViolation — package-internal; CRUD controlled by permission sets
                Id = jobId,
                Status__c = status,
                Success_Count__c = successCount,
                Error_Count__c = failCount,
                Error_Log__c = finalErrorLog
            );
        }

        // Send notification for non-merge jobs (merge jobs notify from DocGenMergeJob)
        if (!mergeMode || htmlSequence == 0) {
            sendJobNotification(status);
        }

        // Clean up data cache ContentVersion
        if (dataCacheCvId != null) {
            try {
                Id docId = [SELECT ContentDocumentId FROM ContentVersion WHERE Id = :dataCacheCvId WITH USER_MODE]
                .ContentDocumentId;
                if (Schema.sObjectType.ContentDocument.isDeletable()) {
                    delete new ContentDocument(Id = docId); // NOPMD ApexCRUDViolation — CRUD checked above
                }
            } catch (Exception e) {
                // Intentionally swallowed — cleanup failure is non-fatal
                String noop = e.getMessage(); // NOPMD UnusedLocalVariable — satisfies EmptyCatchBlock rule
            }
        }
    }

    private void sendJobNotification(String status) {
        try {
            DocGenFlsGuard.assertAccessible(CustomNotificationType.sObjectType, new Set<String>());
            /* code-analyzer-suppress ApexFlsViolation */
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

            DocGenFlsGuard.assertAccessible(
                DocGen_Job__c.sObjectType,
                new Set<String>{ 'CreatedById', 'Label__c', 'Name' }
            );
            /* code-analyzer-suppress ApexFlsViolation */
            DocGen_Job__c job = [
                SELECT CreatedById, Label__c, Name
                FROM DocGen_Job__c
                WHERE Id = :jobId
                WITH SYSTEM_MODE
                LIMIT 1
            ];
            String jobName = String.isNotBlank(job.Label__c) ? job.Label__c : job.Name;

            Messaging.CustomNotification notification = new Messaging.CustomNotification();
            notification.setNotificationTypeId(types[0].Id);
            notification.setTargetId(jobId);
            notification.setTitle('Portwood: ' + jobName + ' — ' + status);
            notification.setBody(
                successCount +
                    ' documents generated' +
                    (failCount > 0 ? ', ' + failCount + ' failed' : '') +
                    (heapFailCount > 0
                        ? ' (' + heapFailCount + ' too large — generate individually for giant-query)'
                        : '') +
                    '. Tap to view.'
            );
            notification.send(new Set<String>{ job.CreatedById });
        } catch (Exception e) {
            // Intentionally swallowed — notification failure is non-fatal
            String noop = e.getMessage(); // NOPMD UnusedLocalVariable — satisfies EmptyCatchBlock rule
        }
    }
}
