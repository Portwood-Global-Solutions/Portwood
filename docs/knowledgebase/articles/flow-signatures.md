Create a signing request automatically when a record is ready for approval or acceptance.

**Before you start:** Test the template, signature roles, public signing path, and email sender manually. This article is for a Flow builder.

#### 1. Prepare the signer resources

Create a single **Apex-Defined** variable using the packaged **DocGenSigner** class and a collection variable of the same type.

In **Manager → New Resource → Variable**, name the first variable `Person` and the collection `People`. On the canvas, select **+ → Assignment** and fill in the signer’s fields.

| Field         | Example                                             |
| ------------- | --------------------------------------------------- |
| **name**      | Your Contact's full name                            |
| **email**     | Your Contact's email                                |
| **role**      | `Customer`, matching `{@Signature_Customer:1:Full}` |
| **contactId** | The Contact ID, when available                      |

In the final assignment row select **People → Add → Person**. Repeat for additional people. This example gets the signer from a User. For a Contact, choose that Contact’s name and email instead.

![The final Assignment row adds the populated signer to the People collection.](docs/images/userguide/v3.64/assign-signer.png)

#### 2. Create the request

Select **+**, search for **Create Signature Request**, and choose the Portwood action. Set its inputs.

| Input                                    | What to supply                                     |
| ---------------------------------------- | -------------------------------------------------- |
| **Template API Name** or **Template Id** | The tested template                                |
| **Related Record Id**                    | The record where the signed file belongs           |
| **Signers**                              | Your DocGenSigner collection                       |
| **Signing Order**                        | `Single`, `Parallel`, or `Sequential`              |
| **Send Branded Emails**                  | Leave on when Portwood should send the invitations |

Set expiration, message, and verification overrides only when your process needs them.

Store **Signature Request Id**, **Signer URLs**, **Email Status**, **Success**, and **Error Message**. Connect the **fault path**: invalid signature inputs can fault the interview before outputs are returned.

#### 3. Let the request finish the document

Follow the request's status. Once everyone signs, the signing workflow creates the completed PDF and certificate. Do not add a separate Generate Document action expecting it to supply the signed version; that can create an extra unsigned file.

#### Send PDFs that are already on the record

Use **Portwood: Send Record PDFs for Signature** when the document is a PDF attached to the record rather than a Portwood template. It sends 1 to 10 PDFs as one document, signed in order. The first signer gets the invitation, and each later signer gets theirs when the person before them has signed.

| Input                   | What to supply                                                                                                                                           |
| ----------------------- | -------------------------------------------------------------------------------------------------------------------------------------------------------- |
| **Related Record Id**   | The record the PDFs are attached to; the signed PDF is attached here                                                                                     |
| **Files**               | A Text collection of File IDs in document order: a ContentDocument ID (`069…`) sends the latest version, a ContentVersion ID (`068…`) sends that version |
| **Signers**             | Your DocGenSigner collection, in signing order (up to 10)                                                                                                |
| **Signing Fields**      | Optional. A collection of **DocGenSignatureField**, described below                                                                                      |
| **Document Title**      | Optional. Defaults to the first file's title, for example `Master Agreement and 2 others`                                                                |
| **Send Branded Emails** | Leave on when Portwood should send the first invitation                                                                                                  |

The files must be PDFs attached to the record that the user running the Flow can open. Together they may total 2 MB and 50 pages, the same limits as **Prepare PDF**. Locked, digitally signed or damaged PDFs cannot be signed.

To choose where fields go, create an **Apex-Defined** variable of type **DocGenSignatureField** for each field and add it to a collection, as you did for signers.

| Field                 | Example and meaning                                                                          |
| --------------------- | -------------------------------------------------------------------------------------------- |
| **signerNumber**      | `1` for the first signer in **Signers**                                                      |
| **fieldType**         | `Signature` (default), `Initials`, `Date`, `Date Picker` or `Title`                          |
| **fileNumber**        | Optional. `2` counts **page** within the second file; blank counts across the whole document |
| **page**              | Optional. Blank means the last page                                                          |
| **x**, **y**          | Distance from the page's bottom-left corner in points (72 points = 1 inch)                   |
| **width**, **height** | Optional. Defaults: Signature 180 × 44, Initials 60 × 30, Title 140 × 20, dates 100 × 20     |

A signer who has no **Signature** field gets one at the bottom of the last page, so you can leave **Signing Fields** empty.

In an **Assignment** element, set each value of one field variable, for example `field1.signerNumber` Equals `1`, `field1.page` Equals `4`, `field1.x` Equals `216` and `field1.y` Equals `374`. Then add the variable to your collection (`allFields` Add `field1`). Use a separate variable for each field, and leave out the **fileNumber** or **page** rows you want blank.

- **Centre a field:** x = (page width − field width) ÷ 2 and y = (page height − field height) ÷ 2. A US Letter page is 612 × 792 points, so a signature centres at x `216`, y `374`. An A4 page is 595 × 842, so x `207`, y `399`.
- **Several signatures on one page:** give each field its own position, at least 200 points apart side by side or 64 points apart top to bottom. For example, put four signers on the last page of file 5 at (36, 36), (300, 36), (36, 100) and (300, 100).
- **Different signers on different pages:** add one field per box. Each signer sees and fills only their own fields. You can add up to 100 fields.

