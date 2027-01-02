# Noo - Tiny Outliner with Time Tracking

## Project Overview

**Noo** is a lightweight, hierarchical outliner application with integrated time tracking capabilities. Built with Flutter, it provides a secure, encrypted workspace for organizing tasks, notes, and tracking time spent on activities.

### Key Features

- **Hierarchical Task Management**: Tree-based task organization with unlimited nesting
- **Time Tracking**: Built-in time recording for tasks with start/stop functionality. **Optional** — Preferences → Behavior → Time tracking → *Enable time tracking* (`AppSettings.timeTrackingEnabled`). Off hides every control (status-bar chip and start/stop, the editor's time section, the phone's Time tab and app-bar button, the tree menu's tracking entries, Timeline and Time Report in every menu and their shortcuts); the records stay in the database and keep syncing. Turning it off closes a running session; turning it on resumes an interrupted one. Off for a fresh install; an install that predates the preference (a `lastDatabasePath` is stored) reads it as on, and the derived value is written back at first load so a fresh install does not flip to on once it opens a database. **A running clock stays in view after the user selects another task** (`presentation/providers/tracking_indicator_provider.dart` — one once-a-second ticker, `trackingElapsedProvider`, shared by all of these): the status bar adds a chip for the tracked task (title, session time, stop; a click selects it via `showTrackedTask`) whenever it is not the selected one, since the bar's own sections follow the selection; the tree swaps the tracked row's icon for a red timer and badges a *collapsed* row hiding it (`trackedTaskAncestorIdsProvider`); and the window title starts `● 42m Report — …` (`windowTitleProvider`, minutes only, first because taskbars cut titles at the end). **Mini tracker** (Preferences → Behavior → Time tracking → *Show mini window while tracking*, `AppSettings.miniTrackerOnMinimize`, off by default; desktops only, `widgets/time_tracking/mini_tracker.dart`): with it on and a clock running, minimizing the window shrinks it to a 320×44 always-on-top pill with the clock, stop (or start on the selected task), and a restore button, instead of sending it to the taskbar/Dock; drag anywhere on it to move, double-click / Escape / the button to restore. There is no menu item, shortcut or button that opens it. The minimize is taken over **before** the window moves, never undone after it — a window that flies into the Dock or taskbar and straight back out looks broken: the custom title bar's button goes straight to the pill (`MiniTracker.minimize`), and the macOS and Windows runners hold back a system minimize (`MainFlutterWindow.miniaturize` — yellow button, Cmd+M, Window → Minimize; `WM_SYSCOMMAND`/`SC_MINIMIZE` in `flutter_window.cpp` — taskbar, Win+Down, system menu) while Dart has told them to over `io.lab517.noo/minimize` (`platform/minimize_intercept.dart`, kept in step with the preference, the clock and the open database), and report it as `minimizeRequested`; a minimize the app means for real goes past the hold through the channel's own `minimize`. Linux has no such hook, so only a minimize from a *system* title bar there still takes the round trip (`MiniTrackerHost.onWindowMinimize` restores the window, then shrinks it). The pill is a fixed size: not resizable and not maximizable while it is up. It is the main window, not a second one — a second native window would be a second engine and isolate sharing no providers and no database. `MiniTrackerHost` (in `MaterialApp.builder`) keeps the app mounted underneath, offstage, focus-excluded, with its tickers paused and laid out at its *pre-mini* size, so a 44px window does not flip it to the phone layout and tear the editor down. `WindowStateStore.suspended` keeps the pill's geometry out of the saved window geometry; leaving writes the recorded geometry back (`saveGeometry`) instead of reading a window that may not have reported its restored size yet. Closing the window from the pill restores it first, so the exit prompts are visible; a closed/swapped database or tracking turned off leaves the mini tracker too. The pill's position is remembered (`mini_tracker_x/y`) while it still lands on a display. Under Wayland the compositor ignores always-on-top and placement, so there it is a small draggable window only
- **Rich Text Editing**: Full-featured text editor using Quill for task content — bold/italic/lists/headers plus font family, font size, text and highlight colour, and clear-formatting — including inline images (insert, paste, resize, replace). How much of the clipboard's own formatting survives a paste is a preference (keep it / drop colours and fonts / plain text only), and Ctrl+Shift+V always pastes plain text. The right-click menu adds **Copy URL** and **Open URL** when the caret (or the whole selection) is in a URL — a link's target, or a URL written out in the text, `www.` hosts included; not a link to another note (`urlAtSelection`, `task_editor/editor_url.dart`) — **Turn word wrap off/on** (always) and two commands to Cut/Copy/Paste, both on the selection: **Remove formatting** (the toolbar's clear-format, without opening the toolbar) and **Format as table (:)**, which lines up the separated columns of the selected lines — every separator starts a column, all the selected lines share their column widths, and lines that are not rows (blank ones, ones with no separator, a heading like `Addresses:` that ends in one, and any line holding an image) are left untouched. The separator is a preference (Preferences → Behavior → Editor → Table columns, `AppSettings.tableSeparator`, `TableSeparator` in `core/constants/table_separator.dart`: colon by default, or `=`, `|`, `;`, `,`, Tab), named in the menu entry's label. A separator **inside a URL** (`scheme://…`, `mailto:`/`tel:`/`urn:`, up to the next whitespace; one ending the URL still counts) or **inside quotes** (`"…"`, or `'…'` opened at a word's start and closed at one's end, so an apostrophe opens nothing; an unclosed quote is literal) is not a column break (`splitTableCells`). `:` `;` `,` hug their cell (`Name:   x`), `=` and `|` get a column of their own (`Name   = x`), and Tab is replaced by the padding, so a tab table cannot be re-fitted. With `|`, a line that starts and ends with a bar is a **Markdown table row**: the borders are kept, the last cell is padded so the closing bars line up, and the delimiter row (`|---|:-:|`) is redrawn in dashes to the column widths with its alignment colons; a backslash-escaped separator (`\|`) is part of its cell, whichever separator is chosen. Re-running it re-fits the columns rather than adding to them, and one undo takes the whole table back. **How the columns are lined up** is Preferences → Behavior → Editor → *Tables in a fixed-width font* (`AppSettings.tableFixedWidth`, off by default). Off (`fitSelectionAsTable`): the text keeps its font and exactly one space between columns (`Name: Dmytro`), and that space carries `noo-gap` (`kTableGapKey`) — an attribute quill does not know, so it keeps it through save and sync, does not copy it onto text typed beside it (not one of its `inlineKeys`), and hands it to `customStyleBuilder`, where `tableGapStyle` turns it into letter spacing. The value is in ems of the editor font size (`_tableGapUnit`, text scaler included, since letter spacing is not scaled with the text), so a size change keeps the table; a change of *family* needs the command run again, which is why runs with no font of their own are stamped with the editor's (not when that is System default, which names nothing). The widths are **measured in the editor's own layout, not computed**: the rows are written plain, and after the next frame the caret x at each column start is read off every row (`TableGapMetrics`) — bold cells and list indents included; a row that wraps is left out — then measured **a second time** with the gaps in place, because a space with an attribute of its own is a span of its own and text is shaped per span (the first pass was a quarter pixel off). Search, the Obsidian export, publishing and MCP see the plain one-space text. On (`formatSelectionAsTable`): the original behaviour — the columns are padded with spaces and the rows set in Monospace, so they also line up as plain text; everything below about padding (Tab, Markdown delimiter rows drawn to width) describes that mode, and in the fitted one a tab becomes the one gap space and a delimiter cell its three dashes. `presentation/widgets/task_editor/editor_commands.dart`
- **Links between notes**: typing `[[` in a note offers the other tasks in a list at the caret; the one picked becomes a link (`noo-task://<worldId>`, quill's ordinary link attribute on the task's title) that opens that task — Ctrl+click on a desktop, long-press → Open on a phone. See *Links between notes* under the Task Editor Panel
- **Voice Memos**: Record a memo from the editor toolbar; it is captured as a PCM stream, encoded to Ogg Opus in memory (never touching disk) and stored as an ordinary attachment, so it syncs and plays back through the paths that already exist. One recording at a time, capped at 30 minutes. The note a transcript is inserted into is resolved **when the text is ready**, not when Stop was pressed: `stop()` waits for the transcription, the editor is reused across tasks, and a controller and task id captured up front would describe whatever note the user had moved on to by then (`voice_memo_ops.dart` reads `selectedTaskIdProvider` / `editorControllerProvider` from the container after the await; the memo's own task not being open is reported, not written around)
- **On-Device Transcription**: Optional speech-to-text for voice memos, entirely local. One class does it, `TinyAsrService` (`data/services/audio/tiny_asr_service.dart`, `transcriptionServiceProvider`), over our `tinyasr_native` package. Whisper, the engine up to 1.3.2, is gone: a stored choice of one of its models reads as TinyASR (`VoiceMemoModel.fromName`), and its model files are deleted at start-up (`old_whisper_models.dart`; not on macOS, where they went into the shared `~/Library`). Known weakness: TinyASR can skip words in fast, dense speech. It is what a fresh install has selected, but models are the one thing ever downloaded and only when the user presses Download in Preferences; a stored Off stays Off. The transcript of a stored memo is inserted into the note as a plain paragraph — searchable and exportable like any other content. "Transcribe" in the attachment menu does the same for a memo recorded earlier or on another device, replaying the stored packets with no microphone and no temp file
  - **TinyASR has a model per group of languages** (~32–39 MB each: en/ru/uk share one, es/it/pt, fr/de…), so presence, download size, Download and Remove all take the language, and choosing another language in Preferences can show Download again. It never guesses a language: "Detect automatically" (`auto`) runs a second small model first, which chooses **among the languages whose models are downloaded**; downloading for `auto` fetches the interface language's model and English's, and downloading another language adds it. The shared files (voice detector, language detector) go with the last model. The store in `tinyasr_native` checks each download's SHA-256 and names files by it
  - The language starts on the interface's when it is offered (`defaultTranscriptionLanguageFor`). Progress is real, not estimated, and a run can be **cancelled** — from the recording bar, the self-test, or the Transcribe snack bar — landing at the end of the piece being worked on, at most 20 seconds of audio. Cancelling never touches the memo, which was stored before transcription began. **One transcription at a time**: one model is kept in memory, so runs queue on one chain, and a queued run is polled for cancellation before it starts. Cancelling the bar's transcription also moves `VoiceMemoNotifier`'s run number on, so the next memo can be recorded while the old run winds down without that run's `stop()` writing "idle" over the live recording (and without its poll mistaking the new memo's *transcribing* for its own). Any change of the database instance — a swap as much as a close — discards a recording in progress (the task id belongs to the database it was started in) and stops a transcription, leaving the stored memo where it is; a close also releases the model in memory
  - On Windows, models are downloaded with a client that also trusts Amazon's root certificate (`model_download_client.dart`): Windows installs roots on demand, Dart does not ask it to, and HuggingFace then fails with CERTIFICATE_VERIFY_FAILED on a fresh machine
- **Audio Devices and Self-Test**: Preferences → Voice memos chooses the microphone memos record from and the speaker they play back through, stored **by name** and resolved against a fresh enumeration each time — `voice_audio` device indices are not stable, and a device that has gone falls back to the platform default rather than to whatever now sits at the old index. The speaker applies to voice memos only; other audio attachments go through `audioplayers`, which takes no device. Beside them a **Test** button runs the whole chain — record, play back, transcribe — and names the stage that failed, which is the only way to tell a muted microphone from a missing model from a silent speaker. Nothing it records is saved. A model **download runs once**: `TinyAsrService.download` joins a second call for the language already in flight (same Future, progress picked up mid-way) instead of opening the shared `.part` file for a second writer, refuses a *different* one with a `StateError`, and reports a cancel as `DownloadCancelled` even when the closed socket throws first. Its progress lives in `modelDownloadProvider` (`presentation/providers/model_download_provider.dart`), not in the tab's widget state — the Voice memos tab is a `TabBarView` page and is disposed on every tab switch, which used to bring it back showing "Not downloaded" with Download on offer while the download ran on
- **Attachment Blob Store**: Attachments sync by content, not by copy. A packet names an attachment by the SHA-256 of its bytes (`blob:<hex>`); the bytes travel once, separately, encrypted the same way, and every node stores each distinct attachment once — the `file` table read by hash *is* the node's blob store. The log therefore grows with edits, not with what is attached; a snapshot is the database minus attachments; re-attaching an existing file costs a reference. A packet is applied before its attachments have arrived, and the bytes are fetched after every exchange from whichever node has them (a row with a hash and no content is *not downloaded yet*). On the relay a packet declares its blobs on upload, is refused if they are missing, and a blob no stored packet declares is collected on the next compaction. A blob the relay refuses as **too large** (413) is left *out of the declaration* and the packet goes up without it — the relay refuses only declared-but-missing blobs, and waiting for one that will never be there used to wedge the whole stream behind that packet, deletion of the attachment included. The reference stays in the payload, so other devices learn of the attachment and can still get the bytes over Sync P2P; the run reports the attachment by name (`SyncResult.warning`) and the sync status shows it as an error rather than as synced. See `docs/P2P_SYNC.md` §3.5 and `docs/P2P_SYNC_COMPACTION.md` §8.3. **Deleting a task soft-deletes its attachments** (`NooDatabase.deleteTask`), each with its own `removed` history row at the task's removal timestamp — otherwise the rows stayed live for good, uncollectable, re-announced by every snapshot and fetched by every new device. Unlike the descendant-task cascade this one also runs when a *remote* deletion is applied, because the deletions already on the wire carry no file removals; it only touches live rows (so re-applying is a no-op), skips a file changed after the deletion (the twin of a child task created concurrently), and the origin's own file removal, when there is one, lands as a same-timestamp same-value tie. `undeleteTask` restores only the files whose latest `removed` row carries that task's removal timestamp — an attachment the user deleted on its own before keeps its own row and stays deleted. Metadata writes (rename, reorder, delete, undelete, the pending-blob mark) read the old row through `getAttachmentMeta`, never the BLOB; only a content replacement on a row never hashed (pre-v11) loads the old bytes, to hash them
- **File Attachments**: Support for attaching files to tasks, with in-place previews — image thumbnails and expandable previews, audio playback with a seek bar. Voice memos are decoded to WAV in memory before being served, so they play identically everywhere rather than depending on the platform having an Opus decoder. Inline images are attachments too — the content stores a reference, the bytes stay in the `file` table and sync through the attachment path
- **Encrypted Storage**: SQLCipher-based encrypted database for data security
- **Secure Password Storage**: Optional password remembering using platform keychain (Secret Service, Keychain, DPAPI on Windows, Android Keystore)
- **End-to-End Encrypted Sync**: Multi-device synchronization via a zero-knowledge relay server. AES-256-GCM encryption with HKDF-SHA256 key derivation from the database password. Server never sees plaintext. Protocol v2 (`docs/P2P_SYNC.md`): per-device packet streams with version-vector exchange — every node stores and can forward encrypted packets, so any connectivity path converges.
- **Log Compaction**: The packet log is append-only, so server and device storage grow with edits, not with the size of the outline. Preferences → Sync → Server storage reports what the account occupies (per origin device, largest first) and offers **Compact data on server**: the device syncs, publishes one full-state snapshot, and declares in a header which packets it supersedes; the server deletes them, and every other device drops its own copies as it applies the snapshot. Current data is untouched — what is discarded is the record of individual past edits below the snapshot, and possibly a conflict copy that would have been raised. Per-device high-water marks on both sides mean a pruned stream continues at its old counter rather than restarting and forking. **Storage quota**: a relay account has a storage limit (new accounts get 20 MiB; `quota_bytes` in `changes/usage`, `0` = none), counted over packets *and* attachment blobs. The Server storage group shows it as "X of Y used" with a bar (`RelayQuotaMeter`, `presentation/widgets/dialogs/relay_quota_meter.dart`) that warns past 80%. The relay refuses only *new* data past it, with 507, which `SyncApiClient` turns into `RelayStorageFullException` — its `toString()` is the sentence the sync status, progress dialog and Sync Log show. A **blob** over quota is left out of the declaration like a too-large one, so text keeps syncing, but only for that run (`_quotaRefusedBlobs`): compaction frees room and the snapshot re-declares it. A **packet** over quota fails the run; nothing is lost, the edit goes up once there is room. Compaction is refused — *before* anything is packaged — while the device has skipped packets, unsynced edits, attachments still to download, or packets it has not applied. A device pulling from a source that does not put snapshot-bearing streams first (a LAN peer) pages past a page it could accept nothing of and comes back for it once the snapshot has been adopted, so it converges within one exchange either way. If the relay's mark for a stream falls below what a device still holds (relay restored from an older backup after a compaction), a *carried* stream is skipped for the run and the device's *own* stream is a fork-class error (`SyncStreamGapException`) that names **Reset device identity**. Design and what shipped: `docs/P2P_SYNC_COMPACTION.md`
- **LAN Peer Sync**: Devices on the same LAN sync directly with each other (UDP-broadcast discovery, mutual challenge-response auth, embedded HTTP peer server) — concurrent with the relay path, deduplicated by packet identity. Like the relay's manual sync, it runs **only on request**: Tools → Sync P2P... (Shift+F5) opens a dialog that starts the peer server and discovery, syncs with every device that also has Sync P2P open (no confirmation prompt — both users opening it is the consent), and stops both when closed. Outside that dialog the device is neither discoverable nor reachable. Works alongside the relay; either path alone eventually converges all devices. **Registering** a relay account is Preferences → Sync → Register; the relay may be closed to sign-ups, full, or rate-limited per IP, and `RelayRegistrationException` words each refusal for the user. A successful registration saves the fields and reads the usage, which both proves the login and shows the quota. **A relay account is not required**: LAN sync needs only the workspace identity — a user name and a device id (`SyncConfig.isIdentityConfigured`) — because the sync and peer keys derive from the database password and the user name, never from server credentials. Leaving Server URL empty in Preferences → Sync gives a fully working P2P-only setup; what a server adds is syncing when devices are apart, plus scheduled/unattended sync (sync-on-start, sync-on-exit) and the start-up check for incoming changes, which the LAN path deliberately never does on its own.
- **Backup-Restore Safety**: Restoring a database from a backup after it has synced is the one way a device can hand the fleet two different packets under one identity. Every node stores a content hash per packet and answers `{counter → hash}` for a device's stream, so each device verifies its *own* recent history against whatever it syncs with. A restore that merely lost history heals itself — that run publishes nothing and pulls the missing packets back. A genuine divergence names the exact counter where the streams parted and offers **Preferences → Sync → Reset device identity**: a fresh device id plus one full-state snapshot of the current database, which every other device merges normally. See `docs/P2P_SYNC.md` §3.3–§3.4
- **MCP Server**: Exposes the outline to local AI coding agents (Claude Code, Codex CLI, OpenCode) over a loopback HTTP endpoint speaking the Model Context Protocol — search, read, create, update, move and delete tasks. Off by default, bound to `127.0.0.1` only, gated on a bearer token the user issues from Preferences, and stopped whenever no database is open. Individual branches can be **excluded**: Preferences → MCP → Excluded branches → Choose… opens a tree of the outline with a checkbox per task, and a ticked task is hidden — along with everything under it — from every MCP tool. The exclusion is a `tasks.flags` bit, so it syncs — a branch hidden on one device is hidden from the agents on every other one
- **Change History**: Comprehensive audit trail with diff-based storage for efficient synchronization
- **Full-Text Search**: A modal dialog over task titles and rich-text content, with the matches listed in the dialog itself
- **Bookmark**: one note per database to jump back to — a bookmark button in the phone app bar / desktop tree toolbar, shown only while a bookmark exists; set and removed from Tools, the tree's context menu and the editor's. Stored as the note's worldId in the `properties` table (`ui_bookmark`): per device, never synced (`presentation/providers/bookmark_provider.dart`, `presentation/widgets/bookmark_actions.dart`)
- **Android share sheet, both ways**: Noo is a target of SEND / SEND_MULTIPLE for any type (manifest intent filters; `MainActivity` is `singleTask` so a share reaches the running instance rather than starting a second activity — and a second Flutter engine on the same database — in the sender's task). `MainActivity.kt` keeps the share until Dart takes it over `io.lab517.noo/share` (`platform/share_intake.dart`): `MainScreen` takes it only with a database open, so a share that starts the app waits through the password prompt, and one that reaches the running app is announced and taken at once. Only `content://` URIs from other apps' providers are accepted — a `file://` URI or one of Noo's own providers would let the sender have Noo copy its own private files (the database) into a note — and `readItem` serves only URIs that arrived in a share. Bytes go provider → channel → database with no temp file. A picker (`presentation/widgets/share/share_target_dialog.dart`) chooses the note — the bookmark offered first and preselected, else the selected note — or a new sub-note (top level allowed), titled from the subject, the text's first line or the first file name. Text and PNG/JPEG/GIF/BMP/WebP images are appended to the note's text as new paragraphs (`core/utils/content_append.dart`: the existing delta is extended, never round-tripped through plain text; a bare URL becomes a link; a blank line separates successive shares); every other file, HEIC included, becomes an attachment. Files over 100 MB (`kMaxSharedItemBytes`) or unreadable are skipped and named. The editor is flushed first and the MCP listener's refreshes run after. **Out**: *Share...* in the tree's long-press menu and the phone note screen's app bar (mobile only) sends the title and plain text as text and the note's attachments as files, staged in a fresh temp folder per share (`share_utils.dart`). iOS would need a share extension and is not done
- **Publishing**: a note, a note with chosen sub-notes, or a text selection becomes a public web page on the sync relay (`/pub/<slug>/`, relay 1.2+) — see `docs/PUBLISHING.md`
- **Obsidian Export/Import**: Round-trip export of the task tree to an Obsidian-compatible vault (see `EXPORT_FORMAT.md`) and re-import
- **Time Reports**: Configurable time reporting (tree / tree-with-days / flat / CSV) exportable to clipboard or file
- **Cross-Platform**: Built with Flutter, shipped for Linux, Windows, macOS and Android (iOS and web not started)
- **Caret position per note**: a note opens where its caret was left, on any device (`tasks.cursor`). The editor panel tracks the caret (`QuillEditorWrapper.onCursorChanged`) and stores it only when the note is left — a switch, the panel going away, or `editorFlushProvider` (before a sync, on mobile pause, on exit) — and only if it moved, since every write is a history row; it is placed clamped to the text and scrolled to the middle without focusing (no keyboard on a phone), and a search match takes precedence. A switch to a note with identical text still places the new note's caret. In sync it is an ordinary task field (packaged, applied, in snapshots when set), so the newer write wins; but `SyncChangePackager.isViewState` keeps it from making `hasPendingLocalChanges` true or appearing in the pending preview, a run's report or the history viewer — it goes out with the next sync without asking for one. Devices older than the field skip it with an *unknown field* line in their Sync Log
- **Session State**: The tree's expansion set and focused node are stored per database (in its `properties` table, keyed by world id), and the desktop window's position, size and maximized state are stored per machine. A focused node that sync has deleted falls back to its nearest surviving ancestor
- **Attachment staging names**: on mobile an attachment is opened or shared by writing its bytes under its own name in the temp directory. The name is free text — typed in Rename, or received from another device through sync — so it goes through `safeFilename` (`core/utils/safe_filename.dart`), which keeps only the last path segment: a name of `../../databases/noo.db` must not be able to write over the database
- **New Database asks for the password before the save dialog**: file_picker 12's save dialog writes an empty file at the chosen path as it closes, truncating whatever the user agreed to replace, so anything the user could still cancel on has to come first (`pickSavePath` documents the constraint; `AppMenuBar.newDatabase` and the welcome screen both follow it)
- **Check for Update**: Help → Check for Update... (the overflow menu on phones) asks GitHub for the latest release of `lab517io/noo` — only when chosen, never in the background — and compares it with the running version. A Linux AppImage updates itself: the new AppImage is downloaded beside the running one, verified against the release's `SHA256SUMS`, renamed over it, and Restart Now relaunches after the normal exit sequence. **Windows updates itself too**, by one of two routes `UpdateService.method` picks from how the copy was installed: a copy the setup program installed (`uninstall.exe` beside `noo.exe`) downloads the release's setup program, and *Install and Restart* runs the exit sequence and starts it silently with `/RELAUNCH` — the installer polls the lock on `noo.exe` for up to a minute instead of showing its "close it and retry" box, keeps the desktop-shortcut and `.noo` choices the user made the first time, updates the Apps & features entry and starts the app; a portable ZIP copy downloads the ZIP, unpacks it in the temp directory, and starts the *new* `noo.exe` from there with `--apply-update <dir> <pid>`, which `main.dart` routes to `applyWindowsUpdate` (`platform/windows_update_apply.dart`) before the binding or the single-instance check — it waits for the old process to release `noo.exe`, deletes `data\` and copies the bundle over the old one, then starts it; no window ever shows. Both routes download into a `noo-update-*` temp directory, verify against `SHA256SUMS` before anything is touched, and the portable one refuses up front when the app's own directory is not writable; `Later` discards the download and the next start sweeps directories older than an hour. Android opens the APK in the browser (no REQUEST_INSTALL_PACKAGES — Play would refuse it); a Linux build not running from an AppImage opens the release page, since there is nothing to update in place. **macOS** offers it in the application menu (under About) and opens the release's disk image (`-macos.dmg`, `UpdatePlatform.macos`) in the browser — the release page when none is attached — leaving the drag into Applications to the user: that was decided while the build was ad-hoc signed, when a copy replaced in place was a new identity and brought the keychain prompts back. Releases are now signed with a Developer ID and notarized, so the reason is gone, but no in-place update has been written. Not offered on a copy an app store installed — F-Droid or one of its clients, or Play (`InstallSource`, `core/utils/install_source.dart`, reading the installer package at startup): a store's copy is updated by the store. It has to be decided at run time, because the F-Droid and GitHub APKs are the same file. `lib/data/services/update_service.dart`. The dialog shows the release notes **rendered**, not as raw Markdown: `dialogReleaseNotes` (`core/utils/release_notes.dart`) keeps what comes before the `<!-- noo:files -->` marker `publish_release.py` writes ahead of the download table — and, for notes without the marker, drops tables, code fences and the headings they leave empty — and `MarkdownText` (`presentation/widgets/markdown_text.dart`, over `package:markdown`'s AST) sets the headings, lists, emphasis, inline code and links that prose uses. Anything meant to be read before updating goes above the marker
- **Interface languages**: English, German, French, Italian, Russian, Turkish, Simplified Chinese and Japanese — Preferences → Appearance → Language (`AppSettings.appLanguage`, `''` = follow the system). Flutter's gen-l10n: `client/lib/l10n/app_en.arb` is the **source** of every user-visible string, `app_<code>.arb` its translations (machine-made, open to correction), `l10n.yaml` + `generate: true` regenerate `app_localizations*.dart` on every build. See *Localization* under the Presentation Layer
- **Theme Support**: Three independent choices in Preferences → Appearance — **mode** (System / Light / Dark), **style** (desktops only — phones and tablets are always Modern and are not offered the choice; `UiStyle`: *Modern*, Material 3 as Flutter draws it, or *Classic*, a traditional desktop look: square corners, flat bordered buttons, no ripples or shadows, scrollbars always shown, raised tabs, neutral grey chrome, and a title strip in the accent colour with the menu bar on a row beneath it) and **accent colour** (`AccentColor`, ten presets the scheme is seeded from — presets rather than a picker, because each is checked to keep the classic title bar text at 4.5:1 or better in both brightnesses). `AppTheme.build(brightness, style:, accent:)` (`core/theme/app_theme.dart`) makes the theme: Material's widgets are reshaped through ThemeData's component themes, so no widget knows which style is on, and the app's own widgets — group boxes, chips, previews, the property-sheet dialogs, the title bar — read their radii, dialog shape and title-bar colours from the `NooChrome` theme extension (`core/theme/noo_chrome.dart`, `NooChrome.of(context)`) instead of hard-coding them. Modern's `NooChrome` carries the radii the widgets used to hard-code, so Modern looks as it did. On Windows and Linux, **Use the system title bar** (Window group) keeps the desktop's own frame, title and caption buttons, with the menu bar as a strip under them. It applies at once: `applySystemTitleBar` swaps the frame of the running window (window_manager re-decorates it on Linux and recomputes the non-client area on Windows) — `main` calls it before the window is first shown, and `NooApp` again whenever the preference changes
- **Font Settings**: Three separately configurable fonts — the editor (the text of a note), the tree (the outline), and UI chrome (menus/dialogs/toolbars: family + size scale factor). Editor and tree each take family, size, bold and italic. **All three start out in Source Sans 3** (`AppSettings.kDefaultFontFamily`, `kSansFont`), a bundled text face (Regular + Bold, ~860KB, OFL-1.1, Source Code Pro's sibling), so a fresh install looks the same on every platform and the editor toolbar's Font button and the Preferences dropdowns can *name* what the text is in — the platform's own face is still on offer as "System default", but as a choice, stored as an empty value, while a key never written reads as the default; a font set before that convention reads back unchanged, since a stored name is a stored name. They were one "content font" until the tree got its own, so a tree font that has never been set follows the editor's; once set it is stored — including an explicit "System default", written as an empty value so that choosing it is not read back as "never set". Preferences → Editor → **Monospace fonts only** narrows the editor toolbar's Font menu to the fixed-width family, so text whose columns are meant to line up cannot be set in a font that will not line them up. It governs that one menu: the content font is untouched, because it dresses the tree as well as the editor and the tree has no columns to line up, and text already in another family keeps it. **Five console fonts are bundled** (`assets/fonts/`, all OFL-1.1, Regular + Bold, ~2.7MB): JetBrains Mono, Cascadia Mono, Inconsolata, Source Code Pro and IBM Plex Mono. They are the only families the app treats as fixed-width — Consolas is not among them and cannot be, since it ships with Windows and Office and is not redistributable (Cascadia Mono is Microsoft's own successor to it, Inconsolata an open homage). Their licences are registered with the `LicenseRegistry` in `main.dart`, so they reach Help → About rather than only the source tree. Format as table, in its fixed-width mode, sets the font the note is already in when that is one of the five, and `kMonospaceFont` (Source Code Pro) otherwise; the toolbar's **Code** button (quill's inline code) and code blocks are drawn in that font too, set through the editor's `DefaultStyles` in `quill_editor_wrapper.dart` — quill's own styles name Roboto Mono, which is bundled nowhere this app runs, so the button used to change nothing visible — with a background that follows the theme instead of quill's fixed light grey. **Toolbar buttons** can be taken off the editor toolbar one by one in Preferences → Behavior → Editor → Toolbar buttons (`EditorToolbarButton`, `core/constants/editor_toolbar.dart`): the hidden set is stored by name (`editorToolbarHidden`), so a button added later is shown until unticked and a name an older build does not know is ignored; buttons the toolbar never shows (clipboard, search, sub/superscript, alignment, line height) are not offered. Why bundle at all: Flutter resolves the generic `monospace` to a *proportional* face on Linux, and an uninstalled family falls back to the default silently, so padded columns come out looking untouched either way. `tool/font_probe.dart` measures what the real engine makes of a family name — the one thing `flutter test` cannot tell you, since it lays every family out in a fixed-width stub font

---

## Architecture

The project follows **Clean Architecture** principles with clear separation of concerns:

```
client/lib/
├── core/               # Cross-cutting concerns
│   ├── constants/      # App-wide constants
│   ├── errors/         # Exception definitions
│   ├── theme/          # App theming
│   └── utils/          # Utility functions
├── domain/             # Business logic layer
│   ├── entities/       # Core business objects (Task, TimeRecord, SyncPacket, etc.)
│   ├── repositories/   # Repository interfaces
│   └── usecases/       # Use case placeholders
├── data/               # Data layer
│   ├── database/       # Drift database configuration
│   ├── models/         # Data models
│   ├── repositories/   # Repository implementations
│   └── services/       # Data services (including sync services)
├── presentation/       # UI layer
│   ├── blocs/          # BLoC/state management
│   ├── providers/      # Riverpod providers (including sync providers)
│   ├── screens/        # App screens
│   └── widgets/        # Reusable UI components
└── platform/           # Platform-specific code
    ├── app_registration.dart  # Register app in OS launcher (Linux .desktop / Windows shortcut)
    └── linux/          # Linux-specific implementations
```

The centralized sync relay is **not** in this repository — it lives in the separate
`noo-relay` repository (Go). See [Sync Server](#sync-server) below.

### Architectural Layers

1. **Domain Layer**: Pure Dart business logic
   - Entities: Task, TimeRecord, TimeLine, WorldId, Attachment, HistoryEntry, SyncPacket, SyncChange, SyncConfig
   - Repository interfaces
   - No dependencies on external frameworks

2. **Data Layer**: Data access and persistence
   - Drift-based SQLite database with SQLCipher encryption
   - Repository implementations
   - All CRUD operations directly on NooDatabase class (no separate DAOs)
   - Database manager for lifecycle control. `verifyAccess` is the first statement on a new connection and therefore the one that runs the schema migration; it answers false only for SQLITE_NOTADB / SQLITE_CORRUPT (wrong key, corrupt file) and rethrows anything else, so a migration that throws is reported as an open failure rather than as a wrong password — which made the startup screen discard the (correct) saved password. Migrations create every index in **one pass at the end** of `onUpgrade`, because the schema's index list is the current one and names columns and tables that only later steps add
   - Sync services: SyncService, SyncCrypto, SyncApiClient, SyncChangePackager
   - Test data generator for development

3. **Presentation Layer**: Flutter UI
   - Riverpod for state management
   - Screens and widgets
   - Providers for dependency injection (including sync providers)
   - Sync status indicator in toolbar
   - User interaction handling

4. **Relay** (separate `noo-relay` repository): Go zero-knowledge server
   - Stores only encrypted opaque blobs; no sync logic server-side
   - JWT authentication with bcrypt
   - Per-device packet streams keyed by client-assigned counters
   - Admin dashboard at `/admin/`

---

## Key Technologies

### Core Framework
- **Flutter** (^3.10.0): Cross-platform UI framework
- **Dart** (^3.10.0): Programming language

### State Management
- **flutter_riverpod** (^2.0.0): State management solution
- **riverpod_annotation** (^2.0.0): Code generation for providers

### Database & Persistence
- **drift** (^2.0.0): Type-safe, reactive SQL database wrapper
- **sqlite3** (^3.5.0): SQLite database engine. Its build hook **compiles SQLite3 Multiple Ciphers 2.6.1 from the amalgamation vendored in `client/third_party/sqlite3mc`**, set (`CODEC_TYPE=CODEC_TYPE_SQLCIPHER`, `SQLITE3MC_USE_SQLCIPHER_LEGACY`) to read and write the **SQLCipher 4** format, so every database written by the SQLCipher builds before 1.2.17 opens unchanged (`test/fixtures/sqlcipher4-v1.2.16.noo` holds one). It replaced `source: sqlcipher`, which downloaded a prebuilt library at build time — refused by F-Droid, and a network dependency of every build; SQLCipher itself would have meant building OpenSSL per target. sqlite3mc does not answer `PRAGMA cipher_version`, so `sqlcipherCompatibleEngine` (`data/database/cipher_engine.dart`) accepts either that or `PRAGMA cipher` = `sqlcipher` with `PRAGMA legacy` = 4 — pragmas, because before `PRAGMA key` sqlite3mc cannot prepare any SELECT on an encrypted file
- **path_provider** (^2.0.0): Platform-specific directory access
- **shared_preferences** (^2.0.0): Simple key-value storage for settings

### UI Components
- **flutter_fancy_tree_view** (^1.6.0): Tree view widget for task hierarchy
- **flutter_quill** (^11.0.0-dev): Rich text editor. **Pinned by `dependency_overrides` to a fork** — `lab517io/flutter-quill`, branch `noo-11.5.1`, which is the v11.5.1 tag plus one commit: `RenderEditor.getOffsetToRevealCursor` examined the *start* of an extended selection, so Shift+Down, Shift+Right across a line break and Shift+End walked the extent off the bottom of the editor without scrolling (Shift+Up only worked because an extent before the anchor happens to be the first endpoint); the fix reveals the extent. Unfixed upstream as of 11.6.0. The fork also adds **`QuillEditorConfig.wrapLines`** (word wrap off), which upstream has no equivalent of: `RenderEditor` lays every line out at the widest line's max intrinsic width (plus 24 px, so the caret at a line's end can be scrolled clear), shifts its children left by `QuillHorizontalScroll.offset` and clips — no nested horizontal scroll view, which would park one of the two scrollbars at the far edge of the content — so hit testing, caret, selection and handles all follow from the children's positions. `QuillRawEditorState` owns the offset, takes Shift + wheel, horizontal wheel/trackpad deltas and trackpad pans, draws a thin scrollbar along the bottom, and reveals the caret horizontally from the same post-frame callback that reveals it vertically (quill's `getLocalRectForCaret` is vertical-only, so it adds the line's `dx` itself). Embeds must report intrinsic widths for this — hence no `LayoutBuilder` in `AttachmentImageEmbedBuilder`. Drop the override only when upstream carries both. `test/widgets/editor_selection_scroll_test.dart` and `editor_word_wrap_test.dart` fail if an upgrade loses either
- **dart_quill_delta** (^10.0.0): Quill delta format support
- **flutter_quill_delta_from_html** (^1.0.0): HTML conversion for Quill
- **audioplayers** (^6.8.0): In-place playback of audio attachments, sourced from the loopback media server rather than a file or byte buffer. Voice memos do **not** go through it — `voice_audio` plays those from their bytes
- **pasteboard** (^0.5.0): Clipboard images for Ctrl+V into task content, where flutter_quill's own image paste is unavailable on Windows/Linux
- **tinyasr_native** (^0.1.0-dev.1, ours: `lab517io/tinyasr_native`, pub.dev): Telegram's TinyASR, the speech-to-text engine. A Dart build hook compiles its Rust source for every target, offline and with no crates to fetch — so **every machine that builds or tests Noo needs Rust 1.89+**, with the Android or macOS targets for those builds. The hook finds cargo on the PATH, then in `~/.cargo/bin`; Dart runs hooks without `RUSTUP_HOME`/`CARGO_HOME`, so a toolchain outside the home directory has to be on the PATH itself, not through rustup's proxies
- **voice_audio** (^0.4.1, published on pub.dev) + **ffi** (^2.2.0): Everything a voice memo needs below the UI — microphone capture, Opus, the Ogg container, playback, and decoding back to PCM16 for transcription. An FFI plugin: no method channel, but a C++ build, which is what sets `minSdk 28` (AAudio). It builds libopus and libogg from source and links them statically, so there is no runtime codec dependency on any platform. It replaced `record`, `opus_codec` and ~1700 lines of our own encoder, decoder and Ogg muxer; see `AUDIO_MEMO.md` §5. It requests **no** permissions itself, which is why `permission_handler` is here. 0.4.1 declares iOS and macOS, from a prebuilt `voice_audio.xcframework` in the package (0.4.0 shipped without it and failed at run time on `va_initialize`); `scripts/build_macos.py` verifies the built framework exports that symbol
- **permission_handler** (^12.0.0): The Android microphone permission, asked for before the first recording. Only Android needs it: macOS prompts by itself given the usage description and the audio-input entitlement, and Linux and Windows have no permission model

### Platform Integration
- **window_manager** (^0.3.0): Desktop window management
- **file_picker** (^8.0.0): File selection dialogs. Every native dialog is opened with `kModalWindowsOptions` / `kModalLinuxOptions` (`core/utils/file_picker_options.dart`, `lockParentWindow: true`): without them a Windows or Linux file dialog leaves the app window live underneath, and the user can select another task while choosing an image, which then lands in a document that is no longer on screen. The image ops also re-check `selectedTaskIdProvider` after the dialog returns and bail if it moved
- **flutter_secure_storage** (^10.0.0): Secure credential storage using platform keychain/keyring
- **share_plus** (^12.0.2): Android share sheet, used for attachment export where scoped storage rules out arbitrary save paths
- **open_filex** (^4.7.0): Opens an attachment in whichever app claims the file type — the mobile equivalent of desktop double-click-to-export
- **local_auth** (^3.0.2): Biometric unlock of the encrypted database on Android
- **url_launcher** (^6.3.2): Help → Check for Update opens the release page (non-AppImage Linux, a Windows portable copy in a read-only directory), the APK (Android) or the disk image (macOS) in the browser
- **markdown** (^7.3.0): Parses the release notes for the Check for Update dialog; `MarkdownText` renders the AST itself, since `flutter_markdown` is discontinued and the notes need only headings, lists, emphasis, code and links. Was already in the tree transitively through flutter_quill

### Sync & Networking
- **cryptography** (^2.7.0): AES-256-GCM encryption and HKDF-SHA256 key derivation for sync
- **http** (^1.2.0): HTTP client for sync server API communication. Always behind `TimeoutHttpClient` (`data/services/timeout_http_client.dart`): `package:http` sets no timeout, and a peer that stops answering without closing the socket (a phone that locked mid-exchange) would otherwise hold `SyncService`'s one-run guard — and with it every later relay sync, LAN exchange and sync-on-exit — until restart. Response-headers and body-idle limits; the relay's are longer because the response wait spans a blob upload. `LanSyncCoordinator.stopSession` also closes the clients of exchanges in flight

### Utilities
- **uuid** (^3.0.0): UUID generation for WorldId and device IDs
- **intl**: Internationalization support
- **collection** (^1.18.0): Collection utilities
- **equatable** (^2.0.0): Value equality for entities
- **freezed_annotation** (^2.0.0): Immutable data classes
- **diff_match_patch** (^0.4.1): Text diff computation for efficient history storage
- **crypto** (^3.0.0): SHA256 hashing for password-based key derivation
- **path** (^1.8.0): Path manipulation utilities

### Development Tools
- **build_runner** (^2.4.0): Code generation
- **drift_dev** (^2.0.0): Drift code generation
- **riverpod_generator** (^2.0.0): Riverpod code generation
- **freezed** (^2.0.0): Code generation for immutable classes
- **flutter_lints** (^5.0.0): Linting rules

---

## Domain Model

### Core Entities

#### Task (`lib/domain/entities/task.dart`)
The central entity representing a hierarchical task/outline node.

```dart
class Task {
  final int? id;                    // Database ID
  final int? parentId;              // Parent task ID (null for root)
  final WorldId worldId;            // Global unique identifier
  final String title;               // Task title
  final String? content;            // Rich text content (Delta JSON)
  final int index;                  // Order within parent
  final int flags;                  // Task flags (noTimeTracking, mcpExcluded)
  final int attachmentCount;        // Number of attachments
  final List<Task> children;        // Child tasks
  final TimeLine timeLine;          // Time tracking data
  final bool contentLoaded;         // Whether content/timeline loaded
  // ... modification tracking fields
}
```

**Key Features**:
- Hierarchical structure with parent-child relationships
- Lazy loading of content (Delta JSON and timeline)
- Modification tracking for optimized updates
- Time tracking integration via TimeLine
- File attachment support

**Important Methods**:
- `Task.create()`: Factory for new tasks with generated WorldId
- `hasTimeTracking`: Check if time tracking is enabled
- `totalTimeWithChildren`: Recursive time calculation
- `findChildById()`: Recursive child search
- `allDescendantIds`: Get all descendant IDs
- `needsSave`: Check for unsaved modifications

#### TimeRecord (`lib/domain/entities/time_record.dart`)
Represents a single time tracking interval.

```dart
class TimeRecord {
  final int? id;                    // Database ID
  final int taskId;                 // Associated task
  final WorldId worldId;            // Global unique identifier
  final DateTime startTime;         // Start timestamp (UTC)
  final DateTime? endTime;          // End timestamp (null if active)
  final bool saved;                 // Persistence status
}
```

**Key Features**:
- UTC timestamp storage
- Active tracking (endTime == null)
- Duration calculation
- Overlap detection
- Point-in-time checking

#### TimeLine (`lib/domain/entities/time_line.dart`)
Collection of time records for a task.

```dart
class TimeLine {
  final List<TimeRecord> records;   // All time records
  final bool isLoaded;              // Whether loaded from DB
}
```

**Features**:
- Aggregate time calculations
- Active record management
- Day/week/month filtering
- Date range queries

#### WorldId (`lib/domain/entities/world_id.dart`)
Global unique identifier for entities, enabling synchronization across databases.

```dart
class WorldId {
  final String value;               // UUID string
}
```

**Purpose**:
- Unique identification independent of database IDs
- Future-proofing for multi-device sync
- Conflict-free replication support

#### Attachment (`lib/domain/entities/attachment.dart`)
File attachment with BLOB content storage.

```dart
class Attachment {
  final int? id;                    // Database ID
  final int taskId;                 // Parent task
  final WorldId worldId;            // Global unique identifier
  final String filename;            // Original file name
  final int index;                  // Sort order
  final Uint8List? content;         // Binary content (lazy loaded)
  final bool contentLoaded;         // Whether content has been loaded
}
```

**Key Features**:
- BLOB-based storage (files stored directly in database)
- Lazy loading of binary content
- File type detection via extension (isImage, isAudio, isDocument) — drives the panel's in-place previews
- Size computed from content bytes
- Doubles as the store for images embedded in task content, which reference an attachment by `worldId` (see *Inline images*)

#### HistoryEntry (`lib/domain/entities/history_entry.dart`)
Represents a single change record for audit trail and synchronization.

```dart
class HistoryEntry {
  final int id;                     // Database ID
  final int entityId;               // ID of changed entity
  final String entityType;          // 'task', 'file', or 'timeline'
  final String field;               // Field that was changed
  final String? oldValue;           // null for creation; for diff fields (title/content) '' — old values replay from the patch chain (full text kept only as the base of a chain with no creation row)
  final String? newValue;           // New value (null for deletion)
  final DateTime timestamp;         // When change occurred (UTC)
  final String? worldId;            // WorldId of entity (for sync matching)
}
```

**Key Features**:
- Tracks changes to tasks, files, and time records
- Supports creation, update, and deletion tracking
- Uses diff-based storage for large text fields (title, content): update rows store the dmp patch in `newValue` and `''` in `oldValue` (never the full previous text — that cost more than full-value storage). Actual values are rebuilt by `HistoryService.reconstructTaskFieldChain` replaying the chain from its base (creation row, or the one retained full `oldValue` when the task was created from remote). The v9 migration compacts pre-existing rows to this shape.
- ISO8601 UTC timestamps for reliable time-based queries
- WorldId stored alongside each entry for cross-device entity resolution

**Helper Methods**:
- `isCreation`: True when oldValue is null (new entity)
- `isDeletion`: True when newValue is null (deleted entity)
- `isUpdate`: True when both values present (modification)

#### SyncPacket (`lib/domain/entities/sync_packet.dart`)
A packet of changes to be transmitted during sync.

```dart
class SyncPacket {
  final int version;                // Packet format version (currently 3; accepts 2 and 3)
  final String deviceId;            // Originating device UUID
  final String timestamp;           // ISO8601 UTC creation time
  final List<SyncChange> changes;   // Field-level changes
}

class SyncChange {
  final String entityType;          // 'task', 'file', 'timeline'
  final String worldId;             // Entity WorldId
  final String field;               // Changed field name
  final String? value;              // Full current value (not diff)
  final String timestamp;           // ISO8601 UTC
  final bool isCreation;            // Whether this is a new entity
  final String? parentWorldId;      // Parent entity WorldId (for hierarchy)
  final String? base;               // task content only: hash of what the sender last exchanged (§8.4)
}
```

**Key Design**: Sync packets carry **full current values**, not diffs. Diffs are a local storage optimization only and do not cross device boundaries. Concurrent edits to a note are merged *on top of* that (three-way, Quill Delta OT) rather than by sending diffs — the trade-offs, the alternatives (diff sync, OT, CRDTs) and how other systems do it are in `docs/SYNC_MERGE_STRATEGIES.md`.

#### SyncConfig (`lib/domain/entities/sync_config.dart`)
Configuration for sync operations (server URL, username, device ID).

---

## Data Layer

### Database Architecture

The application uses **Drift** for type-safe database access with **SQLCipher** encryption.

#### Database Tables (`lib/data/database/tables.dart`)

1. **Tasks Table** (`@DataClassName('TaskRow')`)
   - `id`: Auto-increment primary key
   - `parentId`: Foreign key to parent task (nullable)
   - `worldId`: Unique global identifier (TEXT)
   - `orderId`: Sort order within parent (INTEGER, default 0)
   - `title`: Task title (TEXT, default '')
   - `content`: Rich text content as Quill Delta JSON (TEXT, nullable; rows written before the Quill migration still hold HTML and are converted on load). Embedded images appear here only as `noo-attachment://<worldId>` references — never as bytes
   - `cursor`: where the caret was left in the note, as an offset into its text (INTEGER, nullable; schema 17). View state, but a synced field like the others — last writer wins — written by `setTaskCursor`, which leaves `timestamp` alone
   - `flags`: Bitfield for task properties (INTEGER, default 0). `1` = `noTimeTracking`; `2` = `mcpExcluded`, which withholds this task and its whole subtree from the MCP server (`TaskFlags` in `domain/entities/task.dart`)
   - `timestamp`: ISO8601 UTC modification timestamp (TEXT)
   - `removed`: Soft delete flag (INTEGER, default 0)

2. **Timeline Table** (`@DataClassName('TimelineEntry')`)
   - `id`: Auto-increment primary key
   - `taskId`: Foreign key to task
   - `worldId`: Unique global identifier (TEXT)
   - `startTime`: Recording start (TEXT, ISO8601)
   - `endTime`: Recording end (TEXT, nullable)
   - `timestamp`: ISO8601 UTC modification timestamp (TEXT)
   - `removed`: Soft delete flag (INTEGER, default 0)

3. **Files Table** (`@DataClassName('FileEntry')`, mapped to `file` table)
   - `id`: Auto-increment primary key — **device-local**; cross-device references use `worldId`
   - `taskId`: Foreign key to task
   - `worldId`: Unique global identifier (TEXT)
   - `filename`: Original filename (TEXT)
   - `content`: Binary file content (BLOB, nullable)
   - `orderId`: Sort order (INTEGER, default 0)
   - `timestamp`: ISO8601 UTC modification timestamp (TEXT)
   - `removed`: Soft delete flag (INTEGER, default 0)

   Holds ordinary attachments *and* the bytes of images embedded in task content. Two accessors exist for reading a BLOB without materialising it: `getAttachmentSize(worldId)` (`length(content)`) and `readAttachmentSlice(worldId, offset, length)` (SQL `substr`, 1-based over BLOBs). package:sqlite3 exposes no incremental BLOB API, so those are what make range-serving a large attachment possible without allocating it whole.

4. **Properties Table** (Key-value configuration)
   - `type`: Primary key (TEXT)
   - `value`: Property value (TEXT)

5. **HistoryTask Table** (Change tracking for tasks)
   - `id`: Auto-increment primary key
   - `taskId`: Foreign key to task
   - `worldId`: WorldId of the task (TEXT, for sync resolution)
   - `field`: Field name that changed (TEXT)
   - `oldValue`: TEXT, nullable — null for creation; `''` for title/content updates (see HistoryEntry); full previous value for other fields
   - `newValue`: New value (TEXT, nullable) — a dmp patch for title/content updates
   - `timestamp`: ISO8601 UTC timestamp

6. **HistoryFile Table** (Change tracking for attachments)
   - `id`: Auto-increment primary key
   - `fileId`: Foreign key to attachment
   - `worldId`: WorldId of the file (TEXT, for sync resolution)
   - `field`: Field name that changed (TEXT)
   - `oldValue`: Previous value (TEXT, nullable)
   - `newValue`: New value (TEXT, nullable)
   - `timestamp`: ISO8601 UTC timestamp

7. **HistoryTimeline Table** (Change tracking for time records)
   - `id`: Auto-increment primary key
   - `timelineId`: Foreign key to time record
   - `worldId`: WorldId of the time record (TEXT, for sync resolution)
   - `field`: Field name that changed (TEXT)
   - `oldValue`: Previous value (TEXT, nullable)
   - `newValue`: New value (TEXT, nullable)
   - `timestamp`: ISO8601 UTC timestamp

8. **Syncs Table** (Synchronization status tracking)
   - `id`: Auto-increment primary key
   - `timestamp`: ISO8601 UTC timestamp
   - `status`: Sync status (INTEGER)

9. **Sync Log Tables** (`sync_log_runs`, `sync_log_events` — schema v14; `SyncJournal` in `lib/data/services/sync_journal.dart`)
   - One run per relay sync, LAN exchange, peer session served, compaction, identity reset, attachment fetch; each records trigger, remote, device id, outcome (`running`/`ok`/`failed`/`declined`/`busy`/`interrupted`) and counts
   - Events carry the packet identity (origin device, counter), ciphertext hash, and per-change decisions (`applied`, `lww-lost`, `lww-tie`, `conflict-copy`, `orphaned`, …) with both timestamps and a value fingerprint
   - **Local diagnostics only**: never synced, never history-tracked, writing it never fails a sync; pruned to 30 days / 200 runs. Shown in Help → Logs → Sync Log... (`SyncLogDialog`). See `docs/P2P_SYNC.md` §10.2

10. **Sync Content Bases** (`sync_content_bases` — schema v15)
   - Per task worldId, the hash (`NooDatabase.contentHash`) of the content this device last exchanged — last pushed or last applied/merged from elsewhere
   - Sent as a `content` change's `base` so the receiver can three-way merge a concurrent edit (`docs/P2P_SYNC.md` §8.4). Local only; a missing row just means no `base` on the next change

#### Database Manager (`lib/data/services/database_manager.dart`)

Manages database lifecycle:
- Database creation/opening
- Password-based encryption
- Database switching (open different files)
- Migration handling
- Close/dispose operations

**Key Features**:
- ChangeNotifier for state updates
- Password validation
- Loading state management
- Current database tracking

### Repositories

#### Task Repository Interface (`lib/domain/repositories/task_repository.dart`)
Defines operations for task management:
- CRUD operations
- Hierarchical queries
- Batch operations
- Search functionality

#### Attachment Repository (`lib/domain/repositories/attachment_repository.dart`)
File attachment management:
- Add/remove attachments
- Query by task, or by worldId (how inline images in task content are resolved)
- Replace an attachment's bytes in place, keeping its worldId so every reference follows
- File storage handling

Implementation: `lib/data/repositories/attachment_repository_impl.dart`

#### Settings Repository (`lib/domain/repositories/settings_repository.dart`)
Application settings persistence:
- Theme preferences
- Window state
- User preferences

#### Timeline Repository (`lib/domain/repositories/timeline_repository.dart`)
Time tracking operations:
- Start/stop tracking
- Query time records
- Time aggregation

### Services

#### History Service (`lib/data/services/history_service.dart`)
Manages change history recording and retrieval for synchronization support.

**Key Methods**:
- `recordTaskCreation()`: Record new task creation
- `recordTaskChange()`: Record task field modifications (with diff support)
- `recordTaskDeletion()`: Record task deletion
- `recordFileCreation()` / `recordFileChange()` / `recordFileDeletion()`: File history
- `recordTimelineCreation()` / `recordTimelineChange()` / `recordTimelineDeletion()`: Timeline history
- `getTaskHistorySince()`: Query task changes since timestamp
- `getFileHistorySince()`: Query file changes since timestamp
- `getTimelineHistorySince()`: Query timeline changes since timestamp
- `getAllHistorySince()`: Combined history query across all entity types

**Features**:
- Automatic diff computation for large text fields (title, content)
- Converts database records to domain HistoryEntry entities
- Timestamp-based filtering for incremental sync

#### Time Report Service (`lib/data/services/time_report_service.dart`)
Generates time tracking reports across the task tree.

**Formats** (`TimeReportFormat`):
- `tree`: Indented bullet list mirroring the hierarchy with per-task totals
- `treeWithDays`: Tree plus a per-day breakdown under each task
- `flat`: Chronological flat list of intervals as Markdown bullets
- `csv`: Comma-separated values (task path, date, start, end, duration seconds). The task-path cell is quoted whenever it holds `,`, `"`, LF or CR, and **defused against formula injection**: a path opening with `=`, `+`, `-`, `@`, tab or CR is written as `"'…"`, which a spreadsheet shows as text rather than executing. Titles arrive from sync and from MCP agents, so this is not purely self-inflicted. Only the text column gets the guard — durations and ids are numbers the service computed and stay numbers (`_csvText` vs `_csvEscape`)

The Markdown formats are written in the interface language (headings, labels, duration units; dates and times stay ISO); the CSV is a machine format and stays English. Driven from the **Tools > Time Report...** menu entry via `TimeReportDialog`, which supports date-range filtering and copy/save-to-file.

#### Publishing (`lib/data/services/publish/`)
`publication_renderer.dart` turns Delta ops into an HTML fragment — pure, no I/O, every string escaped, legacy HTML parsed through `HtmlToDelta` rather than passed on, links limited to http/https/mailto, note links (`noo-task://`) becoming in-page anchors only when the target is on the page. `publication_builder.dart` collects the notes (outline, exclusions), resolves images (attachments, data URIs; raster types only, sniffed by signature) into content-addressed assets and builds the full page with its table of contents. `SyncApiClient.putPublication` / `listPublications` / `deletePublication` talk to the relay. A note is published under its worldId, so republishing replaces the page at the same link; a selection gets `sel-<uuid>`. UI: `presentation/widgets/dialogs/publish_dialog.dart`, opened from the tree's context menu, the editor's context menu (selection or note), Tools → Publish… / My Publications…, and the phone overflow menu. See `docs/PUBLISHING.md`.

#### Obsidian Export Service (`lib/data/services/obsidian_export_service.dart`)
Exports the task tree to an Obsidian-compatible vault directory. Tasks with children become directories; leaf tasks become Markdown files. Time records are written to `timeline.txt` siblings. See `EXPORT_FORMAT.md` for the full specification. A title's leading dot becomes `_` in the file or directory name (`.plans` → `_plans/_plans.md`): the importer skips hidden directories to keep `.obsidian/` out of the outline, and would have skipped the branch with it. The title survives in the note's heading, so it round-trips as `.plans`.

Images embedded in content are written out too: each referenced attachment is copied once into a vault-level `_images/` folder and linked relatively from every note using it (`![](../_images/shot.png)`). Remote (`http`) images keep their URL; an image whose attachment has been deleted is skipped rather than emitting a broken link. The result reports `imagesExported` alongside the task and timeline counts.

#### Attachment Media Server (`lib/data/services/attachment_media_server.dart`)
Serves attachment bytes to media players over loopback HTTP, so audio can play in place without decrypted media ever reaching disk.

**Why it exists**: players accept a file path or a URL, and attachment bytes live in the encrypted database. A temp file would be the one place the app writes decrypted content outside an explicit export.

**Key points**:
- Binds `127.0.0.1` on an ephemeral port; started lazily on first playback via `attachmentMediaServerProvider` and stopped when the database is swapped
- Loopback is reachable by any process running as the same user, so every URL carries a per-run random token; requests without it get a 403 and a token does not survive a restart
- Supports `Range` (single range, including open-ended and suffix forms), served in 512 KB chunks through `readAttachmentSlice`, so seeking in a large attachment costs one chunk of memory rather than the whole file. A range that cannot be satisfied — starting past the end, or ending before it starts (`bytes=100-50`) — is a 416 with `Content-Range: bytes */<size>`, never a 206 with a negative length
- Content type is derived from the attachment's extension; deleted and unknown attachments are 404

#### MCP Server (`lib/data/services/mcp/`)
Serves the open outline to local AI coding agents over the Model Context Protocol, so an agent can search, read and edit tasks instead of the user pasting them into a chat.

**Why the protocol is hand-rolled**: the server side of MCP is small — `initialize`, `notifications/initialized`, `tools/list`, `tools/call`, `ping` — and `package:dart_mcp` (the Dart team's package) has no HTTP transport for servers: its published libraries are `client`/`server`/`stdio`, and its only server constructor takes a `StreamChannel`, so an HTTP deployment would mean writing and owning a session-keyed request-to-channel bridge anyway. That is most of the work the package would have saved, plus a dependency.

**Files**:
- `mcp_protocol.dart` — constants, JSON-RPC framing, protocol-version negotiation, token generation, constant-time comparison. No I/O, no database
- `mcp_tools.dart` — the seven tool descriptors as JSON Schema, the read/write split, and `validateToolArgs` (hand-written, since nothing else validates arguments here)
- `mcp_task_api.dart` — the only file touching `NooDatabase`; runs one tool call at a time
- `mcp_server.dart` — the socket, the `Origin` and bearer checks, and JSON-RPC dispatch

**Key points**:
- Binds `127.0.0.1` on a **fixed, user-configurable port** (default 8737) — unlike the attachment media server's ephemeral one, because the URL is pasted into agent config files and has to survive a restart. Internally the port is always a parameter, so tests bind on 0
- One JSON-RPC request per `POST /mcp`, answered with one `application/json` response. Nothing is ever sent that the client did not ask for, so there is no SSE stream to hold open and `GET` is a 405
- `Origin` is validated against exact hosts (`localhost`, `127.0.0.1`, `::1`) — the MCP spec requires it, because DNS rebinding reaches loopback from a web page. Absent is allowed; CLI clients send none
- Writes go through the ordinary `NooDatabase` methods, which record history rows in the same transaction as the row. Those history rows are what sync reads, so an agent's edit reaches the user's other devices by the same path as one typed into the app
- `beforeWrite` flushes the editor before any write tool runs, for the same reason `_runSync` does: an agent editing the task the user has open would otherwise be overwritten seconds later by a debounced save holding older text
- `onChanged` fires after writes, coalesced over 250 ms, so an agent renaming fifty tasks costs one tree reload
- Read-only mode omits the write tools from `tools/list` **and** refuses them in `tools/call` — a client caches the tool list from initialize time and this server sends no `listChanged`
- Branches the user has excluded are withheld from every tool, reads and writes alike (see **Excluded branches** below)
- Failed auth is counted and surfaced in the preferences tab, not rate-limited: the socket is reachable only by processes already running as this user, so a lockout would be a self-inflicted denial of service

**Content fidelity**: `tasks.content` is Quill Delta JSON, and MCP is a text protocol. Reads go through `extractPlaintext`; writes through `plaintextToDelta`, which appends the trailing newline `Document.fromJson` requires — without it an agent's write breaks the editor rather than merely losing formatting. Because `extractPlaintext` drops embeds, and inline images *are* embeds, `noo_update_task` refuses to overwrite content that `contentIsPlain` reports as formatted unless the caller passes `force`. Otherwise a read-modify-write round trip would silently delete the user's images.

**Excluded branches**: a task carrying `TaskFlags.mcpExcluded` (bit 2), and everything under it, is invisible here. The user picks them in Preferences → MCP → Excluded branches → **Choose…** (`mcp_excluded_branches_dialog.dart`).

- **Stored in `tasks.flags`, not in a local `properties` row**, because `flags` is a synced, history-tracked field: `setTaskMcpExcluded` goes through `updateTask`, so hiding a branch travels to the user's other devices by the ordinary sync path and the agents there cannot read it either. A local-only list would leave the same branch wide open on the laptop
- **The flag marks only the branch root.** `_isHidden` walks ancestors instead, so a task dragged into a hidden branch is hidden without any rewrite, and one dragged out is visible again. Storing it per descendant would need a subtree rewrite on every toggle and would drift out of step on the first move
- **Enforced in `mcp_task_api.dart` alone**, and almost entirely in `_resolve`: every tool turns an incoming worldId into a row through it, so one check covers read, update, move, delete, and naming a hidden task as a parent or a sibling. `_getTree`, `_visibleChildren` and the search loop add the bulk-listing side
- **A hidden id is reported as not found**, in the same words an id that never existed gets. A caller can only hold one out of band, so a distinct message would confirm the branch exists and buy nothing
- **A hidden node is not marked truncated** in `noo_get_tree`, and a hidden match is skipped before `total` is incremented in `noo_search_tasks` — a marker or a count would say exactly where the user's hidden branches sit
- **Delete refuses over a hidden descendant.** `noo_delete_task` on a *visible* task whose subtree contains an excluded branch is refused, because the delete cascades and would destroy the very content the flag protects. This is the one refusal that admits something is there — without saying what, where, or how much
- **Hidden siblings still hold their positions.** `_positionAfter` and `_renumberSiblings` run over the real sibling list, hidden rows included, so an insert lands where the caller asked; only `orderId` is ever written on a hidden row, and it is never read out. A hidden sibling simply cannot be *named* as `afterId`
- **`order` in every result is the position among *visible* siblings** (`_visibleOrder`), never the stored `orderId`. The stored one is contiguous over hidden rows too, so a listing reading `0, 2, 5` would have said exactly where the hidden branches sit. `noo_get_tree`, `noo_get_task` and the `order` returned by create and move all count the same way, so they line up with each other and never with the database
- **The ancestor walk fails closed.** `_isHidden` is bounded at `maxPathDepth` hops so a corrupt parent cycle cannot spin; a walk that runs out with ancestors still unvisited answers *hidden*, since nothing above that point has been checked. A parent row that does not exist ends the walk as visible — it cannot carry the flag

**Not in the model**: there is no done/completed flag anywhere in `TaskFlags`, so no tool marks a task complete and the tool descriptions say so — an agent handed an "outliner" will otherwise assume a checkbox exists.

#### Obsidian Import Service (`lib/data/services/obsidian_import_service.dart`)
Reverse of the export: walks an Obsidian vault and reconstructs the task tree, preserving timelines from `timeline.txt` files. The walk does not follow symbolic links (`list(followLinks: false)`): a link is neither a note nor a folder and is skipped, so a vault with a link back to an ancestor cannot recurse without bound inside the import transaction.

#### Test Data Generator (`lib/data/services/test_data_generator.dart`)
Generates test datasets for development and debugging.

**Key Methods**:
- `generateTestData()`: Create hierarchical tasks with time records
- `clearAllData()`: Remove all data from the database

**Features**:
- Configurable depth, breadth, and time record generation
- Realistic task titles and HTML content
- Random time records spanning the last 30 days

#### Secure Storage Service (`lib/data/services/secure_storage_service.dart`)
Manages secure storage of sensitive data using platform-specific keychains.

**Key Methods**:
- `savePassword()` / `getPassword()` / `deletePassword()`: Database password
- `saveServerPassword()` / `getServerPassword()` / `deleteServerPassword()`: Sync server password
- `saveMcpToken()` / `getMcpToken()` / `deleteMcpToken()`: MCP bearer token. Scoped to the app rather than to a database file (unlike the database password), because it is pasted into agent config files by hand and per-database tokens would mean reconfiguring every agent on each database switch
- `hasPassword()`: Check if password is stored

**Platform Backends**:
- **Linux**: Secret Service API (GNOME Keyring / KWallet)
- **macOS**: Keychain Services (legacy file keychain, service `Noo`). All secrets live in **one** item (`secrets`, a JSON map), because macOS keeps an access list per item and an ad-hoc signed app is a new identity after every update — three items meant three prompts at each start after an update, one item means one. Items saved before that are moved in on first read. Releases are signed with a Developer ID, a stable identity, which should remove the last prompt too; `--adhoc` builds still get it
- **Windows**: DPAPI-encrypted JSON file (`flutter_secure_storage.dat`) in Roaming AppData, user-scoped (`CryptProtectData`). Legacy Windows Credential Manager entries are auto-migrated on first read. (Changed in flutter_secure_storage v9+/windows v4; older versions used Credential Manager directly.)
- **Android**: EncryptedSharedPreferences / Keystore
- **iOS**: Keychain Services

#### Sync Crypto (`lib/data/services/sync_crypto.dart`)
Handles encryption/decryption for sync payloads.

**Algorithm**: AES-256-GCM (authenticated encryption)

**Key Derivation**:
```
sync_key = HKDF-SHA256(
    ikm  = database_password (UTF-8),
    salt = username (UTF-8),
    info = "noo-sync-v1",
    len  = 32 bytes
)
```

**Per-blob Format**: `nonce (12 bytes) || ciphertext || GCM tag (16 bytes)`
- AAD (additional authenticated data) = device_id (prevents blob misattribution)

**Key Methods**:
- `deriveKey(password, username)`: Derive sync key from DB password
- `encrypt(plaintext, aad)`: Encrypt with random nonce
- `decrypt(data, aad)`: Decrypt and verify authenticity

#### Sync API Client (`lib/data/services/sync_api_client.dart`)
HTTP client for the sync relay server.

**Key Methods**:
- `register(username, password)`: Create server account
- `login(username, password, deviceName, platform)`: Authenticate and obtain JWT tokens
- `uploadChange(encryptedBlob)`: Push encrypted blob, returns server-assigned sequence
- `getChangesSince(seq, limit)`: Pull changes (auto-excludes own device)
- `testConnection()`: Health check
- Auto-refreshes access token on 401

#### Sync Change Packager (`lib/data/services/sync_change_packager.dart`)
Packages local history entries into sync packets.

**Key Methods**:
- `coalesce(entries)`: Deduplicate — keep only latest change per entity+field
- `packageChanges(entries, deviceId)`: Resolve full current values from DB and build SyncPacket
- `compress(json)` / `decompress(data)`: gzip compression

**Pipeline**: `coalesce → resolve full values → JSON → gzip → encrypt → upload`

#### Sync Service (`lib/data/services/sync_service.dart`)
Main sync orchestrator.

**Key Methods**:
- `performSync()`: Full push+pull cycle
- `pushLocalChanges()`: Package and upload local changes since last sync
- `pullAndApplyRemoteChanges()`: Fetch, decrypt, and apply remote changes

**Conflict Resolution**: Last-Writer-Wins at field level (per entity+field). Special cases:
- **Tree structure**: Cycle detection before applying parent changes (falls back to root)
- **Deletions**: Deletion wins over modification
- **Conflict copies** (docs/P2P_SYNC.md §8.3): when a *concurrent* edit to a task's title/content (or a deletion racing such an edit) would silently discard user text under LWW, the losing value is preserved as a new sibling task titled `… (conflict <date time>)`. Concurrency is detected causally — each packet carries the sender's applied vector, resolved against the local `sync_push_log` table (own packet counter → max task-history row id packaged) — so an ordinary newer edit made on top of a synced value never produces a copy. Exactly one device creates each copy (the winning value's origin device for edit-vs-edit; the edit's origin device for delete-vs-edit), and it propagates as an ordinary task. For `content`, that device first tries to **merge** the two edits instead (§8.4): each content change carries a `base` — the hash of what its sender last exchanged (`sync_content_bases`) — which the winner looks for in its own history; when its value is that base plus local edits only, `mergeContent` combines them and the merge is written as a new local edit, newer than both. Overlapping edits, a missing base or non-Delta content fall back to the copy. The open editor is covered too: its save (`NooDatabase.saveEditedContent`) checks the stored content against the version the editor loaded, and if a sync or an MCP agent rewrote the note while the editor held unsaved text, the two edits are three-way merged (`core/utils/content_merge.dart`, Quill Delta OT) — only when they overlap, or the content is not Delta JSON, does that version become the conflict copy instead of being overwritten. A note *deleted* underneath the editor is the same race with nothing to merge into: the typed text becomes the conflict copy (the sync cannot make that copy itself — the keystrokes are in no history row when the deletion is applied). Relay and LAN sync both flush the editor before packaging. The panel moves its base to the text being written *before* the write (`_saveTask`, like `_saveCurrentContent`), and leaves its bookkeeping alone when the write lands after the panel has moved to another task — otherwise a flush during an in-flight save produced a conflict copy of the user's own text, and a task switch during one poisoned the new task's base.

---

## Presentation Layer

### State Management with Riverpod

The app uses Riverpod providers for dependency injection and state management.

#### Key Providers (`lib/presentation/providers/providers.dart`)

**Database Providers**:
- `databaseManagerProvider`: Database lifecycle manager
- `databaseProvider`: Current database instance
- `isDatabaseReadyProvider`: Database readiness state
- `currentDatabasePathProvider`: Current DB file path
- `currentDatabaseFileNameProvider`: Current DB filename
- `initialDatabasePathProvider`: Initial DB path on startup

**Task Providers**:
- `taskTreeControllerProvider`: Manages task hierarchy
- `selectedTaskIdProvider`: Currently selected task
- `topLevelTasksProvider`: Root-level tasks
- `childTasksProvider`: Children of specific task
- `taskByIdProvider`: Single task lookup

**Time Tracking Providers**:
- `activeTrackingTaskIdProvider`: Currently tracked task
- `isTrackingProvider`: Whether tracking is active

**Attachment Providers**:
- `attachmentRepositoryProvider`: Attachment repository
- `taskAttachmentsProvider`: Attachments for task
- `attachmentCountProvider`: Attachment count
- `attachmentRefreshProvider`: Refresh trigger
- `attachmentMediaServerProvider`: Loopback HTTP server streaming attachment bytes to the audio player (started on first playback)
- `audioPlaybackProvider`: The single shared audio player — which attachment is loaded, playing state, position/duration

**Audio Device Providers** (`lib/presentation/providers/audio_device_provider.dart`):
- `audioDeviceSourceProvider`: How devices are enumerated. The real one brings the `voice_audio` engine up (everything there throws until `initialize` has run) but opens no stream; tests override it, which is what lets the Preferences device rows be exercised with no native library
- `microphoneDevicesProvider` / `speakerDevicesProvider`: What the platform currently reports. `FutureProvider`s because the answer expires — `refreshAudioDevices(ref)` re-scans and invalidates both. Hot-plug is only reported on Windows, so Refresh is the only way a headset plugged in after the dialog opened appears
- `selectedMicrophone(ref)` / `selectedSpeaker(ref)`: The stored *name* resolved to a device at the moment of use, never held. A name that no longer matches resolves to null, which is `voice_audio`'s own word for the system default

**Audio Check Providers** (`lib/presentation/providers/audio_check_provider.dart`):
- `memoPlayerProvider`: `MemoPlayer` — plays a clip from its bytes and completes when it has finished. A seam distinct from `audioPlaybackProvider` because the self-test has to *wait* for playback, and because a widget test must not open a speaker
- `modelDownloadProvider` (`model_download_provider.dart`): The speech model download the user asked for — how far, how the last one ended. A `Notifier`, so it outlives the Voice memos tab (a `TabBarView` page, disposed on every switch) and the Preferences dialog itself; the row draws from it and the service refuses a second download of the same model anyway
- `audioCheckProvider`: The Preferences self-test. Carries `TranscriptionProgress` while transcribing, so the panel shows a bar and a percentage. Records (capped at 15 s), plays back, transcribes, and reports a stage. Refuses while `voiceMemoProvider.isBusy` — there is one microphone, and stealing it would cost the user the note they were dictating. Everything after capture *reports* rather than fails: no model selected, model not downloaded and no speech found are all outcomes of a run whose recording and playback worked

**History Providers**:
- `historyServiceProvider`: History service for change tracking and sync

**Secure Storage Providers**:
- `secureStorageServiceProvider`: Secure storage for sensitive data (passwords)

**Sync Providers** (`lib/presentation/providers/sync_provider.dart`):
- `syncConfigProvider`: Sync configuration derived from settings
- `syncCryptoProvider`: AES-256-GCM crypto service
- `syncApiClientProvider`: HTTP client for sync server (null if not configured)
- `syncServiceProvider`: Main sync orchestrator (null if not configured)
- `syncStatusProvider`: Current sync status (disabled/unknown/idle/syncing/error/pendingChanges/incomingChanges). After a run, `_runSync` sets `error` not only for a failed run but for a successful one whose own stream did not fully reach the relay or went up without one of this device's attachments (`SyncResult.ownStreamBlocked` / `warning`) — "synced" must not be shown while something of this device's is only here. The whole run is inside one try/finally, so the status can never be left on `syncing` by a database swapped mid-run. `incomingChanges` (blue `cloud_download` icon) comes from `checkIncomingChanges`, which compares the relay's vector with ours without syncing (`SyncService.checkRelay`); the pending-changes watcher leaves it alone, and the next sync clears it. When that check finds nothing incoming it still settles the icon: `pendingChanges` (orange) if this device has unpackaged edits or packets of its own stream the relay lacks, otherwise `idle` (green) — nothing waiting in either direction is as good an answer as a sync that moved nothing, so the icon no longer stays on grey `unknown`
- `lastSyncTimeProvider`: Last successful sync timestamp

**MCP Providers** (`lib/presentation/providers/mcp_provider.dart`):
- `mcpConfigProvider`: The MCP preferences the server reacts to, as one `Equatable` value. Equality matters: settings are rewritten on every preference edit, and a config without `==` would report a change each time the user nudged the font size — which for a *fixed* port means a rebind that intermittently fails on a socket still in TIME_WAIT. `SyncConfig` is `Equatable` for the same reason: `syncConfigProvider` derives it from the whole settings object, and without equality every preference edit closed the relay client, restarted the auto-sync timer and tore down an open P2P session.
- `mcpServerProvider`: The one long-lived `McpServer` for the process, bridged from `ChangeNotifier` the way `DatabaseManagerNotifier` is. Deliberately not rebuilt per database swap — `ref.onDispose` does not await the Future that closes the socket, so a replacement would race the old one for the port
- `mcpServerListenerProvider`: Pushes config into the server and refreshes tree/editor/timeline after an agent write, the same three refreshes `lanSyncListenerProvider` does. **Lazily initialized — `MainScreen` must `watch` it**, or the server never starts
- `mcpExcludedBranchesProvider`: The hidden branches of the open database, each with its ancestor path, for the summary the MCP tab shows above its Choose… button. `autoDispose` so re-opening preferences re-reads, and invalidated when the picker reports a change

**Settings Providers** (`lib/presentation/providers/settings_provider.dart`):
- `themeModeProvider`: Light/dark theme preference
- `settingsProvider`: Full application settings including:
  - `themeMode`: Light/dark/system theme
  - `uiStyle`: `UiStyle.modern` (default) or `classic`, stored by enum name; an unknown name reads back as modern. Honoured on desktops only (`app.dart` builds Modern elsewhere)
  - `accentColor`: `AccentColor` preset, stored by name; default and fallback `teal`, the colour the app always had
  - `useSystemTitleBar`: Windows/Linux, keep the native title bar and frame (default false). Applied live
  - `lastDatabasePath`: Last opened database
  - `showSeconds`: Time display format
  - `timeTrackingEnabled`: whether time tracking is offered at all (see *Time Tracking*)
  - `autoSaveIntervalSeconds`: Auto-save interval
  - `rememberPassword`: Enable password storage in system keychain
  - `syncEnabled`: Whether sync is active
  - `syncServerUrl`: Relay server URL. A key never written reads as `AppSettings.kDefaultRelayUrl` (`https://noo.lab517.io`); a URL the user cleared is stored as `''` and stays empty (P2P-only)
  - `syncUsername`: Server account username
  - `syncDeviceId`: Auto-generated device UUID
  - `syncDeviceName`: Human-readable device name
  - `syncCheckOnStart`: when the database opens and `syncOnStart` is off, ask the relay whether other devices have sent changes (`SyncService.countIncomingPackets` — vector against vector, own stream excluded, nothing downloaded) and show `SyncStatus.incomingChanges` on the sync icon — or, when nothing is incoming, green *Synced* / orange *Pending changes*. Default true; silent on failure; a sync overlapping the check discards its answer. Every check leaves a run in the Sync Log (trigger `check`, one `incoming-count` event with the answer, or `failed` with the error), because from the toolbar a check that never ran, one that failed and one that found nothing all look the same
  - `fontFamily`: Editor font family. Default `AppSettings.kDefaultFontFamily` (Source Sans 3) when the key was never written; stored empty for an explicit "System default", which reads back as null
  - `fontSize`: Editor font size in points, clamped [8, 48], default 14
  - `fontBold`: Whether editor text is rendered bold
  - `fontItalic`: Whether editor text is rendered italic
  - `treeFontFamily` / `treeFontSize` / `treeFontBold` / `treeFontItalic`: the tree's own font. A key that was never written falls back to the editor's value (the migration from the single content font); an empty `treeFontFamily` is an explicit "System default", not "unset"
  - `monospaceFontsOnly`: narrow the editor toolbar's Font menu to the bundled fixed-width families (default false)
  - `editorWordWrap`: whether long lines in the note editor wrap (default true). Off, they run on and the note scrolls sideways (the fork's `wrapLines`). Preferences → Editor → Word wrap, the editor's context menu (*Turn word wrap off/on*, offered with or without a selection and on a read-only note) and a `wrap_text` toggle in the desktop status bar while a task is selected. A view setting: the note itself is untouched
  - `editorFloatingActions`: float Attach file and Record voice memo buttons over the note (default true); the toolbar and status bar keep their own buttons either way
  - `editorToolbarHidden`: the editor toolbar buttons the user has unticked (`Set<EditorToolbarButton>`, stored as a list of enum names; default empty = every button shown)
  - `chromeFontFamily`: UI chrome font family, same default and same empty-for-null convention as `fontFamily` (null = theme default)
  - `chromeFontScale`: UI chrome size scale factor, clamped [0.8, 1.5], default 1.0
  - `tableSeparator`: what Format as table splits columns on (`TableSeparator`, stored by enum name; default and fallback `colon`)
  - `tableFixedWidth`: Format as table pads with spaces and sets the rows in a fixed-width font (default false: the text keeps its font and the gaps between columns are drawn wider — `noo-gap`)
  - `pasteFormatting`: what happens to the formatting on pasted text — `keep` (default), `stripStyling` (drop colour/background/font/size), `plainText`. Stored by enum name, and an unrecognised name reads back as `keep`
  - `pasteFontFamily`: the family text pasted — or, on Android, shared — from another app is forced into, on top of `pasteFormatting` (null, stored as `''` = leave it alone)
  - `voiceMemoModel` / `voiceMemoTranscribe` / `voiceMemoLanguage`: `tinyAsr` (also when never chosen) or `none`, whether a new memo is transcribed once stored, and the language code (`auto` has it detected)
  - `voiceMemoInputDevice` / `voiceMemoOutputDevice`: microphone and speaker, stored **by name** (empty = system default). Not by index: `voice_audio` indices are only meaningful within the enumeration they came from
  - `mcpEnabled`: Whether the MCP server serves local agents (default false)
  - `mcpPort`: Loopback port for the MCP server, clamped [1024, 65535], default 8737
  - `mcpReadOnly`: Withhold the MCP write tools (default false)
  - `mcpToken`: MCP bearer token. Keychain-only — it has no SharedPreferences key, like `syncPassword`, and `restorePreferences` rolls it back through the keychain so Regenerate-then-Cancel restores the agents' old token

> Every user-facing preference must also be written back in `SettingsNotifier.restorePreferences`. The dialog applies edits live, so Cancel replays the whole snapshot to memory *and* disk; a setting missing from that method rolls back in memory and stays written on disk, and nothing fails loudly when it does. Two fields are deliberately *not* restored: `lastDatabasePath`, and `syncDeviceId` — the device's sync identity, written only when sync is first enabled and by **Reset device identity**. Restoring it would undo the reset on Cancel/Esc (the contested packets are already gone, so the next sync would republish under the forked id).

### Main Screens

#### Welcome Screen (`lib/presentation/screens/welcome_screen.dart`)
First-run screen that lets the user pick where their database lives before any password dialog appears. Calls back with an absolute path; the caller routes to create-new vs open-existing flows. Under the options a hint tells a user with a database on another device to create a new one with the same password and sync with the same user name — the keys derive from those two, so nothing has to be copied.

#### Startup Screen (`lib/presentation/screens/startup_screen.dart`)
- Database initialization
- Password entry for encrypted databases
- Auto-fill password from secure storage (when enabled)
- Database path selection (delegates to `WelcomeScreen` on first run)
- Loading states

#### Main Screen (`lib/presentation/screens/main_screen.dart`)
- Primary application interface
- Three-panel layout:
  - Task tree (left)
  - Task editor (center)
  - Attachments/info (right)
- Menu bar integration
- Time tracking controls
- Sync status indicator in toolbar (cloud icons: disabled/synced/syncing/error/pending)

### Localization (`lib/l10n/`)

Every user-visible string is a message in `app_en.arb` (1000+), read through the generated `AppLocalizations`. Add a string there first — key prefixed by area (`app…` shell/menus/screens, `prefs…`, `sync…`, `trace…` Sync Log, `editor…`/`tree…`/`search…`, `attach…`/`voice…`/`time…`, `common…` shared words), with an `@key` description when the context is not obvious — then add it to **every** `app_<code>.arb`. `test/l10n/arb_consistency_test.dart` fails on a message missing from a translation, an unknown key, or a translation whose `{placeholders}` differ from English; gen-l10n would otherwise fall back to English silently.

- **Two ways in** (`lib/l10n/l10n.dart`): `context.l10n` in widgets — it falls back to English when the tree has no `AppLocalizations`, so a widget test's bare `MaterialApp` still renders, and tests keep finding widgets by their English text — and `appL10n` where there is no `BuildContext`: an exception's `toString()` that the sync status shows, provider status lines, enum `label` getters in `core/constants`, and the macOS menu bar (built above the navigator). `NooApp`'s `MaterialApp.builder` keeps `appL10n` and `Intl.defaultLocale` on the locale `MaterialApp` resolved (`updateAppLocale`).
- **Counts are ICU plurals**, never a number glued to a word: Russian needs one/few/many. A few messages keep an `other`-only English form because the English always printed the plural ("Exported 1 tasks") — translators add the forms their language needs.
- **Not translated, because it is data rather than interface**: anything written into the outline or synced (the conflict copy's `(conflict …)` title, pasted-image and voice-memo file names), the Obsidian export, the time report's CSV header and values (the Markdown report formats *do* follow the interface language — `TimeReportService(db, l10n:)`, English when none is given — with dates and times kept ISO), MCP tool descriptions and errors (agents read them), the Sync Log's stored codes (the dialog maps them to labels for display, and search still runs on the stored text), log lines and release notes. Language names are endonyms (`kAppLanguages`, `kTranscriptionLanguages`).
- **Platforms**: macOS reports the user's language only for those listed in `CFBundleLocalizations` (`macos/Runner/Info.plist`); Android 13+ offers the per-app language from `res/xml/locales_config.xml`. Both lists must follow `kAppLanguages`.
- **Fonts**: the bundled faces cover Latin, Turkish and Cyrillic (Inconsolata has no Cyrillic); none carries CJK, so Chinese and Japanese come from the system's fonts — present on Windows, macOS and Android; on Linux they need e.g. Noto Sans CJK installed. When the interface resolves to Chinese or Japanese on Linux, `CjkFontNotice` (`presentation/widgets/cjk_font_notice.dart`, in `MaterialApp.builder`) asks fontconfig (`fc-list :lang=zh-cn|ja`, `platform/cjk_fonts.dart`) whether any face covers it and, if none does, warns — in English, since the translated text would be boxes — with the install command for the distribution (`/etc/os-release`), *Switch to English*, and *Don't show this again* (`cjk_font_warning_dismissed`, a plain SharedPreferences key outside `AppSettings`, so the Preferences dialog's Cancel cannot bring it back). No `fc-list`, or any other platform, says nothing. Text is laid out with the UI locale, which is what picks Japanese rather than Chinese glyph forms for shared ideographs.
- **Durations** go through `formatDurationShort` (`l10n.dart`): the split `DurationFormatter.formatHuman` makes (hours and minutes, or seconds under a minute) in the language's short units — `2h 30m`, `2 ч 30 мин`, `2時間30分`. `formatHuman` itself is English only and no longer reaches the UI or the report.
- **Text handling that follows from the languages**: search folds case with `foldCase` (`core/utils/fold_case.dart` — Turkish `ı`/`I`), and the database search folds non-ASCII tokens through the `noo_fold` SQL function (`data/database/sql_functions.dart`, registered on every connection), since SQLite's `LIKE` ignores case for ASCII only — `привет` did not find `Привет`. Format as table's fixed-width mode pads by display columns (`core/utils/text_width.dart`): a CJK character is two.

### Key Widgets

#### Task Tree Panel (`lib/presentation/widgets/task_tree/`)
- `TaskTreePanel`: Container widget
- `TaskTreeController`: State and operations
- `TreeNode`: Individual task node rendering
- Features:
  - Drag-and-drop reordering
  - Step moves from the row's context menu and the keyboard (`TaskMove`, `TaskTreeController.move`): **Move up / Move down** swap with a sibling, **Move to parent level** puts the task right after its parent, **Move under previous** makes it the last child of the sibling above (and expands that sibling). Shortcuts are Alt+Shift+↑/↓/←/→ on Windows/Linux and ⌃⌘+arrows on macOS (`treeMoveActivator`), bound in `MainScreen` and routed to the panel through `taskMoveProvider` so the moved row is scrolled back into view. They act on the selected task and fire while the note editor has focus — Alt+Shift+arrows is why: every other modifier combination of the arrows is text navigation the editor needs, and on Windows/Linux this one only duplicates Shift/Ctrl+Shift+Home/End. Entries that would do nothing are disabled rather than hidden
  - Expansion survives moves: nodes are replaced whenever their task changes and the tree controller keys expansion by identity, so `_supersede` carries it to the new instance — otherwise moving an expanded node, or renumbering the siblings it displaced, collapsed them
  - Expand/collapse nodes
  - Add/delete tasks
  - Time tracking from the row's context menu: **Start tracking / Stop tracking** on every row, **Timeline...** only on a row whose task has time records (`NooDatabase.hasTimeRecords`, asked before the menu opens). Both act on the row right-clicked, not the selected task — the same `toggleTracking` and `AppMenuBar.showTimelineFor` the status bar and Tools menu use
  - Keyboard navigation
  - Selection management
  - A `visibility_off` badge on a branch hidden from AI agents. Read-only here — the picking is in Preferences → MCP, because a per-task command would sit in the menu the user opens twenty times a day to rename something. The badge marks the branch root only: its descendants are hidden by inheritance and carry no flag of their own

#### Task Editor Panel (`lib/presentation/widgets/task_editor/`)
- `TaskEditorPanel`: Container widget
- `QuillEditorWrapper`: Rich text editor integration
- Features:
  - Delta JSON content editing (legacy HTML rows converted on load)
  - **An edit undone is no edit**: text typed back to what is saved (by hand or Ctrl+Z) clears the modified flag and cancels the pending auto-save — compared with `editorCanonicalContent(saved)`, the saved text as the editor would report it, since stored content need not be in the editor's form. Edits undone *across* auto-saves leave history rows, and those are dropped from the sync instead: `SyncChangePackager.withoutUndoneEdits` leaves out a note's content rows when its content still hashes to its sync content base (the content last exchanged), `hasPendingLocalChanges` / `pendingLocalChanges` apply the same filter so the indicator goes back, and a push of nothing but such rows advances the watermarks without a packet. Content only — no other field records what was last exchanged — and never for a note created since the last push. On the receiving side, a content change that loses last-writer-wins to those later, empty rows is taken anyway when this device holds exactly the version it was made on and has no change of its own (`_isEditOnUnchangedContent`)
  - Auto-save on changes. Switching tasks keeps the previous document on screen while the next one loads, but **frozen** (`QuillEditorWrapper.frozen`): keystrokes made in that window would land in the old document and be wiped, unsaved, when the new one arrived. In-flight saves are tracked in a map shared by every panel instance, so a panel torn down and rebuilt at once (layout threshold, task screen reopened) cannot read the database before the save its predecessor fired from `dispose` has landed
  - Title editing
  - Toolbar with formatting options
  - Undo/redo support
  - Inline images (insert, paste, resize, replace, remove)
  - On a phone (`isCompactLayout`) the toolbar sits *under* the text, so the keyboard inset puts it on top of the soft keyboard, and shows only while the editor has focus or a route a toolbar button opened is on top. It is hidden with `Visibility(maintainState: true)`, not removed: a dropdown awaits its menu and applies the pick afterwards, which a disposed State cannot do. `TaskEditorScreen` drops its tab bar while the keyboard is up on the Notes tab
  - **Floating buttons** (`editor_floating_actions.dart`, Preferences → Editor → Floating buttons, on by default): Attach file and Record voice memo in the note's bottom-right corner, stacked over the editor, which pads its last line clear of them. They run the same code as the toolbar mic and the status bar's `+` — additions, not replacements, so turning them off leaves the classic layout exactly as it was. Why: on a phone the toolbar is only on screen while the note has focus, and on a desktop `+` only appears once the attachments section is open. Attach opens that section afterwards (a desktop) or offers *Show* → the Files tab (`TaskEditorScreen.showFiles`, a phone); a **long-press** on Attach adds nothing and only shows the attachments — toggling the section on a desktop, switching to the Files tab on a phone. While recording the mic is a red stop button with the clock; a **long-press** records one memo without transcribing it, whatever the preference says (`VoiceMemoNotifier.start(transcribe: false)`). Hidden on a read-only or frozen note
  - Context menu (anchored at the pointer) adds **Remove formatting** and **Format as table** to quill's Cut/Copy/Paste (`editor_commands.dart`). Format as table lines up the columns of the selected lines — split on the chosen `TableSeparator`, never inside a URL or quotes — by widening the one space between them (`noo-gap`, measured in the editor's layout), or, with *Tables in a fixed-width font* on, by padding with spaces and setting those lines in a bundled fixed-width font (`monospaceFontFor`); lines without a separator, headings ending in one, and lines holding an embed are left alone
  - `WordNavigationActions` (`word_navigation_actions.dart`) overrides quill's next-word intents (Ctrl+Right, Ctrl+Shift+Right, Ctrl+Delete) only when nothing but whitespace follows the caret: quill resolves that position against the first line and jumps the caret backwards (Ctrl+Delete threw a `RangeError`). Everything else is delegated back to quill via `callingAction`

##### Inline images
Images are **not** embedded in the content. The bytes go into the `file` table — the same store the attachments panel lists — and the Delta holds only a reference:

```json
{"insert": {"image": "noo-attachment://<attachment worldId>"}}
```

That keeps `tasks.content` small: it is diffed into history on every keystroke, searched with LIKE, and pushed whole in every sync packet. The bytes ride the attachment sync path instead, which transfers each image once, only when it changes. The reference is the attachment's **worldId**, not its row id, because row ids are device-local.

- `attachment_uri.dart` (`core/utils/`): the reference scheme, plus reference extraction from stored content.
- `AttachmentImageEmbedBuilder` (`attachment_image_embed.dart`): renders the embed and owns the click menu (resize / replace / save as / remove / delete) and the resize dialog. Also renders `data:`, `http(s)` and file-path sources so content imported from HTML is not blank.
- `AttachmentImage` (`widgets/attachments/attachment_image_provider.dart` — it lives with the attachments feature because the panel's thumbnails use it too): `ImageProvider` reading the BLOB, so the decoded frame is shared through Flutter's image cache. `attachmentImageFor(ref, worldId)` is the usual way to build one; call `AttachmentImage.evictWorldId` after replacing an attachment's bytes.
- `attachment_image_ops.dart`: insert / replace / remove / delete / save, and the display width helpers.

Display size is stored in the embed's `style` attribute (`width: 240px`). It cannot be a `width` attribute: `ResolveImageFormatRule` is the only rule flutter_quill has for formatting an embed, and it matches `style` alone.

Images arrive three ways: the toolbar button, the embed menu's *Replace*, and **Ctrl+V**. Paste is handled by the app rather than flutter_quill — its built-in image paste goes through `quill_native_bridge`, whose Windows implementation does not read clipboard images and which has no Linux implementation at all (the version that fixes this needs win32 ^6, ruled out by the `file_picker` pin). Instead `QuillClipboardConfig.onClipboardPaste` runs first and claims the paste only when an image is there:

- `clipboard_image.dart` reads the clipboard through `package:pasteboard` and normalises it. macOS and Linux hand over PNG; **Windows hands over an uncompressed BMP** (~8 MB for a 1080p screenshot), so anything that is not already a PNG is re-encoded through Skia — that would otherwise be the size stored, diffed into history and pushed through sync.
- Text on the clipboard wins: a copied selection carries both, and turning an ordinary text paste into an image would be worse than the reverse. Copying an image alone leaves no text, so screenshots still paste.
- Image *files* copied in a file manager paste as images too; other file types fall through to the normal paste.

Deleting an image from the text removes only the embed; "Delete image" also soft-deletes the attachment, but not while another embed in the same document still references it, and not when the attachment belongs to another task — an embed copied from task A into task B still names A's attachment, and a command run in B must not reach into A's files. `deleteImage` reports which of these happened (`ImageDeleteOutcome`), and the embed shows a snack bar for the other-task case since the menu promised to delete the file. The reverse direction is guarded too: the attachments panel refuses to delete an attachment the owning task's note still shows (`attachmentRefsInContent`, after flushing the editor so the check reads the text on screen rather than the last auto-save), and points at the image's own menu instead.

##### Links between notes

Typing `[[` in a note opens a list of the other tasks at the caret, narrowed by what is typed after the brackets; Enter, Tab or a tap replaces `[[query` (and a `]]` typed ahead) with the task's title as a link to it. The reference is quill's ordinary `link` attribute, not an embed:

```json
{"insert": "Quarterly report", "attributes": {"link": "noo-task://<task worldId>"}}
```

- **A link attribute, not an embed**, because search, the Obsidian export and the MCP tools read plain text and drop embeds. The price is that the text is a *copy* of the title: a rename leaves the link working and the text as it was. The **worldId**, as with `noo-attachment://`, because row ids are device-local.
- `core/utils/task_link.dart`: the scheme, `taskLinkTriggerAt` (the `[[query` the caret stands at the end of — same line, no `]` between, an embed ends the scan, queries past 80 characters are ordinary text) and `rankTaskLinkTargets` (title prefix, then word start, then anywhere; outline order within each).
- `TaskLinkPicker` (`task_editor/task_link_picker.dart`): the list. An `OverlayEntry` positioned at the caret (under it, or over the line when there is no room), never a route and never focused — the keys (Up/Down/PageUp/PageDown/Enter/Tab/Escape) reach it first through `onKeyPressed`, so the caret stays in the note, and on a phone the rows are tapped. It sits in a `TextFieldTapRegion` so a tap in it is not a tap outside the editor. Rows show the ancestor path, which is what tells same-titled tasks apart; the note being written is not offered.
- **It opens only on a typed change** (`DocChange.source == local`): a caret walked into brackets already in the text opens nothing. Escape dismisses it for that `[[`; a query nothing matches hides it but stays armed, so a backspace brings it back. Titles come from `getTaskOutline()` (no note bodies), read once per opening.
- **Opening** goes through `QuillEditorConfig.onLaunchUrl` (`_openLink`), with the scheme in `customLinkPrefixes` — without it quill puts `https://` in front. Quill decides the gesture: Ctrl+click on a desktop, long-press → Open on a phone, a plain tap in a read-only note. The target is revealed in the tree and selected, the same path a search result takes; a deleted or not-yet-synced target answers with a snack bar. Other links are launched as quill would have.
- **Obsidian**: the export writes a task link as a wikilink to the target's note — `[[Name]]` when one note in the vault has that name, `[[Folder/Name]]` otherwise, with `|text` when the link's text differs — which is why the exporter decides every file name before it writes the first note (`_planNames`): the target may be a task the walk has not reached. A target not in the export leaves plain text; a name holding `#`, `^`, `[`, `]` or `|` keeps `[text](noo-task://…)`. The importer scans the vault first and assigns each note's worldId up front (`_scanNotes`), so `[[target]]`, `[[target|text]]` and `[[path/target#heading]]` resolve — Obsidian's way: case-insensitive, full path first, else the shortest path ending in the target — to links at the tasks being created; an `![[embed]]` and a link naming no note stay as text. See `EXPORT_FORMAT.md`

##### Pasted formatting

Rich text copied out of a browser or an office suite reaches the editor as HTML, which flutter_quill converts to a Delta carrying the source page's colours, fonts and sizes. Those rarely suit the note it lands in, and a colour picked for a white page can be unreadable against the dark theme — so `Preferences → Behavior → Editor → Paste` decides how much survives (`AppSettings.pasteFormatting`):

- **Keep formatting** — flutter_quill's own behaviour.
- **Remove colours and fonts** — `stripAppearanceAttributes` in `paste_formatting.dart` drops the `color`, `background`, `font` and `size` attributes through `QuillClipboardConfig.onRichTextPaste`, leaving emphasis, links, lists, headers and embeds (with their display width) alone.
- **Plain text only** — `onClipboardPaste` claims the paste and inserts `Clipboard.kTextPlain` itself, which then picks up the styling of the text it lands in (quill's `PreserveInlineStylesRule`).

**Pasted font** (`AppSettings.pasteFontFamily`, off by default) is a separate choice beneath it: a family every paste *from another app* is set in, whichever mode is on and Ctrl+Shift+V included. Rich text gets it in `onRichTextPaste`; plain text right after the insertion (`setPastedFont`), merged into the same undo step. Text copied in a note is left alone — recognised the way quill does, by the clipboard text matching its remembered copy — and so are inline code and code-block lines (`fontChange`), which have a fixed-width font of their own. Text arriving through the Android share sheet is set in it too (`appendToContent(fontFamily:)`, called from `receiveShare`), the note's existing text untouched.

**Ctrl+Shift+V** pastes plain text whatever the preference says, handled in `onKeyPressed` — nothing else binds that combination, and the paste is started rather than awaited because key handling is synchronous.

The preference is read (not watched) at paste time: the controller's clipboard config is built once in `initState`, so a preference changed since then would otherwise not take effect until the editor was rebuilt. Note that `onRichTextPaste` only fires for content coming from *another* app — an internal copy pastes its own Delta straight through — so a copy within the editor keeps its formatting in every mode but plain-text.

##### A failing clipboard probe must not eat the paste

`QuillController.clipboardPaste()` tries the richest thing on the clipboard first — HTML, an HTML file, a Markdown file, an image — and only if none of them answered does it fall back to `Clipboard.getData` and insert the plain text. **That chain has no error handling.** An exception from any probe escapes `clipboardPaste()`, past the fallback that never ran, and out through the editor's `pasteText` as an unhandled async error. What the user sees is a Paste entry that is enabled and a Ctrl+V that does nothing — *and only for plain text*, because rich content is answered before the failing probe is reached.

The probes reach the platform, which is where they fail. Every failure branch of `quill_native_bridge_windows`'s `getClipboardHtml` — the clipboard already open in another process, `RegisterClipboardFormat` reporting a stale `GetLastError`, `GlobalLock` refusing — is an `assert(false, …)`, so it **throws in a debug or profile build and returns null in release**. Under `flutter test` there is no implementation registered at all and `isSupported` throws `UnimplementedError`.

`ResilientClipboardService` (`task_editor/resilient_clipboard_service.dart`) wraps quill's own service and turns any throw into null, installed over `ClipboardServiceProvider` from `main()` before any editor exists. A clipboard that will not say what rich content it holds means there is none this app can use, which is what null already means to every caller. Nothing below it changes: an internal copy still restores its own formatting through the same plain-text branch, and external HTML still arrives rich. Each broken probe is logged once per run in debug builds — the log is the only thing that distinguishes a paste that lost its formatting from one that never happened.

Deliberately at the service, not at `onClipboardPaste`: quill calls the service for every paste however it was triggered — Ctrl+V, Shift+Insert, the context menu — so guarding there covers all of them at one point instead of re-implementing the paste behind each entry.

Toolbar-side, the same attributes are settable: font family (`kEditorFontFamilies`) and size (`kEditorFontSizes`, both in `core/constants/fonts.dart`), text and highlight colour, and clear-formatting for content pasted before the preference was set. The Font and Size buttons are the app's own (`editor_font_buttons.dart`, through quill's `childBuilder`, whose builder must be untyped — quill casts it to `(dynamic, dynamic) => Widget`) so that they name what the text is actually drawn in: the attribute under the caret, whatever its value, or else the content font from Preferences — for Size, a heading line's own size first, all read from the editor's `DefaultStyles`. quill's read "Font" and "Size" for anything not set on the text itself, which is most text. The Font menu is **grouped by kind** (`kEditorFontGroups`: Sans Serif / Serif / Monospace, a submenu each — a flat list was half console fonts and read as "monospace only"), with the **recently used** families on top (`recentEditorFontsProvider`, SharedPreferences `editor_recent_fonts`, five at most, outside `AppSettings` so the Preferences dialog's Cancel does not roll it back) and Clear at the bottom; with *Monospace fonts only* on there is one kind left, so its families are listed directly. **Neither dropdown may be given a `width`** — that switches its label to an `Expanded` inside a `Row`, and the single-row toolbar lays out unbounded, which asserts.

#### Search Dialog (`lib/presentation/widgets/search/search_dialog.dart`)
`showSearchDialog` — View → Find..., the find shortcut, the phone app bar's search button — opens a modal dialog centred horizontally over the main screen (a full-screen dialog on a phone). Debounced text input searches across task titles and rich-text content, and the matches, with context snippets (plaintext extracted via `extractPlaintext` in `core/utils/content_utils.dart`), are listed in the dialog. Up/Down/PageUp/PageDown move the highlight, Enter or a click opens that task — revealed in the tree and selected, or on a phone pushed full-screen — and closes the dialog. Revealing goes through `taskRevealProvider`, published by the mounted tree panel: it expands the path **without animating** and scrolls the row into view the way a move does. `TaskTreeController.revealNode` alone only expands, and `SliverAnimatedTree` keeps an expanding node's subtree out of the list until its animation completes — which never happens for an ancestor row the lazy list has not built, so a match under a branch below the fold stayed hidden (`test/widgets/task_tree_reveal_test.dart`). The note opens **at the match**: the dialog leaves an `EditorRevealRequest` (`editorRevealProvider`) and `QuillEditorWrapper` carries it out once that task's document is on screen and not frozen — selecting the first occurrence (`findTextMatch`, case-insensitive, offsets into the document's own text) and focusing the editor — then clears it. The match's line is put in the **vertical middle** of the editor (`centerSelection`, `task_editor/search_hint.dart`), by a jump rather than an animation: quill reveals the caret on its own once the focus request lands, a frame or two later, and an animation still under way then reads to it as a caret off screen, which it answers with a minimal scroll to the bottom edge. A **hint** (`SearchHintPainter`) then marks the match for ~2 s — a rounded frame that closes in on the text and fades — painted over the editor, never into the document (a highlight attribute would be an edit, saved and synced), re-measured every frame so it follows a scroll, and dropped at the first edit; a title-only match leaves the caret at the top, and a request not carried out within 5 s is dropped so it cannot select text the next time that task is opened. Text is sized from the user's fonts, not the theme's body sizes: the query and snippets in the editor font, the titles in the tree font. Its top edge is fixed rather than vertically centred, so the field does not jump as the list grows and shrinks. The last query is kept in `searchQueryProvider` and comes back selected the next time, so typing replaces it. A second open while it is up is ignored, the find shortcut inside it closes it, and a database lock, swap or close closes it too.

#### Attachments Panel (`lib/presentation/widgets/attachments/`)
- File list for the selected task; files are added from the status bar's add button (the panel has no header row) or the empty-state button
- Export / rename / delete from each row's menu; tapping a non-image row exports it
- File-type icons per extension
- In-place previews: image thumbnail + expandable preview (tapping an image row opens it), audio transport controls

##### In-place playback
Attachment bytes live in the encrypted database, but media players want a path or a URL. Rather than writing decrypted media to a temp file — the one thing the app otherwise never does outside an explicit export — audio is streamed from a loopback HTTP server:

- `AttachmentMediaServer` (`data/services/attachment_media_server.dart`): binds `127.0.0.1` on an ephemeral port, started lazily on first playback via `attachmentMediaServerProvider` and stopped when the database is swapped. Loopback is reachable by any local process, so every URL carries a per-run random token and requests without it get a 403.
- Range requests are served with `NooDatabase.readAttachmentSlice`, which reads through SQL `substr` — package:sqlite3 exposes no incremental BLOB API, and selecting the column would allocate the whole attachment. Playing a 300 MB file therefore costs one chunk of memory, not 300 MB.
- `AudioPlaybackNotifier` (`presentation/providers/attachment_playback_provider.dart`): one shared `AudioPlayer`, so starting a second attachment replaces the first instead of layering over it. Deleting the playing attachment stops it first. The state is keyed on the attachment's **worldId**, not its row id — row ids are reused across databases — and the notifier listens to `databaseProvider` and stops on a swap, since the bytes were streaming from the file that just closed. A failed attempt is not terminal: the error row offers a retry, and `toggle` starts an errored attachment over rather than resuming it.
- The on-demand download dialog (`_downloadNow`) is dismissed by its own route — popped when it is on top, `removeRoute` when something was pushed over it meanwhile — never by a bare `navigator.pop()`, which would take the F5 sync dialog or the close prompt instead and leave the `canPop: false` progress dialog up for good.
- Images need none of this — `AttachmentThumbnail` and `AttachmentImagePreview` render straight from the BLOB through `AttachmentImage`.

Video is not played in place: `video_player` has no Windows/Linux implementation, and the only real option (`media_kit`) bundles libmpv. Video attachments keep the plain file row.

#### Time Tracking Widgets (`lib/presentation/widgets/time_tracking/`)
- Start/stop buttons
- Active timer display
- Time statistics
- Timeline visualization

#### Dialogs
- `PasswordDialog`: Database password entry
- `PreferencesDialog`: Application settings, styled as a classic property sheet (text tabs, titled group boxes, aligned label column, OK/Cancel) using the shared controls in `dialogs/classic_form.dart`. Edits apply live so the theme and fonts preview themselves; Cancel (also Esc or a click outside) restores the settings snapshot taken when the dialog opened, via `SettingsNotifier.restorePreferences`. The free-text fields (the two size spin boxes and the three custom font-family names) commit on Enter, on losing focus, *and* from OK (`_commitTypedValues`) — a value typed into a field that still has focus when OK is clicked would otherwise be discarded with the dialog
- `SyncSettingsDialog`: Sync server configuration (URL, username, password, device name, test connection, register account)
- `AboutDialog`: Application information
- `HistoryViewerDialog`: Change history visualization for debugging
- `TimeReportDialog`: Time report generator with format selector, date range, and copy/save actions
- `SyncProgressDialog`: The running sync. **Hide** closes the dialog and leaves the sync running; **Cancel** calls `SyncService.requestCancel()`, which is checked between packets, pages and attachments (and inside a packet's apply, rolling that packet back), so the run stops at a safe point and the next one resumes from there. Applying yields to the event loop every ~12 ms, so the window stays responsive and a progress bar with an ETA is drawn under the applying stage. Result lists are capped at 200 rows, with a pointer to the full log. **Each row opens onto how the change happened** (`sync_change_list.dart`, shared with Sync P2P): per field, the decision (applied / created / conflict copy / moved to top level…) with both timestamps last-writer-wins compared and a readable value; the packet it travelled in (author device, counter, when written, size, SHA-256 with a copy button); its route (downloaded from the relay and when the relay stored it, directly from or *forwarded by* a LAN peer, already in the store from an earlier exchange — with when and from where, per the log — or, pushed, what the relay said to the upload); and for a file, where its bytes stand. A change from a compaction snapshot shows one line instead of the snapshot's fields. **Show in Sync Log** opens the log on that run, searched for that item. The traces are recorded as changes are applied or packaged (`SyncService._traces`, keyed on the change object, so the change sinks keep their type) and resolved when the report is built — `sync_trace.dart` holds the types
- `P2pSyncDialog`: Tools → Sync P2P... — the LAN sync session. It starts the peer server and discovery (`LanSyncCoordinator.startSession`), syncs with every device that also has it open, lists each one with its state, offers *Sync Again*, and stops both when closed. The lower device id leads each exchange; the other waits 4 s before starting its own. Each peer has **Received from …** and **Sent to …** lists whose rows open like the sync dialog's. *Sent* comes from what the peer server actually handed out (`PeerSyncServer.onServed` → `SyncService.describeServedPackets`), since under a pull-only protocol nothing leaves in this device's own exchange; a packet another device wrote reads as *forwarded*
- **Device names in reports** (`SyncDeviceNames`, a local `properties` entry): filled from the relay's `devices/` list at every relay sync and from the names LAN peers announce — both ways now, since the peer server's `auth/start` answer carries its `device_name` too (advisory, like the caller's). An unknown device shows its short id
- `SyncLogDialog`: Help → Logs → Sync Log... — the persistent sync log (see *Sync Log Tables*), across restarts and every kind of sync
- `AppLogDialog`: Help → Logs → App Log... — the app's own log for this run (`AppLog`, `core/utils/app_log.dart`): every `debugPrint`, framework errors (`FlutterError.onError`) and uncaught asynchronous errors (`PlatformDispatcher.onError`), plus sync failures and database open failures. `AppLog.instance.install()` is the first thing `main` does after the binding, and calls each previous handler, so console output is unchanged. **In memory only** — a ring of 5000 lines, the oldest dropped; nothing goes to disk, since messages can name files and tasks. The dialog follows it live, filters by level and text, and offers Copy, Save... (Share on a phone) and Clear. Listeners are notified a microtask after a line arrives, because lines come from build and layout, where a `setState` would throw
- `UpdateDialog`: Help → Check for Update... (`UpdateService`); wraps and scrolls to fit phone-width screens, and renders the release notes' prose as Markdown (`MarkdownText`, `dialogReleaseNotes`). Install goes through `UpdateService.prepare`, which downloads and verifies for whatever `method` applies; the *ready* stage is "Restart Now" for an AppImage already in place and "Install and Restart" on Windows, where `launchAfterExit` starts the setup program or the `--apply-update` helper after the exit sequence. A prepared update the user walks away from is discarded in `dispose`

#### App Menu Bar (`lib/presentation/widgets/app_menu_bar.dart`)
Desktop menu bar with:
- File (Open..., New Database..., Export to Obsidian..., Import from Obsidian..., Exit)
- View (Find..., Theme)
- Tools (Timeline... [Ctrl+Shift+T], Time Report... [Ctrl+Shift+R], Compact Database... — runs `compactTaskHistoryOldValues` then `VACUUM` behind a modal barrier and reports the space returned to disk; Sync Now [F5], Sync P2P... [Shift+F5]; Preferences... [Ctrl+,])
- Debug (View Change History..., Generate Test Data, Generate Large Dataset, Clear All Data)
- Help (Check for Update..., Logs ▸ Sync Log... (greyed out without a database) / App Log..., About)

On phones the menu actions are reached from the app bar's overflow menu, which includes Sync P2P... and Compact Database..., and the Logs submenu flattened into Sync Log... and App Log... (a popup menu has no submenus); the app bar shows the database name as a small muted line (full name on long-press).

Windows and Linux only. The commands themselves are `static` methods on
`AppMenuBar`, so both menus and the keyboard shortcuts call the same code.

Open and New Database go through `AppMenuBar.prepareDatabaseSwitch` once a
path has been chosen: flush the editor (its debounced save would otherwise
land in — or be lost with — the wrong database), finalize the running
tracking session, clear the selection. It runs before the first
`DatabaseManager.openDatabase` attempt because the manager closes the current
database before it knows a password is needed; a cancelled picker leaves
everything untouched. Exit (`runExitSequence`) flushes the editor first too,
but finalizes the tracking session only *after* the sync-on-exit prompt has
resolved to something other than Cancel — the clock a user chose not to close
the app on must still be running. An active session counts as a pending
change for that prompt, since finalizing it is a local edit.
Choosing Sync there never makes the exit wait on the network: closing the
progress dialog (Hide, Cancel, a click outside) abandons the run and closes,
and so does a run that reports no progress for 30 s (`_exitSyncStallLimit`);
what was not pushed stays pending. The relay client also gives up on a
connection that does not open within 15 s instead of leaving it to the OS's
handshake retries.

#### macOS Menu Bar (`lib/presentation/widgets/macos_menu_bar.dart`)
macOS has one menu bar per app, at the top of the screen, so `AppMenuBar`
returns its child untouched there (`usesPlatformMenuBar`) and `MacosMenuBar`
hands the same commands to the OS as a real `NSMenu` via Flutter's
`PlatformMenuBar`. Differences from the in-window menu, all of them platform
convention:
- An application menu named after the app holds About, Check for Update...,
  Settings..., the Services submenu, Hide/Hide Others/Show All and Quit — the
  items the other platforms keep in Tools and Help. Check for Update... only
  links to the release's disk image; nothing is replaced in place. Quit is a custom item,
  not `PlatformProvidedMenuItemType.quit`, so it runs the same shutdown
  sequence (finalize tracking, sync on exit) as the window's close button.
- A standard **Edit** menu (Undo/Redo, Cut/Copy/Paste, Select All). Its items
  dispatch text-editing intents at the focused widget; the key equivalents are
  claimed by Flutter's own shortcuts before AppKit offers them to the menu, so
  the intents only run for a mouse selection.
- A **Window** menu (Minimize, Zoom, Bring All to Front) and Enter Full Screen
  under View, all platform-provided items.
- A **Help** menu, last, holding only the Logs submenu (Sync Log…, App Log…):
  About and Check for Update… are in the application menu.
- Items that need an open database are disabled while there is none, instead of
  answering with a snack bar after the fact.
- Theme marks the active mode with a `✓` in the label: a platform menu item
  carries no checked state.

It is mounted in `app.dart`'s `MaterialApp.builder`, not around the main
screen, because the system menu bar has to exist for the app's whole life —
including the startup and welcome screens and a window narrow enough to fall
back to the compact layout, none of which mount `AppMenuBar`. Being above the
navigator, its actions take their `BuildContext` from `rootNavigatorKey` when
selected.

Shortcuts follow the platform too (`lib/core/utils/menu_shortcuts.dart`):
`primaryActivator` is Ctrl on Windows/Linux and Cmd on macOS, and Find is
Cmd+Shift+F on macOS against Ctrl+Shift+F elsewhere — the plain key is the
note editor's own find (flutter_quill's `OpenSearchIntent`), and quill's
`Shortcuts` sits inside the editor, nearer the focus than `MainScreen`'s, so
a plain Cmd+F opened the note's find bar instead. Neither menu invokes its own
accelerators — Flutter's `MenuBar` never does, and on macOS the framework
claims the key before the system menu sees it — so `MainScreen`'s
`CallbackShortcuts` remain the thing that actually runs them.

#### Window Title Bar (`lib/presentation/widgets/window_title_bar.dart`)
On Windows and Linux (`usesCustomTitleBar`) the app hides the native title bar
— `main.dart` calls `setTitleBarStyle(TitleBarStyle.hidden)` — and draws its
own 32px strip instead: the menu bar on the left, the window title in the
middle (also the drag handle, double-click to maximize), and minimize /
maximize / close on the right. This merges two bars into one; macOS keeps the
native bar, since its menu belongs in the system menu bar.

In the **Classic** style the strip is the window's title bar alone — the
accent colour while the window is active, grey while it is not (window_manager's
focus/blur events), the title bold at the left — and the menu bar is a row of
its own beneath it, pinned to the same height. A strip in the accent colour
cannot carry menu text drawn for the window background. The caption buttons'
glyph colour is chosen from the strip's colour, not from the theme, since a
classic strip is dark in the light theme. In the dark theme the strip uses the
accent's container tone, the scheme's primary there being a pale tint.

**Use the system title bar** (Preferences → Appearance → Window) turns all of
this off: `applySystemTitleBar` records the choice for `usesCustomTitleBar`
(synchronously, so widgets rebuilt for the same change lay out for the new
frame) and asks window_manager for the native frame, which it swaps on the
running window. `main` calls it before the window is first shown, so the
window opens with the right frame; `NooApp` listens to the preference and
calls it again on a change, and `AppMenuBar` watches the same preference so
the menu moves out of (or back into) the strip at once.

Consequences worth knowing:
- Windows keeps its native frame, so resize borders still work, but the
  Windows 11 Snap Layouts flyout on the maximize button is gone (it needs
  native `WM_NCHITTEST` handling in `windows/runner`).
- Linux loses its decorations entirely under desktops using server-side
  decorations, so `app.dart` wraps the app in `DragToResizeArea` to restore
  8px resize edges.
- The OS window title is still set (`app.dart`) because the taskbar and
  alt-tab switcher read it; `windowTitleText()` is the single source for both.
  It reads `Noo — <database file> — <selected task>`, the task by its own
  title only (`selectedTaskTitleProvider`, from the tree, so it follows a
  rename as it is typed; `Untitled` for an empty one), never its path. While
  a clock runs it is prefixed `● <minutes> <tracked task> — ` and the selected
  task is dropped when it is the tracked one (`windowTitleProvider`).

---

## Key Constants

### App Constants (`lib/core/constants/app_constants.dart`)
- Application name
- Version information
- Default values
- UI constants

### Database Constants (`lib/core/constants/database_constants.dart`)
- Default database name
- Table names
- Field names
- Migration versions

---

## Development Guide

### Prerequisites
- Flutter SDK ^3.10.0
- Dart SDK ^3.10.0
- SQLCipher libraries (for encrypted database support)
- Linux development headers (for Linux build), including GStreamer — see below
- Visual Studio with C++ desktop workload + vcpkg with OpenSSL (for Windows build)
- Android SDK + JDK 17 (for Android build; see `docs/ANDROID_PORT.md`)
- Rust 1.89+ from https://rustup.rs (`tinyasr_native` is compiled by its build hook, for `flutter test` too). For Android: `rustup target add aarch64-linux-android armv7-linux-androideabi x86_64-linux-android`; for macOS: `aarch64-apple-darwin x86_64-apple-darwin`. The build scripts check this first (`scripts/rust_toolchain.py`)
- Python 3.10+ (for the `scripts/build_*.py` build scripts)

**Linux native dependencies.** `audioplayers_linux` links GStreamer, so the
Linux build fails at CMake configure time without its development packages:

```bash
sudo apt install libgstreamer1.0-dev libgstreamer-plugins-base1.0-dev
```

`scripts/build_linux.py` probes for these with pkg-config before building and
prints the install line, rather than letting CMake fail inside the plugin.

### Setup

1. **Clone the repository**
   ```bash
   cd client
   ```

2. **Install dependencies**
   ```bash
   flutter pub get
   ```

3. **Generate code** (for Drift, Riverpod, Freezed)
   ```bash
   flutter pub run build_runner build --delete-conflicting-outputs
   ```

4. **Run the application**
   ```bash
   flutter run -d linux
   ```

### Code Generation

The project uses code generation for:
- **Drift**: Database classes (`*.g.dart`)
- **Riverpod**: Provider generation
- **Freezed**: Immutable classes

Run code generation after modifying:
- Database schema
- Annotated providers
- Freezed classes

```bash
# Watch mode (auto-regenerate on changes)
flutter pub run build_runner watch

# One-time build
flutter pub run build_runner build
```

### Testing

**Client tests**:
```bash
cd client
flutter test
```

Tests live in `client/test/`, mirroring `lib/` (`core/`, `data/`, `domain/`, `widgets/`). Three environment quirks come up repeatedly and are worth knowing before debugging a confusing failure:

- **Images never finish loading under `pumpAndSettle`.** The binding's fake async does not advance a decode, so an image lays out zero-height and cannot be tapped. Precache inside `tester.runAsync` first (see `test/widgets/editor_image_embed_test.dart`).
- **`HttpClient` is stubbed to return 400 for every request.** Tests that talk to the app's own loopback server must set `HttpOverrides.global = null` (see `test/data/attachment_media_server_test.dart`).
- **Anything reaching a platform channel or the database needs `runAsync`** when driven from a widget test — the clipboard paste test wraps its key events for exactly this reason.

Quill's editor also needs `FlutterQuillLocalizations.delegate` on the test `MaterialApp`. Its HTML paste path throws `UnimplementedError` under the test binding — `quill_native_bridge` has no test implementation — so a test that pastes must install `ResilientClipboardService` the way `main()` does, or the throw takes the paste with it (see `test/widgets/editor_paste_test.dart`, which is exactly that regression).

**Server tests** live with the server, in the `noo-relay` repository.

### Building

**Linux Desktop** (Manual):
```bash
flutter build linux
```

Output: `build/linux/x64/release/bundle/`

**Linux AppImage** (Automated):
```bash
python scripts/build_linux.py
```

The build script (`scripts/build_linux.py`) provides automated AppImage creation:
- `--release`: Build in release mode (default)
- `--debug`: Build in debug mode
- `--skip-build`: Skip Flutter build, use existing bundle
- `--clean`: Clean build artifacts before building
- `--container`: build inside Ubuntu 22.04 (docker, `scripts/docker/appimage-ubuntu2204.Dockerfile`) — **use it for every AppImage that is published**

**Why the container.** An AppImage needs the glibc it was linked against or newer, and everything native in it — the plugins, sqlite3mc, the speech engine, the bundled GStreamer — is linked on the build machine. Built on 24.04 it asks for glibc 2.38 and does not start on Ubuntu 22.04, Debian 12 or RHEL 9 (1.2.19 and earlier did exactly that). The image is the oldest LTS still in standard support; the source tree, the Flutter SDK and the pub cache are mounted at their host paths, so it builds with the same Flutter and downloads nothing twice. Every build prints the glibc it requires and warns above 2.35 (`GLIBC_TARGET`). Move the image to 24.04 only when 22.04 leaves standard support (April 2027). Two gaps the clean-system test turned up, both fixed in the build rather than worked around per machine: Flutter copies the plugins' own `.so` files but not what *they* link (`libgstapp` for audioplayers, `libsecret` and `libjsoncpp` for secure storage), so `bundle_app_dependencies` walks the binary and every plugin library like the GStreamer walk does — by each library's own `DT_NEEDED`, one level at a time, never `ldd`'s transitive list, which reached through the host's GTK and bundled its private libraries (pixman, xkbcommon, atspi…) for a newer host GTK to be loaded against. `verify_bundle_self_contained` then fails the build if any dependency still resolves from the host without being on `HOST_LIB_PREFIXES` — 1.2.19 bundled GStreamer's core without `libgstapp`, so on a host with a newer GStreamer the host's `libgstapp` met the bundled core and the app died on `undefined symbol: gst_vec_deque_free`; and path_provider throws on Linux without the `xdg-user-dir` tool, which left the welcome screen's default location on "Resolving…" — `documentsDirectory()` (`core/utils/documents_directory.dart`) falls back to `$XDG_DOCUMENTS_DIR`, `~/Documents`, then the home directory.

**AppStream metadata.** `client/linux/io.lab517.noo.metainfo.xml` is what software centres and catalogues show — AppImageHub (`data/Noo` in `AppImage/appimage.github.io`, one line pointing at the GitHub repository; its test picks the newest release's AppImage) and, later, Flathub. Its `<releases/>` is left empty in the source and filled at build time from the F-Droid changelogs (`create_metainfo`), so release notes are written once. In the AppImage it is `usr/share/metainfo/io.lab517.noo.appdata.xml` — the `.appdata.xml` suffix because AppImageHub's `appdir-lint.sh` looks for no other. The desktop file and icon are named after the id too (`io.lab517.noo.desktop`), the names the app's own launcher registration uses, and the build validates both with `desktop-file-validate` and `appstreamcli validate --pedantic` when those are installed (they are in the container), stopping on a rejection. One main category only (`Office`): a second one lists the app twice in some menus.

Features:
- Automatic dependency checking (Flutter, appimagetool, native pkg-config libs)
- AppDir structure creation with proper desktop integration
- Automatic appimagetool download if not present
- Library path configuration for SQLCipher support
- GStreamer bundling for audio attachment playback (see below)

Output: `build/Noo-x86_64.AppImage`

**GStreamer in the AppImage.** Flutter's bundle ships only its own libraries, so
without help the AppImage would need `gstreamer1.0-plugins-*` installed on the
user's machine and audio attachments would fail at startup instead of at build
time. `bundle_gstreamer()` copies the plugins listed in `GST_PLUGINS` plus
`gst-plugin-scanner` into `usr/bin/lib/gstreamer-1.0/`, walks `ldd` recursively
to pull in their dependencies, and `AppRun` points `GST_PLUGIN_SYSTEM_PATH_1_0`
and friends at that directory. `GST_REGISTRY_1_0` is redirected to
`~/.cache/noo/` because the AppImage mount is read-only.

Two constraints shape which libraries travel with the build:

- `HOST_LIB_PREFIXES` keeps glib, GTK, GL, X11/Wayland, ALSA/PulseAudio and dbus
  coming from the host. Those are already loaded by the Flutter shell, and a
  second bundled copy is the standard way to make an AppImage that only runs on
  the distro it was built on.
- AAC/m4a decoding uses `faad`, not `libav`. `libav` would work, but it pulls in
  the whole FFmpeg stack — video encoders, Vulkan, OpenCL — for 208 MB against
  14 MB. Formats covered: mp3, wav, ogg/vorbis, opus, flac, m4a/aac.

`faad` ships in `gstreamer1.0-plugins-bad` and `mpg123` in `-ugly`. If a plugin
is missing on the build machine the script warns with the package to install and
continues, so a rebuild elsewhere degrades loudly rather than silently shipping
an AppImage that cannot play mp3.

**Windows Desktop** (Manual):
```bash
flutter build windows
```

Output: `build/windows/x64/runner/Release/`

**Android AAB/APK** (Automated):
```bash
python scripts/build_android.py
```

- `--release` / `--debug`: build mode (release is the default)
- `--apk`: also build a universal APK for local testing — written to `build/` as `noo-<version>-android-local.apk` and **not** to `scripts/releases/`
- `--clean`: clean Android build artifacts first

**The release APK** (the one attached to GitHub, and the one F-Droid ships):
```bash
python scripts/build_android_reproducible.py [--ref vX.Y.Z]
```
Runs F-Droid's own build — fdroidserver at the commit fdroiddata's CI pins, in
F-Droid's buildserver image (docker), from `fdroid/io.lab517.noo.yml`, on the
committed tree at `--ref` — then signs the result with `key.properties` (v2
only, `--alignment-preserved`). The output is byte-identical to F-Droid's build
of the same tag, which is what lets F-Droid publish our signed APK instead of
re-signing (`Binaries:` / `AllowedAPKSigningKeys:` in the recipe); built any
other way, the paths compiled into the native libraries and the Dart snapshot
differ and F-Droid skips the release. ~20 minutes; needs network.

Release signing, the Play Store checklist and store assets live in
`docs/PLAY_RELEASE.md`; the port's design notes are in `docs/ANDROID_PORT.md`.

**F-Droid** builds the APK itself, from the public repository's tags, with the
recipe in `fdroid/io.lab517.noo.yml`, compares it with the APK on the GitHub
release and, when they are identical, publishes ours — one file, one key, on
both channels. The listing is `fastlane/metadata/android/en-US/`. Every release must bump
`# fdroid-version-code:` in `client/pubspec.yaml` along with `version:` (the
Android build fails when they disagree), add `changelogs/<versionCode>.txt`,
and use a new tag — never move one F-Droid has built. `docs/FDROID.md`.

**Windows ZIP** (Automated):
```bash
python scripts/build_windows.py
```

The build script (`scripts/build_windows.py`) provides automated ZIP archive creation:
- `--release`: Build in release mode (default)
- `--debug`: Build in debug mode
- `--skip-build`: Skip Flutter build, use existing bundle
- `--no-clean`: Keep previous build artifacts (unlike the Linux script, this one cleans by default and has no `--clean`)

Features:
- OpenSSL/vcpkg library configuration (OPENSSL_ROOT_DIR)
- Distributable ZIP with all DLLs and data directory
- Version extraction from pubspec.yaml
- Also copies the ZIP to `scripts/releases/`

Output: `build/noo-{version}-windows-x64.zip`. The unzipped app is in `build/windows_dist/noo/`. The ZIP is attached to the GitHub release, and a portable copy updates itself from it through Check for Update.

Both packages carry the **MSVC runtime app-local** (`msvcp140*.dll`, `vcruntime140*.dll`, copied from Visual Studio's `VC\Redist\MSVC\…\x64\Microsoft.VC*.CRT`, found through `vswhere`): every plugin DLL imports it and Flutter's bundle does not include it, so without it the app will not start on a machine that has never installed the VC++ Redistributable. The UCRT is part of Windows 10 and needs nothing.

**Windows installer** (`installer/windows/noo.nsi`, NSIS 3): the same script also builds `build/noo-{version}-windows-x64-setup.exe` when it finds `makensis` (on PATH, in Program Files, or in `C:\Tools\NSIS`); `--no-installer` skips it, and a missing NSIS only skips it with a warning. The script needs `/DVERSION`, `/DSOURCE_DIR` and `/DFILES_NSH`, the last being `build/windows_installer/files.nsh`, a list of exactly the distribution's files generated by the build script. What it does:
- **Per-user, no elevation**: installs to `%LOCALAPPDATA%\Programs\Noo` and registers under HKCU (Apps & features entry, install dir). The Start Menu shortcut is the same `Noo.lnk` the app creates for itself on first run (`platform/app_registration.dart`), so the two never duplicate
- Optional desktop shortcut (off by default) and `.noo` association (on), which opens the file through the single-instance forward
- Refuses to install or uninstall while `noo.exe` is running — detected by failing to open the image for writing, so no process plugin is needed. Run silently it polls that lock for up to a minute instead, because Check for Update starts it while the app is still shutting down
- `/RELAUNCH` starts the app once installed, and a silent upgrade keeps the optional choices made at first install (desktop shortcut if present, `.noo` association if it still points at Noo) rather than resetting them to the defaults
- The uninstaller removes the generated list, not a wildcard, since the user may have chosen a directory holding other things; only Flutter's own `data\` goes recursively. The user's databases (`Documents\noo`) are never touched
- Silent: `setup.exe /S [/D=<dir>]`, `uninstall.exe /S`

**macOS DMG / ZIP** (Automated):
```bash
python scripts/build_macos.py
```

- `--release` / `--debug`: build mode (release is the default)
- `--skip-build`: package an existing build
- `--clean`: clean build artifacts first
- `--no-dmg`: only produce the zipped `.app`

**Signing.** With a *Developer ID Application* certificate in the keychain the
app is signed inside-out (hardened runtime, secure timestamp, `Release.entitlements`
on the app only — never `--deep`), notarized and stapled, and the DMG is then
signed, notarized and stapled too, so both the DMG and the ZIP open on any Mac,
offline included. Notarization reads the `noo-notary` notarytool keychain profile
(`xcrun notarytool store-credentials noo-notary --apple-id … --team-id …
--password <app-specific>`), checked *before* the build starts.
`--sign-identity` / `NOO_MACOS_SIGN_IDENTITY`, `--notary-profile` /
`NOO_NOTARY_PROFILE`, `--no-notarize` (not publishable) and `--adhoc` override
that. Without a certificate the build falls back to ad-hoc signing, and a copy
opened on another Mac needs `xattr -dr com.apple.quarantine`. Build releases with
`--clean`: Xcode never removes a framework a dependency stopped providing.

**The mounted disk image is dressed, not left to Finder's defaults.** The image
is built read-write first, mounted, and handed to Finder over AppleScript, which
writes the window size, the icon positions, the icon size and the background
picture into the volume's `.DS_Store`; only then is it compressed to UDZO. The
artwork is `scripts/assets/dmg/background.svg`, rendered by `render.sh` to the
committed `background.png` and `background@2x.png` — a build machine needs no
SVG renderer, only `tiffutil`, which pairs the two into the one multi-resolution
TIFF Finder needs to draw the Retina rendition at the right size.

Three things the artwork has to respect, all of them learned from the mounted
window rather than the documentation:

- **The icon positions live in two places.** `DMG_APP_POS` / `DMG_LINK_POS` in
  the build script, and the two cards drawn in the SVG. They have to agree.
- **The window is measured over its title bar**, and a user with Finder's path
  bar switched on loses another ~26pt, so the bottom band of the background is
  kept free of anything that matters.
- **The volume icon is applied after Finder has been in the volume, never
  before.** Opening the volume deletes a `.VolumeIcon.icns` already sitting
  there and clears the attribute that would have used it.

Finder is optional throughout: a build over SSH, or a machine that has never
been asked for automation permission, gets a warning and a plain disk image
instead of a failed build.

Output: `build/noo-{version}-macos.dmg` and `build/noo-{version}-macos.zip`.


### Releasing

Cutting a release — the signing key, the download host, the GitHub release and
how the public repository is regenerated — is documented in `docs/RELEASING.md`.
Nothing a build script writes to `scripts/releases/` is downloadable by anyone
until a publish step runs, which is what keeps a local test build off the web.

Work happens on `master`, which tracks `origin/master` and is **never pushed
to GitHub**. What is published — the `github` branch here, `main` on GitHub —
is **generated** from it: one squashed commit with no history, rebuilt and
force-pushed by `scripts/publish_public.py`, so anything committed to it is
discarded on the next publish. `docs/RELEASING.md`, the publishing scripts and
`scripts/hooks/pre-push` (the guard against pushing `master` to GitHub —
install it in every checkout) are withheld from the snapshot; no code is.

---

## Sync Server

The centralized relay lives in its own repository, **`noo-relay`** (checked out
alongside this one as `../relay`). It is a Go zero-knowledge server: it
stores only encrypted opaque blobs, never sees plaintext, and contains no sync logic.
All encryption, decryption, packaging, and conflict resolution happen here, on the
client. Running it, its schema, its env vars, and its deployment are documented there.

What the client needs to know about it:

- **Protocol v2**, `/api/v2/…` — per-device packet streams with client-assigned
  contiguous counters, exchanged via version vectors. There is no server-assigned
  global sequence. Specified in [docs/P2P_SYNC.md](docs/P2P_SYNC.md); the retired v1
  wire format, whose merge semantics v2 keeps unchanged, is in
  [docs/RELAY_PROTOCOL.md](docs/RELAY_PROTOCOL.md).
- **Endpoints the client calls**: `auth/register`, `auth/login`, `auth/refresh`,
  `devices/` (list, register, delete), `changes/vector`, `POST changes/` (headers
  `X-Noo-Origin-Device`, `X-Noo-Counter`, and `X-Noo-Snapshot-Covers` when
  compacting), `GET changes/?have={vector}&limit={n}`, `changes/usage` for the
  storage panel, `GET changes/hashes?device={id}&from={n}&to={n}` for stream
  verification (§3.3), `PUT`/`HEAD`/`GET blobs/{id}` for attachment blobs
  (§3.5; `POST changes/` declares a packet's blobs in `X-Noo-Blobs`), and
  `/health` for the connection test.
- **Compaction** (`docs/P2P_SYNC_COMPACTION.md`): a snapshot upload declares the
  packets it supersedes and the relay deletes them. Both sides keep per-device
  high-water marks separately from the packets, so pruning never lowers "what comes
  next"; on the client that mark is `max(stored counter, adopted coverage)`, which is
  what `NooDatabase.getSyncVector` and `maxSyncCounterFor` return.
- **Auth**: JWT, 15-minute access token and 30-day refresh, obtained with the *server*
  password (distinct from the database password — see [Sync Security](#sync-security)).
- The relay is one of two transports. LAN peer sync (`docs/P2P_SYNC.md`) runs
  concurrently and either path alone eventually converges every device.

Client-side implementation: `client/lib/data/services/sync_service.dart`,
`sync_api_client.dart`, `sync_crypto.dart`, `sync_change_packager.dart`.

---

## Database Security

### Encryption
- Uses SQLCipher for at-rest encryption
- Password-based key derivation
- Encrypted database files
- No plaintext data on disk

### Password Management
- Required on database creation
- Prompted on database open
- Optional secure password storage using platform keychain:
  - Linux: Secret Service API (GNOME Keyring / KWallet)
  - macOS: Keychain Services
  - Windows: DPAPI-encrypted file in Roaming AppData (legacy Credential Manager entries auto-migrated)
- User-controlled via "Remember password" setting in Preferences
- Saved password auto-cleared on authentication failure

### Sync Security

Two separate secrets per user:
1. **Database password** — encrypts local SQLCipher DB AND derives the AES-256-GCM sync key via HKDF-SHA256. Must be identical on all devices.
2. **Server password** — authenticates with relay server (JWT login). Stored in platform keychain. Separate from DB password.

| Concern | Solution |
|---------|----------|
| Encryption | AES-256-GCM (authenticated encryption) |
| Key derivation | HKDF-SHA256 from DB password, username as salt; two independent keys — `noo-sync-v2` for packet payloads, `noo-p2p-v2` for LAN peer auth |
| Nonce | 12 random bytes per blob, prepended to ciphertext |
| Integrity | GCM auth tag (128-bit) |
| Tamper detection | GCM tag + `{origin_device_id}:{counter}` as AAD, so a blob re-served under any other slot fails authentication |
| Replay prevention | Packet identity `(user, origin device, counter)` is UNIQUE on the relay — a re-upload is a no-op; a client pulls only what its version vector says it lacks |
| Server auth | JWT with bcrypt-hashed server password |
| Transport | HTTPS (TLS) in production |
| Fork detection | Every node stores `sha256` of each packet blob and can be asked for `{counter → hash}` over one device's stream. A device verifies its *own* recent stream against every node it talks to, so a restored backup that re-issues packet identities is caught at the exact counter where the streams parted — not only while its counter is still visibly behind (docs/P2P_SYNC.md §3.3) |
| Fork recovery | A restore that merely *lost* history (nothing re-issued, overlap verified identical) heals itself: the run packages nothing and pulls the missing packets back. A confirmed divergence is recovered by **Preferences → Sync → Reset device identity**, which takes a fresh `device_id`, drops the contested packets, and republishes the whole database as one full-state snapshot that merges everywhere by ordinary LWW (§3.4) |
| Zero-knowledge | Relay sees only: user_id, origin device_id, counter, content hash, stored-at timestamp, encrypted blob, size |

### MCP Security

The MCP server hands the whole outline in plaintext to whatever connects, so the boundary is worth stating plainly.

| Concern | Solution |
|---------|----------|
| Off by default | Nothing binds a socket until the user enables it in Preferences → MCP |
| Reachability | `127.0.0.1` only — never `anyIPv4`, unlike the LAN peer server |
| Authentication | Bearer token, 32 random bytes from `Random.secure()`, compared in constant time |
| Token storage | Platform keychain only (`SecureStorageKeys.mcpToken`), never SharedPreferences — on desktop that is a world-readable JSON file |
| Revocation | Regenerate in Preferences; takes effect on the next request without rebinding the socket |
| DNS rebinding | `Origin` validated against exact hosts; a present, non-loopback origin is 403 |
| Scope of damage | Read-only mode withholds every write tool, in `tools/list` and in `tools/call` |
| Scope of exposure | Branches marked `TaskFlags.mcpExcluded` are withheld from every tool, reads and writes alike; the flag syncs, so the branch stays hidden on the user's other devices |
| Lifetime | Bound only while a database is open and unlocked; a lock, swap or close unbinds it |
| Audit | Rejected requests are counted and shown in the preferences tab |

**Loopback is not privacy.** Any process running as this user can reach the port — the same assumption the attachment media server documents — so the token is the entire boundary. Unlike that server's per-run token, this one is long-lived by design, because it lives in agent config files.

### Choosing excluded branches

`mcp_excluded_branches_dialog.dart` is a tree of the whole outline with a checkbox per task, opened from Preferences → MCP. Desktop gets the `AlertDialog` the other property sheets use; a phone gets the same content as a `Dialog.fullscreen` with close/check in an `AppBar`, matching `PreferencesDialog`.

- **Nothing is written until OK.** The flag is document data — it syncs, and the Preferences dialog's own Cancel restores *preferences*, not the outline — so a user who ticks four boxes and thinks better of it needs a way back that does not depend on the dialog behind this one. Only the boxes that actually moved are written, because each one is a history row and a change on the wire
- **A descendant of a hidden task is ticked and disabled**, labelled "hidden with parent". It *is* hidden, so an unticked box would be a lie; the flag doing the hiding belongs to the ancestor, so the way back is to untick that one. A node keeps its own flag underneath, and reappears hidden when the ancestor is revealed
- **Opens with the path to every hidden branch expanded**, and expands a branch as it is ticked — the question this dialog exists to answer is "what have I hidden", and a collapsed tree answers it with a blank screen
- Reads through `NooDatabase.getTaskOutline()`, not `getAllTasks()`: the latter carries `content`, which is the note body of every task in the database, read and decrypted to render a list of titles

**One token for the app, not per database.** An agent configured while `work.noo` was open will read `personal.noo` if the user switches. Per-database tokens would mean reconfiguring every agent on each switch, which nobody would do; the consequence is stated in the preferences tab instead, and the server names the open database file in its `initialize` instructions so an agent can tell which one it reached.

---

## Project Structure Details

### Entry Point
- `lib/main.dart`: Application entry, provider setup, SQLCipher initialization

### App Configuration
- `lib/app.dart`: MaterialApp configuration, theme, localization

### Core Utilities

**Duration Formatter** (`lib/core/utils/duration_formatter.dart`):
- Human-readable time formatting
- HH:MM:SS display
- Cumulative time displays
- `formatMediaPosition()`: player-style `1:02` / `1:03:20`, used by the attachment audio bar

**Attachment URI** (`lib/core/utils/attachment_uri.dart`):
- `attachmentUri(worldId)` / `attachmentWorldIdOf(url)`: the `noo-attachment://` scheme that lets task content reference an attachment's bytes (deliberately not `Uri.parse`, which would fold the worldId's case)
- `imageSourcesInContent(content)` / `attachmentRefsInContent(content)`: pull image references out of stored Delta JSON — used by the exporter and by the "is this image still referenced?" check before deleting an attachment

**Date Utils** (`lib/core/utils/date_utils.dart`):
- Date manipulation
- Range calculations
- Day/week/month boundaries

**Content Utils** (`lib/core/utils/content_utils.dart`):
- `extractPlaintext(content)`: Strip Quill Delta JSON or HTML to plain text (used by search and report generators)
- `extractSnippet(plaintext, query)`: Extract a context snippet around the first match of a search query

**Diff Utils** (`lib/core/utils/diff_utils.dart`):
- Text diff computation using diff_match_patch
- `computeDiff()`: Generate patch between old and new text
- `applyDiff()`: Apply patch to reconstruct new text (used by history chain replay)
- `isPatch()`: Whether a stored history value is a patch (dmp hunk header) or a full value
- Diff fields are title and content (`shouldUseDiff`)

**Theme** (`lib/core/theme/app_theme.dart`, `ui_style.dart`, `noo_chrome.dart`):
- `AppTheme.build(brightness, style:, accent:)`; `AppTheme.light` / `dark` are the Modern teal defaults
- `NooChrome` theme extension: the radii, dialog shape and title-bar colours of the app's own widgets
- Light theme definition
- Dark theme definition
- Color schemes
- Typography

### Error Handling
- `lib/core/errors/exceptions.dart`: Custom exception types
- Database exceptions
- Validation exceptions
- Not found exceptions

---

## Future Enhancements

### Planned Features
1. **iOS Support**: iOS build (Android has shipped — see Platform Support)
2. **Tags/Labels**: Task categorization
3. **Recurring Tasks**: Scheduled task creation
4. **Notifications**: Task reminders
5. **Collaboration**: Shared task trees
6. **Plugin System**: Extensibility framework

### Sync Hardening (Future)
1. Large file attachment handling (streaming/chunking)
2. Retry with exponential backoff
3. Offline queue (sync when connectivity returns)
4. Per-user storage quotas on server

### Platform Support
- **Linux**: Shipped (AppImage via `scripts/build_linux.py`)
- **Windows**: Shipped (installer and ZIP via `scripts/build_windows.py`)
- **macOS**: Shipped (`scripts/build_macos.py`)
- **Android**: Shipped (AAB/APK via `scripts/build_android.py`); pending Play
  Console submission — see `docs/PLAY_RELEASE.md` — and F-Droid submission
  (`docs/FDROID.md`)
- **iOS**: Not started
- **Web**: Not started (would need a local-storage persistence layer)

---

## Notes

### Design Decisions

1. **Clean Architecture**: Ensures testability, maintainability, and scalability
2. **WorldId**: Enables synchronization without database ID conflicts
3. **SQLCipher**: Privacy-first approach with encryption by default
4. **Lazy Loading**: Content loaded on-demand for performance
5. **Modification Tracking**: Optimistic updates with delta synchronization
6. **Tree Structure**: Unlimited nesting for flexible organization
7. **Riverpod**: Type-safe, compile-time checked dependency injection
8. **Change History**: Comprehensive audit trail for all entity modifications
9. **Diff-based Storage**: Title/content history rows store forward patches only; old values are reconstructed by replaying the chain (`HistoryService.reconstructTaskFieldChain` — the history viewer uses this). The replay runs in **write order** (row id), whatever order the rows are handed in, because each patch was computed against the value written just before it — and a remote row carries its origin timestamp, which is older than a local row written before it (a sync-time merge writes exactly that). Replaying by timestamp marked everything after a merge unreconstructable; the viewer still *lists* by timestamp. Diffs do NOT cross device boundaries — sync sends full values.
10. **Soft Delete**: All entities use a `removed` flag instead of hard deletion, enabling undo and sync. Deleting a task removes its subtree and the attachments of every removed task with it, each row with its own history entry, so the deletion travels as ordinary field changes and the attachments' bytes become collectable (see *Attachment Blob Store*)
11. **BLOB Attachments**: Files stored as binary blobs directly in the encrypted database for portability
12. **Zero-Knowledge Sync**: Server never sees plaintext. AES-256-GCM with HKDF key derivation from DB password ensures only devices with the correct password can decrypt.
13. **Field-Level LWW Conflict Resolution**: Last-Writer-Wins applied per entity+field, not per entity. Allows concurrent edits to different fields of the same task without data loss. Concurrent edits to the *same* content field are three-way merged when they touch different text (docs/P2P_SYNC.md §8.4, editor-side in `saveEditedContent`); when they overlap, and for titles, the older side survives as a conflict-copy sibling task (§8.3). Why this rather than diff sync or a CRDT: `docs/SYNC_MERGE_STRATEGIES.md`.
14. **Per-Device Packet Counters**: Each device numbers its own packets with contiguous counters, and nodes exchange version vectors (`{device → highest counter held}`) to work out what the other lacks — there is no server-assigned global sequence since protocol v2 (docs/P2P_SYNC.md), which is what lets a LAN peer and the relay serve the same packets interchangeably. Ordering for delivery comes from the counters; conflict resolution still uses the client timestamps inside the encrypted payloads (LWW, ties broken by value).
15. **Coalescing**: Multiple changes to the same entity+field since last sync are collapsed into a single change carrying only the final value, reducing bandwidth.

### Qt Compatibility
The codebase includes comments referencing "Qt implementation", suggesting this is a Flutter port/reimplementation of an existing Qt-based application. Key compatibility:
- Task flags match Qt implementation, except `TaskFlags.mcpExcluded` (bit 2), which is Flutter-only — a Qt client neither sets nor understands it, but round-trips it, since `flags` travels as one integer
- Entity structure mirrors Qt classes
- WorldId concept preserved
- Database schema compatible

---

## Contributing

### Code Style
- Follow Dart style guide
- Use `flutter_lints` rules
- Document public APIs
- Write tests for new features

### Commit Guidelines
- Clear, descriptive commit messages
- Atomic commits (one feature/fix per commit)
- Reference issues when applicable

### Pull Request Process
1. Create feature branch
2. Implement changes with tests
3. Run code generation
4. Ensure all tests pass
5. Update documentation
6. Submit PR with description

---

## License

(License information not specified in current codebase)

---

## Contact & Support

For questions, issues, or contributions, please refer to the project repository.

---

**Last Updated**: 2027-01-02
**Version**: 1.3.3
**Database Schema Version**: 16
**Flutter Version**: 3.44.0+
**Dart Version**: 3.12.0+
**Python Version**: 3.10+ (build scripts)
