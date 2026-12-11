/** Remoting boundary for the authenticated combined-PDF download page. */
public with sharing class DocGenBulkPdfDownloadController {
    public String backUrl {
        get {
            return DocGenBrowserPdf.bulkGenerationUrl();
        }
    }

    @RemoteAction
    public static Object describe(String jobId) {
        return DocGenBrowserPdf.describe(parseJobId(jobId));
    }

    @RemoteAction
    public static Object getManifestPage(String jobId, String revisionKey, Integer afterOrdinal) {
        return DocGenBrowserPdf.getManifestPage(parseJobId(jobId), revisionKey, afterOrdinal);
    }

    @RemoteAction
    public static List<String> getSources(String jobId, String revisionKey, List<Integer> ordinals) {
        return DocGenBrowserPdf.getSources(parseJobId(jobId), revisionKey, ordinals);
    }

    private static Id parseJobId(String value) {
        try {
            Id jobId = Id.valueOf(value);
            return jobId.getSObjectType() == DocGen_Job__c.SObjectType ? jobId : null;
        } catch (Exception invalidId) {
            return null;
        }
    }
}
