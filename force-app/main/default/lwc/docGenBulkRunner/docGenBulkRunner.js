import { LightningElement, track, wire } from 'lwc';
import { ShowToastEvent } from 'lightning/platformShowToastEvent';
import { NavigationMixin } from 'lightning/navigation';
import LightningConfirm from 'lightning/confirm';
import { refreshApex } from '@salesforce/apex';
import CURRENT_USER_ID from '@salesforce/user/Id';
import { downloadBase64, extractWhereClause } from 'c/docGenUtils';
import getBulkTemplates from '@salesforce/apex/DocGenBulkController.getBulkTemplates';
import validateTemplateFilter from '@salesforce/apex/DocGenBulkController.validateTemplateFilter';
import submitJob from '@salesforce/apex/DocGenBulkController.submitJobWithOptions';
import previewReport from '@salesforce/apex/DocGenBulkController.previewReport';
import submitReportJob from '@salesforce/apex/DocGenBulkController.submitReportJobWithOptions';
import templateHasPostGenerationUpdates from '@salesforce/apex/DocGenBulkController.templateHasPostGenerationUpdates';
import getAvailableReports from '@salesforce/apex/DocGenController.getAvailableReports';
import submitBrowserMergeJob from '@salesforce/apex/DocGenBulkController.submitBrowserMergeJobWithIndividualFiles';
import retryBrowserMergeJob from '@salesforce/apex/DocGenBulkController.retryBrowserMergeJob';
import getBrowserMergeDownloadUrl from '@salesforce/apex/DocGenBulkController.getBrowserMergeDownloadUrl';
import cancelJob from '@salesforce/apex/DocGenBulkController.cancelJob';
import canCancelAnyJob from '@salesforce/apex/DocGenBulkController.canCancelAnyJob';
import submitBrowserReportJob from '@salesforce/apex/DocGenBulkController.submitBrowserReportJobWithIndividualFiles';
import getSortableFields from '@salesforce/apex/DocGenBulkController.getSortableFields';
import getJobStatus from '@salesforce/apex/DocGenBulkController.getJobStatus';
import getSavedQueries from '@salesforce/apex/DocGenBulkController.getSavedQueries';
import saveQuery from '@salesforce/apex/DocGenBulkController.saveQuery';
import deleteQuery from '@salesforce/apex/DocGenBulkController.deleteQuery';
import getRecentJobs from '@salesforce/apex/DocGenBulkController.getRecentJobs';
import analyzeJob from '@salesforce/apex/DocGenBulkController.analyzeJob';
import generatePdf from '@salesforce/apex/DocGenController.generatePdf';
import BASE_OBJ_FIELD from '@salesforce/schema/DocGen_Template__c.Base_Object_API__c';
import SQ_CONDITION_FIELD from '@salesforce/schema/DocGen_Saved_Query__c.Query_Condition__c';
import SQ_DESC_FIELD from '@salesforce/schema/DocGen_Saved_Query__c.Description__c';
import OUT_FMT_FIELD from '@salesforce/schema/DocGen_Template__c.Output_Format__c';
import TEMPLATE_TYPE_FIELD from '@salesforce/schema/DocGen_Template__c.Type__c';
import QCONFIG_FIELD from '@salesforce/schema/DocGen_Template__c.Query_Config__c';
import JOB_LABEL_FIELD from '@salesforce/schema/DocGen_Job__c.Label__c';
import JOB_STATUS_FIELD from '@salesforce/schema/DocGen_Job__c.Status__c';
import JOB_SUCCESS_FIELD from '@salesforce/schema/DocGen_Job__c.Success_Count__c';
import JOB_ERROR_LOG_FIELD from '@salesforce/schema/DocGen_Job__c.Error_Log__c';
import JOB_ERROR_FIELD from '@salesforce/schema/DocGen_Job__c.Error_Count__c';
import JOB_TOTAL_FIELD from '@salesforce/schema/DocGen_Job__c.Total_Records__c';
import JOB_BROWSER_MERGE_FIELD from '@salesforce/schema/DocGen_Job__c.Browser_Merge__c';
import JOB_PARENT_RECORD_FIELD from '@salesforce/schema/DocGen_Job__c.Parent_Record_Id__c';

const POLL_INTERVAL_MS = 5000;
const TERMINAL_STATUSES = ['Completed', 'Failed', 'Completed with Errors', 'Cancelled'];
// Statuses a bulk job can still be cancelled from (mirrors DocGenJobCancel.CANCELLABLE_STATUSES).
const CANCELLABLE_STATUSES = ['Queued', 'Processing', 'Recovering'];
const BROWSER_MERGE_MODE = 'browserMerge';
// #740 — browser merge whose per-record PDFs are also saved to each record and the job's Files.
const BROWSER_MERGE_INDIVIDUAL_MODE = 'browserMergeIndividual';
const BROWSER_PDF_TEMPLATE_TYPES = ['HTML', 'Canvas', 'Word'];

export default class DocGenBulkRunner extends NavigationMixin(LightningElement) {
    @track templates = [];
    @track selectedTemplateId;
    @track baseObject;
    @track condition = '';
    @track recordCount = null;
    @track isValidating = false;

