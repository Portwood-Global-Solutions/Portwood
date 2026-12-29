/**
 * Invocable action for starting bulk document generation from a Flow.
 * Exposes the full bulk generation pipeline: filtering, batch size,
 * combined PDF, and individual file options.
 */
global with sharing class DocGenBulkFlowAction { // NOPMD AvoidGlobalModifier — global required for @InvocableMethod visibility in subscriber orgs
    global class Request {
        @InvocableVariable(
            label='Template ID'
            description='The Portwood Template record ID. Provide this OR Template API Name.'
        )
        global Id templateId;

        @InvocableVariable(
            label='Template API Name'
            description='The template\'s API Name field — a stable key that survives sandbox-to-production deploys, unlike a record Id. Provide this OR Template ID.'
        )
        global String templateApiName;

        @InvocableVariable(
            label='WHERE Condition'
            description='Optional SOQL WHERE clause to filter records (e.g. Industry = \'Technology\')'
        )
        global String queryCondition;

        @InvocableVariable(
            label='Record IDs'
            required=false
            description='Optional collection of record IDs to generate documents for. When supplied, the bulk job runs against just these records (Id IN clause). Combine with WHERE Condition to filter the set further. Skips the need to save a Query Filter when the calling Flow has already determined which records to target. Note: SOQL does not preserve the order of this collection — use Sort Order to control document order.'
        )
        global List<String> recordIds;

        @InvocableVariable(
            label='Report ID'
            required=false
            description='Optional ID of a saved tabular Salesforce report to use as the record source, the same as choosing Salesforce Report in Bulk Generation. The report must include the record ID column of the template\'s object, for example Account ID for an Account template. Runs as the Flow user against the report\'s current results; records that user cannot access and records outside the template\'s filter are skipped. Combine with WHERE Condition to filter further. Cannot be combined with Record IDs.'
        )
        global String reportId;

        @InvocableVariable(
            label='Allow Truncated Report'
            required=false
            description='Salesforce returns at most 2,000 report rows. When the report has more, the action fails unless this is True, in which case it generates from the first 2,000 rows. Default: false.'
        )
        global Boolean allowTruncatedReport;

        @InvocableVariable(
            label='Sort Order'
            required=false
            description='Optional SOQL ORDER BY clause controlling the order records are processed — and therefore the page order of the combined PDF. Field API names only, ASC/DESC and NULLS FIRST/LAST supported, up to 3 fields. Relationship fields work (e.g. Account.Name DESC). Leave blank to keep the previous behaviour (record creation order).'
        )
        global String sortOrder;

        @InvocableVariable(label='Job Label' description='A friendly label for this job (shown in Job History)')
        global String jobLabel;

        @InvocableVariable(
            label='Combined PDF Only'
            description='Recommended. Produce one merged PDF with all records. Uses minimal heap. Default: true'
        )
        global Boolean combinedPdfOnly;

        @InvocableVariable(
            label='Also Keep Individual Files'
            description='Generate a separate PDF per record in addition to the combined PDF. Uses more heap. With Merge PDFs in Browser, each record\'s PDF is also saved to that record and to the job\'s Files — still one job.'
        )
        global Boolean keepIndividualFiles;

        @InvocableVariable(
            label='Merge in Browser'
            description='Save private documents (PDF or Word .docx) for an authenticated combined download from the completed job. When enabled, this selects the browser output mode.'
        )
        global Boolean browserMerge;

        @InvocableVariable(
            label='Duplex Padding'
            description='For Print-Ready and browser-merged PDFs, append a blank after each odd-length document so the next document starts on the front of a sheet. Default: false.'
        )
        global Boolean duplexPadding;

        @InvocableVariable(
            label='Batch Size'
            description='Records per batch transaction. Use 1 for complex templates, 10-50 for simple ones. Default: 1'
        )
        global Integer batchSize;
    }

    global class Response {
        @InvocableVariable(label='Job ID')
        global Id jobId;

        @InvocableVariable(
            label='Merged PDF Download URL'
            description='Authenticated job link for Browser Merge. Open it in a browser after the job is ready.'
        )
        global String downloadUrl;

        @InvocableVariable(label='Error Message')
        global String errorMessage;

        @InvocableVariable(label='Success')
        global Boolean success;
    }

    @InvocableMethod(
        label='Generate Bulk Documents'
        description='Starts a batch job to generate documents for multiple records. Supports combined PDF, individual files, browser merge, batch sizing, WHERE filters, record ID collections, saved reports, and sort order.'
    )
    global static List<Response> generateBulkDocuments(List<Request> requests) {
        List<Response> responses = new List<Response>();

        // #815 — a limit exception cannot be caught, so SOQL and DML must not grow with the
        // number of requests: read all templates once here, then insert all jobs and write
        // all failure logs once at the end. Merge in Browser inserts per request, but
        // Salesforce's limit on Queueable jobs stops it, with a catchable error, first.
        TemplateLookup templates = new TemplateLookup(requests);
        List<Pending> pendingJobs = new List<Pending>();
        List<DocGenErrorLogger.Entry> failures = new List<DocGenErrorLogger.Entry>();

        for (Request req : requests) {
            Response res = new Response();
            responses.add(res);

            String effectiveCondition;
            try {
                // Allow addressing the template by its stable API Name, matching
                // DocGenFlowAction. Resolution happens inside the try so a bad API
                // name surfaces on the Error Message output instead of faulting
                // the interview.
                DocGen_Template__c template = templates.find(req);
                req.templateId = template.Id;

                // Fail closed when a Flow supplies an empty record collection.
                // Without this guard, buildEffectiveCondition() returned null and
                // the bulk controller interpreted the request as unfiltered,
                // generating a document for every record in the template's base
                // object. A Flow action must never turn an empty selection into
                // an all-records job.
                Boolean fromReport = String.isNotBlank(req.reportId);
                if (fromReport && req.recordIds != null) {
                    throw new DocGenException('Provide Report ID or Record IDs, not both.');
                }
                if (req.recordIds != null && !hasNonBlankRecordId(req.recordIds)) {
                    throw new DocGenException('At least one record ID must be selected.');
                }
                if (!fromReport && req.recordIds == null && String.isBlank(req.queryCondition)) {
                    throw new DocGenException('At least one record ID or a WHERE condition must be supplied.');
                }

                // Default: combined PDF only (most efficient)
                Boolean mergeOnly = (req.combinedPdfOnly != false && req.keepIndividualFiles != true);
                Boolean mergePdf = mergeOnly || (req.keepIndividualFiles == true);
                Integer batchSize = (req.batchSize != null && req.batchSize > 0) ? req.batchSize : 1;

                // Build the effective WHERE clause. When the Flow supplies a
                // collection of IDs, fold them into an `Id IN (...)` clause so
                // the bulk pipeline runs only against those records. Combines
                // (AND) with any user-supplied queryCondition.
                // A saved report resolves to the same `Id IN (...)` clause the Bulk
                // Generation screen uses, built only from typed IDs the report returned.
                String filterObject = (req.recordIds != null || fromReport) && String.isNotBlank(req.queryCondition)
                    ? template.Base_Object_API__c
                    : null;
                if (fromReport) {
                    String reportCondition = DocGenBulkController.reportConditionInternal(
                        req.templateId,
                        toReportId(req.reportId),
                        req.allowTruncatedReport
                    );
                    effectiveCondition = combineWithIdClause(filterObject, req.queryCondition, reportCondition);
                } else {
                    effectiveCondition = buildEffectiveCondition(filterObject, req.queryCondition, req.recordIds);
                }

                // The *Internal methods, NOT the @AuraEnabled ones: those entry points
                // raise AuraHandledException, which cannot be thrown outside an
                // Aura/VF request and instead produce an UNCATCHABLE
                // LimitException. Calling one from a Flow faulted the whole
                // interview and made these Success/Error Message outputs
                // unreachable for the commonest failure of all — a bad template Id.
                if (req.browserMerge == true) {
                    // #740 — Also Keep Individual Files is honoured here too: the same
                    // single job saves each record's PDF to that record and the job's
                    // Files, and merges those PDFs in the browser. It used to be
                    // silently dropped whenever Merge PDFs in Browser was on.
                    res.jobId = DocGenBrowserPdf.submitForTemplate(
                        templates.browserTemplate(req.templateId),
                        effectiveCondition,
                        req.jobLabel,
                        req.batchSize,
                        req.sortOrder,
                        req.duplexPadding,
                        req.keepIndividualFiles == true
                    );
                    res.downloadUrl = DocGenBrowserPdf.pageUrl(res.jobId);
                    res.success = true;
                } else {
                    Pending pending = new Pending();
                    pending.req = req;
                    pending.res = res;
                    try {
                        pending.submission = DocGenBulkController.prepareSubmission(
                            template,
                            effectiveCondition,
                            req.jobLabel,
                            mergePdf,
                            batchSize,
                            mergeOnly,
                            req.sortOrder,
                            req.duplexPadding,
                            fromReport
                        );
                    } catch (Exception e) {
                        throw DocGenBulkController.submissionError(e);
                    }
                    pendingJobs.add(pending);
                }
            } catch (Exception e) {
                failures.add(
                    DocGenErrorLogger.bulkFlowFailure(
                        e,
                        req == null ? null : req.templateId,
                        effectiveCondition,
                        req == null ? null : req.jobLabel
                    )
                );
                res.errorMessage = e.getMessage();
                res.success = false;
            }
        }

        startPending(pendingJobs, failures);
        DocGenErrorLogger.logAll(failures);
        return responses;
    }

    /** A request that passed its checks and is waiting for its job to be created. */
    private class Pending {
        private Request req;
        private Response res;
        private DocGenBulkController.BulkSubmission submission;
    }

    private static void startPending(List<Pending> pendingJobs, List<DocGenErrorLogger.Entry> failures) {
        List<DocGenBulkController.BulkSubmission> submissions = new List<DocGenBulkController.BulkSubmission>();
        for (Pending pending : pendingJobs) {
            submissions.add(pending.submission);
        }
        DocGenBulkController.startSubmissions(submissions);
        for (Pending pending : pendingJobs) {
            pending.res.success = pending.submission.error == null;
            if (pending.res.success) {
                pending.res.jobId = pending.submission.job.Id;
                continue;
            }
            Exception error = DocGenBulkController.submissionError(pending.submission.error);
            pending.res.errorMessage = error.getMessage();
            failures.add(
                DocGenErrorLogger.bulkFlowFailure(
                    error,
                    pending.req.templateId,
                    pending.submission.job.Query_Condition__c,
                    pending.req.jobLabel
                )
            );
        }
    }

    /**
     * The templates one call refers to, by ID or API Name. Not cached between calls, so a
     * later call in the same transaction sees template changes made in between.
     */
    private class TemplateLookup {
        private Map<Id, DocGen_Template__c> byId = new Map<Id, DocGen_Template__c>();
        private Map<String, DocGen_Template__c> byApiName = new Map<String, DocGen_Template__c>();
        private Map<Id, DocGen_Template__c> forBrowser;
        private String loadError;

        private TemplateLookup(List<Request> requests) {
            Set<Id> ids = new Set<Id>();
            Set<String> apiNames = new Set<String>();
            for (Request req : requests) {
                if (req != null && req.templateId != null) {
                    ids.add(req.templateId);
                } else if (req != null && String.isNotBlank(req.templateApiName)) {
                    apiNames.add(req.templateApiName);
                }
            }
            if (ids.isEmpty() && apiNames.isEmpty()) {
                return;
            }
            try {
                for (DocGen_Template__c template : DocGenBulkController.submissionTemplates(ids, apiNames)) {
                    byId.put(template.Id, template);
                    if (String.isNotBlank(template.API_Name__c)) {
                        // API Name is not case-sensitive.
                        byApiName.put(template.API_Name__c.toLowerCase(), template);
                    }
                }
            } catch (Exception e) {
                // Reported on each request's Error Message, never as a Flow fault.
                loadError = e.getMessage();
            }
        }

        private DocGen_Template__c find(Request req) {
            Boolean useId = req.templateId != null;
            if (!useId && String.isBlank(req.templateApiName)) {
                throw new DocGenException('Provide Template ID or Template API Name.');
            }
            if (loadError != null) {
                throw new DocGenException(loadError);
            }
            DocGen_Template__c template = useId
                ? byId.get(req.templateId)
                : byApiName.get(req.templateApiName.toLowerCase());
            if (template == null) {
                throw new DocGenException(
                    useId ? 'Template not found.' : DocGenService.unknownApiNameMessage(req.templateApiName)
                );
            }
            return template;
        }

        /** The template if this user may use it for Merge in Browser, otherwise null. */
        private DocGen_Template__c browserTemplate(Id templateId) {
            if (forBrowser == null) {
                forBrowser = DocGenBrowserPdf.selectableTemplates(byId.values());
            }
            return forBrowser.get(templateId);
        }
    }

    /**
     * Combines a user-supplied WHERE condition with an Id collection into a single
     * sanitized clause. Each ID is validated against Salesforce's 15/18-char
     * alphanumeric format before inclusion to defend against injection.
     */
    @TestVisible
    private static String buildEffectiveCondition(String objectName, String userCondition, List<String> recordIds) {
        String idClause = null;
        if (recordIds != null && !recordIds.isEmpty()) {
            List<String> quoted = new List<String>();
            for (String raw : recordIds) {
                if (String.isBlank(raw)) {
                    continue;
                }
                String trimmed = raw.trim();
                // 15 or 18 char alphanumeric — Salesforce ID format. Reject anything else.
                if (!Pattern.matches('[a-zA-Z0-9]{15}|[a-zA-Z0-9]{18}', trimmed)) {
                    throw new DocGenException('Invalid record ID supplied: ' + trimmed);
                }
                quoted.add('\'' + trimmed + '\'');
            }
            if (!quoted.isEmpty()) {
                idClause = 'Id IN (' + String.join(quoted, ',') + ')';
            }
        }
        return combineWithIdClause(objectName, userCondition, idClause);
    }

    /** ANDs a user WHERE condition with an `Id IN (...)` clause; either may be blank. */
    @TestVisible
    private static String combineWithIdClause(String objectName, String userCondition, String idClause) {
        Boolean hasUser = String.isNotBlank(userCondition);
        if (hasUser && idClause != null) {
            // Only a semi-join needs the parser; other conditions keep their shipped path (#600).
            if (DocGenBulkCondition.hasSubquery(userCondition)) {
                return DocGenBulkCondition.combine(objectName, userCondition, idClause);
            }
            return '(' + userCondition + ') AND ' + idClause;
        }
        if (idClause != null) {
            return idClause;
        }
        return userCondition;
    }

    /**
     * Report ID arrives as text so a malformed value fails on the Error Message
     * output instead of faulting the interview during Flow's type conversion.
     */
    @TestVisible
    private static Id toReportId(String raw) {
        String trimmed = raw.trim();
        if (!Pattern.matches('[a-zA-Z0-9]{15}|[a-zA-Z0-9]{18}', trimmed)) {
            throw new DocGenException('Invalid Report ID supplied: ' + trimmed);
        }
        Id reportId = (Id) trimmed;
        if (reportId.getSObjectType() != Report.SObjectType) {
            throw new DocGenException('Report ID must be the ID of a saved Salesforce report (00O...).');
        }
        return reportId;
    }

    @TestVisible
    private static Boolean hasNonBlankRecordId(List<String> recordIds) {
        if (recordIds == null) {
            return false;
        }
        for (String raw : recordIds) {
            if (String.isNotBlank(raw)) {
                return true;
            }
        }
        return false;
    }
}
