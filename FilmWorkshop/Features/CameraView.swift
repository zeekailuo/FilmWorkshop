import SwiftUI
import AVFoundation
import CoreMotion
import Photos
import UIKit

struct CameraView: View {
    @State private var confirmDiscard = false
    private var saves: CaptureSaveCoordinator { store.captureSaves }
    private var capturePhase: CaptureSaveCoordinator.CapturePhase { saves.phase }

    @Bindable var store: WorkshopStore
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var scenePhase
    @State private var controller = CameraSessionController()
    @State private var preferences = CameraPreferenceStore()
    @State private var flash: CameraFlashSelection = .off
    // Professional controls (CAM-02–05).
    @State private var proEnabled = false
    @State private var proTool: ProTool = .exposure
    @State private var controls = CameraControlState()
    @State private var limits = CameraControlLimits()
    @State private var settingsOpen = false
    @State private var showingEditor = false
    @State private var editorRecord: PhotoRecord?
    // Level (Core Motion).
    @State private var motion = CMMotionManager()
    @State private var levelDegrees: Double = 0
    @State private var focusReticle: (point: CGPoint, id: UUID)?

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()
            VStack(spacing: 0) {
                topBar.padding(.horizontal, 16).padding(.top, 8)
                previewArea
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                VStack(spacing: 8) {
                    filmStrip
                    bottomControls
                }
                .padding(.horizontal, 16).padding(.bottom, 6)
            }
        }
        .statusBarHidden(false)
        .task {
            controller.setFrameHandler()
            await controller.start()
            alignFormatWithCapabilities()
            controller.constrainZoom(for: activeFormat)
            limits = controller.controlLimits()
            startLevelUpdates()
        }
        .onChange(of: activeFormat) { _, format in controller.constrainZoom(for: format) }
        .confirmationDialog("放弃重试保存？尚未写入的照片将无法恢复。", isPresented: $confirmDiscard, titleVisibility: .visible) {
            Button("放弃重试", role: .destructive) { saves.discardFailed() }
            Button("取消", role: .cancel) {}
        }
        .onChange(of: controller.currentLensID) { _, _ in
            let newLimits = controller.controlLimits()
            limits = newLimits
            let reconciled = controls.reconciled(to: newLimits)
            controls = reconciled
            focusReticle = nil
            if !reconciled.isDefaultAuto {
                controller.applyControls(reconciled)
            }
        }
        .onChange(of: preferences.preferences.levelEnabled) { _, enabled in
            if enabled { startLevelUpdates() } else { stopLevelUpdates() }
        }
        .onDisappear {
            controller.stop()
            stopLevelUpdates()
        }
        .onChange(of: showingEditor) { _, opened in
            if opened {
                controller.setPreviewPaused(true)
                stopLevelUpdates()
            } else {
                controller.setPreviewPaused(false)
                startLevelUpdates()
            }
        }
        .fullScreenCover(isPresented: $showingEditor) {
            if let editorRecord {
                let current = store.photos.first(where: { $0.id == editorRecord.id }) ?? editorRecord
                NavigationStack { EditorView(model: .init(record: current, store: store)) }
            }
        }
        .onChange(of: scenePhase) { _, phase in
            if phase == .active { controller.handleSceneActivation() }
        }
    }

    // MARK: - Derived state

    private var formatResolution: (resolved: CaptureFormat, fallbackReason: String?) {
        CaptureFormatSupport.resolveFormat(
            preferred: preferences.preferences.format,
            available: controller.availableFormats
        )
    }

    private var activeFormat: CaptureFormat {
        formatResolution.resolved
    }

    private var nextRecipe: EditRecipe {
        preferences.preferences.captureRecipe(catalog: store.catalog)
    }

    // MARK: - Top bar (CAM-01)

    private var topBar: some View {
        HStack(alignment: .center, spacing: 12) {
            formatMenu.disabled(controller.isBusyCapturing)
            Spacer()
            CameraMeterReadout(controller: controller)
            Button {
                dismiss()
            } label: {
                Image(systemName: "chevron.down")
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundStyle(.white)
                    .frame(width: 30, height: 34)
            }
            .accessibilityLabel("收起相机，返回照片库")
            .disabled(capturePhase == .capturing || capturePhase == .saving)
            moreMenu
        }
    }

    private var formatMenu: some View {
        Menu {
            // Every format is listed (CAM-08/CAM-14): selectable when the
            // hardware supports it, otherwise greyed with the real reason.
            ForEach(CaptureFormat.allCases) { format in
                let support = CaptureFormatSupport.evaluate(format, probe: controller.probe)
                if support.enabled {
                    Button {
                        preferences.update { $0.format = format }
                    } label: {
                        if format == activeFormat {
                            Label(format.displayName, systemImage: "checkmark")
                        } else {
                            Text(format.displayName)
                        }
                    }
                } else {
                    Button {} label: {
                        Label("\(format.displayName) — \(support.unavailableReason ?? "不可用")",
                              systemImage: "circle.slash")
                    }
                    .disabled(true)
                }
            }
        } label: {
            VStack(alignment: .leading, spacing: 2) {
                Text(activeFormat.displayName)
                Text(mpLabel)
            }
            .font(.system(size: 12, weight: .semibold, design: .monospaced))
            .foregroundStyle(.white)
        }
        .accessibilityLabel("拍摄格式：\(activeFormat.displayName)，\(mpLabel)")
    }

    private var mpLabel: String {
        let mp = controller.megapixels(for: activeFormat)
        return mp > 0 ? "\(Int(mp.rounded())) MP" : "— MP"
    }

    private var moreMenu: some View {
        Menu {
            Menu("焦距") {
                if controller.lenses.isEmpty {
                    Text("当前无可用硬件镜头")
                } else {
                    ForEach(controller.lenses) { lens in
                        Button {
                            controller.selectLens(lens.id)
                        } label: {
                            let prefix = lens.isFront ? "前置 · " : ""
                            if lens.id == controller.currentLensID {
                                Label("\(prefix)\(lens.label)", systemImage: "checkmark")
                            } else {
                                Text("\(prefix)\(lens.label)")
                            }
                        }
                    }
                }
            }
            Toggle("构图网格", isOn: Binding(
                get: { preferences.preferences.gridEnabled },
                set: { enabled in preferences.update { prefs in prefs.gridEnabled = enabled } }))
            Toggle("水平仪", isOn: Binding(
                get: { preferences.preferences.levelEnabled },
                set: { enabled in
                    preferences.update { prefs in prefs.levelEnabled = enabled }
                    if enabled { startLevelUpdates() } else { stopLevelUpdates() }
                }))
            Button {
                settingsOpen = true
            } label: {
                Label("相机设置", systemImage: "gearshape")
            }
            Section {
                Text("直方图来自实时取景帧；打开照片后，按拍摄时选定的配方冲洗。")
                    .font(.caption)
            }
        } label: {
            Image(systemName: "ellipsis")
                .font(.system(size: 17, weight: .semibold))
                .foregroundStyle(.white)
                .frame(width: 34, height: 34)
        }
        .accessibilityLabel("更多相机选项")
        .sheet(isPresented: $settingsOpen) {
            CameraSettingsView(store: store, controller: controller, preferences: preferences)
        }
    }

    // MARK: - Preview area

    private var previewArea: some View {
        GeometryReader { proxy in
            ZStack {
                CameraPreviewView(session: controller.previewSession) { layerPoint, devicePoint in
                    guard controller.runState == .running else { return }
                    controls.focusAuto = true
                    let tapID = UUID()
                    focusReticle = (layerPoint, tapID)
                    controller.focus(atNormalizedPoint: devicePoint)
                    Task { @MainActor in
                        try? await Task.sleep(for: .seconds(1.2))
                        if focusReticle?.id == tapID {
                            withAnimation(.easeOut(duration: 0.25)) {
                                focusReticle = nil
                            }
                        }
                    }
                }
                .frame(width: proxy.size.width, height: proxy.size.height)
                .clipped()
                if let reticle = focusReticle, controller.runState == .running {
                    RoundedRectangle(cornerRadius: 4)
                        .stroke(WorkshopTheme.gold, lineWidth: 1.8)
                        .frame(width: 62, height: 62)
                        .position(reticle.point)
                        .allowsHitTesting(false)
                }
                if preferences.preferences.gridEnabled, controller.runState == .running {
                    CameraGridOverlay()
                }
                if preferences.preferences.levelEnabled, controller.runState == .running {
                    CameraLevelOverlay(degrees: levelDegrees)
                }
                if controller.runState == .running {
                    VStack {
                        HStack {
                            Text("实景")
                                .font(.system(size: 11, weight: .semibold))
                                .padding(.horizontal, 8).padding(.vertical, 3)
                                .background(.black.opacity(0.55), in: Capsule())
                                .foregroundStyle(.white.opacity(0.9))
                            Spacer()
                        }
                        Spacer()
                    }.padding(10)
                }
            }
            .overlay(alignment: .bottom) {
                VStack(spacing: 8) {
                    stateOverlay.frame(maxWidth: .infinity, maxHeight: .infinity)
                    if proEnabled { professionalPanel }
                    HStack {
                        flashButton.background(.black.opacity(0.58), in: Circle())
                        Spacer(minLength: 4)
                        lensRow
                        Spacer(minLength: 4)
                        flipButton.background(.black.opacity(0.58), in: Circle())
                    }
                }
                .padding(.horizontal, 12).padding(.bottom, 8)
            }
            .overlay(alignment: .top) { captureStatus.padding(.top, 6) }
        }
        .aspectRatio(3.0 / 4.0, contentMode: .fit)
        .clipped()
    }

    @ViewBuilder private var stateOverlay: some View {
        switch controller.runState {
        case .idle, .requestingPermission, .configuring:
            ProgressView("正在启动相机…").tint(.white)
        case .denied:
            permissionOverlay
        case .noCamera:
            VStack(spacing: 12) {
                Image(systemName: "camera.on.rectangle").font(.system(size: 40)).foregroundStyle(WorkshopTheme.muted)
                Text("此设备没有可用摄像头").font(.headline).foregroundStyle(.white)
                Text("拍摄功能需要真机；模拟器无相机硬件。").font(.footnote).foregroundStyle(WorkshopTheme.muted)
            }
        case .failed(let message):
            VStack(spacing: 12) {
                Text("相机启动失败").font(.headline).foregroundStyle(.white)
                Text(message).font(.footnote).foregroundStyle(WorkshopTheme.muted).multilineTextAlignment(.center)
                Button("重试") { Task { await controller.start() } }
                    .buttonStyle(.borderedProminent)
            }.padding(24)
        case .running:
            if controller.isInterrupted {
                Text("拍摄已被系统中断，画面恢复后继续")
                    .font(.footnote).foregroundStyle(.white)
                    .padding(10).background(.black.opacity(0.6), in: Capsule())
            }
        }
    }

    private var permissionOverlay: some View {
        VStack(spacing: 12) {
            Image(systemName: "lock.shield").font(.system(size: 40)).foregroundStyle(WorkshopTheme.muted)
            Text("需要相机权限").font(.headline).foregroundStyle(.white)
            Text("胶片工坊只在本地使用相机拍摄，照片不会上传。")
                .font(.footnote).foregroundStyle(WorkshopTheme.muted).multilineTextAlignment(.center)
            Button("打开系统设置") {
                if let url = URL(string: UIApplication.openSettingsURLString) {
                    UIApplication.shared.open(url)
                }
            }
            .buttonStyle(.borderedProminent)
        }.padding(24)
    }

    // MARK: - Professional panel (CAM-02–05)

    private var professionalPanel: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 8) {
                ForEach(ProTool.allCases, id: \.self) { tool in
                    Button {
                        proTool = tool
                    } label: {
                        Text(tool.rawValue)
                            .font(.system(size: 12, weight: .semibold))
                            .padding(.horizontal, 10).padding(.vertical, 6)
                            .background(proTool == tool ? WorkshopTheme.gold.opacity(0.25) : .black.opacity(0.4), in: Capsule())
                            .overlay(Capsule().stroke(proTool == tool ? WorkshopTheme.gold : .clear, lineWidth: 1))
                            .foregroundStyle(proTool == tool ? WorkshopTheme.gold : .white.opacity(0.8))
                    }
                    .accessibilityLabel("\(tool.rawValue)工具")
                    .accessibilityAddTraits(proTool == tool ? .isSelected : [])
                }
                Spacer()
            }
            proToolPanel
        }
        .padding(12)
        .background(.black.opacity(0.72), in: RoundedRectangle(cornerRadius: 14))
        .overlay(RoundedRectangle(cornerRadius: 14).stroke(.white.opacity(0.1), lineWidth: 1))
    }

    @ViewBuilder private var proToolPanel: some View {
        switch proTool {
        case .exposure:
            exposurePanel
        case .focus:
            focusPanel
        case .ev:
            evPanel
        case .whiteBalance:
            whiteBalancePanel
        }
    }

    private func autoButton(_ title: String, active: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .font(.system(size: 12, weight: .semibold))
                .padding(.horizontal, 12).padding(.vertical, 5)
                .background(active ? WorkshopTheme.gold.opacity(0.25) : .white.opacity(0.12), in: Capsule())
                .foregroundStyle(active ? WorkshopTheme.gold : .white.opacity(0.85))
        }
        .accessibilityAddTraits(active ? .isSelected : [])
    }

    private var exposurePanel: some View {
        let disabled = !limits.supportsCustomExposure || !limits.hasExposureRange
        return VStack(spacing: 8) {
            HStack {
                Text("快门").font(.system(size: 13, weight: .semibold)).foregroundStyle(.white)
                Text(controls.exposureAuto ? "自动" : ExposureReadout.shutterText(controls.shutterSeconds))
                    .font(.system(size: 13, design: .monospaced)).foregroundStyle(WorkshopTheme.gold)
                Spacer()
                autoButton("自动快门", active: controls.exposureAuto) {
                    controls.exposureAuto = true
                    controls.shutterSeconds = 0
                    controls.iso = 0
                    pushControls()
                }
            }
            CameraRuler(normalized: Binding(
                get: {
                    let seed = controls.exposureAuto ? max(controller.readout.exposureSeconds, ExposureScale.minShutterStop) : controls.shutterSeconds
                    return ExposureScale.normalizedShutter(seed, limits: limits)
                },
                set: { normalized in
                    controls.beginManualExposure(seedReadout: controller.readout, limits: limits)
                    controls.shutterSeconds = ExposureScale.shutterSeconds(normalized: normalized, limits: limits)
                    pushControls()
                }), disabled: disabled)
            HStack {
                Text("ISO").font(.system(size: 13, weight: .semibold)).foregroundStyle(.white)
                Text(controls.exposureAuto ? "自动" : "ISO \(Int(controls.iso.rounded()))")
                    .font(.system(size: 13, design: .monospaced)).foregroundStyle(WorkshopTheme.gold)
                Spacer()
                autoButton("自动 ISO", active: controls.exposureAuto) {
                    controls.exposureAuto = true
                    controls.shutterSeconds = 0
                    controls.iso = 0
                    pushControls()
                }
            }
            CameraRuler(normalized: Binding(
                get: {
                    let seed = controls.exposureAuto ? max(controller.readout.iso, limits.minISO) : controls.iso
                    guard limits.maxISO > limits.minISO else { return 0.5 }
                    return min(max((seed - limits.minISO) / (limits.maxISO - limits.minISO), 0), 1)
                },
                set: { normalized in
                    controls.beginManualExposure(seedReadout: controller.readout, limits: limits)
                    let raw = limits.minISO + (limits.maxISO - limits.minISO) * normalized
                    controls.iso = ExposureScale.snapISO(raw, within: limits)
                    pushControls()
                }), disabled: disabled)
        }
    }

    private var focusPanel: some View {
        let disabled = !limits.supportsLockedFocus
        return VStack(spacing: 8) {
            HStack {
                Text("对焦").font(.system(size: 13, weight: .semibold)).foregroundStyle(.white)
                Text(controls.focusAuto ? "自动" : String(format: "%.2f", controls.lensPosition))
                    .font(.system(size: 13, design: .monospaced)).foregroundStyle(WorkshopTheme.gold)
                Spacer()
                autoButton("自动", active: controls.focusAuto) {
                    controls.focusAuto = true
                    pushControls(forceContinuousFocus: true)
                }
            }
            CameraRuler(normalized: Binding(
                get: { controls.focusAuto ? controller.readout.lensPosition : controls.lensPosition },
                set: { normalized in
                    controls.beginManualFocus(seedPosition: controller.readout.lensPosition)
                    controls.lensPosition = min(max(normalized, 0), 1)
                    pushControls()
                }), disabled: disabled)
            Text(disabled ? "当前镜头不支持锁定焦距；仍可点按取景或使用自动对焦。" : "0～1 为镜头位置，不代表实际物距；点按取景可自动对焦。")
                .font(.caption2).foregroundStyle(WorkshopTheme.muted)
        }
    }

    private var evPanel: some View {
        let disabled = !limits.hasBiasRange
        return VStack(spacing: 8) {
            HStack {
                Text("曝光补偿").font(.system(size: 13, weight: .semibold)).foregroundStyle(.white)
                Text(ExposureReadout.evText(controls.biasEV))
                    .font(.system(size: 13, design: .monospaced)).foregroundStyle(WorkshopTheme.gold)
                Spacer()
                autoButton("归零", active: abs(controls.biasEV) < 0.05) {
                    controls.biasEV = 0
                    pushControls()
                }
            }
            CameraRuler(normalized: Binding(
                get: {
                    guard limits.hasBiasRange else { return 0.5 }
                    return (controls.biasEV - limits.minBiasEV) / (limits.maxBiasEV - limits.minBiasEV)
                },
                set: { normalized in
                    guard limits.hasBiasRange else { return }
                    let raw = limits.minBiasEV + (limits.maxBiasEV - limits.minBiasEV) * normalized
                    controls.biasEV = (raw * 10).rounded() / 10
                    pushControls()
                }), disabled: disabled)
            Text("拍摄曝光补偿独立于胶片曝光与后期数字曝光。")
                .font(.caption2).foregroundStyle(WorkshopTheme.muted)
        }
    }

    private var whiteBalancePanel: some View {
        let disabled = !limits.supportsLockedWhiteBalance
        return VStack(spacing: 8) {
            HStack {
                Text("色温").font(.system(size: 13, weight: .semibold)).foregroundStyle(.white)
                Text(controls.whiteBalanceAuto ? "自动" : "\(Int(controls.temperatureK)) K")
                    .font(.system(size: 13, design: .monospaced)).foregroundStyle(WorkshopTheme.gold)
                Text(controls.whiteBalanceAuto ? "" : "色调 \(Int(controls.tint))")
                    .font(.system(size: 13, design: .monospaced)).foregroundStyle(WorkshopTheme.gold)
                Spacer()
                autoButton("自动", active: controls.whiteBalanceAuto) {
                    controls.whiteBalanceAuto = true
                    pushControls()
                }
            }
            CameraRuler(normalized: Binding(
                get: { min(max((controls.temperatureK - 2500) / 6000, 0), 1) },
                set: { normalized in
                    controls.whiteBalanceAuto = false
                    controls.temperatureK = (2500 + 6000 * normalized).rounded()
                    pushControls()
                }), disabled: disabled)
            CameraRuler(normalized: Binding(
                get: { min(max((controls.tint + 150) / 300, 0), 1) },
                set: { normalized in
                    controls.whiteBalanceAuto = false
                    controls.tint = ((-150 + 300 * normalized) / 5).rounded() * 5
                    pushControls()
                }), disabled: disabled)
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    ForEach(WhiteBalancePreset.allCases, id: \.self) { preset in
                        Button {
                            controls.whiteBalanceAuto = false
                            controls.temperatureK = preset.temperatureK
                            controls.tint = preset.tint
                            pushControls()
                        } label: {
                            Text(preset.displayName)
                                .font(.system(size: 12, weight: .medium))
                                .padding(.horizontal, 10).padding(.vertical, 5)
                                .background(.white.opacity(0.1), in: Capsule())
                                .foregroundStyle(.white.opacity(0.85))
                        }
                        .disabled(disabled)
                        .accessibilityLabel("白平衡预设\(preset.displayName)")
                    }
                }
            }
        }
    }

    /// Sends the current control state to the device (clamped there to the
    /// reported limits); the top-bar readout keeps showing actual values.
    private func pushControls(forceContinuousFocus: Bool = false) {
        controller.applyControls(controls, forceContinuousFocus: forceContinuousFocus)
    }

    // MARK: - Level (Core Motion)

    private func startLevelUpdates() {
        guard preferences.preferences.levelEnabled, motion.isDeviceMotionAvailable, !motion.isDeviceMotionActive else { return }
        motion.deviceMotionUpdateInterval = 0.1
        let updates = OperationQueue()
        updates.qualityOfService = .utility
        motion.startDeviceMotionUpdates(to: updates) { data, _ in
            guard let gravity = data?.gravity else { return }
            let degrees = CameraLevel.rollDegrees(gravityX: gravity.x, gravityY: gravity.y)
            Task { @MainActor in self.levelDegrees = degrees }
        }
    }

    private func stopLevelUpdates() {
        motion.stopDeviceMotionUpdates()
    }

    @ViewBuilder private var captureStatus: some View {
        HStack(spacing: 10) {
            switch capturePhase {
            case .idle:
                if let fallback = formatResolution.fallbackReason {
                    Label(fallback, systemImage: "exclamationmark.triangle")
                        .font(.footnote)
                        .foregroundStyle(WorkshopTheme.gold)
                        .lineLimit(1)
                } else if activeFormat.requiresNativeZoom {
                    Text("RAW 使用镜头原生焦距").font(.footnote).foregroundStyle(.white)
                }
            case .capturing:
                Label("拍摄中…", systemImage: "camera.shutter.button").font(.footnote).foregroundStyle(.white)
            case .saving:
                ProgressView().controlSize(.small)
                Text("保存原始文件…").font(.footnote).foregroundStyle(.white)
            case .saved:
                Label("已保存原件，打开照片后冲洗", systemImage: "checkmark.circle").font(.footnote).foregroundStyle(WorkshopTheme.gold)
            case .captureFailed(let message):
                Text(message).font(.footnote).foregroundStyle(.red).lineLimit(2)
                Button("重新拍摄") {
                    saves.resetFailure()
                }.font(.footnote).buttonStyle(.bordered)
            case .saveFailed(let message):
                Text(message).font(.footnote).foregroundStyle(.red).lineLimit(2)
                Button("重试保存") { retrySave() }.font(.footnote).buttonStyle(.bordered)
                Button("放弃") {
                    confirmDiscard = true
                }.font(.footnote).buttonStyle(.bordered)
            }
        }
        .frame(height: 22)
    }

    private var flashButton: some View {
        Button {
            flash = CameraFlashSelection.allCases[(CameraFlashSelection.allCases.firstIndex(of: flash)! + 1) % 3]
        } label: {
            Image(systemName: flashIcon)
                .font(.system(size: 18, weight: .medium))
                .foregroundStyle(flash == .off ? .white : WorkshopTheme.gold)
                .frame(width: 40, height: 40)
        }
        .disabled(!controller.activeDeviceHasFlash || activeFormat.isRAWFamily)
        .accessibilityLabel("闪光灯：\(activeFormat.isRAWFamily ? "RAW 拍摄不可用" : flash.displayName)")
    }

    private var flashIcon: String {
        switch flash {
        case .auto: "bolt.badge.automatic"
        case .on: "bolt.fill"
        case .off: "bolt.slash"
        }
    }

    @ViewBuilder private var lensRow: some View {
        if controller.currentLens?.isFront == true {
            Text(controller.currentLens?.name ?? "前置")
                .font(.footnote.weight(.semibold)).foregroundStyle(.white)
                .padding(.horizontal, 12).padding(.vertical, 6)
                .background(.black.opacity(0.58), in: Capsule())
        } else {
            let rear = controller.lenses.filter { !$0.isFront }
            if !rear.isEmpty {
                CameraLensDial(lenses: rear, activeID: controller.currentLensID,
                               focalLength: controller.focalLength, range: activeFormat.requiresNativeZoom ? nil : controller.zoomRange,
                               select: controller.selectLens, zoom: controller.zoom)
                    .disabled(controller.isCapturing)
            }
            #if DEBUG && targetEnvironment(simulator)
            let arguments = ProcessInfo.processInfo.arguments
            if rear.isEmpty && arguments.contains("--uitest-fixture") && arguments.contains("--uitest-lens-dial") {
                CameraLensDialFixture()
            }
            #endif
        }
    }

    private var flipButton: some View {
        Button {
            controller.flipCamera()
        } label: {
            Image(systemName: "arrow.triangle.2.circlepath.camera")
                .font(.system(size: 18, weight: .medium))
                .foregroundStyle(.white)
                .frame(width: 40, height: 40)
        }
        .disabled(controller.isBusyCapturing)
        .accessibilityLabel("前后摄像头切换")
    }

    private var filmStrip: some View {
        VStack(alignment: .leading, spacing: 6) {
            FilmBrowser(groups: store.catalog.filmGroups(), selectedID: preferences.preferences.effectiveFilmID()) { film in
                filmChip(film)
            }
            PrintChoiceMenu(recipe: nextRecipe, catalog: store.catalog) {
                preferences.update { $0.autoMatchPrint = true }
            } scan: {
                preferences.update { $0.autoMatchPrint = false; $0.manualScan = true }
            } choosePaper: { paper in
                preferences.update { $0.autoMatchPrint = false; $0.manualScan = false; $0.paperID = paper.id }
            }
        }
    }

    private func filmChip(_ film: Stock) -> some View {
        let selected = film.id == preferences.preferences.effectiveFilmID()
        return Button {
            preferences.update { prefs in
                prefs.lastFilmID = film.id
                // Tapping the strip is an explicit per-shot choice: switch a
                // fixed default policy to "last used" so the tap takes effect.
                if prefs.filmPolicy == .fixed { prefs.filmPolicy = .lastUsed }
            }
        } label: {
            VStack(alignment: .leading, spacing: 3) {
                Text(film.name).font(.system(size: 12, weight: .semibold)).lineLimit(1)
                Text("\(film.category) · ISO \(film.iso ?? 0)")
                    .font(.system(size: 10, design: .monospaced))
                    .foregroundStyle(.secondary)
            }
            .padding(.horizontal, 12).padding(.vertical, 7)
            .background(selected ? WorkshopTheme.gold.opacity(0.2) : .black.opacity(0.45), in: RoundedRectangle(cornerRadius: 9))
            .overlay(RoundedRectangle(cornerRadius: 9).stroke(selected ? WorkshopTheme.gold : .white.opacity(0.12), lineWidth: 1))
            .foregroundStyle(selected ? WorkshopTheme.gold : .white.opacity(0.9))
        }
        .accessibilityLabel("胶片 \(film.name)")
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    private var bottomControls: some View {
        HStack {
            recentPhotoButton
            Spacer()
            shutterButton
            Spacer()
            Button {
                proEnabled.toggle()
                if proEnabled { limits = controller.controlLimits() }
            } label: {
                Image(systemName: "slider.horizontal.3")
                    .font(.system(size: 18, weight: .semibold))
                    .foregroundStyle(proEnabled ? WorkshopTheme.gold : .white)
                    .frame(width: 40, height: 40)
                    .background(proEnabled ? WorkshopTheme.gold.opacity(0.2) : .black.opacity(0.5), in: Circle())
                    .overlay(Circle().stroke(proEnabled ? WorkshopTheme.gold : .clear, lineWidth: 1))
            }
            .accessibilityLabel(proEnabled ? "关闭专业模式" : "打开专业模式")
            .accessibilityAddTraits(proEnabled ? .isSelected : [])
        }
        .padding(.horizontal, 26)
    }

    private var recentPhotoButton: some View {
        Button {
            if let first = store.photos.first {
                editorRecord = first
                showingEditor = true
            }
        } label: {
            Group {
                if let first = store.photos.first, let image = store.thumbnails[first.id] {
                    Image(uiImage: image).resizable().scaledToFill()
                } else {
                    Image(systemName: "photo.on.rectangle.angled")
                        .font(.system(size: 18)).foregroundStyle(WorkshopTheme.muted)
                }
            }
            .frame(width: 44, height: 44)
            .background(.black.opacity(0.5), in: RoundedRectangle(cornerRadius: 9))
            .overlay(RoundedRectangle(cornerRadius: 9).stroke(.white.opacity(0.25), lineWidth: 1))
            .clipped()
        }
        .accessibilityLabel("最近照片，打开编辑器")
        .task(id: store.thumbnails.request(store.photos.first)) {
            if let id = store.photos.first?.id { await store.refreshThumbnail(id) }
        }
    }

    private var shutterButton: some View {
        Button {
            shoot()
        } label: {
            ZStack {
                Circle().stroke(.white, lineWidth: 4).frame(width: 72, height: 72)
                Circle()
                    .fill(capturePhase == .capturing ? .white.opacity(0.25) : .white)
                    .frame(width: 60, height: 60)
            }
        }
        .disabled(!canShoot)
        .accessibilityLabel("快门")
    }

    // MARK: - Capture pipeline

    /// A capture failure allows a retake. A save failure keeps the shutter
    /// blocked until the pending original is saved or explicitly discarded.
    private var canShoot: Bool {
        controller.runState == .running && !controller.isBusyCapturing
            && saves.canCapture && store.recoveryNotice == nil
    }

    private func shoot() {
        guard canShoot, saves.begin() else { return }
        let timer = WorkshopDiagnostics.Span(.capture)
        let takenAt = Date()
        let snapshot = CaptureSnapshot(format: activeFormat, recipe: nextRecipe)
        let flashAtShutter = flash
        let customExposure = !controls.exposureAuto
        Task {
            do {
                let data = try await controller.capturePhoto(as: snapshot.format, flash: flashAtShutter,
                                                              customExposureActive: customExposure)
                timer.end()
                if let result = await saves.receive(data, snapshot: snapshot, takenAt: takenAt, store: store) {
                    finalizeSavedCapture(result)
                }
            } catch { timer.end(.failed); saves.captureFailed(error) }
        }
    }

    private func retrySave() {
        Task {
            if let result = await saves.retry(store: store) { finalizeSavedCapture(result) }
        }
    }

    private func finalizeSavedCapture(_ result: CaptureSaveCoordinator.Saved) {
        if preferences.preferences.hapticsOn {
            UIImpactFeedbackGenerator(style: .medium).impactOccurred()
        }
        if preferences.preferences.saveToPhotos, let path = result.record.originalFile {
            saveToSystemLibrary(store.root.appendingPathComponent(path), name: "\(result.record.name).\(result.record.format.lowercased())")
        }
    }

    private func alignFormatWithCapabilities() {
        let resolution = CaptureFormatSupport.resolveFormat(
            preferred: preferences.preferences.format,
            available: controller.availableFormats)
        if resolution.fallbackReason != nil {
            preferences.update { $0.format = resolution.resolved }
        }
    }

    /// Optional copy into the system photo library (CAM-07 toggle). Fire and
    /// forget: capture success never depends on it, and failures surface in
    /// the library alert without touching the capture record.
    private func saveToSystemLibrary(_ file: URL, name: String) {
        PHPhotoLibrary.requestAuthorization(for: .addOnly) { @Sendable status in
            guard status == .authorized || status == .limited else {
                Task { @MainActor in store.message = "未获得相册写入权限，照片未存入系统相册（App 内原件不受影响）。" }
                return
            }
            PHPhotoLibrary.shared().performChanges { @Sendable in
                let options = PHAssetResourceCreationOptions()
                options.originalFilename = name
                PHAssetCreationRequest.forAsset().addResource(with: .photo, fileURL: file, options: options)
            } completionHandler: { @Sendable success, error in
                if !success {
                    Task { @MainActor in
                        store.message = "存入系统相册失败：\(error?.localizedDescription ?? "未知错误")。App 内原件不受影响。"
                    }
                }
            }
        }
    }
}

extension CameraSessionController {
    var isBusyCapturing: Bool { isCapturing || isSwitchingLens }
}