    recordSource = 'report';
    reportSearchTerm = '';
    reportMatches = [];
    reportId = '';
    reportTruncated = false;
    allowTruncatedReport = false;
    reportSearchTimer;
    reportSearchVersion = 0;
    reportsLoaded = false;
    isLoadingReports = false;

    // Sort order — decides the page order of a combined PDF, because the batch
    // processes records in query order and the merge assembles in that sequence.
    @track sortFieldOptions = [];
    @track sortField = '';
    @track sortDirection = 'ASC';

    @track jobId;
    @track jobStatus;
    @track jobProgress = {};
    @track isProcessing = false;
    @track jobBrowserActions = {};
    isOpeningBrowserDownload = false;
    isRetryingBrowserMerge = false;
    jobCanCancel = false;
    isCancellingJob = false;
    // A Portwood administrator can cancel jobs other people started.
    canCancelAny = false;

    // Saved Queries State
    @track savedQueries = [];
    @track isSaveModalOpen = false;
    newQueryName = '';
    newQueryDesc = '';

    // Job history for display
    @track completedJobs = [];

    _pollTimer;

    // Wire Templates
    _wiredTemplateResult;
    _templateDataMap = {};

    @wire(canCancelAnyJob)
    wiredCanCancelAny({ data }) {
        if (data === undefined) return;
        this.canCancelAny = data === true;
        this.recentJobs = this.recentJobs.map((rj) => ({
            ...rj,
            canCancel: rj.cancellable && (rj.mine || this.canCancelAny)
        }));
    }

    @wire(getBulkTemplates)
    wiredTemplates(result) {
        this._wiredTemplateResult = result;
        if (result.data) {
            this._templateDataMap = {};
            this.templates = result.data.map((t) => {
                this._templateDataMap[t.Id] = t;
                return {
                    label:
                        t.Name +
                        ' (' +
                        t[BASE_OBJ_FIELD.fieldApiName] +
                        ' \u2022 ' +
                        (t[OUT_FMT_FIELD.fieldApiName] || 'Document') +
                        ')',
                    value: t.Id,
                    baseObject: t[BASE_OBJ_FIELD.fieldApiName]
                };
            });
        } else if (result.error) {
            this.showToast('Error', 'Failed to load templates', 'error');
        }
    }

    @track templateSearchTerm = '';
    @track showTemplateDropdown = false;
    _templatePickerClicked = false;
    @track selectedTemplateName = '';

    // Sample record + Preview state
    @track sampleRecordId = '';
    @track isGeneratingPreview = false;

    // Recent jobs from server
    @track recentJobs = [];
    @track jobLabel = '';
    @track batchSize = 1;
    @track outputMode = 'combined'; // 'individual', 'combined', 'both', 'browserMerge', 'browserMergeIndividual'
    @track jobSearchTerm = '';

    // Job analysis state
    @track analysis = null;
    @track isAnalyzing = false;
    @track filterValidated = false;

    get analysisIcon() {
        if (!this.analysis) return 'utility:info';
        return this.analysis.canProceed ? 'utility:success' : 'utility:error';
    }

    get analysisVariant() {
        if (!this.analysis) return '';
        return this.analysis.canProceed ? 'success' : 'error';
    }

    get analysisItems() {
        if (!this.analysis || !this.analysis.items) return [];
        return this.analysis.items.map((item) => ({
            ...item,
            iconName:
                item.status === 'ok'
                    ? 'utility:success'
                    : item.status === 'warning'
                      ? 'utility:warning'
                      : 'utility:error',
            iconVariant: item.status === 'ok' ? 'success' : item.status === 'warning' ? 'warning' : 'error'
        }));
    }

    async runAnalysis() {
        if (!this.selectedTemplateId || !this.recordCount) return;

        const request = {};
        this._analysisRequest = request;
        this.isAnalyzing = true;
        try {
            const analysis = await analyzeJob({
                templateId: this.selectedTemplateId,
                recordCount: this.recordCount,
                batchSize: this.batchSize || 1,
                mergePdf: this.mergePdf || false,
                duplexPadding: (this.mergePdf && this.duplexPadding) || false
            });
            if (this._analysisRequest === request) this.analysis = analysis;
        } catch (error) {
            console.error('Job analysis failed', error);
        } finally {
            if (this._analysisRequest === request) this.isAnalyzing = false;
        }
    }

    get filteredTemplates() {
        const term = (this.templateSearchTerm || '').toLowerCase();
        if (!term) return this.templates;
        return this.templates.filter((t) => t.label.toLowerCase().includes(term));
    }

    get canPreview() {
        return this.selectedTemplateId && this.sampleRecordId;
    }

    /**
     * Single-item list used to key the sample-record picker by base object.
     *
     * lightning-record-picker reads object-api-name at construction. Because the
     * picker lives inside an if:true={baseObject} that stays true across a template
     * switch, LWC reused the same instance and it kept searching the PREVIOUS
     * template's object. Iterating a list keyed on baseObject forces a real teardown
     * and rebuild whenever the object changes.
     */
    get recordPickerKeys() {
        return this.baseObject ? [{ key: this.baseObject, objectApiName: this.baseObject }] : [];
    }

