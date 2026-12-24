// Security review (Checkmarx "Multiple triggers"): this is the only trigger on DocGen_Signature_Request__c.
// It is flagged because it handles two events in one trigger, which is the one-trigger-per-object
// pattern; splitting it per event would create the multiple triggers the rule warns about. It copies
// the template's form-field config when a request is sent, then rejects changes to sent or signed
// requests (addError).
trigger DocGenSignatureRequestTrigger on DocGen_Signature_Request__c(before insert, before update) {
    DocGenFieldWritebackService.snapshotSendingRequests(Trigger.new, Trigger.oldMap);
    if (Trigger.isUpdate) {
        DocGenSignatureImmutability.blockFinalizedRequestSnapshotChanges(Trigger.new, Trigger.oldMap);
        DocGenSignatureImmutability.blockSignedRequestStatusChanges(Trigger.new, Trigger.oldMap);
    }
}
