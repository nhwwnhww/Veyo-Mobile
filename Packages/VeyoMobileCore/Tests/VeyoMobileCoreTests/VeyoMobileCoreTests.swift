import XCTest
@testable import VeyoMobileCore

final class VeyoMobileCoreTests: XCTestCase {
    func testBasicGradeSettingsClampingAndDefaults() {
        let defaults = BasicGradeSettings.default
        XCTAssertTrue(defaults.isDefault)
        XCTAssertEqual(defaults.exposure, 0)

        var clamped = BasicGradeSettings(
            exposure: 9.0,
            contrast: -250.0,
            highlights: .nan,
            shadows: .infinity,
            temperature: 45.0,
            tint: -15.0,
            saturation: 120.0
        )
        XCTAssertEqual(clamped.exposure, 4.0)
        XCTAssertEqual(clamped.contrast, -100.0)
        XCTAssertEqual(clamped.highlights, 0.0)
        XCTAssertEqual(clamped.shadows, 0.0)
        XCTAssertEqual(clamped.temperature, 45.0)
        XCTAssertEqual(clamped.tint, -15.0)
        XCTAssertEqual(clamped.saturation, 100.0)
        XCTAssertFalse(clamped.isDefault)

        clamped.reset(parameter: .exposure)
        XCTAssertEqual(clamped.exposure, 0.0)
        clamped.reset()
        XCTAssertTrue(clamped.isDefault)
    }

    func testBasicGradeSettingsCodableResilience() throws {
        let json = #"{"exposure": 1.25, "saturation": 200}"#
        let data = try XCTUnwrap(json.data(using: .utf8))
        let decoded = try JSONDecoder().decode(BasicGradeSettings.self, from: data)
        XCTAssertEqual(decoded.exposure, 1.25)
        XCTAssertEqual(decoded.saturation, 100.0)
        XCTAssertEqual(decoded.contrast, 0.0)
    }

    func testGradeParameterFormatting() {
        XCTAssertEqual(GradeParameter.exposure.formattedValue(0.0), "0.00 EV")
        XCTAssertEqual(GradeParameter.exposure.formattedValue(1.5), "+1.50 EV")
        XCTAssertEqual(GradeParameter.contrast.formattedValue(-24.4), "-24")
        XCTAssertEqual(GradeParameter.saturation.formattedValue(0.0), "0")
    }

    func testExportResolutionDimensionsEvenAndAspectPreserving() {
        let orig = ExportResolution.original.resolvedDimensions(sourceWidth: 3841, sourceHeight: 2161)
        XCTAssertEqual(orig.width, 3840)
        XCTAssertEqual(orig.height, 2160)

        let hd = ExportResolution.hd1080p.resolvedDimensions(sourceWidth: 3840, sourceHeight: 2160)
        XCTAssertEqual(hd.width, 1920)
        XCTAssertEqual(hd.height, 1080)

        let portrait = ExportResolution.hd1080p.resolvedDimensions(sourceWidth: 2160, sourceHeight: 3840)
        XCTAssertEqual(portrait.width, 1080)
        XCTAssertEqual(portrait.height, 1920)
    }

    func testVideoClipMetadataBadgesAndTimecode() {
        let meta = VideoClipMetadata(
            filename: "C0012.MP4",
            containerKind: .standardVideo,
            durationSeconds: 65.5,
            nominalFrameRate: 24.0,
            pixelWidth: 3840,
            pixelHeight: 2160,
            codecFourCC: "hvc1",
            codecDisplayName: "HEVC",
            bitDepth: 10,
            chromaSubsampling: .yuv422,
            logProfileHint: .canonLog3Probable
        )
        XCTAssertEqual(meta.compactBadgeText, "4K 10-bit 4:2:2 C-Log3")
        XCTAssertEqual(VideoClipMetadata.formatDuration(65.5), "01:05")
        XCTAssertEqual(VideoClipMetadata.formatTimecode(seconds: 65.5, fps: 24.0), "00:01:05:12")
    }

    func testLANSyncPlatformWindowsRoundTrip() throws {
        let encoded = try JSONEncoder().encode(LANSyncPlatform.windows)
        XCTAssertEqual(String(data: encoded, encoding: .utf8), "\"windows\"")
        let decoded = try JSONDecoder().decode(LANSyncPlatform.self, from: encoded)
        XCTAssertEqual(decoded, .windows)
        XCTAssertTrue(decoded.isDesktop)
        XCTAssertEqual(decoded.shortTag, "Win")
        XCTAssertEqual(decoded.systemImage, "desktopcomputer")
    }

    func testVeyoProjectV1BackwardCompatibleDecoding() throws {
        let projectID = UUID()
        let json = """
        {
          "id": "\(projectID.uuidString)",
          "name": "Legacy Album",
          "createdAt": "2026-01-01T00:00:00Z",
          "updatedAt": "2026-01-02T00:00:00Z"
        }
        """
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let project = try decoder.decode(VeyoProject.self, from: Data(json.utf8))
        XCTAssertEqual(project.id, projectID)
        XCTAssertEqual(project.albumSyncID, projectID)
        XCTAssertTrue(project.deviceSyncLedgers.isEmpty)
        XCTAssertTrue(project.hasLocalChangesSinceSync(for: "mac-1"))
    }