    handleSampleRecordChange(event) {
        this.sampleRecordId = event.detail.recordId;
    }

    handleTemplateSearch(event) {
        this.templateSearchTerm = event.detail.value || event.target.value || '';
        this.showTemplateDropdown = this.templateSearchTerm.length > 0 || this.templates.length <= 20;
    }

    handleTemplateSearchFocus() {
        this.showTemplateDropdown = true;
    }

    // Marks clicks inside the template picker so the document listener below
    // can tell them apart from clicks elsewhere on the page.
    handleTemplatePickerClick() {
        this._templatePickerClicked = true;
    }

    // Closes the template list when the user clicks anywhere outside the picker
    // without choosing a template.
    _closeTemplateDropdownOnOutsideClick = () => {
        if (this._templatePickerClicked) {
            this._templatePickerClicked = false;
            return;
        }
        this.showTemplateDropdown = false;
    };

    handleTemplateSelect(event) {
        if (this.recordSelectionDisabled) return;
        const templateId = event.currentTarget.dataset.id;
        this.selectedTemplateId = templateId;
        this.showTemplateDropdown = false;

        const selected = this.templates.find((t) => t.value === templateId);
        if (selected) {
            this.baseObject = selected.baseObject;
            this.selectedTemplateName = selected.label;
            this.templateSearchTerm = '';
            this.resetValidation();
            this.reportId = '';
            this.reportSearchTerm = '';
            if (this.usesReport) this.queueReportSearch(0);
            this.resetUnsupportedBrowserMerge();
            // The sample record belongs to the PREVIOUS template's base object. Left in
            // place it kept the Preview button enabled against a record of the wrong
            // sObject type, and handed the record picker a value it cannot resolve.
            this.sampleRecordId = '';
            this.resetSortForNewObject();
            this.loadSavedQueries();
            this.applyAutoFilter();
        }
        this.loadPostGenerationUpdates();
    }

    // #705 — post-generation field updates. The switch appears only when the
    // selected template has updates and the output mode saves a file to each
    // record (a combined PDF alone does not, so nothing would be updated).
    @track templateHasRecordUpdates = false;
    @track updateRecordsAfterGenerating = true;

    async loadPostGenerationUpdates() {
        const templateId = this.selectedTemplateId;
        this.templateHasRecordUpdates = false;
        this.updateRecordsAfterGenerating = true;
        if (!templateId) return;
        try {
            const has = await templateHasPostGenerationUpdates({ templateId });
            // Ignore a late answer for a template the user has already moved off.
            if (templateId === this.selectedTemplateId) {
                this.templateHasRecordUpdates = has === true;
            }
        } catch (e) {
            this.templateHasRecordUpdates = false;
        }
    }

    get showRecordUpdatesToggle() {
        return this.templateHasRecordUpdates && !this.browserMerge && !this.mergeOnly;
    }

    handleUpdateRecordsChange(event) {
        this.updateRecordsAfterGenerating = event.target.checked;
    }

    handleRefreshTemplates() {
        refreshApex(this._wiredTemplateResult);
    }

    // Preview — generates a real PDF sample via the heap-efficient Blob.toPdf() path
    async handlePreviewSample() {
        if (!this.selectedTemplateId || !this.sampleRecordId) return;

        this.isGeneratingPreview = true;
        this.showToast('Info', 'Generating sample PDF...', 'info');

        try {
            const result = await generatePdf({
                templateId: this.selectedTemplateId,
                recordId: this.sampleRecordId,
                saveToRecord: false
            });

            if (!result || !result.base64) {
                throw new Error('PDF generation returned empty result.');
            }

            // Download the PDF
            downloadBase64(result.base64, 'Sample_' + (result.title || 'Document') + '.pdf', 'application/pdf');

            this.showToast('Success', 'Sample PDF downloaded', 'success');
        } catch (error) {
            const msg = error.body ? error.body.message : error.message || 'Could not generate preview.';
            this.showToast('Preview Error', msg, 'error');
        } finally {
            this.isGeneratingPreview = false;
        }
    }

    connectedCallback() {
        this.loadRecentJobs();
        document.addEventListener('click', this._closeTemplateDropdownOnOutsideClick);
    }

    disconnectedCallback() {
        clearTimeout(this.reportSearchTimer);
        this.reportSearchVersion++;
        this.stopPolling();
        document.removeEventListener('click', this._closeTemplateDropdownOnOutsideClick);
    }

    loadRecentJobs() {
        return getRecentJobs()
            .then((data) => {
                this.recentJobs = data.map((j) =>
                    this.withCancel(j, {
                        id: j.Id,
                        name: j.Name,
                        label: j[JOB_LABEL_FIELD.fieldApiName] || '',
                        templateName: j.Template__r ? j.Template__r.Name : '',
                        outputFormat: j.Template__r ? j.Template__r[OUT_FMT_FIELD.fieldApiName] : '',
                        status: j[JOB_STATUS_FIELD.fieldApiName],
                        success: j[JOB_SUCCESS_FIELD.fieldApiName] || 0,
                        error: j[JOB_ERROR_FIELD.fieldApiName] || 0,
                        total: j[JOB_TOTAL_FIELD.fieldApiName] || 0,
                        date: new Date(j.CreatedDate).toLocaleDateString(),
                        isRunning: !TERMINAL_STATUSES.includes(j[JOB_STATUS_FIELD.fieldApiName]),
                        displayName: j[JOB_LABEL_FIELD.fieldApiName] || (j.Template__r ? j.Template__r.Name : j.Name),
                        ...this.browserMergeActions(j)
                    })
                );
            })
            .catch(() => {});
    }

