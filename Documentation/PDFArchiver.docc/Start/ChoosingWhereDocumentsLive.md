# Choosing where documents live

The archive is a folder you can open in Finder or the Files app.

## Overview

PDF Archiver never copies your documents into a private store. It reads and
writes a folder you can open in Finder, and the choice of folder is the only
storage decision the app asks you to make.

Open the settings and choose **Storage**. The list shows the options below, and
a note under it describes the one that is active.

### iCloud Drive

The default, and the reason the iPhone and the Mac show the same archive without
the app doing any syncing of its own. Documents live in the app's iCloud Drive
folder, visible in the Files app and Finder. The note reads: *Synchronized - Your
documents are stored in iCloud Drive. They are available to you on all devices
with the same iCloud account, e.g. iPhone, iPad and Mac.*

A document that has not been downloaded yet shows as a placeholder. Opening it
asks iCloud to download it; until then it cannot be tagged — see
<doc:KeepingDocumentsSafe>.

### Folder

Choose **Folder** and pick any folder: an external disk, a NAS mount, a folder
another sync tool already handles. This option is on the Mac and on iPhone and
iPad. The app watches it for changes, so documents added by other means show up
without an import step. After you pick one, a **Folder** row shows its name.
Cancelling the picker keeps your previous choice. Choosing **Folder** while it is
active opens the picker again.

The note reads: *Your documents are stored in a folder you choose, e.g. in
iCloud Drive, on an external drive or in a shared folder. Synchronization is
handled by the folder's provider.*

### Local (iPhone and iPad)

On iOS the archive can also stay inside the app. Nothing leaves the device and
nothing syncs. This is the right choice if you want the archive to stay on one
phone, and the wrong one if you ever want it on a second device. The note reads:
*Not synchronized - your documents are only stored locally in this app. They can
be transferred via the Finder on a Mac, for example.* The Mac has no such option.

### Switching later

When you pick another option, the app moves the archive for you: the folders for
each year and the untagged folder go to the new location, and a **Migrating
documents...** overlay shows while it works. If a year folder already exists
there, the documents are merged into it.

If some folders cannot be moved, the app still switches to the new location and
shows an error; the documents it could not move stay at the old location. Move
them yourself in Finder or Files — they are ordinary PDFs with ordinary names.
Before switching, back up the archive and make sure every document is
downloaded. Choosing an option that is already active does nothing, except
**Folder**, which opens the picker.

### Observed Folder (Mac)

On the Mac the general settings also have an **Observed Folder** ("PDF Archiver
imports new documents from this folder."). It is an extra untagged folder: the app
watches it alongside the storage location, and its documents show up in the
Inbox. It does not replace the storage choice, and switching storage does not
move it.
