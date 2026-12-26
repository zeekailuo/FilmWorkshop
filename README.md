# Film Workshop · 胶片工坊

[简体中文](README.zh-CN.md) · [Build & test](Docs/BUILD.md) · [Known issues](Docs/STATUS.md) · [Credits](NOTICE.md)

**A spectral film darkroom and camera for iPhone.** Pick a negative or reversal stock, develop the picture, choose a print or a direct scan, then adjust the result. The SwiftUI app runs the SpektraLab C++20 and Metal pipeline on the device. It keeps edits separate from originals.

**v0.1.0-alpha.1 · Source preview**  Requires an iOS 27.0 target, Xcode with the Metal toolchain and a Mac for building. The current interface is in Simplified Chinese. Camera hardware and high-resolution memory limits still need testing on iPhone.

| Film & paper | Colour balance | Light table | Export |
| --- | --- | --- | --- |
| ![Choose a film and print stock](Docs/Screenshots/Grouped-Film-and-Print.png) | ![Adjust tonal ranges](Docs/Screenshots/Edit-balance.png) | ![Inspect a frame through the loupe](Docs/Screenshots/Light-table-3x-loupe.png) | ![Choose where to save a rendered file](Docs/Screenshots/Export-With-Grade.png) |

Simulator screenshots use a programmatically drawn landscape so the same scene can be reproduced in tests.

## Try it

1. Clone the repository and verify the bundled engine.
   ~~~sh
   git clone https://github.com/zeekailuo/FilmWorkshop.git
   cd FilmWorkshop
   python3 Scripts/verify-upstream.py
   open FilmWorkshop.xcodeproj
   ~~~
2. Select the **FilmWorkshop** scheme and an iOS 27 simulator. Run with ⌘R. For sample pictures, add the launch argument `--uitest-fixture` to a Debug run. Remove it to return to the regular library.
3. Open a picture, choose **冲洗 → 冲印** to select film and paper, then **编辑** to grade it. Under **导出**, generate the full-size render and choose Photos, Files or Share.

## What you can explore

- **Camera** — lens selection, continuous zoom, exposure, focus, white balance and format choices depend on the device. The shutter saves the original and the recipe. Developing starts when you open the frame.
- **Darkroom** — browse stocks by type and maker, accept a paper recommendation or select one manually. Adjust grain, halation, borders and date imprint. Curves and colour controls follow the print stage.
- **Library** — import from Photos or Files, filter, favourite, copy selected adjustments and recover recently removed records. Arrange frames on a light table or make a contact sheet.
- **Output** — JPEG, HEIF, PNG and 16-bit TIFF, with colour space, metadata and optional signature controls. Film borders can increase output dimensions.

[Architecture and privacy](Docs/ARCHITECTURE.md) · [Contributing](CONTRIBUTING.md) · [Release notes](CHANGELOG.md)

## Origins and licence

An independent iOS adaptation of [SpektraLab](https://github.com/JamesQiu2005/SpektraLab), based on [spektrafilm](https://github.com/andreavolpato/spektrafilm). Code is licensed under [GPL-3.0-or-later](LICENSE). Original film and paper profiles and print LUTs retain CC BY-SA 4.0. See [NOTICE.md](NOTICE.md) for upstream revisions, modifications, data attribution and separate dependency terms.
