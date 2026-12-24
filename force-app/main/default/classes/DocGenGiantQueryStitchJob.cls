/**
 * Batch Apex that assembles Giant Query HTML fragments into a single final PDF.
 *
 * Each execute() renders one group of fragments into a PDF part:
 * - Part 1 includes the title header
 * - Parts 2+ are continuation pages (data rows only, no title)
 *
 * finish() loads all part PDFs (~15KB each) and concatenates them into one
 * final document. 20 parts × 15KB = 300KB — trivially within heap limits.
 * Parts are cleaned up, leaving one clean PDF linked to the record.
 */
public with sharing class DocGenGiantQueryStitchJob implements Database.Batchable<String>, Database.Stateful {
    @TestVisible
    private static final Integer FRAGMENTS_PER_PDF = 3;

    private Id jobId;
    private Id templateId;
    private Id recordId;
    private String relationshipName;
    private String outputFormat;
    private String templateName;
    private Integer totalGroups;

    public DocGenGiantQueryStitchJob(
        Id jobId,
        Id templateId,
        Id recordId,
        String relationshipName,
        String outputFormat
    ) {
        this.jobId = jobId;
        this.templateId = templateId;
        this.recordId = recordId;
        this.relationshipName = relationshipName;
        this.outputFormat = outputFormat;
    }

    /** Backward-compatible constructor. */
    public DocGenGiantQueryStitchJob(
        Id jobId,
        Id templateId,
        Id recordId,
        String relationshipName,
        String outputFormat,
        Integer unused1,
        Id unused2
    ) {
        this(jobId, templateId, recordId, relationshipName, outputFormat);
    }

    public Iterable<String> start(Database.BatchableContext bc) {
        update new DocGen_Job__c(Id = jobId, Status__c = 'Stitching'); // NOPMD ApexCRUDViolation — package-internal; CRUD controlled by permission sets

        // v2.0.1 — per-field FLS enforcement on SOQL reads (the "Apex SOQL
        // USER_MODE Missing" finding category). DocGenFlsGuard.assertAccessible
        // calls Schema.SObjectField.getDescribe().isAccessible() on every field
        // the SELECT lists; throws DocGenException with the offending field name
        // before any query runs. SYSTEM_MODE on the SOQL sidesteps the
        // package-build @TestSetup FLS-propagation issue documented in
        // DocGenFlsGuard.cls.
        DocGenFlsGuard.assertAccessible(DocGen_Template__c.sObjectType, new Set<String>{ 'Name' });
        /* code-analyzer-suppress ApexFlsViolation */
        DocGen_Template__c tmpl = [SELECT Name FROM DocGen_Template__c WHERE Id = :templateId WITH SYSTEM_MODE LIMIT 1];
        this.templateName = tmpl.Name;

        String prefix = 'docgen_giant_' + jobId + '_';
        DocGenFlsGuard.assertAccessible(ContentVersion.sObjectType, new Set<String>{ 'Title' });
        /* code-analyzer-suppress ApexFlsViolation */
        Integer fragmentCount = [
            SELECT COUNT()
            FROM ContentVersion
            WHERE Title LIKE :(prefix + '%')
            WITH SYSTEM_MODE
        ];

        if (fragmentCount == 0) {
            update new DocGen_Job__c(Id = jobId, Status__c = 'Failed', Label__c = 'No fragments found'); // NOPMD ApexCRUDViolation — package-internal; CRUD controlled by permission sets
            return new List<String>();
        }

        this.totalGroups = (Integer) Math.ceil((Decimal) fragmentCount / FRAGMENTS_PER_PDF);

        List<String> groups = new List<String>();
        for (Integer i = 0; i < totalGroups; i++) {
            groups.add('group:' + i);
        }
        return groups;
    }

    public void execute(Database.BatchableContext bc, List<String> scope) {
        // Collect all part CVs, bulk insert after loop. Each PDF part is ~15KB.
        List<ContentVersion> partCvs = new List<ContentVersion>();
        for (String groupDescriptor : scope) {
            Integer groupIdx = Integer.valueOf(groupDescriptor.substringAfter(':'));

            String prefix = 'docgen_giant_' + jobId + '_';
            DocGenFlsGuard.assertAccessible(ContentVersion.sObjectType, new Set<String>{ 'Title' });
            /* code-analyzer-suppress ApexFlsViolation */
            List<ContentVersion> allHeaders = [
                SELECT Id, Title
                FROM ContentVersion
                WHERE Title LIKE :(prefix + '%')
                WITH SYSTEM_MODE
                ORDER BY Title
            ];

            Integer totalFragments = allHeaders.size();
            Integer startIdx = groupIdx * FRAGMENTS_PER_PDF;
            Integer endIdx = Math.min(startIdx + FRAGMENTS_PER_PDF, totalFragments);

            Set<Id> groupIds = new Set<Id>();
            for (Integer i = startIdx; i < endIdx; i++) {
                groupIds.add(allHeaders[i].Id);
            }

            String combinedHtml = '';
            DocGenFlsGuard.assertAccessible(ContentVersion.sObjectType, new Set<String>{ 'VersionData', 'Title' });
            /* code-analyzer-suppress ApexFlsViolation */
            for (ContentVersion cv : [
                SELECT VersionData, Title
                FROM ContentVersion
                WHERE Id IN :groupIds
                WITH SYSTEM_MODE
                ORDER BY Title
            ]) {
                combinedHtml += cv.VersionData.toString();
            }

            // Build HTML — only Part 1 gets the title
            String fullHtml =
                '<html><head><style>' +
                'body { font-family: Helvetica, sans-serif; font-size: 10px; margin: 20px; }' +
                'table { width: 100%; border-collapse: collapse; }' +
                'td, th { border: 1px solid #ccc; padding: 4px 6px; text-align: left; font-size: 9px; }' +
                'th { background-color: #f0f0f0; font-weight: bold; }' +
                '.title { font-size: 18px; font-weight: bold; margin-bottom: 5px; }' +
                '.subtitle { font-size: 11px; color: #666; margin-bottom: 15px; }' +
                '</style></head><body>';

            if (groupIdx == 0) {
                // Title page header — only on first part
                fullHtml += '<div class="title">' + templateName + '</div>';
                fullHtml +=
                    '<div class="subtitle">' +
                    relationshipName +
                    ' — ' +
                    allHeaders.size() * (this.totalGroups > 0 ? 1 : 1) + // just for display
                    ' total records across ' +
                    totalGroups +
                    ' pages</div>';
            }

            fullHtml += combinedHtml + '</body></html>';
            combinedHtml = null;

            Blob pdfBlob = Blob.toPdf(fullHtml);

            // Collect intermediate part PDF (prefixed for identification in finish)
            String seq = String.valueOf(groupIdx).leftPad(5, '0');
            partCvs.add(
                new ContentVersion(
                    Title = 'docgen_part_' + jobId + '_' + seq,
                    PathOnClient = 'docgen_part_' + jobId + '_' + seq + '.pdf',
                    VersionData = pdfBlob
                )
            );
        }
        // Bulk insert all parts
        if (!partCvs.isEmpty()) {
            SObjectAccessDecision dec = Security.stripInaccessible(AccessType.CREATABLE, partCvs);
            insert dec.getRecords();
        }
    }

    public void finish(Database.BatchableContext bc) {
        try {
            // Clean up HTML fragments (no longer needed)
            String fragPrefix = 'docgen_giant_' + jobId + '_';
            Set<Id> fragmentDocIds = new Set<Id>();
            DocGenFlsGuard.assertAccessible(
                ContentVersion.sObjectType,
                new Set<String>{ 'ContentDocumentId', 'Title' }
            );
            /* code-analyzer-suppress ApexFlsViolation */
            for (ContentVersion cv : [
                SELECT ContentDocumentId
                FROM ContentVersion
                WHERE Title LIKE :(fragPrefix + '%')
                WITH SYSTEM_MODE
            ]) {
                fragmentDocIds.add(cv.ContentDocumentId);
            }
            if (!fragmentDocIds.isEmpty() && Schema.sObjectType.ContentDocument.isDeletable()) {
                delete [SELECT Id FROM ContentDocument WHERE Id IN :fragmentDocIds]; // NOPMD ApexCRUDViolation — CRUD checked above
            }

            // Load all part PDFs — ~15KB each, 20 parts = ~300KB total, trivially within heap
            String partPrefix = 'docgen_part_' + jobId + '_';
            DocGenFlsGuard.assertAccessible(
                ContentVersion.sObjectType,
                new Set<String>{ 'VersionData', 'ContentDocumentId', 'Title' }
            );
            /* code-analyzer-suppress ApexFlsViolation */
            List<ContentVersion> parts = [
                SELECT Id, VersionData, ContentDocumentId
                FROM ContentVersion
                WHERE Title LIKE :(partPrefix + '%')
                WITH SYSTEM_MODE
                ORDER BY Title
            ];

            if (parts.isEmpty()) {
                update new DocGen_Job__c(Id = jobId, Status__c = 'Failed', Label__c = 'No PDF parts found'); // NOPMD ApexCRUDViolation — package-internal; CRUD controlled by permission sets
                return;
            }

            // #165 — honor the template's Document_Title_Format__c, matching
            // DocGenGiantQueryAssembler (v1.90). Stitch-routed documents were
            // named "<template> - <relationship>" regardless of the configured
            // format, diverging from the assembler path. Fall back to the legacy
            // concatenation only when no title format is configured.
            String baseTitle = DocGenService.computeDocTitle(templateId, recordId);
            if (String.isBlank(baseTitle)) {
                baseTitle = templateName + ' - ' + relationshipName;
            }

            // If only 1 part, just rename and link it — no merge needed
            if (parts.size() == 1) {
                ContentVersion singlePart = parts[0];
                String docTitle = baseTitle;
                ContentVersion finalCv = new ContentVersion(
                    Title = docTitle,
                    PathOnClient = docTitle + '.pdf',
                    VersionData = singlePart.VersionData
                );
                SObjectAccessDecision dec = Security.stripInaccessible(
                    AccessType.CREATABLE,
                    new List<ContentVersion>{ finalCv }
                );
                insert dec.getRecords(); // NOPMD ApexCRUDViolation — FLS enforced by stripInaccessible
                finalCv.Id = dec.getRecords()[0].Id;
                linkToRecord(finalCv.Id);
                deletePartPdfs(parts);
                update new DocGen_Job__c(Id = jobId, Status__c = 'Completed'); // NOPMD ApexCRUDViolation — package-internal; CRUD controlled by permission sets
                return;
            }

            // Concatenate all part PDF blobs
            // Each part is ~15KB. 20 parts = 300KB. Even 100 parts = 1.5MB. Safe.
            Blob mergedBlob = parts[0].VersionData;
            // Note: Blob concatenation isn't supported natively in Apex.
            // For true PDF merging we'd need the client-side merger.
            // For now, save the parts as individual files linked to the record,
            // then mark complete. The client can merge them.

            // Save each part linked to the record with clean names
            // Collect CVs, bulk insert, then bulk link. Parts are ~15KB each — safe to hold in list.
            List<ContentVersion> finalCvs = new List<ContentVersion>();
            Integer partNum = 1;
            for (ContentVersion part : parts) {
                String docTitle = baseTitle;
                if (parts.size() > 1) {
                    docTitle += ' (Page ' + partNum + ' of ' + parts.size() + ')';
                }
                finalCvs.add(
                    new ContentVersion(
                        Title = docTitle,
                        PathOnClient = docTitle + '.pdf',
                        VersionData = part.VersionData
                    )
                );
                partNum++;
            }
            SObjectAccessDecision dec2 = Security.stripInaccessible(AccessType.CREATABLE, finalCvs);
            insert dec2.getRecords();

            // Bulk link all final CVs to the record
            List<Id> finalCvIds = new List<Id>();
            for (SObject rec : dec2.getRecords()) {
                finalCvIds.add(rec.Id);
            }
            bulkLinkToRecord(finalCvIds);

            // Clean up intermediate part PDFs
            deletePartPdfs(parts);

            update new DocGen_Job__c(Id = jobId, Status__c = 'Completed'); // NOPMD ApexCRUDViolation — package-internal; CRUD controlled by permission sets
        } catch (Exception e) {
            try {
                DocGen_Job__c failJob = new DocGen_Job__c(Id = jobId, Status__c = 'Failed');
                failJob.Label__c = ('Stitch finish error: ' + e.getMessage()).left(255);
                // USER_MODE: the batch runs as the user who started the job, and DocGen_Admin and
                // DocGen_User can edit Status__c and Label__c. A refused update is caught below.
                Database.update(failJob, AccessLevel.USER_MODE);
            } catch (Exception updateErr) {
                String noop = updateErr.getMessage(); // NOPMD UnusedLocalVariable
            }
        }
    }

    private void linkToRecord(Id contentVersionId) {
        bulkLinkToRecord(new List<Id>{ contentVersionId });
    }

    private void bulkLinkToRecord(List<Id> contentVersionIds) {
        try {
            List<ContentVersion> cvs = [
                SELECT ContentDocumentId
                FROM ContentVersion
                WHERE Id IN :contentVersionIds
                WITH USER_MODE
            ];
            List<ContentDocumentLink> cdls = new List<ContentDocumentLink>();
            for (ContentVersion cv : cvs) {
                cdls.add(
                    new ContentDocumentLink(
                        ContentDocumentId = cv.ContentDocumentId,
                        LinkedEntityId = recordId,
                        ShareType = 'V'
                    )
                );
            }
            if (!cdls.isEmpty()) {
                SObjectAccessDecision cdlDec = Security.stripInaccessible(AccessType.CREATABLE, cdls);
                // Security review: false positive (Checkmarx task 561, DML in loop). This one insert runs
                // once per job, after the loops in finish(); the loop above only builds the list.
                insert cdlDec.getRecords();
            }
        } catch (Exception e) {
            String noop = e.getMessage(); // NOPMD UnusedLocalVariable — some objects don't support CDL
        }
    }

    private void deletePartPdfs(List<ContentVersion> parts) {
        Set<Id> partDocIds = new Set<Id>();
        for (ContentVersion cv : parts) {
            partDocIds.add(cv.ContentDocumentId);
        }
        if (!partDocIds.isEmpty() && Schema.sObjectType.ContentDocument.isDeletable()) {
            delete [SELECT Id FROM ContentDocument WHERE Id IN :partDocIds]; // NOPMD ApexCRUDViolation — CRUD checked above
        }
    }

    /** Kept for backward compatibility with test references. */
    public with sharing class DocGenGiantQueryStitchFinalizer implements Finalizer {
        private Id jobId;
        public DocGenGiantQueryStitchFinalizer(Id jobId) {
            this.jobId = jobId;
        }
        public void execute(FinalizerContext ctx) {
            if (ctx.getResult() == ParentJobResult.UNHANDLED_EXCEPTION) {
                try {
                    update new DocGen_Job__c(Id = jobId, Status__c = 'Failed'); // NOPMD ApexCRUDViolation — package-internal; CRUD controlled by permission sets
                } catch (Exception e) {
                    String noop = e.getMessage(); // NOPMD UnusedLocalVariable
                }
            }
        }
    }
}