    func testFieldLevelMergeAndSafeFallback() {
        let t0 = Date(timeIntervalSince1970: 1_700_000_000)
        let t1 = t0.addingTimeInterval(10)
        let t2 = t0.addingTimeInterval(20)

        var localPhoto = PhotoGradeSettings()
        localPhoto.exposure = 1.25
        var localEntry = ProjectMediaEntry(
            assetType: .photo,
            source: .photoLibrary(localIdentifier: "id-1", filename: "IMG_0001.DNG"),
            rating: 2,
            photoGrade: localPhoto,
            editedAt: t2,
            ratingUpdatedAt: t0,
            gradeUpdatedAt: t2,
            lastModifiedByDeviceID: "iphone-1"
        )
        let localOnlyEntry = ProjectMediaEntry(
            assetType: .photo,
            source: .photoLibrary(localIdentifier: "id-2", filename: "IMG_0002.DNG"),
            rating: 0
        )
        var project = VeyoProject(name: "Trip", workflowMode: .photo, entries: [localEntry, localOnlyEntry])

        var remotePhoto = PhotoGradeSettings()
        remotePhoto.exposure = -0.5
        let incomingItem = VeyoHandoffItem(
            assetType: "photo",
            filename: "IMG_0001.DNG",
            relativePath: nil,
            fileSizeBytes: nil,
            rating: 5,
            isEdited: true,
            editedAt: t1,
            ratingUpdatedAt: t1,
            gradeUpdatedAt: t0,
            lastModifiedByDeviceID: "win-1",
            photoGrade: .from(remotePhoto),
            videoGrade: nil
        )
        let pack = VeyoHandoffPack(
            exportedAt: t1,
            projectID: project.id,
            albumSyncID: project.albumSyncID,
            projectName: project.name,
            workflowMode: project.workflowMode.rawValue,
            items: [incomingItem]
        )

        let preview = VeyoHandoffPack.previewDiff(
            localProject: project,
            remotePack: pack,
            peerID: "win-1",
            peerName: "Studio PC",
            peerPlatform: .windows
        )
        XCTAssertTrue(preview.remoteHasProject)
        XCTAssertEqual(preview.pullItemCount, 1)
        XCTAssertEqual(preview.ratingOnlyPullCount, 1)
        XCTAssertEqual(preview.gradePullCount, 0)
        XCTAssertEqual(preview.conflictCount, 1)
        XCTAssertEqual(preview.localOnlyCount, 1)
        XCTAssertEqual(preview.pushItemCount, 2)

        let summary = VeyoHandoffPack.apply(pack, to: &project, newestWins: true)
        XCTAssertEqual(summary.updatedPhotos, 1)
        XCTAssertEqual(summary.ratingOnlyMerged, 1)
        XCTAssertEqual(summary.conflicts, 1)
        // Incoming rating (t1 > t0) wins, local grade (t2 > t0) stays intact!
        XCTAssertEqual(project.entries[0].rating, 5)
        XCTAssertEqual(project.entries[0].photoGrade?.exposure, 1.25)

        // Timestamp-less incoming v1 item must NOT overwrite local refined grade or clear rating.
        var ungraded = PhotoGradeSettings()
        ungraded.exposure = 0.0
        let legacyPack = VeyoHandoffPack(
            exportedAt: t2.addingTimeInterval(100),
            projectID: project.id,
            projectName: project.name,
            workflowMode: project.workflowMode.rawValue,
            items: [
                VeyoHandoffItem(
                    assetType: "photo",
                    filename: "IMG_0001.DNG",
                    relativePath: nil,
                    fileSizeBytes: nil,
                    rating: 0,
                    isEdited: true,
                    editedAt: nil,
                    photoGrade: .from(ungraded),
                    videoGrade: nil
                )
            ]
        )
        localEntry = project.entries[0]
        let legacySummary = VeyoHandoffPack.apply(legacyPack, to: &project, newestWins: true)
        XCTAssertEqual(legacySummary.totalUpdated, 0)
        XCTAssertEqual(project.entries[0].rating, localEntry.rating)
        XCTAssertEqual(project.entries[0].photoGrade?.exposure, 1.25)
    }

    func testPresetSoftDeleteTombstonePropagatesAcrossThreeDevices() {
        let t0 = Date(timeIntervalSince1970: 1_700_000_000)
        let t1 = t0.addingTimeInterval(30)

        let alive = PhotoPreset(
            id: "user.film-1",
            name: "Night Film",
            subtitle: "自定义",
            recipe: PhotoPresetRecipe(exposure: 0.4),
            createdAt: t0,
            updatedAt: t0,
            isDeleted: false
        )
        let tombstone = PhotoPreset(
            id: "user.film-1",
            name: "Night Film",
            subtitle: "自定义",
            recipe: PhotoPresetRecipe(exposure: 0.4),
            createdAt: t0,
            updatedAt: t1,
            isDeleted: true
        )

        // Mac merges tombstone from iPhone
        let macMerge = PhotoPreset.mergeUserPresets(local: [alive], incomingSyncPresets: [tombstone.toLANSyncPreset()])
        XCTAssertEqual(macMerge.deletedCount, 1)
        XCTAssertTrue(macMerge.activePresets.isEmpty)
        XCTAssertEqual(macMerge.merged.first?.isDeleted, true)

        // Windows still holds older alive copy; syncing with Mac must delete it without resurrection
        let winMerge = PhotoPreset.mergeUserPresets(local: [alive], incomingSyncPresets: macMerge.merged.map { $0.toLANSyncPreset() })
        XCTAssertEqual(winMerge.deletedCount, 1)
        XCTAssertTrue(winMerge.activePresets.isEmpty)

        // Later stale alive copy from an offline peer must NOT resurrect the tombstone
        let antiResurrect = PhotoPreset.mergeUserPresets(local: winMerge.merged, incoming: [alive])
        XCTAssertEqual(antiResurrect.updatedCount, 0)
        XCTAssertTrue(antiResurrect.activePresets.isEmpty)
        XCTAssertEqual(antiResurrect.merged.first?.isDeleted, true)
    }

