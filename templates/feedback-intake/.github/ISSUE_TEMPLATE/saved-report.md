---
name: File a saved harness feedback report
about: Paste a report the harness saved on your machine (a harness-feedback-*.md file) because it could not be sent.
title: ""
---
DELETE ALL OF THIS TEXT before you paste. Everything in this box becomes a
public issue that anyone can read, under your GitHub account. You can close or
edit it later but not delete it, and its edit history stays public.

Prefer the skill: if `gh` is installed and signed in on your machine, you do
not need this form. Ask the `/harness-feedback` skill to file the saved file
again: it shows you the report, its origin and this public destination before
anything is sent, and asks you first. Filing by hand skips that.

<!-- DEFERRED: AB#877 (two sentences here are not pinned by a test) -->
Check the origin first. The body's `- **Origin:**` line says whether the report
names the repository it came from. You may have chosen that when the report was
only being saved on your machine; filed here, it is public. Do not edit it out
by hand: the `### Machine-readable report` block carries the same origin, and
the skill keeps it when it files a saved file. If you do not want it public,
have `/harness-feedback` write the report again from your words, without an
origin, instead of using this form.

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
already redacted, and nothing else redacted. Read it once more anyway: this
issue is public.
