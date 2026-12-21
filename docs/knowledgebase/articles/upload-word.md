Turn a Word document you already maintain into a reusable template.

**Before you start:** Save a copy as `.docx`. Keep your original. Choose the Salesforce object you will generate from.

#### 1. Add tags in Word

Replace example values with field tags:

```text
Customer: {Name}
Phone: {Phone}
Prepared on: {Today:MMMM d, yyyy}
```

These first two tags assume an **Account** template. For an Opportunity, the customer name is usually `{Account.Name}`.

Use ordinary text, headings, and tables. Keep a tag together and type it exactly, including braces. Save the `.docx`.

#### 2. Bring the file into Portwood

1. Open **My Templates → Create New → Bring an Existing Template**.
2. Enter a name and choose the **Base Object**.
3. Set **Type** to **Word**.
4. Choose the default **Output Format**: PDF or Word.
5. Select a sample record if one is available.
6. Continue to the data step and include the fields used by your tags.
7. Upload your `.docx` on the document step and finish the wizard.
8. Use **Save as New Version** if the editor shows the upload as staged.

#### 3. Check the generated file

Generate a sample using a record with real values. If your default is PDF, check the PDF rather than relying on Word's preview.

**You are done when:** The generated document has the expected values, page breaks, tables, and images.

#### Make later changes

Edit the original Word file, save it, then open the template's **Edit** action. Upload the replacement and click **Save as New Version**.

For PDF output, simple tables and common fonts are easiest to maintain. Use fixed column widths when columns must line up. Avoid building a layout from spaces, floating shapes, or text boxes. If a table looks different, see [Fix a layout or output problem](#troubleshooting).

#### Keep tables inside the page

A PDF can only print inside the page margins. Word lets a table spill a little into the right margin, so a table can look fine in Word and still be too wide for the PDF.

Portwood shrinks a table that is too wide so it fits between the margins, as Word does. The columns keep the same proportions, and every border prints. In Portwood 3.68 and earlier, the PDF cut off the right-hand edge of the table instead: the right border went missing, and on a much wider table the last column did too. Nothing reported an error.

To keep the table exactly the width you designed, make it no wider than the space between the margins:

| Page size | Margins              | Widest table that fits |
| --------- | -------------------- | ---------------------- |
| Letter    | 1 in on each side    | 6.5 in                 |
| Letter    | 0.5 in on each side  | 7.5 in                 |
| A4        | 2.54 cm on each side | 15.92 cm               |

To check a table in Word:

1. Click in the table, then open **Table Properties → Table**.
2. Compare **Preferred width** with the widest width in the table above.
3. If it is wider, lower it, or choose **Layout → AutoFit → AutoFit Window** so the table always matches the page.

**You are done when:** Every border of the table is visible in the generated PDF, including the right-hand one.

Files larger than **10 MB** are rejected by the template uploader. Compress large pictures in Word before uploading.

For a full-page Word cover, set the section margins and header/footer distances deliberately. For a cover with artwork at the page edge, Word-to-PDF conversion preserves a distance of zero. Check the cover and first body page for an unwanted extra page.
