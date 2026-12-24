/** Ordered, pinned supplemental PDF versions on a template. */
public with sharing class DocGenPdfAttachments {
    private static final Integer MAX_FILES = 20;

    public class Attachment {
        public Id versionId;
        public String title;
        public String placement;
    }

    /**
     * Template editor read (read, save). Only admins edit the setting, and DocGen_Admin can
     * read and edit Pdf_Attachments__c, so this read enforces the user's access.
     */
    private static DocGen_Template__c readTemplate(Id templateId) {
        List<DocGen_Template__c> templates = [
            SELECT Pdf_Attachments__c
            FROM DocGen_Template__c
            WHERE Id = :templateId
            WITH USER_MODE
            LIMIT 1
        ];
        return firstTemplate(templates);
    }

    /**
     * #555 — generation reads the template's attachment policy advisory-only, like #534:
     * the field arrived in an upgrade and custom permission sets do not gain it, so a
     * strict check here would stop every PDF for those users. Editing stays strict.
     */
    private static DocGen_Template__c readTemplateForGeneration(Id templateId) {
        DocGenFlsGuard.advisoryAssertAccessible(
            DocGen_Template__c.SObjectType,
            new Set<String>{ 'Pdf_Attachments__c' }
        );
        // Security review (Checkmarx task 563): system mode on purpose, for generation only.
        // Pdf_Attachments__c arrived in an upgrade, and customers' own permission sets do not
        // gain new fields: a USER_MODE read would stop every PDF those users generate, and
        // skipping the setting would silently drop a required cover or terms page. The read is
        // narrow: one field of one template by Id, and the class is with sharing, so the user
        // must still see the template. The field holds only file version Ids, titles and
        // placements; every file is then checked WITH USER_MODE in metadata() before merging.
        /* code-analyzer-suppress ApexFlsViolation */
        List<DocGen_Template__c> templates = [
            SELECT Pdf_Attachments__c
            FROM DocGen_Template__c
            WHERE Id = :templateId
            WITH SYSTEM_MODE
            LIMIT 1
        ];
        return firstTemplate(templates);
    }

    private static DocGen_Template__c firstTemplate(List<DocGen_Template__c> templates) {
        if (templates.isEmpty()) {
            throw new DocGenException('The template is missing or inaccessible.');
        }
        return templates[0];
    }

    public static List<Attachment> read(Id templateId) {
        return parse(readTemplate(templateId).Pdf_Attachments__c);
    }

    private static List<Attachment> configured(Id templateId) {
        // Runtime policy owned by the template; the initiating user still needs access
        // to each source File. Custom permission sets need not expose the setting itself.
        return parse(readTemplateForGeneration(templateId).Pdf_Attachments__c);
    }

    /** True when the template carries supplemental PDFs (bulk combined mode routes through PDF parts). */
    public static Boolean isConfigured(Id templateId) {
        return !configured(templateId).isEmpty();
    }

    public static void preflight(Id templateId) {
        List<Attachment> entries = configured(templateId);
        if (!entries.isEmpty()) {
            metadata(entries);
        }
    }

    private static List<Attachment> parse(String config) {
        if (String.isBlank(config)) {
            return new List<Attachment>();
        }
        List<Attachment> entries = (List<Attachment>) JSON.deserialize(config, List<Attachment>.class);
        if (entries == null || entries.size() > MAX_FILES) {
            throw new DocGenException('Configure no more than ' + MAX_FILES + ' supplemental PDFs.');
        }
        for (Attachment entry : entries) {
            if (
                entry == null ||
                entry.versionId == null ||
                entry.versionId.getSObjectType() != ContentVersion.SObjectType ||
                (entry.placement != 'before' &&
                entry.placement != 'after')
            ) {
                throw new DocGenException('Each attachment needs a PDF file version and a before or after placement.');
            }
        }
        return entries;
    }

    private static String label(Attachment entry) {
        return String.isBlank(entry.title) ? String.valueOf(entry.versionId) : entry.title;
    }

    private static Map<Id, ContentVersion> metadata(List<Attachment> entries) {
        Set<Id> ids = new Set<Id>();
        for (Attachment entry : entries) {
            ids.add(entry.versionId);
        }
        Map<Id, ContentVersion> files = new Map<Id, ContentVersion>(
            [
                SELECT Id, Title, FileType, ContentLocation, ContentSize
                FROM ContentVersion
                WHERE Id IN :ids
                WITH USER_MODE
            ]
        );
        for (Attachment entry : entries) {
            ContentVersion file = files.get(entry.versionId);
            if (file == null) {
                throw new DocGenException('Template PDF attachment "' + label(entry) + '" is missing or inaccessible.');
            }
            if (file.FileType != 'PDF' || file.ContentLocation != 'S') {
                throw new DocGenException(
                    'Template attachment "' + label(entry) + '" must be a PDF stored in Salesforce Files.'
                );
            }
        }
        return files;
    }

    public static void save(Id templateId, String config) {
        readTemplate(templateId);
        List<Attachment> entries = parse(config);
        if (!entries.isEmpty()) {
            Map<Id, ContentVersion> files = metadata(entries);
            for (Attachment entry : entries) {
                entry.title = files.get(entry.versionId).Title;
            }
        }
        DocGen_Template__c updateRecord = new DocGen_Template__c(
            Id = templateId,
            Pdf_Attachments__c = entries.isEmpty() ? null : JSON.serialize(entries)
        );
        DocGenFlsGuard.assertUpdateable(updateRecord, new Set<String>{ 'Pdf_Attachments__c' });
        Database.update(updateRecord, AccessLevel.USER_MODE);
    }

    public static Blob includeInPdf(Id templateId, Blob primary) {
        List<Attachment> entries = configured(templateId);
        if (entries.isEmpty()) {
            return primary;
        }
        Map<Id, ContentVersion> files = metadata(entries);
        Integer total = primary.size();
        for (Attachment entry : entries) {
            total += files.get(entry.versionId).ContentSize;
        }
        if (
            total > DocGenPdfMergeFlowAction.inputLimit() ||
            total * 14 > Limits.getLimitHeapSize() - Limits.getHeapSize()
        ) {
            throw new DocGenException(
                'The generated PDF and template attachments exceed the native PDF merge size budget. Reduce the PDF sizes.'
            );
        }

        List<Id> before = new List<Id>();
        List<Id> after = new List<Id>();
        List<String> names = new List<String>();
        for (Attachment entry : entries) {
            List<Id> destination = entry.placement == 'before' ? before : after;
            destination.add(entry.versionId);
            names.add(label(entry));
        }
        try {
            return DocGenPdfMerger.mergeAroundPdf(before, primary, after);
        } catch (DocGenPdfMerger.DocGenPdfMergeException e) {
            throw new DocGenException(
                'Could not merge template PDF attachments (' + String.join(names, ', ') + '): ' + e.getMessage()
            );
        }
    }

    public static void assertGiantPdfSupported(Id templateId) {
        if (!configured(templateId).isEmpty()) {
            throw new DocGenException(
                'Giant Query PDF generation cannot include this template\'s PDF attachments. Use a smaller record set or generate with a separate template and combine the PDFs.'
            );
        }
    }
}
