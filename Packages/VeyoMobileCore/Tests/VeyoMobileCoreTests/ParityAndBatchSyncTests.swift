import Foundation
import XCTest
@testable import VeyoMobileCore

final class ParityAndBatchSyncTests: XCTestCase {

    // MARK: - P7: VeyoHandoffPack v3 aiStyleModelID Round-Trip & v2 Backward Compatibility

    func testHandoffPhotoGradeV3RoundTripPreservesAIStyleModelID() throws {
        let modelUUID = UUID().uuidString
        var grade = PhotoGradeSettings.default
        grade.exposure = 0.45
        grade.contrast = 12
        grade.activePresetID = "personal-ai:\(modelUUID)"

        let handoffGrade = HandoffPhotoGrade.from(grade)
        XCTAssertEqual(handoffGrade.aiStyleModelID, modelUUID)

        let pack = VeyoHandoffPack(
            projectID: UUID(),
            projectName: "P7 Test",
            sourceDeviceName: "iPhone 16 Pro Max",
            items: [
                HandoffMediaItem(
                    id: UUID(),
                    assetType: .photo,
                    filename: "IMG_0001.DNG",
                    photoGrade: handoffGrade
                )
            ]
        )
        XCTAssertEqual(pack.schemaVersion, 3)

        let data = try VeyoHandoffPack.encode(pack)
        let decoded = try VeyoHandoffPack.decode(data)
        XCTAssertEqual(decoded.schemaVersion, 3)
        let decodedGrade = try XCTUnwrap(decoded.items.first?.photoGrade)
        XCTAssertEqual(decodedGrade.aiStyleModelID, modelUUID)

        let restored = decodedGrade.toPhotoGradeSettings()
        XCTAssertEqual(restored.activePresetID, "personal-ai:\(modelUUID)")
        XCTAssertEqual(restored.exposure, 0.45, accuracy: 1e-6)
    }

    func testHandoffV2JSONDecodesCleanlyWithNilAIStyleModelID() throws {
        let v2JSON = """
        {
          "schemaVersion": 2,
          "projectID": "11111111-1111-1111-1111-111111111111",
          "projectName": "Legacy V2 Album",
          "sourceDeviceName": "Old iPhone",
          "exportedAt": "2026-01-01T00:00:00Z",
          "items": [
            {
              "id": "22222222-2222-2222-2222-222222222222",
              "assetType": "photo",
              "filename": "A001.ARW",
              "rating": 4,
              "photoGrade": {
                "exposure": 0.25,
                "contrast": 8
              }
            }
          ]
        }
        """
        let pack = try VeyoHandoffPack.decode(Data(v2JSON.utf8))
        XCTAssertEqual(pack.schemaVersion, 2)
        XCTAssertNil(pack.items.first?.photoGrade?.aiStyleModelID)
        XCTAssertEqual(pack.items.first?.photoGrade?.exposure ?? 0, 0.25, accuracy: 1e-6)
    }

    // MARK: - P7: PersonalStyleWeightPack v2 & v1 Backward Compatibility

    func testPersonalStyleWeightPackV2RoundTripAndV1BackwardCompatibility() throws {
        let model = PersonalStyleModel(
            name: "甜美日系人像",
            version: 3,
            sampleCount: 18,
            baseGrade: PersonalStyleGradeVector(exposure: 0.22, contrast: -6, highlights: -18, shadows: 20)
        )
        let pack = PersonalStyleWeightPack(model: model, sourcePlatform: "iOS")
        XCTAssertEqual(pack.schemaVersion, PersonalStyleWeightPack.currentSchemaVersion)
        XCTAssertEqual(pack.sourcePlatform, "iOS")
        XCTAssertEqual(pack.featureSchemaVersion, PersonalStyleWeightPack.currentFeatureSchemaVersion)

        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        let data = try encoder.encode(pack)

        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let decoded = try decoder.decode(PersonalStyleWeightPack.self, from: data)
        XCTAssertEqual(decoded.schemaVersion, 2)
        XCTAssertEqual(decoded.sourcePlatform, "iOS")
        XCTAssertEqual(decoded.model.id, model.id)

        // Simulate v1 weight pack without sourcePlatform / featureSchemaVersion
        let v1JSON = """
        {
          "schemaVersion": 1,
          "exportedAt": "2026-01-01T00:00:00Z",
          "anonymizedForBaseModel": false,
          "model": \(String(data: try encoder.encode(model), encoding: .utf8)!)
        }
        """
        let decodedV1 = try decoder.decode(PersonalStyleWeightPack.self, from: Data(v1JSON.utf8))
        XCTAssertEqual(decodedV1.schemaVersion, 1)
        XCTAssertNil(decodedV1.sourcePlatform)
        XCTAssertNil(decodedV1.featureSchemaVersion)
        XCTAssertEqual(decodedV1.model.name, "甜美日系人像")
    }

