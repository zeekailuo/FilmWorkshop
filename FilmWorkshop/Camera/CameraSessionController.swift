import Foundation
import AVFoundation
import os

/// Lock-guarded reference to the active capture device for thread-safe
/// exposure readout without reading `CaptureCore.videoInput` off-queue.
private final class LockedDeviceBox: @unchecked Sendable {
    private let lock = NSLock()
    private var device: AVCaptureDevice?

    func set(_ device: AVCaptureDevice?) {
        lock.lock()
        self.device = device
        lock.unlock()
    }

    func readout() -> ExposureReadout {
        lock.lock()
        defer { lock.unlock() }
        guard let device else { return ExposureReadout() }
        let lensPos = device.lensPosition.isFinite ? min(max(Double(device.lensPosition), 0), 1) : 0.5
        return ExposureReadout(
            iso: Double(device.iso),
            exposureSeconds: device.exposureDuration.seconds,
            lensPosition: lensPos)
    }
}

/// Per-capture lifecycle state machine ensuring a capture continuation resolves
/// at most once across `didFinishProcessingPhoto`, `didFinishCaptureFor`,
/// `stop()`, and session runtime errors.
final class PhotoCaptureFlight: @unchecked Sendable {
    let requestID: UUID
    private let lock = OSAllocatedUnfairLock()
    private var photoData: Data?
    private var processingError: String?
    private var resolved = false
    private var onResolve: (@Sendable (Result<Data, EngineFailure>) -> Void)?

    init(requestID: UUID = UUID(), onResolve: @escaping @Sendable (Result<Data, EngineFailure>) -> Void) {
        self.requestID = requestID
        self.onResolve = onResolve
    }

    func recordProcessedPhoto(data: Data?, errorMessage: String?) {
        lock.withLock {
            guard !resolved else { return }
            if let errorMessage {
                if processingError == nil { processingError = errorMessage }
            } else if let data, !data.isEmpty {
                photoData = data
            }
        }
    }

    func completeCapture(errorMessage: String?) {
        let resolution: (Result<Data, EngineFailure>, (@Sendable (Result<Data, EngineFailure>) -> Void)?)? = lock.withLock {
            guard !resolved else { return nil }
            resolved = true
            let callback = onResolve
            onResolve = nil
            if let errorMessage {
                return (.failure(EngineFailure(message: errorMessage)), callback)
            } else if let processingError {
                return (.failure(EngineFailure(message: processingError)), callback)
            } else if let photoData, !photoData.isEmpty {
                return (.success(photoData), callback)
            } else {
                return (.failure(EngineFailure(message: "拍摄失败，未收到图像数据")), callback)
            }
        }
        resolution?.1?(resolution!.0)
    }

    func cancel(reason: String) {
        let callback: (@Sendable (Result<Data, EngineFailure>) -> Void)? = lock.withLock {
            guard !resolved else { return nil }
            resolved = true
            let cb = onResolve
            onResolve = nil
            return cb
        }
        callback?(.failure(EngineFailure(message: reason)))
    }
}

private final class CaptureFlightDelegate: NSObject, AVCapturePhotoCaptureDelegate, @unchecked Sendable {
    let flight: PhotoCaptureFlight
    private let onCleanup: @Sendable () -> Void

    init(flight: PhotoCaptureFlight, onCleanup: @escaping @Sendable () -> Void) {
        self.flight = flight
        self.onCleanup = onCleanup
    }

    func photoOutput(_ output: AVCapturePhotoOutput,
                     didFinishProcessingPhoto photo: AVCapturePhoto,
                     error: Error?) {
        let data = error == nil ? photo.fileDataRepresentation() : nil
        flight.recordProcessedPhoto(data: data, errorMessage: error?.localizedDescription)
    }

    func photoOutput(_ output: AVCapturePhotoOutput,
                     didFinishCaptureFor resolvedSettings: AVCaptureResolvedPhotoSettings,
                     error: Error?) {
        flight.completeCapture(errorMessage: error?.localizedDescription)
        onCleanup()
    }
}

/// Owns the AVCaptureSession, its outputs and the current device input.
/// Every blocking session operation — begin/commit configuration,
/// startRunning, stopRunning, input swaps, capture dispatch — runs on an
/// internal serial queue and never on the main actor (audit finding C-07).
/// Queue-owned AVFoundation objects stay strictly confined to `queue`.
final class CaptureCore: @unchecked Sendable {
    private let queue = DispatchQueue(label: "local.filmworkshop.camera.session", qos: .userInitiated)
    private let queueKey = DispatchSpecificKey<UInt8>()
    let session = AVCaptureSession()
    private let photoOutput = AVCapturePhotoOutput()
    private let videoDataOutput = AVCaptureVideoDataOutput()
    private var videoInput: AVCaptureDeviceInput?
    private var discoveredLenses: [CameraLens] = []
    private var devicesByID: [String: AVCaptureDevice] = [:]
    private var lastAttachError: String?

