# PDF Archiver

@Metadata {
    @TechnologyRoot
}

A document archive whose database is the set of filenames.

## Overview

PDF Archiver files scanned documents under one convention:

```
2024-03-11--stromabrechnung-eon__rechnung_strom.pdf
```

Date, description and tags are the filename. There is no sidecar and no
proprietary store; the app keeps a search index, but it is built from the
filenames and can be rebuilt from them. The archive keeps working in
Finder, in the Files app, in Spotlight, and in whatever tool exists in ten years,
because a folder of PDFs is not a format anyone has to support.

Everything the app does follows from that. Filing a document means naming it.
Searching matches filenames, and with Premium the document text. Syncing means whatever iCloud Drive or your
own folder already does. And the suggestions the app offers when you file
something are built from the names you have already chosen, so the archive
teaches the app its own vocabulary rather than the other way round.

## Topics

### Start here

- <doc:FilingYourFirstDocument>
- <doc:ChoosingWhereDocumentsLive>

### How to

- <doc:ImportingADocument>
- <doc:TaggingADocument>
- <doc:SearchingTheArchive>
- <doc:TurningOnAppleIntelligence>
- <doc:GettingHelp>

### Reference

- <doc:FilenameConvention>
- <doc:ProcessingSettings>

### Understanding PDF Archiver

- <doc:WhyTheFilenameIsTheDatabase>
- <doc:HowADocumentMoves>
- <doc:HowSuggestionsAreMade>
- <doc:KeepingDocumentsSafe>