    // MARK: - P7 & P9: Deterministic PersonalStyleModel Merge

    func testMergePersonalModelsUnionNewerWinsAndVersionTiebreak() {
        let sharedID = UUID()
        let tieID = UUID()
        let localOnlyID = UUID()
        let remoteOnlyID = UUID()

        let t1 = Date(timeIntervalSince1970: 1_700_000_000)
        let t2 = Date(timeIntervalSince1970: 1_700_001_000)

        let localShared = PersonalStyleModel(id: sharedID, name: "本地旧版", createdAt: t1, updatedAt: t1, version: 1, sampleCount: 5)
        let remoteShared = PersonalStyleModel(id: sharedID, name: "Mac 新版", createdAt: t1, updatedAt: t2, version: 2, sampleCount: 12)

        let localTie = PersonalStyleModel(id: tieID, name: "同时间低版本", createdAt: t1, updatedAt: t2, version: 2, sampleCount: 8)
        let remoteTie = PersonalStyleModel(id: tieID, name: "同时间高版本", createdAt: t1, updatedAt: t2, version: 3, sampleCount: 10)

        let localOnly = PersonalStyleModel(id: localOnlyID, name: "仅本地", createdAt: t1, updatedAt: t1, version: 1, sampleCount: 4)
        let remoteOnly = PersonalStyleModel(id: remoteOnlyID, name: "仅对端", createdAt: t1, updatedAt: t2, version: 1, sampleCount: 6)

        let result = PersonalStyleModel.mergePersonalModels(
            local: [localShared, localTie, localOnly],
            incoming: [remoteShared, remoteTie, remoteOnly]
        )

        XCTAssertEqual(result.mergedModels.count, 4)
        XCTAssertEqual(result.addedCount, 1)
        XCTAssertEqual(result.updatedCount, 2)

        let mergedByID = Dictionary(uniqueKeysWithValues: result.mergedModels.map { ($0.id, $0) })
        XCTAssertEqual(mergedByID[sharedID]?.name, "Mac 新版")
        XCTAssertEqual(mergedByID[tieID]?.name, "同时间高版本")
        XCTAssertEqual(mergedByID[localOnlyID]?.name, "仅本地")
        XCTAssertEqual(mergedByID[remoteOnlyID]?.name, "仅对端")
    }

    // MARK: - P9: LAN Sync v3+ .syncPersonalModels Wire Round-Trip

    func testLANSyncPersonalModelsHeaderRoundTrip() throws {
        XCTAssertTrue(VeyoLANSyncConstants.v3Capabilities.contains("personalModels"))

        let model = PersonalStyleModel(
            name: "暗调胶片",
            version: 2,
            sampleCount: 14,
            baseGrade: PersonalStyleGradeVector(exposure: -0.18, contrast: 14, blacks: -12)
        )
        let header = LANSyncFrameHeader(
            version: VeyoLANSyncConstants.maxProtocolVersion,
            kind: .syncPersonalModels,
            deviceID: "iphone-test-1",
            deviceName: "Wei's 16 Pro Max",
            platform: .iOS,
            personalModels: [model],
            requestID: "req-123"
        )

        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        let data = try encoder.encode(header)

        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let decoded = try decoder.decode(LANSyncFrameHeader.self, from: data)

        XCTAssertEqual(decoded.kind, .syncPersonalModels)
        XCTAssertEqual(decoded.personalModels?.count, 1)
        XCTAssertEqual(decoded.personalModels?.first?.id, model.id)
        XCTAssertEqual(decoded.personalModels?.first?.name, "暗调胶片")
    }
}
