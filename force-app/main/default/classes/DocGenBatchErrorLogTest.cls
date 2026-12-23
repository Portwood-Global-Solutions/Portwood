/**
 * Tests for bulk-batch failure diagnostics (DocGen_Job__c.Error_Log__c).
 *
 * Previously DocGenBatch.execute swallowed per-record failures with a bare
 * `failCount++` — no record Id, no reason, and no signal that a record failed only
 * because it was too large for standard generation. These verify failures are now
 * captured with their reason and that oversized records are flagged with guidance to
 * use the giant-query path (which the bulk batch cannot launch itself).
 */
@isTest
private class DocGenBatchErrorLogTest {
    private static Id newJob() {
        DocGen_Template__c tpl = new DocGen_Template__c(
            Name = 'Batch Err Test Tpl',
            Base_Object_API__c = 'Account',
            Query_Config__c = 'Name'
        );
        insert tpl;
        DocGen_Job__c job = new DocGen_Job__c(Template__c = tpl.Id, Status__c = 'Queued');
        insert job;
        return job.Id;
    }

    private static Id anAccountId() {
        Account a = new Account(Name = 'Batch Err Acct');
        insert a;
        return a.Id;
    }

    @isTest
    static void reportMergeRetryReducesScopeOnlyForSoqlLimits() {
        String soqlLimit = 'First error: Too many SOQL queries: 201';
        System.assertEquals(25, DocGenBatch.smallerReportScope(50, soqlLimit));
        System.assertEquals(12, DocGenBatch.smallerReportScope(25, soqlLimit));
        System.assertEquals(1, DocGenBatch.smallerReportScope(3, soqlLimit));
        System.assertEquals(null, DocGenBatch.smallerReportScope(1, soqlLimit));
        System.assertEquals(null, DocGenBatch.smallerReportScope(null, soqlLimit));
        System.assertEquals(null, DocGenBatch.smallerReportScope(50, 'Apex CPU time limit exceeded'));
    }

    @isTest
    static void heapFailureIsFlaggedWithGiantQueryGuidance() {
        Id jobId = newJob();
        Id recId = anAccountId();
        DocGenBatch batch = new DocGenBatch(jobId);

        HeapPressureException hpe = new HeapPressureException();
        hpe.relationshipName = 'Contacts';
        batch.recordFailure(recId, hpe);

        System.assertEquals(1, batch.heapFailCount, 'Heap pressure counted as an oversized failure');
        batch.failCount = 1;
        String log = batch.buildErrorLog();
        System.assert(log.contains('too large'), 'Oversized guidance present: ' + log);
        System.assert(log.contains('giant-query'), 'Points to the giant-query path: ' + log);
        System.assert(log.contains(String.valueOf(recId)), 'Names the failing record: ' + log);
    }

    @isTest
    static void genericFailureCapturesTypeAndMessage() {
        Id jobId = newJob();
        Id recId = anAccountId();
        DocGenBatch batch = new DocGenBatch(jobId);

        batch.recordFailure(recId, new DocGenException('boom happened'));
        batch.failCount = 1;
        String log = batch.buildErrorLog();

        System.assert(log.contains('boom happened'), 'Captures the exception message: ' + log);
        System.assert(log.contains(String.valueOf(recId)), 'Names the failing record: ' + log);
        System.assertEquals(0, batch.heapFailCount, 'A generic failure is not miscounted as heap pressure');
    }

    @isTest
    static void cappedLogNotesAdditionalFailures() {
        Id jobId = newJob();
        DocGenBatch batch = new DocGenBatch(jobId);

        batch.recordFailure(anAccountId(), new DocGenException('only-captured-line'));
        // Simulate more failures than captured lines (the cap path).
        batch.failCount = 5;
        String log = batch.buildErrorLog();

        System.assert(log.contains('and 4 more'), '"+N more" note surfaces hidden failures: ' + log);
    }

    @isTest
    static void noFailuresProducesNullLog() {
        Id jobId = newJob();
        DocGenBatch batch = new DocGenBatch(jobId);
        System.assertEquals(null, batch.buildErrorLog(), 'No failures → null (Error_Log__c stays empty)');
    }

