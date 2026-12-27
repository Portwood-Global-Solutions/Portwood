Keep a working template while making improvements, and return to an earlier design when needed.

#### Save a new version

- **Canvas:** Click **Save**.
- **HTML designer or uploaded file:** Click **Save as New Version** after changing the document.

The active version is the saved copy used for generation. A newly uploaded file can be staged in the editor without being active yet.

#### Change a template safely

1. Open **Your Templates**.
2. Use the row's **Show actions → Clone**.
3. Rename the copy, for example **Account Brief - Review**.
4. Edit and generate a sample from the copy.
5. Check a short record, a long record, and one with missing optional information.
6. Activate the copy when it is ready, and deactivate the old template if it should no longer be offered.

A clone starts **Inactive** and is not the object's Default. This keeps an unfinished copy out of the everyday picker.

#### Return to an earlier version

Open the template's **Versions** area and activate the earlier version. Canvas also has an active-version picker in its toolbar.

Generate again after changing the active version. Reopen Edit Template Configuration and check the restored query, base object, output format, title format, page setup and header/footer. Each new legacy-designer HTML version stores its own body File. Switching versions reloads the selected body and uses additional Salesforce File storage.

#### Remove versions you no longer need

Use **Delete** beside a non-active version in **Versions**. Check that you no longer need its design before confirming. Activate a different version first if you need to remove the current one.

#### Change the template type

Changing Word to HTML, for example, also requires a body file in the new format. Changing only the Type field cannot convert the old document for you.

1. Open the template's **Edit** and set the new **Type** on **Settings**.
2. On **Document & History**, upload a file in the new format: `.docx` for Word, `.xlsx` for Excel, `.pptx` for PowerPoint, `.pdf` for a fillable PDF.
3. Click **Save as New Version**.
4. Click **Generate Sample**.

If you save without uploading a file, and the earlier file is not in the new format, the new version is saved without a document. A warning says **Saved — the new version has no document body yet**, and generating says the template has no file of its type. Upload the right file and **Save as New Version** again. The earlier version and its file are unchanged.

You are done when **Version History** shows the new active version with a file of the new type, and **Generate Sample** produces the document.

In the legacy designer, **Back to Library** returns to the Designer (Beta) picker. When the unsaved-changes prompt appears, **OK** discards your edits. Cancel to keep editing.
