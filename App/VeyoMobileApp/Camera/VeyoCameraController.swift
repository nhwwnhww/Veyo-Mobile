@preconcurrency import AVFoundation
@preconcurrency import CoreMotion
import CoreImage
import Foundation
import Observation
import os
@preconcurrency import Photos
import QuartzCore
import SwiftUI
import UIKit
import UniformTypeIdentifiers
import VeyoMobileCore
import VeyoPhotoEngine

// MARK: - Camera Startup Metrics (T0-T5)

public final class CameraStartupMetrics: @unchecked Sendable {
    private let lock = NSLock()
    private let logger = Logger(subsystem: "com.weiweng.veyomobile", category: "CameraPerf")
    private let signposter: OSSignposter

    private var launchCounter: Int = 0
    private var activeLaunchID: Int = 0
    private var t0: CFTimeInterval = 0
    private var wasPrewarmed: Bool = false
    private var t1Ms: Double?
    private var t2Ms: Double?
    private var t2EndFromT0Ms: Double?
    private var t3FromT0Ms: Double?
    private var t4FromT0Ms: Double?
    private var didLogFinalSummary: Bool = false

    public init() {
        let log = Logger(subsystem: "com.weiweng.veyomobile", category: "CameraPerf")
        self.signposter = OSSignposter(logger: log)
    }

    private static func fmt(_ value: Double) -> String {
        String(format: "%.1f", value)
    }

    @discardableResult
    public func beginLaunch(isPrewarmed: Bool, reason: String) -> Int {
        lock.lock()
        launchCounter += 1
        let id = launchCounter
        activeLaunchID = id
        t0 = CACurrentMediaTime()
        wasPrewarmed = isPrewarmed
        t1Ms = nil
        t2Ms = nil
        t2EndFromT0Ms = nil
        t3FromT0Ms = nil
        t4FromT0Ms = nil
        didLogFinalSummary = false
        lock.unlock()

        let kind = id == 1 ? "cold" : "warm"
        signposter.emitEvent("CameraLaunchT0", "launch=\(id) kind=\(kind) prewarmed=\(isPrewarmed) reason=\(reason)")
        logger.notice("[CameraPerf] T0 launch#\(id) (\(kind), prewarmed=\(isPrewarmed), reason=\(reason))")
        return id
    }

    public func recordPrewarmConfigure(discoverMs: Double, commitMs: Double, totalMs: Double) {
        logger.notice("[CameraPerf] Prewarm T1 configure=\(Self.fmt(totalMs))ms (discover=\(Self.fmt(discoverMs))ms, commit=\(Self.fmt(commitMs))ms)")
    }

    public func recordLaunchConfigure(launchID: Int, discoverMs: Double, commitMs: Double, totalMs: Double) {
        lock.lock()
        guard launchID == activeLaunchID else {
            lock.unlock()
            return
        }
        t1Ms = totalMs
        lock.unlock()
        logger.notice("[CameraPerf] T1 launch#\(launchID) configure=\(Self.fmt(totalMs))ms (discover=\(Self.fmt(discoverMs))ms, commit=\(Self.fmt(commitMs))ms)")
    }

    public func recordStartRunning(launchID: Int, durationMs: Double) {
        lock.lock()
        guard launchID == activeLaunchID else {
            lock.unlock()
            return
        }
        let elapsed = (CACurrentMediaTime() - t0) * 1000.0
        t2Ms = durationMs
        t2EndFromT0Ms = elapsed
        lock.unlock()
        logger.notice("[CameraPerf] T2 launch#\(launchID) startRunning=\(Self.fmt(durationMs))ms (elapsed=\(Self.fmt(elapsed))ms from T0)")
    }

    public func recordFirstFrame(launchID: Int) {
        lock.lock()
        guard launchID == activeLaunchID, t3FromT0Ms == nil else {
            lock.unlock()
            return
        }
        let elapsed = (CACurrentMediaTime() - t0) * 1000.0
        t3FromT0Ms = elapsed
        logger.notice("[CameraPerf] T3 launch#\(launchID) firstFrame=\(Self.fmt(elapsed))ms from T0")
        maybeEmitSummaryLocked()
        lock.unlock()
    }

    public func recordViewfinderMounted() {
        lock.lock()
        guard activeLaunchID > 0, t4FromT0Ms == nil else {
            lock.unlock()
            return
        }
        let id = activeLaunchID
        let elapsed = (CACurrentMediaTime() - t0) * 1000.0
        t4FromT0Ms = elapsed
        logger.notice("[CameraPerf] T4 launch#\(id) viewfinderMounted=\(Self.fmt(elapsed))ms from T0")
        maybeEmitSummaryLocked()
        lock.unlock()
    }

    private func maybeEmitSummaryLocked() {
        guard let t3 = t3FromT0Ms, let t4 = t4FromT0Ms, !didLogFinalSummary else { return }
        didLogFinalSummary = true
        let id = activeLaunchID
        let kind = id == 1 ? "cold" : "warm"
        let prewarmed = wasPrewarmed
        let t1Str = t1Ms.map { "\(Self.fmt($0))ms" } ?? "skipped"
        let t2Str: String
        if let t2 = t2Ms, let t2End = t2EndFromT0Ms {
            t2Str = "\(Self.fmt(t2))ms(end@\(Self.fmt(t2End))ms)"
        } else {
            t2Str = "skipped"
        }
        let t5Visible = max(t3, t4)
        signposter.emitEvent("CameraLaunchT5", "launch=\(id) visibleMs=\(Self.fmt(t5Visible))")
        logger.notice("[CameraPerf] T5 SUMMARY launch#\(id) (\(kind), prewarmed=\(prewarmed)): T1=\(t1Str) T2=\(t2Str) T3=\(Self.fmt(t3))ms T4=\(Self.fmt(t4))ms => HardwareVisible=\(Self.fmt(t5Visible))ms")
    }
}

// MARK: - Captured Photo Payload

private struct CapturedPhotoPayload: @unchecked Sendable {
    let stillData: Data?
    let livePhotoMovieURL: URL?
    let format: CameraCaptureFormat
    let isHDR: Bool
    let isDepthIncluded: Bool
    let apertureStop: Double?
    let errorMessage: String?
}

// MARK: - Per-Shot AVFoundation Delegate Proxy

private final class PhotoCaptureDelegateProxy: NSObject, AVCapturePhotoCaptureDelegate, @unchecked Sendable {
    let uniqueID: Int64
    let format: CameraCaptureFormat
    let isHDR: Bool
    let isDepthIncluded: Bool
    let apertureStop: Double?

    private let lock = NSLock()
    private var stillData: Data?
    private var liveMovieURL: URL?
    private var captureError: Error?
    private var onComplete: ((Int64, CapturedPhotoPayload) -> Void)?

    init(
        uniqueID: Int64,
        format: CameraCaptureFormat,
        isHDR: Bool,
        isDepthIncluded: Bool,
        apertureStop: Double?,
        onComplete: @escaping (Int64, CapturedPhotoPayload) -> Void
    ) {
        self.uniqueID = uniqueID
        self.format = format
        self.isHDR = isHDR
        self.isDepthIncluded = isDepthIncluded
        self.apertureStop = apertureStop
        self.onComplete = onComplete
        super.init()
    }

    func photoOutput(
        _ output: AVCapturePhotoOutput,
        didFinishProcessingPhoto photo: AVCapturePhoto,
        error: (any Error)?
    ) {
        lock.lock()
        if let error {
            captureError = error
        } else {
            stillData = photo.fileDataRepresentation()
        }
        lock.unlock()
    }

    func photoOutput(
        _ output: AVCapturePhotoOutput,
        didFinishProcessingLivePhotoToMovieFileAt outputFileURL: URL,
        duration: CMTime,
        photoDisplayTime: CMTime,
        resolvedSettings: AVCaptureResolvedPhotoSettings,
        error: (any Error)?
    ) {
        lock.lock()
        if error == nil {
            liveMovieURL = outputFileURL
        }
        lock.unlock()
    }

    func photoOutput(
        _ output: AVCapturePhotoOutput,
        didFinishCaptureFor resolvedSettings: AVCaptureResolvedPhotoSettings,
        error: (any Error)?
    ) {
        lock.lock()
        let finalError = error ?? captureError
        let data = stillData
        let movieURL = liveMovieURL
        let completion = onComplete
        onComplete = nil
        lock.unlock()

        let payload = CapturedPhotoPayload(
            stillData: data,
            livePhotoMovieURL: movieURL,
            format: format,
            isHDR: isHDR,
            isDepthIncluded: isDepthIncluded,
            apertureStop: apertureStop,
            errorMessage: finalError?.localizedDescription
        )
        completion?(uniqueID, payload)
    }
}

// MARK: - Device Capabilities Snapshot

private struct CameraDeviceCapabilities: Sendable {
    let position: AVCaptureDevice.Position
    let wideBaseZoomFactor: CGFloat
    let minZoomFactor: CGFloat
    let maxZoomFactor: CGFloat
    let zoomPresets: [CameraZoomPreset]
    let supportsProRAW: Bool
    let supportsLivePhoto: Bool
    let supportsPortraitDepth: Bool
    let supportsFlash: Bool
    let minISO: Float
    let maxISO: Float
    let minExposureSeconds: Double
    let maxExposureSeconds: Double
    let minEV: Float
    let maxEV: Float
    let lensAperture: Float
}

// MARK: - Non-Isolated AVFoundation Session Engine

private final class CameraSessionEngine: NSObject, AVCaptureVideoDataOutputSampleBufferDelegate, @unchecked Sendable {
    let sessionQueue = DispatchQueue(label: "com.veyo.mobile.camera.session", qos: .userInteractive)
    let videoOutputQueue = DispatchQueue(label: "com.veyo.mobile.camera.video", qos: .userInteractive)

    let session = AVCaptureSession()
    let videoOutput = AVCaptureVideoDataOutput()
    let photoOutput = AVCapturePhotoOutput()

    private let previewState: CameraMetalPreviewState
    private let startupMetrics: CameraStartupMetrics
    private var videoInput: AVCaptureDeviceInput?
    private var audioInput: AVCaptureDeviceInput?
    private var activeDevice: AVCaptureDevice?
    private var isConfigured = false
    private var isSessionDesiredRunning = false
    private var currentPosition: AVCaptureDevice.Position = .back
    private var wideBaseZoomFactor: CGFloat = 1.0

    private let delegateLock = NSLock()
    private var inFlightDelegates: [Int64: PhotoCaptureDelegateProxy] = [:]