    func testVSPv3FrameRoundTripHelloAckPingPongErrorCodeAndMediaChunk() throws {
        let projectID = UUID()
        let albumSyncID = UUID()
        let reqID = UUID().uuidString
        let sessID = UUID().uuidString

        let helloAck = LANSyncFrameHeader(
            version: 3,
            kind: .helloAck,
            deviceID: "ios-1",
            deviceName: "iPhone 16 Pro Max",
            platform: .iOS,
            projects: [],
            requestID: reqID,
            sessionID: sessID,
            minVersion: 2,
            maxVersion: 3,
            heartbeatMs: 5000,
            capabilities: VeyoLANSyncConstants.v3Capabilities
        )
        let ackFrame = try LANSyncFramer.encodeFrame(header: helloAck)
        let (decodedAck, ackPayload) = try LANSyncFramer.decodeFrame(from: ackFrame)
        XCTAssertTrue(ackPayload.isEmpty)
        XCTAssertEqual(decodedAck.kind, .helloAck)
        XCTAssertEqual(decodedAck.version, 3)
        XCTAssertEqual(decodedAck.minVersion, 2)
        XCTAssertEqual(decodedAck.maxVersion, 3)
        XCTAssertEqual(decodedAck.heartbeatMs, 5000)
        XCTAssertEqual(decodedAck.requestID, reqID)
        XCTAssertEqual(decodedAck.sessionID, sessID)
        XCTAssertEqual(decodedAck.capabilities, VeyoLANSyncConstants.v3Capabilities)

        let ping = LANSyncFrameHeader(
            version: 3,
            kind: .ping,
            deviceID: "ios-1",
            deviceName: "iPhone",
            platform: .iOS,
            requestID: reqID,
            sessionID: sessID
        )
        let (decodedPing, _) = try LANSyncFramer.decodeFrame(from: try LANSyncFramer.encodeFrame(header: ping))
        XCTAssertEqual(decodedPing.kind, .ping)
        XCTAssertEqual(decodedPing.requestID, reqID)

        let pong = LANSyncFrameHeader(
            version: 3,
            kind: .pong,
            deviceID: "win-1",
            deviceName: "Studio PC",
            platform: .windows,
            requestID: reqID,
            sessionID: sessID
        )
        let (decodedPong, _) = try LANSyncFramer.decodeFrame(from: try LANSyncFramer.encodeFrame(header: pong))
        XCTAssertEqual(decodedPong.kind, .pong)
        XCTAssertEqual(decodedPong.sessionID, sessID)

        let chunkBytes = Data((0..<1024).map { UInt8($0 & 0xFF) })
        let chunkHeader = LANSyncFrameHeader(
            version: 3,
            kind: .mediaChunk,
            deviceID: "win-1",
            deviceName: "Studio PC",
            platform: .windows,
            projectID: projectID,
            albumSyncID: albumSyncID,
            filename: "IMG_0001.DNG",
            payloadByteCount: chunkBytes.count,
            requestID: reqID,
            sessionID: sessID,
            offset: 262_144,
            totalBytes: 263_168,
            chunkIndex: 1,
            isFinalChunk: true
        )
        let (decodedChunk, decodedPayload) = try LANSyncFramer.decodeFrame(
            from: try LANSyncFramer.encodeFrame(header: chunkHeader, payload: chunkBytes)
        )
        XCTAssertEqual(decodedChunk.kind, .mediaChunk)
        XCTAssertEqual(decodedChunk.albumSyncID, albumSyncID)
        XCTAssertEqual(decodedChunk.offset, 262_144)
        XCTAssertEqual(decodedChunk.totalBytes, 263_168)
        XCTAssertEqual(decodedChunk.chunkIndex, 1)
        XCTAssertEqual(decodedChunk.isFinalChunk, true)
        XCTAssertEqual(decodedPayload, chunkBytes)

        let errHeader = LANSyncFrameHeader(
            version: 3,
            kind: .error,
            deviceID: "ios-1",
            deviceName: "iPhone",
            platform: .iOS,
            message: "未找到对应媒体文件",
            requestID: reqID,
            errorCode: LANSyncErrorCode.mediaNotFound.rawValue
        )
        let (decodedErr, _) = try LANSyncFramer.decodeFrame(from: try LANSyncFramer.encodeFrame(header: errHeader))
        XCTAssertEqual(decodedErr.kind, .error)
        XCTAssertEqual(decodedErr.errorCode, "MEDIA_NOT_FOUND")
    }

