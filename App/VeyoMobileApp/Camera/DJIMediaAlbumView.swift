import Observation
@preconcurrency import Photos
import SwiftUI
import UIKit
import VeyoMobileCore

enum DJIAlbumSourceTab: String, CaseIterable, Identifiable {
    case device = "设备"
    case local = "本地"

    var id: String { rawValue }
}

enum DJIAlbumFilter: String, CaseIterable, Identifiable {
    case all = "全部"
    case videos = "仅视频"
    case photos = "仅照片"
    case highlights = "Highlight 高光"
    case dlogM = "D-Log M"

    var id: String { rawValue }
}

private struct LocalAlbumAssetItem: Identifiable, Equatable, Sendable {
    let id: String
    let isVideo: Bool
    let durationSeconds: Double
    let captureDate: Date
    let isRAW: Bool

    var formattedDuration: String? {
        guard isVideo, durationSeconds > 0 else { return nil }
        let total = Int(durationSeconds.rounded())
        let m = total / 60
        let s = total % 60
        return String(format: "%d:%02d", m, s)
    }
}

private struct DateMediaSection<Item: Identifiable>: Identifiable {
    let id: String
    let title: String
    let items: [Item]
}

private struct AlbumSendableImageBox: @unchecked Sendable {
    let image: UIImage?
}

private struct LocalPreviewSession: Identifiable {
    let id = UUID()
    let items: [AlbumPreviewItem]
    let initialIndex: Int
}

/// `@MainActor` Observable store so `PHCachingImageManager` callbacks stay 100% Swift 6 strict-concurrency safe.
@Observable
@MainActor
private final class LocalPhotosAlbumStore {
    var authStatus: PHAuthorizationStatus = PHPhotoLibrary.authorizationStatus(for: .readWrite)
    var items: [LocalAlbumAssetItem] = []
    var thumbnails: [String: UIImage] = [:]
    var isLoading: Bool = false

    private var requestedThumbIDs: Set<String> = []
    private let imageManager = PHCachingImageManager()

    func loadLibrary() async {
        isLoading = true
        defer { isLoading = false }

        var status = PHPhotoLibrary.authorizationStatus(for: .readWrite)
        if status == .notDetermined {
            status = await PHPhotoLibrary.requestAuthorization(for: .readWrite)
        }
        authStatus = status
        guard status == .authorized || status == .limited else { return }

        let options = PHFetchOptions()
        options.sortDescriptors = [NSSortDescriptor(key: "creationDate", ascending: false)]
        options.fetchLimit = 180
        let result = PHAsset.fetchAssets(with: options)

        var fetched: [LocalAlbumAssetItem] = []
        fetched.reserveCapacity(result.count)
        result.enumerateObjects { asset, _, _ in
            guard asset.mediaType == .video || asset.mediaType == .image else { return }
            fetched.append(LocalAlbumAssetItem(
                id: asset.localIdentifier,
                isVideo: asset.mediaType == .video,
                durationSeconds: asset.duration,
                captureDate: asset.creationDate ?? Date(),
                isRAW: false
            ))
        }
        items = fetched
    }

    func requestThumbnailIfNeeded(for localIdentifier: String) {
        guard thumbnails[localIdentifier] == nil,
              !requestedThumbIDs.contains(localIdentifier) else {
            return
        }
        requestedThumbIDs.insert(localIdentifier)
        let fetch = PHAsset.fetchAssets(withLocalIdentifiers: [localIdentifier], options: nil)
        guard let asset = fetch.firstObject else { return }

        let options = PHImageRequestOptions()
        options.deliveryMode = .opportunistic
        options.resizeMode = .fast
        options.isNetworkAccessAllowed = true

        let targetSize = CGSize(width: 280, height: 280)
        imageManager.requestImage(
            for: asset,
            targetSize: targetSize,
            contentMode: .aspectFill,
            options: options
        ) { [weak self] image, _ in
            let box = AlbumSendableImageBox(image: image)
            Task { @MainActor [weak self] in
                if let img = box.image {
                    self?.thumbnails[localIdentifier] = img
                }
            }
        }
    }
}

/// DJI Mimo-style full-bleed 3-column album browser & importer supporting both
/// `设备` (Action 5 Pro Wi-Fi 6 DUML + HTTP `/v2`) and `本地` (iOS Photos Library zero-copy).
struct DJIMediaAlbumView: View {
    @Bindable var viewModel: DarkroomViewModel
    let onDismiss: () -> Void

