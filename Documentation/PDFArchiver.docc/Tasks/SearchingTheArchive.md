# Searching the archive

Filenames are searched for free; document text needs Premium.

## Overview

Search matches the parts of the filename: the description and the tags. Typing
`eon` finds `2024-03-11--stromabrechnung-eon__rechnung_strom.pdf`; so does
`strom`, because it is a tag.

With Premium, search also looks inside the documents (**Search inside PDFs**).
Without it the app says **Searching inside documents requires Premium.**

### The search index

To make search fast the app keeps a search index. It is built from the files and
can be rebuilt from them, so the files stay the only source of truth. In the
settings, the **Search Index** screen shows its state and offers **Rebuild Search
Index**. **Download All Documents for Search** also downloads documents that are
only in iCloud so that their text can be searched; it needs Premium.

### Why tags carry the weight

A description names one document. A tag names a group. Searching `versicherung`
should return the whole insurance shelf, which only works if the same word was
used every time — hence the app suggesting from your existing vocabulary rather
than inventing synonyms.

### Outside the app

Because the archive is a folder of ordinary files, Spotlight and Finder search
work on it too, as does `find` in a terminal. Nothing about search depends on the
app being installed.
