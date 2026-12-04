({
    /** The editor reports unsaved work; Salesforce guards navigation while it is set. */
    handleDirtyChange: function (component, event) {
        var unsaved = component.find('unsaved');
        if (event.getParam('dirty')) {
            unsaved.setUnsavedChanges(true, { label: 'Portwood template' });
        } else {
            unsaved.setUnsavedChanges(false);
        }
    },

    /** "Save" in Salesforce's unsaved-changes dialog: the editor's own Save as New Version. */
    handleSave: function (component) {
        var unsaved = component.find('unsaved');
        component
            .find('editor')
            .saveRecordChanges()
            .then(
                $A.getCallback(function (saved) {
                    // A failed save keeps the flag, so navigation stays blocked and the
                    // editor's error toast explains why.
                    if (saved) {
                        unsaved.setUnsavedChanges(false);
                    }
                })
            );
    },

    /** "Discard": let the navigation go ahead; the page and its edits are torn down. */
    handleDiscard: function (component) {
        component.find('unsaved').setUnsavedChanges(false);
    }
});
