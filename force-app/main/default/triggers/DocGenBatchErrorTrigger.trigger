/**
 * #728: Salesforce publishes BatchApexErrorEvent when a batch that raises platform
 * events (DocGenBatch) is stopped by an error it couldn't catch, such as "Apex heap
 * size too large". The event carries the chunk's record Ids, which the batch itself
 * could not log because the error rolled its writes back. DocGenBatchFailureLog
 * writes them to the bulk job's error log; events from other batches are ignored.
 * #759: DocGenBrowserPdfBatch (Merge in Browser) raises it too, for a stopped block.
 */
trigger DocGenBatchErrorTrigger on BatchApexErrorEvent(after insert) {
    DocGenBatchFailureLog.record(Trigger.new);
}