    func testVSPv3HandshakeNegotiationAndAlbumSyncIDRouting() throws {
        let clientHello = LANSyncHandshakeNegotiator.makeClientHello(
            deviceID: "ios-1",
            deviceName: "iPhone",
            platform: .iOS,
            projects: [],
            requestID: "req-1",
            sessionID: "sess-1"
        )
        XCTAssertEqual(clientHello.version, 2)
        XCTAssertEqual(clientHello.minVersion, 2)
        XCTAssertEqual(clientHello.maxVersion, 3)

        let v3Reply = LANSyncHandshakeNegotiator.makeServerHelloReply(
            for: clientHello,
            deviceID: "win-1",
            deviceName: "Studio PC",
            platform: .windows,
            projects: []
        )
        XCTAssertEqual(v3Reply.negotiatedVersion, 3)
        XCTAssertEqual(v3Reply.reply.kind, .helloAck)
        XCTAssertEqual(v3Reply.reply.version, 3)

        let legacyHello = LANSyncFrameHeader(
            version: 2,
            kind: .hello,
            deviceID: "old-mac",
            deviceName: "Mac",
            platform: .macOS
        )
        let v2Reply = LANSyncHandshakeNegotiator.makeServerHelloReply(
            for: legacyHello,
            deviceID: "ios-1",
            deviceName: "iPhone",
            platform: .iOS,
            projects: []
        )
        XCTAssertEqual(v2Reply.negotiatedVersion, 2)
        XCTAssertEqual(v2Reply.reply.kind, .hello)

        let sharedSyncID = UUID()
        let localProject = VeyoProject(
            id: UUID(),
            albumSyncID: sharedSyncID,
            name: "Trip",
            workflowMode: .photo
        )
        let resolved = LANSyncAlbumRouter.resolve(
            in: [localProject],
            projectID: UUID(), // different projectID from Windows
            albumSyncID: sharedSyncID,
            idOf: { $0.id },
            albumSyncIDOf: { $0.albumSyncID },
            nameOf: { $0.name }
        )
        XCTAssertEqual(resolved?.id, localProject.id)

        let beacon = LANSyncUDPBeacon(
            deviceID: "ios-1",
            deviceName: "iPhone",
            platform: .iOS,
            port: 54322
        )
        let data = try LANSyncFramer.makeEncoder().encode(beacon)
        let decodedBeacon = try LANSyncFramer.makeDecoder().decode(LANSyncUDPBeacon.self, from: data)
        XCTAssertEqual(decodedBeacon, beacon)
        XCTAssertTrue(decodedBeacon.isValid)
    }

    func testVSPv3ChunkedDownloaderResumeAndZeroByteFile() async throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("vsp3-ios-chunk-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let targetURL = tempDir.appendingPathComponent("RAW_001.DNG")
        let partURL = LANSyncChunkedDownloader.partFileURL(for: targetURL)
        let firstPart = Data(repeating: 0x11, count: 2048)
        let secondPart = Data(repeating: 0x22, count: 1024)
        try firstPart.write(to: partURL)

        let resumeOffset = LANSyncChunkedDownloader.existingPartSize(for: targetURL)
        XCTAssertEqual(resumeOffset, 2048)

        let stream = AsyncThrowingStream<(LANSyncFrameHeader, Data), Error> { continuation in
            let header = LANSyncFrameHeader(
                version: 3,
                kind: .mediaChunk,
                deviceID: "win-1",
                deviceName: "Studio PC",
                platform: .windows,
                filename: "RAW_001.DNG",
                payloadByteCount: secondPart.count,
                requestID: "req-1",
                offset: resumeOffset,
                totalBytes: UInt64(firstPart.count + secondPart.count),
                chunkIndex: 0,
                isFinalChunk: true
            )
            continuation.yield((header, secondPart))
            continuation.finish()
        }
        try await LANSyncChunkedDownloader.receiveToDisk(
            from: stream,
            targetURL: targetURL,
            initialOffset: resumeOffset
        )
        XCTAssertEqual(try Data(contentsOf: targetURL), firstPart + secondPart)
        XCTAssertFalse(FileManager.default.fileExists(atPath: partURL.path))
    }

    // MARK: - P1 AI Privacy Policy, Compute Guard & Personal Style Sample Store

    func testLocalPrivacyPolicyDefaultsDenyAndPersistsExcludedFromBackup() throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("veyo_policy_test_\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let store = LocalPrivacyPolicyStore(directoryURL: dir)
        let initial = store.load()
        for scope in PrivacyConsentScope.allCases {
            XCTAssertFalse(initial.isGranted(scope), "All scopes must default to false")
            XCTAssertFalse(initial.canPerform(scope))
        }
        XCTAssertFalse(initial.canUpload(scope: .cloudWeightSync))

        var updated = initial
        updated.setConsent(true, for: .localStyleTraining)
        updated.setConsent(true, for: .cloudWeightSync)
        updated.cloudEndpoints = LocalCloudEndpointConfig(
            cloudDriveRootURL: "veyo-drive/root",
            modelCatalogURL: "veyo-drive/models",
            cameraAdapterCatalogURL: "veyo-drive/adapters",
            weightSyncEndpointURL: "veyo-drive/weights",
            notes: "local-only"
        )
        _ = try store.save(updated)

        let reloaded = store.load()
        XCTAssertTrue(reloaded.isGranted(.localStyleTraining))
        XCTAssertTrue(reloaded.isGranted(.cloudWeightSync))
        XCTAssertFalse(reloaded.isGranted(.anonymousBaseModelContribution))
        XCTAssertEqual(reloaded.cloudEndpoints.cloudDriveRootURL, "veyo-drive/root")
        XCTAssertEqual(reloaded.cloudEndpoints.modelCatalogURL, "veyo-drive/models")
        XCTAssertTrue(reloaded.cloudEndpoints.hasAnyConfiguredLink)

        let resourceValues = try store.fileURL.resourceValues(forKeys: [.isExcludedFromBackupKey])
        XCTAssertEqual(resourceValues.isExcludedFromBackup, true)

        let airdropURL = try store.prepareTemporaryAirDropExportURL()
        defer { try? FileManager.default.removeItem(at: airdropURL) }
        XCTAssertTrue(FileManager.default.fileExists(atPath: airdropURL.path))
    }

