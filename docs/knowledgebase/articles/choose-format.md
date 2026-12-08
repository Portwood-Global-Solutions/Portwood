Choose based on what you want to make and where you prefer to design it.

| I want to…                                           | Choose                                     | Finished file |
| ---------------------------------------------------- | ------------------------------------------ | ------------- |
| Place text and pictures visually on a page           | **Canvas** — Beta                          | PDF           |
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

For an **HTML-source template**, the Runner's **Download** destination also offers **HTML** alongside PDF. Salesforce ContentVersion images, including generated charts, are embedded in the downloaded file. Other linked images and fonts may still require Salesforce or network access. **Save to Record** and **Save & Download** continue to use the template's saved output format. HTML download currently requires a dataset that fits normal generation; choose PDF for very large related-record sets.

#### What Beta, Alpha, and testing mean

These features are still developing. Test the actual output with your real layout and data before relying on it for everyday work. Complex spreadsheet formulas, unusual slides, and unusual PDF forms need particular care.

PowerPoint and Excel templates produce native Office files; they do not convert to PDF. Use a Word, HTML, or Canvas template when you need a PDF.
