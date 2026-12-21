Give people a short action such as **Generate Quote**, **Preview Brief**, or **Email Document** on a record.

**Before you start:** A Salesforce administrator needs **Portwood Button Manager** plus the relevant platform metadata permission, such as **Customize Application**. Portwood Admin alone does not expose the Buttons and Send Email management tabs.

#### Create a document button

1. Open **Portwood → Buttons → New Button**.
2. Choose the object and template.
3. Choose the label, active setting, optional record types, title, and save-to-record behavior.
    - **Record Types** lists every active record type of the object, including ones not assigned to your profile, because button rules apply to everyone in the org. Move the record types the button should appear for into **Show button for**. Leave it empty to show the button on every record type. Inactive record types are not listed.

4. Choose **Delivery mode**:

| Mode                   | The user gets                       |
| ---------------------- | ----------------------------------- |
| **Download**           | A downloaded file                   |
| **Preview**            | Salesforce's file preview           |
| **Preview & Download** | A preview, then an offered download |

5. Save. Configuration can take a few seconds to appear because it is saved as metadata.

#### Put the action on the page

1. In Salesforce Setup, open **Object Manager → your object → Buttons, Links, and Actions**.
2. Create an action with **Action Type = Lightning Web Component**.
3. Select the packaged **docGenButton** component.
4. Add the action to the intended record page's actions or the page layout's Salesforce Mobile and Lightning Experience Actions.
5. Test as a user who will use it.

Creating a configuration does not place the action on the page. Both parts are required.

For a headless preview action, use **docGenPreviewButton** and an active configuration with Preview delivery. Preview creates a Salesforce File even when the file is not linked to the record.

#### Create an email button

1. Open **Portwood → Send Email → New Send Email Button**.
2. Configure its object, optional default template, label, and audience.
3. Place a record action using **docGenSendEmailButton**.
4. Test its three steps: **Template → Preview → Recipients & message**.

Sending generates the document, saves it to the record, and sends an attachment to the selected addresses. Review the preview and recipients before sending. An email-delivery failure is shown to the user; finding a generated file alone does not prove the email was sent.

For very large related lists, use Portwood Runner or an appropriate background Flow action. The one-click document action uses a synchronous generation path.

In **Recipients & message**, select **None** in the record-email picker to clear that choice and enter the address yourself. The subject is plain text.

#### Prefill the subject and message

Without setup, **Recipients & message** opens with an empty subject and message. Two places can fill them in:

- **On a template:** open the template, go to the **Settings** tab, and fill in **Send Email Defaults → Email Subject** and **Email Body**. They are used whenever a document from that template is emailed.
- **For the whole organization:** open **Portwood → Send Email** and fill in **Default email → Default subject** and **Default message**, then select **Save Default Email**. Each holds up to 255 characters of plain text, and line breaks in the message are kept.

By default, the template's text comes first, and the organization default is used only when a template has none. Select **Use this for every template** to put the organization default first instead, so every email starts with the same wording. A default field left blank still falls back to the template's text. The subject and the message are decided separately.

Both accept the same merge tags as file names, filled from the record being emailed:

| Tag                                 | Example result               |
| ----------------------------------- | ---------------------------- |
| `{Name}`                            | Acme Corp                    |
| `{Account.Name}`                    | A field on a related record  |
| `{CloseDate:MM/dd/yyyy}`, `{Today}` | A formatted date             |
| `{StageName:label}`                 | The picklist label           |
| `{RunningUser.Name}`                | The person sending the email |

A field the sender cannot see comes out blank. A tag that is not a field on the record, such as a misspelled `{Nmae}`, stays exactly as written so the sender can spot and fix it.

The prefilled text is only a starting point. Whatever is in **Email Subject** and **Email Body** when the user selects **Send Email** is what is sent. Changes affect that one email; they do not change the saved defaults, and going back to an earlier step keeps them. For a **Preview & Download** document button, close the Salesforce preview and use **Download** in the underlying dialog to retrieve that generated file.