    get hasRecentJobs() {
        return this.filteredRecentJobs.length > 0;
    }

    get hasNoSearchResults() {
        return this.jobSearchTerm && this.filteredRecentJobs.length === 0;
    }

    handleJobLabelChange(event) {
        this.jobLabel = event.target.value;
    }

    handleBatchSizeChange(event) {
        const val = parseInt(event.target.value, 10);
        this.batchSize = val >= 1 && val <= 200 ? val : 1;
        if (this.filterValidated) this.runAnalysis();
    }

    get outputModeOptions() {
        const options = [
            { label: 'Individual Files', value: 'individual' },
            { label: 'Print-Ready Packet', value: 'combined' },
            { label: 'Combined + Individual', value: 'both' }
        ];
        // Both browser modes need an HTML, Canvas or Word template with PDF output, or a
        // native Word (.docx) template (#736). Excel and PowerPoint cannot be merged.
        if (this.supportsBrowserMerge) {
            options.push({ label: 'Merge in Browser', value: BROWSER_MERGE_MODE });
            options.push({
                label: 'Merge in Browser + Individual Files',
                value: BROWSER_MERGE_INDIVIDUAL_MODE
            });
        }
        return options;
    }

    _isWordNativeTemplate(template) {
        return (
            template?.[TEMPLATE_TYPE_FIELD.fieldApiName] === 'Word' &&
            template?.[OUT_FMT_FIELD.fieldApiName] === 'Native'
        );
    }

    get isWordOutputSelected() {
        return this._isWordNativeTemplate(this._templateDataMap[this.selectedTemplateId]);
    }

    get supportsBrowserMerge() {
        const template = this._templateDataMap[this.selectedTemplateId];
        if (!template) return false;
        const format = template[OUT_FMT_FIELD.fieldApiName];
        const type = template[TEMPLATE_TYPE_FIELD.fieldApiName];
        return (format === 'PDF' && BROWSER_PDF_TEMPLATE_TYPES.includes(type)) || this._isWordNativeTemplate(template);
    }

    get browserMerge() {
        return this.outputMode === BROWSER_MERGE_MODE || this.outputMode === BROWSER_MERGE_INDIVIDUAL_MODE;
    }

    get keepIndividualFiles() {
        return this.outputMode === BROWSER_MERGE_INDIVIDUAL_MODE;
    }

    resetUnsupportedBrowserMerge() {
        this._analysisRequest = null;
        this.isAnalyzing = false;
        if (this.browserMerge && !this.supportsBrowserMerge) this.outputMode = 'individual';
    }

    handleOutputModeChange(event) {
        this.outputMode = event.detail.value;
        if (!this.showDuplexPadding) {
            this.duplexPadding = false;
        }
        if (this.filterValidated) {
            this.analysis = null;
            this.runAnalysis();
        }
    }

    // Duplex padding (#382) — Combined PDF only. Appends one blank page to any
    // odd-length document before the merge so it starts on the front of a sheet.
    @track duplexPadding = false;

    get showDuplexPadding() {
        return this.mergePdf || (this.browserMerge && !this.isWordOutputSelected);
    }

    handleDuplexPaddingChange(event) {
        this.duplexPadding = event.target.checked;
        if (this.filterValidated) {
            this.runAnalysis();
        }
    }

    get mergePdf() {
        return this.outputMode === 'combined' || this.outputMode === 'both';
    }

    get mergeOnly() {
        return this.outputMode === 'combined';
    }

    handleJobSearchChange(event) {
        this.jobSearchTerm = event.target.value;
    }

    get filteredRecentJobs() {
        if (!this.jobSearchTerm) return this.recentJobs;
        const term = this.jobSearchTerm.toLowerCase();
        return this.recentJobs.filter(
            (j) =>
                j.displayName.toLowerCase().includes(term) ||
                j.templateName.toLowerCase().includes(term) ||
                j.status.toLowerCase().includes(term)
        );
    }

    handleViewJob(event) {
        const jobId = event.currentTarget.dataset.jobid;
        if (!jobId) return;
        this[NavigationMixin.Navigate]({
            type: 'standard__recordPage',
            attributes: {
                recordId: jobId,
                objectApiName: 'DocGen_Job__c',
                actionName: 'view'
            }
        });
    }

    // A bulk job still running in a status the cancel can stop. Single-record
    // giant-query jobs (they carry Parent_Record_Id__c) cannot be cancelled.
    isCancellableJob(job) {
        return (
            CANCELLABLE_STATUSES.includes(job[JOB_STATUS_FIELD.fieldApiName]) &&
            !job[JOB_PARENT_RECORD_FIELD.fieldApiName]
        );
    }

