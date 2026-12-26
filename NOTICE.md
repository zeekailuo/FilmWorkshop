# Film Workshop — attribution and changes

Film Workshop (胶片工坊) is an independent iOS adaptation. The upstream authors and the manufacturers named in the film catalogue do not sponsor or endorse it.

## Code and changes

* Film Workshop contributors, 2026-12-26 · iOS application, camera and capture recovery, library, editing state, preview scheduling, exports, light table, touch controls, tests and build integration. Distributed under [GPL-3.0-or-later](LICENSE).
* Hanze Qiu / JamesQiu2005, [SpektraLab 1.3.4](https://github.com/JamesQiu2005/SpektraLab/tree/fd891c6bc5eb350387602deb5c1ef9b6dcdab948) · C++/Metal engine, adjustments, curves and grade shader. See the [upstream licence](ThirdParty/SpektraLab/license/LICENSE) and [pinned file manifest](ThirdParty/SpektraLab.lock.json).
* The iOS app adapts layout, stored snapshots, touch navigation, loupe drawing, library queries and settings clipboard logic from [SpektraLab 2.4.2](https://github.com/JamesQiu2005/SpektraLab/tree/b51e6723b5f7ed779d5984a3958d15f5eb35b5ee). The [in-app notice](FilmWorkshop/Resources/Licenses/FilmWorkshop-NOTICE.txt) gives per-file origins and changes.
* The iOS build generates Metal transport and memory adaptations via [prepare-ios-adapter.py](Scripts/prepare-ios-adapter.py). The pinned engine sources and physical profile data are preserved. The iOS grade runs separately after the physical pipeline.

## Data, dependencies and pictures

* Andrea Volpato, [spektrafilm](https://github.com/andreavolpato/spektrafilm) · physical model, original profiles and derived print LUTs. Retain the [CC BY-SA 4.0 terms and preamble](ThirdParty/SpektraLab/license/SPEKTRAFILM_LICENSE.txt) for these data. This port makes no changes to the supplied profiles or print LUTs.
* SpektraLab product profiles include additional black-and-white data. Retain the [product data notice](ThirdParty/SpektraLab/engine/resources_product/NOTICE.md) and [upstream attribution](ThirdParty/SpektraLab/README.md). Film and paper names identify modelled materials and belong to their respective owners.
* [Apple metal-cpp](ThirdParty/SpektraLab/engine/third_party/metal-cpp/LICENSE.txt) uses Apache-2.0. The vendored tree also contains [volk](ThirdParty/SpektraLab/engine/third_party/volk/LICENSE.md) and [stb](ThirdParty/SpektraLab/engine/third_party/stb/LICENSE) under their respective terms. See the [upstream dependency inventory](ThirdParty/SpektraLab/engine/third_party/README.md).
* The example landscape is drawn by [the UI test fixture](FilmWorkshop/Services/UITestFixture.swift). Screenshots show this iOS application with synthetic data. No private photo library or third-party app screenshot is included.
