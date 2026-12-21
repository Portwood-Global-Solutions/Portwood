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
 * Event triggers run as the Automated Process user, so the job reads and the log
 * write run in system mode, without sharing, in the JobLogStore inner class only.
 */
public inherited sharing class DocGenBatchFailureLog {
    // Every line written here contains this text; DocGenBatch finds the lines by it.
    public static final String MARKER = ' — Salesforce stopped this record before Portwood could log it: ';
    private static final Integer MAX_LOG_LENGTH = 32000;

    public static void record(List<BatchApexErrorEvent> events) {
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
        JobLogStore store = new JobLogStore();
        // The event can carry the worker job that ran the chunk rather than the batch
        // job DocGenBatch.start() stored, so resolve each worker to its parent batch.
        Map<Id, Id> batchIdByEventJobId = store.parentBatchIds(eventJobIds);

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

        List<DocGen_Job__c> changed = new List<DocGen_Job__c>();
        for (DocGen_Job__c job : store.lockJobs(linesByBatch.keySet())) {
            String log = job.Error_Log__c;
            Boolean added = false;
            for (String line : linesByBatch.get(job.Batch_Apex_Job_Id__c)) {
                // A redelivered event must not log the record twice.
                if (log == null || !log.contains(line)) {
                    log = append(log, line);
                    added = true;
                }
            }
            if (added) {
                // Write only the log field, never the other fields read with it.
                changed.add(new DocGen_Job__c(Id = job.Id, Error_Log__c = log));
            }
        }
        store.saveLogs(changed);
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

    /**
     * Security review: the only elevated code in this class.
     *
     * Called only from DocGenBatchErrorTrigger (BatchApexErrorEvent), which runs as the
     * Automated Process user. That user has no Portwood permission set and may not see
     * the job owner's records, so USER_MODE or with sharing would fail and lose the
     * failure log. Scope: reads Portwood's own batch job ids, locks the matching
     * DocGen_Job__c rows, and writes Error_Log__c only. No user input reaches a query;
     * the ids are bound variables.
     */
    private without sharing class JobLogStore {
        Map<Id, Id> parentBatchIds(Set<Id> eventJobIds) {
            Map<Id, Id> result = new Map<Id, Id>();
            for (AsyncApexJob worker : [
                SELECT Id, ParentJobId
                FROM AsyncApexJob
                WHERE Id IN :eventJobIds AND ParentJobId != NULL
                WITH SYSTEM_MODE
            ]) {
                result.put(worker.Id, worker.ParentJobId);
            }
            return result;
        }

        List<DocGen_Job__c> lockJobs(Set<String> batchIds) {
            try {
                return [
                    SELECT Id, Batch_Apex_Job_Id__c, Error_Log__c
                    FROM DocGen_Job__c
                    WHERE Batch_Apex_Job_Id__c IN :batchIds
                    WITH SYSTEM_MODE
                    FOR UPDATE
                ];
            } catch (QueryException e) {
                // The batch holds the row while it writes its own log. Ask the platform to
                // deliver the event again rather than lose the record's name.
                throw new EventBus.RetryableException(e.getMessage());
            }
        }

        void saveLogs(List<DocGen_Job__c> jobs) {
            if (!jobs.isEmpty()) {
                Database.update(jobs, AccessLevel.SYSTEM_MODE);
            }
        }
    }
}
