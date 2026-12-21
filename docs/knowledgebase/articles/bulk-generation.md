Make one document per record without opening every record yourself.

**Before you start:** Check one document first. Use an active template and a filter that selects only the intended records.

#### Try a small run

1. Open **Portwood → Bulk Generation**.
2. Select the template.
3. Choose **SOQL filter** and enter a condition or load a saved filter. For the fictional Accounts in this guide:

    ```sql
    Name IN ('Northstar Bikes', 'Willow and Pine', 'Bluebird Studio')
    ```

4. Click **Validate Filter** and check how many records match.
5. Select a **Sample Record** and click **Preview Sample PDF** when available.
6. Choose the output mode.
7. Give the job a useful name. Leave **Batch Size = 1** for your first run, especially with images or charts.
8. Click **Run Bulk Generation**.
9. Review the job and its files when processing finishes.

To use a saved report, choose **Salesforce report**, search by name, and select a tabular report containing the template object's record ID column. Click **Preview Report Records** to see the number of distinct eligible records after the template filter. If Salesforce truncates the report, you can narrow its filters or confirm generation from the first 2,000 rows. Choose **Merge in Browser** to stream those records into one PDF or Word (`.docx`) download.

The condition is the filter only. Do not start it with `SELECT` or the word `WHERE`.

To select records by their child records, use an `IN` or `NOT IN` subquery. For an Account template, this selects households that have a Contact in California:

```sql
RecordType.DeveloperName = 'HH_Account'
AND Id IN (SELECT AccountId FROM Contact WHERE MailingState = 'CA')
```

Use your org's record type developer name. Join subqueries to the rest of the filter with `AND`, not `OR`, and keep them outside parentheses. A filter can use at most two subqueries. The count also applies the selected template's saved Record Filter.

Filters can traverse supported standard lookups as well as custom relationships. For example, use `RecordType.DeveloperName = 'Partner_Account'`, `Owner.Email = 'owner@example.com'`, or a custom `Account__r.Region__c = 'West'` condition when those fields are available on the selected object. The same relationship rule applies to child-record filters. If the object has no Record Types, or a Record Type value is malformed, the validation message explains the issue. Keep the filter to conditions the builder allows; unknown fields and disallowed SOQL keywords remain rejected.

![The bulk runner has validated the three fictional Accounts and is set to Individual Files](docs/images/userguide/v3.60/bulk-ready.png)

#### Choose the right output

| Mode                                    | Use it when…                                                                   |
| --------------------------------------- | ------------------------------------------------------------------------------ |
| **Individual Files**                    | Each record needs its own file                                                 |
| **Print-Ready Packet**                  | You want one PDF covering the selected records                                 |
| **Combined + Individual**               | You need the individual files and a combined PDF                               |
| **Merge in Browser**                    | You want one download from a large set of private PDFs or Word (`.docx`) files |
| **Merge in Browser + Individual Files** | You want one large download and each record's document saved to that record    |

Word (with PDF or Word output), HTML, and supported Canvas workflows can be used with both browser-merge modes. Server-side **Print-Ready Packet** and **Combined + Individual** produce PDF packets; native Excel and PowerPoint output and fillable PDF forms require **Individual Files**. Follow any compatibility message shown for the selected template.

#### Download a large merged PDF or Word file

1. Select a supported PDF or native Word template and choose **Merge in Browser**.
2. Start the run. Portwood makes a private PDF for each selected record in the background.
3. Open the completed job from its notification or Recent Jobs, then choose **Download merged PDF**.
4. Keep the browser open while it assembles and saves the PDF. If the connection drops or the page closes, reopen the same job in the same browser profile to resume.

Use a current desktop browser that supports browser-managed file storage. The mode supports up to 100,000 source records and up to 5.5 MiB (5,767,168 bytes) per generated PDF. Each source PDF uses Salesforce File storage. The browser needs space for the merged PDF on the device.

If some records fail, the job finishes as **Completed with Errors** and still offers **Download merged PDF**. The merged file contains every document that was saved and leaves the failed records out, as a **Print-Ready Packet** does. The job's error log names each failed record by its position and record ID, with the reason, for example `Sources 6–6 (001…): Salesforce stopped this transaction before Portwood could log it: System.LimitException: Apex heap size too large`. To include those records, fix the cause and choose **Retry missing PDFs** before you download. If more than 2,000 records fail, only **Retry missing PDFs** is offered.

Large images are the usual reason a generated PDF is big. PDFs up to 1 MiB download in small groups. A larger PDF downloads on its own, so a run with many large PDFs takes longer to assemble. A record whose PDF is over 5.5 MiB fails, and the job lists it as `Source N (record ID): PDF exceeds the 5.5 MiB per-source limit for browser downloads.` Make the template's images smaller, then choose **Retry missing PDFs**. You can also run those records with **Individual Files** instead.

To keep each record's document as well, choose **Merge in Browser + Individual Files**. It runs as one job. Each record's document is saved to that record's **Notes & Attachments** and listed in the job's **Files**, and the job still offers the merged download. The same 5.5 MiB limit applies. Anyone who can see the job can open the files listed on it, as with the other Individual Files modes.

You can also download the merged file from the job record when your administrator has added **Portwood Job Actions** to the job page. See [Read job status and recover failures](#job-history).

#### Cancel a running job

1. Choose **Cancel Job** on the job status card, or **Cancel** next to the job in **Recent Jobs**.
2. Confirm.

The job's status changes to **Cancelled**. A record that is already rendering finishes, and no new records start. Portwood then deletes every document the job generated, including documents already saved to records and listed in the job's **Files**. Files the job did not create stay. Large jobs take a few moments to clean up.

A cancelled job cannot be restarted or retried. Start a new job with a narrower filter instead. Cancel appears while a job is **Queued**, **Processing**, or **Recovering**, for the person who started it and for Portwood administrators. It does not appear during the final **Merging** step.

#### Put the documents in order

Choose **Sort By** and **Direction** before running. This controls processing and the order in the combined PDF. The order of records in a manually prepared list is not a substitute for sorting the job.

#### Print double-sided

For Print-Ready Packet, Combined + Individual, or PDF **Merge in Browser**, turn on **Duplex Padding** when each document should start on the front of a sheet. Portwood adds a blank page after odd-length documents in the combined PDF packet. Duplex Padding is not used for Word (`.docx`) browser merges, and individual files are left unpadded.

Server-side duplex packets have a size estimate based on the sample record. Large images or embedded fonts can reduce how many documents fit in one packet. Split large runs or choose Individual Files when the estimate or job asks for it.

#### Save a filter for next time

Use the bulk runner's save-filter control. Give it a name your team understands, such as **Current customer statements**. Next time, select it instead of typing a condition.

**You are done when:** The success/failure counts match what you expected and a sample of the finished files is correct.

Review [Read job status and recover failures](#job-history) before rerunning a partially successful job.