The action sends only the files in **Files**, in that order. To send some of a record's PDFs, choose them in the Flow. In a Screen Flow, show the record's files in a **Data Table** and add the selected IDs. In an automated Flow, filter **Get Records** on ContentVersion by title, by date or by a checkbox you add to Files.

The action also runs in autolaunched and record-triggered Flows:

- **Trigger on an update,** such as a status changing to Ready for Signature, rather than on create. A new record usually has no files attached yet.
- **Use the Run Asynchronously path.**
- **Leave Send Branded Emails on.** There is no screen to show the links.
- **Check Success** and record **Error Message** when it is false.
- **Give the running user access.** The user whose change starts the Flow needs a Portwood permission set and access to the record and its files.

Portwood builds the signing document when the first signer opens the link and checks every field then. If a field does not fit its page, the signer sees which field is wrong and nothing is signed: correct the Flow and send again. Send a test request to yourself whenever you change field positions. The Certificate of Completion lists the files when there is more than one. These requests are signed with the signing link, not in **Portwood: Sign in Flow**.

You are done when your test request opens with each field where you expected it, and the signed PDF appears on the record after the last signer finishes.

#### Sign inside the Flow screen

Use the **Portwood: Sign in Flow** screen component when the signer is already signed in to Salesforce or to your Experience Cloud site and should sign without leaving the Flow. **Signing as an authenticated user requires a Portwood site license**, including when employees sign inside Salesforce or customers sign inside a portal. For a public recipient, send the private signing link through the licensed site guest user. [Get a site-license quote](https://calendar.app.google/HJLhcSFRFDoqxXEM9)

1. Add **Portwood: Create Signature Request** as described above. Set **Send Branded Emails** to `False` when the person signs right away in the Flow.
2. Add a **Screen** element. From the **Custom** components, drag **Portwood: Sign in Flow** onto it.
3. Set **Signer URLs (collection)** to the action's **Signer URLs** output. The component signs for the first link, so use this for a single-signer request. For several signers, loop over **Signer URLs** and set **Signer URL** to the current item instead.
4. After the screen, add a **Decision** on the component's outputs.

| Output               | Meaning                                             |
| -------------------- | --------------------------------------------------- |
| **Signed**           | True once this signer's signature is recorded       |
| **Declined**         | True if the signer declined; the Flow continues     |
| **Request complete** | True when every signer on the request has signed    |
| **Signer status**    | The signer's status, such as `Signed` or `Declined` |
| **Error message**    | Why signing could not proceed, if it could not      |

![The signer selects SIGN HERE directly on the service acceptance document inside the Flow.](docs/images/userguide/v3.64/embedded-sign.png)

The signer clicks **SIGN HERE** on the document, draws or types their signature in the dialog that opens over the document, and chooses **Save & Next** to move to the next field. After the last field, they tick the consent box in **Complete Signing** and choose **Finish & Submit**. The Flow moves to the next screen as soon as the signature is recorded. Turn on **Wait for the user to select Next after signing** to let the signer select **Next** themselves.

For an Experience Cloud member, give access to the site page and to run this specific Screen Flow through their profile or permission set. Assign **Portwood Portal Signer** for the embedded signing component. An internal non-admin using **Portwood User** also needs **Portwood Portal Signer** for that component. Open the page as an intended signer and check that the Flow reaches the document. [Salesforce instructions for access to a specific Flow](https://help.salesforce.com/s/articleView?id=platform.flow_distribute_security.htm&language=en_US&type=5)

The signature is saved the same way as on the signing page, with the same audit record, document hash, Certificate of Completion, and completion emails. You are done when your test Flow reaches the screen after signing and the signed PDF appears on the related record.

If the screen says the document can't be signed here, the request is a prepared uploaded PDF or the document is too large; use the returned signing link for those requests.

#### In-session signing

A screen Flow can direct a signer to their returned signing URL. This keeps signing inside Portwood's audited signing surface. On a sequential request, signer URLs are returned in signer order; capture the first URL with a loop/assignment if the first person signs immediately.

The **Send Branded Emails = False** input suppresses the initial invitations. On sequential requests it does not suppress every later signer's automatic invitation. Choose one deliberate delivery approach to avoid duplicate invitations.

Legacy custom-signature actions do not accept modern v3 signer tokens. Use the returned Portwood signing link for current requests; see the [automation reference](https://github.com/Portwood-Global-Solutions/Portwood/blob/main/docs/reference/automation.md) for compatibility and advanced options.

Use [Collect signer answers](#signer-inputs) for `{?key}` fields, optional certificate entries, and single-signer record writeback.

For a signing-site link that keeps the interview open, follow [Open the signing site from a Screen Flow](#signing-site-handoff). To start a request from approval or act on completion, see [Platform event recipes](#signing-events).
