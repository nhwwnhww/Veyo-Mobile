import Foundation
import XCTest
@testable import VeyoMobileCore

final class CloudModelHubTests: XCTestCase {
    func testStarterCatalogsCoverRequiredTiersAndVendors() {
        let models = CloudModelHubDefaults.starterModels
        let tiers = Set(models.map(\.tier))
        XCTAssertEqual(tiers, Set(AIModelSizeTier.allCases))

        let categories = Set(models.map(\.category))
        XCTAssertEqual(categories, Set(AIModelCategory.allCases))
        XCTAssertTrue(models.contains(where: { $0.category == .masterPresetPack && $0.isPaidTierReserved }))

        let adapters = CloudModelHubDefaults.starterCameraAdapters
        let builtInVendors = Set(adapters.filter(\.isBuiltInReady).map(\.vendor))
        XCTAssertTrue(builtInVendors.contains(.canon))
        XCTAssertTrue(builtInVendors.contains(.appleIOS))
        XCTAssertTrue(builtInVendors.contains(.androidMobile))

        let onDemandVendors = Set(adapters.filter { !$0.isBuiltInReady }.map(\.vendor))
        XCTAssertEqual(onDemandVendors, Set([.fujifilm, .nikon, .sony, .phaseOne, .hasselblad]))
    }

    func testDeviceCompatibilityEvaluatorAdaptsToRAMStorageAndThermal() throws {
        let largeModel = try XCTUnwrap(CloudModelHubDefaults.starterModels.first(where: { $0.tier == .large }))
        let smallModel = try XCTUnwrap(CloudModelHubDefaults.starterModels.first(where: { $0.tier == .small && !$0.isPaidTierReserved }))

        let flagship = CloudModelDeviceEvaluator.evaluate(
            model: largeModel,
            physicalMemoryGB: 8.0,
            availableStorageGB: 40.0
        )
        XCTAssertEqual(flagship.rating, .recommended)
        XCTAssertTrue(flagship.fitsInFreeStorage)

        let lowRAM = CloudModelDeviceEvaluator.evaluate(
            model: largeModel,
            physicalMemoryGB: 4.0,
            availableStorageGB: 40.0
        )
        XCTAssertEqual(lowRAM.rating, .notRecommended)

        let lowStorage = CloudModelDeviceEvaluator.evaluate(
            model: largeModel,
            physicalMemoryGB: 8.0,
            availableStorageGB: 0.1
        )
        XCTAssertEqual(lowStorage.rating, .notRecommended)
        XCTAssertFalse(lowStorage.fitsInFreeStorage)

        let thermalHeavy = CloudModelDeviceEvaluator.evaluate(
            model: largeModel,
            physicalMemoryGB: 8.0,
            availableStorageGB: 40.0,
            thermalLevel: .serious,
            isLowPowerMode: true
        )
        XCTAssertEqual(thermalHeavy.rating, .heavy)

        let smallOn4GB = CloudModelDeviceEvaluator.evaluate(
            model: smallModel,
            physicalMemoryGB: 4.0,
            availableStorageGB: 20.0
        )
        XCTAssertEqual(smallOn4GB.rating, .recommended)
    }

    func testOnDeviceBenchmarkProducesValidMetrics() throws {
        let mediumModel = try XCTUnwrap(CloudModelHubDefaults.starterModels.first(where: { $0.tier == .medium }))
        let result = CloudModelDeviceEvaluator.runOnDeviceBenchmark(for: mediumModel, physicalMemoryGB: 8.0)
        XCTAssertEqual(result.modelID, mediumModel.id)
        XCTAssertGreaterThan(result.averageLatencyMs, 0)
        XCTAssertGreaterThan(result.effectiveFPS, 0)
        XCTAssertGreaterThan(result.peakMemoryDeltaMB, 0)
        XCTAssertFalse(result.summary.isEmpty)
    }

    func testModelHubStoreInstallBenchmarkAndUninstallLifecycle() throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("VeyoModelHubTests_\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let store = CloudModelHubStore(directoryURL: tempDir)
        XCTAssertTrue(store.loadInstalled().isEmpty)

        let model = try XCTUnwrap(CloudModelHubDefaults.starterModels.first(where: { $0.category == .videoPrecisionTracking }))
        let afterInstall = try store.install(descriptor: model, payloadData: nil, sourceLabel: "单元测试")
        XCTAssertEqual(afterInstall.count, 1)
        XCTAssertEqual(afterInstall.first?.id, model.id)

        let bench = CloudModelDeviceEvaluator.runOnDeviceBenchmark(for: model, physicalMemoryGB: 8.0)
        let afterBench = try store.updateBenchmark(bench)
        XCTAssertEqual(afterBench.first?.lastBenchmark?.modelID, model.id)

        let afterUninstall = try store.uninstall(id: model.id)
        XCTAssertTrue(afterUninstall.isEmpty)
    }

    func testCameraAdapterStoreInstallExportImportAndUninstall() throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("VeyoAdapterTests_\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let store = CameraAdapterPackStore(directoryURL: tempDir)
        let fuji = try XCTUnwrap(CloudModelHubDefaults.starterCameraAdapters.first(where: { $0.vendor == .fujifilm }))

        let installed = try store.install(descriptor: fuji, payloadData: nil, sourceLabel: "单元测试")
        XCTAssertEqual(installed.count, 1)

        let exportedURL = try XCTUnwrap(try store.prepareExportURL(for: fuji.id))
        defer { try? FileManager.default.removeItem(at: exportedURL) }
        XCTAssertTrue(FileManager.default.fileExists(atPath: exportedURL.path))

        _ = try store.uninstall(id: fuji.id)
        XCTAssertTrue(store.loadInstalled().isEmpty)

        let imported = try store.importAdapterPack(from: exportedURL)
        XCTAssertEqual(imported.id, fuji.id)
        XCTAssertEqual(store.loadInstalled().count, 1)
    }

    func testLocalPrivacyPolicyStrictDefaultDenyForCloudHub() {
        var policy = LocalPrivacyPolicy()
        for scope in PrivacyConsentScope.allCases {
            XCTAssertFalse(policy.isGranted(scope))
            XCTAssertFalse(policy.canPerform(scope))
        }
        XCTAssertFalse(policy.canUpload(scope: .cloudWeightSync))
        XCTAssertFalse(policy.canUpload(scope: .cloudDriveModelHub))

        policy.setConsent(true, for: .cloudDriveModelHub)
        XCTAssertTrue(policy.canPerform(.cloudDriveModelHub))
        XCTAssertFalse(policy.canUpload(scope: .cloudDriveModelHub))
    }
}