    isMyJob(job) {
        return job.OwnerId === CURRENT_USER_ID || job.CreatedById === CURRENT_USER_ID;
    }

    canCancelJob(job) {
        return this.isCancellableJob(job) && (this.isMyJob(job) || this.canCancelAny);
    }

    withCancel(job, row) {
        const cancellable = this.isCancellableJob(job);
        const mine = this.isMyJob(job);
        return { ...row, cancellable, mine, canCancel: cancellable && (mine || this.canCancelAny) };
    }

    async handleCancelJob(event) {
        event.stopPropagation();
        const jobId = event.currentTarget.dataset.jobid;
        if (!jobId || this.isCancellingJob) return;
        const confirmed = await LightningConfirm.open({
            label: 'Cancel this job?',
            message:
                'Portwood stops generating documents for this job and deletes the documents it already generated, including any saved to records. A cancelled job cannot be restarted.',
            theme: 'warning'
        });
        if (!confirmed) return;
        this.isCancellingJob = true;
        try {
            await cancelJob({ jobId });
            this.showToast('Job cancelled', 'The job has stopped. Its generated documents are being deleted.', 'info');
            if (jobId === this.jobId) {
                await this.pollJob();
            }
            this.loadRecentJobs();
        } catch (error) {
            this.showToast(
                'Cancel Error',
                error.body?.message || error.message || 'Could not cancel the job.',
                'error'
            );
            this.loadRecentJobs();
        } finally {
            this.isCancellingJob = false;
        }
    }

    browserMergeActions(job) {
        if (job[JOB_BROWSER_MERGE_FIELD.fieldApiName] !== true || job.OwnerId !== CURRENT_USER_ID) return {};
        const status = job[JOB_STATUS_FIELD.fieldApiName];
        const success = job[JOB_SUCCESS_FIELD.fieldApiName] || 0;
        const total = job[JOB_TOTAL_FIELD.fieldApiName] || 0;
        const isWord = this._isWordNativeTemplate(job.Template__r);
        return {
            downloadReady:
                status === 'Completed' && success > 0 && success === total && !job[JOB_ERROR_FIELD.fieldApiName],
            retryReady:
                total > 0 &&
                job.CreatedById === CURRENT_USER_ID &&
                (status === 'Failed' || status === 'Completed with Errors'),
            downloadLabel: isWord ? 'Download merged Word' : 'Download merged PDF',
            retryLabel: isWord ? 'Retry missing docs' : 'Retry missing PDFs'
        };
    }

    async handleOpenBrowserDownload(event) {
        event.stopPropagation();
        const jobId = event.currentTarget.dataset.jobid;
        if (!jobId || this.isOpeningBrowserDownload) return;
        this.isOpeningBrowserDownload = true;
        try {
            const url = await getBrowserMergeDownloadUrl({ jobId });
            // Load the authenticated Visualforce page at the top level for browser file storage.
            window.location.assign(url);
        } catch (error) {
            this.showToast(
                'Download Error',
                error.body?.message || error.message || 'Could not open the PDF download.',
                'error'
            );
        } finally {
            this.isOpeningBrowserDownload = false;
        }
    }

    get isBrowserRetryDisabled() {
        return this.isProcessing || this.isRetryingBrowserMerge;
    }

    async handleRetryBrowserMerge(event) {
        event.stopPropagation();
        const jobId = event.currentTarget.dataset.jobid;
        if (!jobId || this.isBrowserRetryDisabled) return;
        this.isRetryingBrowserMerge = true;
        try {
            await retryBrowserMergeJob({ jobId });
            this.jobId = jobId;
            this.jobStatus = 'Queued';
            this.jobProgress = { success: 0, error: 0, total: 0, percent: 0 };
            this.jobBrowserActions = {};
            this.isProcessing = true;
            this.startPolling();
            this.loadRecentJobs();
        } catch (error) {
            this.showToast(
                'Retry Error',
                error.body?.message || error.message || 'Could not retry the missing PDFs.',
                'error'
            );
        } finally {
            this.isRetryingBrowserMerge = false;
        }
    }

    handleTemplateChange(event) {
        this.selectedTemplateId = event.detail.value;
        const selected = this.templates.find((t) => t.value === this.selectedTemplateId);
        if (selected) {
            this.baseObject = selected.baseObject;
            this.resetValidation();
            this.reportId = '';
            this.reportSearchTerm = '';
            if (this.usesReport) this.queueReportSearch(0);
            this.resetUnsupportedBrowserMerge();
            // See handleTemplateSelect — a stale sample record from the previous
            // template's object must not survive the switch.
            this.sampleRecordId = '';
            this.resetSortForNewObject();
            this.loadSavedQueries();
            this.applyAutoFilter();
        }
        this.loadPostGenerationUpdates();
    }

    loadSavedQueries() {
        return getSavedQueries({ templateId: this.selectedTemplateId })
            .then((data) => {
                // Normalize to namespace-free keys — raw SObject keys are
                // portwoodglobal__-prefixed in subscriber orgs, so reading
                // q.Query_Condition__c directly only works unpackaged.
                this.savedQueries = (data || []).map((q) => ({
                    Id: q.Id,
                    Name: q.Name,
                    condition: q[SQ_CONDITION_FIELD.fieldApiName],
                    description: q[SQ_DESC_FIELD.fieldApiName]
                }));
            })
            .catch(() => {});
    }

