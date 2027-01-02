# Noo

A tiny outliner with time tracking. Hierarchical notes and tasks in an encrypted
local database, with rich text, attachments, voice memos that transcribe
themselves on device, and end-to-end encrypted sync across your devices.

Everything lives in one SQLCipher file that only you can open. Sync is
end-to-end encrypted: keys derive from your database password, and the relay
server stores opaque blobs it cannot read. Two devices on the same network sync
directly and need no server at all. Transcription runs locally through
TinyASR — no audio leaves the machine, and there is no API key to buy.

## Download

Builds are attached to each release —
**[latest release](https://github.com/lab517io/noo/releases/latest)**:

- `noo-<version>-x86_64.AppImage` — Linux; `chmod +x` it and run, nothing else needed
- `noo-<version>-windows-x64-setup.exe` — Windows 10 or 11, x64; installer, see below
- `noo-<version>-windows-x64.zip` — the same, portable: unzip anywhere and run `noo.exe`
- `noo-<version>-android.apk` — Android 9 or later; signed, sideloadable
- `noo-<version>-macos.dmg` — macOS 12 or later, Apple silicon and Intel; see below

`SHA256SUMS` is attached beside them:

```bash
sha256sum -c SHA256SUMS --ignore-missing
```

### Running on Windows

The installer needs no administrator rights: it installs for the current user,
into `%LOCALAPPDATA%\Programs\Noo`. The build is not code-signed, so SmartScreen
may stop it once; choose **More info → Run anyway**.

To update, choose **Help → Check for Update...**. Noo downloads the new version,
verifies it against `SHA256SUMS` and restarts into it, for the installed and the
portable copy alike. Neither updating nor uninstalling touches your databases.

To check the download first, compare this with its line in `SHA256SUMS`:

```powershell
Get-FileHash .\noo-<version>-windows-x64-setup.exe
```

### Running on macOS

The macOS build is signed with a Developer ID and notarized by Apple, so it
opens without a Gatekeeper warning.

1. Open the `.dmg` and drag **Noo** onto **Applications**.
2. Start Noo from Launchpad or Applications as usual.

macOS may ask once to let Noo use the keychain, if you have *Remember password*
on, and asks for the microphone the first time you record a voice memo.

To update, choose **Check for Update…** in the application menu. It opens the
new disk image in the browser; drag Noo onto **Applications** again to replace
the old copy.

To check the download first (macOS has no `sha256sum`):

```bash
shasum -a 256 -c SHA256SUMS --ignore-missing
```

## Features

- **Outline** — tree of tasks with unlimited nesting, full-text search, and a
  rich-text editor (formatting, inline images, paste control)
- **Time tracking** — start/stop per task, with tree, per-day, flat and CSV reports
- **Encrypted storage** — SQLCipher database, optional password remembering via the
  platform keychain (Secret Service, Keychain, DPAPI on Windows, Android Keystore)
- **Sync** — multi-device via a zero-knowledge relay (AES-256-GCM, HKDF-SHA256),
  or directly between devices on a LAN with no account at all
- **Attachments** — files stored by content hash and synced once, with image
  thumbnails and audio playback in place
- **Voice memos** — recorded from the editor toolbar, encoded to Ogg Opus in
  memory, stored as ordinary attachments
- **On-device transcription** — TinyASR turns a memo into text in
  the note, offline, with a model per language downloaded from Preferences
- **MCP server** — exposes the outline to local AI agents over loopback, off by
  default, token-gated, with per-branch exclusions
- **Obsidian export/import** — round-trips the tree to a Markdown vault

Linux, Windows, macOS and Android are supported; iOS and web are not started.

## Build from source

Requires Flutter 3.44+ (Dart 3.12+), [Rust](https://rustup.rs) 1.89+, Python
3.10+ for the build scripts, and on Linux the GStreamer development packages:

```bash
sudo apt install libgstreamer1.0-dev libgstreamer-plugins-base1.0-dev
```

Two dependencies compile native code from source — `voice_audio` (libopus,
libogg) and `tinyasr_native` (TinyASR, in Rust) —
so the first build is slow. Android needs the NDK and the Rust targets:

```bash
rustup target add aarch64-linux-android armv7-linux-androideabi x86_64-linux-android
```

```bash
cd client
flutter pub get
dart run build_runner build --delete-conflicting-outputs
flutter run -d linux
```

Packaged builds:

```bash
python scripts/build_linux.py         # AppImage
python scripts/build_windows.py       # ZIP + installer (needs NSIS)
python scripts/build_android.py      # AAB (Play)
python scripts/build_android_reproducible.py  # release APK, built as F-Droid builds it (docker)
python scripts/build_macos.py         # DMG + zipped .app
```

## Documentation

- [AGENTS.md](AGENTS.md) — architecture, domain model, data layer and development guide
- [docs/P2P_SYNC.md](docs/P2P_SYNC.md) — sync protocol v2: packet streams, version vectors, attachment blobs
- [docs/RELAY_PROTOCOL.md](docs/RELAY_PROTOCOL.md) — what the relay server speaks, and what it cannot see
- [AUDIO_MEMO.md](AUDIO_MEMO.md) — voice memo capture, encoding, playback and transcription
- [EXPORT_FORMAT.md](EXPORT_FORMAT.md) — the Obsidian vault format
- [docs/FDROID.md](docs/FDROID.md) — how the F-Droid build is made, and what a release owes it

The sync relay is a separate Go server and is not in this repository.

## License

MIT — see [LICENSE](LICENSE).