    private let lockedDevice = LockedDeviceBox()
    private let lockedLimits = OSAllocatedUnfairLock(initialState: CameraControlLimits())
    private let activeDelegatesLock = OSAllocatedUnfairLock()
    private var activeDelegates: [Int64: CaptureFlightDelegate] = [:]
    private var currentDimensionPlan = CaptureDimensionPlan()

    init() {
        queue.setSpecific(key: queueKey, value: 1)
    }

    /// Sendable snapshot of the session state after a configuration pass.
    struct Outcome: Sendable {
        var lenses: [CameraLens] = []
        var zoomFactor = 1.0
        var attachedLensID: String?
        var attachedHasFlash = false
        var attachFailed = false
        var failureMessage: String?
        var probe = CameraCapabilityProbe()
        var megapixels: Double = 0
        var dimensionPlan = CaptureDimensionPlan()
        var controlLimits = CameraControlLimits()
    }

    // MARK: - Configuration

    func configure(sink: CameraFrameSink, completion: @escaping @Sendable (Outcome) -> Void) {
        queue.async { [self] in
            session.beginConfiguration()
            if session.canSetSessionPreset(.photo) { session.sessionPreset = .photo }

            // Enumerate real hardware; 35 mm-equivalent focal lengths come
            // from the devices (nominalFocalLengthIn35mmFilm matches the
            // EXIF FocalLengthIn35mmFormat entry). Nothing about iPhone
            // lenses is hardcoded.
            let rear = AVCaptureDevice.DiscoverySession(
                deviceTypes: [.builtInWideAngleCamera, .builtInUltraWideCamera, .builtInTelephotoCamera],
                mediaType: .video, position: .back).devices
                .sorted { $0.nominalFocalLengthIn35mmFilm < $1.nominalFocalLengthIn35mmFilm }
            let front = AVCaptureDevice.DiscoverySession(
                deviceTypes: [.builtInWideAngleCamera],
                mediaType: .video, position: .front).devices
            let devices = rear + front
            devicesByID = Dictionary(uniqueKeysWithValues: devices.map { ($0.uniqueID, $0) })

            var outcome = Outcome()
            discoveredLenses = devices.map {
                CameraLens(id: $0.uniqueID, name: $0.localizedName,
                           focalLength35mm: Int($0.nominalFocalLengthIn35mmFilm.rounded()), position: $0.position)
            }
            guard let first = rear.first(where: { $0.deviceType == .builtInWideAngleCamera }) ?? devices.first else {
                session.commitConfiguration()
                lockedDevice.set(nil)
                complete(&outcome)
                completion(outcome)  // no devices (e.g. simulator): empty outcome
                return
            }
            // A retry after a failed start must not stack a second input.
            if videoInput == nil, !attach(device: first) {
                outcome.attachFailed = true
                outcome.failureMessage = lastAttachError
            }
            if !outcome.attachFailed {
                if session.canAddOutput(photoOutput) { session.addOutput(photoOutput) }
                if session.canAddOutput(videoDataOutput) {
                    videoDataOutput.videoSettings = [
                        kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange
                    ]
                    videoDataOutput.alwaysDiscardsLateVideoFrames = true
                    videoDataOutput.setSampleBufferDelegate(sink, queue: sink.queue)
                    session.addOutput(videoDataOutput)
                }
                photoOutput.maxPhotoQualityPrioritization = .quality
                configureOutputForActiveDevice()
            }
            session.commitConfiguration()
            if !outcome.attachFailed {
                enableProRAWIfSupported()
                updatePhotoRotation()
            }
            complete(&outcome)
            completion(outcome)
        }
    }

    func selectLens(id: String, factor: Double, completion: @escaping @Sendable (Outcome) -> Void) {
        queue.async { [self] in
            var outcome = Outcome()
            if videoInput?.device.uniqueID != id {
                session.beginConfiguration()
                let previous = videoInput
                if let previous {
                    session.removeInput(previous)
                    videoInput = nil
                }
                if let device = devicesByID[id], attach(device: device) {
                    configureOutputForActiveDevice()
                } else if let previous {
                    // Keep the camera usable: restore the previous input.
                    if session.canAddInput(previous) {
                        session.addInput(previous)
                        videoInput = previous
                        lockedDevice.set(previous.device)
                        configureOutputForActiveDevice()
                    } else {
                        lockedDevice.set(nil)
                    }
                    outcome.failureMessage = lastAttachError
                } else {
                    lockedDevice.set(nil)
                }
                session.commitConfiguration()
                if videoInput != nil {
                    enableProRAWIfSupported()
                    updatePhotoRotation()
                }
            }
            if let device = videoInput?.device, device.uniqueID == id {
                do {
                    try device.lockForConfiguration()
                    defer { device.unlockForConfiguration() }
                    device.videoZoomFactor = min(device.maxAvailableVideoZoomFactor, max(device.minAvailableVideoZoomFactor, CGFloat(factor)))
                } catch {
                    outcome.failureMessage = error.localizedDescription
                }
            }
            complete(&outcome)
            completion(outcome)
        }
    }