    /**
     * Extracts a WHERE clause from the selected template's Query_Config__c
     * and applies it as the current condition. Auto-saves as a saved query
     * if not already present.
     */
    async applyAutoFilter() {
        const tmplData = this._templateDataMap[this.selectedTemplateId];
        if (!tmplData || !tmplData[QCONFIG_FIELD.fieldApiName]) return;

        const autoFilter = extractWhereClause(tmplData[QCONFIG_FIELD.fieldApiName]);
        if (!autoFilter) return;

        this.condition = autoFilter;
        this.showToast('Filter Applied', 'Report filter loaded.', 'info');

        // Wait for THIS template's saved queries — the dedupe below otherwise
        // races the in-flight load and re-saves 'From Report' on every select.
        await this.loadSavedQueries();
        const existingMatch = this.savedQueries.find((q) => q.condition === autoFilter);
        if (!existingMatch) {
            // CxSAST: CSRF protection handled by Salesforce Aura/LWC framework
            saveQuery({
                templateId: this.selectedTemplateId,
                label: 'From Report',
                description: 'Auto-saved from report import',
                condition: autoFilter
            })
                .then(() => this.loadSavedQueries())
                .catch(() => {});
        }
    }

    handleLoadQuery(event) {
        const queryId = event.target.dataset.id;
        const query = this.savedQueries.find((q) => q.Id === queryId);
        if (query) {
            this.condition = query.condition;
            this.recordCount = null;
            this.analysis = null;
            this.filterValidated = false;
        }
    }

    // CxSAST: CSRF protection handled by Salesforce Aura/LWC framework
    handleDeleteQuery(event) {
        const queryId = event.target.dataset.id;
        if (!confirm('Are you sure you want to delete this saved query?')) return;

        // CxSAST: CSRF protection handled by Salesforce Aura/LWC framework
        deleteQuery({ queryId })
            .then(() => {
                this.showToast('Success', 'Query deleted', 'success');
                this.loadSavedQueries();
            })
            .catch(() => {
                this.showToast('Error', 'Failed to delete query', 'error');
            });
    }

    // --- Save Modal ---
    openSaveModal() {
        if (!this.condition) {
            this.showToast('Warning', 'Please enter a condition first.', 'warning');
            return;
        }
        this.newQueryName = '';
        this.newQueryDesc = '';
        this.isSaveModalOpen = true;
    }

    closeSaveModal() {
        this.isSaveModalOpen = false;
    }

    handleNewQueryNameChange(event) {
        this.newQueryName = event.target.value;
    }
    handleNewQueryDescChange(event) {
        this.newQueryDesc = event.target.value;
    }

    // CxSAST: CSRF protection handled by Salesforce Aura/LWC framework
    handleSaveQuery() {
        if (!this.newQueryName) {
            this.showToast('Error', 'Please enter a name.', 'error');
            return;
        }

        // CxSAST: CSRF protection handled by Salesforce Aura/LWC framework
        saveQuery({
            templateId: this.selectedTemplateId,
            label: this.newQueryName,
            description: this.newQueryDesc,
            condition: this.condition
        })
            .then(() => {
                this.showToast('Success', 'Query saved.', 'success');
                this.isSaveModalOpen = false;
                this.loadSavedQueries();
            })
            .catch((error) => {
                this.showToast('Error', error.body ? error.body.message : error.message, 'error');
            });
    }

    handleConditionChange(event) {
        this.condition = event.detail.value || event.target.value; // Support both
        this.recordCount = null;
        this.analysis = null;
        this.filterValidated = false;
    }

    // --- Sort order ---

    /**
     * Clears the sort selection and reloads the picker for the newly selected
     * template's base object. The old field list belongs to the old object, and a
     * stale selection would be rejected at submit time.
     */
    resetSortForNewObject() {
        this.sortField = '';
        this.sortDirection = 'ASC';
        this.sortFieldOptions = [];
        this.loadSortableFields();
    }

    async loadSortableFields() {
        if (!this.baseObject) return;
        try {
            const fields = await getSortableFields({ objectName: this.baseObject });
            this.sortFieldOptions = fields.map((f) => ({ label: f.label, value: f.value }));
        } catch (error) {
            // Non-fatal — the job still runs, just in the previous unordered way.
            // A toast here would fire on every template click for an object whose
            // describe the running user cannot read.
            this.sortFieldOptions = [];
        }
    }

    get sortDirectionOptions() {
        return [
            { label: 'Ascending (A→Z, oldest first)', value: 'ASC' },
            { label: 'Descending (Z→A, newest first)', value: 'DESC' }
        ];
    }

    get hasSortFields() {
        return this.sortFieldOptions.length > 0;
    }

    get isSortSelected() {
        return !!this.sortField;
    }

    /** The ORDER BY clause sent to Apex; empty keeps the historical record order. */
    get sortOrderClause() {
        return this.sortField ? `${this.sortField} ${this.sortDirection}` : '';
    }

