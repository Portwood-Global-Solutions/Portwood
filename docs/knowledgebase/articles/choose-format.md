Choose based on what you want to make and where you prefer to design it.

| I want to…                                           | Choose                                     | Finished file |
| ---------------------------------------------------- | ------------------------------------------ | ------------- |
| Place text and pictures visually on a page           | **Canvas** — Beta                          | PDF or HTML   |
| Keep editing my design in Microsoft Word             | **Word** (`.docx`)                         | PDF or Word   |
| Use Google Docs, exported HTML, or the HTML designer | **HTML** (`.html`, `.htm`, or an HTML ZIP) | PDF or HTML   |
| Fill an existing PDF form's fields                   | **PDF** — in testing                       | PDF           |
| Fill a spreadsheet                                   | **Excel** (`.xlsx` or `.xlsm`) — Alpha     | Excel         |
| Fill a slide deck                                    | **PowerPoint** (`.pptx`) — Alpha           | PowerPoint    |
| Get signatures on a PDF I already have               | **Upload PDF** in Signature Sender         | Signed PDF    |

#### Canvas or HTML?

Use **Canvas** for a certificate, form, or other page where positions matter. Move blocks on the page and size them with your mouse.

Use **HTML** or **Word** for letters, contracts, and documents where paragraphs should flow naturally. Both can also contain growing tables.

#### PDF or Word output?

Choose **PDF** when people should receive a finished document. Choose **Word** when they need to continue editing it.

A Word template can have a default output format. If **Lock Output Format** is off, supported generation tools can override that choice. Lock it when users should receive only the selected format.

#### PDF or HTML output?

An HTML or Canvas template can also be set to **HTML** output. **Generate** in Portwood Runner then downloads the merged `.html` file, with every merge tag already filled in, instead of a PDF. Open it, correct a name or a sentence, and turn it into a PDF yourself.

- It is a download from the record page only. It is not saved to the record.
- Flows, Generate buttons, and bulk runs refuse a template set to HTML output and say why. Set the output to **PDF** for those, or pass **PDF** as the output format in a Flow.
- Pictures, chart images, and custom fonts stored as Salesforce Files are embedded in the file, so it shows them anywhere, even offline. If one can't be embedded, Portwood says so, and that one still links to your Salesforce org, so it loads only while you are logged in to Salesforce in the same browser.
- Headers, footers, and page numbers are written for the PDF engine. They appear when the file is turned into a PDF, not in a browser.
- A browser can lay the page out a little differently from the PDF, because the PDF engine supports older CSS only.
- A record with thousands of rows in one table can only be generated as a PDF.

#### What Beta, Alpha, and testing mean

These features are still developing. Test the actual output with your real layout and data before relying on it for everyday work. Complex spreadsheet formulas, unusual slides, and unusual PDF forms need particular care.

PowerPoint and Excel templates produce native Office files; they do not convert to PDF. Use a Word, HTML, or Canvas template when you need a PDF.