    // MARK: - Running state

    func startRunning(completion: @escaping @Sendable (Bool) -> Void) {
        queue.async { [self] in
            session.startRunning()
            completion(session.isRunning)
        }
    }

    /// Safe to call repeatedly; no-ops while the session runs.
    func ensureRunning() {
        queue.async { [self] in
            if !session.isRunning { session.startRunning() }
        }
    }

    func stopRunning() {
        queue.async { [self] in
            session.stopRunning()
        }
    }

    // MARK: - Capture

    /// Why a requested capture format cannot be built on this setup.
    enum CapturePreparationError: LocalizedError {
        case codecUnavailable
        case rawUnavailable
        case highResolutionUnavailable

        var errorDescription: String? {
            switch self {
            case .codecUnavailable: "此设备或当前镜头不支持该编码格式"
            case .rawUnavailable: "此设备或当前镜头不支持 RAW (DNG) 输出"
            case .highResolutionUnavailable: "当前镜头无法提供原生高分辨率输出"
            }
        }
    }

    /// Builds capture settings on the serial capture queue so queries against
    /// `photoOutput` and `videoInput` are strictly queue-confined.
    func makePhotoSettings(for format: CaptureFormat,
                           flash: CameraFlashSelection,
                           customExposureActive: Bool = false) throws -> AVCapturePhotoSettings {
        if DispatchQueue.getSpecific(key: queueKey) == 1 {
            return try makePhotoSettingsOnQueue(for: format, flash: flash, customExposureActive: customExposureActive)
        }
        return try queue.sync {
            try makePhotoSettingsOnQueue(for: format, flash: flash, customExposureActive: customExposureActive)
        }
    }

    private func makePhotoSettingsOnQueue(for format: CaptureFormat,
                                          flash: CameraFlashSelection,
                                          customExposureActive: Bool = false) throws -> AVCapturePhotoSettings {
        let plan = currentDimensionPlan
        if format.isRAWFamily {
            let rawTypes = photoOutput.availableRawPhotoPixelFormatTypes
            guard let pixelFormat = RawFormatSelection.pixelFormat(
                for: format,
                availableRawTypes: rawTypes,
                isProRAW: { AVCapturePhotoOutput.isAppleProRAWPixelFormat($0) },
                isBayerRAW: { AVCapturePhotoOutput.isBayerRAWPixelFormat($0) }
            ) else {
                throw CapturePreparationError.rawUnavailable
            }
            if format.requiresNativeZoom, videoInput?.device.videoZoomFactor != 1 {
                throw EngineFailure(message: "RAW 需要原生焦距，请重新选择镜头后拍摄。")
            }
            let settings = AVCapturePhotoSettings(rawPixelFormatType: pixelFormat)
            try applyTargetDimensions(for: format, plan: plan, to: settings)
            if !format.isProRAW || customExposureActive {
                settings.photoQualityPrioritization = .speed
            }
            return settings
        }
        guard let codec = format.photoCodec, photoOutput.availablePhotoCodecTypes.contains(codec) else {
            throw CapturePreparationError.codecUnavailable
        }
        let settings = AVCapturePhotoSettings(format: [AVVideoCodecKey: codec])
        try applyTargetDimensions(for: format, plan: plan, to: settings)
        if customExposureActive {
            settings.photoQualityPrioritization = .speed
        }
        if videoInput?.device.hasFlash ?? false { settings.flashMode = flash.photoMode }
        return settings
    }

    private func applyTargetDimensions(for format: CaptureFormat,
                                       plan: CaptureDimensionPlan,
                                       to settings: AVCapturePhotoSettings) throws {
        guard let target = plan.targetDimensions(for: format) else {
            if format.isHighResolution { throw CapturePreparationError.highResolutionUnavailable }
            return
        }
        let maxAllowed = photoOutput.maxPhotoDimensions
        guard target.width <= maxAllowed.width, target.height <= maxAllowed.height else {
            if format.isHighResolution { throw CapturePreparationError.highResolutionUnavailable }
            return
        }
        settings.maxPhotoDimensions = target.cmDimensions
    }

    private func releaseDelegate(for uniqueID: Int64) {
        activeDelegatesLock.withLock { _ = activeDelegates.removeValue(forKey: uniqueID) }
    }

