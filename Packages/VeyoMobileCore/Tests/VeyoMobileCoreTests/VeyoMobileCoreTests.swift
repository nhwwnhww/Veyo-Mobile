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
}