    private let controlLock = NSLock()
    private var configuredFlag = false
    private var activeLaunchToken: Int = 0
    private var emittedFirstFrameToken: Int = 0
    private var isTelemetryEnabled = false
    private var pendingZoom: (factor: CGFloat, ramp: Bool)?
    private var pendingEVBias: Float?
    private var pendingManualExposure: (iso: Float?, shutterSeconds: Double?)?
    private var pendingAutoExposure = false
    private var pendingWhiteBalanceKelvin: Double?
    private var pendingAutoWhiteBalance = false
    private var pendingFocusPosition: Float?
    private var pendingAutoFocus = false
    private var isControlFlushScheduled = false

    private var pendingOutputConfig: (format: CameraCaptureFormat, isDepthEnabled: Bool)?
    private var isOutputReconfigScheduled = false
    private var pendingSwitchRequest: (position: AVCaptureDevice.Position, format: CameraCaptureFormat, isHDREnabled: Bool, isDepthEnabled: Bool)?
    private var isSwitchScheduled = false

    private var notificationTokens: [NSObjectProtocol] = []

    var onCapabilitiesUpdated: (@Sendable (CameraDeviceCapabilities) -> Void)?
    var onTelemetryUpdated: (@Sendable (CameraTelemetry) -> Void)?
    var onSessionError: (@Sendable (String) -> Void)?
    var onFirstFrameReceived: (@Sendable () -> Void)?

    private var lastTelemetryTimestamp: CFTimeInterval = 0

    var isSessionConfigured: Bool {
        controlLock.lock()
        defer { controlLock.unlock() }
        return configuredFlag
    }

    init(previewState: CameraMetalPreviewState, startupMetrics: CameraStartupMetrics) {
        self.previewState = previewState
        self.startupMetrics = startupMetrics
        super.init()
        installSessionNotifications()
    }

    deinit {
        for token in notificationTokens {
            NotificationCenter.default.removeObserver(token)
        }
    }

    private func installSessionNotifications() {
        let center = NotificationCenter.default
        let runtimeErrorToken = center.addObserver(
            forName: AVCaptureSession.runtimeErrorNotification,
            object: session,
            queue: nil
        ) { [weak self] notification in
            guard let self else { return }
            let isMediaServicesReset = (notification.userInfo?[AVCaptureSessionErrorKey] as? AVError)?.code == .mediaServicesWereReset
            self.sessionQueue.async { [weak self] in
                guard let self, self.isSessionDesiredRunning else { return }
                if isMediaServicesReset || !self.session.isRunning {
                    self.session.startRunning()
                }
            }
        }
        let interruptionEndedToken = center.addObserver(
            forName: AVCaptureSession.interruptionEndedNotification,
            object: session,
            queue: nil
        ) { [weak self] _ in
            guard let self else { return }
            self.sessionQueue.async { [weak self] in
                guard let self, self.isSessionDesiredRunning, !self.session.isRunning else { return }
                self.session.startRunning()
            }
        }
        notificationTokens = [runtimeErrorToken, interruptionEndedToken]
    }

    func setTelemetryEnabled(_ enabled: Bool) {
        controlLock.lock()
        isTelemetryEnabled = enabled
        controlLock.unlock()
    }

    /// Pre-configures the camera graph on a background queue WITHOUT starting the sensor (no green indicator, zero power).
    func prewarmConfiguration(position: AVCaptureDevice.Position) {
        sessionQueue.async { [weak self] in
            guard let self, !self.isConfigured else { return }
            self.currentPosition = position
            self.configureSessionFastLocked(position: position, launchID: nil)
        }
    }

    /// Phase-1 Fast Launch: ensures lightweight preview graph is configured and starts running immediately.
    func startFastPreview(position: AVCaptureDevice.Position, launchToken: Int) {
        controlLock.lock()
        activeLaunchToken = launchToken
        controlLock.unlock()

        sessionQueue.async { [weak self] in
            guard let self else { return }
            self.isSessionDesiredRunning = true
            if !self.isConfigured || self.currentPosition != position {
                self.currentPosition = position
                self.configureSessionFastLocked(position: position, launchID: launchToken)
            }
            if !self.session.isRunning {
                let tStart = CACurrentMediaTime()
                self.session.startRunning()
                let durationMs = (CACurrentMediaTime() - tStart) * 1000.0
                self.startupMetrics.recordStartRunning(launchID: launchToken, durationMs: durationMs)
            }
        }
    }

    func stop() {
        sessionQueue.async { [weak self] in
            guard let self else { return }
            self.isSessionDesiredRunning = false
            if self.session.isRunning {
                self.session.stopRunning()
            }
        }
    }

    func switchCamera(
        to position: AVCaptureDevice.Position,
        format: CameraCaptureFormat,
        isHDREnabled: Bool,
        isDepthEnabled: Bool
    ) {
        controlLock.lock()
        pendingSwitchRequest = (position, format, isHDREnabled, isDepthEnabled)
        let shouldSchedule = !isSwitchScheduled
        if shouldSchedule { isSwitchScheduled = true }
        controlLock.unlock()

        guard shouldSchedule else { return }
        sessionQueue.async { [weak self] in
            guard let self else { return }
            while true {
                self.controlLock.lock()
                let req = self.pendingSwitchRequest
                self.pendingSwitchRequest = nil
                if req == nil {
                    self.isSwitchScheduled = false
                    self.controlLock.unlock()
                    break
                }
                self.controlLock.unlock()
                guard let req else { break }
                if self.isConfigured && self.currentPosition == req.position {
                    continue
                }
                self.currentPosition = req.position
                self.configureSessionFastLocked(position: req.position, launchID: nil)
                self.applyDeferredPhotoOutputOptionsIfNeededLocked(
                    format: req.format,
                    isDepthEnabled: req.isDepthEnabled
                )
                if self.isSessionDesiredRunning && !self.session.isRunning {
                    self.session.startRunning()
                }
            }
        }
    }

    /// Phase-2 / On-demand reconfiguration for heavy photo output options (ProRAW, Live Photo + Audio HAL, Depth).
    func reconfigureOutputOptions(
        format: CameraCaptureFormat,
        isHDREnabled: Bool,
        isDepthEnabled: Bool
    ) {
        _ = isHDREnabled
        controlLock.lock()
        pendingOutputConfig = (format, isDepthEnabled)
        let shouldSchedule = !isOutputReconfigScheduled
        if shouldSchedule { isOutputReconfigScheduled = true }
        controlLock.unlock()

        guard shouldSchedule else { return }
        sessionQueue.async { [weak self] in
            guard let self else { return }
            while true {
                self.controlLock.lock()
                let next = self.pendingOutputConfig
                self.pendingOutputConfig = nil
                if next == nil {
                    self.isOutputReconfigScheduled = false
                    self.controlLock.unlock()
                    break
                }
                self.controlLock.unlock()
                guard let next, self.isConfigured else { continue }
                self.applyDeferredPhotoOutputOptionsIfNeededLocked(
                    format: next.format,
                    isDepthEnabled: next.isDepthEnabled
                )
            }
        }
    }

    private func discoverDevice(for position: AVCaptureDevice.Position) -> AVCaptureDevice? {
        let types: [AVCaptureDevice.DeviceType]
        if position == .back {
            types = [
                .builtInTripleCamera,
                .builtInDualWideCamera,
                .builtInDualCamera,
                .builtInWideAngleCamera
            ]
        } else {
            types = [
                .builtInTrueDepthCamera,
                .builtInWideAngleCamera
            ]
        }
        let discovery = AVCaptureDevice.DiscoverySession(
            deviceTypes: types,
            mediaType: .video,
            position: position
        )
        return discovery.devices.first
    }

    /// Minimal Phase-1 graph: Video Input + YUV420f Video Output + Default Photo Output (NO Audio HAL, NO ProRAW/Live/Depth spin-up).
    private func configureSessionFastLocked(position: AVCaptureDevice.Position, launchID: Int?) {
        let t1Start = CACurrentMediaTime()
        session.beginConfiguration()
        session.sessionPreset = .photo

        if let existing = videoInput {
            session.removeInput(existing)
            videoInput = nil
        }

        let tDiscoverStart = CACurrentMediaTime()
        let discoveredDevice = discoverDevice(for: position)
        let discoverMs = (CACurrentMediaTime() - tDiscoverStart) * 1000.0

        guard let device = discoveredDevice else {
            session.commitConfiguration()
            onSessionError?("未检测到可用摄像头。")
            return
        }

        do {
            let input = try AVCaptureDeviceInput(device: device)
            if session.canAddInput(input) {
                session.addInput(input)
                videoInput = input
                activeDevice = device
            } else {
                session.commitConfiguration()
                onSessionError?("无法添加摄像头输入。")
                return
            }
        } catch {
            session.commitConfiguration()
            onSessionError?("摄像头初始化失败：\(error.localizedDescription)")
            return
        }

        if !isConfigured {
            videoOutput.videoSettings = [
                kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_420YpCbCr8BiPlanarFullRange
            ]
            videoOutput.alwaysDiscardsLateVideoFrames = true
            videoOutput.setSampleBufferDelegate(self, queue: videoOutputQueue)
            if session.canAddOutput(videoOutput) {
                session.addOutput(videoOutput)
            }
            if session.canAddOutput(photoOutput) {
                session.addOutput(photoOutput)
                photoOutput.maxPhotoQualityPrioritization = .quality
            }
            isConfigured = true
            controlLock.lock()
            configuredFlag = true
            controlLock.unlock()
        }

        if let videoConn = videoOutput.connection(with: .video) {
            if videoConn.isVideoRotationAngleSupported(90) {
                videoConn.videoRotationAngle = 90
            }
            if videoConn.isVideoMirroringSupported {
                videoConn.isVideoMirrored = (position == .front)
            }
        }
        if let photoConn = photoOutput.connection(with: .video) {
            if photoConn.isVideoRotationAngleSupported(90) {
                photoConn.videoRotationAngle = 90
            }
            if photoConn.isVideoMirroringSupported {
                photoConn.isVideoMirrored = (position == .front)
            }
        }

        let tCommitStart = CACurrentMediaTime()
        session.commitConfiguration()
        let commitMs = (CACurrentMediaTime() - tCommitStart) * 1000.0
        let totalMs = (CACurrentMediaTime() - t1Start) * 1000.0

        if let launchID {
            startupMetrics.recordLaunchConfigure(launchID: launchID, discoverMs: discoverMs, commitMs: commitMs, totalMs: totalMs)
        } else {
            startupMetrics.recordPrewarmConfigure(discoverMs: discoverMs, commitMs: commitMs, totalMs: totalMs)
        }

        // Compute wide base zoom factor & default to 1x wide lens
        wideBaseZoomFactor = computeWideBaseZoomFactor(for: device)
        do {
            try device.lockForConfiguration()
            let initialZoom = min(max(wideBaseZoomFactor, device.minAvailableVideoZoomFactor), device.maxAvailableVideoZoomFactor)
            device.videoZoomFactor = initialZoom
            if device.isFocusModeSupported(.continuousAutoFocus) {
                device.focusMode = .continuousAutoFocus
            }
            if device.isExposureModeSupported(.continuousAutoExposure) {
                device.exposureMode = .continuousAutoExposure
            }
            if device.isWhiteBalanceModeSupported(.continuousAutoWhiteBalance) {
                device.whiteBalanceMode = .continuousAutoWhiteBalance
            }
            device.unlockForConfiguration()
        } catch {
            // Non-fatal
        }

        emitCapabilitiesLocked()
    }