    func capturePhoto(for format: CaptureFormat,
                      flash: CameraFlashSelection,
                      customExposureActive: Bool = false,
                      flight: PhotoCaptureFlight) {
        queue.async { [self] in
            do {
                let settings = try makePhotoSettingsOnQueue(
                    for: format,
                    flash: flash,
                    customExposureActive: customExposureActive)
                let uniqueID = settings.uniqueID
                let delegate = CaptureFlightDelegate(flight: flight) { [weak self] in
                    self?.releaseDelegate(for: uniqueID)
                }
                activeDelegatesLock.withLock { activeDelegates[uniqueID] = delegate }
                photoOutput.capturePhoto(with: settings, delegate: delegate)
            } catch let error as CapturePreparationError {
                flight.cancel(reason: error.errorDescription ?? "\(format.displayName) 在当前镜头不可用")
            } catch {
                flight.cancel(reason: error.localizedDescription)
            }
        }
    }

    // MARK: - Thread-safe snapshots of device / limits state

    func currentReadout() -> ExposureReadout {
        lockedDevice.readout()
    }

    func controlLimits() -> CameraControlLimits {
        lockedLimits.withLock { $0 }
    }

    /// Real control ranges of the active device + format. Queue-confined.
    private func readControlLimitsOnQueue() -> CameraControlLimits {
        guard let device = videoInput?.device else { return CameraControlLimits() }
        let format = device.activeFormat
        let minShutter = format.minExposureDuration.seconds
        let maxShutter = format.maxExposureDuration.seconds
        return CameraControlLimits(
            minISO: Double(format.minISO),
            maxISO: Double(format.maxISO),
            minShutterSeconds: minShutter.isFinite ? max(minShutter, 0) : 0,
            maxShutterSeconds: maxShutter.isFinite ? max(maxShutter, 0) : 0,
            minBiasEV: Double(device.minExposureTargetBias),
            maxBiasEV: Double(device.maxExposureTargetBias),
            supportsCustomExposure: device.isExposureModeSupported(.custom),
            supportsLockedFocus: device.isFocusModeSupported(.locked),
            supportsLockedWhiteBalance: device.isWhiteBalanceModeSupported(.locked))
    }

    // MARK: - Professional controls (queue-confined application)

    func applyControls(_ state: CameraControlState,
                       forceContinuousFocus: Bool = false,
                       completion: @escaping @Sendable (Bool) -> Void) {
        queue.async { [self] in
            guard let device = videoInput?.device else {
                completion(false)
                return
            }
            do { try device.lockForConfiguration() } catch {
                completion(false)
                return
            }
            defer { device.unlockForConfiguration() }
            let limits = readControlLimitsOnQueue()
            let clamped = state.clamped(to: limits)

            // Exposure: continuous auto, or custom duration + ISO. Requests
            // outside the format range are clamped above, never faked.
            if limits.supportsCustomExposure {
                if clamped.exposureAuto {
                    if device.exposureMode != .continuousAutoExposure,
                       device.isExposureModeSupported(.continuousAutoExposure) {
                        device.exposureMode = .continuousAutoExposure
                    }
                } else {
                    let duration = CMTime(seconds: clamped.shutterSeconds, preferredTimescale: 1_000_000)
                    device.setExposureModeCustom(duration: duration, iso: Float(clamped.iso))
                }
            }

            // Capture EV compensation applies in both auto and custom modes;
            // it is the camera's own bias, distinct from film/print/grade EV.
            if limits.hasBiasRange, abs(device.exposureTargetBias - Float(clamped.biasEV)) > 0.001 {
                device.setExposureTargetBias(Float(clamped.biasEV))
            }

            // Focus: continuous auto or locked lens position (0...1
            // normalized, never presented as a distance). Preserve one-shot
            // tap-to-focus lock (.autoFocus) unless returning to continuous AF.
            if limits.supportsLockedFocus {
                if clamped.focusAuto {
                    if (forceContinuousFocus || device.focusMode == .locked),
                       device.focusMode != .continuousAutoFocus,
                       device.isFocusModeSupported(.continuousAutoFocus) {
                        device.focusMode = .continuousAutoFocus
                    }
                } else {
                    device.setFocusModeLocked(lensPosition: Float(clamped.lensPosition))
                }
            }

            // White balance: continuous auto or locked gains converted from
            // temperature/tint, clamped into the device's gain range.
            if limits.supportsLockedWhiteBalance {
                if clamped.whiteBalanceAuto {
                    if device.whiteBalanceMode != .continuousAutoWhiteBalance,
                       device.isWhiteBalanceModeSupported(.continuousAutoWhiteBalance) {
                        device.whiteBalanceMode = .continuousAutoWhiteBalance
                    }
                } else {
                    let temperatureAndTint = AVCaptureDevice.WhiteBalanceTemperatureAndTintValues(
                        temperature: Float(clamped.temperatureK), tint: Float(clamped.tint))
                    let gains = WhiteBalanceMath.clampGains(
                        device.deviceWhiteBalanceGains(for: temperatureAndTint),
                        maxGain: device.maxWhiteBalanceGain)
                    device.setWhiteBalanceModeLocked(with: gains)
                }
            }
            completion(true)
        }
    }

