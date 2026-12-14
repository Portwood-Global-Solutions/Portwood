Use Excel or PowerPoint when the recipient needs a spreadsheet or slide deck. Both formats are currently **Alpha**.

#### Make an Excel template

1. Make a copy of your workbook.
2. Put a field tag in a cell, such as `{Name}`.
3. For a related-record table, put the opening and closing loop tags in the same worksheet row:

| Cell | Content                  |
| ---- | ------------------------ |
| A2   | `{#Contacts}{FirstName}` |
| B2   | `{LastName}`             |
| C2   | `{Email}{/Contacts}`     |

4. Save as `.xlsx` or `.xlsm`.
5. Create an **Excel** template, select its fields and related list, and upload the file.
6. Save the version and generate the workbook.
7. Open it in Excel. Check formulas, shifted rows, formatting, and any macros.

Use one repeating region per row. With several Contacts, the example row expands down; rows below it move down. With no Contacts, the repeating row is removed.

Formulas follow the rows the loop adds. Write the formula for the single example row:

- A formula on the loop row is copied to each new row and points at that row. `=B2*C2` in D2 becomes `=B3*C3` in D3, and so on.
- A total below the loop grows to cover every new row. `=SUM(D2:D2)` or `=SUM(D2)` becomes `=SUM(D2:D4)` for three lines. `AVERAGE`, `MIN`, `MAX`, `COUNT` and `SUBTOTAL` work the same way.
- An absolute reference such as `$A$1` keeps pointing at the same cell, for example a tax rate above the table.
- Table column names such as `Sales[FY2026]` are left as written. A formula on another sheet that points at the loop rows is not adjusted.

The workbook recalculates when it opens, so the totals are always current.

Set up the rest of the sheet for the single example row too. It follows the new rows:

- A merged cell, conditional format or dropdown list on the loop row is repeated on every new row.
- An Excel table or filter that includes the loop row grows to include every new row.
- The print area grows, and print titles stay on their rows.
- A chart that plots the loop row's cells plots every new row.
- Frozen rows that include the loop grow with it.
- Page breaks, hyperlinks, charts and images below the loop move down with their rows.

A cell that contains only one number field, such as `{Amount}` or `{Quantity}`, becomes a real number in the workbook. Formulas such as `=SUM(B2:B20)` add it up, and the number format you set on that cell in the template is applied. To control how the number looks, format the cell in Excel rather than in the tag. These stay text:

- a formatted tag, such as `{Amount:#,##0}` or `{Amount:currency}`
- a number with other text in the same cell, such as `Qty: {Quantity}`
- a text field that only looks like a number, such as an Account Number of `00123`
- a number with more than 15 significant digits, which Excel would round

Image tags, shared-asset images, chart-tag images, and rich-text formatting are not supported like they are in Word/PDF output. Choose Word or HTML when those are essential.

Macro-enabled templates retain `.xlsm` output. Microsoft Excel may block macros in downloaded files according to the recipient's security policy. Test the intended delivery process with your administrator.

For a large workbook, run a small batch first and open every worksheet. Check that the expected names appear on the detail sheet as well as the cover. Keep the .xlsm format if the workbook uses macros. If the job reports a size error, reduce its rows or columns and retry.

#### Make a PowerPoint template

1. Add field tags to a copy of a `.pptx` deck.
2. Create a **PowerPoint** template and choose the base object and data.
3. Upload, save the version, and generate a sample.
4. Open the result in PowerPoint and inspect every slide.

Basic fields, parent lookups, formats, and supported loops can be used. Complex slide layouts need testing.

#### Choose the right output

Word templates can output either PDF or editable Word (`.docx`) files, and both output formats support **Merge in Browser** in bulk generation. Excel templates produce Excel files; PowerPoint templates produce PowerPoint files. Excel and PowerPoint templates cannot produce a combined PDF or Word file in bulk generation — choose **Individual Files** for bulk Excel or PowerPoint output.