    /// Lazily enables ProRAW, Live Photo (+ Audio HAL), or Portrait Depth only when needed.
    private func applyDeferredPhotoOutputOptionsIfNeededLocked(
        format: CameraCaptureFormat,
        isDepthEnabled: Bool
    ) {
        let wantsRaw = (format == .raw) && photoOutput.isAppleProRAWSupported
        let wantsLive = (format == .live) && photoOutput.isLivePhotoCaptureSupported && !wantsRaw
        let wantsDepth = isDepthEnabled && (format == .heif) && photoOutput.isDepthDataDeliverySupported
        let wantsAudio = wantsLive && (AVCaptureDevice.authorizationStatus(for: .audio) == .authorized)

        let needsAudioAdd = wantsAudio && (audioInput == nil)
        let needsPhotoChange = (photoOutput.isAppleProRAWEnabled != wantsRaw)
            || (photoOutput.isLivePhotoCaptureEnabled != wantsLive)
            || (photoOutput.isDepthDataDeliveryEnabled != wantsDepth)

        guard needsAudioAdd || needsPhotoChange else { return }

        session.beginConfiguration()

        if needsAudioAdd,
           let audioDevice = AVCaptureDevice.default(for: .audio),
           let audioIn = try? AVCaptureDeviceInput(device: audioDevice),
           session.canAddInput(audioIn) {
            session.addInput(audioIn)
            audioInput = audioIn
        }

        if needsPhotoChange {
            // Disable mutually exclusive modes first to avoid AVFoundation invariant violations
            if !wantsLive && photoOutput.isLivePhotoCaptureEnabled {
                photoOutput.isLivePhotoCaptureEnabled = false
            }
            if !wantsRaw && photoOutput.isAppleProRAWEnabled {
                photoOutput.isAppleProRAWEnabled = false
            }
            if !wantsDepth && photoOutput.isDepthDataDeliveryEnabled {
                photoOutput.isDepthDataDeliveryEnabled = false
            }

            if wantsRaw {
                photoOutput.isAppleProRAWEnabled = true
            }
            if wantsLive {
                photoOutput.isLivePhotoCaptureEnabled = true
            }
            if wantsDepth {
                photoOutput.isDepthDataDeliveryEnabled = true
                if photoOutput.isPortraitEffectsMatteDeliverySupported {
                    photoOutput.isPortraitEffectsMatteDeliveryEnabled = true
                }
            }
        }

        session.commitConfiguration()
        emitCapabilitiesLocked()
    }

    private func computeWideBaseZoomFactor(for device: AVCaptureDevice) -> CGFloat {
        if device.constituentDevices.first?.deviceType == .builtInUltraWideCamera,
           let firstSwitch = device.virtualDeviceSwitchOverVideoZoomFactors.first {
            return max(1.0, CGFloat(firstSwitch.doubleValue))
        }
        return 1.0
    }

    private func emitCapabilitiesLocked() {
        guard let device = activeDevice else { return }
        let base = wideBaseZoomFactor
        let minZ = device.minAvailableVideoZoomFactor
        let maxZ = min(device.maxAvailableVideoZoomFactor, base * 15.0)

        var presets: [CameraZoomPreset] = []
        if device.position == .back {
            if base > 1.05 && minZ <= 1.01 {
                presets.append(CameraZoomPreset(id: "0.5x", label: ".5", displayFactor: 0.5, deviceZoomFactor: 1.0))
            }
            presets.append(CameraZoomPreset(id: "1x", label: "1x", displayFactor: 1.0, deviceZoomFactor: base))
            if maxZ >= base * 2.0 {
                presets.append(CameraZoomPreset(id: "2x", label: "2", displayFactor: 2.0, deviceZoomFactor: base * 2.0))
            }
            if maxZ >= base * 5.0 {
                let teleFactor: CGFloat
                if device.virtualDeviceSwitchOverVideoZoomFactors.count >= 2 {
                    let secondSwitch = CGFloat(device.virtualDeviceSwitchOverVideoZoomFactors[1].doubleValue)
                    teleFactor = min(maxZ, secondSwitch)
                } else {
                    teleFactor = base * 5.0
                }
                let displayMult = (teleFactor / base).rounded()
                let label = displayMult >= 5 ? "5" : "\(Int(displayMult))"
                presets.append(CameraZoomPreset(id: "\(label)x", label: label, displayFactor: displayMult, deviceZoomFactor: teleFactor))
            } else if maxZ >= base * 3.0 {
                presets.append(CameraZoomPreset(id: "3x", label: "3", displayFactor: 3.0, deviceZoomFactor: base * 3.0))
            }
        } else {
            presets.append(CameraZoomPreset(id: "1x", label: "1x", displayFactor: 1.0, deviceZoomFactor: 1.0))
        }

        let activeFmt = device.activeFormat
        let caps = CameraDeviceCapabilities(
            position: device.position,
            wideBaseZoomFactor: base,
            minZoomFactor: minZ,
            maxZoomFactor: maxZ,
            zoomPresets: presets,
            supportsProRAW: photoOutput.isAppleProRAWSupported,
            supportsLivePhoto: photoOutput.isLivePhotoCaptureSupported,
            supportsPortraitDepth: photoOutput.isDepthDataDeliverySupported,
            supportsFlash: device.hasFlash,
            minISO: activeFmt.minISO,
            maxISO: activeFmt.maxISO,
            minExposureSeconds: max(1.0 / 8000.0, CMTimeGetSeconds(activeFmt.minExposureDuration)),
            maxExposureSeconds: min(1.0, CMTimeGetSeconds(activeFmt.maxExposureDuration)),
            minEV: max(-3.0, device.minExposureTargetBias),
            maxEV: min(3.0, device.maxExposureTargetBias),
            lensAperture: device.lensAperture
        )
        onCapabilitiesUpdated?(caps)
    }

    // MARK: - Device Controls (Coalesced Last-Write-Wins)

    private func scheduleControlFlush() {
        controlLock.lock()
        let shouldSchedule = !isControlFlushScheduled
        if shouldSchedule { isControlFlushScheduled = true }
        controlLock.unlock()
        guard shouldSchedule else { return }

        sessionQueue.async { [weak self] in
            guard let self else { return }
            self.flushPendingDeviceControlsLocked()
        }
    }

    private func flushPendingDeviceControlsLocked() {
        while true {
            controlLock.lock()
            let zoom = pendingZoom; pendingZoom = nil
            let ev = pendingEVBias; pendingEVBias = nil
            let manualExp = pendingManualExposure; pendingManualExposure = nil
            let autoExp = pendingAutoExposure; pendingAutoExposure = false
            let wbKelvin = pendingWhiteBalanceKelvin; pendingWhiteBalanceKelvin = nil
            let autoWB = pendingAutoWhiteBalance; pendingAutoWhiteBalance = false
            let focusPos = pendingFocusPosition; pendingFocusPosition = nil
            let autoFocus = pendingAutoFocus; pendingAutoFocus = false

            let hasWork = zoom != nil || ev != nil || manualExp != nil || autoExp
                || wbKelvin != nil || autoWB || focusPos != nil || autoFocus
            if !hasWork {
                isControlFlushScheduled = false
                controlLock.unlock()
                return
            }
            controlLock.unlock()

            guard let device = activeDevice else { continue }
            do {
                try device.lockForConfiguration()
                defer { device.unlockForConfiguration() }

                if let zoom {
                    let clamped = min(max(zoom.factor, device.minAvailableVideoZoomFactor), min(device.maxAvailableVideoZoomFactor, wideBaseZoomFactor * 15.0))
                    if zoom.ramp {
                        device.ramp(toVideoZoomFactor: clamped, withRate: 12.0)
                    } else {
                        device.cancelVideoZoomRamp()
                        device.videoZoomFactor = clamped
                    }
                }

                if autoExp {
                    if device.isExposureModeSupported(.continuousAutoExposure) {
                        device.exposureMode = .continuousAutoExposure
                    }
                    device.setExposureTargetBias(0, completionHandler: nil)
                } else if let manualExp, device.isExposureModeSupported(.custom) {
                    let fmt = device.activeFormat
                    let resolvedISO = manualExp.iso.map { min(max($0, fmt.minISO), fmt.maxISO) } ?? AVCaptureDevice.currentISO
                    let resolvedDuration: CMTime
                    if let shutterSeconds = manualExp.shutterSeconds {
                        let minSec = CMTimeGetSeconds(fmt.minExposureDuration)
                        let maxSec = min(1.0, CMTimeGetSeconds(fmt.maxExposureDuration))
                        resolvedDuration = CMTimeMakeWithSeconds(min(max(shutterSeconds, minSec), maxSec), preferredTimescale: 1_000_000)
                    } else {
                        resolvedDuration = AVCaptureDevice.currentExposureDuration
                    }
                    device.setExposureModeCustom(duration: resolvedDuration, iso: resolvedISO, completionHandler: nil)
                } else if let ev {
                    let clamped = min(max(ev, device.minExposureTargetBias), device.maxExposureTargetBias)
                    if device.exposureMode == .custom && device.isExposureModeSupported(.continuousAutoExposure) {
                        device.exposureMode = .continuousAutoExposure
                    }
                    device.setExposureTargetBias(clamped, completionHandler: nil)
                }

                if autoWB {
                    if device.isWhiteBalanceModeSupported(.continuousAutoWhiteBalance) {
                        device.whiteBalanceMode = .continuousAutoWhiteBalance
                    }
                } else if let wbKelvin, device.isWhiteBalanceModeSupported(.locked) {
                    let tempAndTint = AVCaptureDevice.WhiteBalanceTemperatureAndTintValues(
                        temperature: Float(min(max(wbKelvin, 2200), 9000)),
                        tint: 0
                    )
                    var gains = device.deviceWhiteBalanceGains(for: tempAndTint)
                    let maxGain = max(1.0, device.maxWhiteBalanceGain - 0.01)
                    if gains.redGain.isFinite && gains.greenGain.isFinite && gains.blueGain.isFinite {
                        gains.redGain = min(max(gains.redGain, 1.0), maxGain)
                        gains.greenGain = min(max(gains.greenGain, 1.0), maxGain)
                        gains.blueGain = min(max(gains.blueGain, 1.0), maxGain)
                        device.setWhiteBalanceModeLocked(with: gains, completionHandler: nil)
                    }
                }

                if autoFocus {
                    if device.isFocusModeSupported(.continuousAutoFocus) {
                        device.focusMode = .continuousAutoFocus
                    }
                } else if let focusPos, device.isLockingFocusWithCustomLensPositionSupported {
                    device.setFocusModeLocked(lensPosition: min(max(focusPos, 0.0), 1.0), completionHandler: nil)
                }
            } catch {}
        }
    }

