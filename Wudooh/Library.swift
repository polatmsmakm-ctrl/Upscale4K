import Photos
import PhotosUI
import SwiftUI

struct Item: Identifiable {
    enum State {
        case waiting
        case running(Double)
        case done(URL)
        case alreadyLarge
        case failed(String)
    }

    let id = UUID()
    let url: URL
    let width: Int
    let height: Int
    let thumbnail: UIImage
    var state: State
    var saved = false

    var result: URL? { if case .done(let url) = state { return url } else { return nil } }
    var isWaiting: Bool { if case .waiting = state { return true } else { return false } }
}

@MainActor
final class Library: ObservableObject {
    @Published var items: [Item] = []
    @Published var importing = 0
    @Published var running = false
    @Published var saving = false
    @Published var remaining: String?
    @Published var notice: String?
    @Published var alert: String?

    private var task: Task<Void, Never>?
    private let folder: URL

    init() {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent("wudooh", isDirectory: true)
        // Results are kept only while the app is open; saved copies live in Photos.
        try? FileManager.default.removeItem(at: folder)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    var waiting: Int { items.filter(\.isWaiting).count }
    var unsaved: [Item] { items.filter { $0.result != nil && !$0.saved } }

    // MARK: Import

    func add(_ picked: [PhotosPickerItem]) async {
        importing += picked.count
        var failed = 0
        for item in picked {
            if let data = try? await item.loadTransferable(type: Data.self) {
                if await !add(data) { failed += 1 }
            } else {
                failed += 1
            }
            importing -= 1
        }
        report(failed)
    }

    func add(files: [URL]) async {
        importing += files.count
        var failed = 0
        for url in files {
            let scoped = url.startAccessingSecurityScopedResource()
            let data = try? Data(contentsOf: url)
            if scoped { url.stopAccessingSecurityScopedResource() }
            if let data, await add(data) {} else { failed += 1 }
            importing -= 1
        }
        report(failed)
    }

    private func report(_ failed: Int) {
        if failed > 0 { alert = failed == 1 ? "فيه صورة ما قدرت أفتحها." : "فيه \(failed) صور ما قدرت أفتحها." }
    }

    private func add(_ data: Data) async -> Bool {
        let url = folder.appendingPathComponent(UUID().uuidString)
        let loaded = await Task.detached(priority: .userInitiated) { () -> (Int, Int, UIImage)? in
            guard (try? data.write(to: url)) != nil,
                  let size = ImageFile.size(of: url),
                  let small = ImageFile.decode(url, maxSide: 700) else { return nil }
            return (size.width, size.height, UIImage(cgImage: small))
        }.value
        guard let loaded else {
            try? FileManager.default.removeItem(at: url)
            return false
        }
        let large = max(loaded.0, loaded.1) >= Upscaler.targetLongSide
        items.append(Item(url: url, width: loaded.0, height: loaded.1, thumbnail: loaded.2,
                          state: large ? .alreadyLarge : .waiting))
        return true
    }

    // MARK: Upscale

    func start(_ quality: Quality) {
        guard !running, waiting > 0 else { return }
        running = true
        UIApplication.shared.isIdleTimerDisabled = true
        task = Task {
            await process(quality)
            running = false
            remaining = nil
            UIApplication.shared.isIdleTimerDisabled = false
        }
    }

    func stop() { task?.cancel() }

    private func process(_ quality: Quality) async {
        remaining = "جاري التجهيز"
        let upscaler: Upscaler
        do {
            upscaler = try await Task.detached(priority: .userInitiated) { try Upscaler(quality: quality) }.value
        } catch {
            alert = (error as? UpscaleError)?.errorDescription ?? UpscaleError.modelMissing.errorDescription
            return
        }

        while !Task.isCancelled, let item = items.first(where: \.isWaiting) {
            set(item.id, .running(0))
            remaining = "جاري التجهيز"
            let output = folder.appendingPathComponent("\(item.id.uuidString)-4K.jpg")
            let began = Date()
            let work = Task.detached(priority: .userInitiated) { [weak self] in
                let source = try ImageFile.pixels(from: item.url)
                let result = try upscaler.upscale(source) { value in
                    Task { @MainActor in self?.advance(item.id, value, since: began) }
                }
                try ImageFile.write(result, original: item.url, to: output)
            }
            do {
                try await withTaskCancellationHandler { try await work.value } onCancel: { work.cancel() }
                set(item.id, .done(output))
            } catch is CancellationError {
                set(item.id, .waiting)
            } catch {
                set(item.id, .failed((error as? UpscaleError)?.errorDescription ?? error.localizedDescription))
            }
        }
        if !Task.isCancelled { UINotificationFeedbackGenerator().notificationOccurred(.success) }
    }

    private func advance(_ id: UUID, _ value: Double, since began: Date) {
        guard let i = items.firstIndex(where: { $0.id == id }), case .running = items[i].state else { return }
        items[i].state = .running(value)
        let elapsed = Date().timeIntervalSince(began)
        guard value > 0.05, elapsed > 1 else { return }
        let left = Int((elapsed / value * (1 - value)).rounded(.up))
        remaining = left < 60 ? "باقي تقريبًا \(max(1, left)) ث" : "باقي تقريبًا \((left + 59) / 60) د"
    }

    private func set(_ id: UUID, _ state: Item.State) {
        if let i = items.firstIndex(where: { $0.id == id }) { items[i].state = state }
    }

    func retry(_ id: UUID) {
        guard let i = items.firstIndex(where: { $0.id == id }) else { return }
        items[i].state = .waiting
        items[i].saved = false
    }

    func remove(_ id: UUID) {
        guard let i = items.firstIndex(where: { $0.id == id }) else { return }
        try? FileManager.default.removeItem(at: items[i].url)
        if let result = items[i].result { try? FileManager.default.removeItem(at: result) }
        items.remove(at: i)
    }

    func clear() { items.map(\.id).forEach(remove) }

    // MARK: Save

    func save(_ list: [Item]) async {
        guard !saving, !list.isEmpty else { return }
        saving = true
        defer { saving = false }
        let access = await PHPhotoLibrary.requestAuthorization(for: .addOnly)
        guard access == .authorized || access == .limited else {
            alert = "اسمح للتطبيق يضيف صور من: الإعدادات، الخصوصية والأمن، الصور."
            return
        }
        var count = 0
        for item in list {
            guard let url = item.result else { continue }
            do {
                try await PHPhotoLibrary.shared().performChanges {
                    PHAssetCreationRequest.forAsset().addResource(with: .photo, fileURL: url, options: nil)
                }
                if let i = items.firstIndex(where: { $0.id == item.id }) { items[i].saved = true }
                count += 1
            } catch {
                alert = "ما انحفظت الصورة: \(error.localizedDescription)"
                break
            }
        }
        if count > 0 {
            UINotificationFeedbackGenerator().notificationOccurred(.success)
            notice = count == 1 ? "انحفظت في الصور" : "انحفظت \(count) صور"
        }
    }
}
