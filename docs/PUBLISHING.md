# Publishing

A note, a note with its sub-notes, or a selection of text can be published as a
public web page on the sync relay. Anyone with the link can read it; search
engines may index it. It is the one thing Noo puts on the relay unencrypted, by
the user's explicit choice.

Needs a relay account (Preferences → Sync) and relay **1.2** or later.

## Where

- **Tree**: right-click (long-press on a phone) a note → *Publish…*
- **Editor**: context menu → *Publish selection…* with text selected, *Publish…* without
- **Tools** → *Publish…* (the selected note) and *My Publications…*
- **Phone**: overflow menu → *My Publications…*

## What gets published

The dialog asks for a page title and, for a note with sub-notes, whether to
include them. Unticking a sub-note leaves out its whole branch.

- One note: the title as `<h1>`, then its content.
- With sub-notes: the root's content, a table of contents, then one section
  per sub-note with a heading by depth (`h2`, `h3`, … capped at `h6`). Headings
  inside a note are shifted below the note's own heading.
- A selection: the selected Delta slice from the editor as it stands, unsaved
  edits included. A note is published as last saved.

Formatting carried over: headings, paragraphs (whitespace preserved, so
space-aligned tables survive), bullet/numbered/check lists with nesting,
quotes, code blocks, bold/italic/underline/strike/inline code, sub/superscript,
colours, font family (bundled monospace faces fall back to the reader's
monospace) and size, alignment, indent, links.

- **Links to other notes** become in-page anchors when the target is on the
  page; otherwise the link is dropped and the text kept. A note's worldId never
  appears on the page.
- **Other links**: http, https and mailto only. Bare host names get `https://`.
- **Images**: attachments and `data:` images are uploaded with the page and
  served beside it as `a/<sha256>`; web images stay remote. Only PNG, JPEG,
  GIF, WebP, AVIF and BMP (detected by signature) are carried — never SVG. An
  attachment not downloaded to this device yet is left out, and the dialog
  says how many were.
- Legacy HTML note content is parsed into Delta first; no stored markup reaches
  the page.

## Identity and republishing

A note is published under its **worldId** (the relay's `source`). Publishing
the same note again — with or without sub-notes, from any device on the
account — replaces the page and keeps the link. A selection is published under
`sel-<uuid v4>`, a new page each time.

## Wire

`PUT /api/v2/publications/{source}` (multipart: `manifest` `{"title"}`, `html`,
one `asset` part per image with its SHA-256 as filename), `GET
/api/v2/publications`, `DELETE /api/v2/publications/{source}`. The page is
`GET /pub/{slug}/`. The relay counts publications against the account's storage
quota and caps how many an account holds. See the relay's README.
