# Changelog

## v0.1.0-alpha.1 · 2026-12-26

Initial public source preview of the iPhone camera, spectral darkroom, editing tools, light table and export workflow.

- Check for concurrent changes before committing edits. Reload a clean editor when returning from the camera.
- Drop selections that leave a filtered library. Keep active search terms accessible in small libraries.
- Respect the metadata choice within an export session when switching presets.
- Retry reading a missing original when it becomes available again.
- Clarify how permanently deleting a local original differs from removing a library entry.

See [known issues](Docs/STATUS.md) and [attribution](NOTICE.md). No signed application is distributed with this release.