    // #155 — oversized records are captured by Id (not just counted) so finish() can
    // hand them to the giant-query fallback Queueable.
    @isTest
    static void heapFailureCapturesRecordIdForFallback() {
        Id jobId = newJob();
        Id recId = anAccountId();
        DocGenBatch batch = new DocGenBatch(jobId);

        batch.recordFailure(recId, new HeapPressureException());

        System.assertEquals(1, batch.oversizedRecordIds.size(), 'Oversized record Id captured for fallback');
        System.assertEquals(recId, batch.oversizedRecordIds[0], 'Captured the right record Id');
        System.assertEquals(0, batch.oversizedOverflowCount, 'No overflow under the cap');
    }

    @isTest
    static void genericFailureDoesNotCaptureForFallback() {
        Id jobId = newJob();
        Id recId = anAccountId();
        DocGenBatch batch = new DocGenBatch(jobId);

        // Message deliberately avoids the word "heap" — isHeapError() matches on that substring.
        batch.recordFailure(recId, new DocGenException('some unrelated validation error'));

        System.assertEquals(0, batch.oversizedRecordIds.size(), 'Non-heap failures are not queued for giant-query');
    }

    // #155 — the fallback list is capped; overflow is counted and surfaced in the log
    // rather than silently dropped.
    @isTest
    static void oversizedCapOverflowIsNotedInLog() {
        Id jobId = newJob();
        Id recId = anAccountId();
        DocGenBatch batch = new DocGenBatch(jobId);

        Integer attempts = DocGenBatch.MAX_FALLBACK_RECORDS + 3;
        for (Integer i = 0; i < attempts; i++) {
            batch.recordFailure(recId, new HeapPressureException());
        }
        batch.failCount = attempts;

        System.assertEquals(
            DocGenBatch.MAX_FALLBACK_RECORDS,
            batch.oversizedRecordIds.size(),
            'Fallback list is capped at MAX_FALLBACK_RECORDS'
        );
        System.assertEquals(3, batch.oversizedOverflowCount, 'Overflow beyond the cap is counted');

        String log = batch.buildErrorLog();
        System.assert(
            log.contains('must be generated individually by hand'),
            'Overflow note surfaces the records that exceeded auto-recovery: ' + log
        );
    }

    // #728 — a chunk stopped by an error Apex can't catch (a heap LimitException) rolls
    // back its own writes, so only the BatchApexErrorEvent can name its records.

    private static final String APEX_JOB_ID = String.valueOf(Id.valueOf('707000000000001'));

    // BatchApexErrorEvent fields are read-only; JSON builds one the way the platform delivers it.
    private static BatchApexErrorEvent stoppedChunk(String apexJobId, String scope, String message) {
        return (BatchApexErrorEvent) JSON.deserialize(
            JSON.serialize(
                new Map<String, Object>{
                    'AsyncApexJobId' => apexJobId,
                    'JobScope' => scope,
                    'ExceptionType' => 'System.LimitException',
                    'Message' => message,
                    'Phase' => 'EXECUTE'
                }
            ),
            BatchApexErrorEvent.class
        );
    }

    private static Id jobLinkedToApexJob(String errorLog) {
        Id jobId = newJob();
        update new DocGen_Job__c(Id = jobId, Batch_Apex_Job_Id__c = APEX_JOB_ID, Error_Log__c = errorLog);
        return jobId;
    }

    @isTest
    static void stoppedChunkEventNamesTheRecord() {
        String summary = '1 Salesforce batch chunk(s) failed. First error: Apex heap size too large: 30040639';
        Id jobId = jobLinkedToApexJob(summary);
        Id recId = anAccountId();

        DocGenBatchFailureLog.record(
            new List<BatchApexErrorEvent>{
                stoppedChunk(APEX_JOB_ID, String.valueOf(recId), 'Apex heap size too large: 30040639')
            }
        );

        String log = [SELECT Error_Log__c FROM DocGen_Job__c WHERE Id = :jobId].Error_Log__c;
        System.assert(log.startsWith(summary), 'Keeps what the batch already logged: ' + log);
        System.assert(
            log.contains(
                String.valueOf(recId) +
                    DocGenBatchFailureLog.MARKER +
                    'System.LimitException: Apex heap size too large: 30040639'
            ),
            'Names the record and the platform error: ' + log
        );
    }