    func setDeviceZoom(_ factor: CGFloat, ramp: Bool) {
        controlLock.lock()
        pendingZoom = (factor, ramp)
        controlLock.unlock()
        scheduleControlFlush()
    }

    func focusAndExpose(atNormalizedPoint point: CGPoint, lockAEAF: Bool) {
        sessionQueue.async { [weak self] in
            guard let self, let device = self.activeDevice else { return }
            let devicePoint: CGPoint
            if device.position == .front {
                devicePoint = CGPoint(x: point.y, y: point.x)
            } else {
                devicePoint = CGPoint(x: point.y, y: 1.0 - point.x)
            }
            let clamped = CGPoint(
                x: min(max(devicePoint.x, 0.0), 1.0),
                y: min(max(devicePoint.y, 0.0), 1.0)
            )
            do {
                try device.lockForConfiguration()
                if device.isFocusPointOfInterestSupported {
                    device.focusPointOfInterest = clamped
                    let mode: AVCaptureDevice.FocusMode = lockAEAF ? .autoFocus : .continuousAutoFocus
                    if device.isFocusModeSupported(mode) {
                        device.focusMode = mode
                    }
                }
                if device.isExposurePointOfInterestSupported {
                    device.exposurePointOfInterest = clamped
                    let mode: AVCaptureDevice.ExposureMode = lockAEAF ? .autoExpose : .continuousAutoExposure
                    if device.isExposureModeSupported(mode) {
                        device.exposureMode = mode
                    }
                }
                device.unlockForConfiguration()
            } catch {}
        }
    }

    func setEVBias(_ ev: Float) {
        controlLock.lock()
        pendingAutoExposure = false
        pendingManualExposure = nil
        pendingEVBias = ev
        controlLock.unlock()
        scheduleControlFlush()
    }

    func setManualExposure(iso: Float?, shutterSeconds: Double?) {
        controlLock.lock()
        pendingAutoExposure = false
        pendingEVBias = nil
        pendingManualExposure = (iso, shutterSeconds)
        controlLock.unlock()
        scheduleControlFlush()
    }

    func setAutoExposure() {
        controlLock.lock()
        pendingManualExposure = nil
        pendingEVBias = nil
        pendingAutoExposure = true
        controlLock.unlock()
        scheduleControlFlush()
    }

    func setManualWhiteBalance(kelvin: Double) {
        controlLock.lock()
        pendingAutoWhiteBalance = false
        pendingWhiteBalanceKelvin = kelvin
        controlLock.unlock()
        scheduleControlFlush()
    }

    func setAutoWhiteBalance() {
        controlLock.lock()
        pendingWhiteBalanceKelvin = nil
        pendingAutoWhiteBalance = true
        controlLock.unlock()
        scheduleControlFlush()
    }

    func setManualFocus(lensPosition: Float) {
        controlLock.lock()
        pendingAutoFocus = false
        pendingFocusPosition = lensPosition
        controlLock.unlock()
        scheduleControlFlush()
    }

    func setAutoFocus() {
        controlLock.lock()
        pendingFocusPosition = nil
        pendingAutoFocus = true
        controlLock.unlock()
        scheduleControlFlush()
    }

    func resetAllToAuto() {
        controlLock.lock()
        pendingManualExposure = nil
        pendingEVBias = nil
        pendingAutoExposure = true
        pendingWhiteBalanceKelvin = nil
        pendingAutoWhiteBalance = true
        pendingFocusPosition = nil
        pendingAutoFocus = true
        controlLock.unlock()
        scheduleControlFlush()
    }

    // MARK: - Capture Still Photo

    func capturePhoto(
        format: CameraCaptureFormat,
        flashMode: CameraFlashMode,
        isHDREnabled: Bool,
        isDepthEnabled: Bool,
        apertureStop: Double?,
        completion: @escaping @Sendable (CapturedPhotoPayload) -> Void
    ) {
        sessionQueue.async { [weak self] in
            guard let self, self.isConfigured else {
                completion(CapturedPhotoPayload(
                    stillData: nil,
                    livePhotoMovieURL: nil,
                    format: format,
                    isHDR: isHDREnabled,
                    isDepthIncluded: false,
                    apertureStop: nil,
                    errorMessage: "相机尚未就绪"
                ))
                return
            }

            // Ensure deferred output options are synchronized right before capture if user tapped shutter immediately.
            self.applyDeferredPhotoOutputOptionsIfNeededLocked(format: format, isDepthEnabled: isDepthEnabled)

            let effectiveFormat: CameraCaptureFormat
            let settings: AVCapturePhotoSettings
            var depthIncluded = false

            if format == .raw,
               self.photoOutput.isAppleProRAWEnabled,
               let proRawType = self.photoOutput.availableRawPhotoPixelFormatTypes.first(where: {
                   AVCapturePhotoOutput.isAppleProRAWPixelFormat($0)
               }) {
                effectiveFormat = .raw
                settings = AVCapturePhotoSettings(rawPixelFormatType: proRawType)
            } else if format == .live,
                      self.photoOutput.isLivePhotoCaptureEnabled {
                effectiveFormat = .live
                if self.photoOutput.availablePhotoCodecTypes.contains(.hevc) {
                    settings = AVCapturePhotoSettings(format: [AVVideoCodecKey: AVVideoCodecType.hevc])
                } else {
                    settings = AVCapturePhotoSettings()
                }
                let movURL = FileManager.default.temporaryDirectory
                    .appendingPathComponent("VeyoLive_\(UUID().uuidString).mov")
                settings.livePhotoMovieFileURL = movURL
            } else {
                effectiveFormat = .heif
                if self.photoOutput.availablePhotoCodecTypes.contains(.hevc) {
                    settings = AVCapturePhotoSettings(format: [AVVideoCodecKey: AVVideoCodecType.hevc])
                } else {
                    settings = AVCapturePhotoSettings()
                }
                if isDepthEnabled && self.photoOutput.isDepthDataDeliveryEnabled {
                    settings.isDepthDataDeliveryEnabled = true
                    settings.embedsDepthDataInPhoto = true
                    if self.photoOutput.isPortraitEffectsMatteDeliveryEnabled {
                        settings.isPortraitEffectsMatteDeliveryEnabled = true
                    }
                    depthIncluded = true
                }
            }

            let avFlash: AVCaptureDevice.FlashMode = switch flashMode {
            case .auto: .auto
            case .on: .on
            case .off: .off
            }
            if self.photoOutput.supportedFlashModes.contains(avFlash) {
                settings.flashMode = avFlash
            }

            let desiredPriority: AVCapturePhotoOutput.QualityPrioritization = isHDREnabled ? .quality : .balanced
            let maxAllowed = self.photoOutput.maxPhotoQualityPrioritization
            settings.photoQualityPrioritization = desiredPriority.rawValue <= maxAllowed.rawValue
                ? desiredPriority
                : maxAllowed

            if let conn = self.photoOutput.connection(with: .video) {
                if conn.isVideoRotationAngleSupported(90) {
                    conn.videoRotationAngle = 90
                }
                if conn.isVideoMirroringSupported {
                    conn.isVideoMirrored = (self.currentPosition == .front)
                }
            }

            let proxy = PhotoCaptureDelegateProxy(
                uniqueID: settings.uniqueID,
                format: effectiveFormat,
                isHDR: isHDREnabled,
                isDepthIncluded: depthIncluded,
                apertureStop: depthIncluded ? apertureStop : nil
            ) { [weak self] uid, payload in
                self?.delegateLock.lock()
                self?.inFlightDelegates.removeValue(forKey: uid)
                self?.delegateLock.unlock()
                completion(payload)
            }

            self.delegateLock.lock()
            self.inFlightDelegates[settings.uniqueID] = proxy
            self.delegateLock.unlock()

            self.photoOutput.capturePhoto(with: settings, delegate: proxy)
        }
    }

    // MARK: - Video Frame Delegate

    func captureOutput(
        _ output: AVCaptureOutput,
        didOutput sampleBuffer: CMSampleBuffer,
        from connection: AVCaptureConnection
    ) {
        guard let pixelBuffer = CMSampleBufferGetImageBuffer(sampleBuffer) else { return }

        controlLock.lock()
        let firstFrameToken: Int?
        if activeLaunchToken > 0 && emittedFirstFrameToken != activeLaunchToken {
            emittedFirstFrameToken = activeLaunchToken
            firstFrameToken = activeLaunchToken
        } else {
            firstFrameToken = nil
        }
        let telemetryActive = isTelemetryEnabled
        controlLock.unlock()

        if let firstFrameToken {
            startupMetrics.recordFirstFrame(launchID: firstFrameToken)
            onFirstFrameReceived?()
        }

        previewState.updatePixelBuffer(pixelBuffer)

        // Only compute & forward hardware telemetry when Pro mode is active (0% overhead in Auto mode).
        guard telemetryActive else { return }

        let now = CACurrentMediaTime()
        if now - lastTelemetryTimestamp >= 0.25, let device = activeDevice {
            lastTelemetryTimestamp = now
            let tempTint = device.temperatureAndTintValues(for: device.deviceWhiteBalanceGains)
            let telemetry = CameraTelemetry(
                iso: device.iso,
                shutterSeconds: CMTimeGetSeconds(device.exposureDuration),
                lensAperture: device.lensAperture,
                whiteBalanceKelvin: Double(tempTint.temperature),
                lensPosition: device.lensPosition,
                evBias: device.exposureTargetBias
            )
            onTelemetryUpdated?(telemetry)
        }
    }
}

// MARK: - Non-Isolated CoreMotion Horizon Bridge

