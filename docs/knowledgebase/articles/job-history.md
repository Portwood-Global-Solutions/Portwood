Use job history to see whether a large generation is still working, finished, or needs attention.

Open **Portwood → Bulk Generation** and its job-history area. Open the job to inspect its counts, generated files, and errors. Portwood Jobs in the app navigation is another way to find job records.

| Status                    | What to do                                                          |
| ------------------------- | ------------------------------------------------------------------- |
| **Draft**                 | Check whether the job was submitted                                 |
| **Harvesting**            | Wait while records are collected                                    |
| **Processing**            | Let the job continue; check progress                                |
| **Stitching / Merging**   | The engine is assembling large-data fragments or combined PDF parts |
| **Completed**             | Review the files and counts                                         |
| **Completed with Errors** | Read the errors and identify which records still need work          |
| **Failed**                | Read the error before starting another run                          |
| **Cancelled**             | Someone stopped the job; its generated documents were deleted       |

![The practice bulk job completed with three successful records and zero errors](docs/images/userguide/v3.60/bulk-completed.png)

#### Act from the job record

Add **Portwood Job Actions** to the Portwood Job record page once:

1. Open any Portwood Job record.
2. Choose the gear icon, then **Edit Page**.
3. Drag **Portwood Job Actions** onto the page.
4. Choose **Save**, then **Activate**.

The component shows only the actions that apply to the job:

- **Download merged PDF** when a browser merge has finished with at least one saved PDF, for the person who started the job. If some PDFs failed, the merged file leaves them out.
- **Retry missing PDFs** when some browser-merge PDFs failed.
- **Cancel Job** while the job is running, for the person who started it and for Portwood administrators.

It refreshes while the job runs.

#### Cancel a job

Cancel stops the job and deletes every document it generated, including documents saved to records. A cancelled job cannot be restarted or retried. See [Make documents for many records](#bulk-generation).

#### Check a partially successful job

1. Open the job.
2. Note its success and failure counts.
3. Open the error details and identify affected records.
4. Check whether separate recovery jobs are still running.
5. Fix the cause or narrow the filter to the records that need another attempt.

Rerunning the original full filter can create additional files for records that already succeeded.

#### When a record has an unusually large related list

Some Individual Files failures are retried automatically through the large-data path. Look for the associated recovery jobs and their results. The original job can still say **Completed with Errors** while those separate jobs finish.

Recovery is capped, and combined-PDF failures are not automatically folded into a new combined packet. Read the job's messages rather than assuming every failed record was recovered.

#### When nothing is moving

Ask your administrator to check Salesforce **Apex Jobs** and **Portwood Error Logs**. Include the job ID, template name, time, and displayed error when reporting a problem. Avoid starting repeated duplicate jobs while the first is queued.

For persisted field/API names and a Flow refresh loop, see [Follow asynchronous jobs](#async-jobs). Friendly progress labels can differ from the stored job state.
