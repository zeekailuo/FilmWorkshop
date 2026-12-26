# Architecture and privacy

| Area | Responsibilities |
| --- | --- |
| [Camera](../FilmWorkshop/Camera) | Capture session, device capabilities, manual controls, original and recipe persistence |
| [Library](../FilmWorkshop/Library) | Import, versioned index, thumbnails, archival and recovery |
| [SharedCore](../SharedCore) | Film and print choices, history, grading, film gate geometry, output recipes and light table layout |
| [Services](../FilmWorkshop/Services) | Scheduling, spectral engine, preview, grade and contact sheet rendering |
| [Export](../FilmWorkshop/Export) | Full-size processing, signature, temporary output and sharing |
| [Features](../FilmWorkshop/Features) | SwiftUI screens and gestures |

The shutter saves a source and a snapshot of the current recipe. The editor reads the original, renders a working preview and tracks pending adjustments separately from confirmed edits. The physical film and print stages precede the scan-side digital grade. Full-size export starts from the original. Preview resolution is independent of export size.

The application has no remote rendering backend. Photos stored only in iCloud may require a system download. Imported files may rely on an external file reference. Moving or deleting the source can make a record unreadable. Camera originals may be the only local copy. Permanent deletion in Recently Deleted or purging removed originals in Storage may destroy that copy. Maintain backups.

To keep images private, check the metadata choice before export. A visible date or signature is baked into the pixels. Metadata stripping will not remove it. The system Photos library and share destinations have their own sync and retention settings.

## Engine integration

The [lock file](../ThirdParty/SpektraLab.lock.json) identifies the upstream commit and file digests. Run the verifier before building. Keep C ABI ownership and serial execution intact. The [Metal build phase](../Scripts/build-metal.sh) compiles the physical and grade shaders separately with safe, precise math. Adapt iOS transport in the [generator](../Scripts/prepare-ios-adapter.py) and keep vendored physics intact.
