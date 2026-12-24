/**
 * Cancels a running bulk generation job.
 *
 * A bulk job runs as a chain of asynchronous steps (planner queueables, a batch,
 * then follow-up queueables), and only the browser-merge batch has its Apex job
 * id saved on the job. So cancelling is cooperative: cancel() marks the job
 * 'Cancelled' and aborts the batch it can name. Every step reads the job status
 * before doing work, stops when it sees 'Cancelled', and never overwrites that
 * status. A chunk that is already rendering finishes.
 *
 * A cancelled job keeps no output: DocGenJobCleanup deletes every file it
 * generated, including documents already saved to records.
 *
 * Only bulk jobs can be cancelled. Single-record giant-query jobs (they carry
 * Parent_Record_Id__c) are not, and neither is the final 'Merging' step, which is
 * one transaction that cannot be interrupted.
 */
public with sharing class DocGenJobCancel {
    public static final String CANCELLED = 'Cancelled';

    /** Statuses a bulk job can be cancelled from. */
    public static final Set<String> CANCELLABLE_STATUSES = new Set<String>{ 'Queued', 'Processing', 'Recovering' };

    private static final Set<String> ACTIVE_APEX_JOB = new Set<String>{
        'Holding',
        'Queued',
        'Preparing',
        'Processing'
    };

    /**
     * Marks the job cancelled and stops its batch when it can.
     * @param jobId The DocGen_Job__c to cancel
     */
    public static void cancel(Id jobId) {
        if (jobId == null || jobId.getSObjectType() != DocGen_Job__c.SObjectType) {
            throw new DocGenException('Choose a Portwood job to cancel.');
        }
        DocGenFlsGuard.assertAccessible(
            DocGen_Job__c.SObjectType,
            new Set<String>{ 'OwnerId', 'CreatedById', 'Status__c' }
        );
        // Security review: this read stays in system mode on purpose. Browser_Batch_Id__c is an
        // internal field that no Portwood permission set grants: it holds the Apex batch id so
        // a cancel can abort it. USER_MODE would fail the query for every user, owner and admin
        // alike. The read loads only the job named by its id, and the result is used first to
        // check the right to cancel (canCancelAsCurrentUser: the owner, the creator or an
        // administrator); nothing from it reaches the caller before that check.
        /* code-analyzer-suppress ApexFlsViolation */
        List<DocGen_Job__c> jobs = [
            SELECT OwnerId, CreatedById, Status__c, Parent_Record_Id__c, Browser_Batch_Id__c
            FROM DocGen_Job__c
            WHERE Id = :jobId
            WITH SYSTEM_MODE
            LIMIT 1
            FOR UPDATE
        ];
        if (jobs.isEmpty()) {
            throw new DocGenException('This job no longer exists.');
        }
        DocGen_Job__c job = jobs[0];
        if (!canCancelAsCurrentUser(job)) {
            throw new DocGenException(
                'Only the person who started this job, or a Portwood administrator, can cancel it.'
            );
        }
        if (job.Status__c == CANCELLED) {
            return;
        }
        if (!isCancellable(job)) {
            throw new DocGenException('This job can no longer be cancelled. Its status is ' + job.Status__c + '.');
        }

        DocGen_Job__c cancelled = new DocGen_Job__c(Id = jobId, Status__c = CANCELLED);
        DocGenFlsGuard.assertUpdateable(cancelled, new Set<String>{ 'Status__c' });
        // The caller's right to cancel was checked above: the job's owner, its creator, or an administrator.
        // The update runs in user mode: DocGen_Admin and DocGen_User both grant edit on Status__c.
        Database.update(cancelled, AccessLevel.USER_MODE);

        abortQuietly(job.Browser_Batch_Id__c);
        DocGenJobCleanup.start(jobId);
    }

    /**
     * Whether the current user may cancel this job right now. Reads OwnerId,
     * CreatedById, Status__c and Parent_Record_Id__c.
     */
    public static Boolean canCancel(DocGen_Job__c job) {
        return job != null && isCancellable(job) && canCancelAsCurrentUser(job);
    }

    /** A bulk job in a status the cancel can still stop. */
    public static Boolean isCancellable(DocGen_Job__c job) {
        return String.isBlank(job.Parent_Record_Id__c) && CANCELLABLE_STATUSES.contains(job.Status__c);
    }

    /** True once the job has been cancelled. Package-internal read for the async steps. */
    public static Boolean isCancelled(Id jobId) {
        if (jobId == null) {
            return false;
        }
        /* code-analyzer-suppress ApexFlsViolation */
        List<DocGen_Job__c> jobs = [SELECT Status__c FROM DocGen_Job__c WHERE Id = :jobId WITH SYSTEM_MODE LIMIT 1];
        return !jobs.isEmpty() && jobs[0].Status__c == CANCELLED;
    }

    /** Aborts an Apex job if it is still active. Failure is not fatal: the steps also stop on their own. */
    public static void abortQuietly(String asyncJobId) {
        if (String.isBlank(asyncJobId)) {
            return;
        }
        try {
            /* code-analyzer-suppress ApexFlsViolation */
            List<AsyncApexJob> active = [
                SELECT Id
                FROM AsyncApexJob
                WHERE Id = :asyncJobId AND Status IN :ACTIVE_APEX_JOB
                WITH SYSTEM_MODE
                LIMIT 1
            ];
            if (!active.isEmpty()) {
                System.abortJob(active[0].Id);
            }
        } catch (Exception e) {
            // The batch checks the job status at its next chunk and stops itself.
            String noop = e.getMessage(); // NOPMD UnusedLocalVariable — satisfies EmptyCatchBlock rule
        }
    }

    private static Boolean canCancelAsCurrentUser(DocGen_Job__c job) {
        Id userId = UserInfo.getUserId();
        return job.OwnerId == userId || job.CreatedById == userId || DocGenBrowserPdf.isAdministrator();
    }
}