    func testComputeBudgetEvaluatorProtectsBatteryThermalAndLag() {
        let settings = AIComputeProtectionSettings()

        let lowPower = ComputeBudgetEvaluator.evaluate(
            telemetry: ComputeTelemetryInput(isLowPowerModeEnabled: true, physicalMemoryGB: 8.0),
            settings: settings
        )
        XCTAssertEqual(lowPower.status, .pausedLowPowerMode)
        XCTAssertFalse(lowPower.isAllowedForBackgroundTraining)
        XCTAssertFalse(lowPower.isAllowedForRealtimeAnalysis)

        let thermal = ComputeBudgetEvaluator.evaluate(
            telemetry: ComputeTelemetryInput(thermalLevel: .serious, physicalMemoryGB: 8.0),
            settings: settings
        )
        XCTAssertEqual(thermal.status, .pausedThermal(.serious))
        XCTAssertFalse(thermal.isAllowedForBackgroundTraining)

        let mildLag = ComputeBudgetEvaluator.evaluate(
            telemetry: ComputeTelemetryInput(measuredFPS: 30.0, sustainedLagSeconds: 3.0, physicalMemoryGB: 8.0),
            settings: settings
        )
        XCTAssertEqual(mildLag.status, .lagWarningSuggested(fps: 30.0))
        XCTAssertTrue(mildLag.status.shouldPromptUserToDisableAI)
        XCTAssertFalse(mildLag.status.shouldAutoDisableAI)

        let severeLag = ComputeBudgetEvaluator.evaluate(
            telemetry: ComputeTelemetryInput(measuredFPS: 18.0, sustainedLagSeconds: 4.0, physicalMemoryGB: 8.0),
            settings: settings
        )
        XCTAssertEqual(severeLag.status, .autoDisabledSevereLag(fps: 18.0))
        XCTAssertTrue(severeLag.status.shouldAutoDisableAI)

        let lowRAMUnplugged = ComputeBudgetEvaluator.evaluate(
            telemetry: ComputeTelemetryInput(isChargingOrPluggedIn: false, physicalMemoryGB: 4.0),
            settings: settings
        )
        XCTAssertEqual(lowRAMUnplugged.status, .deferredUntilIdle)
        XCTAssertFalse(lowRAMUnplugged.isAllowedForBackgroundTraining)

        let healthy = ComputeBudgetEvaluator.evaluate(
            telemetry: ComputeTelemetryInput(isChargingOrPluggedIn: true, physicalMemoryGB: 8.0),
            settings: settings
        )
        XCTAssertEqual(healthy.status, .ready)
        XCTAssertTrue(healthy.isAllowedForBackgroundTraining)
        XCTAssertTrue(healthy.isAllowedForRealtimeAnalysis)
    }

    func testPersonalStyleSampleStoreRequiresConsentAndAggregatesStats() throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("veyo_samples_test_\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let store = PersonalStyleSampleStore(directoryURL: dir)
        var policy = LocalPrivacyPolicy()

        let tone = PhotoToneStyleSummary(
            lumaHistogram16: Array(repeating: 1.0 / 16.0, count: 16),
            p05: 0.05, p25: 0.25, p50: 0.5, p75: 0.75, p95: 0.95,
            darkRatio: 0.2, brightRatio: 0.2, clipHigh: 0.0, clipLow: 0.0,
            meanSaturation: 0.3, warmthIndex: 0.1,
            hueBandWeights8: Array(repeating: 0.125, count: 8),
            tonalKeyTag: "balanced",
            isRAWSource: true,
            estimatedRAWHeadroomEV: 2.5
        )
        let context = PhotoContentContext(
            sceneTags: ["portrait", "sweetPortrait"],
            faceCount: 1,
            captureHour: 17,
            captureTimeBucket: "goldenHour",
            moodHint: "airy",
            retainsShadows: false
        )
        var grade = PhotoGradeSettings()
        grade.exposure = 0.25
        grade.shadows = 18
        let vector = PersonalStyleGradeVector(from: grade)
        let beauty = PhotoBeautyBodyDelta(
            meanSlimFace: 0.28,
            meanJawline: 0.20,
            meanEyeEnlarge: 0.15,
            meanSlimNose: 0.10,
            meanSmallFace: 0.05,
            meanSlimWaist: 0.18,
            meanSlimLegs: 0.12,
            meanElongateLegs: 0.10,
            meanSmallHead: 0.0,
            manualLiquifyStrokeCount: 0,
            skinSmoothingProxy: 0.35
        )

        let sampleAccepted = PersonalStyleSample(
            assetKey: "clip-1",
            beforeTone: tone,
            afterTone: tone,
            contentContext: context,
            finalGrade: vector,
            aiInitialGrade: vector,
            beautyBodyPreference: beauty,
            feedbackKind: .aiAcceptedWithoutChanges
        )

        XCTAssertThrowsError(try store.append(sampleAccepted, policy: policy)) { error in
            XCTAssertEqual(error as? PersonalStyleStoreError, .consentNotGranted)
        }

        policy.setConsent(true, for: .localStyleTraining)
        try store.append(sampleAccepted, policy: policy)

        let sampleTweak = PersonalStyleSample(
            assetKey: "clip-2",
            beforeTone: tone,
            afterTone: tone,
            contentContext: context,
            finalGrade: vector,
            aiInitialGrade: vector,
            beautyBodyPreference: PhotoBeautyBodyDelta(),
            feedbackKind: .aiSecondaryTweak
        )
        try store.append(sampleTweak, policy: policy)

        let stats = store.computeStats()
        XCTAssertEqual(stats.totalSamples, 2)
        XCTAssertEqual(stats.aiAcceptedCount, 1)
        XCTAssertEqual(stats.aiSecondaryTweakCount, 1)
        XCTAssertEqual(stats.beautyBodySampleCount, 1)
        XCTAssertEqual(stats.rawSampleCount, 2)

        try store.clearAll()
        XCTAssertEqual(store.computeStats().totalSamples, 0)
    }

