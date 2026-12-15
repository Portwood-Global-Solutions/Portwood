Set fields on a record automatically once its document is saved, such as **Status = Generated** and **Last Generated Date = today**. A record whose document fails is never updated, so after a bulk run you can filter for the records still waiting and run them again.

**Before you start:** You can edit templates. The fields you want to set exist on the template's base object, and the users who generate documents can edit them.

#### Add the updates to a template

1. Open **Portwood → Templates** and edit the template.
2. On the **Settings** tab, find **Post-Generation Updates** and click **Add Update**.
3. Pick a **Field** and type a **Value**. Use the token menu beside the value to insert a token.
4. Add a row for each field you want to set.
5. Click **Save**. Portwood checks each field now: it must exist on the base object, be editable, and accept the value. A problem stops the save and names the field.

| Value                      | What the field gets                                  |
| -------------------------- | ---------------------------------------------------- |
| `Generated`                | That text, or that picklist value                    |
| `true` / `false`           | A checkbox ticked or cleared                         |
| `42`                       | A number                                             |
| `2026-01-31`               | A date                                               |
| `{!TODAY}`                 | Today's date (Date or Date/Time field, or as text)   |
| `{!NOW}`                   | The current date and time                            |
| `{!USER_ID}`               | The user who generated the document (User lookup)    |
| `{!DOCUMENT_ID}`           | The new file's Content Document ID (text, 18+ chars) |
| `{!VERSION_ID}`            | The new file's Content Version ID (text, 18+ chars)  |
| `{!TEMPLATE_NAME}`         | This template's name                                 |
| `Made by {!TEMPLATE_NAME}` | Text with a token inside it — text fields only       |
| _(blank)_                  | Clears the field                                     |

**You are done when:** you generate a document and save it to a record, and the record shows the new values.

#### Where the updates run

| Where you generate               | When the record is updated                                                                                                                                         |
| -------------------------------- | ------------------------------------------------------------------------------------------------------------------------------------------------------------------ |
| Record page (runner)             | When the document is saved to the record, in the same step as the save. A download that is not saved does not update the record.                                   |
| **Bulk Generation**              | For each record whose own file is saved: **Individual Files** or **Combined + Individual**. Turn off **Update records after generating** to skip them for one run. |
| Flow **Generate Document**       | When **Save to Record** is `True` and the document is saved. Set **Apply Post-Generation Updates** to `False` to skip them for one call.                           |
| Flow **Generate Bulk Documents** | As Bulk Generation. Set **Apply Post-Generation Updates** to `False` to skip them for one job.                                                                     |

These do not update records yet: **Print-Ready Packet** and **Merge PDFs in Browser** (neither saves a file to each record), and records that bulk sends on to large-dataset generation because they had too many related rows.

#### If an update fails

The document is still saved, and it still counts as a success. The failure is reported separately:

- **Bulk Generation:** the job's error log lists each record with `Document saved, field update failed:` and the reason. The job finishes as **Completed with Errors**.
- **Flow:** **Success** stays `True` and **Error Message** starts with `Document saved, field update failed:`.
- **Record page:** a warning says the document was saved but the record was not updated.

A failure is also written to the Portwood error log. Common causes are a validation rule on the record, a field the generating user cannot edit, or a field deleted after the template was saved.

#### Avoid a loop with record-triggered Flows

If a record-triggered Flow generates the document, do not update a field that the Flow's entry conditions watch, or each update can start the Flow again. Portwood skips fields that already hold the new value, and skips the update when nothing changes. Values such as `{!NOW}` change every time, so keep them out of fields your Flow listens to.

The updates run with the generating user's own access. Use Flow's **Update Records** after **Generate Document** if you need a formula, a related record, or an update when generation fails.