    /// Tap-to-focus at a normalized preview point (0...1, top-left origin).
    /// Leaves manual focus: an explicit tap asks the autofocus to acquire.
    func focus(at point: CGPoint, completion: @escaping @Sendable (Bool) -> Void) {
        queue.async { [self] in
            guard let device = videoInput?.device,
                  device.isFocusPointOfInterestSupported,
                  device.isFocusModeSupported(.autoFocus) else {
                completion(false)
                return
            }
            do { try device.lockForConfiguration() } catch {
                completion(false)
                return
            }
            defer { device.unlockForConfiguration() }
            device.focusPointOfInterest = point
            device.focusMode = .autoFocus
            if device.isExposurePointOfInterestSupported, device.isExposureModeSupported(.continuousAutoExposure) {
                device.exposurePointOfInterest = point
                if device.exposureMode == .continuousAutoExposure || device.exposureMode == .autoExpose {
                    device.exposureMode = .continuousAutoExposure
                }
            }
            completion(true)
        }
    }

    // MARK: - Queue-confined helpers

    /// Attaches `device` as the session input. Queue-confined.
    private func attach(device: AVCaptureDevice) -> Bool {
        let input: AVCaptureDeviceInput
        do { input = try AVCaptureDeviceInput(device: device) }
        catch {
            lastAttachError = "无法连接相机：\(error.localizedDescription)"
            return false
        }
        guard session.canAddInput(input) else {
            lastAttachError = "当前相机输入无法加入会话"
            return false
        }
        session.addInput(input)
        videoInput = input
        lockedDevice.set(device)
        lastAttachError = nil
        return true
    }

    private func configureOutputForActiveDevice() {
        guard let format = videoInput?.device.activeFormat else {
            currentDimensionPlan = CaptureDimensionPlan()
            return
        }
        let supported = format.supportedMaxPhotoDimensions.map {
            CapturePixelSize(width: $0.width, height: $0.height)
        }
        let plan = CaptureDimensionPlan.build(from: supported)
        currentDimensionPlan = plan
        if let maxDim = plan.outputMax?.cmDimensions {
            photoOutput.maxPhotoDimensions = maxDim
        }
        enableProRAWIfSupported()
    }

    private func enableProRAWIfSupported() {
        if photoOutput.isAppleProRAWSupported && !photoOutput.isAppleProRAWEnabled {
            photoOutput.isAppleProRAWEnabled = true
        }
    }

    /// Portrait-locked app: 90° turns the sensor's landscape frames into
    /// upright photo files. Metadata-based, nothing baked into pixels.
    private func updatePhotoRotation() {
        if let connection = photoOutput.connection(with: .video),
           connection.isVideoRotationAngleSupported(90) {
            connection.videoRotationAngle = 90
        }
    }

    /// Fills the capability facts for the current setup. Queue-confined.
    private func complete(_ outcome: inout Outcome) {
        outcome.lenses = discoveredLenses
        outcome.zoomFactor = Double(videoInput?.device.videoZoomFactor ?? 1)
        let dims = photoOutput.maxPhotoDimensions
        let configuredPixels = max(0, Int(dims.width) * Int(dims.height))
        outcome.megapixels = configuredPixels > 0 ? Double(configuredPixels) / 1_000_000 : 0
        outcome.attachedLensID = videoInput?.device.uniqueID
        outcome.attachedHasFlash = videoInput?.device.hasFlash ?? false

        if currentDimensionPlan.outputMax == nil, let format = videoInput?.device.activeFormat {
            let supported = format.supportedMaxPhotoDimensions.map {
                CapturePixelSize(width: $0.width, height: $0.height)
            }
            currentDimensionPlan = CaptureDimensionPlan.build(from: supported)
        }
        let plan = currentDimensionPlan
        let lensPixels = plan.outputMax?.pixels ?? 0
        let rawTypes = photoOutput.availableRawPhotoPixelFormatTypes
        let supportsBayer = rawTypes.contains { AVCapturePhotoOutput.isBayerRAWPixelFormat($0) }
        outcome.dimensionPlan = plan
        outcome.probe = CameraCapabilityProbe(
            supportsHEVCCapture: photoOutput.availablePhotoCodecTypes.contains(.hevc),
            supportsAppleProRAW: photoOutput.isAppleProRAWSupported,
            supportsRAWCapture: supportsBayer,
            maxPhotoPixels: configuredPixels,
            lensMaxPhotoPixels: lensPixels)
        let limits = readControlLimitsOnQueue()
        outcome.controlLimits = limits
        lockedLimits.withLock { $0 = limits }
        outcome.failureMessage = outcome.failureMessage ?? lastAttachError
    }
}

