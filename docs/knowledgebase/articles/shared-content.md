Write a clause once and reuse it in several documents. A snippet can hold both fixed wording and Salesforce merge tags. The same clause can address each customer by name.

#### Create shared content

1. Open **Portwood > Assets > Terms & snippets**.
2. Select **New shared content**.
3. Enter a name, optional category, and permanent asset key.
4. Use **Write** for common formatting, **HTML source** for exact inline styles and tables, or **Preview** to review the rendered section.
5. Save the content and choose **Copy tag**.

The copied tag looks like this:

    {%snippet:terms-and-conditions}

Insert the tag where the complete section should appear. In HTML or Canvas authoring, use the shared-content insertion control when available. Keep the tag on its own line when the surrounding layout needs a separate paragraph.

#### Put a customer’s name inside a snippet

1. In **Terms & snippets**, create a snippet with the key `guide-service-handoff`. In **HTML source**, paste this paragraph and save it with **Active for document generation** selected.

    ```html
    <p>After acceptance, our service coordinator will arrange a handoff with <strong>{Name}</strong>.</p>
    ```

2. In your Account template, include **Account Name** in the selected fields. Paste the snippet’s copied tag where you want the paragraph to appear.

    ```html
    {%snippet:guide-service-handoff}
    ```

3. Select a sample Account in the designer and generate its PDF. For **Alder Works**, the last words are **“a handoff with Alder Works.”** You can see them under **Handoff and acceptance** on page four of the [finished service review](https://github.com/Portwood-Global-Solutions/Portwood/blob/main/docs/knowledgebase/examples/acceptance/service-review.pdf).

![Preview shows the shared clause with {Name} still visible. Selecting a record when generating the document fills in the name.](docs/images/userguide/v3.64/snippet-record-preview.png)

The snippet editor’s **Preview** shows the HTML formatting. You’ll still see `{Name}` there because the snippet editor has no record selected. The template’s sample record supplies the value when you generate.

**Using a snippet in a list?** Suppose your snippet contains `<p>Hello, {Name}.</p>`. Put its tag inside `{#Contacts}…{/Contacts}` on an Account template and select **Contacts → Name** in the template data. Each greeting uses that Contact’s name. Place the same tag outside the loop to use the Account’s name.

#### Reuse a signature block

A snippet can hold signing fields as well as wording. Build the closing "accepted and agreed" block once and add it to every agreement. Portwood inserts the snippet before it looks for signing fields, so each tag inside it becomes a field at its own position. This works in HTML and Word templates and in multi-document packets.

1. In **Terms & snippets**, create a snippet with the key `signature-block`. In **HTML source**, paste this block and save it with **Active for document generation** selected.

    ```html
    <p><strong>ACCEPTED AND AGREED:</strong></p>
    <table style="width:100%;">
        <tr>
            <td style="width:50%;"><strong>{Account.Name}</strong></td>
            <td><strong>Your Company, LLC</strong></td>
        </tr>
        <tr>
            <td>{@Signature_Customer:1:Full}</td>
            <td>{@Signature_Company:1:Full}</td>
        </tr>
        <tr>
            <td>Title: {@Signature_Customer:1:Title}</td>
            <td></td>
        </tr>
        <tr>
            <td>Date: {@Signature_Customer:1:Date}</td>
            <td>Date: {@Signature_Company:1:Date}</td>
        </tr>
    </table>
    ```

2. In each Opportunity agreement template, include **Account → Account Name** in the selected fields. Paste `{%snippet:signature-block}` where the block should appear.
3. Send the template for signature with two signers whose roles are **Customer** and **Company**.

**You are done when:** **Signature Placements Detected** lists **Customer: Full, Title, Date** and **Company: Full, Date**. In a practice request, the customer is asked for a signature and a title, and the signed PDF shows both under the account name.

`{@Signature_Customer:1:Title}` asks the signer to type their job title or authority to sign. It needs no setup in each template. A signer input such as `{?signerTitle}` works only in templates where that input is set up under **Signer Inputs**. In any other template that reuses the snippet, the signer is not asked and the line prints blank. [Collect signer answers](#signer-inputs)

Each role in the snippet must match a signer's role in the request. `{Account.Name}` needs a template whose base object relates to Account; on an Account template, use `{Name}`. [Send a template for signature](#sign-template)

#### Try the clause as a teammate

Generate a practice document as someone who normally uses the template. Check that the clause appears with that record’s details. If another editor will maintain the wording, have them open the same clause and save a practice revision in your sandbox. If Salesforce reports insufficient access to the asset, ask your administrator to check the teammate’s Portwood permission set and access to that asset. [Set up access](#manage-access)

#### Revisions and activation

A shared-content asset uses the latest active revision. Changing only **Active for document generation** updates the asset status without creating another content revision. Editing the name, category, or HTML content creates a new revision when you choose **Save new version**.

Use **Revision history** to inspect an earlier version. **Restore as new revision** copies that version into a new revision while retaining the intervening history. Inactive or missing content is reported during generation instead of being silently omitted.

#### Formatting and fonts

Use HTML body fragments with paragraphs, headings, lists, tables, links, alignment, page breaks, and inline styles. The editor keeps the content inside its frame when switching between Write, HTML source, and Preview. Pasted text keeps its meaningful spacing and paragraph breaks.

Custom fonts are retired, so don't add font tags to a fragment. A fragment that already contains one keeps printing with that face in PDF output. Native Word, Excel, and PowerPoint output carries the font family and formatting; recipients need the font installed in their Office application for the same typeface to display.

Images and other reusable assets can be referenced with their normal asset tags. Copy the real image tag from Assets rather than typing an unapproved key.

#### Supported templates and output

Shared content is designed for HTML and Canvas templates and is also expanded in supported native Office merge paths. Test the actual output format when the fragment contains complex tables, lists, images, or custom fonts.

PowerPoint templates produce native PPTX files. PDF is not an available output choice for PowerPoint templates; use Word, HTML, or Canvas when the finished document must be PDF.

#### Limits and safety

Snippets are body fragments, not full HTML documents. Scripts, event handlers, external stylesheets, executable CSS, data-URI images, and unsafe URLs are rejected. Add document-wide styles and page settings to the template.

Select every field and relationship the snippet uses in each template where you reuse it.

A snippet can contain another snippet. Portwood detects cycles and stops on a missing or inactive key. The expansion allows up to eight nested levels, 100 distinct keys and 1,000,000 characters after expansion. A saved fragment is limited to 250,000 characters. Use **Revision history → Restore as new revision** to recover the last working text.

![A saved service handoff clause in HTML source mode with its permanent snippet tag](docs/images/userguide/v3.64/shared-clause.png)
