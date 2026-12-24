// Security review (Checkmarx "Multiple triggers"): this is the only Portwood trigger on ContentDocument.
// It is flagged because it handles two events in one trigger, which is the one-trigger-per-object
// pattern. Triggers that subscribers or other packages add to this standard object cannot be merged
// with it; this one only rejects changes to signed-document files (addError) and sets no fields, so
// their run order does not matter.
trigger DocGenSignatureContentDocumentTrigger on ContentDocument(before update, before delete) {
    if (Trigger.isBefore && Trigger.isUpdate) {
        DocGenSignatureImmutability.blockProtectedContentDocumentChanges(Trigger.new);
    }
    if (Trigger.isBefore && Trigger.isDelete) {
        DocGenSignatureImmutability.blockProtectedContentDocumentChanges(Trigger.old);
    }
}
