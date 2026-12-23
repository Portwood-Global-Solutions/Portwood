/**
 * Platform Event trigger for signer form-field writeback to the base record.
 * Runs as the Automated Process user (system context), bypassing guest user
 * limitations on base-object DML. Published by the signature finalizer
 * (TemplateSignaturePdfQueueable) only AFTER the signed PDF is saved, so
 * writeback fires once, post-completion, decoupled from the guest request and
 * from PDF render limits.
 *
 * The subscriber re-derives the writable field allowlist from the template
 * config and re-checks FLS per field; the event carries only the request Id.
 * DocGenFieldWritebackService.performWriteback never re-throws — failures are
 * logged to DocGen_Signature_Audit__c — so a writeback error can neither escalate
 * nor strand the signing flow.
 *
 * One event per trigger run. Each writeback queries the request and its signers
 * and updates the customer's record, which also runs that record's own
 * automation, all against one transaction's governor limits. Looping over a
 * batch (up to 2,000 events) hit "Too many SOQL queries" at the 51st event on a
 * record with no automation at all; that exception can't be caught, so the rest
 * of the batch was dropped with nothing logged. Instead this run handles only
 * the first event and sets the resume checkpoint at it, so the platform
 * redelivers the remaining events in a new trigger run with fresh limits. The
 * checkpoint is set before processing, so an event that still fails on limits
 * is skipped rather than blocking the events after it.
 */
trigger DocGenFieldWritebackTrigger on DocGen_Field_Writeback__e(after insert) {
    DocGen_Field_Writeback__e evt = Trigger.New[0];
    if (Trigger.New.size() > 1) {
        EventBus.TriggerContext.currentContext().setResumeCheckpoint(evt.ReplayId);
    }
    if (String.isBlank(evt.Request_Id__c)) {
        return;
    }
    try {
        DocGenFieldWritebackService.performWriteback((Id) evt.Request_Id__c);
    } catch (Exception e) {
        System.debug(LoggingLevel.ERROR, 'DocGen: Field writeback event trigger error: ' + e.getMessage());
    }
}
