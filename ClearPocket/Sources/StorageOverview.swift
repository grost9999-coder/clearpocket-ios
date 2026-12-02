import SwiftUI
import Photos

struct VideoSizeItem: Identifiable {
    let asset: PHAsset
    let bytes: Int64
    var id: String { asset.localIdentifier }
}

private final class ResourceByteCounter: @unchecked Sendable {
    private let lock = NSLock()
    private var total: Int64 = 0
    func add(_ count: Int) { lock.lock(); total += Int64(count); lock.unlock() }
    func value() -> Int64 { lock.lock(); defer { lock.unlock() }; return total }
}

@MainActor
final class StorageOverviewModel: ObservableObject {
    @Published private(set) var items: [VideoSizeItem] = []
    @Published private(set) var selected = Set<String>()
    @Published private(set) var busy = false
    @Published var status = "掃描本機可讀取的影片，找出最佔空間的項目。"
    @Published private(set) var skipped = 0
    private var stopRequested = false

    var selectedBytes: Int64 {
        items.filter { selected.contains($0.id) }.reduce(0) { $0 + $1.bytes }
    }
    var totalBytes: Int64 {
        items.reduce(0) { $0 + $1.bytes }
    }

    func scan() async {
        guard !busy else { return }
        busy = true
        defer { busy = false }
        stopRequested = false
        items = []
        selected = []
        skipped = 0

        let permission = await PHPhotoLibrary.requestAuthorization(for: .readWrite)
        guard permission == .authorized || permission == .limited else {
            status = "請在 iPhone 設定中允許清爽口袋讀取照片與影片。"
            return
        }

        let result = PHAsset.fetchAssets(with: .video, options: nil)
        var found: [VideoSizeItem] = []
        var processed = 0
        for index in 0..<result.count {
            if stopRequested { break }
            let asset = result.object(at: index)
            status = "分析影片大小：\(index + 1) / \(result.count)"
            do {
                let bytes = try await Self.localVideoBytes(for: asset)
                if bytes > 0 { found.append(VideoSizeItem(asset: asset, bytes: bytes)) }
            } catch {
                skipped += 1
            }
            processed += 1
        }
        items = found.sorted { $0.bytes > $1.bytes }
        status = stopRequested
            ? "已停止。已處理 \(processed) 部影片，略過 \(skipped) 部。"
            : "完成。已處理 \(processed) 部影片，略過 \(skipped) 部（例如僅有 iCloud 原檔或讀取失敗）。"
        if permission == .limited { status += " 目前只包含你授權的項目。" }
    }

    func stop() { stopRequested = true }

    func toggle(_ item: VideoSizeItem) {
        guard !busy, !item.asset.isFavorite else { return }
        if selected.contains(item.id) { selected.remove(item.id) }
        else { selected.insert(item.id) }
    }

    func deleteSelected() async {
        guard !busy, !selected.isEmpty else { return }
        busy = true
        defer { busy = false }
        let targets = items.filter { selected.contains($0.id) }
        var assetsToDelete: [PHAsset] = []
        for item in targets {
            guard let current = PHAsset.fetchAssets(withLocalIdentifiers: [item.id], options: nil).firstObject,
                  !current.isFavorite else { continue }
            assetsToDelete.append(current)
        }
        guard !assetsToDelete.isEmpty else {
            selected = []
            status = "沒有可刪除的影片；可能已被移除或設為喜好項目。"
            return
        }
        do {
            try await PHPhotoLibrary.shared().performChanges {
                PHAssetChangeRequest.deleteAssets(assetsToDelete as NSArray)
            }
            let removed = Set(assetsToDelete.map(\.localIdentifier))
            items.removeAll { removed.contains($0.id) }
            selected = []
            status = "已送交系統刪除 \(assetsToDelete.count) 部影片。可到「照片 → 最近刪除」查看；iCloud 照片可能同步至其他裝置。"
        } catch {
            status = "刪除未完成：\(error.localizedDescription)"
        }
    }