    private var ble: DJIBluetoothService { viewModel.djiBluetooth }
    private var wifi: DJIWiFiMediaService { viewModel.djiWiFi }

    @State private var sourceTab: DJIAlbumSourceTab = .device
    @State private var activeFilter: DJIAlbumFilter = .all
    @State private var isSelectionMode: Bool = false
    @State private var selectedDeviceIDs: Set<String> = []
    @State private var selectedLocalIDs: Set<String> = []
    @State private var deleteFromCameraAfterDownload: Bool = false

    @State private var isWiFiPanelExpanded: Bool = true
    @State private var isPasswordVisible: Bool = false
    @State private var isImportingLocal: Bool = false
    @State private var localStore = LocalPhotosAlbumStore()
    @State private var localPreviewSession: LocalPreviewSession?

    private let gridColumns = Array(repeating: GridItem(.flexible(), spacing: 2), count: 3)

    var body: some View {
        VStack(spacing: 0) {
            mimoTopBar
                .padding(.horizontal, 16)
                .padding(.top, 2)
                .padding(.bottom, 8)

            if sourceTab == .device {
                deviceWiFiSection
                    .padding(.horizontal, 12)
                    .padding(.bottom, 8)
            }

            ZStack(alignment: .bottom) {
                Group {
                    if sourceTab == .device {
                        deviceGridContent
                    } else {
                        localGridContent
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)

                if shouldShowBottomActionBar {
                    floatingImportBar
                        .transition(.move(edge: .bottom).combined(with: .opacity))
                }
            }
        }
        .onAppear {
            _ = wifi.refreshLocalWiFiInterfaceStatus()
            if !wifi.remoteItems.isEmpty {
                isWiFiPanelExpanded = false
            }
        }
        .onChange(of: wifi.remoteItems.count) { _, newCount in
            if newCount > 0 {
                withAnimation(.easeInOut(duration: 0.2)) {
                    isWiFiPanelExpanded = false
                }
            }
        }
        .onChange(of: sourceTab) { _, newTab in
            if newTab == .local && localStore.items.isEmpty {
                Task { await localStore.loadLibrary() }
            }
        }
        .fullScreenCover(item: $localPreviewSession) { session in
            AlbumMediaPreviewSheet(
                items: session.items,
                initialIndex: session.initialIndex,
                selectedIDs: $selectedLocalIDs,
                viewModel: viewModel,
                onLibraryMutated: {
                    Task { await localStore.loadLibrary() }
                }
            )
        }
    }

    // MARK: - Mimo-Style Top Header (`设备  本地▾` + Filter + Multi-Select)

    private var mimoTopBar: some View {
        HStack(spacing: 18) {
            ForEach(DJIAlbumSourceTab.allCases) { tab in
                let isActive = sourceTab == tab
                Button {
                    withAnimation(.easeInOut(duration: 0.16)) {
                        sourceTab = tab
                        if tab == .local && (activeFilter == .highlights || activeFilter == .dlogM) {
                            activeFilter = .all
                        }
                    }
                } label: {
                    HStack(spacing: 3) {
                        Text(tab.rawValue)
                            .font(.system(size: 20, weight: isActive ? .bold : .medium))
                            .foregroundStyle(isActive ? Color.white : VeyoTheme.textSecondary)
                        if tab == .local && isActive {
                            Image(systemName: "arrowtriangle.down.fill")
                                .font(.system(size: 8))
                                .foregroundStyle(.white)
                                .offset(y: 1)
                        }
                    }
                }
                .buttonStyle(.plain)
            }

            Spacer()

            Menu {
                ForEach(availableFilters) { filter in
                    Button {
                        activeFilter = filter
                    } label: {
                        if activeFilter == filter {
                            Label(filter.rawValue, systemImage: "checkmark")
                        } else {
                            Text(filter.rawValue)
                        }
                    }
                }
            } label: {
                Image(systemName: "line.3.horizontal.decrease")
                    .font(.system(size: 18, weight: .medium))
                    .foregroundStyle(activeFilter == .all ? Color.white : VeyoTheme.accent)
                    .frame(width: 34, height: 34)
                    .contentShape(Rectangle())
            }

            Button {
                withAnimation(.easeInOut(duration: 0.16)) {
                    isSelectionMode.toggle()
                    if !isSelectionMode {
                        selectedDeviceIDs.removeAll()
                        selectedLocalIDs.removeAll()
                    }
                }
            } label: {
                Image(systemName: isSelectionMode ? "checkmark.circle.fill" : "checkmark.circle")
                    .font(.system(size: 20, weight: .medium))
                    .foregroundStyle(isSelectionMode ? VeyoTheme.accent : Color.white)
                    .frame(width: 34, height: 34)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
        }
    }

    private var availableFilters: [DJIAlbumFilter] {
        if sourceTab == .device {
            return DJIAlbumFilter.allCases
        }
        return [.all, .videos, .photos]
    }

    // MARK: - Device Wi-Fi 6 Collapsible Control Bar

    @ViewBuilder
    private var deviceWiFiSection: some View {
        let ssidBinding = Binding<String>(get: { wifi.ssid }, set: { wifi.ssid = $0 })
        let passwordBinding = Binding<String>(get: { wifi.password }, set: { wifi.password = $0 })

        if !isWiFiPanelExpanded && !wifi.remoteItems.isEmpty {
            HStack(spacing: 8) {
                Circle()
                    .fill(wifi.diagnostics.isOnCameraSubnet ? Color.green : VeyoTheme.warningAmber)
                    .frame(width: 7, height: 7)
                Text("\(wifi.storageSlot.displayName) · \(filteredDeviceItems.count) 项")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(VeyoTheme.textPrimary)
                Text(wifi.diagnostics.summaryText)
                    .font(.system(size: 10, design: .monospaced))
                    .foregroundStyle(VeyoTheme.textSecondary)
                    .lineLimit(1)
                Spacer()
                Button {
                    Task { await wifi.refreshRemoteMediaList() }
                } label: {
                    Image(systemName: "arrow.clockwise")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(VeyoTheme.textPrimary)
                        .padding(6)
                        .background(VeyoTheme.controlSurface, in: Circle())
                }
                .buttonStyle(.plain)
                .disabled(wifi.isLoadingMediaList)

                Button {
                    withAnimation(.easeInOut(duration: 0.18)) {
                        isWiFiPanelExpanded = true
                    }
                } label: {
                    Image(systemName: "slider.horizontal.3")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(VeyoTheme.textPrimary)
                        .padding(6)
                        .background(VeyoTheme.controlSurface, in: Circle())
                }
                .buttonStyle(.plain)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            .background(VeyoTheme.surface, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).stroke(VeyoTheme.border, lineWidth: 1))
        } else {
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 8) {
                    TextField("相机 Wi-Fi SSID (如 OsmoAction5Pro-...)", text: ssidBinding)
                        .textFieldStyle(.plain)
                        .font(.caption)
                        .foregroundStyle(VeyoTheme.textPrimary)
                        .tint(VeyoTheme.accent)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .padding(8)
                        .background(VeyoTheme.controlSurface, in: RoundedRectangle(cornerRadius: 10, style: .continuous))

                    HStack(spacing: 4) {
                        Group {
                            if isPasswordVisible {
                                TextField("默认 12345678", text: passwordBinding)
                            } else {
                                SecureField("默认 12345678", text: passwordBinding)
                            }
                        }
                        .textFieldStyle(.plain)
                        .font(.caption)
                        .foregroundStyle(VeyoTheme.textPrimary)
                        .tint(VeyoTheme.accent)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()

                        Button {
                            isPasswordVisible.toggle()
                        } label: {
                            Image(systemName: isPasswordVisible ? "eye.slash" : "eye")
                                .font(.caption2)
                                .foregroundStyle(VeyoTheme.textSecondary)
                        }
                        .buttonStyle(.plain)
                    }
                    .frame(width: 122)
                    .padding(8)
                    .background(VeyoTheme.controlSurface, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                }

                HStack(spacing: 6) {
                    Button {
                        Task { await wifi.joinCameraWiFi(ble: ble) }
                    } label: {
                        Label(
                            wifi.isJoiningWiFi ? "正在连接…" : (ble.isPaired ? "唤醒并连 Wi-Fi 6" : "连接 Wi-Fi 6"),
                            systemImage: "wifi"
                        )
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(VeyoTheme.onAccent)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 8)
                        .background(VeyoTheme.accent, in: Capsule())
                    }
                    .buttonStyle(.plain)
                    .disabled(wifi.isJoiningWiFi)

                    Button {
                        Task { await wifi.refreshRemoteMediaList() }
                    } label: {
                        Label(wifi.isLoadingMediaList ? "读取中" : "刷新", systemImage: "arrow.clockwise")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(VeyoTheme.textPrimary)
                            .padding(.horizontal, 12)
                            .padding(.vertical, 8)
                            .background(VeyoTheme.controlSurface, in: Capsule())
                    }
                    .buttonStyle(.plain)
                    .disabled(wifi.isLoadingMediaList)

                    if !wifi.remoteItems.isEmpty {
                        Button {
                            withAnimation(.easeInOut(duration: 0.18)) {
                                isWiFiPanelExpanded = false
                            }
                        } label: {
                            Image(systemName: "chevron.up")
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(VeyoTheme.textSecondary)
                                .padding(8)
                                .background(VeyoTheme.controlSurface, in: Circle())
                        }
                        .buttonStyle(.plain)
                    }
                }

                HStack(spacing: 6) {
                    ForEach(DJICameraStorageSlot.allCases) { slot in
                        let selected = wifi.storageSlot == slot
                        Button {
                            wifi.storageSlot = slot
                            if wifi.diagnostics.isOnCameraSubnet {
                                Task { await wifi.refreshRemoteMediaList() }
                            }
                        } label: {
                            Text(slot.displayName)
                                .font(.system(size: 11, weight: .semibold))
                                .foregroundStyle(selected ? VeyoTheme.onActivePill : VeyoTheme.textSecondary)
                                .padding(.horizontal, 10)
                                .padding(.vertical, 5)
                                .background(selected ? VeyoTheme.activePill : VeyoTheme.controlSurface, in: Capsule())
                        }
                        .buttonStyle(.plain)
                    }

                    Spacer()

                    Button {
                        wifi.openSystemWiFiSettings()
                    } label: {
                        Label("去系统设置", systemImage: "gearshape.fill")
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundStyle(wifi.needsManualWiFiSettingsFallback ? VeyoTheme.onAccent : VeyoTheme.accent)
                            .padding(.horizontal, 10)
                            .padding(.vertical, 5)
                            .background(
                                wifi.needsManualWiFiSettingsFallback ? VeyoTheme.accent : VeyoTheme.accent.opacity(0.15),
                                in: Capsule()
                            )
                    }
                    .buttonStyle(.plain)
                }

                VStack(alignment: .leading, spacing: 3) {
                    Text(wifi.diagnostics.summaryText)
                        .font(.system(size: 10, design: .monospaced))
                        .foregroundStyle(wifi.diagnostics.isOnCameraSubnet ? Color.green : VeyoTheme.warningAmber)
                    Text(wifi.statusMessage)
                        .font(.caption2)
                        .foregroundStyle(VeyoTheme.textSecondary)
                }
            }
            .padding(12)
            .background(VeyoTheme.surface, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).stroke(VeyoTheme.border, lineWidth: 1))
        }
    }

    // MARK: - Device 3-Column Date-Grouped Grid

    private var filteredDeviceItems: [DJIRemoteMediaItem] {
        wifi.remoteItems.filter { item in
            switch activeFilter {
            case .all: return true
            case .videos: return item.mediaType == .video
            case .photos: return item.mediaType == .photo || item.mediaType == .dngRaw
            case .highlights: return !item.highlightTimestamps.isEmpty
            case .dlogM: return item.colorProfileHint == .djiDLogMProbable
            }
        }
    }

    private var deviceSections: [DateMediaSection<DJIRemoteMediaItem>] {
        groupByCaptureDate(filteredDeviceItems, dateOf: \.captureDate)
    }

    @ViewBuilder
    private var deviceGridContent: some View {
        if filteredDeviceItems.isEmpty {
            VStack(spacing: 12) {
                Image(systemName: wifi.diagnostics.isOnCameraSubnet ? "photo.on.rectangle.angled" : "wifi.router")
                    .font(.system(size: 36))
                    .foregroundStyle(VeyoTheme.textMuted)
                Text(wifi.remoteItems.isEmpty
                     ? "连入 Action 5 Pro 热点（192.168.2.1）后，可按拍摄日期浏览并导入机内素材。"
                     : "当前筛选条件下没有匹配的机内素材。")
                    .font(.caption)
                    .foregroundStyle(VeyoTheme.textSecondary)
                    .multilineTextAlignment(.center)
                Button {
                    withAnimation(.easeInOut(duration: 0.16)) {
                        sourceTab = .local
                    }
                } label: {
                    Label("切换到「本地」浏览手机相册导入", systemImage: "photo.stack")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(VeyoTheme.accent)
                        .padding(.horizontal, 14)
                        .padding(.vertical, 8)
                        .background(VeyoTheme.accent.opacity(0.14), in: Capsule())
                }
                .buttonStyle(.plain)
            }
            .padding(28)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 14, pinnedViews: [.sectionHeaders]) {
                    ForEach(deviceSections) { section in
                        Section {
                            LazyVGrid(columns: gridColumns, spacing: 2) {
                                ForEach(section.items) { item in
                                    deviceGridCell(item)
                                }
                            }
                        } header: {
                            floatingDateHeader(section.title)
                        }
                    }
                }
                .padding(.bottom, shouldShowBottomActionBar ? 96 : 24)
            }
        }
    }

    private func deviceGridCell(_ item: DJIRemoteMediaItem) -> some View {
        let isSelected = selectedDeviceIDs.contains(item.id)
        let thumb = wifi.thumbnailCache[item.id]

        return Color.white.opacity(0.06)
            .aspectRatio(1, contentMode: .fit)
            .overlay {
                if let thumb {
                    Image(uiImage: thumb)
                        .resizable()
                        .scaledToFill()
                } else {
                    VStack(spacing: 4) {
                        Image(systemName: item.mediaType == .video ? "video.fill" : "camera.fill")
                            .font(.title3)
                            .foregroundStyle(VeyoTheme.textMuted)
                        Text(item.filename)
                            .font(.system(size: 8))
                            .foregroundStyle(VeyoTheme.textMuted)
                            .lineLimit(1)
                            .padding(.horizontal, 4)
                    }
                }
            }
            .overlay {
                LinearGradient(
                    colors: [.clear, .black.opacity(0.68)],
                    startPoint: .center,
                    endPoint: .bottom
                )
                .allowsHitTesting(false)
            }
            .overlay(alignment: .bottomLeading) {
                HStack(spacing: 4) {
                    Image(systemName: item.mediaType == .video ? "video.fill" : "camera.fill")
                        .font(.system(size: 10, weight: .semibold))
                    if let dur = item.formattedDuration {
                        Text(dur)
                            .font(.system(size: 11, weight: .semibold).monospacedDigit())
                    } else if item.mediaType == .dngRaw {
                        Text("DNG")
                            .font(.system(size: 10, weight: .bold))
                    }
                }
                .foregroundStyle(.white)
                .padding(.horizontal, 6)
                .padding(.bottom, 5)
            }
            .overlay(alignment: .topLeading) {
                HStack(spacing: 3) {
                    if let colorBadge = item.colorProfileHint.badgeLabel {
                        Text(colorBadge)
                            .font(.system(size: 9, weight: .bold))
                            .foregroundStyle(.white)
                            .padding(.horizontal, 5)
                            .padding(.vertical, 2)
                            .background(Color.black.opacity(0.55), in: Capsule())
                    }
                    if !item.highlightTimestamps.isEmpty {
                        Text("★\(item.highlightTimestamps.count)")
                            .font(.system(size: 9, weight: .bold))
                            .foregroundStyle(VeyoTheme.ratingStar)
                            .padding(.horizontal, 5)
                            .padding(.vertical, 2)
                            .background(Color.black.opacity(0.55), in: Capsule())
                    }
                }
                .padding(5)
            }
            .overlay(alignment: .topTrailing) {
                if isSelectionMode || isSelected {
                    selectionBadge(isSelected: isSelected)
                        .padding(6)
                }
            }
            .clipped()
            .overlay {
                if isSelected {
                    Rectangle()
                        .stroke(VeyoTheme.accent, lineWidth: 2.5)
                }
            }
            .contentShape(Rectangle())
            .onTapGesture {
                if isSelectionMode {
                    if isSelected {
                        selectedDeviceIDs.remove(item.id)
                    } else {
                        selectedDeviceIDs.insert(item.id)
                    }
                } else {
                    withAnimation(.easeInOut(duration: 0.16)) {
                        isSelectionMode = true
                        selectedDeviceIDs.insert(item.id)
                    }
                }
            }
            .onLongPressGesture(minimumDuration: 0.35, maximumDistance: 16) {
                UIImpactFeedbackGenerator(style: .medium).impactOccurred()
                withAnimation(.easeInOut(duration: 0.16)) {
                    isSelectionMode = true
                    selectedDeviceIDs.insert(item.id)
                }
            }
            .onAppear {
                wifi.loadThumbnailIfNeeded(for: item)
            }
    }

    // MARK: - Local Photos Library 3-Column Date-Grouped Grid

    private var filteredLocalItems: [LocalAlbumAssetItem] {
        localStore.items.filter { item in
            switch activeFilter {
            case .all, .highlights, .dlogM: return true
            case .videos: return item.isVideo
            case .photos: return !item.isVideo
            }
        }
    }

    private var localSections: [DateMediaSection<LocalAlbumAssetItem>] {
        groupByCaptureDate(filteredLocalItems, dateOf: \.captureDate)
    }

    @ViewBuilder
    private var localGridContent: some View {
        if localStore.isLoading {
            VStack(spacing: 10) {
                ProgressView()
                    .tint(.white)
                Text("正在读取手机相册…")
                    .font(.caption)
                    .foregroundStyle(VeyoTheme.textSecondary)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if localStore.authStatus == .denied || localStore.authStatus == .restricted {
            VStack(spacing: 12) {
                Image(systemName: "photo.badge.exclamationmark")
                    .font(.system(size: 34))
                    .foregroundStyle(VeyoTheme.warningAmber)
                Text("未开启系统「照片」访问权限，无法加载本地相册。")
                    .font(.caption)
                    .foregroundStyle(VeyoTheme.textSecondary)
                Button("去系统设置开启权限") {
                    if let url = URL(string: UIApplication.openSettingsURLString) {
                        UIApplication.shared.open(url)
                    }
                }
                .font(.caption.weight(.semibold))
                .foregroundStyle(VeyoTheme.onAccent)
                .padding(.horizontal, 16)
                .padding(.vertical, 9)
                .background(VeyoTheme.accent, in: Capsule())
                .buttonStyle(.plain)
            }
            .padding(28)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if filteredLocalItems.isEmpty {
            VStack(spacing: 10) {
                Image(systemName: "photo.on.rectangle")
                    .font(.system(size: 34))
                    .foregroundStyle(VeyoTheme.textMuted)
                Text("手机相册中暂无符合筛选条件的视频或照片")
                    .font(.caption)
                    .foregroundStyle(VeyoTheme.textSecondary)
                Button("刷新相册") {
                    Task { await localStore.loadLibrary() }
                }
                .font(.caption.weight(.semibold))
                .foregroundStyle(VeyoTheme.accent)
                .buttonStyle(.plain)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 14, pinnedViews: [.sectionHeaders]) {
                    ForEach(localSections) { section in
                        Section {
                            LazyVGrid(columns: gridColumns, spacing: 2) {
                                ForEach(section.items) { item in
                                    localGridCell(item)
                                }
                            }
                        } header: {
                            floatingDateHeader(section.title)
                        }
                    }
                }
                .padding(.bottom, shouldShowBottomActionBar ? 96 : 24)
            }
        }
    }

    private func localGridCell(_ item: LocalAlbumAssetItem) -> some View {
        let isSelected = selectedLocalIDs.contains(item.id)
        let thumb = localStore.thumbnails[item.id]

        return Color.white.opacity(0.06)
            .aspectRatio(1, contentMode: .fit)
            .overlay {
                if let thumb {
                    Image(uiImage: thumb)
                        .resizable()
                        .scaledToFill()
                } else {
                    Image(systemName: item.isVideo ? "video.fill" : "camera.fill")
                        .font(.body)
                        .foregroundStyle(VeyoTheme.textMuted)
                }
            }
            .overlay {
                LinearGradient(
                    colors: [.clear, .black.opacity(0.62)],
                    startPoint: .center,
                    endPoint: .bottom
                )
                .allowsHitTesting(false)
            }
            .overlay(alignment: .bottomLeading) {
                HStack(spacing: 4) {
                    Image(systemName: item.isVideo ? "video.fill" : "camera.fill")
                        .font(.system(size: 10, weight: .semibold))
                    if let dur = item.formattedDuration {
                        Text(dur)
                            .font(.system(size: 11, weight: .semibold).monospacedDigit())
                    } else if item.isRAW {
                        Text("RAW")
                            .font(.system(size: 10, weight: .bold))
                    }
                }
                .foregroundStyle(.white)
                .padding(.horizontal, 6)
                .padding(.bottom, 5)
            }
            .overlay(alignment: .topTrailing) {
                if isSelectionMode || isSelected {
                    selectionBadge(isSelected: isSelected)
                        .padding(6)
                } else if item.isVideo {
                    Image(systemName: "scissors")
                        .font(.system(size: 10, weight: .bold))
                        .foregroundStyle(.white)
                        .padding(5)
                        .background(Color.black.opacity(0.55), in: Circle())
                        .padding(5)
                }
            }
            .clipped()
            .overlay {
                if isSelected {
                    Rectangle()
                        .stroke(VeyoTheme.accent, lineWidth: 2.5)
                }
            }
            .contentShape(Rectangle())
            .onTapGesture {
                if isSelectionMode {
                    if isSelected {
                        selectedLocalIDs.remove(item.id)
                    } else {
                        selectedLocalIDs.insert(item.id)
                    }
                } else {
                    openLocalPreview(for: item)
                }
            }
            .onLongPressGesture(minimumDuration: 0.35, maximumDistance: 16) {
                UIImpactFeedbackGenerator(style: .medium).impactOccurred()
                withAnimation(.easeInOut(duration: 0.16)) {
                    isSelectionMode = true
                    selectedLocalIDs.insert(item.id)
                }
            }
            .onAppear {
                localStore.requestThumbnailIfNeeded(for: item.id)
            }
    }

    private func openLocalPreview(for tappedItem: LocalAlbumAssetItem) {
        let ordered = localSections.flatMap(\.items)
        let previewItems = ordered.map {
            AlbumPreviewItem(
                id: $0.id,
                isVideo: $0.isVideo,
                durationSeconds: $0.durationSeconds,
                captureDate: $0.captureDate,
                filename: nil
            )
        }
        let idx = previewItems.firstIndex(where: { $0.id == tappedItem.id }) ?? 0
        localPreviewSession = LocalPreviewSession(items: previewItems, initialIndex: idx)
    }

    // MARK: - Shared Mimo Chrome (Floating White Date Capsule + Selection Badge + Bottom Bar)

    private func floatingDateHeader(_ title: String) -> some View {
        HStack {
            Text(title)
                .font(.system(size: 12, weight: .bold))
                .foregroundStyle(Color.black.opacity(0.88))
                .padding(.horizontal, 12)
                .padding(.vertical, 5)
                .background(Color.white.opacity(0.92), in: Capsule())
                .shadow(color: .black.opacity(0.28), radius: 4, y: 2)
            Spacer()
        }
        .padding(.horizontal, 10)
        .padding(.top, 6)
        .padding(.bottom, 2)
    }

    private func selectionBadge(isSelected: Bool) -> some View {
        Image(systemName: isSelected ? "checkmark.circle.fill" : "circle")
            .font(.system(size: 20, weight: .semibold))
            .foregroundStyle(isSelected ? VeyoTheme.accent : Color.white.opacity(0.85))
            .background(
                Circle()
                    .fill(isSelected ? Color.black.opacity(0.75) : Color.black.opacity(0.32))
                    .frame(width: 19, height: 19)
            )
    }

    private var activeSelectionCount: Int {
        sourceTab == .device ? selectedDeviceIDs.count : selectedLocalIDs.count
    }

    private var shouldShowBottomActionBar: Bool {
        isSelectionMode || activeSelectionCount > 0 || wifi.isDownloading || isImportingLocal
    }

    private var floatingImportBar: some View {
        VStack(spacing: 8) {
            if sourceTab == .device {
                HStack {
                    Button {
                        toggleSelectAllCurrentSource()
                    } label: {
                        Text(isAllSelectedInCurrentSource ? "取消全选" : "全选当前")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(VeyoTheme.textPrimary)
                    }
                    .buttonStyle(.plain)

                    Spacer()

                    Toggle("删机内原片", isOn: $deleteFromCameraAfterDownload)
                        .labelsHidden()
                        .tint(VeyoTheme.destructive)
                        .scaleEffect(0.82)
                    Text("删机内原片")
                        .font(.caption2)
                        .foregroundStyle(VeyoTheme.textSecondary)
                }
            } else {
                HStack {
                    Button {
                        toggleSelectAllCurrentSource()
                    } label: {
                        Text(isAllSelectedInCurrentSource ? "取消全选" : "全选当前")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(VeyoTheme.textPrimary)
                    }
                    .buttonStyle(.plain)
                    Spacer()
                    Text("已选 \(selectedLocalIDs.count) 项 · 零拷贝导入")
                        .font(.caption2)
                        .foregroundStyle(VeyoTheme.textSecondary)
                }
            }

            Button {
                executeImport()
            } label: {
                Text(importButtonTitle)
                    .font(.subheadline.weight(.bold))
                    .foregroundStyle(VeyoTheme.onAccent)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 12)
                    .background(
                        (activeSelectionCount == 0 || wifi.isDownloading || isImportingLocal)
                        ? VeyoTheme.accent.opacity(0.35)
                        : VeyoTheme.accent,
                        in: Capsule()
                    )
            }
            .buttonStyle(.plain)
            .disabled(activeSelectionCount == 0 || wifi.isDownloading || isImportingLocal)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 20, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 20, style: .continuous).stroke(VeyoTheme.border, lineWidth: 1))
        .padding(.horizontal, 12)
        .padding(.bottom, 10)
    }

    private var importButtonTitle: String {
        if sourceTab == .device {
            if wifi.isDownloading {
                return "正在下载 \(wifi.downloadCurrentIndex)/\(wifi.downloadTotalCount)：\(wifi.downloadCurrentFilename)"
            }
            return "导入所选 \(selectedDeviceIDs.count) 项到微影相册"
        } else {
            if isImportingLocal {
                return "正在导入微影相册…"
            }
            return "导入所选 \(selectedLocalIDs.count) 项到微影相册"
        }
    }

    private var isAllSelectedInCurrentSource: Bool {
        if sourceTab == .device {
            let visibleIDs = Set(filteredDeviceItems.map(\.id))
            return !visibleIDs.isEmpty && visibleIDs.isSubset(of: selectedDeviceIDs)
        } else {
            let visibleIDs = Set(filteredLocalItems.map(\.id))
            return !visibleIDs.isEmpty && visibleIDs.isSubset(of: selectedLocalIDs)
        }
    }

    private func toggleSelectAllCurrentSource() {
        if sourceTab == .device {
            let visibleIDs = Set(filteredDeviceItems.map(\.id))
            if visibleIDs.isSubset(of: selectedDeviceIDs) {
                selectedDeviceIDs.subtract(visibleIDs)
            } else {
                selectedDeviceIDs.formUnion(visibleIDs)
            }
        } else {
            let visibleIDs = Set(filteredLocalItems.map(\.id))
            if visibleIDs.isSubset(of: selectedLocalIDs) {
                selectedLocalIDs.subtract(visibleIDs)
            } else {
                selectedLocalIDs.formUnion(visibleIDs)
            }
        }
    }

    private func executeImport() {
        if sourceTab == .device {
            let chosen = wifi.remoteItems.filter { selectedDeviceIDs.contains($0.id) }
            guard !chosen.isEmpty else { return }
            wifi.downloadItems(chosen, deleteFromCameraAfterDownload: deleteFromCameraAfterDownload) { urls, highlights, failed in
                Task {
                    await viewModel.importDJIDownloadedMedia(
                        fileURLs: urls,
                        highlightsByFilename: highlights,
                        sessionHighlightsFallback: ble.sessionHighlightTimestamps,
                        failedCount: failed
                    )
                    onDismiss()
                }
            }
        } else {
            let chosenIDs = localStore.items.map(\.id).filter { selectedLocalIDs.contains($0) }
            guard !chosenIDs.isEmpty else { return }
            isImportingLocal = true
            Task {
                await viewModel.importPhotosLibraryAssets(localIdentifiers: chosenIDs)
                isImportingLocal = false
                onDismiss()
            }
        }
    }

    // MARK: - Capture Date Grouping (`2026年5月11日`)

    private func groupByCaptureDate<Item: Identifiable>(
        _ items: [Item],
        dateOf: (Item) -> Date
    ) -> [DateMediaSection<Item>] {
        let cal = Calendar.current
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "zh_CN")
        formatter.dateFormat = "yyyy年M月d日"

        var orderedKeys: [Date] = []
        var buckets: [Date: [Item]] = [:]

        for item in items {
            let day = cal.startOfDay(for: dateOf(item))
            if buckets[day] == nil {
                orderedKeys.append(day)
                buckets[day] = []
            }
            buckets[day]?.append(item)
        }

        return orderedKeys.sorted(by: >).map { day in
            let title = formatter.string(from: day)
            return DateMediaSection(
                id: title,
                title: title,
                items: buckets[day] ?? []
            )
        }
    }
}
