# Keeping your documents safe

What the app does to avoid losing a document, and what it leaves to you.

## Overview

A few rules apply when a document is imported, filed or changed. They protect
against the app making a mistake; they do not protect against a lost phone, a
dead disk or a deletion that iCloud synchronizes.

### Originals are deleted only after the copy is verified

When a document is imported, the app first makes a complete copy in the untagged
folder. It compares the copy with the original — the bytes and, for a PDF, the
page count — and only then deletes the original it was handed. An imported image
is converted to a PDF the same way: the PDF is written, opened again and counted,
and only then are the staged images removed.

The same check applies when you file a document from the Observed Folder on the
Mac into an archive on another storage. If the check fails, the copy is removed
and the original stays. The alert reads **The copy of the document could not be verified**, with
the message **The original was kept. Please try again.**

### Switching the storage location

When you switch the storage location in the settings, the app copies and
verifies every document first, then switches, and only then removes the
originals. If a document cannot be copied or verified before the switch, the
copies are removed again and the old location stays active.

The app refuses to start while documents are not fully downloaded or have iCloud
conflicts. The alert is titled **The storage location was not changed** and
lists what is in the way, for example **Documents not fully downloaded: 3** or
**Documents with conflicting versions: 1**. It starts the downloads and says:
*Downloads were started. Try again when all documents are downloaded.* With
conflicts it says: *Downloads were started. Resolve the conflicts in the Files
app or Finder, wait until all documents are downloaded and try again.*

It also refuses when the new location is the same folder as the old one or lies
inside it (**The new location is the same folder as the current one, or lies
inside it.** *Choose a different folder.*), and when the current custom folder
cannot be reached (**The current archive folder cannot be reached. Is its drive
connected?**).

If the copy fails, the alert says **These documents could not be moved**, with
the names, and *The old storage location stays active and every document is
still there. Please try again.* The same message appears if documents were
added to the old archive while copying (**Documents added while copying**) or if
the switch was interrupted (**The switch was interrupted, for example because
the app ran out of background time.**).

If documents are still at the old location after the switch, the alert **The
storage location was changed** says **Documents remaining at the old location**
with their number, and *Check these documents and move them into the archive
before you delete anything at the old location.* Check them before you delete
anything there.

While a switch runs, tagging, deleting and imports wait for it to finish. Trying
to start a second switch gives **The storage location is being changed**
(*A storage switch is already running. Please try again in a moment.*). If you
saved a document while a switch moved it, the alert **The document could not be
found** asks you to open it again and save.

### A filed document is not replaced by another with the same name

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
| File from the Observed Folder into another storage | locked | locked | locked |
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