private final class CameraMotionBridge: @unchecked Sendable {
    private let motionManager = CMMotionManager()
    private let motionQueue: OperationQueue = {
        let q = OperationQueue()
        q.name = "com.veyo.mobile.camera.motion"
        q.maxConcurrentOperationCount = 1
        q.qualityOfService = .utility
        return q
    }()

    func start(onRollDegrees: @escaping @Sendable (Double) -> Void) {
        guard motionManager.isDeviceMotionAvailable, !motionManager.isDeviceMotionActive else { return }
        motionManager.deviceMotionUpdateInterval = 1.0 / 20.0
        motionManager.startDeviceMotionUpdates(to: motionQueue) { motion, _ in
            guard let motion else { return }
            let g = motion.gravity
            let degrees = atan2(g.x, -g.y) * 180.0 / .pi
            onRollDegrees(degrees)
        }
    }

    func stop() {
        motionManager.stopDeviceMotionUpdates()
    }
}

// MARK: - MainActor Observable Camera Controller

@MainActor
@Observable
public final class VeyoCameraController {
    // Authorization & Session state
    public var isAuthorized: Bool = false
    public var hasLivePreviewFrame: Bool = false
    public var permissionDeniedMessage: String?
    public var statusMessage: String?
    public var isCapturing: Bool = false
    public var shutterFlashOpacity: Double = 0

    // Mode & Capture Settings (persisted lightly in UserDefaults)
    public var shootingMode: CameraShootingMode {
        didSet {
            UserDefaults.standard.set(shootingMode.rawValue, forKey: "veyo.camera.shootingMode")
            engine.setTelemetryEnabled(shootingMode == .pro)
            if shootingMode == .auto {
                resetManualControlsToAuto()
            }
        }
    }
    public var captureFormat: CameraCaptureFormat {
        didSet {
            UserDefaults.standard.set(captureFormat.rawValue, forKey: "veyo.camera.captureFormat")
            reconfigureOutputs()
        }
    }
    public var isHDREnabled: Bool {
        didSet {
            UserDefaults.standard.set(isHDREnabled, forKey: "veyo.camera.hdrEnabled")
            syncMetalRenderConfig()
        }
    }
    public var flashMode: CameraFlashMode = .off
    public var aspectRatio: CameraAspectRatio {
        didSet {
            UserDefaults.standard.set(aspectRatio.rawValue, forKey: "veyo.camera.aspectRatio")
        }
    }
    public var showGrid: Bool {
        didSet {
            UserDefaults.standard.set(showGrid, forKey: "veyo.camera.showGrid")
        }
    }
    public var showLevel: Bool {
        didSet {
            UserDefaults.standard.set(showLevel, forKey: "veyo.camera.showLevel")
            if isViewActive {
                updateMotionTracking()
            }
        }
    }
    public var alsoSaveBakedPresetCopy: Bool {
        didSet {
            UserDefaults.standard.set(alsoSaveBakedPresetCopy, forKey: "veyo.camera.saveBakedCopy")
        }
    }

    // Camera position, zoom & portrait aperture/depth
    public var isFrontCamera: Bool = false
    public var zoomPresets: [CameraZoomPreset] = [
        CameraZoomPreset(id: "0.5x", label: ".5", displayFactor: 0.5, deviceZoomFactor: 1.0),
        CameraZoomPreset(id: "1x", label: "1x", displayFactor: 1.0, deviceZoomFactor: 2.0),
        CameraZoomPreset(id: "2x", label: "2", displayFactor: 2.0, deviceZoomFactor: 4.0),
        CameraZoomPreset(id: "5x", label: "5", displayFactor: 5.0, deviceZoomFactor: 10.0)
    ]
    public var currentDisplayZoom: CGFloat = 1.0
    public var currentDeviceZoom: CGFloat = 2.0
    public var wideBaseZoomFactor: CGFloat = 2.0
    public var minDeviceZoom: CGFloat = 1.0
    public var maxDeviceZoom: CGFloat = 15.0

    public var supportsProRAW: Bool = false
    public var supportsLivePhoto: Bool = true
    public var supportsPortraitDepth: Bool = false
    public var supportsFlash: Bool = true

    public var isPortraitDepthEnabled: Bool = false {
        didSet {
            reconfigureOutputs()
        }
    }
    public var selectedApertureStop: CameraApertureStop = .auto

    // Pro manual parameters
    public var activeProParameter: CameraProParameter = .ev
    public var isManualExposure: Bool = false
    public var isManualWhiteBalance: Bool = false
    public var isManualFocus: Bool = false
    public var evBias: Double = 0
    public var manualISO: Double = 100
    public var manualShutterSeconds: Double = 1.0 / 120.0
    public var manualWBKelvin: Double = 5200
    public var manualFocusPosition: Double = 0.5

    public var minISO: Double = 32
    public var maxISO: Double = 3200
    public var minShutterSeconds: Double = 1.0 / 8000.0
    public var maxShutterSeconds: Double = 0.5
    public var minEV: Double = -3.0
    public var maxEV: Double = 3.0

    public var telemetry: CameraTelemetry = CameraTelemetry()

    // Focus reticle & horizon level
    public var focusPointNormalized: CGPoint?
    public var isFocusLocked: Bool = false
    public var isDraggingEV: Bool = false
    public var rollDegrees: Double = 0

    // Live Preset state
    public var isPresetDrawerOpen: Bool = false
    public var presetCategory: CameraPresetCategory = .builtIn
    public var selectedPresetID: String? = nil
    public var selectedPresetName: String = "原片"
    public var presetIntensity: Double = 1.0
    public var isHoldingOriginalPreview: Bool = false
    public var livePresetThumbnails: [String: UIImage] = [:]

    public var hasActivePreset: Bool {
        selectedPresetID != nil && !isHoldingOriginalPreview
    }

    // Beauty v2: Curated Looks + One-Tap Beauty, Micro-Makeup & Face Slimming state
    public var isBeautyDrawerOpen: Bool = false
    public var selectedBeautyLook: CameraBeautyLook? = nil
    public var beautyMasterIntensity: Double = 0.78
    public var isBeautyEnabled: Bool = false
    public var beautyIntensity: Double = 0.65
    public var isBeautyMakeupEnabled: Bool = false
    public var beautyMakeupIntensity: Double = 0.62
    public var isFaceSlimEnabled: Bool = false
    public var faceSlimIntensity: Double = 0.55
    public var isFaceDetectedForBeauty: Bool = false

    public var currentBeautySettings: CameraBeautySettings {
        CameraBeautySettings(
            selectedLook: selectedBeautyLook,
            masterIntensity: beautyMasterIntensity,
            isBeautyEnabled: isBeautyEnabled,
            beautyIntensity: beautyIntensity,
            isMakeupEnabled: isBeautyMakeupEnabled,
            makeupIntensity: beautyMakeupIntensity,
            isFaceSlimEnabled: isFaceSlimEnabled,
            faceSlimIntensity: faceSlimIntensity
        )
    }

    public var hasActiveBeautyEffects: Bool {
        currentBeautySettings.isActive
    }

    /// True whenever real-time GPU Metal rendering should overlay the hardware ISP preview.
    public var hasLiveGPUEffects: Bool {
        !isHoldingOriginalPreview && (selectedPresetID != nil || currentBeautySettings.isActive)
    }

    // Target Album & Capture Feedback
    public var targetProjectID: UUID?
    public var targetProjectName: String = "微影相机"
    public var lastCapture: CameraLastCapture?
    public var lastCaptureThumbnail: UIImage?
    public var sessionCaptureCount: Int = 0

    // Engine & Bridge
    public let startupMetrics = CameraStartupMetrics()
    public let previewState: CameraMetalPreviewState
    public let previewLayer: AVCaptureVideoPreviewLayer
    @ObservationIgnored private let engine: CameraSessionEngine
    @ObservationIgnored private let photoEngine: PhotoEngine
    @ObservationIgnored private let motionBridge = CameraMotionBridge()
    @ObservationIgnored private var focusHideTask: Task<Void, Never>?
    @ObservationIgnored private var statusDismissTask: Task<Void, Never>?
    @ObservationIgnored private var deferredSetupTask: Task<Void, Never>?
    @ObservationIgnored private var activeRecipe: PhotoPresetRecipe?
    @ObservationIgnored private var pinchStartDeviceZoom: CGFloat = 2.0
    @ObservationIgnored private var isViewActive: Bool = false
    @ObservationIgnored private var isSessionStartInFlight: Bool = false
    @ObservationIgnored private var didRunDeferredSetupForSession: Bool = false
    @ObservationIgnored private weak var activeViewModel: DarkroomViewModel?

    public init(photoEngine: PhotoEngine) {
        self.photoEngine = photoEngine
        let preview = CameraMetalPreviewState(photoEngine: photoEngine)
        let metrics = self.startupMetrics
        let sessionEngine = CameraSessionEngine(previewState: preview, startupMetrics: metrics)
        self.previewState = preview
        self.engine = sessionEngine

        // Pre-bind AVCaptureVideoPreviewLayer before startRunning() to avoid main-thread AVFoundation lock contention.
        let pLayer = AVCaptureVideoPreviewLayer(session: sessionEngine.session)
        pLayer.videoGravity = .resizeAspectFill
        self.previewLayer = pLayer

        // Synchronously read camera authorization so frame 0 mounts the viewfinder immediately.
        self.isAuthorized = (AVCaptureDevice.authorizationStatus(for: .video) == .authorized)

        let defaults = UserDefaults.standard
        let savedMode = CameraShootingMode(rawValue: defaults.string(forKey: "veyo.camera.shootingMode") ?? "") ?? .auto
        self.shootingMode = savedMode
        self.captureFormat = CameraCaptureFormat(rawValue: defaults.string(forKey: "veyo.camera.captureFormat") ?? "") ?? .heif
        if defaults.object(forKey: "veyo.camera.hdrEnabled") != nil {
            self.isHDREnabled = defaults.bool(forKey: "veyo.camera.hdrEnabled")
        } else {
            self.isHDREnabled = true
        }
        self.aspectRatio = CameraAspectRatio(rawValue: defaults.string(forKey: "veyo.camera.aspectRatio") ?? "") ?? .fourThree
        if defaults.object(forKey: "veyo.camera.showGrid") != nil {
            self.showGrid = defaults.bool(forKey: "veyo.camera.showGrid")
        } else {
            self.showGrid = true
        }
        if defaults.object(forKey: "veyo.camera.showLevel") != nil {
            self.showLevel = defaults.bool(forKey: "veyo.camera.showLevel")
        } else {
            self.showLevel = true
        }
        self.alsoSaveBakedPresetCopy = defaults.bool(forKey: "veyo.camera.saveBakedCopy")

        sessionEngine.setTelemetryEnabled(savedMode == .pro)

        sessionEngine.onFirstFrameReceived = { [weak self] in
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.hasLivePreviewFrame = true
                self.runDeferredSecondarySetupIfNeeded()
            }
        }

