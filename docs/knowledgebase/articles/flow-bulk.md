Schedule a document run instead of starting it by hand.

**Before you start:** Test the template and filter in [Bulk Generation](#bulk-generation). A Salesforce administrator should design the schedule and Flow error handling.

#### Configure the action

1. Create the automation that should launch the run, such as one scheduled Flow.
2. Add **Generate Bulk Documents** from Portwood.
3. Set **Template API Name** or **Template ID**.
4. Supply a **WHERE Condition**, a **Record IDs** collection, or a **Report ID**.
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

#### Use a saved report as the record source

Set **Report ID** to the ID of a saved tabular report, the same report you would choose under **Salesforce Report** in Bulk Generation. The report must include the record ID column of the template's object, for example **Account ID** for an Account template. Add a **WHERE Condition** to filter the report's records further. **Report ID** cannot be combined with **Record IDs**.

The report runs as the Flow user when the action starts, so the job uses the report's current results. Records the user cannot access and records outside the template's filter are skipped. Salesforce returns at most 2,000 report rows. If the report has more, the action returns an error unless **Allow Truncated Report** is **True**, in which case it generates from the first 2,000 rows. A report works with every output, including **Merge in Browser**.

#### Avoid launching the same run repeatedly

If a scheduled Flow starts once per matching record, adding a bulk action that already queries all records can launch the entire run many times. Design one launch per intended batch, or pass the intended record IDs with a deliberate batching strategy.

#### Start documents when many records are saved together

A record-triggered Flow can call this action for every record in an import or a mass edit. Each record then gets its own job. Set **WHERE Condition** to a text formula that selects only the saved record:

```text
"Id = '" & {!$Record.Id} & "'"
```

In 3.68.0 and earlier, the action fails with `Too many SOQL queries: 101` when more than 20 records are saved together, and those records are not saved. Later releases handle these saves. A request that cannot start returns **Success** = False and an **Error Message**, and the other requests continue.

Salesforce limits still apply to one transaction:

| Limit                | What it means                                                                                                                |
| -------------------- | ---------------------------------------------------------------------------------------------------------------------------- |
| Waiting batch jobs   | Salesforce holds up to 100 waiting batch jobs for the whole org. A request over the limit returns an error.                  |
| **Merge in Browser** | One transaction can start up to 50 of these jobs. Further requests return an error.                                          |
| 100 SOQL queries     | Your Flow's other elements and any triggers share this limit. Going over it stops the whole transaction, including the save. |

For larger saves, make one request that covers many records: put the IDs in a **Record IDs** collection, or use a **WHERE Condition** that matches them all. One job then handles every record. In a Flow loop, add each ID to a collection inside the loop and call the action once, after the loop. Calling the action inside the loop uses queries every time.

**You are done when** a test import of more than 20 records saves every record, and Portwood job history shows a completed job for each one.

#### Follow the result

Store **Success**, **Error Message**, and **Job ID**. Add a Decision for an unsuccessful response and a fault connector for an unexpected action failure.

The action submits background work and returns. Follow the job in Portwood job history; do not email a completion notice just because submission returned successfully.

When producing a combined PDF for double-sided printing, the action's **Duplex Padding** input applies the same behavior as the bulk UI.

#### Offer a browser download from Flow

Set **Merge in Browser** to **True** (and enable **Duplex Padding** for PDF templates when each document should start on the front of a sheet; ignored for Word `.docx` output). Store **Job ID** and **Merged PDF Download URL** from the result. The URL opens the authenticated download page for the job, where the browser assembles either the combined PDF or combined Word (`.docx`) document from private per-record files owned by the Flow running user. Start the job in the user context intended to receive the download, and give that user the link after the job is ready. The other bulk output settings apply to the existing server-side modes.

To also save each record's document, set **Also Keep Individual Files** to **True** as well. The action still creates one job. Each record's document is attached to that record's **Notes & Attachments** and listed in the job's **Files**, and the merged download works as before. **Combined PDF Only** applies only to the server-side modes.