    // MARK: - P2 Personal Style Model Training, Multi-Style Branching & Weight Pack Sync

    func testPersonalStyleTrainerBranchingRefinementAndWeightPackRoundtrip() throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("veyo_p2_model_test_\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        func makeSample(
            key: String,
            exposure: Double,
            shadows: Double,
            blacks: Double,
            temperature: Double,
            sceneTags: [String],
            mood: String,
            tonalKey: String,
            isRAW: Bool = true,
            feedback: PersonalStyleFeedbackKind = .manualEdit,
            slimFace: Double = 0
        ) -> PersonalStyleSample {
            let tone = PhotoToneStyleSummary(
                lumaHistogram16: Array(repeating: 1.0 / 16.0, count: 16),
                darkRatio: tonalKey == "lowKey" ? 0.55 : 0.15,
                brightRatio: tonalKey == "highKey" ? 0.55 : 0.15,
                clipHigh: isRAW ? 0.05 : 0.01,
                tonalKeyTag: tonalKey,
                isRAWSource: isRAW,
                estimatedRAWHeadroomEV: isRAW ? 2.5 : 0.5
            )
            let context = PhotoContentContext(
                sceneTags: sceneTags,
                faceCount: sceneTags.contains("portrait") ? 1 : 0,
                captureHour: 17,
                captureTimeBucket: "goldenHour",
                moodHint: mood,
                retainsShadows: blacks <= -15
            )
            var grade = PhotoGradeSettings()
            grade.exposure = exposure
            grade.shadows = shadows
            grade.blacks = blacks
            grade.temperature = temperature
            let beauty = PhotoBeautyBodyDelta(meanSlimFace: slimFace, meanSlimWaist: slimFace * 0.5)
            return PersonalStyleSample(
                assetKey: key,
                beforeTone: tone,
                afterTone: tone,
                contentContext: context,
                finalGrade: PersonalStyleGradeVector(from: grade),
                beautyBodyPreference: beauty,
                feedbackKind: feedback
            )
        }

        // 1. Train initial moody dark street model
        let moodySamples = [
            makeSample(key: "m1", exposure: -0.5, shadows: -10, blacks: -35, temperature: -12, sceneTags: ["general"], mood: "moody", tonalKey: "lowKey"),
            makeSample(key: "m2", exposure: -0.6, shadows: -12, blacks: -30, temperature: -15, sceneTags: ["general"], mood: "moody", tonalKey: "lowKey"),
            makeSample(key: "m3", exposure: -0.45, shadows: -8, blacks: -28, temperature: -10, sceneTags: ["general"], mood: "moody", tonalKey: "lowKey")
        ]
        let firstPlan = PersonalStyleTrainer.analyzeTrainingPlan(samples: moodySamples, existingModels: [])
        if case .createFirstModel = firstPlan.action {
            // expected
        } else {
            XCTFail("Expected createFirstModel plan, got \(firstPlan.action)")
        }

        let moodyModel = PersonalStyleTrainer.trainNewModel(from: moodySamples, name: "暗调街拍")
        XCTAssertEqual(moodyModel.sampleCount, 3)
        XCTAssertLessThan(moodyModel.baseGrade.exposure, -0.3)

        // 2. Diverged airy sweet-portrait batch should trigger multi-style branch prompt
        let airyPortraitSamples = [
            makeSample(key: "p1", exposure: 0.45, shadows: 35, blacks: 10, temperature: 16, sceneTags: ["portrait", "sweetPortrait"], mood: "airy", tonalKey: "highKey", slimFace: 0.32),
            makeSample(key: "p2", exposure: 0.50, shadows: 40, blacks: 12, temperature: 18, sceneTags: ["portrait", "sweetPortrait"], mood: "airy", tonalKey: "highKey", slimFace: 0.36),
            makeSample(key: "p3", exposure: 0.42, shadows: 32, blacks: 8, temperature: 15, sceneTags: ["portrait", "sweetPortrait"], mood: "airy", tonalKey: "highKey", feedback: .aiSecondaryTweak, slimFace: 0.34)
        ]
        let branchPlan = PersonalStyleTrainer.analyzeTrainingPlan(samples: airyPortraitSamples, existingModels: [moodyModel])
        if case .promptBranchOrMerge(let closestID, _, _, _, _) = branchPlan.action {
            XCTAssertEqual(closestID, moodyModel.id)
        } else {
            XCTFail("Expected promptBranchOrMerge for diverged airy portrait batch, got \(branchPlan.action)")
        }

