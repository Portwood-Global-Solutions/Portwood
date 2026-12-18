Edit a template on its own record page, with the same editor the Command Hub uses.

**Before you start:** You are a Salesforce administrator who can edit and activate Lightning record pages. Portwood ships the **Portwood Template Editor** component but no record page, so you add it once.

#### Add the editor to the Portwood Template page

1. Open any Portwood template record. From the **Portwood Templates** tab, click a template name.
2. Open Salesforce's **Setup** gear and choose **Edit Page**.
3. In Lightning App Builder's component list, search for **Portwood Template Editor**.
4. Drag it into a **wide** region of the page. The editor needs about 640 pixels. A common layout is a **Template Editor** tab first, with **Details** and **Related** after it.
5. Click **Save**, then **Activate**. Choose **Assign as Org Default** to give every user this page, or assign it to an app, profile or record type.
6. Return to the template record and refresh it.

**You are done when:** The template record shows the template's name and type at the top of the editor, with its settings tabs below.

#### Edit and save

The editor has the same tabs as **Edit** in the Command Hub: **Settings**, **Header / Footer**, **Watermark / Background**, **Query Configuration**, **Signer Inputs**, **Copy-Paste Tags**, **Fillable Fields** and **Document & History**. A tab appears only when it applies to the template's type. If the region is too narrow for every tab, the last ones move under **More**. To show them all, place the editor in a full-width region, for example with the **Header and One Region** page template.

1. Change a setting. A bar appears at the bottom of the page: **You have unsaved changes**.
2. Click **Save as new version**, or press **Ctrl+S**. Each save creates a new version, the same as in the Command Hub.
3. The record's details and its **Template Versions** related list refresh on their own.

Click **Discard** to return the template to its last saved version. If you leave the page with unsaved changes, Salesforce asks whether to save or discard them.

#### Work with the document

- **Upload a new version:** open **Document & History**, upload the file, then click **Save as new version**.
- **Activate an older version:** open **Document & History**, preview the version, then choose **Activate This Version**.
- **Open the designer:** for HTML and Canvas templates, click **Open designer** at the top. Click **Back to template settings** to return.
- **Test it:** choose a **Sample Record**, then click **Generate test document**. When you have unsaved changes the button reads **Save and generate**, because the document is built from the saved template.
- **Open in Command Hub:** opens this template's editor in the Command Hub.

#### What other people see

| Who                                              | What they see                                                                                                |
| ------------------------------------------------ | ------------------------------------------------------------------------------------------------------------ |
| Portwood Admin                                   | The full editor                                                                                              |
| Portwood User only                               | A read-only summary: settings, the data it reads, versions and tags to copy, plus **Generate test document** |
| Anyone on the Salesforce mobile app              | A read-only card. Editing templates needs a desktop browser.                                                 |
| Anyone, when the component is in a narrow column | The read-only card with **Edit in Command Hub**. Move the component to a wider region to edit.               |

#### If the editor does not appear

Check the page's activation assignments and the user's Portwood permission set. Editing a page for one app does not change the page users see in another app. The component appears in Lightning App Builder only on Portwood Template record pages.
