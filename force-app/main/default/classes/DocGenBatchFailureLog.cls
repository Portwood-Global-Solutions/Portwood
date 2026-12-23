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
 * Event triggers run as the Automated Process user, so this reads and writes the job
 * in system mode, without sharing.
 */
public without sharing class DocGenBatchFailureLog {
    // Every line written here contains this text; DocGenBatch finds the lines by it.
    public static final String MARKER = ' — Salesforce stopped this record before Portwood could log it: ';
    // #626: the line written when the batch fails before any record runs.
    public static final String START_FAILURE = 'Bulk generation could not start. Salesforce stopped the batch: ';
    // A job still waiting on its batch. Never overwrites Cancelled or a finished status.
    private static final Set<String> OPEN_STATUSES = new Set<String>{ 'Queued', 'Processing', 'Recovering' };
    private static final Integer MAX_LOG_LENGTH = 32000;

    public static void record(List<BatchApexErrorEvent> events) {
        recordStartFailures(events);
        List<BatchApexErrorEvent> chunks = new List<BatchApexErrorEvent>();
        Set<Id> eventJobIds = new Set<Id>();
        for (BatchApexErrorEvent evt : events) {
            // A failed start or finish has no records to name.
            if (String.isNotBlank(evt.AsyncApexJobId) && String.isNotBlank(evt.JobScope)) {
                chunks.add(evt);
                eventJobIds.add(Id.valueOf(evt.AsyncApexJobId));
            }
        }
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

    /**
     * #626: a batch whose start() throws runs no chunk and no finish(), and the throw
     * rolls back everything start() wrote. The job stayed Queued with an empty log
     * while Apex Jobs showed Failed. The batch Id is saved when the job is submitted,
     * so the START event can still find the job: mark it Failed and log the reason.
     */
    private static void recordStartFailures(List<BatchApexErrorEvent> events) {
        Map<String, String> lineByBatch = new Map<String, String>();
        for (BatchApexErrorEvent evt : events) {
            if (evt.Phase == 'START' && String.isNotBlank(evt.AsyncApexJobId)) {
                lineByBatch.put(
                    String.valueOf(Id.valueOf(evt.AsyncApexJobId)),
                    START_FAILURE + evt.ExceptionType + ': ' + evt.Message
                );
            }
        }
        if (lineByBatch.isEmpty()) {
            return;
        }
        List<DocGen_Job__c> jobs;
        try {
            jobs = [
                SELECT Id, Batch_Apex_Job_Id__c, Error_Log__c
                FROM DocGen_Job__c
                WHERE Batch_Apex_Job_Id__c IN :lineByBatch.keySet() AND Status__c IN :OPEN_STATUSES
                WITH SYSTEM_MODE
                FOR UPDATE
            ];
        } catch (QueryException e) {
            throw new EventBus.RetryableException(e.getMessage());
        }
        for (DocGen_Job__c job : jobs) {
            String line = lineByBatch.get(job.Batch_Apex_Job_Id__c);
            if (job.Error_Log__c == null || !job.Error_Log__c.contains(line)) {
                job.Error_Log__c = append(job.Error_Log__c, line);
            }
            job.Status__c = 'Failed';
        }
        if (!jobs.isEmpty()) {
            Database.update(jobs, AccessLevel.SYSTEM_MODE);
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
