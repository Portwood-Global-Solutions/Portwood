/**
 * #728: names the records in a bulk chunk that Salesforce stopped with an error
 * Portwood can't catch, such as "Apex heap size too large".
 *
 * Such an error rolls back everything the chunk wrote, and its Database.Stateful
 * changes, so DocGenBatch cannot log the record itself. DocGenBatch raises a
 * BatchApexErrorEvent instead (Database.RaisesPlatformEvents), which carries the
 * chunk's record Ids, and DocGenBatchErrorTrigger hands those events here.
 *
 * The event can arrive before, between or after the batch's own log writes, and
 * those writes replace the whole field. DocGenBatch.keepPlatformFailures copies the
 * lines written here into each of its writes, and both sides lock the job row first,
 * so neither overwrites the other.
 *
 * #759: DocGenBrowserPdfBatch (Merge in Browser) raises the same event. Its scope is a
 * DocGen_Browser_Pdf_Block__c, not a record, so recordBrowserBlocks writes the error
 * and the block's record Ids to that block's log, which the batch's finish() copies
 * into the job log, and patches the job log when finish() already ran.
 *
 * Event triggers run as the Automated Process user, so this reads and writes the job
 * in system mode, without sharing.
 */
public without sharing class DocGenBatchFailureLog {
    // Every line written here contains this text; DocGenBatch finds the lines by it.
    public static final String MARKER = ' — Salesforce stopped this record before Portwood could log it: ';
    // #759: the browser-merge equivalent; a block line names its positions and record Ids.
    public static final String BLOCK_MARKER = ': Salesforce stopped this transaction before Portwood could log it: ';
    private static final Integer MAX_LOG_LENGTH = 32000;
    private static final Integer MAX_BLOCK_LOG_LENGTH = 8192;

    public static void record(List<BatchApexErrorEvent> events) {
        List<BatchApexErrorEvent> chunks = new List<BatchApexErrorEvent>();
        List<BatchApexErrorEvent> browserBlocks = new List<BatchApexErrorEvent>();
        Set<Id> eventJobIds = new Set<Id>();
        for (BatchApexErrorEvent evt : events) {
            // A failed start or finish has no records to name.
            if (String.isNotBlank(evt.AsyncApexJobId) && String.isNotBlank(evt.JobScope)) {
                if (isBrowserBlockScope(evt.JobScope)) {
                    browserBlocks.add(evt);
                    continue;
                }
                chunks.add(evt);
                eventJobIds.add(Id.valueOf(evt.AsyncApexJobId));
            }
        }
        recordBrowserBlocks(browserBlocks);
        if (chunks.isEmpty()) {
            return;
        }
        // The event can carry the worker job that ran the chunk rather than the batch
        // job DocGenBatch.start() stored, so resolve each worker to its parent batch.
        Map<Id, Id> batchIdByEventJobId = new Map<Id, Id>();
        for (AsyncApexJob worker : [
            SELECT Id, ParentJobId
            FROM AsyncApexJob
            WHERE Id IN :eventJobIds AND ParentJobId != NULL
            WITH SYSTEM_MODE
        ]) {
            batchIdByEventJobId.put(worker.Id, worker.ParentJobId);
        }

        Map<String, List<String>> linesByBatch = new Map<String, List<String>>();
        for (BatchApexErrorEvent evt : chunks) {
            Id eventJobId = Id.valueOf(evt.AsyncApexJobId);
            String batchId = String.valueOf(
                batchIdByEventJobId.containsKey(eventJobId) ? batchIdByEventJobId.get(eventJobId) : eventJobId
            );
            if (!linesByBatch.containsKey(batchId)) {
                linesByBatch.put(batchId, new List<String>());
            }
            linesByBatch.get(batchId)
                .add(String.join(evt.JobScope.split(','), ', ') + MARKER + evt.ExceptionType + ': ' + evt.Message);
        }
        if (linesByBatch.isEmpty()) {
            return;
        }

        List<DocGen_Job__c> jobs;
        try {
            jobs = [
                SELECT Id, Batch_Apex_Job_Id__c, Error_Log__c
                FROM DocGen_Job__c
                WHERE Batch_Apex_Job_Id__c IN :linesByBatch.keySet()
                WITH SYSTEM_MODE
                FOR UPDATE
            ];
        } catch (QueryException e) {
            // The batch holds the row while it writes its own log. Ask the platform to
            // deliver the event again rather than lose the record's name.
            throw new EventBus.RetryableException(e.getMessage());
        }
        for (DocGen_Job__c job : jobs) {
            String log = job.Error_Log__c;
            for (String line : linesByBatch.get(job.Batch_Apex_Job_Id__c)) {
                // A redelivered event must not log the record twice.
                if (log == null || !log.contains(line)) {
                    log = append(log, line);
                }
            }
            job.Error_Log__c = log;
        }
        if (!jobs.isEmpty()) {
            Database.update(jobs, AccessLevel.SYSTEM_MODE);
        }
    }

    private static Boolean isBrowserBlockScope(String scope) {
        try {
            return Id.valueOf(scope.split(',')[0].trim()).getSObjectType() == DocGen_Browser_Pdf_Block__c.sObjectType;
        } catch (Exception e) {
            return false;
        }
    }

    /**
     * #759: a Merge in Browser block stopped by an error Apex can't catch. The rollback
     * left the block incomplete with no log, so finish() would only say "batch
     * transaction failed". Record the real error and the block's record Ids on the
     * block, and replace that fallback line in the job log if finish() already wrote it.
     */
    private static void recordBrowserBlocks(List<BatchApexErrorEvent> events) {
        if (events.isEmpty()) {
            return;
        }
        Map<Id, String> errorByBlock = new Map<Id, String>();
        for (BatchApexErrorEvent evt : events) {
            for (String token : evt.JobScope.split(',')) {
                if (String.isNotBlank(token)) {
                    errorByBlock.put(Id.valueOf(token.trim()), evt.ExceptionType + ': ' + evt.Message);
                }
            }
        }
        Set<Id> jobIds = new Set<Id>();
        for (DocGen_Browser_Pdf_Block__c block : [
            SELECT Job__c
            FROM DocGen_Browser_Pdf_Block__c
            WHERE Id IN :errorByBlock.keySet()
            WITH SYSTEM_MODE
        ]) {
            jobIds.add(block.Job__c);
        }
        if (jobIds.isEmpty()) {
            // A cancelled or cleaned-up job deleted its blocks: nothing left to name.
            return;
        }

        Map<Id, DocGen_Job__c> jobs;
        List<DocGen_Browser_Pdf_Block__c> blocks;
        try {
            // Job first, as DocGenBrowserPdfBatch.finish() does, so the two never interleave.
            jobs = new Map<Id, DocGen_Job__c>(
                [
                    SELECT Id, Error_Log__c
                    FROM DocGen_Job__c
                    WHERE Id IN :jobIds
                    WITH SYSTEM_MODE
                    FOR UPDATE
                ]
            );
            blocks = [
                SELECT Id, Job__c, First_Ordinal__c, Last_Ordinal__c, Source_Ids__c, Version_Ids__c, Error_Log__c
                FROM DocGen_Browser_Pdf_Block__c
                WHERE Id IN :errorByBlock.keySet() AND Complete__c = FALSE
                WITH SYSTEM_MODE
                FOR UPDATE
            ];
        } catch (QueryException e) {
            // The batch holds the row while it writes. Ask the platform to deliver the
            // event again rather than lose the record's name.
            throw new EventBus.RetryableException(e.getMessage());
        }

        List<DocGen_Browser_Pdf_Block__c> blockUpdates = new List<DocGen_Browser_Pdf_Block__c>();
        Map<Id, DocGen_Job__c> jobUpdates = new Map<Id, DocGen_Job__c>();
        for (DocGen_Browser_Pdf_Block__c block : blocks) {
            String line = (DocGenBrowserPdfBatch.blockLabel(block) +
                BLOCK_MARKER +
                errorByBlock.get(block.Id))
                .left(MAX_BLOCK_LOG_LENGTH);
            // A redelivered event must not log the block twice.
            if (block.Error_Log__c != line) {
                blockUpdates.add(new DocGen_Browser_Pdf_Block__c(Id = block.Id, Error_Log__c = line));
            }
            // finish() already ran and logged this block with no reason: name it now.
            DocGen_Job__c job = jobs.get(block.Job__c);
            String fallback = DocGenBrowserPdfBatch.transactionFailedLine(block);
            if (job != null && String.isNotBlank(job.Error_Log__c) && job.Error_Log__c.contains(fallback)) {
                job.Error_Log__c = job.Error_Log__c.replace(fallback, line).left(MAX_LOG_LENGTH);
                jobUpdates.put(job.Id, new DocGen_Job__c(Id = job.Id, Error_Log__c = job.Error_Log__c));
            }
        }
        if (!blockUpdates.isEmpty()) {
            Database.update(blockUpdates, AccessLevel.SYSTEM_MODE);
        }
        if (!jobUpdates.isEmpty()) {
            Database.update(jobUpdates.values(), AccessLevel.SYSTEM_MODE);
        }
    }

    private static String append(String log, String line) {
        if (String.isBlank(log)) {
            return line;
        }
        String joined = log + '\n' + line;
        if (joined.length() <= MAX_LOG_LENGTH) {
            return joined;
        }
        // Keep the record's name; trim the oldest detail instead.
        String truncated = '\n… (log truncated)\n';
        return log.left(MAX_LOG_LENGTH - line.length() - truncated.length()) + truncated + line;
    }
}
