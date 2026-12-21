# Portwood — Document Generation for Salesforce

Generate PDF, Word, Excel, and PowerPoint documents from any Salesforce record. Merge PDFs, add barcodes and QR codes, compute totals — 100% native: no external services, no callouts, your data never leaves Salesforce. The source is available under the Apache 2.0 license. The managed package is distributed through Salesforce AppExchange.

[Join the Community Channel](https://portwood.dev/community) | [Website](https://portwood.dev) | [Roadmap](https://portwood.dev/roadmap)

[![Version](https://img.shields.io/badge/version-3.68.0-blue.svg)](#install)
[![License: Apache 2.0](https://img.shields.io/badge/License-Apache%202.0-blue.svg)](LICENSE)
[![Platform](https://img.shields.io/badge/platform-Salesforce-00A1E0.svg)](https://www.salesforce.com)
[![Namespace](https://img.shields.io/badge/namespace-portwoodglobal-purple.svg)](#install)
[![Apex Tests](https://img.shields.io/badge/Apex_Tests-2461_passing-brightgreen)](#security)
[![Coverage](https://img.shields.io/badge/Coverage-80%25-brightgreen)](#security)
[![Security](https://img.shields.io/badge/Code_Analyzer-0%2F0%2F0-brightgreen)](#security)
[![Website](https://img.shields.io/badge/website-portwood.dev-blue)](https://portwood.dev)

---

## Install

[Get the base Portwood package on Salesforce AppExchange](https://appexchange.salesforce.com/appxListingDetail?listingId=5a580bd8-2745-41e5-b62c-c495957857d3). Choose your production org or sandbox during installation. [3.68 release notes and install links](https://github.com/Portwood-Global-Solutions/Portwood/releases/tag/v3.68.0).

**Then:** Assign **Portwood Admin** permission set | Enable **Blob.toPdf() Release Update** | Open the **Portwood** app

### Deploy the open-source base app

[Follow the source deployment guide](https://portwood.dev/deploy-from-source/) to set up a scratch org or sandbox, deploy the included manifest, verify your first PDF, and move to production.

Clone the repository to get the base app and its matching `manifest/package.xml` together:

```bash
git clone --branch main https://github.com/Portwood-Global-Solutions/Portwood.git
cd Portwood
```

From the repository root, deploy the supplied manifest to an authenticated scratch org or sandbox. Replace `portwood-test` with its CLI alias.

```bash
sf project deploy start --manifest manifest/package.xml --target-org portwood-test --test-level RunLocalTests --api-version 67.0 --wait 60
```

After deployment succeeds, assign the admin permission set and open **App Launcher → Portwood**:

```bash
sf org assign permset --name DocGen_Admin --target-org portwood-test
```

### Optional — AI template authoring

For standard installs and upgrades, use the base Portwood links under [Install](#install). You do not need the Agentforce Extension.

**Portwood Agentforce Extension** `04tVx000000zxUbIAI` adds _Generate with
Agentforce_: describe a document and Portwood writes the template, or ask for a
change in plain English and it revises the one you have. Requires Portwood 3.46+
and Einstein/Prompt Builder. **Free, and no installation key** as of v1.1.0.

[Install optional Agentforce Extension in Production](https://login.salesforce.com/packaging/installPackage.apexp?p0=04tVx000000zxUbIAI) | [Install optional Agentforce Extension in Sandbox](https://test.salesforce.com/packaging/installPackage.apexp?p0=04tVx000000zxUbIAI)

It ships separately because a package containing `ConnectApi.EinsteinLLM` or a
`GenAiPromptTemplate` is refused at install in any org without Einstein. Keeping
it optional is what lets Portwood install everywhere. See
[UserGuide § 5.7.11](UserGuide.md#5711-generate-the-template-with-agentforce-v346).

---

## User guide

Follow the [visual user guide](https://portwood.dev/guide) or read the complete
[knowledgebase](UserGuide.md): first document, template design, worked examples, bulk
generation, signatures, and troubleshooting. Documentation contributors edit the small
[task articles](docs/knowledgebase/MAINTAINING.md) and regenerate the guide.

## Quick Start

1. **Create a template** — design one in the browser with the **Canvas designer**, or bring a Word, Excel, PowerPoint, or HTML file you already have. Choose your Salesforce object.
2. **Select your fields** — use the visual query builder, or paste a full SOQL statement for complex nested relationships.
3. **Add tags** — type `{Name}` where you want data. If you brought a file, upload it (or a Google Docs "Download → Web Page" zip for HTML templates).
4. **Generate** — from any record page, in bulk, or from a Flow.

Download example templates from [portwood.dev](https://portwood.dev).

---

## What You Can Do

### Template Formats

| Format                   | Template                | Output Options | Best For                                                   |
| ------------------------ | ----------------------- | -------------- | ---------------------------------------------------------- |
| **Canvas** _(beta)_      | designed in-browser     | PDF            | Laying a page out yourself — no Word, no HTML              |
| **Word**                 | `.docx`                 | PDF or DOCX    | Contracts, proposals, invoices, letters                    |
| **HTML** (v1.61+)        | `.html`, `.htm`, `.zip` | PDF            | Google Docs, Notion, ChatGPT, Apple Pages, any HTML source |
| **PDF** (v3.03+)         | `.pdf`                  | PDF            | Fillable PDF forms / AcroForm field mapping                |
| **Excel** _(alpha)_      | `.xlsx`                 | XLSX           | Data exports, reports, financial summaries                 |
| **PowerPoint** _(alpha)_ | `.pptx`                 | PPTX           | Presentations, slide decks                                 |

Word and HTML are the fully supported authoring formats — both handle images, rich text, headers/footers, barcodes, charts, and PDF output. **Excel and PowerPoint are alpha:** core merge mechanics work (fields, parent lookups, loops including PowerPoint slide-table rows, format suffixes), but expect rough edges — PowerPoint→PDF isn't supported by the Salesforce platform, and complex Excel formulas may not survive merging. For mission-critical decks and spreadsheets today, render to PDF or DOCX. See [UserGuide § 2](UserGuide.md#2-what-portwood-does).

**HTML templates** accept Google Docs "Download → Web Page" zips directly — the admin UI unzips client-side, extracts each image into a ContentVersion, and rewrites the HTML to reference them. Inline `data:image/...` URIs from Notion / ChatGPT / rich-text paste are handled the same way. Optional `Header HTML` / `Footer HTML` fields with a WYSIWYG editor (and a **Show HTML** toggle for raw-source edits) support merge tags including `{PageNumber}` and `{TotalPages}`.

### Canvas Designer (v3.54+, Beta)

**Design a document in the browser.** Pick **Start from a blank canvas** in the template wizard and you get an artboard the size of your page: drag a box where you want it, and that is where it prints. No Word, no HTML, nothing to upload.

- **Boxes go where you put them** — position and size in inches, pinned to the page or flowing with the content
- **Text, tables, images, shapes, QR codes and barcodes, signature placements** — with a rich-text editor inside any text box
- **Tables that grow with your data** — a row per related record, a nested list underneath each row (an opportunity's products under each opportunity), and totals that add themselves up
- **Images from your Asset Library** — the same shared images the rest of Portwood uses
- **Show a box only when it applies** — attach a condition and it appears only for the records that meet it
- **Import an existing HTML template** and keep editing it as boxes
- Undo/redo, layering, duplicate page, custom page sizes

Canvas templates always produce a PDF. **Marked Beta** — it is in customers' hands and working, and we are still adding to it (running headers and footers, multi-select, keyboard nudge). Existing templates are unaffected.

### Template Designer (v3.34+)

You don't have to leave Salesforce to author a template. The **Visual Designer** edits an HTML template on a real page canvas — WYSIWYG or raw source, switchable at any time:

- **Insert panel** — blocks, tables, charts, barcodes, special characters (or press `` ` `` anywhere on the page)
- **Tags panel** — your query's merge fields as clickable chips, styled inline like ordinary text
- **Images** — shared Asset Library, drag to place, corner-resize, align, double-click to edit the tag
- **Query panel** — the same click-to-build query tree used everywhere else, editable without leaving the designer
- **Versions, Header/Footer, and Watermark panels** — including background watermarks with baked-in opacity so canvas and PDF match
- **PDF Preview** — opens your unsaved draft in the native viewer, with nothing written to Files

**Generate with Agentforce (v3.46+)** — describe the document and Portwood writes the template; ask for a change in plain English and it revises what's on the canvas. Everything the model produces is validated against the PDF engine first (invisible `rgba()` tints flattened to hex, ignored `border-radius`/`box-shadow` stripped, stranded loop tags moved into cells), and any merge tag that went missing on an edit is reported by name. Reached through `ConnectApi`, not an HTTP callout. Requires the optional [Agentforce Extension](#optional--ai-template-authoring); **Copy AI Prompt** gives you the same brief for your own assistant without it.

### Merge Tags

| Tag                                     | What It Does                                | Example                                                      |
| --------------------------------------- | ------------------------------------------- | ------------------------------------------------------------ |
| `{FieldName}`                           | Insert a field value                        | `{Name}`, `{Email}`, `{Phone}`                               |
| `{Parent.Field}`                        | Pull from a related record                  | `{Account.Name}`, `{Owner.Email}`                            |
| `{#ChildList}...{/ChildList}`           | Repeat for each child record                | `{#Contacts}{FirstName}{/Contacts}`                          |
| `{#GroupBy List by Field}...{/GroupBy}` | One block/table per distinct value (v3.42+) | `{#GroupBy Lines by Product2.Family}{GroupName}…{/GroupBy}`  |
| `{#BoolField}...{/BoolField}`           | Show/hide based on checkbox                 | `{#IsActive}Active member{/IsActive}`                        |
| `{#Field}...{:else}...{/Field}`         | Show/hide with fallback                     | `{#Industry}Sector: {Industry}{:else}No industry{/Industry}` |
| `{^Field}...{/Field}`                   | Show when field is false/blank              | `{^HasDiscount}No discount applied{/HasDiscount}`            |
| `{#IF Field op Value}...{/IF}`          | Compare field against value                 | `{#IF Amount > 50000}Premium{:else}Standard{/IF}`            |
| `{RichTextField}`                       | Rich text with formatting and images        | `{Description}` renders bold, italic, lists                  |
| `{RowNumber}` (v3.49+)                  | 1-based row counter inside any loop         | `{#Contacts}{RowNumber}. {Name}{/Contacts}`                  |
| `{Today}` / `{Now}`                     | Generation date / date-time                 | `{Today:MMMM d, yyyy}`                                       |
| `{RunningUser.Field}`                   | Who generated the document                  | `Prepared by {RunningUser.Name}`                             |
| `{#Approvals}...{/Approvals}` (v1.92+)  | Classic approval history related list       | `{#Approvals}{StepStatus} — {ActorName}{/Approvals}`         |

`{RowNumber}` restarts per nested loop and per `{#GroupBy}` group, and counts straight through on giant-query tables. Full reference in [UserGuide § 7](UserGuide.md#7-merge-tag-reference).

### Formatting

| Tag                      | Output                     |
| ------------------------ | -------------------------- |
| `{CloseDate:MM/dd/yyyy}` | 03/18/2026                 |
| `{Amount:currency}`      | $500,000.00                |
| `{Rate:percent}`         | 15.5%                      |
| `{Quantity:number}`      | 1,234                      |
| `{IsActive:checkbox}`    | [X] or [ ]                 |
| `{StageName:label}`      | User-facing picklist label |

### Aggregates

Place these **outside** the loop to compute totals from child records:

| Tag                                     | Example                                |
| --------------------------------------- | -------------------------------------- |
| `{SUM:List.Field}`                      | `{SUM:QuoteLineItems.TotalPrice}`      |
| `{COUNT:List}`                          | `{COUNT:Contacts}`                     |
| `{AVG:List.Field}`                      | `{AVG:OpportunityLineItems.UnitPrice}` |
| `{MIN:List.Field}` / `{MAX:List.Field}` | `{MIN:QuoteLineItems.Quantity}`        |

### Images

Store a ContentVersion ID (starts with `068`) in a text field, then use `{%FieldName}` in your template:

| Tag                     | What It Does                                   |
| ----------------------- | ---------------------------------------------- |
| `{%Logo__c}`            | Insert image at original size                  |
| `{%Logo__c:200x60}`     | Fixed size: 200px wide, 60px tall              |
| `{%Logo__c:100%x}`      | Full page width, keep aspect ratio             |
| `{%Logo__c:m100%xm50%}` | Shrink to fit within page width and 50% height |

Images work in both **PDF** and **DOCX** output. You can also embed images directly in your Word template — they render in PDFs automatically.

### Rich Text Fields

Rich text fields render with full formatting (bold, italic, lists, images) in PDF output. Images inside rich text fields work in PDFs. For DOCX output, use `{%FieldName}` image tags instead of rich text images.

### Barcodes & QR Codes

Word **and** HTML templates (HTML support added in v3.15), across PDF and DOCX output. Generated natively in Apex — no external services required.

| Tag                             | What You Get                     |
| ------------------------------- | -------------------------------- |
| `{*ProductCode}`                | Code 128 barcode                 |
| `{*ProductCode:code128:300x80}` | Barcode at 300px wide, 80px tall |
| `{*Website:qr}`                 | QR code (150px default)          |
| `{*TrackingUrl:qr:200}`         | QR code at 200px square          |

QR codes use Level Q error correction and support values up to 600 characters. For printed or mailed documents, short URLs or tokens under 120 characters scan most reliably at 1 inch square. **Only `code128` and `qr` are supported** — an unsupported type (e.g. `code39`) renders nothing, silently.

### Charts (v1.99+)

Nine chart styles, one tag, every output format. Pure-Apex PNG rasterization — no `<canvas>`, no external services, no JavaScript libraries. Works in HTML→PDF (Flying Saucer), Word DOCX, Word→PDF, PowerPoint PPTX, and server-side Flow / batch / Queueable contexts.

```
{Chart:Survey_Responses__r:Selected_Answer__c}                                                            ← bar (default)
{Chart:Survey_Responses__r:Department__c:pie:title=Department Share}
{Chart:Survey_Responses__r:Selected_Answer__c:stacked:groupBy=Department__c&colSort=Eng,Sales,Marketing}
{Chart:Survey_Responses__r:Selected_Answer__c:line:groupBy=Department__c&colSort=Eng,Sales,Marketing}
```

| Style       | Visual                                               | Best for                                      |
| ----------- | ---------------------------------------------------- | --------------------------------------------- |
| `bar`       | Horizontal bars, label + count + percent             | One dimension, long labels                    |
| `column`    | Vertical bars                                        | One dimension, short labels                   |
| `pie`       | Pie + right-side legend                              | Share of total, ≤8 slices                     |
| `donut`     | Pie with center hole                                 | Pie, lighter visual                           |
| `pivot`     | Cross-tab table with Total column                    | Numeric matrix readout                        |
| `stacked`   | Horizontal stacked bar segmented by `groupBy`        | "How does each row split across dimension 2?" |
| `clustered` | Vertical clustered bars, mini-bar per col            | Side-by-side comparison                       |
| `line`      | Polyline through (bucket index, count), multi-series | Trend / ordering matters                      |
| `area`      | Line + semi-transparent fill below each series       | Trend + accumulated volume                    |

Composable modifiers: `title=`, `width=`, `height=`, `where=` (SOQL fragment), `groupBy=`, `colSort=`, `colors=` (hex palette), `split=` (multi-select delimiter), `scale=`, `htmlRender=svg`. Aggregates via SOQL `GROUP BY` — constant cost regardless of row count (verified end-to-end at 30,000 child rows). Full reference + LLM authoring prompt in `UserGuide.md` §7.6; reference templates ship in `docs/ChartEngineShowcase.{html,docx}`.

### Repeating Tables

To repeat rows inside a table (not the whole table), put the loop tags in the data row:

| Name                                | Title     | Email                |
| ----------------------------------- | --------- | -------------------- |
| `{#Contacts}{FirstName} {LastName}` | `{Title}` | `{Email}{/Contacts}` |

The `{#Contacts}` goes in the first cell and `{/Contacts}` goes in the last cell of the same row. The header row stays fixed, and the data row repeats for each record.

### Cover Pages & Section Breaks

- **Title pages** — If your Word template has "Different First Page" enabled, the PDF will suppress headers and footers on page 1. Your cover page stays clean.
- **Section breaks** — Section breaks in your Word template create proper page breaks in the PDF.

### Page Breaks in Loops

Put a page break inside a loop to give each child record its own page:

```
{#Opportunities}
Customer: {Account.Name}
Amount:   {Amount:currency}
                              ← page break here (Insert → Page Break in Word)
{/Opportunities}
```

### PDF Merger

Six ways to combine PDFs:

| Mode                  | What It Does                                                                          |
| --------------------- | ------------------------------------------------------------------------------------- |
| **Generate & Merge**  | Generate a doc, then append existing PDFs from the record                             |
| **Document Packets**  | Generate from multiple templates, merge into one PDF                                  |
| **Merge Only**        | Combine existing PDFs on the record with drag-and-drop ordering                       |
| **Child Record PDFs** | Pull PDFs from child records (e.g., all Opportunity PDFs under an Account)            |
| **Bulk Merge**        | After bulk generation, merge all generated PDFs into one download                     |
| **Flow Action**       | Merge uploaded PDFs server-side using ContentVersion IDs as Text or a Text collection |

**Portwood: Merge PDFs** runs entirely in Apex and returns the new File IDs. It supports modern compressed PDFs and ordinary forms, with optional record attachment and duplex padding. Apex file-size limits and PDF restrictions apply; see [the Flow recipe](UserGuide.md#11101-merge-existing-pdfs-entirely-in-flow).

### Giant Query Engine

Records with **2,000 to 50,000+ child records** are detected automatically. Same template, same button — the engine handles pagination and async processing behind the scenes.

### E-Signatures

Collect legally valid electronic signatures directly from Portwood — no third-party tools required. Built-in Simple Electronic Signature (SES) support that's valid under the US ESIGN Act and UETA. Guided field-to-field signing **on the actual PDF** — **draw or type** signatures and initials — date stamps, document packets, parallel / sequential / single multi-signer flows, decline flow, sender **and signer** completion notifications, and a **Certificate of Completion** (signed timestamps, IP, consent, document hash) — all 100% native. Send from the **Signature Sender** UI or trigger from a **Flow / platform event** — both take the same guided experience. Signed documents follow your template's **Document Title Format** naming, and each signature lands as a clean, professional signature stamp card.

**Signature tag syntax:** `{@Signature_Role:Order:Type}`

| Type       | What It Does                       | Example                         |
| ---------- | ---------------------------------- | ------------------------------- |
| `Full`     | Signer types their full legal name | `{@Signature_Buyer:1:Full}`     |
| `Initials` | Signer types their initials        | `{@Signature_Buyer:2:Initials}` |
| `Date`     | Auto-filled server timestamp       | `{@Signature_Buyer:3:Date}`     |
| `DatePick` | Signer selects a date              | `{@Signature_Buyer:4:DatePick}` |

Backward compatible: `{@Signature_Buyer}` still works (treated as `:1:Full`).

**How it works:**

1. Add signature tags to your Word template — Portwood auto-detects roles and placement types
2. Select template(s) from the Send For Signature tab — preview the merged document before sending
3. Each signer receives a branded email with a secure link
4. Signers verify their email with a 6-digit PIN, then walk through each placement step by step — an arrow points to where they need to sign, initial, or add a date
5. The document updates live as each placement is confirmed — signers can leave and resume later
6. After all signers complete, Portwood generates a signed PDF with an Electronic Signature Certificate

**Key features:**

- **Guided signing** — step-by-step walk-through with live document updates and arrow indicators
- **Document packets** — send multiple templates as one signing session (e.g., NDA + Contract + Addendum)
- **Sequential signing** — signers go one at a time in order (next signer notified after previous completes)
- **Decline flow** — signers can decline with a reason; sender is notified immediately
- **Sender notifications** — email alerts when each signer completes, when all are done, or when someone declines
- **Sender preview** — see the fully merged document with highlighted signature placements before sending
- **Resume support** — per-placement persistence; signers pick up exactly where they left off
- **Signer form fields** — collect input during signing (text, picklist, checkbox, date) and write the answers back to the related record automatically
- **In-person signing** — bypass the email PIN for signing on the spot, on freshly-created or previously-sent requests
- **Automated reminders** — configurable reminder emails for signers who haven't responded
- **Setup validation** — automated checklist verifies site, permissions, OWA, and email deliverability

**What's captured for every signature:**

| Data Point         | How                                                                    |
| ------------------ | ---------------------------------------------------------------------- |
| Signer identity    | Email PIN verification (SHA-256 hashed, 10-min expiry, 3 attempts max) |
| Consent            | Explicit checkbox — timestamp recorded                                 |
| IP address         | Server-side capture via request headers, shown on PDF certificate      |
| User agent         | Browser fingerprint                                                    |
| Document integrity | SHA-256 hash of the final PDF                                          |
| Tamper evidence    | Field history tracking on all audit fields                             |

**Verification:** Every signed PDF includes a certificate page with signer details (name, role, email, IP address, timestamps) and a verification URL. The verify page lets anyone upload a PDF to check its hash against the audit record — the file never leaves the browser.

**Admin setup:** Configure a Salesforce Site, assign the Guest Signature permission set, set an Org-Wide Email Address, and customize email branding — all from the Signatures tab in the Command Hub. An automated setup checklist shows green/red status for each requirement. See the Learning Center for step-by-step instructions.

### Query Builder

The query builder accepts full SOQL statements with unlimited nesting depth. Paste a query like:

```sql
SELECT Name, Industry,
    (SELECT FirstName, LastName, Account.Name FROM Contacts),
    (SELECT Name, Amount,
        (SELECT Quantity, Product2.Name FROM OpportunityLineItems)
    FROM Opportunities WHERE StageName = 'Closed Won')
FROM Account
```

The builder parses the query, displays the field tree with parent lookups highlighted, and generates copy-paste merge tags for your template. Outer `SELECT` / `FROM` clauses are stripped automatically — Portwood always runs against a specific record.

**Tips:**

- Test your query in Developer Console or tools like [Salesforce Inspector](https://chromewebstore.google.com/detail/salesforce-inspector-reloaded/hpijlohoihegkfehhibggnkbjhoemldh) before pasting.
- Use AI to help build complex queries — Agentforce, ChatGPT, Gemini, and Claude can all generate valid SOQL with nested relationships.
- Subqueries support WHERE, ORDER BY, and LIMIT clauses.
- Parent lookups (e.g., `Account.Name`, `Product2.Family`) work at every nesting level.

### Automation

Six Flow invocable actions ship with the package:

| Flow Action                          | Class                          | Use In                                                      |
| ------------------------------------ | ------------------------------ | ----------------------------------------------------------- |
| Generate Document                    | `DocGenFlowAction`             | Record-Triggered Flows, Screen Flows                        |
| Generate Bulk Documents              | `DocGenBulkFlowAction`         | Scheduled Flows, bulk processing (sort order, WHERE filter) |
| Generate Document (Auto Giant Query) | `DocGenGiantQueryFlowAction`   | Records whose child-row count is unpredictable              |
| Create Signature Request             | `DocGenSignatureFlowAction`    | Guided signing from a Flow — returns signing URLs           |
| Write Back Signer Form Fields        | `DocGenFieldWritebackService`  | Retry/custom flows (writeback is automatic)                 |
| Send Existing Document for Signature | `DocGenSignaturePdfFlowAction` | **Deprecated** — use Create Signature Request               |

Templates can be addressed by **API Name** instead of Id (v3.28+), so a Flow survives a template rebuild. Three further helpers (`DocGenSignatureValidator`, `DocGenSignatureSubmitter`, `DocGenSignatureFinalizer`) support custom signing UIs. Full signatures and worked recipes in [UserGuide § 11](UserGuide.md#11-flow-automation-cookbook) and [§ 12.4](UserGuide.md#124-flow-invocable-actions-full-signatures).

You can also call `DocGenService.generateDocument` directly from Apex, or feed a template from your own class through the [`DocGenDataProvider` interface](UserGuide.md#125-docgendataprovider-interface--custom-data-source) — computed values or external data, no query builder involved.

### Generating & Bulk Generation

From a record page, choose **Save to Record**, **Download**, or **Save & Download** (v3.49+) — the last generates once and does both, with no size limit on either half.

Bulk generation runs the same templates across thousands of records: enter a filter condition, pick a **sort order** (any field, including a field on a related record), and submit. Real-time progress tracking in the app, and generated PDFs can be merged into a single combined download.

---

## What Works in PDF vs DOCX

| Feature                                        | PDF                          | DOCX                           |
| ---------------------------------------------- | ---------------------------- | ------------------------------ |
| All merge tags and formatting                  | Yes                          | Yes                            |
| Bold, italic, underline, colors, font sizes    | Yes                          | Yes                            |
| Tables with borders, shading, column widths    | Yes                          | Yes                            |
| Template-embedded images                       | Yes                          | Yes                            |
| Dynamic images from record fields (`{%Field}`) | Yes                          | Yes                            |
| Rich text field formatting                     | Yes                          | Yes                            |
| Rich text images                               | Yes                          | No — use `{%Field}` image tags |
| Barcodes and QR codes                          | Yes                          | Yes                            |
| Charts (`{Chart:…}`)                           | Yes                          | Yes                            |
| Clickable hyperlinks                           | Yes (v1.1.3+)                | Yes                            |
| Page numbers in headers/footers                | Yes                          | N/A (Word handles natively)    |
| Cover page (no header on page 1)               | Yes                          | N/A (Word handles natively)    |
| Custom fonts (Calibri, branded, etc.)          | No — falls back to Helvetica | Yes — preserves original fonts |

---

## PDF Font Support

Salesforce's PDF engine supports these fonts:

| Font                 | CSS Name             | When It's Used                                                |
| -------------------- | -------------------- | ------------------------------------------------------------- |
| **Helvetica**        | `sans-serif`         | Default for all text                                          |
| **Times**            | `serif`              | If explicitly set in template                                 |
| **Courier**          | `monospace`          | Fixed-width text                                              |
| **Arial Unicode MS** | `'Arial Unicode MS'` | Symbols, checkmarks, and CJK / Greek / Cyrillic / Hebrew text |

Custom fonts from your Word template (Calibri, Cambria, branded typefaces) **fall back to Helvetica** in PDF output. If custom fonts matter, generate as DOCX — Word preserves the original fonts.

### Symbols and non-Latin text need Arial Unicode MS — by name

This one is worth knowing before it costs you an afternoon. Characters like ✓ ✔ ☑ ☐ ✗ ● ★ → √ ≤ ≥, and any Chinese, Japanese, Korean, Greek, Cyrillic or Hebrew text, render as **nothing at all** under the default fonts — no glyph, no empty box, no warning. The paragraph simply comes out short.

Set the font explicitly and they draw correctly, in regular, bold and italic:

```css
font-family: 'Arial Unicode MS';
```

The Canvas designer's **Symbols** control inserts them with the font already attached, so this is handled for you there. Wingdings and other symbol fonts are still not available at all.

---

## What PDF Can't Do

These are Salesforce platform limitations, not Portwood bugs:

| Not Supported            | Why                                                                                                  | Workaround                                                                  |
| ------------------------ | ---------------------------------------------------------------------------------------------------- | --------------------------------------------------------------------------- |
| Custom fonts             | `Blob.toPdf()` only has 4 built-in fonts                                                             | Generate as DOCX                                                            |
| `@font-face` CSS         | Not supported by the PDF renderer                                                                    | Generate as DOCX                                                            |
| Text boxes and shapes    | Word drawing objects aren't converted to HTML                                                        | Use tables for layout                                                       |
| SmartArt, Word charts    | Word's own graphics aren't rendered in the HTML conversion                                           | Use Portwood's `{Chart:…}` tag, or insert as an image                       |
| Wingdings / symbol fonts | Not among the engine's fonts — glyphs render as empty boxes                                          | Checkbox glyphs auto-translate; use Unicode symbols in `'Arial Unicode MS'` |
| CSS Grid / Flexbox       | The PDF renderer supports CSS 2.1 only                                                               | Use tables                                                                  |
| JavaScript               | Ignored by the renderer                                                                              | N/A                                                                         |
| Even/odd page headers    | Not currently supported                                                                              | Same header on all pages                                                    |
| Multiple section headers | One header/footer set per document                                                                   | Use page breaks, not section-specific headers                               |
| Multi-column layouts     | CSS columns not supported by the PDF engine                                                          | Use tables for column layouts                                               |
| PowerPoint → PDF         | The platform can't convert `.pptx` to PDF                                                            | Render PPTX natively, or author the deck in Word/HTML                       |
| E-signatures (QES)       | SES signatures are built-in; Qualified Electronic Signatures (EU eIDAS) require a certified provider | Use built-in SES for most use cases                                         |

---

## Governor Limits

| Limit                     | Details                    | How Portwood Handles It                                           |
| ------------------------- | -------------------------- | ----------------------------------------------------------------- |
| **6 MB heap (sync)**      | Single document generation | DOCX uses client-side assembly; PDF uses zero-heap image pipeline |
| **12 MB heap (async)**    | Bulk batch generation      | Batch size 1 = fresh heap per record                              |
| **~3 MB PDF save**        | Saving PDF to a record     | Download has no size limit                                        |
| **4 MB Aura payload**     | Saving DOCX to a record    | Download works for any size                                       |
| **100 SOQL queries**      | Per transaction            | Multi-level queries use 1 SOQL per relationship depth             |
| **50,000+ child records** | Giant datasets             | Auto-detected, processed async with cursor pagination             |

---

## Architecture

```
Template (.docx/.xlsx/.pptx)
    ↓
Decompress → Merge XML tags → Recompress
    ↓                              ↓
  DOCX/XLSX/PPTX              PDF path:
  (client-side ZIP)     DocGenHtmlRenderer → Blob.toPdf()
```

| Class                         | Role                                                                 |
| ----------------------------- | -------------------------------------------------------------------- |
| `DocGenService`               | Core merge engine — tags, loops, images, aggregates, barcodes        |
| `DocGenHtmlRenderer`          | DOCX XML → HTML for PDF rendering                                    |
| `DocGenDataRetriever`         | Multi-level SOQL with query tree stitching                           |
| `BarcodeGenerator`            | Code 128 + QR code generation (pure Apex)                            |
| `DocGenController`            | LWC controller — template CRUD, generation endpoints                 |
| `DocGenBatch`                 | Batch Apex for bulk document generation                              |
| `DocGenGiantQueryAssembler`   | 2,000+ child-row path — chunked assembly, parent-tag resolution      |
| `DocGenChartBucketResolver`   | Chart aggregation — in-memory and SOQL `GROUP BY` fallback           |
| `DocGenSignatureController`   | Signing page — token validation, PIN verification, signature capture |
| `DocGenSignatureService`      | Typed-name stamping, PDF generation, verification certificate        |
| `DocGenSignatureEmailService` | Branded signature request and PIN emails with OWA support            |
| `docGenPdfMerger.js`          | Client-side PDF merge engine (pure JS)                               |
| `docGenZipWriter.js`          | Client-side DOCX/XLSX assembly (pure JS)                             |

---

## Releases

Portwood ships **every two weeks, on a Friday**. Next release: **2027-01-01**, then 01-15, 01-29.

Milestones on the issue board are release dates rather than version numbers, so you can see when a fix or a merged PR would actually ship. Bug reports are welcome at any time and don't wait for a release — they're triaged as they arrive.

| Version     | Headline                                                                                                                                            |
| ----------- | --------------------------------------------------------------------------------------------------------------------------------------------------- |
| **v3.68.0** | Large PDFs, Word-to-PDF and signature documents work again at a megabyte and more, and typed-name signatures complete                               |
| **v3.67.0** | Signature requests on the record page, cancellable bulk jobs, larger Excel and PowerPoint files with real dates, and custom fonts retired           |
| **v3.66.0** | Large-document signing, browser-merged bulk PDFs, PDF attachments on templates, and Excel formulas that follow loop rows                            |
| **v3.65.0** | iPhone Screen Flow signing and a declarative font loader for Korean signatures                                                                      |
| **v3.64.0** | Sign inside a Screen Flow, flatten fillable PDFs on generation, configuration migration between orgs, and signing in Korean and other languages     |
| **v3.63.0** | Hotfix: upgrading to 3.62.0 from an earlier version failed with "The post install script failed"                                                    |
| **v3.62.0** | Resend and revoke signatures, typed-signatures-only mode, reusable terms and snippets, a native PDF-merge Flow action, and version-activation fixes |
| **v3.61.0** | Hotfix: correct signer names in parallel-signing emails, signing-page UX, and large-HTML template saves                                             |
| **v3.60.0** | Customer-uploaded PDF signing, a fully branded signing experience, and custom font embedding                                                        |
| **v3.59.0** | Canvas sample data, conditional variant groups, chart-in-table support, and tamper-evident signature audit records                                  |
| **v3.58.0** | Delivery Mode and Send Email buttons, safer signing, and accent-safe PDF forms                                                                      |
| **v3.57.0** | Per-brand signature emails, duplex bulk PDF, and a sweep of large-template crashes                                                                  |
| **v3.56.0** | Set the label size on a chart; bold on Arial Unicode MS no longer silently does nothing                                                             |
| **v3.55.0** | Elements that travel together on the Canvas, named blocks, and charts on datasets that used to be too big                                           |
| **v3.54.0** | **Canvas designer (Beta)** — design a document in the browser, no Word or HTML needed                                                               |
| **v3.53.0** | Excel documents save as `.xlsx`, and a template set to PDF now produces a PDF from Flows too                                                        |
| **v3.52.0** | Runner on any Lightning page with built-in record search; **Show Save & Download** is now its own App Builder checkbox                              |
| **v3.51.0** | Smarter AI template authoring — the prompt now covers `{RowNumber}`, `{#GroupBy}`, `{#IF}`, charts, images, and signature types                     |
| **v3.50.0** | Renamed to Portwood — display names only; every API name is unchanged, nothing you built needs updating                                             |
| **v3.49.0** | Bulk sort order, `{RowNumber}`, and **Save & Download** in a single generation                                                                      |
| **v3.48.0** | Bulk generation gets conditionals, charts, multi-column sorting; Template Designer opens for non-admins                                             |
| **v3.47.0** | PowerPoint table loops, GUID preservation, split-run merge tags                                                                                     |
| **v3.46.0** | AI template authoring with Agentforce — validated against the PDF engine before it reaches your canvas                                              |
| **v3.45.0** | Visual Designer editing overhaul, running-header fixes, silent-degradation logging to the Error Log                                                 |
| **v3.34.0** | The HTML-first template wizard and the visual Template Designer (Beta)                                                                              |

<details>
<summary>Longer narrative of recent releases</summary>

**v3.68.0 — Large-document reliability and typed-name signing**: documents whose merged content reaches about a megabyte, such as a statement with a couple of thousand rows, generate again. In 3.67 they could stop with `Regex too complicated` when generating a PDF, converting a Word document to PDF, expanding a large shared snippet, or sending and completing a signature, including in bulk and **Merge in Browser** jobs. Typed-name signatures on template signature requests now complete and are marked **Signed**, and a `$` or `\` in a signed value prints exactly as typed. No setup changes are needed after upgrading. Requests left **In Progress** by the typed-name problem before this update stay as they are; their signed PDFs are already on their records.

**v3.67.0 — Signature request management, cancellable bulk jobs, and Excel accuracy**: Portwood Admins can see and manage a record's signature requests from the record page, and correct a mistyped signer email without revoking the request; every correction is recorded. Signer inputs work on documents with more than one signer, a **Title** placement lets a signer enter their job title, the consent text can be set per template, and signing tags inside shared snippets become signing fields. Bulk jobs can be cancelled, **Merge in Browser** works for Word and can also keep each record's own file, and large merged downloads resume where they stopped. Excel and PowerPoint documents whose related list is too large for one request are now built in the browser, and Excel cells get real dates, checkboxes and numbers. HTML and Canvas templates can produce an editable HTML file, page numbers work in headers, footers and the body, and Word-to-PDF keeps serif fonts and paragraph styles. **Custom fonts are retired**: new work uses the built-in PDF fonts, and templates that already use a custom font keep printing with it. Things you may notice after upgrading: a date or checkbox in a date-formatted Excel cell is now a real Excel date or TRUE/FALSE, a PDF template with no fillable fields is refused at upload, and the custom-font upload screens are gone. **Upgrade step:** Salesforce does not add new values to existing picklists during an upgrade, so add `HTML` to Output Format on Portwood Template and Portwood Template Version, `Title` to Placement Type on Portwood Signature Placement, and `Cancelled` to Status on Portwood Job (see the upgrade guide). HTML output and Title fields need them.

**v3.66.0 — Large-document signing, browser-merged bulk PDFs, and Excel formulas that follow loop rows**: large documents now open and sign on the signing page, and every send path refuses a document over 8 MB with a clear reason. Bulk Generation can merge a large run into one PDF in the browser and can run from a saved Salesforce report, and its filters accept child-record subqueries and record type conditions. A template can attach standard PDFs before or after the generated document, set defaults for signature requests, and be edited from its own record page. The **Generate Document** Flow action can save its output as a new version of an existing file. Time fields take formats and a `:tz=` time-zone suffix, currency fields can print their ISO code, totals over nested loops add up correctly, and Excel formulas, merges and print areas follow the rows a loop adds. Word templates keep a rich-text field's template styling and every floating text box, V3 queries can join children through a parent lookup, repeating table rows survive editing in the HTML Designer, and Button Builder lists every active record type. Things you may notice after upgrading: a bare Time tag such as `{Start_Time__c}` now prints a readable time in the user's locale instead of `14:30:00.000Z`; the automatic signed date is the signer's local day rather than the GMT day; an unknown `:tz=` zone stops generation with an error instead of printing GMT; and documents over 8 MB can no longer be sent for signature.

**v3.65.0** fixes a PDF that could stall on “Preparing the document” when signing in a Screen Flow on iPhone. The Visualforce signing page also loads its bundled Korean font library declaratively.

**v3.64.0 — Sign inside a Screen Flow, flatten fillable PDFs, and configuration migration**: a new **Portwood: Sign in Flow** screen component lets a signed-in user review and sign a signature request without leaving a Screen Flow, using the same signing service, audit record and Certificate of Completion as the emailed link. A fillable PDF template can now flatten its form on generation, so recipients cannot edit the Salesforce values; it is off by default, so existing templates are unchanged. A draft `sf portwood migrate` command copies templates, brands, fonts, snippets and settings between sandboxes and scratch orgs. Signing now works in Korean and other non-Latin languages and stays sharp on high-resolution screens, and large Excel workbooks generate reliably in the background. Number formats with optional decimal places such as `#,##0.##` now drop the places they do not need: a template that used `.##` expecting two fixed decimals should switch to `.00`.

**v3.63.0 — Hotfix: upgrading to 3.62.0 failed**: upgrading an existing install to 3.62.0 failed with "The post install script failed" and was rolled back; fresh installs were not affected. The script that creates the default email templates after an install can no longer fail an install or upgrade. If you are on 3.61 or earlier, upgrade straight to 3.63.0. On an org that upgraded (rather than installed fresh), an admin who wants to customize the new **Signature Request Revoked** email adds the value `Signature_Revoked` to **Email Template → Type** in Setup; the email still sends with its built-in text and every other email type is unaffected.

**v3.62.0 — Resend and revoke signatures, reusable terms and snippets, PDF merge Flow action, and version-activation fixes**: signature senders can **Resend** or **Revoke** a request straight from the Recent requests list on a record, and revoking emails the signers who had not signed. An org, or a single template, can require **typed signatures only** and hide the drawing pad. Command Hub → Assets now holds reusable **Terms & HTML Snippets** that any template can insert with a snippet tag, kept versioned in one place. A new **Portwood: Merge PDFs** Flow action combines uploaded PDFs into one File without a screen or an outside service. Templates can use Salesforce **Custom Labels** as merge tags (including the signed-in user's translated value), and custom font tags take a stable **API name** so a template moves between orgs without rewriting its tags. Activating an older template version now restores its whole configuration, Canvas and the legacy designer reload the active version, each legacy-designer version keeps its own body, and the legacy designer gained a **Back to Library** button. Canvas text boxes wrap long text and no longer leak typed text into a table.

**v3.61.0 — Hotfix: parallel-signing emails, signing-page UX, and large-HTML template saves**: a
Parallel signature request could email the "signer completed" notification under the wrong
signer's name when two or more people signed out of order — fixed by identifying the actual
signer from the event instead of list order. The signing page keeps the typed-name field and
drawing canvas usable together instead of one disabling the other, and hides the brand header on
the decline screen for consistency with the other confirmation screens. Large HTML template saves
no longer risk an Apex regex-limit failure. The Send Email wizard's record-email picker gained a
**None** option to clear a selection and type a recipient manually, and the Email Subject field is
now plain text.

**v3.60.0 — Customer-uploaded PDF signing, branded signing experience, and custom font embedding**: send any PDF your customer uploads out for signature — no Portwood template required — with the same guided drag-and-drop field placement, sequential multi-signer flow, and brand identity as a template-based request. Pick a Portwood Brand on a signing request and your company name, logo and color now carry through the whole signer journey consistently; the post-signing confirmation screens stay generic by design, matching the rest of the flow. Upload your own TrueType fonts in Command Hub → Assets and pin them to text in Canvas or HTML templates for native PDF output that matches your brand exactly. See the CHANGELOG for details.

**v3.59.0 — Canvas sample data, variant groups, chart tables, and signature audit immutability**: the Canvas Designer gets a run of maturity fixes — a **Show sample data** toggle renders the artboard with a Test Record's real values instead of raw merge tags, mutually exclusive boxes can share a **Variant group** so inactive alternatives no longer leave empty space in output, elements below a growing table now follow it automatically, and a table bound to `{#ChartBucket}` resolves correctly instead of printing raw tags — so a chart with its numbers in a table beside it, one of the most common chart layouts, is now authorable in Canvas, not just Word and HTML. Signature audit records are now tamper-evident: document hashes and IP addresses can't be altered after the record is created. `{~Label}` lets a tag inside a loop reach data on a sibling relationship of the parent record — useful for a per-item chart that needs company-wide context. Also fixed: special/accented currency characters (including `Ș`/`ș`) in fillable PDFs, negative currency sign placement, long hyperlinks wrapping instead of clipping, and DOCX→PDF header/footer spacing. See the CHANGELOG for details.

**v3.58.0 — Delivery Mode and Send Email buttons, safer signing, and accent-safe PDF forms**: a Portwood Button can now open the generated file in Salesforce's file preview, download it, or preview it and then offer a Download button (**Delivery Mode**), and a new **Portwood Preview Button** opens the preview with no dialog at all. New **Send Email** buttons generate a document from a record, let the user preview it, and email it as an attachment to addresses from the record or typed by hand, saving the file to the record; for delivery, choose a verified sender on a domain you control. Signing is safer: a signer can no longer finish while a required signature, initials or date field is still unsigned, and the signing pages now stop with a clear message instead of quietly reporting success when the fields cannot be found. Fillable PDF forms now keep accented Latin characters such as _Árvore_ and _Solicitação_ (characters outside Latin-1, like curly quotes or `€`, still come out as `?`). The Designer's **PDF Preview** now opens in Salesforce's file viewer, which works under Lightning Web Security. Document button output-format choices now match the template's type, including Excel. Bulk **Individual Files** are also linked to the bulk job. See the CHANGELOG for details.

</details>

See the [GitHub Releases](https://github.com/Portwood-Global-Solutions/Portwood/releases) page for every tagged release, or [CHANGELOG.md](CHANGELOG.md) for full version history.

---

## Community

Portwood is 100% free, open source, and community-driven. Built and published by [Portwood Global Solutions](https://portwood.dev).

| Channel                                                                       | What It's For                                      |
| ----------------------------------------------------------------------------- | -------------------------------------------------- |
| [Community Channel](https://portwood.dev/community)                           | Real-time help, feature requests, template sharing |
| [GitHub Issues](https://github.com/Portwood-Global-Solutions/Portwood/issues) | Bug reports and tracked feature requests           |
| [Changelog](https://portwood.dev/changelog)                                   | What's shipped, release by release                 |
| [Roadmap](https://portwood.dev/roadmap)                                       | What's coming next                                 |
| [Website](https://portwood.dev)                                               | Install links, feature overview                    |

Need dedicated support? Contact us at [hello@portwood.dev](mailto:hello@portwood.dev).

## Contributing

Portwood is built in the open and **actively looking for contributors**. Clone to green tests is three commands:

```bash
npm install          # prettier + the QA harness
npm run org:new      # creates and fully configures a scratch org
npm run qa           # runs every suite and writes a report
```

No Salesforce org yet? `npm run qa -- --offline` runs every suite that doesn't need one.

**Good places to start:**

- [`good first issue`](https://github.com/Portwood-Global-Solutions/Portwood/labels/good%20first%20issue) — well-specified, bounded, with a named fix approach
- [`help wanted`](https://github.com/Portwood-Global-Solutions/Portwood/labels/help%20wanted) — we'd particularly welcome someone picking these up
- [`template-help`](https://github.com/Portwood-Global-Solutions/Portwood/labels/template-help) — answer an authoring question; no Apex required

**Before you write code,** read [`.claude/skills/`](.claude/skills/README.md). It packages the things that make this codebase hard to change and aren't visible from the code — the PDF engine is CSS 2.1 and silently ignores `flex`/`grid`/`calc()`, merge tags resolve through several paths that don't share code, and a whole class of bug only appears in a real managed-package install. If you use Claude Code they load automatically; otherwise they read as plain Markdown.

Full setup, architecture map, and PR guidelines in [CONTRIBUTING.md](CONTRIBUTING.md). Priority rubric in [TRIAGE.md](TRIAGE.md).

## Security

### Code Analyzer Results

We run the [Salesforce Code Analyzer](https://developer.salesforce.com/docs/platform/salesforce-code-analyzer/guide/engine-sfge.html) with **Security + AppExchange** rule selectors on every release.

| Severity     | Count | Status |
| ------------ | ----- | ------ |
| **Critical** | 0     | Clean  |
| **High**     | 0     | Clean  |
| **Moderate** | 0     | Clean  |
| **Low**      | 0     | Clean  |

Three PMD rules are disabled in [`code-analyzer.yml`](code-analyzer.yml). Each emits only name-pattern false positives on this codebase, on metadata that cannot carry an inline suppression:

- `ProtectSensitiveData` (29) — flags field _names_ containing "Token", "Signature", "Signer", "Email", "Hash", "PIN". Every hit is a legitimate signature/audit/branding field, protected structurally by permission sets, ControlledByParent sharing, field history tracking, and SHA-256 hashing at rest for the genuinely secret ones (`Secure_Token__c`, `PIN_Hash__c`).
- `AvoidHardcodedCredentialsInFieldDecls` (39) — flags `TYPE_TOKENS` in `DocGenEmailTemplateController`, a map of merge-token _chip labels_ shown in the Email Templates editor. UI strings, not credentials.
- `AvoidLwcBubblesComposedTrue` (9) — `composed: true` is required in the recursive `docGenTreeNode` LWC so tree events reach the tree builder outside the shadow boundary. The events carry node ids and field selections only.

Each disable is documented in `code-analyzer.yml` with the conditions under which it must be re-enabled. One `eslint:@lwc/lwc/no-inner-html` finding is suppressed **inline at its single call site** (the admin-authored email preview behind `lwc:dom="manual"`) rather than engine-wide, so every other component still enforces the rule.

### How Access Is Enforced

| Layer                      | Mechanism                                                                                                                             |
| -------------------------- | ------------------------------------------------------------------------------------------------------------------------------------- |
| **Object CRUD**            | `DocGen_Admin` / `DocGen_User` permission sets — labeled **Portwood Admin** / **Portwood User** (platform-enforced)                   |
| **Field-level security**   | Same permission sets (platform-enforced)                                                                                              |
| **Record sharing**         | Admin-context classes use `with sharing`; signature classes use `without sharing` with access gated by cryptographic token validation |
| **Standard objects**       | `USER_MODE` + `Security.stripInaccessible()` (code-enforced)                                                                          |
| **Signature guest access** | `SYSTEM_MODE` with 64-char SHA-256 token + email PIN verification                                                                     |

No user can access Portwood data without an explicitly assigned permission set. Signature guest users can only access records matching their validated cryptographic token.

### E-Signature Security

| Control            | Implementation                                                                       |
| ------------------ | ------------------------------------------------------------------------------------ |
| Token generation   | `Crypto.generateAesKey(256)` + SHA-256 hash (64-char hex)                            |
| Token expiry       | 48 hours from creation                                                               |
| PIN verification   | 6-digit code, SHA-256 hashed (plaintext never stored), 10-min expiry, 3 attempts max |
| Consent            | Explicit checkbox with audit trail entry                                             |
| Document integrity | SHA-256 hash of final PDF stored on audit record                                     |
| Tamper evidence    | Field history tracking on all audit fields                                           |
| IP capture         | Server-side via `X-Forwarded-For` / `True-Client-IP` headers                         |

Found a vulnerability? See [SECURITY.md](SECURITY.md).

## Version History

The optional **Portwood Agentforce Extension** versions independently: **v1.1.0** `04tVx000000zxUbIAI` (latest, free, no installation key), v1.0.0 `04tVx000000s80bIAA`.

| Version | Channel                                 | Package ID           |
| ------- | --------------------------------------- | -------------------- |
| v3.68.0 | **Latest (Released)**                   | `04tVx000001HlefIAC` |
| v3.67.0 | Released                                | `04tVx000001HaOHIA0` |
| v3.66.0 | Released                                | `04tVx000001GPRhIAO` |
| v3.65.0 | Released                                | `04tVx000001FJD3IAO` |
| v3.64.0 | Released                                | `04tVx000001FBU1IAO` |
| v3.63.0 | Released                                | `04tVx000001CfejIAC` |
| v3.62.0 | Released — upgrade fails, use 3.63.0    | `04tVx000001CeFdIAK` |
| v3.61.0 | Released                                | `04tVx000001BaZ3IAK` |
| v3.60.0 | Released                                | `04tVx000001BOsrIAG` |
| v3.59.0 | Released                                | `04tVx0000019Ki5IAE` |
| v3.58.0 | Released                                | `04tVx0000017QurIAE` |
| v3.57.0 | Released                                | `04tVx0000015OKTIA2` |
| v3.56.0 | Released                                | `04tVx0000010fnNIAQ` |
| v3.55.0 | Released                                | `04tVx0000010fXFIAY` |
| v3.54.0 | Released                                | `04tVx0000010Y4LIAU` |
| v3.53.0 | Released                                | `04tVx0000010BvlIAE` |
| v3.52.0 | Released                                | `04tVx000000zz6bIAA` |
| v3.51.0 | Released                                | `04tVx000000zxWDIAY` |
| v3.50.0 | Released                                | `04tVx000000zxCrIAI` |
| v3.49.0 | Released                                | `04tVx000000zvz3IAA` |
| v3.48.0 | Released                                | `04tVx000000zgS9IAI` |
| v3.47.0 | Released                                | `04tVx000000zMTRIA2` |
| v3.46.0 | Released                                | `04tVx000000s7yzIAA` |
| v3.45.0 | Released                                | `04tVx000000s7pJIAQ` |
| v3.44.0 | Released                                | `04tVx000000rlATIAY` |
| v3.43.0 | Released                                | `04tVx000000rkeDIAQ` |
| v3.42.0 | Released                                | `04tVx000000rj5RIAQ` |
| v3.41.0 | Released                                | `04tVx000000rfD7IAI` |
| v3.40.0 | Released                                | `04tVx000000rWrNIAU` |
| v3.39.0 | Released                                | `04tVx000000rGkzIAE` |
| v3.38.0 | Released                                | `04tVx000000rEmPIAU` |
| v3.37.0 | Released                                | `04tVx000000rEknIAE` |
| v3.36.0 | Released                                | `04tVx000000rEPpIAM` |
| v3.35.0 | Released                                | `04tVx000000rEODIA2` |
| v3.34.0 | Released                                | `04tVx000000rEKzIAM` |
| v3.33.0 | Released                                | `04tVx000000qjDxIAI` |
| v3.32.0 | Released                                | `04tVx000000qZxlIAE` |
| v3.31.0 | Released                                | `04tVx000000qZuXIAU` |
| v3.30.0 | Released                                | `04tVx000000qERtIAM` |
| v3.29.0 | Previous                                | `04tVx000000pe3RIAQ` |
| v3.28.0 | Previous                                | `04tVx000000paUTIAY` |
| v3.27.0 | Previous                                | `04tVx000000oiyjIAA` |
| v3.26.0 | Previous                                | `04tVx000000ohhhIAA` |
| v3.25.0 | Previous                                | `04tVx000000oCvdIAE` |
| v3.24.0 | Previous                                | `04tVx000000oAnNIAU` |
| v3.23.0 | Previous                                | `04tVx000000o8wsIAA` |
| v3.22.0 | Previous                                | `04tVx000000o2eXIAQ` |
| v3.21.0 | Previous                                | `04tVx000000npXdIAI` |
| v3.20.0 | Previous                                | `04tVx000000nij3IAA` |
| v3.19.0 | Previous                                | `04tVx000000ncSLIAY` |
| v3.18.0 | Previous                                | `04tVx000000nbBJIAY` |
| v3.17.0 | Previous                                | `04tVx000000nZJBIA2` |
| v3.16.0 | Previous                                | `04tVx000000nZ4fIAE` |
| v3.15.0 | Previous                                | `04tVx000000nZ33IAE` |
| v3.14.0 | Previous                                | `04tVx000000nYgTIAU` |
| v3.13.0 | Previous                                | `04tVx000000nYdFIAU` |
| v3.12.0 | Previous                                | `04tVx000000nYTZIA2` |
| v3.11.0 | Previous                                | `04tVx000000nPGbIAM` |
| v3.10.0 | Previous                                | `04tVx000000nOh7IAE` |
| v3.09.0 | Previous                                | `04tVx000000nOdtIAE` |
| v3.08.0 | Previous                                | `04tVx000000nOFhIAM` |
| v3.07.0 | Previous                                | `04tVx000000nLOHIA2` |
| v3.06.0 | Previous                                | `04tVx000000nIv4IAE` |
| v3.05.0 | Previous                                | `04tVx000000nI5RIAU` |
| v3.04.0 | Previous                                | `04tVx000000nGZtIAM` |
| v3.03.0 | Previous                                | `04tVx000000nEHxIAM` |
| v3.02.0 | Previous                                | `04tVx000000muJFIAY` |
| v3.01.0 | Previous                                | `04tVx000000hWJBIA2` |
| v3.0.0  | Previous                                | `04tVx000000a8blIAA` |
| v2.9.0  | Previous                                | `04tVx000000a7fhIAA` |
| v2.8.0  | Previous                                | `04tVx000000a7e5IAA` |
| v2.7.0  | Previous                                | `04tVx000000a1IXIAY` |
| v2.6.0  | Previous                                | `04tVx000000a037IAA` |
| v2.5.0  | Previous                                | `04tVx000000ZyyzIAC` |
| v2.4.0  | Previous                                | `04tVx000000ZyanIAC` |
| v2.3.0  | Previous                                | `04tVx000000ZxDJIA0` |
| v2.2.0  | Previous                                | `04tVx000000ZxBhIAK` |
| v2.1.0  | Previous                                | `04tVx000000Zw5xIAC` |
| v2.0.0  | Previous                                | `04tVx000000ZqBpIAK` |
| v1.99.0 | Previous                                | `04tVx000000ZVFRIA4` |
| v1.98.0 | Previous                                | `04tVx000000Si9NIAS` |
| v1.97.0 | Previous                                | `04tVx000000SFovIAG` |
| v1.96.0 | Previous                                | `04tVx000000SFH3IAO` |
| v1.95.0 | Previous                                | `04tVx000000SFDpIAO` |
| v1.94.0 | Previous                                | `04tVx000000SExhIAG` |
| v1.93.0 | Previous                                | `04tVx000000SDOvIAO` |
| v1.92.0 | Previous                                | `04tVx000000S9I5IAK` |
| v1.91.0 | Previous                                | `04tVx000000RvbhIAC` |
| v1.90.0 | Previous                                | `04tVx000000R8cbIAC` |
| v1.89.0 | Previous                                | `04tVx000000Qu1lIAC` |
| v1.88.0 | Previous                                | `04tVx000000Qu09IAC` |
| v1.87.0 | Previous                                | `04tVx000000QtqTIAS` |
| v1.86.0 | Previous                                | `04tVx000000QtorIAC` |
| v1.85.0 | Previous                                | `04tVx000000QlePIAS` |
| v1.84.0 | Previous                                | `04tVx000000QL2PIAW` |
| v1.83.0 | Previous                                | `04tVx000000QKRJIA4` |
| v1.82.0 | Previous                                | `04tal000006rKBdAAM` |
| v1.81.0 | Previous                                | `04tal000006rKA1AAM` |
| v1.80.0 | Previous                                | `04tal000006rJkDAAU` |
| v1.79.0 | Previous                                | `04tal000006rD8XAAU` |
| v1.77.0 | Previous                                | `04tal000006rCxFAAU` |
| v1.76.0 | Previous                                | `04tal000006rCu1AAE` |
| v1.75.0 | Previous                                | `04tal000006rCZ3AAM` |
| v1.74.0 | Previous                                | `04tal000006rBTJAA2` |
| v1.73.0 | Previous                                | `04tal000006rAYrAAM` |
| v1.72.0 | Previous                                | `04tal000006r0xiAAA` |
| v1.71.0 | Previous                                | `04tal000006r0jBAAQ` |
| v1.70.0 | Previous                                | `04tal000006qyhNAAQ` |
| v1.69.0 | Previous                                | `04tal000006qyB7AAI` |
| v1.68.0 | Previous                                | `04tal000006qt1lAAA` |
| v1.67.0 | Previous                                | `04tal000006qqOrAAI` |
| v1.66.0 | Previous                                | `04tal000006qiUXAAY` |
| v1.65.0 | Previous                                | `04tal000006qiG1AAI` |
| v1.64.0 | Previous                                | `04tal000006qhYTAAY` |
| v1.63.0 | Previous                                | `04tal000006qZmEAAU` |
| v1.62.0 | Previous                                | `04tal000006q929AAA` |
| v1.61.0 | Previous                                | `04tal000006pzu1AAA` |
| v1.60.0 | Previous                                | `04tal000006lrGjAAI` |
| v1.59.0 | Previous                                | `04tal000006lrDVAAY` |
| v1.58.0 | Previous                                | `04tal000006lpoPAAQ` |
| v1.57.0 | Superseded (install validator rejected) | `04tal000006lplBAAQ` |
| v1.56.0 | Previous                                | `04tal000006i1rNAAQ` |
| v1.55.0 | Previous                                | `04tal000006i0thAAA` |
| v1.54.0 | Previous                                | `04tal000006i0qTAAQ` |
| v1.53.0 | Previous                                | `04tal000006hyYXAAY` |
| v1.52.0 | Previous                                | `04tal000006hyVJAAY` |
| v1.51.0 | Previous                                | `04tal000006hyThAAI` |
| v1.50.0 | Previous                                | `04tal000006hyNFAAY` |
| v1.49.0 | Previous                                | `04tal000006hlZhAAI` |
| v1.48.0 | Previous                                | `04tal000006hhhNAAQ` |
| v1.47.0 | Previous                                | `04tal000006hQwfAAE` |
| v1.46.0 | Previous                                | `04tal000006hQ73AAE` |
| v1.45.0 | Previous (tester rollout)               | `04tal000006hOZtAAM` |
| v1.43.0 | Previous                                | `04tal000006hLTxAAM` |
| v1.42.0 | Previous                                | `04tal000006UkpxAAC` |
| v1.41.0 | Previous                                | `04tal000006UiubAAC` |

See [CHANGELOG.md](CHANGELOG.md) for full release notes.

## License

Apache License, Version 2.0. See [LICENSE](LICENSE).

---

Built by [Portwood Global Solutions](https://portwood.dev)
