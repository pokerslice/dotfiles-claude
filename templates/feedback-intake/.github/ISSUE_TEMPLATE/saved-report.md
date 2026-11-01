---
name: File a saved harness feedback report
about: Paste a report the harness saved on your machine (a harness-feedback-*.md file) because it could not be sent.
title: ""
---
DELETE ALL OF THIS TEXT before you paste. Everything in this box becomes a
public issue.

If `gh` is installed and signed in on your machine, you do not need this form:
ask the `/harness-feedback` skill to file the saved file again, and it shows
you the report before anything is sent.

To file it by hand:

1. Open the saved file. Its path is the one the harness printed, and its first
   line is `<!-- harness-feedback-bundle/1 -->`.
2. Title: copy the text after `Title: ` on its second line into the title field
   above.
3. Body: replace all of this text with the file's lines from the line
   `<!-- harness-feedback/1 -->` (its fourth line) to the end, pasted VERBATIM.
   That line must be the very first line of the issue, and the
   `### Machine-readable report` block below it must be left as it is: the
   maintainer's import reads the report from it as `harness-feedback/1`. A body
   in any other shape is still imported, but as unparsed text.

The saved report is what you were shown before it was saved, with credentials
already redacted. Read it once more anyway: this issue is public.
