import { LightningElement, api } from 'lwc';
import { ShowToastEvent } from 'lightning/platformShowToastEvent';
import LightningConfirm from 'lightning/confirm';
import { notifyRecordUpdateAvailable } from 'lightning/uiRecordApi';
import getJobActions from '@salesforce/apex/DocGenBulkController.getJobActions';
import cancelJob from '@salesforce/apex/DocGenBulkController.cancelJob';
import retryBrowserMergeJob from '@salesforce/apex/DocGenBulkController.retryBrowserMergeJob';
import getBrowserMergeDownloadUrl from '@salesforce/apex/DocGenBulkController.getBrowserMergeDownloadUrl';

const POLL_INTERVAL_MS = 5000;

/**
 * Job record page actions: download the browser-merged PDF, retry missing PDFs,
 * or cancel a running job. The same actions as Bulk Generation's Recent Jobs.
 */
export default class DocGenJobActions extends LightningElement {
    @api recordId;

    actions = {};
    loaded = false;
    isBusy = false;
    errorMessage;
    _pollTimer;
    _lastStatus;

    connectedCallback() {
        this.refresh();
    }

    disconnectedCallback() {
        this.stopPolling();
    }

    async refresh() {
        if (!this.recordId) return;
        try {
            const actions = (await getJobActions({ jobId: this.recordId })) || {};
            const statusChanged = this.loaded && actions.status !== this._lastStatus;
            this.actions = actions;
            this._lastStatus = actions.status;
            this.loaded = true;
            this.errorMessage = undefined;
            if (statusChanged) {
                // Refresh the record's own fields (Status, counts) on the page.
                notifyRecordUpdateAvailable([{ recordId: this.recordId }]);
            }
            if (actions.isRunning) {
                this.startPolling();
            } else {
                this.stopPolling();
            }
        } catch (error) {
            this.stopPolling();
            this.loaded = true;
            this.errorMessage = this.messageOf(error, 'Could not read this job.');
        }
    }

    startPolling() {
        if (this._pollTimer) return;
        this._pollTimer = setInterval(() => this.refresh(), POLL_INTERVAL_MS);
    }

    stopPolling() {
        if (this._pollTimer) {
            clearInterval(this._pollTimer);
            this._pollTimer = null;
        }
    }

    get hasActions() {
        return this.actions.downloadReady || this.actions.retryReady || this.actions.canCancel;
    }

    get emptyMessage() {
        if (this.actions.status === 'Cancelled') return 'This job was cancelled.';
        if (this.actions.isRunning) return 'This job is still running.';
        return 'There are no actions for this job.';
    }

    async handleDownload() {
        if (this.isBusy) return;
        this.isBusy = true;
        try {
            const url = await getBrowserMergeDownloadUrl({ jobId: this.recordId });
            // Load the authenticated Visualforce page at the top level for browser file storage.
            window.location.assign(url);
        } catch (error) {
            this.toast('Download Error', this.messageOf(error, 'Could not open the PDF download.'), 'error');
        } finally {
            this.isBusy = false;
        }
    }

    async handleRetry() {
        if (this.isBusy) return;
        this.isBusy = true;
        try {
            await retryBrowserMergeJob({ jobId: this.recordId });
            this.toast('Retry started', 'Portwood is generating the missing PDFs.', 'success');
            await this.refresh();
        } catch (error) {
            this.toast('Retry Error', this.messageOf(error, 'Could not retry the missing PDFs.'), 'error');
        } finally {
            this.isBusy = false;
        }
    }

    async handleCancel() {
        if (this.isBusy) return;
        const confirmed = await LightningConfirm.open({
            label: 'Cancel this job?',
            message:
                'Portwood stops generating documents for this job and deletes the documents it already generated, including any saved to records. A cancelled job cannot be restarted.',
            theme: 'warning'
        });
        if (!confirmed) return;
        this.isBusy = true;
        try {
            await cancelJob({ jobId: this.recordId });
            this.toast('Job cancelled', 'The job has stopped. Its generated documents are being deleted.', 'info');
            await this.refresh();
        } catch (error) {
            this.toast('Cancel Error', this.messageOf(error, 'Could not cancel the job.'), 'error');
            await this.refresh();
        } finally {
            this.isBusy = false;
        }
    }

    messageOf(error, fallback) {
        return error?.body?.message || error?.message || fallback;
    }

    toast(title, message, variant) {
        this.dispatchEvent(new ShowToastEvent({ title, message, variant }));
    }
}
