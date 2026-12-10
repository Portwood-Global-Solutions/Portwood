#### First, check which version you have

Ask your Salesforce administrator to open **Setup → Installed Packages** and find **Portwood**. The current release is **{{version}}**. If yours is older, [upgrade in a sandbox](#upgrade-portwood) and try the same record again. If you already upgraded, tell support which version you installed and whether the problem started before or after the upgrade.

#### Pick the symptom you see

| What happened?                                            | Start here                                                           |
| --------------------------------------------------------- | -------------------------------------------------------------------- |
| Unsure who needs a license, or a portal member can’t sign | [Check the license for the person and signing route](#user-licenses) |
| Portwood or the Generate tool is missing                  | [Access and record-page setup](#manage-access)                       |
| A template is missing from the list                       | [Organize and limit template choices](#organize-templates)           |
| Blank values, visible tags, odd tables, or a broken PDF   | [Fix a document](#fix-document)                                      |
| A signing link, PDF preview, or email does not work       | [Fix a signing problem](#fix-signing)                                |
| A large job failed or stopped moving                      | [Read job status](#job-history)                                      |
| Canvas, HTML, or Excel is missing from Type               | [Upgrade checklist and picklist repair](#upgrade-portwood)           |
| A font looks wrong                                        | [Use custom PDF fonts](#custom-fonts)                                |

#### Check these first

1. **The record:** Is it the one you intended, and does it have the missing values?
2. **The template:** Is the intended template and version active?
3. **The entry point:** Did the failure happen in a sample preview, the runner, bulk, a button, or Flow?
4. **The error:** Copy the displayed message before closing it.

An administrator can check **Portwood Error Logs** in the app navigation. For bulk work, also open the job. For Flow, inspect both the returned Error Message and any faulted interview.

#### Ask for useful help

Include:

- Installed Portwood version.
- Template name and API Name.
- The entry point and steps that failed.
- The record or job ID through your approved support channel.
- The exact error and approximate time.
- Expected result versus actual result, with a sanitized screenshot when useful.

Do not post signing tokens, live invitation links, passwords, or sensitive customer documents in a public issue. Use a fictional or sanitized example when sharing publicly.

Use [Portwood support](https://portwood.dev/support) for help with your org or [the community](https://portwood.dev/community) for general usage questions.

#### Report it on GitHub

To report a problem in public, open [a new GitHub issue](https://github.com/Portwood-Global-Solutions/Portwood/issues/new/choose) and pick a form:

| Form             | Use it when                                             | It asks                                                        |
| ---------------- | ------------------------------------------------------- | -------------------------------------------------------------- |
| Report a problem | Something went wrong while you were using Portwood      | **What happened?** Optionally, **What did you expect?**        |
| Suggest an idea  | You wish Portwood could do something new                | **What would you like to do?** Optionally, how you do it today |
| Ask for help     | You are stuck on a task, a template, or getting started | **Where are you stuck?** Optionally, what you have tried       |

Only the first question is required. Adding your Portwood version, the output format, and a small made-up example helps others reproduce the problem faster. Everything you post is public, so leave out names, customer documents, and Salesforce record links.
