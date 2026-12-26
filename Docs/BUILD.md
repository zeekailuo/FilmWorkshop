# Build and test · 构建与测试

Use a Mac with Xcode, its iOS 27 SDK and simulator runtime, the Metal toolchain, and Python 3. The initial build environment used Xcode 27.3. Open the checked-in project directly. No external Swift package, private framework or signing team is required for the simulator.

在 Xcode 中选择 FilmWorkshop 方案。模拟器无需签名。缺少 Metal 编译器时，可在 Xcode 组件设置中安装，或执行 `xcodebuild -downloadComponent MetalToolchain`。常规构建无需重新生成工程。

~~~sh
python3 Scripts/verify-upstream.py
xcrun simctl list devices available
# Substitute a simulator UUID from the list.
SIMULATOR_ID="YOUR_SIMULATOR_UUID"
xcodebuild -project FilmWorkshop.xcodeproj -scheme FilmWorkshop \
  -destination "platform=iOS Simulator,id=$SIMULATOR_ID" \
  -derivedDataPath build/Simulator -parallel-testing-enabled NO \
  CODE_SIGNING_ALLOWED=NO test
~~~

Use a disposable simulator for UI tests. Debug argument `--uitest-fixture` uses a separate library. The Photos picker test requires the UI test runner to have Photos access and creates a synthetic album. Optional full-resolution tests look for your own `12.jpg`, `48.heic` and `48.dng` under the app container's `tmp/ExportAcceptanceInputs/`. They skip when inputs are absent. Keep personal originals outside Git. Physical lens and capture tests require a compatible iPhone.

~~~sh
xcodebuild -project FilmWorkshop.xcodeproj -scheme FilmWorkshop \
  -configuration Release -sdk iphoneos -destination 'generic/platform=iOS' \
  -derivedDataPath build/Device CODE_SIGNING_ALLOWED=NO build
~~~

This last command checks compilation only. For deployment, select your team under Signing & Capabilities and use a unique bundle identifier. Adjust test identifiers if needed. Keep those edits local. Camera and Photos access require user permission. Back up any existing library before installing a development build. Older builds may not read a newer index.

真机测试需要自行选择开发团队及唯一标识。建议使用独立的测试图库，升级前完整备份，避免用旧版本覆盖新索引。模拟器通过不能证明真实拍摄、内存、功耗或发热表现。
