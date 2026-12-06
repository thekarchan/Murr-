# Murr

A native macOS caption overlay for local speech recognition, translation, and transcript archives.

## Features

- Display live captions in a movable desktop overlay with optional always-on-top behavior.
- Capture either system audio or a selected microphone.
- Run speech recognition locally with downloadable models and automatic language detection where supported.
- Translate captions and choose original, translated, or bilingual display.
- Customize fonts, colors, opacity, and caption layout; control the overlay with keyboard shortcuts.
- Search and manage saved transcripts, and export TXT, Markdown, SRT, VTT, or JSON.

## Build

Open `Murr.xcodeproj` in Xcode, resolve dependencies, and build the Murr scheme. The native speech dependencies are fetched and checksum-verified by the package and build script. Speech models can be downloaded in the app.

## License

GNU General Public License v3.0 only. See [LICENSE](LICENSE).

Third-party components and models retain their respective licenses and notices in `Murr/Resources/`.