/// Main-actor façade over `CaptureCore` for the camera UI. Holds only
/// Sendable snapshots; all session work happens inside the core's queue.
@MainActor @Observable final class CameraSessionController: NSObject {
    enum RunState: Equatable {
        case idle
        case requestingPermission
        case configuring
        case running
        case denied
        case noCamera
        case failed(String)
    }

    private(set) var runState: RunState = .idle
    private(set) var lenses: [CameraLens] = []
    private(set) var focalLength = 0.0
    private var pendingZoom: (id: String, factor: Double)?
    var zoomRange: ClosedRange<Double>? {
        let stops = lenses.filter { !$0.isFront && $0.focalLength35mm > 0 }
        guard let first = stops.first, let last = stops.last, last.focalLength35mm > first.focalLength35mm else { return nil }
        return Double(first.focalLength35mm)...Double(last.focalLength35mm)
    }
    private(set) var currentLensID: String?
    private(set) var isInterrupted = false
    private(set) var lastError: String?
    private(set) var histogram = LumaHistogram()
    private(set) var readout = ExposureReadout()
    private(set) var megapixels: Double = 0
    private(set) var isCapturing = false
    private(set) var isSwitchingLens = false
    private(set) var availableFormats: [CaptureFormat] = []
    private(set) var probe = CameraCapabilityProbe()
    private(set) var activeDeviceHasFlash = false
    private(set) var limits = CameraControlLimits()
    private(set) var dimensionPlan = CaptureDimensionPlan()

    private let core = CaptureCore()
    private let frameSink = CameraFrameSink()
    private var activeFlight: PhotoCaptureFlight?
    private var pendingCapture: CheckedContinuation<Data, Error>?

    var currentLens: CameraLens? { lenses.first { $0.id == currentLensID } }
    /// Read-only session reference for the preview layer.
    var previewSession: AVCaptureSession { core.session }

    // MARK: - Lifecycle

    func start() async {
        guard runState != .running else { return }
        lastError = nil
        switch AVCaptureDevice.authorizationStatus(for: .video) {
        case .authorized: break
        case .notDetermined:
            runState = .requestingPermission
            guard await AVCaptureDevice.requestAccess(for: .video) else {
                runState = .denied
                return
            }
        case .denied, .restricted:
            runState = .denied
            return
        @unknown default:
            runState = .denied
            return
        }
        runState = .configuring
        let outcome = await withCheckedContinuation { continuation in
            core.configure(sink: frameSink) { continuation.resume(returning: $0) }
        }
        apply(outcome)
        guard !outcome.lenses.isEmpty else {
            runState = .noCamera
            return
        }
        guard !outcome.attachFailed else {
            runState = .failed(outcome.failureMessage ?? "无法连接相机")
            return
        }
        let running = await withCheckedContinuation { continuation in
            core.startRunning { continuation.resume(returning: $0) }
        }
        if running {
            runState = .running
            registerNotifications()
        } else {
            runState = .failed("相机会话未能启动，请重试")
        }
    }

    func stop() {
        NotificationCenter.default.removeObserver(self)
        frameSink.setHandler(nil)
        if let flight = activeFlight {
            flight.cancel(reason: "相机已关闭，本次拍摄未完成")
            resolveActiveCapture(requestID: flight.requestID, result: .failure(EngineFailure(message: "相机已关闭，本次拍摄未完成")))
        }
        core.stopRunning()
        runState = .idle
    }

    /// Temporarily pauses/resumes the capture pipeline when a full-screen child
    /// screen (such as EditorView) owns heavy GPU/Metal work.
    func setPreviewPaused(_ paused: Bool) {
        if paused {
            frameSink.setHandler(nil)
            core.stopRunning()
        } else if runState == .running && !isInterrupted {
            setFrameHandler()
            core.ensureRunning()
        }
    }

    /// Called when the scene becomes active again: resumes a paused session
    /// and, if the user granted permission in Settings after a denial,
    /// restarts the whole flow (audit finding C-05).
    func handleSceneActivation() {
        if runState == .denied {
            if AVCaptureDevice.authorizationStatus(for: .video) == .authorized {
                Task { await start() }
            }
            return
        }
        guard runState == .running, !isInterrupted else { return }
        core.ensureRunning()
    }

    private func registerNotifications() {
        let center = NotificationCenter.default
        center.addObserver(self, selector: #selector(sessionWasInterrupted(_:)),
                           name: AVCaptureSession.wasInterruptedNotification, object: core.session)
        center.addObserver(self, selector: #selector(sessionInterruptionEnded(_:)),
                           name: AVCaptureSession.interruptionEndedNotification, object: core.session)
        center.addObserver(self, selector: #selector(sessionRuntimeError(_:)),
                           name: AVCaptureSession.runtimeErrorNotification, object: core.session)
    }

    @objc private nonisolated func sessionWasInterrupted(_ note: Notification) {
        Task { @MainActor in self.isInterrupted = true }
    }

