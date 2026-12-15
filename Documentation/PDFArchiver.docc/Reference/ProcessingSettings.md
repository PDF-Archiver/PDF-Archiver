# Processing settings

The four settings that change what happens to a document before you see it.

## Overview

| Setting | Default | Effect |
|---|---|---|
| Automatic OCR for Image PDFs | off | Adds a text layer to untagged PDFs that have none |
| Use Apple Intelligence | on, where available | Suggests a description and tags |
| Use Cache | on | Computes suggestions ahead of time instead of on open |
| PDF Quality | 100% - Lossless | Compression for scanned pages and pages converted from images |

Automatic OCR for Image PDFs is under **Advanced** in the settings. Use Apple
Intelligence and Use Cache are on the **Apple Intelligence** screen, PDF Quality
on the main settings list on iPhone and iPad and in the **General** pane on the Mac.

### Automatic OCR

A PDF from a desktop scanner often has no text layer. With this on, the app runs
Vision over such documents in the untagged folder and writes an invisible text
layer into the file, in place — the filename does not change.

This is also what makes Apple Intelligence useful for scans: the suggestion is
built from the text layer, so a document without one has nothing to suggest from.

OCR is attempted once per document. A document it could not read is remembered
as attempted rather than retried endlessly — but if the document later gains a
text layer by other means, that counts and the document is treated as readable
again.

### PDF quality

Applies where pages are rendered: scanned pages, images converted to PDF, and
pages of an image PDF that are rendered again to carry an OCR text layer. A PDF
that arrives as a PDF is copied unchanged on import; this setting applies when
pages are rendered.

### Background processing

On iOS the OCR and suggestion passes also run as a background task while the
device is on external power. OCR runs first, so suggestions are computed from
text layers that already exist.