    @isTest
    static void stoppedChunkEventIsLoggedOnceAndOnlyOnItsJob() {
        Id jobId = jobLinkedToApexJob(null);
        Id otherJobId = newJob();
        Id recId = anAccountId();
        BatchApexErrorEvent evt = stoppedChunk(APEX_JOB_ID, String.valueOf(recId), 'Apex heap size too large: 1');

        // Redelivery, a failed start (no records), and an unrelated batch's event.
        DocGenBatchFailureLog.record(
            new List<BatchApexErrorEvent>{
                evt,
                evt,
                stoppedChunk(APEX_JOB_ID, null, 'start failed'),
                stoppedChunk(String.valueOf(Id.valueOf('707000000000002')), String.valueOf(recId), 'other batch')
            }
        );

        String log = [SELECT Error_Log__c FROM DocGen_Job__c WHERE Id = :jobId].Error_Log__c;
        System.assertEquals(1, log.countMatches(DocGenBatchFailureLog.MARKER), 'Logged once: ' + log);
        System.assert(!log.contains('other batch') && !log.contains('start failed'), log);
        System.assertEquals(
            null,
            [SELECT Error_Log__c FROM DocGen_Job__c WHERE Id = :otherJobId].Error_Log__c,
            'A job with no matching batch is untouched'
        );
    }

    @isTest
    static void batchLogWritesKeepStoppedChunkLines() {
        // The batch rewrites the whole log after every chunk and in finish(). A line the
        // event handler wrote must survive, and the record it names is not "not shown".
        Id stoppedRec = anAccountId();
        String platformLine = String.valueOf(stoppedRec) + DocGenBatchFailureLog.MARKER + 'System.LimitException: x';
        Id jobId = jobLinkedToApexJob(platformLine);
        DocGenBatch batch = new DocGenBatch(jobId);
        batch.recordFailure(anAccountId(), new DocGenException('caught failure'));
        batch.failCount = 2;

        batch.keepPlatformFailures();
        String log = batch.buildErrorLog();

        System.assert(log.contains(platformLine), 'Stopped-chunk line kept: ' + log);
        System.assert(log.contains('caught failure'), 'Batch failure kept: ' + log);
        System.assert(!log.contains('more failure(s) not shown'), 'Both failures are named: ' + log);
    }

    @isTest
    static void stoppedChunkIsNamedThroughTheBatchErrorEvent() {
        // End to end: a chunk dies with an exception no record handler catches, the
        // platform publishes BatchApexErrorEvent, and the trigger names the record.
        Id jobId = newJob();
        Id recId = anAccountId();
        DocGenBatch.failChunkForTest = true;

        Test.startTest();
        Database.executeBatch(new DocGenBatch(jobId), 1);
        try {
            Test.stopTest();
        } catch (Exception e) {
            System.debug(LoggingLevel.INFO, 'Chunk stopped as intended: ' + e.getMessage());
        }
        Test.getEventBus().deliver();

        DocGen_Job__c job = [SELECT Batch_Apex_Job_Id__c, Error_Log__c FROM DocGen_Job__c WHERE Id = :jobId];
        System.assertNotEquals(null, job.Batch_Apex_Job_Id__c, 'start() links the job to its Apex job');
        System.assert(
            job.Error_Log__c != null &&
                job.Error_Log__c.contains(String.valueOf(recId) + DocGenBatchFailureLog.MARKER) &&
                job.Error_Log__c.contains('chunk stopped before any record was logged'),
            'The stopped record is named in the job log: ' + job.Error_Log__c
        );
    }

    // #626 — a batch whose start() throws runs no chunk and no finish(), and the throw
    // rolls back start()'s own writes, so the job stayed Queued with an empty log.