    @objc private nonisolated func sessionInterruptionEnded(_ note: Notification) {
        Task { @MainActor in
            self.isInterrupted = false
            self.handleSceneActivation()
        }
    }

    @objc private nonisolated func sessionRuntimeError(_ note: Notification) {
        let message = (note.userInfo?[AVCaptureSessionErrorKey] as? NSError)?.localizedDescription
        Task { @MainActor in
            self.lastError = message ?? "相机会话发生运行时错误"
            if let flight = self.activeFlight {
                let reason = "拍摄被系统中断：\(self.lastError ?? "")"
                flight.cancel(reason: reason)
                self.resolveActiveCapture(requestID: flight.requestID, result: .failure(EngineFailure(message: reason)))
            }
            self.handleSceneActivation()
        }
    }

    // MARK: - State application

    private func apply(_ outcome: CaptureCore.Outcome) {
        lenses = outcome.lenses
        currentLensID = outcome.attachedLensID
        if pendingZoom == nil { focalLength = Double(currentLens?.focalLength35mm ?? 0) * outcome.zoomFactor }
        activeDeviceHasFlash = outcome.attachedHasFlash
        probe = outcome.probe
        megapixels = outcome.megapixels
        dimensionPlan = outcome.dimensionPlan
        limits = outcome.controlLimits
        availableFormats = CaptureFormatSupport.offeredFormats(probe: outcome.probe)
    }

    func megapixels(for format: CaptureFormat) -> Double {
        let planMP = dimensionPlan.megapixels(for: format)
        return planMP > 0 ? planMP : megapixels
    }

    // MARK: - Lens switching

    func selectLens(_ id: String) {
        guard let lens = lenses.first(where: { $0.id == id }) else { return }
        requestZoom(lens, factor: 1)
    }

    private var nativeZoomOnly = false

    func constrainZoom(for format: CaptureFormat) {
        nativeZoomOnly = format.requiresNativeZoom
        if nativeZoomOnly, let lens = currentLens,
           isSwitchingLens || focalLength != Double(lens.focalLength35mm) {
            requestZoom(lens, factor: 1)
        }
    }

    func zoom(to length: Double) {
        guard !nativeZoomOnly, length.isFinite, let range = zoomRange, currentLens?.isFront == false else { return }
        let target = min(range.upperBound, max(range.lowerBound, length))
        guard let lens = lenses.last(where: { !$0.isFront && $0.focalLength35mm > 0 && Double($0.focalLength35mm) <= target }) else { return }
        requestZoom(lens, factor: target / Double(lens.focalLength35mm))
    }

    private func requestZoom(_ lens: CameraLens, factor: Double) {
        guard runState == .running, !isCapturing else { return }
        focalLength = Double(lens.focalLength35mm) * factor
        pendingZoom = (lens.id, factor)
        guard !isSwitchingLens else { return }
        isSwitchingLens = true
        Task {
            defer { pendingZoom = nil; isSwitchingLens = false }
            while let request = pendingZoom, runState == .running {
                pendingZoom = nil
                let timer = WorkshopDiagnostics.Span(.lens)
                let outcome = await withCheckedContinuation { continuation in
                    core.selectLens(id: request.id, factor: request.factor) { continuation.resume(returning: $0) }
                }
                timer.end(outcome.failureMessage == nil ? .ok : .failed)
                guard runState == .running else { return }
                apply(outcome)
                if let message = outcome.failureMessage { lastError = message }
            }
        }
    }

    func flipCamera() {
        guard let current = videoInputPosition() else { return }
        let target: AVCaptureDevice.Position = current == .back ? .front : .back
        // `lenses` is deterministically ordered (rear by focal length, then
        // front), so flipping always lands on the same device.
        guard let targetLens = lenses.first(where: { $0.position == target }) else {
            lastError = target == .front ? "此设备没有前置摄像头" : "没有可用的后置摄像头"
            return
        }
        selectLens(targetLens.id)
    }

    private func videoInputPosition() -> AVCaptureDevice.Position? {
        currentLens?.position
    }

    // MARK: - Capture

    func capturePhoto(as format: CaptureFormat,
                      flash: CameraFlashSelection,
                      customExposureActive: Bool = false) async throws -> Data {
        guard runState == .running, !isInterrupted else { throw EngineFailure(message: "相机未就绪") }
        guard !isSwitchingLens, !isCapturing, activeFlight == nil else { throw EngineFailure(message: "正在处理上一张拍摄，请稍候") }
        guard availableFormats.contains(format) else {
            throw EngineFailure(message: "\(format.displayName) 在当前镜头不可用")
        }
        isCapturing = true
        let requestID = UUID()
        return try await withCheckedThrowingContinuation { continuation in
            let flight = PhotoCaptureFlight(requestID: requestID) { [weak self] result in
                Task { @MainActor in
                    self?.resolveActiveCapture(requestID: requestID, result: result)
                }
            }
            activeFlight = flight
            pendingCapture = continuation
            core.capturePhoto(for: format, flash: flash, customExposureActive: customExposureActive, flight: flight)
        }
    }

