# Keeping your documents safe

What the app does to avoid losing a document, and what it leaves to you.

## Overview

PDF Archiver treats every document as something it must not lose. A few rules
hold on every route in and out of the archive. They protect against the app
making a mistake; they do not protect against a lost phone or a dead disk.

### Originals are deleted only after the copy is verified

When a document is imported, the app first makes a complete copy in the untagged
folder. It compares the copy with the original — the bytes and, for a PDF, the
page count — and only then deletes the original it was handed. An imported image
is converted to a PDF the same way: the PDF is written, opened again and counted,
and only then are the staged images removed.

The same check applies when you switch the storage location and documents are
copied between storages. If the check fails, the copy is removed and the original
stays. The alert reads **The copy of the document could not be verified**, with
the message **The original was kept. Please try again.**

An interrupted import therefore leaves the original in place and picks it up
again on the next start. The worst case is the same document arriving twice.

### A name is never overwritten

Two documents can end up with the same date, description and tags. Saving the
second one does not replace the first. The app puts a number after the
description, before the tags:

```
2024-03-11--stromabrechnung-eon__rechnung_strom.pdf
2024-03-11--stromabrechnung-eon-2__rechnung_strom.pdf
```

A third one becomes `-3`, and so on. Both documents are kept, and you can
rename one of them when you have time.

### Documents that are not available are locked

With iCloud Drive, a document can be listed without being on the device, or the
device can hold an older version than the cloud. Changing such a document would
risk losing the newer version, so the app refuses and tells you why:

- **The document is not fully downloaded.** The message reads: *The latest
  version is being downloaded from iCloud. Please try again in a moment.* The
  app starts the download; try again once it finishes.
- **The document has conflicting versions in iCloud.** The message reads: *The
  document was not changed so that no version is lost. Resolve the conflict in
  the Files app or Finder and try again.*

What is locked depends on what you try:

| Action | Not downloaded | Older version on the device | iCloud conflict |
|---|---|---|---|
| Tag a document (writes metadata) | locked | locked | locked |
| Copy between storages | locked | locked | locked |
| Rename or delete | locked | allowed | allowed |

Automatic OCR leaves such documents alone as well and tries again later. Only
changes that write to the file check for conflicts; renaming or deleting does
not.

### The app does not replace a backup

PDF Archiver is not a backup. A file can be deleted by mistake, by another
program or by a sync problem, and iCloud Drive synchronizes a deletion to every
device. The app says so in Settings (**PDF Archiver is not a backup solution.
Please make backups of the archived PDFs regularly.**) and on the last card of
the introduction (**Please note: PDF Archiver is not a backup. Back up your
archive regularly and don't discard paper originals too soon.**).

- Back up the archive folder regularly, for example with Time Machine or another
  backup tool. Because it is a folder of ordinary PDFs, any backup tool works.
- Keep a paper original until you have checked the scanned document in the
  archive, and longer when the law or a contract requires the paper.

## Topics

- <doc:ImportingADocument>
- <doc:HowADocumentMoves>
