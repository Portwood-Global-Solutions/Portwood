// Security review (Checkmarx "Multiple triggers"): this is the only trigger on DocGen_Signature_Audit__c.
// It is flagged because it handles two events in one trigger, which is the one-trigger-per-object
// pattern; splitting it per event would create the multiple triggers the rule warns about. It only
// rejects edits and deletes of signature audit records (addError) and sets no fields.
trigger DocGenSignatureAuditTrigger on DocGen_Signature_Audit__c(before update, before delete) {
    if (Trigger.isBefore && Trigger.isUpdate) {
        DocGenSignatureImmutability.blockAuditUpdates(Trigger.new, Trigger.oldMap);
    }
    if (Trigger.isBefore && Trigger.isDelete) {
        DocGenSignatureImmutability.blockAuditDeletes(Trigger.old);
    }
}
