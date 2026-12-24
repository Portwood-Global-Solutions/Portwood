/** Owns the ordered, private source manifest for a browser-merged bulk PDF. */
public with sharing class DocGenBrowserPdf {
    public static final Integer MAX_SOURCES = 100000;
    public static final Integer MAX_BLOCK_SIZE = 40;
    // A 5.5 MiB singleton encodes to 7,689,560 base64 characters. Visualforce rejected a
    // 6,000,000-byte file at its 15 MB response limit in a live remoting call.
    public static final Integer MAX_SOURCE_BYTES = 5767168;
    private static final Integer MAX_BATCH_BYTES = 1048576;
    private static final Integer MAX_SOURCES_PER_READ = 16;
    private static final Integer PAGE_SIZE = 100;
    private static final Set<String> PDF_TEMPLATE_TYPES = new Set<String>{ 'Word', 'HTML', 'Canvas' };
    private static final Set<String> WORD_TEMPLATE_TYPES = new Set<String>{ 'Word' };
    private static final Set<String> INACTIVE_BATCH = new Set<String>{ 'Aborted', 'Completed', 'Failed' };

    public class JobDescription {
        public Id jobId;
        public String revisionKey;
        public String status;
        public Integer totalSources;
        public Integer successCount;
        public Integer errorCount;
        public String filename;
        public String outputFormat;
        public Boolean ready;
        public Boolean duplexPadding;
        public Integer maxSourceBytes = MAX_SOURCE_BYTES;
        public Integer maxBatchBytes = MAX_BATCH_BYTES;
    }

    public class ManifestPage {
        public List<Source> sources = new List<Source>();
        public Integer nextAfterOrdinal;
        public Boolean done;
    }

    public class Source {
        public Integer ordinal;
        public Id versionId;
        public Integer bytes;
        public String checksum;
    }

    public static Id submit(Id templateId, String condition, String jobLabel, Integer batchSize, String sortOrder) {
        return submit(templateId, condition, jobLabel, batchSize, sortOrder, false);
    }

    public static Id submit(
        Id templateId,
        String condition,
        String jobLabel,
        Integer batchSize,
        String sortOrder,
        Boolean duplexPadding
    ) {
        return submit(templateId, condition, jobLabel, batchSize, sortOrder, duplexPadding, false);
    }

    /**
     * #740 — keepIndividualFiles = true makes the one job ALSO the per-record delivery:
     * each rendered PDF is saved under the template's document title, attached to its
     * source record and linked to the job's Files. That same version is the pinned
     * source the browser merges, so a record is rendered once and nothing is duplicated.
     */
    public static Id submit(
        Id templateId,
        String condition,
        String jobLabel,
        Integer batchSize,
        String sortOrder,
        Boolean duplexPadding,
        Boolean keepIndividualFiles
    ) {
        if (templateId == null) {
            throw new DocGenException('Select an active PDF template.');
        }
        DocGenFlsGuard.assertAccessible(
            DocGen_Template__c.sObjectType,
            new Set<String>{
                'Is_Active__c',
                'Base_Object_API__c',
                'Record_Filter__c',
                'Type__c',
                'Output_Format__c',
                'Required_Permission_Sets__c'
            }
        );
        List<DocGen_Template__c> templates = [
            SELECT
                Id,
                Is_Active__c,
                Base_Object_API__c,
                Record_Filter__c,
                Type__c,
                Output_Format__c,
                Required_Permission_Sets__c
            FROM DocGen_Template__c
            WHERE Id = :templateId
            WITH USER_MODE
        ];
        if (
            templates.isEmpty() ||
            !templates[0].Is_Active__c ||
            DocGenController.filterTemplatesForSender(templates, null).isEmpty()
        ) {
            throw new DocGenException('Select an active PDF template.');
        }
        DocGen_Template__c template = templates[0];
        Boolean isWord = isWordOutput(template);
        Boolean isPdf = template.Output_Format__c == 'PDF' && PDF_TEMPLATE_TYPES.contains(template.Type__c);
        if (!isPdf && !isWord) {
            throw new DocGenException(
                'Browser Merge requires an HTML, Canvas, or Word template with PDF output, or a Word template with Native (.docx) output.'
            );
        }
        String objectName = template.Base_Object_API__c;
        if (String.isBlank(objectName) || !Schema.getGlobalDescribe().containsKey(objectName)) {
            throw new DocGenException('The template requires a valid Salesforce source object.');
        }
        String safeFilter = DocGenBulkCondition.combineRouted(objectName, condition, template.Record_Filter__c);
        String safeSort = DocGenBulkController.normalizeSortOrder(objectName, sortOrder);
        String ordered = String.isBlank(safeSort) ? 'Id ASC' : safeSort;
        // Security review: false positive (Checkmarx task 427, SOQL injection). This regex only checks the
        // sort string, which normalizeSortOrder() above has already allow-listed; it appends Id ASC if missing.
        if (!Pattern.compile('(?i)(^|,\\s*)Id(\\s|$)').matcher(ordered).find()) {
            ordered += ', Id ASC';
        }

        DocGen_Job__c job = new DocGen_Job__c(
            Template__c = templateId,
            Query_Condition__c = condition,
            Label__c = jobLabel,
            Sort_Order__c = safeSort,
            Status__c = 'Queued',
            Browser_Merge__c = true,
            Keep_Individual_Files__c = keepIndividualFiles == true,
            Duplex_Padding__c = !isWord && duplexPadding == true,
            Browser_Revision__c = newRevision()
        );
        DocGenFlsGuard.assertCreateable(
            job,
            new Set<String>{
                'Template__c',
                'Query_Condition__c',
                'Label__c',
                'Sort_Order__c',
                'Duplex_Padding__c',
                'Status__c'
            }
        );
        // Security review (Checkmarx 429, 434): system mode because the insert also sets package-internal
        // fields that no permission set lets users write: Browser_Merge__c and Keep_Individual_Files__c
        // (read-only) and Browser_Revision__c, the download key (no access). The fields the user chooses
        // are checked above. One insert per submit; the loop Checkmarx reports is DocGenBulkFlowAction's,
        // one job per Flow request, each needing its own Id for its planner Queueable (50 per transaction).
        /* code-analyzer-suppress ApexFlsViolation */
        Database.insert(job, AccessLevel.SYSTEM_MODE);
        Integer blockSize = batchSize == null ? 10 : Math.max(1, Math.min(MAX_BLOCK_SIZE, batchSize));
        DocGenBrowserPdfPlanner.enqueue(job.Id, objectName, safeFilter, ordered, blockSize);
        return job.Id;
    }

    public static Id retry(Id jobId) {
        // Re-read under lock after checking the current user's job access.
        DocGen_Job__c visibleJob = authorizedJob(jobId);
        Id userId = UserInfo.getUserId();
        if (visibleJob.OwnerId != userId || visibleJob.CreatedById != userId) {
            throw new DocGenException('Only the original owner can retry this download.');
        }
        // Security review (Checkmarx 430): system mode because Browser_Batch_Id__c is package-internal (no
        // permission set grants it) and is needed to check the last render has finished. Runs only after
        // authorizedJob and the original-owner check, which is repeated below under the lock.
        /* code-analyzer-suppress ApexFlsViolation */
        DocGen_Job__c job = [
            SELECT OwnerId, CreatedById, Status__c, Total_Records__c, Browser_Batch_Id__c, Browser_Merge__c
            FROM DocGen_Job__c
            WHERE Id = :jobId
            WITH SYSTEM_MODE
            FOR UPDATE
        ];
        if (job.OwnerId != userId || job.CreatedById != userId || !job.Browser_Merge__c || !retryable(job)) {
            throw new DocGenException('This job has no finished render attempt to retry.');
        }
        Id batchId = Database.executeBatch(new DocGenBrowserPdfBatch(jobId), 1);
        DocGen_Job__c updateJob = new DocGen_Job__c(
            Id = jobId,
            Browser_Revision__c = newRevision(),
            Browser_Batch_Id__c = String.valueOf(batchId),
            Status__c = 'Processing',
            Error_Count__c = 0,
            Error_Log__c = null
        );
        // Security review (Checkmarx 431): system mode because the update writes a new download key and
        // batch Id (Browser_Revision__c, Browser_Batch_Id__c), package-internal fields no permission set
        // lets users write. Only the original owner reaches this line.
        /* code-analyzer-suppress ApexFlsViolation */
        Database.update(updateJob, AccessLevel.SYSTEM_MODE);
        return jobId;
    }

    public static JobDescription describe(Id jobId) {
        DocGen_Job__c job = authorizedJob(jobId);
        JobDescription response = new JobDescription();
        response.jobId = jobId;
        response.revisionKey = job.Browser_Revision__c;
        response.status = job.Status__c;
        response.totalSources = count(job.Total_Records__c);
        response.successCount = count(job.Success_Count__c);
        response.errorCount = count(job.Error_Count__c);
        response.ready = isReady(job);
        response.duplexPadding = job.Duplex_Padding__c;
        response.outputFormat = isWordJob(job) ? 'Word' : 'PDF';
        String ext = response.outputFormat == 'Word' ? '.docx' : '.pdf';
        response.filename =
            (String.isBlank(job.Label__c) ? job.Name : job.Label__c)
                .replaceAll('[^a-zA-Z0-9 ._-]', '_')
                .trim()
                .left(140) + ext;
        return response;
    }

    public static String downloadUrl(Id jobId) {
        if (!describe(jobId).ready) {
            throw new DocGenException('This bulk PDF is not ready to download.');
        }
        return pageUrl(jobId);
    }

    public static String pageUrl(Id jobId) {
        PageReference download = Page.DocGenBulkPdfDownload;
        download.getParameters().put('jobId', String.valueOf(jobId));
        return URL.getOrgDomainUrl().toExternalForm() + download.getUrl();
    }

    /** Lightning Bulk Generation tab, where browser downloads are launched from. */
    public static String bulkGenerationUrl() {
        String ns = DocGenBrowserPdf.class.getName().substringBefore('.');
        String prefix = String.isNotBlank(ns) && ns != 'DocGenBrowserPdf' ? ns + '__' : '';
        return URL.getOrgDomainUrl().toExternalForm() + '/lightning/n/' + prefix + 'DocGen_Bulk_Gen';
    }

    public static ManifestPage getManifestPage(Id jobId, String revisionKey, Integer afterOrdinal) {
        DocGen_Job__c job = readyRevision(jobId, revisionKey);
        Integer total = count(job.Total_Records__c);
        Integer cursor = afterOrdinal == null ? 0 : afterOrdinal;
        if (cursor < 0 || cursor > total) {
            throw new DocGenException('Invalid PDF manifest position.');
        }
        Integer last = Math.min(total, cursor + PAGE_SIZE);
        Map<Integer, Id> pins = pinnedVersions(jobId, cursor + 1, last);
        Map<Id, ContentVersion> versions = readableVersions(new Set<Id>(pins.values()), expectedExtension(job));
        ManifestPage response = new ManifestPage();
        for (Integer ordinal = cursor + 1; ordinal <= last; ordinal++) {
            ContentVersion version = versions.get(pins.get(ordinal));
            if (version == null) {
                throw unavailable();
            }
            Source source = new Source();
            source.ordinal = ordinal;
            source.versionId = version.Id;
            source.bytes = version.ContentSize;
            source.checksum = version.Checksum.toLowerCase();
            response.sources.add(source);
        }
        response.nextAfterOrdinal = last;
        response.done = last == total;
        return response;
    }

    public static List<String> getSources(Id jobId, String revisionKey, List<Integer> ordinals) {
        DocGen_Job__c job = readyRevision(jobId, revisionKey);
        if (ordinals == null || ordinals.isEmpty() || ordinals.size() > MAX_SOURCES_PER_READ) {
            throw new DocGenException('Request between 1 and 16 PDF sources.');
        }

        Integer total = count(job.Total_Records__c);
        Integer first = total;
        Integer last = 1;
        Set<Integer> uniqueOrdinals = new Set<Integer>();
        for (Integer ordinal : ordinals) {
            if (ordinal == null || ordinal < 1 || ordinal > total || !uniqueOrdinals.add(ordinal)) {
                throw new DocGenException('Invalid or duplicate PDF source position.');
            }
            first = Math.min(first, ordinal);
            last = Math.max(last, ordinal);
        }
        if (last - first + 1 > PAGE_SIZE) {
            throw new DocGenException('Request PDF sources within a span of 100 positions.');
        }

        Map<Integer, Id> pins = pinnedVersions(jobId, first, last);
        Set<Id> versionIds = new Set<Id>();
        for (Integer ordinal : ordinals) {
            versionIds.add(pins.get(ordinal));
        }
        Map<Id, ContentVersion> metadata = readableVersions(versionIds, expectedExtension(job));
        if (metadata.size() != versionIds.size()) {
            throw unavailable();
        }
        Integer bytesRequested = 0;
        for (Integer ordinal : ordinals) {
            bytesRequested += metadata.get(pins.get(ordinal)).ContentSize;
        }
        String ext = expectedExtension(job);
        if (bytesRequested > MAX_BATCH_BYTES) {
            if (ordinals.size() != 1) {
                throw new DocGenException('A multi-source request can read up to 1 MiB of PDF source data.');
            }
            Id versionId = pins.get(first);
            return new List<String>{ EncodingUtil.base64Encode(readSingleBody(versionId, bytesRequested, ext)) };
        }

        Map<Id, ContentVersion> bodies = new Map<Id, ContentVersion>(
            [
                SELECT Id, VersionData
                FROM ContentVersion
                WHERE Id IN :versionIds AND ContentSize > 0 AND ContentSize <= :MAX_BATCH_BYTES AND FileExtension = :ext
                WITH USER_MODE
            ]
        );
        List<String> result = new List<String>();
        for (Integer ordinal : ordinals) {
            Id versionId = pins.get(ordinal);
            ContentVersion body = bodies.get(versionId);
            if (
                body == null ||
                body.VersionData == null ||
                body.VersionData.size() != metadata.get(versionId).ContentSize
            ) {
                throw unavailable();
            }
            result.add(EncodingUtil.base64Encode(body.VersionData));
        }
        return result;
    }

    // Release the queried row before allocating the larger base64 return value.
    private static Blob readSingleBody(Id versionId, Integer expectedSize, String ext) {
        List<ContentVersion> files = [
            SELECT VersionData
            FROM ContentVersion
            WHERE Id = :versionId AND FileExtension = :ext AND ContentSize = :expectedSize
            WITH USER_MODE
        ];
        if (files.isEmpty() || files[0].VersionData == null || files[0].VersionData.size() != expectedSize) {
            throw unavailable();
        }
        return files[0].VersionData;
    }

    private static DocGen_Job__c authorizedJob(Id jobId) {
        if (jobId == null || UserInfo.getUserType() == 'Guest' || jobId.getSObjectType() != DocGen_Job__c.sObjectType) {
            throw unavailable();
        }
        DocGenFlsGuard.assertAccessible(
            DocGen_Job__c.sObjectType,
            new Set<String>{
                'Name',
                'OwnerId',
                'CreatedById',
                'Status__c',
                'Total_Records__c',
                'Success_Count__c',
                'Error_Count__c',
                'Browser_Merge__c',
                'Duplex_Padding__c',
                'Label__c'
            }
        );
        // Security review (Checkmarx 432): this method is the access check. It refuses guests and Ids that
        // are not browser-merge jobs, and passes only the job's owner or a Portwood admin. System mode
        // because it reads Browser_Revision__c and Browser_Batch_Id__c, package-internal fields that no
        // permission set grants; the class is with sharing.
        /* code-analyzer-suppress ApexFlsViolation */
        List<DocGen_Job__c> jobs = [
            SELECT
                Name,
                OwnerId,
                CreatedById,
                Status__c,
                Total_Records__c,
                Success_Count__c,
                Error_Count__c,
                Browser_Merge__c,
                Duplex_Padding__c,
                Browser_Revision__c,
                Browser_Batch_Id__c,
                Label__c,
                Template__r.Type__c,
                Template__r.Output_Format__c
            FROM DocGen_Job__c
            WHERE Id = :jobId AND Browser_Merge__c = TRUE
            WITH SYSTEM_MODE
            LIMIT 1
        ];
        if (jobs.isEmpty() || (jobs[0].OwnerId != UserInfo.getUserId() && !isAdministrator())) {
            throw unavailable();
        }
        return jobs[0];
    }

    /** A Portwood administrator: DocGen_Admin_Access, or Modify All Data on the profile. */
    public static Boolean isAdministrator() {
        if (FeatureManagement.checkPermission('DocGen_Admin_Access')) {
            return true;
        }
        try {
            List<User> users = [
                SELECT Profile.PermissionsModifyAllData
                FROM User
                WHERE Id = :UserInfo.getUserId()
                WITH USER_MODE
                LIMIT 1
            ];
            return !users.isEmpty() && users[0].Profile.PermissionsModifyAllData == true;
        } catch (QueryException e) {
            return false;
        }
    }

    private static Boolean retryable(DocGen_Job__c job) {
        if (
            String.isBlank(job.Browser_Batch_Id__c) ||
            job.Status__c == 'Completed' ||
            job.Status__c == DocGenJobCancel.CANCELLED ||
            count(job.Total_Records__c) == 0
        ) {
            return false;
        }
        /* code-analyzer-suppress ApexFlsViolation */
        List<AsyncApexJob> attempts = [
            SELECT Status
            FROM AsyncApexJob
            WHERE Id = :job.Browser_Batch_Id__c
            WITH SYSTEM_MODE
        ];
        return !attempts.isEmpty() && INACTIVE_BATCH.contains(attempts[0].Status);
    }

    private static Boolean isReady(DocGen_Job__c job) {
        return job.Status__c == 'Completed' &&
            count(job.Total_Records__c) > 0 &&
            count(job.Success_Count__c) == count(job.Total_Records__c) &&
            count(job.Error_Count__c) == 0 &&
            String.isNotBlank(job.Browser_Revision__c);
    }

    private static DocGen_Job__c readyRevision(Id jobId, String revisionKey) {
        DocGen_Job__c job = authorizedJob(jobId);
        if (!isReady(job) || String.isBlank(revisionKey) || !job.Browser_Revision__c.equals(revisionKey)) {
            throw new DocGenException('This PDF download is no longer ready. Refresh the job and try again.');
        }
        return job;
    }

    private static Map<Integer, Id> pinnedVersions(Id jobId, Integer first, Integer last) {
        Map<Integer, Id> pins = new Map<Integer, Id>();
        if (first > last) {
            return pins;
        }
        // Security review (Checkmarx 433): the job has been authorized (authorizedJob and the revision key),
        // and DocGen_Browser_Pdf_Block__c is a Protected, package-internal object that no permission set
        // grants, so USER_MODE would always fail. Read-only, scoped to this job and at most 100 positions;
        // the file bodies these blocks point to are then read WITH USER_MODE.
        /* code-analyzer-suppress ApexFlsViolation */
        for (DocGen_Browser_Pdf_Block__c block : [
            SELECT First_Ordinal__c, Last_Ordinal__c, Complete__c, Version_Ids__c
            FROM DocGen_Browser_Pdf_Block__c
            WHERE Job__c = :jobId AND Last_Ordinal__c >= :first AND First_Ordinal__c <= :last
            WITH SYSTEM_MODE
            LIMIT 101
        ]) {
            if (!block.Complete__c || String.isBlank(block.Version_Ids__c)) {
                throw unavailable();
            }
            List<Id> versions = (List<Id>) JSON.deserialize(block.Version_Ids__c, List<Id>.class);
            Integer start = block.First_Ordinal__c.intValue();
            Integer endOrdinal = block.Last_Ordinal__c.intValue();
            if (versions.size() != endOrdinal - start + 1) {
                throw unavailable();
            }
            for (Integer ordinal = Math.max(first, start); ordinal <= Math.min(last, endOrdinal); ordinal++) {
                Id versionId = versions[ordinal - start];
                if (
                    versionId == null ||
                    versionId.getSObjectType() != ContentVersion.sObjectType ||
                    pins.containsKey(ordinal)
                ) {
                    throw unavailable();
                }
                pins.put(ordinal, versionId);
            }
        }
        if (pins.size() != last - first + 1) {
            throw unavailable();
        }
        return pins;
    }

    private static Map<Id, ContentVersion> readableVersions(Set<Id> versionIds, String fileExtension) {
        Map<Id, ContentVersion> versions = new Map<Id, ContentVersion>();
        if (versionIds.isEmpty()) {
            return versions;
        }
        for (ContentVersion version : [
            SELECT Id, ContentSize, Checksum
            FROM ContentVersion
            WHERE
                Id IN :versionIds
                AND FileExtension = :fileExtension
                AND ContentSize > 0
                AND ContentSize <= :MAX_SOURCE_BYTES
            WITH USER_MODE
        ]) {
            if (version.Checksum != null && Pattern.matches('[0-9A-Fa-f]{32}', version.Checksum)) {
                versions.put(version.Id, version);
            }
        }
        return versions;
    }

    public static Boolean isWordOutput(String templateType, String outputFormat) {
        return WORD_TEMPLATE_TYPES.contains(templateType) && (outputFormat == 'Native' || outputFormat == 'Word');
    }

    private static Boolean isWordOutput(DocGen_Template__c template) {
        return template != null && isWordOutput(template.Type__c, template.Output_Format__c);
    }

    private static Boolean isWordJob(DocGen_Job__c job) {
        return job != null &&
            job.Template__r != null &&
            isWordOutput(job.Template__r.Type__c, job.Template__r.Output_Format__c);
    }

    private static String expectedExtension(DocGen_Job__c job) {
        return isWordJob(job) ? 'docx' : 'pdf';
    }

    public static Integer count(Decimal value) {
        return value == null ? 0 : value.intValue();
    }

    private static String newRevision() {
        return EncodingUtil.convertToHex(Crypto.generateAesKey(128));
    }

    private static DocGenException unavailable() {
        return new DocGenException('The requested bulk PDF or a pinned source file is unavailable.');
    }
}