    private nonisolated static func localVideoBytes(for asset: PHAsset) async throws -> Int64 {
        let resources = PHAssetResource.assetResources(for: asset)
        let preferred = resources.first(where: { $0.type == .fullSizeVideo })
            ?? resources.first(where: { $0.type == .video })
        guard let resource = preferred else { throw NSError(domain: "ClearPocket", code: 1) }
        return try await withCheckedThrowingContinuation { continuation in
            let options = PHAssetResourceRequestOptions()
            options.isNetworkAccessAllowed = false
            let counter = ResourceByteCounter()
            PHAssetResourceManager.default().requestData(
                for: resource,
                options: options,
                dataReceivedHandler: { data in counter.add(data.count) },
                completionHandler: { error in
                    if let error { continuation.resume(throwing: error) }
                    else { continuation.resume(returning: counter.value()) }
                }
            )
        }
    }
}

struct StorageOverviewScreen: View {
    @StateObject private var model = StorageOverviewModel()
    @State private var confirmDelete = false

    var body: some View {
        List {
            Section {
                VStack(alignment: .leading, spacing: 8) {
                    Text("大型影片").font(.title2.bold())
                    Text("先找出最佔空間的影片，再由你決定是否刪除。").foregroundStyle(.secondary)
                    HStack {
                        VStack(alignment: .leading) {
                            Text("可讀取影片估算總量").font(.caption).foregroundStyle(.secondary)
                            Text(ByteCountFormatter.string(fromByteCount: model.totalBytes, countStyle: .file))
                                .font(.title3.bold())
                        }
                        Spacer()
                        VStack(alignment: .trailing) {
                            Text("已選取").font(.caption).foregroundStyle(.secondary)
                            Text(ByteCountFormatter.string(fromByteCount: model.selectedBytes, countStyle: .file))
                                .font(.title3.bold()).foregroundStyle(.teal)
                        }
                    }
                }.padding(.vertical, 8)
                Text(model.status).font(.footnote).foregroundStyle(.secondary)
                if model.busy {
                    ProgressView()
                    Button("停止掃描") { model.stop() }
                } else {
                    Button("掃描影片大小") { Task { await model.scan() } }
                        .buttonStyle(.borderedProminent)
                }
            } footer: {
                Text("只讀取目前可在裝置上存取的影片原檔，不會為了掃描而下載 iCloud 原檔。容量是影片資源估算值，不是 iPhone 系統儲存空間的精確讀數。喜好影片不可選取。")
            }
            if !model.items.isEmpty {
                Section("依檔案大小排序 · 共 \(model.items.count) 部") {
                    ForEach(model.items.indices, id: \.self) { index in
                        StorageVideoRow(
                            number: index + 1,
                            item: model.items[index],
                            isSelected: model.selected.contains(model.items[index].id),
                            onTap: { model.toggle(model.items[index]) }
                        )
                        .disabled(model.busy || model.items[index].asset.isFavorite)
                    }
                }
                Section {
                    Button("刪除已選 \(model.selected.count) 部影片", role: .destructive) {
                        confirmDelete = true
                    }.disabled(model.selected.isEmpty || model.busy)
                }
            }
        }
        .navigationTitle("容量健檢")
        .confirmationDialog("確認刪除所選影片？", isPresented: $confirmDelete, titleVisibility: .visible) {
            Button("確認刪除", role: .destructive) { Task { await model.deleteSelected() } }
        } message: {
            Text("將刪除 \(model.selected.count) 部影片，估算容量 \(ByteCountFormatter.string(fromByteCount: model.selectedBytes, countStyle: .file))。iCloud 照片可能同步刪除至其他裝置，項目可能先進入「最近刪除」。")
        }
    }
}


private struct StorageVideoRow: View {
    let number: Int
    let item: VideoSizeItem
    let isSelected: Bool
    let onTap: () -> Void

    var body: some View {
        Button(action: onTap) {
            HStack(spacing: 12) {
                Thumbnail(asset: item.asset)
                rowDescription
                Spacer()
                selectionIcon
            }
        }
        .buttonStyle(.plain)
    }

    private var rowDescription: some View {
        VStack(alignment: .leading, spacing: 5) {
            Text("第 \(number) 大影片")
                .font(.headline)
                .foregroundStyle(.primary)
            Text(ByteCountFormatter.string(fromByteCount: item.bytes, countStyle: .file))
                .font(.subheadline)
                .foregroundStyle(.secondary)
            if item.asset.isFavorite {
                Label("喜好項目，已保護", systemImage: "heart.fill")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
    }

    private var selectionIcon: some View {
        let symbol = item.asset.isFavorite ? "heart.fill" : (isSelected ? "checkmark.circle.fill" : "circle")
        return Image(systemName: symbol)
            .foregroundStyle(item.asset.isFavorite ? .secondary : .teal)
    }
}