        let portraitModel = PersonalStyleTrainer.trainNewModel(from: airyPortraitSamples, name: "清新糖水人像")
        XCTAssertTrue(portraitModel.hasBeautyBodyProfile)
        XCTAssertGreaterThan(portraitModel.beautyBodyProfile.meanSlimFace, 0.25)

        // 3. Matching & context-aware inference + RAW highlight recovery
        let rawPortraitTone = PhotoToneStyleSummary(
            lumaHistogram16: Array(repeating: 1.0 / 16.0, count: 16),
            clipHigh: 0.08,
            tonalKeyTag: "highKey",
            isRAWSource: true,
            estimatedRAWHeadroomEV: 2.5
        )
        let portraitCtx = PhotoContentContext(sceneTags: ["portrait", "sweetPortrait"], faceCount: 1, captureHour: 17, captureTimeBucket: "goldenHour")
        let matched = PersonalStyleTrainer.matchBestModel(for: rawPortraitTone, context: portraitCtx, among: [moodyModel, portraitModel])
        XCTAssertEqual(matched?.model.id, portraitModel.id)

        let prediction = PersonalStyleTrainer.predictGrade(using: portraitModel, for: rawPortraitTone, context: portraitCtx, intensity: 1.0)
        XCTAssertLessThan(prediction.predictedGrade.highlights, -10.0)
        XCTAssertNotNil(prediction.predictedBeautyBody)

        // 4. Incremental secondary-tweak merge + store & Base Model weight pack roundtrip
        let refined = PersonalStyleTrainer.mergeAndRefine(existing: portraitModel, with: airyPortraitSamples)
        XCTAssertEqual(refined.version, 2)
        XCTAssertEqual(refined.sampleCount, 6)

        let modelStore = PersonalStyleModelStore(directoryURL: dir)
        _ = try modelStore.upsert(refined)
        XCTAssertEqual(modelStore.loadAll().count, 1)

