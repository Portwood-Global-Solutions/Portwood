Fill the fields of an existing PDF form using Salesforce information. This feature is **in testing**.

An existing PDF form is different from a PDF you merely want someone to sign. For signing, use [Send an uploaded PDF for signature](#sign-uploaded-pdf).

#### Map a form

1. Create a template with **Type = PDF** and choose its base object.
2. Include the Salesforce fields you want to use.
3. Upload the fillable PDF.
4. Open **Fillable Fields** after the scan completes.
5. Give hard-to-read form fields a friendly **Label**, such as **Mailing address**.
6. For each field, choose its **Data Path** from the template's selected data.
7. For a checkbox or radio button, check the PDF's **Checked Value** and map an appropriate value.
8. Click **Save as New Version**.
9. Generate a sample and inspect every mapped field.

#### Map a radio group

A radio group is a question where the reader picks one answer, such as a delivery route of **North** or **South**. **Fillable Fields** shows one row for each answer, with the same field name and a different **Checked Value**.

Map the rows in one of two ways:

- **One yes/no field per answer.** Map the **North** row to a checkbox field that is true for North, and the **South** row to one that is true for South. If more than one is true, the first row in the list wins.
- **One field for the whole question.** Map every row to the same field, such as a **Route** picklist. The answer whose **Checked Value** matches the record's value is selected, so a record with **South** selects South. Upper and lower case don't matter.

Rows you leave unmapped are cleared when another answer is chosen, so two answers are never selected at once. If no mapped answer applies, no answer is selected.

**You are done when:** For a record of each kind, the generated PDF shows only the expected answer selected, and a program reading the form gets that answer as the field's value.

#### Change a mapping later

Edit labels or mappings under **Fillable Fields** and use **Save Mapping**. If you replace the PDF, save it as a new version so its body and mapping are prepared together.

#### Know what to test

Portwood reads actual PDF form fields; it does not recognize a printed blank line as a field. Standard AcroForm PDFs are the intended format. XFA-only, encrypted, or unusual forms may need a different source file.

A PDF with no form fields, such as one with only typed text or merge tags, is rejected at upload with **PDF has no fillable fields**, and the file is not saved. Add form fields in a PDF editor and upload it again, or use a Word or HTML template for a document with merge tags.

Generated fields remain editable unless you turn on flattening.

Bulk generation supports these templates as **Individual Files**. Combined-PDF modes are not supported for fillable PDF templates.

#### Flatten the generated PDF

By default, a generated PDF keeps its form fields, so anyone who downloads it can change the Salesforce values. Turn on flattening when the values must stay as Salesforce wrote them.

1. For a new template, click **Bring an Existing Template**, set **Type** to **PDF**, and check **Flatten PDF on generation**.
2. For an existing template, open **Edit**, go to **Settings** → **Output & Page Setup**, turn on **Flatten PDF on generation**, and click **Save as New Version**.
3. Generate a sample and open the PDF.

You are done when the values appear on the page and you cannot click into or change any field.

Flattening applies everywhere the template generates: download, preview, save to record, bulk, Flow, and signature documents. The option appears only when **Type** is **PDF**. It is off by default, so existing templates are unchanged until you turn it on.

#### What a flattened PDF looks like

Portwood draws each filled value as plain text where its field was, then removes the form. The field's own border and background color are not drawn for fields Portwood fills. Anything drawn into the PDF's page design stays, including boxes or lines placed behind a field.

If you want only the values with no boxes, draw the boxes as part of each form field — its border and background settings — rather than as shapes on the page. The boxes then show while the PDF is fillable and disappear when it is flattened.

#### Fix flattening problems

- **Generation stops with a message about compressed object streams.** The PDF stores its pages in a compressed form that Portwood cannot rewrite. Upload the same PDF again as a new version, then generate again. Or turn off **Flatten PDF on generation** for this template.
- **The option is missing.** Check that **Type** is **PDF**. If it still does not appear, you lack edit access to the **Flatten PDF on Generation** field. The **DocGen_Admin** permission set includes it; an admin using a custom permission set must grant access to that field.
- **A value is missing.** Check that the field is mapped under **Fillable Fields** and that the record has a value. Explicitly mapped fields clear to blank (or unchecked) when the Salesforce value is null or empty so template sample text is never carried over, while unmapped fields keep their original text and appearance.

Try the [unfilled service acceptance form](https://github.com/Portwood-Global-Solutions/Portwood/blob/main/docs/knowledgebase/examples/acceptance/acceptance-form.pdf) with the Account **Name** field. Compare your result with the [flattened sample](https://github.com/Portwood-Global-Solutions/Portwood/blob/main/docs/knowledgebase/examples/acceptance/flattened-acceptance.pdf). Both display in a PDF reader. Only the source contains an editable Name widget.
