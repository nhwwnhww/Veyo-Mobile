@preconcurrency import AVFoundation
@preconcurrency import CoreMotion
import CoreImage
import Foundation
import Observation
@preconcurrency import Photos
import SwiftUI
import UIKit
import UniformTypeIdentifiers
import VeyoMobileCore
import VeyoPhotoEngine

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
    let sessionQueue = DispatchQueue(label: "com.veyo.mobile.camera.session", qos: .userInitiated)
    let videoOutputQueue = DispatchQueue(label: "com.veyo.mobile.camera.video", qos: .userInteractive)

    let session = AVCaptureSession()
    let videoOutput = AVCaptureVideoDataOutput()
    let photoOutput = AVCapturePhotoOutput()

    private let previewState: CameraMetalPreviewState
    private var videoInput: AVCaptureDeviceInput?
    private var audioInput: AVCaptureDeviceInput?
    private var activeDevice: AVCaptureDevice?
    private var isConfigured = false
    private var currentPosition: AVCaptureDevice.Position = .back
    private var wideBaseZoomFactor: CGFloat = 1.0

    private let delegateLock = NSLock()
    private var inFlightDelegates: [Int64: PhotoCaptureDelegateProxy] = [:]

    private let controlLock = NSLock()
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

    var onCapabilitiesUpdated: (@Sendable (CameraDeviceCapabilities) -> Void)?
    var onTelemetryUpdated: (@Sendable (CameraTelemetry) -> Void)?
    var onSessionError: (@Sendable (String) -> Void)?

    private var lastTelemetryTimestamp: CFTimeInterval = 0

    init(previewState: CameraMetalPreviewState) {
        self.previewState = previewState
        super.init()
    }

    func configureAndStart(
        position: AVCaptureDevice.Position,
        format: CameraCaptureFormat,
        isHDREnabled: Bool,
        isDepthEnabled: Bool
    ) {
        sessionQueue.async { [weak self] in
            guard let self else { return }
            self.currentPosition = position
            self.configureSessionLocked(
                position: position,
                format: format,
                isHDREnabled: isHDREnabled,
                isDepthEnabled: isDepthEnabled
            )
            if !self.session.isRunning {
                self.session.startRunning()
            }
        }
    }

    func stop() {
        sessionQueue.async { [weak self] in
            guard let self else { return }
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
                self.configureSessionLocked(
                    position: req.position,
                    format: req.format,
                    isHDREnabled: req.isHDREnabled,
                    isDepthEnabled: req.isDepthEnabled
                )
                if !self.session.isRunning {
                    self.session.startRunning()
                }
            }
        }
    }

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
                let wantsRaw = (next.format == .raw) && self.photoOutput.isAppleProRAWSupported
                let wantsLive = (next.format == .live) && self.photoOutput.isLivePhotoCaptureSupported && !wantsRaw
                let wantsDepth = next.isDepthEnabled && (next.format == .heif) && self.photoOutput.isDepthDataDeliverySupported
                let needsChange = (self.photoOutput.isAppleProRAWEnabled != wantsRaw)
                    || (self.photoOutput.isLivePhotoCaptureEnabled != wantsLive)
                    || (self.photoOutput.isDepthDataDeliveryEnabled != wantsDepth)
                guard needsChange else { continue }

                self.session.beginConfiguration()
                self.applyPhotoOutputConfigurationLocked(
                    format: next.format,
                    isHDREnabled: true,
                    isDepthEnabled: next.isDepthEnabled
                )
                self.session.commitConfiguration()
                self.emitCapabilitiesLocked()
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

    private func configureSessionLocked(
        position: AVCaptureDevice.Position,
        format: CameraCaptureFormat,
        isHDREnabled: Bool,
        isDepthEnabled: Bool
    ) {
        session.beginConfiguration()
        session.sessionPreset = .photo

        if let existing = videoInput {
            session.removeInput(existing)
            videoInput = nil
        }

        guard let device = discoverDevice(for: position) else {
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

        // Optional audio input for Live Photos (only if microphone already authorized)
        if audioInput == nil, AVCaptureDevice.authorizationStatus(for: .audio) == .authorized,
           let audioDevice = AVCaptureDevice.default(for: .audio),
           let audioIn = try? AVCaptureDeviceInput(device: audioDevice),
           session.canAddInput(audioIn) {
            session.addInput(audioIn)
            audioInput = audioIn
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
            }
            isConfigured = true
        }

        // Configure video connection orientation & front mirroring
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

        applyPhotoOutputConfigurationLocked(
            format: format,
            isHDREnabled: isHDREnabled,
            isDepthEnabled: isDepthEnabled
        )

        session.commitConfiguration()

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

    private func applyPhotoOutputConfigurationLocked(
        format: CameraCaptureFormat,
        isHDREnabled: Bool,
        isDepthEnabled: Bool
    ) {
        photoOutput.maxPhotoQualityPrioritization = .quality

        let wantsRaw = (format == .raw) && photoOutput.isAppleProRAWSupported
        let wantsLive = (format == .live) && photoOutput.isLivePhotoCaptureSupported && !wantsRaw
        let wantsDepth = isDepthEnabled && (format == .heif) && photoOutput.isDepthDataDeliverySupported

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
        _ = isHDREnabled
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
            // Portrait sensor mapping: screen (x, y) -> camera device point (y, 1 - x) for back camera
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

            // Flash mode
            let avFlash: AVCaptureDevice.FlashMode = switch flashMode {
            case .auto: .auto
            case .on: .on
            case .off: .off
            }
            if self.photoOutput.supportedFlashModes.contains(avFlash) {
                settings.flashMode = avFlash
            }

            // Quality / HDR prioritization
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
        previewState.updatePixelBuffer(pixelBuffer)

        let now = CACurrentMediaTime()
        if now - lastTelemetryTimestamp >= 0.2, let device = activeDevice {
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

// MARK: - MainActor Observable Camera Controller

@MainActor
@Observable
public final class VeyoCameraController {
    // Authorization & Session state
    public var isAuthorized: Bool = false
    public var permissionDeniedMessage: String?
    public var statusMessage: String?
    public var isCapturing: Bool = false
    public var shutterFlashOpacity: Double = 0

    // Mode & Capture Settings (persisted lightly in UserDefaults)
    public var shootingMode: CameraShootingMode {
        didSet {
            UserDefaults.standard.set(shootingMode.rawValue, forKey: "veyo.camera.shootingMode")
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
            updateMotionTracking()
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
    public var selectedApertureStop: CameraApertureStop = .f2_0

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
    public var rollDegrees: Double = 0

    // Live Preset state
    public var isPresetDrawerOpen: Bool = false
    public var presetCategory: CameraPresetCategory = .builtIn
    public var selectedPresetID: String? = nil
    public var selectedPresetName: String = "原片"
    public var presetIntensity: Double = 1.0
    public var isHoldingOriginalPreview: Bool = false
    public var livePresetThumbnails: [String: UIImage] = [:]

    // Target Album & Capture Feedback
    public var targetProjectID: UUID?
    public var targetProjectName: String = "微影相机"
    public var lastCapture: CameraLastCapture?
    public var lastCaptureThumbnail: UIImage?
    public var sessionCaptureCount: Int = 0

    // Engine & Bridge
    public let previewState: CameraMetalPreviewState
    @ObservationIgnored private let engine: CameraSessionEngine
    @ObservationIgnored private let photoEngine: PhotoEngine
    @ObservationIgnored private let motionManager = CMMotionManager()
    @ObservationIgnored private var focusHideTask: Task<Void, Never>?
    @ObservationIgnored private var statusDismissTask: Task<Void, Never>?
    @ObservationIgnored private var activeRecipe: PhotoPresetRecipe?
    @ObservationIgnored private var pinchStartDeviceZoom: CGFloat = 2.0

    public init(photoEngine: PhotoEngine) {
        self.photoEngine = photoEngine
        let preview = CameraMetalPreviewState(photoEngine: photoEngine)
        self.previewState = preview
        self.engine = CameraSessionEngine(previewState: preview)

        let defaults = UserDefaults.standard
        self.shootingMode = CameraShootingMode(rawValue: defaults.string(forKey: "veyo.camera.shootingMode") ?? "") ?? .auto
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

        engine.onCapabilitiesUpdated = { [weak self] caps in
            Task { @MainActor [weak self] in
                self?.applyCapabilities(caps)
            }
        }
        engine.onTelemetryUpdated = { [weak self] t in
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
        engine.onSessionError = { [weak self] msg in
            Task { @MainActor [weak self] in
                self?.showStatus(msg)
            }
        }
    }

    // MARK: - Lifecycle

    public func start(viewModel: DarkroomViewModel) async {
        // Bind default target album ("微影相机")
        let defaultProject = viewModel.ensureDefaultCameraProject()
        if targetProjectID == nil {
            targetProjectID = defaultProject.id
            targetProjectName = defaultProject.name
        }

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

        // Request microphone quietly if user is in Live Photo mode
        if captureFormat == .live && AVCaptureDevice.authorizationStatus(for: .audio) == .notDetermined {
            _ = await AVCaptureDevice.requestAccess(for: .audio)
        }

        syncMetalRenderConfig()
        engine.configureAndStart(
            position: isFrontCamera ? .front : .back,
            format: captureFormat,
            isHDREnabled: isHDREnabled,
            isDepthEnabled: isPortraitDepthEnabled
        )
        updateMotionTracking()
    }

    public func stop() {
        engine.stop()
        motionManager.stopDeviceMotionUpdates()
        focusHideTask?.cancel()
        statusDismissTask?.cancel()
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
            Task {
                _ = await AVCaptureDevice.requestAccess(for: .audio)
            }
        }
        showStatus("格式：\(next.displayName)")
    }

    public func toggleFrontBackCamera() {
        isFrontCamera.toggle()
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

    private func syncMetalRenderConfig() {
        var previewGrade = PhotoGradeSettings.default
        if let presetID = selectedPresetID, let recipe = activeRecipe {
            previewGrade.applyPresetRecipe(recipe, presetID: presetID, intensity: presetIntensity)
        }
        previewState.updateRenderConfig(
            grade: previewGrade,
            isHDREnabled: isHDREnabled,
            isBypassingGrade: isHoldingOriginalPreview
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

        // Tactile shutter feedback & quick viewfinder blink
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
        let presetActive = (selectedPresetID != nil && activeRecipe != nil)
        let shouldBakeCopy = alsoSaveBakedPresetCopy && presetActive
        let chosenFormat = captureFormat
        let chosenFlash = flashMode
        let chosenHDR = isHDREnabled
        let chosenDepth = isPortraitDepthEnabled && supportsPortraitDepth && chosenFormat == .heif
        let chosenAperture = chosenDepth ? selectedApertureStop.rawValue : nil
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

        // Request Photos permission
        let auth = await PHPhotoLibrary.requestAuthorization(for: .readWrite)
        guard auth == .authorized || auth == .limited else {
            showStatus("需要相册写入权限才能保存照片")
            return
        }

        let stamp = Self.filenameFormatter.string(from: Date())
        let ext = payload.format.fileExtension
        let filename = "VEYO_\(stamp).\(ext)"

        // 1. Save original to system Photos + "Veyo Camera" album
        let savedLocalID: String?
        do {
            savedLocalID = try await saveOriginalToPhotos(
                stillData: stillData,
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

        // 2. Render instant graded thumbnail for bottom-left preview & project card
        let engine = photoEngine
        let thumbUIImage: UIImage? = await Task.detached(priority: .userInitiated) {
            guard let ci = CIImage(data: stillData, options: [.applyOrientationProperty: true]) else {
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

        // 3. Build spec badge
        var badgeParts: [String] = [payload.format == .raw ? "ProRAW" : payload.format.shortLabel]
        if payload.isHDR { badgeParts.append("HDR") }
        if let f = payload.apertureStop { badgeParts.append(String(format: "f/%.1f", f)) }
        let specBadge = badgeParts.joined(separator: " · ")

        // 4. Index non-destructively into target Veyo album (with active preset recipe attached) + trigger LAN sync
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

        // 5. Optional: asynchronously export & save a preset-baked HEIC copy to Photos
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

    private func saveOriginalToPhotos(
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

    // MARK: - CoreMotion Horizon Level

    private func updateMotionTracking() {
        if showLevel && motionManager.isDeviceMotionAvailable {
            motionManager.deviceMotionUpdateInterval = 1.0 / 20.0
            motionManager.startDeviceMotionUpdates(to: .main) { [weak self] motion, _ in
                guard let motion else { return }
                let g = motion.gravity
                let angleRad = atan2(g.x, -g.y)
                let degrees = angleRad * 180.0 / .pi
                Task { @MainActor [weak self] in
                    guard let self else { return }
                    if abs(self.rollDegrees - degrees) >= 0.35 {
                        self.rollDegrees = degrees
                    }
                }
            }
        } else {
            motionManager.stopDeviceMotionUpdates()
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