    private static BatchApexErrorEvent failedStart(String apexJobId, String message) {
        return (BatchApexErrorEvent) JSON.deserialize(
            JSON.serialize(
                new Map<String, Object>{
                    'AsyncApexJobId' => apexJobId,
                    'ExceptionType' => 'System.QueryException',
                    'Message' => message,
                    'Phase' => 'START'
                }
            ),
            BatchApexErrorEvent.class
        );
    }

    @isTest
    static void failedStartEventMarksTheJobFailedWithItsReason() {
        Id jobId = jobLinkedToApexJob(null);
        BatchApexErrorEvent evt = failedStart(APEX_JOB_ID, 'No such column \'Bogus__c\' on entity \'Account\'.');

        // Redelivered: logged once.
        DocGenBatchFailureLog.record(new List<BatchApexErrorEvent>{ evt, evt });

        DocGen_Job__c job = [SELECT Status__c, Error_Log__c FROM DocGen_Job__c WHERE Id = :jobId];
        System.assertEquals('Failed', job.Status__c, 'A failed start ends the job');
        System.assertEquals(
            DocGenBatchFailureLog.START_FAILURE +
            'System.QueryException: No such column \'Bogus__c\' on entity \'Account\'.',
            job.Error_Log__c,
            'The reason is logged once'
        );
    }

    @isTest
    static void failedStartEventLeavesCancelledAndOtherJobsAlone() {
        Id cancelledId = jobLinkedToApexJob(null);
        update new DocGen_Job__c(Id = cancelledId, Status__c = 'Cancelled');
        Id otherJobId = newJob();

        DocGenBatchFailureLog.record(new List<BatchApexErrorEvent>{ failedStart(APEX_JOB_ID, 'start failed') });

        DocGen_Job__c cancelled = [SELECT Status__c, Error_Log__c FROM DocGen_Job__c WHERE Id = :cancelledId];
        System.assertEquals('Cancelled', cancelled.Status__c, 'A cancelled job keeps its status');
        System.assertEquals(null, cancelled.Error_Log__c, 'A cancelled job gets no start-failure line');
        DocGen_Job__c other = [SELECT Status__c, Error_Log__c FROM DocGen_Job__c WHERE Id = :otherJobId];
        System.assertEquals('Queued', other.Status__c, 'A job with no matching batch is untouched');
        System.assertEquals(null, other.Error_Log__c, 'A job with no matching batch is untouched');
    }

    @isTest
    static void submittedJobWhoseStartFailsEndsFailed() {
        // End to end, the shape the issue reported: the filter passes the submit check
        // but the batch's own query rejects it, so start() throws.
        DocGen_Template__c tpl = new DocGen_Template__c(
            Name = 'Batch Start Fail Tpl',
            Base_Object_API__c = 'Account',
            Query_Config__c = 'Name'
        );
        insert tpl;
        anAccountId();

        Test.startTest();
        Id jobId = DocGenBulkController.submitJobInternal(tpl.Id, 'Not_A_Real_Field__c = \'x\'', null, false, 1, false);
        System.assertNotEquals(
            null,
            [SELECT Batch_Apex_Job_Id__c FROM DocGen_Job__c WHERE Id = :jobId].Batch_Apex_Job_Id__c,
            'Submit links the job to its batch before start() runs'
        );
        try {
            Test.stopTest();
        } catch (Exception e) {
            System.debug(LoggingLevel.INFO, 'start() failed as intended: ' + e.getMessage());
        }
        Test.getEventBus().deliver();

        DocGen_Job__c job = [SELECT Status__c, Error_Log__c FROM DocGen_Job__c WHERE Id = :jobId];
        System.assertEquals('Failed', job.Status__c, 'The job does not stay Queued: ' + job.Error_Log__c);
        System.assert(
            job.Error_Log__c != null &&
                job.Error_Log__c.startsWith(DocGenBatchFailureLog.START_FAILURE) &&
                job.Error_Log__c.contains('Not_A_Real_Field__c'),
            'The job log names the reason: ' + job.Error_Log__c
        );
    }
}
