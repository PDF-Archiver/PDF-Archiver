# Why the filename is the database

The one decision the rest of the app follows from.

## Overview

Most document managers keep a database and treat the files as payload. PDF
Archiver keeps the information in the files. The app keeps an index for speed,
but it is built from the filenames and rebuilt from them; the files stay the only
source of truth. Date, description and tags live in the name:

```
2024-03-11--stromabrechnung-eon__rechnung_strom.pdf
```

### What that buys

**The archive outlives the app.** A folder of named PDFs needs no reader. If this
app is gone in ten years, the archive is still an archive — in Finder, in
Spotlight, on any operating system, in any backup.

**Sync is left to the folder.** Two devices agree because iCloud Drive already
makes them agree about files. The index on each device is built from the files
there, so there is no merge logic for it.

**Every tool already works.** Search, backup, versioning, scripts. A `find` over
the archive is a query. `mv` is an edit.

**The files are the truth.** If the index and the files ever disagree, the index
is rebuilt from the files.

### What it costs

**The name is a form, and forms constrain.** Descriptions lose their accents and
punctuation; tags have to be single lowercase words. How long a filename may be
is a real limit, not a soft one.

**Renaming is editing.** Changing a tag means renaming the file. That is cheap,
but it does mean the archive's history is the filesystem's history, not the
app's.

**Search is filename search, plus document text with Premium.** See
<doc:SearchingTheArchive> for what each reaches.

**Filing takes a decision.** Something has to choose the words. That is the job
the suggestions exist to make lighter, which is why they are built from the
archive's own vocabulary rather than a general one
(<doc:HowSuggestionsAreMade>).