    handleSortFieldChange(event) {
        this.sortField = event.detail.value;
    }

    handleSortDirectionChange(event) {
        this.sortDirection = event.detail.value;
    }

    handleClearSort() {
        this.sortField = '';
        this.sortDirection = 'ASC';
    }

    get recordSourceOptions() {
        return [
            { label: 'Salesforce report', value: 'report' },
            { label: 'SOQL filter', value: 'soql' }
        ];
    }

    get usesReport() {
        return this.recordSource === 'report';
    }

    get recordSelectionDisabled() {
        return this.isProcessing || this.isValidating;
    }

    get validateDisabled() {
        return this.recordSelectionDisabled || (this.usesReport && (this.isLoadingReports || !this.reportId));
    }

    get showReportMatches() {
        return !this.reportId && !this.isLoadingReports && this.reportMatches.length > 0;
    }

    get noReportsFound() {
        return !this.reportId && this.reportsLoaded && !this.isLoadingReports && this.reportMatches.length === 0;
    }

    get validateLabel() {
        return this.usesReport ? 'Preview Report Records' : 'Validate Filter';
    }

    get validationHelp() {
        return this.usesReport
            ? 'Preview the report to see how many records are eligible for generation.'
            : 'Validate your filter to enable generation.';
    }

    handleRecordSourceChange(event) {
        this.recordSource = event.detail.value;
        this.resetValidation();
        if (this.usesReport && !this.reportId) this.queueReportSearch(0);
    }

    handleReportSearchTermChange(event) {
        this.reportSearchTerm = event.target.value;
        this.reportId = '';
        this.resetValidation();
        this.queueReportSearch(250);
    }

    queueReportSearch(delay) {
        clearTimeout(this.reportSearchTimer);
        const version = ++this.reportSearchVersion;
        this.isLoadingReports = true;
        this.reportsLoaded = false;
        this.reportMatches = [];
        this.reportSearchTimer = setTimeout(() => this.searchReports(version), delay);
    }

    async searchReports(version) {
        try {
            const reports = await getAvailableReports({ searchTerm: this.reportSearchTerm });
            if (version !== this.reportSearchVersion) return;
            this.reportMatches = reports;
            this.reportsLoaded = true;
        } catch (error) {
            if (version === this.reportSearchVersion && this.usesReport) {
                this.showToast('Report Search Error', error.body?.message || error.message, 'error');
            }
        } finally {
            if (version === this.reportSearchVersion) this.isLoadingReports = false;
        }
    }

    handleReportSelect(event) {
        const report = this.reportMatches.find((match) => match.id === event.currentTarget.dataset.id);
        if (!report || this.recordSelectionDisabled) return;
        this.reportId = report.id;
        this.reportSearchTerm = report.name;
        this.resetValidation();
        this.template.querySelector('[data-report-search]').focus();
    }

    handleAllowTruncatedReportChange(event) {
        this.allowTruncatedReport = event.target.checked;
    }

    resetValidation() {
        this._analysisRequest = null;
        this.isAnalyzing = false;
        this.reportTruncated = false;
        this.allowTruncatedReport = false;
        this.recordCount = null;
        this.analysis = null;
        this.filterValidated = false;
    }

    async handleValidate() {
        if (!this.baseObject || this.validateDisabled) return;
        this.isValidating = true;
        this.resetValidation();
        try {
            let count;
            if (this.usesReport) {
                const result = await previewReport({ templateId: this.selectedTemplateId, reportId: this.reportId });
                count = result.eligibleCount;
                this.reportTruncated = result.truncated;
            } else {
                count = await validateTemplateFilter({
                    templateId: this.selectedTemplateId,
                    condition: this.condition
                });
            }
            this.recordCount = count;
            this.filterValidated = !this.usesReport || count > 0;
            if (!this.reportTruncated) this.showToast('Success', `Found ${count} records.`, 'success');
            // Always run analysis after validation
            await this.runAnalysis();
        } catch (error) {
            this.showToast('Validation Error', error.body ? error.body.message : error.message, 'error');
            this.recordCount = null;
            this.filterValidated = false;
        } finally {
            this.isValidating = false;
        }
    }

    async handleRun() {
        if (this.isRunDisabled) return;

        this.isProcessing = true;
        this.jobStatus = 'Queued';
        this.jobProgress = { success: 0, error: 0, total: 0, percent: 0 };
        this.jobBrowserActions = {};
        this.jobCanCancel = false;

        try {
            // CxSAST: CSRF protection handled by Salesforce Aura/LWC framework
            const common = {
                templateId: this.selectedTemplateId,
                jobLabel: this.jobLabel,
                batchSize: this.batchSize || 1,
                sortOrder: this.sortOrderClause,
                duplexPadding: this.showDuplexPadding && this.duplexPadding
            };
            const options = this.browserMerge
                ? { ...common, keepIndividualFiles: this.keepIndividualFiles }
                : {
                      ...common,
                      mergeOnly: this.mergeOnly,
                      mergePdf: this.mergePdf,
                      skipPostGenerationUpdates: this.showRecordUpdatesToggle && !this.updateRecordsAfterGenerating
                  };
            if (this.usesReport) {
                const submit = this.browserMerge ? submitBrowserReportJob : submitReportJob;
                this.jobId = await submit({
                    ...options,
                    reportId: this.reportId,
                    expectedCount: this.recordCount,
                    allowTruncatedReport: this.allowTruncatedReport
                });
            } else {
                const submit = this.browserMerge ? submitBrowserMergeJob : submitJob;
                this.jobId = await submit({ ...options, condition: this.condition });
            }
            this.showToast('Success', 'Job started. Status will auto-refresh every 5 seconds.', 'success');
            this.startPolling();
        } catch (error) {
            this.showToast('Error', error.body ? error.body.message : error.message, 'error');
            this.isProcessing = false;
            if (this.usesReport) this.resetValidation();
        }
    }

