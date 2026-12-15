# Importing a document

Four ways in, one destination.

## Overview

Everything lands in the untagged folder, whatever route it took:

| Route | What happens |
|---|---|
| Camera scan | Pages are photographed, run through Vision OCR and written as a searchable PDF |
| Drag & drop, file importer | A PDF is validated and a copy is imported (the file you drag in is not deleted, only the staged copy); an image is turned into a PDF first |
| Share extension | The file is written to a staging folder and picked up when the app next runs |
| Straight into the folder | A desktop scanner or the Files app writes the PDF; the folder watcher notices |

Imports run one after another; a file you drop during a long scan waits until the
scan is done.

### What happens if the app stops during an import

An incoming document is written to disk before anything else happens to it, and
removed only once the finished PDF exists and has been checked against the
original. See <doc:KeepingDocumentsSafe>. If the app is interrupted halfway, the
document is picked up again the next time you open the app. A document can then
arrive twice.

An interrupted multi-page scan comes back as one document rather than a pile of
loose pages.

### PDFs are not re-encoded

On import, a PDF that arrives as a PDF is copied unchanged. Its bytes stay as they were.
Re-encoding only happens where an image has to become a PDF, or where a page
without a text layer is rendered again to carry one — see
<doc:HowADocumentMoves>.
