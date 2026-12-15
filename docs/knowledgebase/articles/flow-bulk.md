Schedule a document run instead of starting it by hand.

**Before you start:** Test the template and filter in [Bulk Generation](#bulk-generation). A Salesforce administrator should design the schedule and Flow error handling.

#### Configure the action

1. Create the automation that should launch the run, such as one scheduled Flow.
2. Add **Generate Bulk Documents** from Portwood.
3. Set **Template API Name** or **Template ID**.
4. Supply a **WHERE Condition** or a **Record IDs** collection.
5. Set the job label, output options, batch size, and sort order.

Example inputs for the downloadable Account Brief template:

| Input                          | Example                                          |
| ------------------------------ | ------------------------------------------------ |
| **Template API Name**          | `KB_Account_Brief`                               |
| **WHERE Condition**            | `Name IN ('Northstar Bikes', 'Willow and Pine')` |
| **Sort Order**                 | `Name ASC`                                       |
| **Job Label**                  | `Practice account briefs`                        |
| **Combined PDF Only**          | `False`                                          |
| **Also Keep Individual Files** | `True`                                           |
| **Batch Size**                 | `1`                                              |

Use your own filter for real work. **Sort Order** contains field names and direction, without the words `ORDER BY`.

#### Avoid launching the same run repeatedly

If a scheduled Flow starts once per matching record, adding a bulk action that already queries all records can launch the entire run many times. Design one launch per intended batch, or pass the intended record IDs with a deliberate batching strategy.

#### Follow the result

Store **Success**, **Error Message**, and **Job ID**. Add a Decision for an unsuccessful response and a fault connector for an unexpected action failure.

The action submits background work and returns. Follow the job in Portwood job history; do not email a completion notice just because submission returned successfully.

When producing a combined PDF for double-sided printing, the action's **Duplex Padding** input applies the same behavior as the bulk UI.

#### Offer a browser download from Flow

Set **Merge PDFs in Browser** to **True** and enable **Duplex Padding** if each document should start on the front of a sheet. Store **Job ID** and **Merged PDF Download URL** from the result. The URL opens the authenticated download page for the job. The job and private PDFs belong to the Flow running user. Start the job in the user context intended to receive the download. Give that user the link after the job is ready so they can open it in a browser, assemble the pages, and save the PDF.

To also save each record's PDF, set **Also Keep Individual Files** to **True** as well. The action still creates one job. Each record's PDF is attached to that record's **Notes & Attachments** and listed in the job's **Files**, and the merged download works as before. **Combined PDF Only** applies only to the server-side modes.
