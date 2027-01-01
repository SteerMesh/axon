# Changelog

All notable changes to Mesh Axon are documented in this file.

## [Unreleased]

### Added

- iOS voice client (`ios/`, AxonVoice): a voice-first SwiftUI iPhone app for the personal
  voice assistant.
  - **Speech:** on-device speech in (SpeechAnalyzer or SFSpeechRecognizer) and speech out.
  - **Replies:** a strict `pa-reply` validator, with tappable action cards backed by
    EventKit, Messages, Contacts and Safari.
  - **Context:** Calendar, Reminders and GitHub context blocks.
  - **Launch:** an "Ask Mesh" App Intent and a lock-screen widget.

  See `docs/ios.md`.

### Changed

- License: from this release on, Mesh Axon is distributed under the SteerMesh Software License
  1.0 (free to use, no redistribution, source not published). Release v0.1.1 remains under
  Apache-2.0.
