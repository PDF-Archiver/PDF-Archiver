# Getting help

Contacting support, and what happens after a crash.

## Overview

Support is reached by mail at **support@kahnert.me**. The app can write that mail
for you, with a diagnostics report attached.

### Asking for support

Open the settings and choose **Contact & Help**. A dialog titled **Request
Support?** explains that the report does not include file names or document
contents, only the information needed to diagnose the problem. You choose:

- **With Report** attaches the diagnostics report.
- **Without Report** writes the mail without it.
- **Cancel** stops.

The mail opens in your mail app for you to read and edit before you send it. On
an iPhone or iPad without a configured mail account the app says **Mail is not
configured on this device**; write to support@kahnert.me from another app then.

TODO(Julian): on iOS, where does the Settings screen list Contact & Help? Name
the path when the layout is final.

### After a crash

If PDF Archiver quit unexpectedly last time, the app asks within a few seconds
of the next start: **Send Crash Report?** The message says: *PDF Archiver quit
unexpectedly last time. Send the crash report and a diagnostics report to
support? You see the mail before it is sent.*

- **Send** opens the support mail with the crash report and a diagnostics
  report attached. You see the mail before it is sent.
- **Not Now** discards the crash report.

A crash that is reported later in the session does not interrupt you; the app
only asks right after launch.

TODO(Julian): confirm whether the diagnostics report from the crash dialog
carries the same content promise as the dialog above (no file names or
contents).

### iCloud changes while the app starts

When the app first reads an iCloud Drive folder, iCloud may still be changing
files. The app waits for that first complete listing before it shows
documents, and later changes are applied in the order iCloud reported them. If
you saw a crash there in an earlier version, it is fixed.

TODO(Julian): confirm that this level of detail belongs in the manual; the
change (#377) has no visible interface.
