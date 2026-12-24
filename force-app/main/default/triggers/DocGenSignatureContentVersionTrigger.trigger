// Security review (Checkmarx "Multiple triggers"): this is the only Portwood trigger on ContentVersion.
// It is flagged because it handles two events in one trigger, which is the one-trigger-per-object
// pattern. Triggers that subscribers or other packages add to this standard object cannot be merged
// with it; this one only rejects new versions or edits of signed-document files (addError) and sets
// no fields, so their run order does not matter.
trigger DocGenSignatureContentVersionTrigger on ContentVersion(before insert, before update) {
    if (Trigger.isBefore && Trigger.isInsert) {
        DocGenSignatureImmutability.blockProtectedContentVersionChanges(Trigger.new);
    }
    if (Trigger.isBefore && Trigger.isUpdate) {
        DocGenSignatureImmutability.blockProtectedContentVersionChanges(Trigger.new);
    }
}