        sessionEngine.onCapabilitiesUpdated = { [weak self] caps in
            Task { @MainActor [weak self] in
                self?.applyCapabilities(caps)
            }
        }
        sessionEngine.onTelemetryUpdated = { [weak self] t in
            Task { @MainActor [weak self] in
                self?.telemetry = t
                if self?.isManualExposure == false {
                    self?.manualISO = Double(t.iso)
                    self?.manualShutterSeconds = t.shutterSeconds
                }
                if self?.isManualWhiteBalance == false {
                    self?.manualWBKelvin = min(max(t.whiteBalanceKelvin, 2500), 8500)
                }
                if self?.isManualFocus == false {
                    self?.manualFocusPosition = Double(t.lensPosition)
                }
            }
        }
        sessionEngine.onSessionError = { [weak self] msg in
            Task { @MainActor [weak self] in
                self?.showStatus(msg)
            }
        }
        previewState.onFaceDetectedChange = { [weak self] detected in
            Task { @MainActor [weak self] in
                self?.isFaceDetectedForBeauty = detected
            }
        }
    }

    // MARK: - Lifecycle (Pre-Warm + Two-Phase Fast Launch)

    /// Gently pre-configures the camera graph while idle on the home screen (no sensor start, no green dot).
    public func prewarmSessionIfAuthorized() {
        guard AVCaptureDevice.authorizationStatus(for: .video) == .authorized else { return }
        isAuthorized = true
        engine.prewarmConfiguration(position: isFrontCamera ? .front : .back)
    }

    /// Called right when the user taps the Camera button BEFORE `fullScreenCover` finishes presenting,
    /// overlapping hardware spin-up with the ~300ms modal presentation transition.
    public func prepareForImmediatePresentation() {
        guard AVCaptureDevice.authorizationStatus(for: .video) == .authorized else { return }
        guard !isSessionStartInFlight else { return }
        isSessionStartInFlight = true
        isAuthorized = true
        permissionDeniedMessage = nil
        hasLivePreviewFrame = false
        didRunDeferredSetupForSession = false
        let token = startupMetrics.beginLaunch(isPrewarmed: engine.isSessionConfigured, reason: "tap")
        previewState.setActive(true, presetRenderingEnabled: hasLiveGPUEffects)
        syncMetalRenderConfig()
        engine.startFastPreview(position: isFrontCamera ? .front : .back, launchToken: token)
    }

    public func start(viewModel: DarkroomViewModel) async {
        activeViewModel = viewModel
        isViewActive = true

        if !isSessionStartInFlight {
            let camStatus = AVCaptureDevice.authorizationStatus(for: .video)
            let granted: Bool
            switch camStatus {
            case .authorized:
                granted = true
            case .notDetermined:
                granted = await AVCaptureDevice.requestAccess(for: .video)
            default:
                granted = false
            }

            guard granted else {
                isAuthorized = false
                permissionDeniedMessage = "请在系统「设置 > 隐私与安全性 > 相机」中允许微影访问相机。"
                return
            }

            isAuthorized = true
            permissionDeniedMessage = nil
            hasLivePreviewFrame = false
            didRunDeferredSetupForSession = false
            isSessionStartInFlight = true
            let token = startupMetrics.beginLaunch(isPrewarmed: engine.isSessionConfigured, reason: "viewTask")
            previewState.setActive(true, presetRenderingEnabled: hasLiveGPUEffects)
            syncMetalRenderConfig()
            engine.setTelemetryEnabled(shootingMode == .pro)
            engine.startFastPreview(position: isFrontCamera ? .front : .back, launchToken: token)
        } else {
            engine.setTelemetryEnabled(shootingMode == .pro)
            if hasLivePreviewFrame {
                runDeferredSecondarySetupIfNeeded()
            }
        }

        // Fallback trigger for Phase-2 deferred setup if first-frame callback hasn't fired within 350ms
        if !didRunDeferredSetupForSession {
            deferredSetupTask?.cancel()
            deferredSetupTask = Task { @MainActor [weak self] in
                try? await Task.sleep(for: .milliseconds(350))
                guard let self, !Task.isCancelled, self.isViewActive else { return }
                self.runDeferredSecondarySetupIfNeeded()
            }
        }
    }

    /// Phase 2: runs AFTER the first live preview frame is on screen so startup stays instantaneous.
    private func runDeferredSecondarySetupIfNeeded() {
        guard isViewActive, !didRunDeferredSetupForSession else { return }
        didRunDeferredSetupForSession = true
        deferredSetupTask?.cancel()
        deferredSetupTask = nil

        // 1. Bind default camera album lazily off the critical frame-0 path
        if targetProjectID == nil, let vm = activeViewModel {
            let defaultProject = vm.ensureDefaultCameraProject()
            targetProjectID = defaultProject.id
            targetProjectName = defaultProject.name
        }

        // 2. Apply secondary photo output options (ProRAW / Live Photo + Audio HAL / Depth) only if needed
        if captureFormat == .raw || captureFormat == .live || isPortraitDepthEnabled {
            if captureFormat == .live && AVCaptureDevice.authorizationStatus(for: .audio) == .notDetermined {
                Task { @MainActor [weak self] in
                    _ = await AVCaptureDevice.requestAccess(for: .audio)
                    self?.reconfigureOutputs()
                }
            } else {
                reconfigureOutputs()
            }
        }

        // 3. Start CoreMotion horizon level on a background queue
        updateMotionTracking()
    }

    public func stop() {
        isSessionStartInFlight = false
        isViewActive = false
        hasLivePreviewFrame = false
        deferredSetupTask?.cancel()
        deferredSetupTask = nil
        previewState.setActive(false, presetRenderingEnabled: false)
        engine.stop()
        motionBridge.stop()
        focusHideTask?.cancel()
        statusDismissTask?.cancel()
    }

    public func handleScenePhaseChange(_ phase: ScenePhase) {
        guard isViewActive else { return }
        switch phase {
        case .background:
            isSessionStartInFlight = false
            previewState.setActive(false, presetRenderingEnabled: false)
            engine.stop()
            motionBridge.stop()
        case .active:
            guard isAuthorized else { return }
            isSessionStartInFlight = true
            hasLivePreviewFrame = false
            let token = startupMetrics.beginLaunch(isPrewarmed: engine.isSessionConfigured, reason: "foreground")
            previewState.setActive(true, presetRenderingEnabled: hasLiveGPUEffects)
            engine.startFastPreview(position: isFrontCamera ? .front : .back, launchToken: token)
            updateMotionTracking()
        default:
            break
        }
    }

    // MARK: - Capabilities & Reconfiguration

    private func applyCapabilities(_ caps: CameraDeviceCapabilities) {
        wideBaseZoomFactor = caps.wideBaseZoomFactor
        minDeviceZoom = caps.minZoomFactor
        maxDeviceZoom = caps.maxZoomFactor
        zoomPresets = caps.zoomPresets
        currentDeviceZoom = caps.wideBaseZoomFactor
        currentDisplayZoom = 1.0

        supportsProRAW = caps.supportsProRAW
        supportsLivePhoto = caps.supportsLivePhoto
        supportsPortraitDepth = caps.supportsPortraitDepth
        supportsFlash = caps.supportsFlash

        minISO = Double(caps.minISO)
        maxISO = Double(caps.maxISO)
        minShutterSeconds = caps.minExposureSeconds
        maxShutterSeconds = caps.maxExposureSeconds
        minEV = Double(caps.minEV)
        maxEV = Double(caps.maxEV)

        if let conn = previewLayer.connection {
            if conn.isVideoRotationAngleSupported(90) && conn.videoRotationAngle != 90 {
                conn.videoRotationAngle = 90
            }
            conn.automaticallyAdjustsVideoMirroring = true
        }

        // Graceful format fallback when switching lens (e.g. front camera doesn't support ProRAW)
        if captureFormat == .raw && !caps.supportsProRAW {
            captureFormat = .heif
            showStatus("当前镜头不支持 ProRAW，已自动切换为 HEIF")
        }
        if isPortraitDepthEnabled && !caps.supportsPortraitDepth {
            isPortraitDepthEnabled = false
        }
    }

    private func reconfigureOutputs() {
        guard isAuthorized else { return }
        engine.reconfigureOutputOptions(
            format: captureFormat,
            isHDREnabled: isHDREnabled,
            isDepthEnabled: isPortraitDepthEnabled
        )
    }

    // MARK: - Camera & Format Switching

    public func selectFormat(_ next: CameraCaptureFormat) {
        if next == .raw && !supportsProRAW {
            showStatus("当前镜头不支持 Apple ProRAW")
            return
        }
        if next == .live && !supportsLivePhoto {
            showStatus("当前镜头不支持实况照片")
            return
        }
        if next != .heif && isPortraitDepthEnabled {
            isPortraitDepthEnabled = false
        }
        captureFormat = next
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
        if next == .live && AVCaptureDevice.authorizationStatus(for: .audio) == .notDetermined {
            Task { @MainActor [weak self] in
                _ = await AVCaptureDevice.requestAccess(for: .audio)
                self?.reconfigureOutputs()
            }
        }
        showStatus("格式：\(next.displayName)")
    }

    public func toggleFrontBackCamera() {
        isFrontCamera.toggle()
        previewState.resetFaceTracking()
        isFaceDetectedForBeauty = false
        syncMetalRenderConfig()
        UIImpactFeedbackGenerator(style: .medium).impactOccurred()
        engine.switchCamera(
            to: isFrontCamera ? .front : .back,
            format: captureFormat,
            isHDREnabled: isHDREnabled,
            isDepthEnabled: isPortraitDepthEnabled
        )
    }

    public func cycleFlashMode() {
        guard supportsFlash else { return }
        flashMode = flashMode.next
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
    }

    public func togglePortraitDepth() {
        guard supportsPortraitDepth else {
            showStatus("当前镜头不支持人像景深光圈")
            return
        }
        if !isPortraitDepthEnabled && captureFormat != .heif {
            captureFormat = .heif
            showStatus("开启景深光圈已自动切换为 HEIF")
        }
        isPortraitDepthEnabled.toggle()
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
    }

    // MARK: - Zoom

    public func selectZoomPreset(_ preset: CameraZoomPreset) {
        currentDeviceZoom = preset.deviceZoomFactor
        currentDisplayZoom = preset.displayFactor
        engine.setDeviceZoom(preset.deviceZoomFactor, ramp: true)
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
    }

    public func beginPinchZoom() {
        pinchStartDeviceZoom = currentDeviceZoom
    }

    public func updatePinchZoom(scale: CGFloat) {
        let nextDevice = min(max(pinchStartDeviceZoom * scale, minDeviceZoom), maxDeviceZoom)
        currentDeviceZoom = nextDevice
        currentDisplayZoom = max(0.5, nextDevice / max(1.0, wideBaseZoomFactor))
        engine.setDeviceZoom(nextDevice, ramp: false)
    }

    // MARK: - Focus, Exposure & Pro Manual Controls

    public func tapToFocus(atNormalizedPoint point: CGPoint, lock: Bool = false) {
        focusPointNormalized = point
        isFocusLocked = lock
        isManualFocus = false
        engine.focusAndExpose(atNormalizedPoint: point, lockAEAF: lock)
        UIImpactFeedbackGenerator(style: lock ? .medium : .light).impactOccurred()

        focusHideTask?.cancel()
        if !lock {
            focusHideTask = Task { @MainActor [weak self] in
                try? await Task.sleep(for: .seconds(2.2))
                guard let self, !Task.isCancelled, !self.isFocusLocked else { return }
                self.focusPointNormalized = nil
            }
        }
    }

    public func adjustEVBias(_ newValue: Double) {
        let clamped = min(max(newValue, minEV), maxEV)
        evBias = clamped
        isManualExposure = false
        engine.setEVBias(Float(clamped))
    }

    public func adjustManualISO(_ newValue: Double) {
        let clamped = min(max(newValue, minISO), maxISO)
        manualISO = clamped
        isManualExposure = true
        engine.setManualExposure(iso: Float(clamped), shutterSeconds: manualShutterSeconds)
    }

    public func adjustManualShutter(_ newSeconds: Double) {
        let clamped = min(max(newSeconds, minShutterSeconds), maxShutterSeconds)
        manualShutterSeconds = clamped
        isManualExposure = true
        engine.setManualExposure(iso: Float(manualISO), shutterSeconds: clamped)
    }

    public func adjustManualWB(_ kelvin: Double) {
        let clamped = min(max(kelvin, 2500), 8500)
        manualWBKelvin = clamped
        isManualWhiteBalance = true
        engine.setManualWhiteBalance(kelvin: clamped)
    }

    public func adjustManualFocus(_ position: Double) {
        let clamped = min(max(position, 0.0), 1.0)
        manualFocusPosition = clamped
        isManualFocus = true
        focusPointNormalized = nil
        isFocusLocked = false
        engine.setManualFocus(lensPosition: Float(clamped))
    }

    public func resetActiveProParameterToAuto() {
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
        switch activeProParameter {
        case .ev:
            evBias = 0
            engine.setEVBias(0)
        case .iso, .shutter:
            isManualExposure = false
            evBias = 0
            engine.setAutoExposure()
        case .whiteBalance:
            isManualWhiteBalance = false
            engine.setAutoWhiteBalance()
        case .focus:
            isManualFocus = false
            isFocusLocked = false
            engine.setAutoFocus()
        }
    }

    public func resetManualControlsToAuto() {
        isManualExposure = false
        isManualWhiteBalance = false
        isManualFocus = false
        isFocusLocked = false
        evBias = 0
        engine.resetAllToAuto()
    }

    // MARK: - Live Presets

    public func selectOriginalPreset() {
        selectedPresetID = nil
        selectedPresetName = "原片"
        activeRecipe = nil
        presetIntensity = 1.0
        syncMetalRenderConfig()
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
    }

    public func selectPreset(_ preset: PhotoPreset) {
        selectedPresetID = preset.id
        selectedPresetName = preset.name
        activeRecipe = preset.recipe
        if presetIntensity <= 0.01 {
            presetIntensity = 1.0
        }
        syncMetalRenderConfig()
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
    }

    public func updatePresetIntensity(_ value: Double) {
        presetIntensity = min(max(value, 0.0), 1.0)
        syncMetalRenderConfig()
    }

    public func setHoldingOriginalPreview(_ held: Bool) {
        guard isHoldingOriginalPreview != held else { return }
        isHoldingOriginalPreview = held
        syncMetalRenderConfig()
    }

    public func currentPhotoGradeSettings() -> PhotoGradeSettings {
        var grade = PhotoGradeSettings.default
        if let presetID = selectedPresetID, let recipe = activeRecipe {
            grade.applyPresetRecipe(recipe, presetID: presetID, intensity: presetIntensity)
        }
        if aspectRatio != .fourThree {
            grade.cropAspect = aspectRatio.photoCropAspect
            grade.crop = NormalizedCropRect.centered(
                for: aspectRatio.photoCropAspect,
                sourceAspect: 3.0 / 4.0
            )
        }
        return grade
    }

    // MARK: - Beauty v2 Controls (One-Tap Curated Looks + Fine-Tune Toggles)

    public func selectBeautyLook(_ look: CameraBeautyLook?) {
        selectedBeautyLook = look
        if let look {
            if beautyMasterIntensity < 0.1 { beautyMasterIntensity = 0.78 }
            isBeautyEnabled = true
            isBeautyMakeupEnabled = true
            isFaceSlimEnabled = true
            beautyIntensity = 0.72
            beautyMakeupIntensity = 0.72
            faceSlimIntensity = 0.62
            syncMetalRenderConfig()
            UIImpactFeedbackGenerator(style: .light).impactOccurred()
            showStatus("已启用「\(look.title)」· \(look.subtitle)")
        } else {
            resetBeautyEffects()
        }
    }

    public func updateBeautyMasterIntensity(_ value: Double) {
        beautyMasterIntensity = min(max(value, 0.0), 1.0)
        syncMetalRenderConfig()
    }

    public func toggleOneTapBeauty() {
        isBeautyEnabled.toggle()
        if isBeautyEnabled && beautyIntensity < 0.05 {
            beautyIntensity = 0.65
        }
        syncMetalRenderConfig()
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
        showStatus(isBeautyEnabled ? "美颜磨皮已开启" : "美颜磨皮已关闭")
    }

    public func toggleOneTapMakeup() {
        isBeautyMakeupEnabled.toggle()
        if isBeautyMakeupEnabled && beautyMakeupIntensity < 0.05 {
            beautyMakeupIntensity = 0.62
        }
        syncMetalRenderConfig()
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
        showStatus(isBeautyMakeupEnabled ? "自然微妆已开启" : "自然微妆已关闭")
    }

    public func toggleOneTapFaceSlim() {
        isFaceSlimEnabled.toggle()
        if isFaceSlimEnabled && faceSlimIntensity < 0.05 {
            faceSlimIntensity = 0.55
        }
        syncMetalRenderConfig()
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
        showStatus(isFaceSlimEnabled ? "瘦脸微调已开启" : "瘦脸微调已关闭")
    }

    public func updateBeautyIntensity(_ value: Double) {
        beautyIntensity = min(max(value, 0.0), 1.0)
        isBeautyEnabled = beautyIntensity > 0.01
        syncMetalRenderConfig()
    }

    public func updateMakeupIntensity(_ value: Double) {
        beautyMakeupIntensity = min(max(value, 0.0), 1.0)
        isBeautyMakeupEnabled = beautyMakeupIntensity > 0.01
        syncMetalRenderConfig()
    }

    public func updateFaceSlimIntensity(_ value: Double) {
        faceSlimIntensity = min(max(value, 0.0), 1.0)
        isFaceSlimEnabled = faceSlimIntensity > 0.01
        syncMetalRenderConfig()
    }

    public func resetBeautyEffects() {
        selectedBeautyLook = nil
        beautyMasterIntensity = 0.78
        isBeautyEnabled = false
        isBeautyMakeupEnabled = false
        isFaceSlimEnabled = false
        beautyIntensity = 0.65
        beautyMakeupIntensity = 0.62
        faceSlimIntensity = 0.55
        isFaceDetectedForBeauty = false
        syncMetalRenderConfig()
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
        showStatus("已恢复原图质感")
    }

    private func syncMetalRenderConfig() {
        var previewGrade = PhotoGradeSettings.default
        if let presetID = selectedPresetID, let recipe = activeRecipe {
            previewGrade.applyPresetRecipe(recipe, presetID: presetID, intensity: presetIntensity)
        }
        previewState.updateRenderConfig(
            grade: previewGrade,
            beauty: currentBeautySettings,
            isHDREnabled: isHDREnabled,
            isBypassingGrade: isHoldingOriginalPreview,
            isFrontCamera: isFrontCamera
        )
    }

    private struct SendableCIImageBox: @unchecked Sendable {
        let image: CIImage
    }

    /// Refreshes mini thumbnails for the preset strip using the current live camera frame.
    public func refreshLivePresetThumbnails(builtIns: [PhotoPreset], userPresets: [PhotoPreset]) {
        guard let baseCI = previewState.captureThumbnailBaseCI() else { return }
        let baseBox = SendableCIImageBox(image: baseCI)
        let engine = photoEngine
        let allPresets = builtIns + userPresets

        Task.detached(priority: .utility) { [weak self] in
            var rendered: [String: UIImage] = [:]
            if let origCG = engine.renderPresetThumbnailCGImage(baseCI: baseBox.image, grade: .default) {
                rendered[PhotoPreset.originalID] = UIImage(cgImage: origCG)
            }
            for preset in allPresets {
                var g = PhotoGradeSettings.default
                g.applyPresetRecipe(preset.recipe, presetID: preset.id, intensity: 1.0)
                if let cg = engine.renderPresetThumbnailCGImage(baseCI: baseBox.image, grade: g) {
                    rendered[preset.id] = UIImage(cgImage: cg)
                }
            }
            let snapshot = rendered
            await MainActor.run { [weak self] in
                self?.livePresetThumbnails = snapshot
            }
        }
    }

    // MARK: - Target Album Selection

    public func selectTargetProject(_ project: VeyoProject) {
        targetProjectID = project.id
        targetProjectName = project.name
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
        showStatus("拍摄将自动存入「\(project.name)」")
    }

    // MARK: - Shutter Capture & Photos + Veyo Album Sync

    public func triggerCapture(viewModel: DarkroomViewModel) {
        guard isAuthorized, !isCapturing else { return }
        isCapturing = true

        UIImpactFeedbackGenerator(style: .medium).impactOccurred()
        withAnimation(.easeOut(duration: 0.06)) {
            shutterFlashOpacity = 0.85
        }
        Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(90))
            withAnimation(.easeIn(duration: 0.16)) {
                self?.shutterFlashOpacity = 0
            }
        }

        let gradeSnapshot = currentPhotoGradeSettings()
        let beautySnapshot = currentBeautySettings
        let presetActive = (selectedPresetID != nil && activeRecipe != nil)
        let shouldBakeCopy = alsoSaveBakedPresetCopy && presetActive
        let chosenFormat = captureFormat
        let chosenFlash = flashMode
        let chosenHDR = isHDREnabled
        let chosenDepth = isPortraitDepthEnabled && supportsPortraitDepth && chosenFormat == .heif
        let chosenAperture = chosenDepth ? selectedApertureStop.numericStop : nil
        let targetProject = targetProjectID ?? viewModel.ensureDefaultCameraProject().id
        let exportCfg = viewModel.exportConfig

        engine.capturePhoto(
            format: chosenFormat,
            flashMode: chosenFlash,
            isHDREnabled: chosenHDR,
            isDepthEnabled: chosenDepth,
            apertureStop: chosenAperture
        ) { [weak self] payload in
            Task { @MainActor [weak self] in
                guard let self else { return }
                await self.handleCapturedPayload(
                    payload,
                    grade: gradeSnapshot,
                    beauty: beautySnapshot,
                    targetProjectID: targetProject,
                    shouldBakeCopy: shouldBakeCopy,
                    exportConfig: exportCfg,
                    viewModel: viewModel
                )
                self.isCapturing = false
            }
        }
    }

    private func handleCapturedPayload(
        _ payload: CapturedPhotoPayload,
        grade: PhotoGradeSettings,
        beauty: CameraBeautySettings,
        targetProjectID: UUID,
        shouldBakeCopy: Bool,
        exportConfig: ExportConfiguration,
        viewModel: DarkroomViewModel
    ) async {
        defer {
            if let movURL = payload.livePhotoMovieURL {
                try? FileManager.default.removeItem(at: movURL)
            }
        }

        if let errorMessage = payload.errorMessage {
            showStatus("拍摄失败：\(errorMessage)")
            return
        }
        guard let stillData = payload.stillData else {
            showStatus("未获取到照片数据")
            return
        }

        let auth = await PHPhotoLibrary.requestAuthorization(for: .readWrite)
        guard auth == .authorized || auth == .limited else {
            showStatus("需要相册写入权限才能保存照片")
            return
        }

        let stamp = Self.filenameFormatter.string(from: Date())
        let ext = payload.format.fileExtension
        let filename = "VEYO_\(stamp).\(ext)"
        let engine = photoEngine

        // When one-tap beauty or face slimming is active on non-RAW captures, bake it onto the saved still.
        let effectiveStillData: Data
        let didBakeBeauty: Bool
        if beauty.isActive && payload.format != .raw {
            let renderedBeautyData: Data? = await Task.detached(priority: .userInitiated) {
                guard let baseCI = CIImage(data: stillData, options: [.applyOrientationProperty: true]) else {
                    return nil
                }
                let face = CameraFaceLandmarkTracker.detectPrimaryFace(in: baseCI)
                let processed = CameraBeautyProcessor.apply(to: baseCI, settings: beauty, face: face, isPreview: false)
                let colorSpace = CGColorSpace(name: CGColorSpace.displayP3) ?? CGColorSpaceCreateDeviceRGB()
                if let heif = engine.ciContext.heifRepresentation(of: processed, format: .RGBA8, colorSpace: colorSpace, options: [:]) {
                    return heif
                }
                return engine.ciContext.jpegRepresentation(of: processed, colorSpace: colorSpace, options: [:])
            }.value
            if let renderedBeautyData {
                effectiveStillData = renderedBeautyData
                didBakeBeauty = true
            } else {
                effectiveStillData = stillData
                didBakeBeauty = false
            }
        } else {
            effectiveStillData = stillData
            didBakeBeauty = false
        }

        let savedLocalID: String?
        do {
            savedLocalID = try await saveOriginalToPhotos(
                stillData: effectiveStillData,
                liveMovieURL: payload.livePhotoMovieURL,
                filename: filename,
                format: payload.format
            )
        } catch {
            showStatus("保存到系统相册失败：\(error.localizedDescription)")
            return
        }

        guard let localIdentifier = savedLocalID else {
            showStatus("保存完成，但未获取到相册标识")
            return
        }

        let thumbUIImage: UIImage? = await Task.detached(priority: .userInitiated) {
            guard let ci = CIImage(data: effectiveStillData, options: [.applyOrientationProperty: true]) else {
                return nil
            }
            let extent = ci.extent
            let maxSide = max(extent.width, extent.height)
            let scale = maxSide > 320 ? (320.0 / maxSide) : 1.0
            let scaled = ci.transformed(by: CGAffineTransform(scaleX: scale, y: scale))
            let graded = grade.isEdited
                ? engine.applyGrade(grade, to: scaled, applyColorAdjustments: true, applyCrop: true, isPreview: true, refineSmartBrushEdges: false)
                : scaled
            guard let cg = engine.ciContext.createCGImage(graded, from: graded.extent) else {
                return nil
            }
            return UIImage(cgImage: cg)
        }.value

        var badgeParts: [String] = [payload.format == .raw ? "ProRAW" : payload.format.shortLabel]
        if payload.isHDR { badgeParts.append("HDR") }
        if let f = payload.apertureStop {
            badgeParts.append(String(format: "f/%.1f", f))
        } else if payload.isDepthIncluded {
            badgeParts.append("f/自动")
        }
        if didBakeBeauty {
            if let look = beauty.selectedLook {
                badgeParts.append(look.title)
            } else {
                if beauty.isBeautyEnabled { badgeParts.append("美颜") }
                if beauty.isMakeupEnabled { badgeParts.append("微妆") }
                if beauty.isFaceSlimEnabled { badgeParts.append("瘦脸") }
            }
        } else if beauty.isActive && payload.format == .raw {
            showStatus("ProRAW 已保留无损原片（美颜仅用于实时预览）")
        }
        let specBadge = badgeParts.joined(separator: " · ")

        if let entryID = viewModel.recordCameraCapture(
            projectID: targetProjectID,
            localIdentifier: localIdentifier,
            filename: filename,
            photoGrade: grade,
            thumbnail: thumbUIImage,
            specBadge: specBadge
        ) {
            sessionCaptureCount += 1
            lastCapture = CameraLastCapture(
                projectID: targetProjectID,
                entryID: entryID,
                localIdentifier: localIdentifier,
                filename: filename,
                formatLabel: specBadge
            )
            if let thumbUIImage {
                lastCaptureThumbnail = thumbUIImage
            }
        }

        if shouldBakeCopy {
            let bakedExt = exportConfig.photoFormat.fileExtension
            let bakedURL = FileManager.default.temporaryDirectory
                .appendingPathComponent("VEYO_\(stamp)_Look.\(bakedExt)")
            Task.detached(priority: .utility) {
                defer { try? FileManager.default.removeItem(at: bakedURL) }
                do {
                    _ = try engine.exportFullResolution(
                        fromData: stillData,
                        filename: filename,
                        fileExtension: ext,
                        grade: grade,
                        configuration: exportConfig,
                        outputURL: bakedURL,
                        maskImages: [:]
                    )
                    try await PHPhotoLibrary.shared().performChanges {
                        PHAssetChangeRequest.creationRequestForAssetFromImage(atFileURL: bakedURL)
                    }
                } catch {
                    // Best-effort baked copy
                }
            }
        }
    }

    private final class SendableStringBox: @unchecked Sendable {
        private let lock = NSLock()
        private var storage: String?
        func set(_ value: String?) {
            lock.lock()
            storage = value
            lock.unlock()
        }
        func get() -> String? {
            lock.lock()
            defer { lock.unlock() }
            return storage
        }
    }

    private nonisolated func saveOriginalToPhotos(
        stillData: Data,
        liveMovieURL: URL?,
        filename: String,
        format: CameraCaptureFormat
    ) async throws -> String? {
        let albumTitle = "Veyo Camera"
        let fetchOptions = PHFetchOptions()
        fetchOptions.predicate = NSPredicate(format: "title = %@", albumTitle)
        let existingAlbumID = PHAssetCollection.fetchAssetCollections(with: .album, subtype: .any, options: fetchOptions).firstObject?.localIdentifier

        let idBox = SendableStringBox()
        try await PHPhotoLibrary.shared().performChanges {
            let request = PHAssetCreationRequest.forAsset()
            let photoOptions = PHAssetResourceCreationOptions()
            photoOptions.originalFilename = filename
            if format == .raw {
                photoOptions.uniformTypeIdentifier = UTType.rawImage.identifier
            } else {
                photoOptions.uniformTypeIdentifier = UTType.heic.identifier
            }
            request.addResource(with: .photo, data: stillData, options: photoOptions)

            if format == .live, let liveMovieURL {
                let movieOptions = PHAssetResourceCreationOptions()
                movieOptions.originalFilename = (filename as NSString).deletingPathExtension + ".MOV"
                request.addResource(with: .pairedVideo, fileURL: liveMovieURL, options: movieOptions)
            }

            if let placeholder = request.placeholderForCreatedAsset {
                idBox.set(placeholder.localIdentifier)
                if let existingAlbumID,
                   let existingAlbum = PHAssetCollection.fetchAssetCollections(withLocalIdentifiers: [existingAlbumID], options: nil).firstObject,
                   let albumChange = PHAssetCollectionChangeRequest(for: existingAlbum) {
                    albumChange.addAssets([placeholder] as NSFastEnumeration)
                } else {
                    let createAlbum = PHAssetCollectionChangeRequest.creationRequestForAssetCollection(withTitle: albumTitle)
                    createAlbum.addAssets([placeholder] as NSFastEnumeration)
                }
            }
        }
        return idBox.get()
    }

    // MARK: - CoreMotion Horizon Level (Background Queue)

    private func updateMotionTracking() {
        if showLevel && isViewActive {
            motionBridge.start { [weak self] degrees in
                Task { @MainActor [weak self] in
                    guard let self else { return }
                    if abs(self.rollDegrees - degrees) >= 0.45 {
                        self.rollDegrees = degrees
                    }
                }
            }
        } else {
            motionBridge.stop()
            rollDegrees = 0
        }
    }

    private func showStatus(_ message: String) {
        statusDismissTask?.cancel()
        statusMessage = message
        statusDismissTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(2.2))
            guard !Task.isCancelled else { return }
            self?.statusMessage = nil
        }
    }

    private static let filenameFormatter: DateFormatter = {
        let f = DateFormatter()
        f.calendar = Calendar(identifier: .gregorian)
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyyMMdd_HHmmss"
        return f
    }()
}
