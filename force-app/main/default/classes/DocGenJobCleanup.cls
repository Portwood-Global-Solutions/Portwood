/**
 * Deletes every file a cancelled bulk job generated.
 *
 * A cancelled job keeps no output. This finds the job's files three ways:
 *   - Files linked to the job: each record's document in Individual Files and
 *     Combined + Individual modes, kept files of a browser merge, and staged PDF parts.
 *   - The private per-record PDFs a browser merge pinned on its block rows.
 *   - Temporary merge inputs titled docgen_merge_<jobId>_… / docgen_pdfpart_<jobId>_…,
 *     and the job's data cache.
 * Deleting a document removes it from the record it was saved to as well.
 *
 * It deletes up to MAX_DOCUMENTS files per run and re-enqueues itself until none
 * remain, so a large job is cleaned in several transactions. Running it twice is
 * harmless. It only acts on a job whose status is Cancelled.
 *
 * Without sharing on purpose: an administrator may cancel another user's job, and
 * the files belong to the user who ran it. DocGenJobCancel.cancel() has already
 * checked that the caller may cancel this job.
 */
public without sharing class DocGenJobCleanup implements Queueable {
    @TestVisible
    private static final Integer MAX_DOCUMENTS = 2000;
    // A block pins up to 40 PDFs, so 40 blocks stay within MAX_DOCUMENTS.
    private static final Integer MAX_BLOCKS = 40;

    private final Id jobId;

    public DocGenJobCleanup(Id jobId) {
        this.jobId = jobId;
    }

    /** Queues the cleanup for a cancelled job, when this transaction can still enqueue. */
    public static void start(Id jobId) {
        if (jobId == null || Limits.getQueueableJobs() >= Limits.getLimitQueueableJobs()) {
            return;
        }
        System.enqueueJob(new DocGenJobCleanup(jobId));
    }

    public void execute(QueueableContext context) {
        if (!DocGenJobCancel.isCancelled(jobId)) {
            return;
        }
        if (deleteNextFiles() && !Test.isRunningTest()) {
            // More may remain: continue in a new transaction.
            System.enqueueJob(new DocGenJobCleanup(jobId));
        }
    }

    /**
     * Deletes the next group of the job's files.
     * @return true when it deleted anything, so another pass may find more
     */
    @TestVisible
    private Boolean deleteNextFiles() {
        Set<Id> documentIds = new Set<Id>();

        /* code-analyzer-suppress ApexFlsViolation */
        for (ContentDocumentLink link : [
            SELECT ContentDocumentId
            FROM ContentDocumentLink
            WHERE LinkedEntityId = :jobId
            WITH SYSTEM_MODE
            LIMIT :MAX_DOCUMENTS
        ]) {
            documentIds.add(link.ContentDocumentId);
        }

        /* code-analyzer-suppress ApexFlsViolation */
        List<DocGen_Browser_Pdf_Block__c> blocks = [
            SELECT Id, Version_Ids__c
            FROM DocGen_Browser_Pdf_Block__c
            WHERE Job__c = :jobId
            WITH SYSTEM_MODE
            LIMIT :MAX_BLOCKS
        ];
        Set<Id> pinnedVersionIds = new Set<Id>();
        for (DocGen_Browser_Pdf_Block__c block : blocks) {
            if (String.isBlank(block.Version_Ids__c)) {
                continue;
            }
            for (Id versionId : (List<Id>) JSON.deserialize(block.Version_Ids__c, List<Id>.class)) {
                if (versionId != null) {
                    pinnedVersionIds.add(versionId);
                }
            }
        }

        String mergePrefix = 'docgen_merge_' + jobId + '_%';
        String partPrefix = 'docgen_pdfpart_' + jobId + '_%';
        /* code-analyzer-suppress ApexFlsViolation */
        List<DocGen_Job__c> jobs = [SELECT Data_Cache_CV__c FROM DocGen_Job__c WHERE Id = :jobId WITH SYSTEM_MODE];
        Id dataCacheId = jobs.isEmpty() ? null : toId(jobs[0].Data_Cache_CV__c);
        /* code-analyzer-suppress ApexFlsViolation */
        for (ContentVersion version : [
            SELECT ContentDocumentId
            FROM ContentVersion
            WHERE
                (Id IN :pinnedVersionIds
                OR Title LIKE :mergePrefix
                OR Title LIKE :partPrefix
                OR Id = :dataCacheId)
                AND IsLatest = TRUE
            WITH SYSTEM_MODE
            LIMIT :MAX_DOCUMENTS
        ]) {
            documentIds.add(version.ContentDocumentId);
        }

        List<ContentDocument> documents = new List<ContentDocument>();
        for (Id documentId : documentIds) {
            documents.add(new ContentDocument(Id = documentId));
        }
        if (!documents.isEmpty()) {
            /* code-analyzer-suppress ApexCRUDViolation */
            Database.delete(documents, false, AccessLevel.SYSTEM_MODE);
        }
        // The block rows only point at the PDFs just deleted; drop them so the next pass moves on.
        if (!blocks.isEmpty()) {
            /* code-analyzer-suppress ApexCRUDViolation */
            Database.delete(blocks, false, AccessLevel.SYSTEM_MODE);
        }
        return !documents.isEmpty() || !blocks.isEmpty();
    }

    private static Id toId(String value) {
        try {
            return String.isBlank(value) ? null : Id.valueOf(value);
        } catch (Exception e) {
            return null;
        }
    }
}