    // --- Polling ---
    startPolling() {
        this.stopPolling();
        // Poll immediately, then every POLL_INTERVAL_MS
        this.pollJob();
        this._pollTimer = setInterval(() => {
            this.pollJob();
        }, POLL_INTERVAL_MS);
    }

    stopPolling() {
        if (this._pollTimer) {
            clearInterval(this._pollTimer);
            this._pollTimer = null;
        }
    }

    async pollJob() {
        const jobId = this.jobId;
        if (!jobId) return;
        try {
            const job = await getJobStatus({ jobId });
            if (jobId !== this.jobId) return;
            this._pollFailures = 0;
            this.jobStatus = job[JOB_STATUS_FIELD.fieldApiName];
            this.jobBrowserActions = this.browserMergeActions(job);
            this.jobCanCancel = this.canCancelJob(job);
            const total = job[JOB_TOTAL_FIELD.fieldApiName] || 0;
            const current = (job[JOB_SUCCESS_FIELD.fieldApiName] || 0) + (job[JOB_ERROR_FIELD.fieldApiName] || 0);
            this.jobProgress = {
                success: job[JOB_SUCCESS_FIELD.fieldApiName] || 0,
                error: job[JOB_ERROR_FIELD.fieldApiName] || 0,
                total: total,
                errorLog: job[JOB_ERROR_LOG_FIELD.fieldApiName],
                percent: total > 0 ? Math.floor((current / total) * 100) : 0
            };

            if (TERMINAL_STATUSES.includes(this.jobStatus)) {
                this.stopPolling();
                this.isProcessing = false;
                // A cancel already showed its own toast (handleCancelJob).
                if (this.jobStatus !== 'Cancelled') {
                    const variant =
                        this.jobStatus === 'Completed' ? 'success' : this.jobStatus === 'Failed' ? 'error' : 'warning';
                    this.showToast(
                        'Job Finished',
                        `Status: ${this.jobStatus} — ${this.jobProgress.success} succeeded, ${this.jobProgress.error} failed`,
                        variant
                    );
                }
                this.loadRecentJobs();
            }
        } catch {
            if (jobId !== this.jobId) return;
            // Tolerate transient poll failures (session refresh, network blip) —
            // the batch keeps running server-side. Only give up after several in
            // a row, and say so instead of freezing the progress card forever.
            this._pollFailures = (this._pollFailures || 0) + 1;
            if (this._pollFailures >= 3) {
                this.stopPolling();
                this.isProcessing = false;
                this.showToast(
                    'Status updates interrupted',
                    'The job is still running server-side. Check Portwood Jobs (Recent Jobs below) for the final result.',
                    'warning'
                );
            }
        }
    }

    // --- New Job ---
    handleNewJob() {
        this.stopPolling();
        // Archive completed job info
        if (this.jobId && this.jobStatus) {
            this.completedJobs = [
                {
                    id: this.jobId,
                    status: this.jobStatus,
                    success: this.jobProgress.success || 0,
                    error: this.jobProgress.error || 0,
                    total: this.jobProgress.total || 0
                },
                ...this.completedJobs
            ].slice(0, 5); // Keep last 5
        }
        this.jobId = null;
        this.jobStatus = null;
        this.jobProgress = {};
        this.jobBrowserActions = {};
        this.jobCanCancel = false;
        this.isProcessing = false;
    }

    get hasCompletedJobs() {
        return this.completedJobs.length > 0;
    }

    get isJobFinished() {
        return this.jobStatus && TERMINAL_STATUSES.includes(this.jobStatus);
    }

    get jobStatusVariant() {
        if (this.jobStatus === 'Completed') return 'success';
        if (this.jobStatus === 'Failed') return 'error';
        if (this.jobStatus === 'Completed with Errors' || this.jobStatus === 'Cancelled') return 'warning';
        return 'inverse';
    }

    showToast(title, message, variant) {
        this.dispatchEvent(new ShowToastEvent({ title, message, variant }));
    }

    get isRunDisabled() {
        return (
            !this.selectedTemplateId ||
            this.validateDisabled ||
            !this.filterValidated ||
            (this.reportTruncated && !this.allowTruncatedReport) ||
            this.isRetryingBrowserMerge ||
            this.isAnalyzing ||
            (this.browserMerge && !this.supportsBrowserMerge) ||
            (this.analysis && !this.analysis.canProceed)
        );
    }
}