        let basePackURL = try modelStore.exportWeightPackURL(for: refined, asBaseModel: true)
        defer { try? FileManager.default.removeItem(at: basePackURL) }
        let importedBase = try modelStore.importWeightPack(from: basePackURL)
        XCTAssertEqual(importedBase.origin, .baseModelBootstrap)
        XCTAssertEqual(modelStore.loadAll().count, 2)
    }

    // MARK: - P3 Screening Video Highlight ±15s Lossless Slimming Planner

    func testVideoHighlightPlannerClampsHandlesMergesOverlapsAndComputesSavings() {
        // 1. Single highlight near start clamps lower bound to 0 and keeps +15s tail handle
        let single = [VideoHighlightSegment(startSeconds: 5.0, endSeconds: 12.0, label: "Opening")]
        let singlePlan = VideoHighlightPlanner.planSlimmedSegments(
            highlights: single,
            assetDuration: 120.0,
            handleSeconds: 15.0
        )
        XCTAssertEqual(singlePlan.count, 1)
        XCTAssertEqual(singlePlan[0].paddedStart, 0.0, accuracy: 0.001)
        XCTAssertEqual(singlePlan[0].paddedEnd, 27.0, accuracy: 0.001)
        XCTAssertEqual(singlePlan[0].mappings.count, 1)
        XCTAssertEqual(singlePlan[0].mappings[0].localTrimRange.startSeconds, 5.0, accuracy: 0.001)
        XCTAssertEqual(singlePlan[0].mappings[0].localTrimRange.endSeconds ?? -1, 12.0, accuracy: 0.001)

        // 2. Two nearby highlights (gap = 20s <= 30s) merge into 1 physical file with 2 exact local trim ranges
        let nearby = [
            VideoHighlightSegment(startSeconds: 40.0, endSeconds: 50.0, label: "A"),
            VideoHighlightSegment(startSeconds: 70.0, endSeconds: 80.0, label: "B")
        ]
        let mergedPlan = VideoHighlightPlanner.planSlimmedSegments(
            highlights: nearby,
            assetDuration: 300.0,
            handleSeconds: 15.0
        )
        XCTAssertEqual(mergedPlan.count, 1)
        XCTAssertEqual(mergedPlan[0].paddedStart, 25.0, accuracy: 0.001)
        XCTAssertEqual(mergedPlan[0].paddedEnd, 95.0, accuracy: 0.001)
        XCTAssertEqual(mergedPlan[0].mappings.count, 2)
        // Highlight A: 40..50 inside file starting at 25 -> local 15..25
        XCTAssertEqual(mergedPlan[0].mappings[0].localTrimRange.startSeconds, 15.0, accuracy: 0.001)
        XCTAssertEqual(mergedPlan[0].mappings[0].localTrimRange.endSeconds ?? -1, 25.0, accuracy: 0.001)
        // Highlight B: 70..80 inside file starting at 25 -> local 45..55
        XCTAssertEqual(mergedPlan[0].mappings[1].localTrimRange.startSeconds, 45.0, accuracy: 0.001)
        XCTAssertEqual(mergedPlan[0].mappings[1].localTrimRange.endSeconds ?? -1, 55.0, accuracy: 0.001)

        // 3. Two distant highlights (> 30s apart) split into 2 files + accurate space savings ratio
        let distant = [
            VideoHighlightSegment(startSeconds: 30.0, endSeconds: 40.0, label: "Clip1"),
            VideoHighlightSegment(startSeconds: 200.0, endSeconds: 210.0, label: "Clip2")
        ]
        let splitPlan = VideoHighlightPlanner.planSlimmedSegments(
            highlights: distant,
            assetDuration: 400.0,
            handleSeconds: 15.0
        )
        XCTAssertEqual(splitPlan.count, 2)
        // Each file is 40s (15 + 10 + 15) -> total 80s / 400s -> 80% saved
        XCTAssertEqual(splitPlan[0].paddedDurationSeconds, 40.0, accuracy: 0.001)
        XCTAssertEqual(splitPlan[1].paddedDurationSeconds, 40.0, accuracy: 0.001)
        let savings = VideoHighlightPlanner.estimatedSpaceSavingsRatio(
            mergedRanges: splitPlan,
            assetDuration: 400.0
        )
        XCTAssertEqual(savings, 0.80, accuracy: 0.001)
    }

    func testDJIRSDKFrameRoundTripAndStreamReassembly() {
        let cmd = DJIRSDKCodec.buildRecordControl(deviceID: 0x0000FF44, start: true, seq: 42)
        let decoded = DJIRSDKCodec.decodeSingleFrame(cmd)
        XCTAssertNotNil(decoded)
        XCTAssertEqual(decoded?.cmdSet, 0x1D)
        XCTAssertEqual(decoded?.cmdID, 0x03)
        XCTAssertEqual(decoded?.sequence, 42)
        XCTAssertEqual(decoded?.payload.count, 9)

        // Interleave a DUML 0x55 packet before fragmented R-SDK packets
        let dumlNoise = DJIDUMLCodec.buildMediaListRequest(startIndex: 1, count: 20, seq: 7)
        let highlightCmd = DJIRSDKCodec.buildKeyReport(keyCode: .highlight, seq: 43)
        var stream = Data()
        stream.append(dumlNoise)
        stream.append(cmd)
        stream.append(highlightCmd)

        var parser = DJIRSDKStreamParser()
        var recovered: [DJIRSDKFrame] = []
        for chunk in DJIRSDKCodec.chunkForBLE(stream, maxChunkBytes: 20) {
            recovered.append(contentsOf: parser.append(chunk))
        }
        XCTAssertEqual(recovered.count, 2)
        XCTAssertEqual(recovered[0].cmdSet, 0x1D)
        XCTAssertEqual(recovered[0].cmdID, 0x03)
        XCTAssertEqual(recovered[1].cmdSet, 0x00)
        XCTAssertEqual(recovered[1].cmdID, 0x11)
    }

    func testDJIRSDKTelemetryAndGPSPush() {
        var payload = Data(repeating: 0, count: 38)
        payload[0] = DJICameraMode.video.rawValue
        payload[1] = DJICameraStatus.recordingOrShooting.rawValue
        payload[5] = 0x78 // 120s
        payload[6] = 0x00
        payload[15] = 0x00 // 4096 MB = 4.0 GB
        payload[16] = 0x10
        payload[37] = 87 // 87% battery

        let telemetry = DJIRSDKCodec.parseStatusPush(payload: payload)
        XCTAssertEqual(telemetry?.mode, .video)
        XCTAssertEqual(telemetry?.status, .recordingOrShooting)
        XCTAssertEqual(telemetry?.recordTimeSeconds, 120)
        XCTAssertEqual(telemetry?.freeStorageMB, 4096)
        XCTAssertEqual(telemetry?.batteryPercent, 87)

        let gpsFrame = DJIRSDKCodec.buildGPSDataPush(
            timestamp: Date(timeIntervalSince1970: 1_767_000_000),
            latitudeDegrees: -37.8136,
            longitudeDegrees: 144.9631,
            altitudeMeters: 31.5,
            speedNorthMS: 4.2,
            speedEastMS: -1.1,
            seq: 99
        )
        let parsedGPS = DJIRSDKCodec.decodeSingleFrame(gpsFrame)
        XCTAssertEqual(parsedGPS?.cmdSet, 0x00)
        XCTAssertEqual(parsedGPS?.cmdID, 0x17)
        XCTAssertEqual(parsedGPS?.payload.count, 29)
    }

    func testDJIDUMLCodecAndHighlightBridgeToLosslessSlimmer() {
        let req = DJIDUMLCodec.buildMediaListRequest(startIndex: 1, count: 30, seq: 11)
        let decoded = DJIDUMLCodec.decode(req)
        XCTAssertEqual(decoded?.cmdSet, 0x00)
        XCTAssertEqual(decoded?.cmdID, 0x26)
        XCTAssertEqual(decoded?.sequence, 11)

        let segments = DJIHighlightBridge.makeHighlightSegments(
            fromTimestamps: [20.0, 180.0],
            clipDuration: 300.0
        )
        XCTAssertEqual(segments.count, 2)
        XCTAssertEqual(segments[0].startSeconds, 15.0, accuracy: 0.001)
        XCTAssertEqual(segments[0].endSeconds, 25.0, accuracy: 0.001)

        let slimPlan = VideoHighlightPlanner.planSlimmedSegments(
            highlights: segments,
            assetDuration: 300.0,
            handleSeconds: 15.0
        )
        XCTAssertEqual(slimPlan.count, 2)
        XCTAssertEqual(LogProfileHint.djiDLogMProbable.suggestedInputProfile, .djiDLogMToRec709)
        XCTAssertEqual(LogProfileHint.djiHLGProbable.suggestedInputProfile, .djiHLGToRec709)
    }
}