    private func resolveActiveCapture(requestID: UUID, result: Result<Data, EngineFailure>) {
        guard activeFlight?.requestID == requestID else { return }
        activeFlight = nil
        isCapturing = false
        guard let continuation = pendingCapture else { return }
        pendingCapture = nil
        continuation.resume(with: result)
    }

    // MARK: - Professional controls (main-actor façade)

    func controlLimits() -> CameraControlLimits { limits }

    private var pendingControls: CameraControlState?
    private var pendingForceContinuousFocus = false
    private var controlsApplyTask: Task<Void, Never>?

    /// Ruler drags emit many samples; coalesce and apply the latest after a
    /// short quiesce so the session is not reconfigured sixty times a second.
    func applyControls(_ state: CameraControlState, forceContinuousFocus: Bool = false) {
        pendingControls = state
        if forceContinuousFocus { pendingForceContinuousFocus = true }
        guard controlsApplyTask == nil else { return }
        controlsApplyTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(120))
            guard let self, let state = self.pendingControls else { return }
            let forceContinuous = self.pendingForceContinuousFocus
            self.controlsApplyTask = nil
            self.pendingControls = nil
            self.pendingForceContinuousFocus = false
            self.core.applyControls(state, forceContinuousFocus: forceContinuous) { [weak self] success in
                Task { @MainActor in
                    if !success { self?.lastError = "专业参数应用失败" }
                }
            }
        }
    }

    func focus(atNormalizedPoint point: CGPoint) {
        if pendingControls != nil {
            pendingControls?.focusAuto = true
            pendingForceContinuousFocus = false
        }
        core.focus(at: point) { [weak self] success in
            Task { @MainActor in
                if !success { self?.lastError = "此镜头不支持点按对焦" }
            }
        }
    }

    // MARK: - Frame data

    func setFrameHandler() {
        frameSink.setHandler { [weak self] histogram in
            Task { @MainActor in self?.consumeFrame(histogram) }
        }
    }

    private func consumeFrame(_ histogram: LumaHistogram) {
        guard runState == .running else { return }
        self.histogram = histogram
        readout = core.currentReadout()
    }
}

/// Off-main-actor luma sampler. Confined to its own serial queue; the two
/// fields are lock-guarded because the handler is installed from the main
/// actor while frames arrive on the queue.
final class CameraFrameSink: NSObject, AVCaptureVideoDataOutputSampleBufferDelegate, @unchecked Sendable {
    let queue = DispatchQueue(label: "local.filmworkshop.camera.frames", qos: .utility)
    private let lock = NSLock()
    private var handler: ((LumaHistogram) -> Void)?
    private var lastPublish: TimeInterval = 0
    private static let minInterval: TimeInterval = 0.33

    func setHandler(_ handler: ((LumaHistogram) -> Void)?) {
        lock.lock()
        self.handler = handler
        lock.unlock()
    }

    func captureOutput(_ output: AVCaptureOutput, didOutput sampleBuffer: CMSampleBuffer,
                       from connection: AVCaptureConnection) {
        let time = CMSampleBufferGetPresentationTimeStamp(sampleBuffer).seconds
        lock.lock()
        guard time.isFinite, time - lastPublish >= Self.minInterval else {
            lock.unlock()
            return
        }
        lastPublish = time
        let handler = handler
        lock.unlock()

        guard let pixelBuffer = CMSampleBufferGetImageBuffer(sampleBuffer) else { return }
        CVPixelBufferLockBaseAddress(pixelBuffer, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(pixelBuffer, .readOnly) }
        guard let base = CVPixelBufferGetBaseAddressOfPlane(pixelBuffer, 0) else { return }
        let width = CVPixelBufferGetWidthOfPlane(pixelBuffer, 0)
        let height = CVPixelBufferGetHeightOfPlane(pixelBuffer, 0)
        let bytesPerRow = CVPixelBufferGetBytesPerRowOfPlane(pixelBuffer, 0)
        guard width > 0, height > 0 else { return }

        // Sample every other row and column: a dense ~260k-value subset at
        // 1080p is plenty for a 64-bin readout and stays cheap on this queue.
        var samples = [UInt8]()
        samples.reserveCapacity((height / 2) * (width / 2))
        let pointer = base.assumingMemoryBound(to: UInt8.self)
        var row = 0
        while row < height {
            let rowBase = pointer + row * bytesPerRow
            var column = 0
            while column < width {
                samples.append(rowBase[column])
                column += 2
            }
            row += 2
        }
        handler?(LumaHistogram.compute(samples))
    }
}
