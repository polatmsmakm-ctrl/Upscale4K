import PhotosUI
import SwiftUI
import UniformTypeIdentifiers

struct HomeView: View {
    @EnvironmentObject private var library: Library
    @AppStorage("quality") private var quality = Quality.best
    @State private var picked: [PhotosPickerItem] = []
    @State private var showPhotos = false
    @State private var showFiles = false
    @State private var path: [UUID] = []

    var body: some View {
        NavigationStack(path: $path) {
            Group {
                if library.items.isEmpty && library.importing == 0 { welcome } else { grid }
            }
            .background(Theme.background.ignoresSafeArea())
            .navigationTitle("وضوح")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { toolbar }
            .navigationDestination(for: UUID.self) { DetailView(id: $0) }
        }
        .photosPicker(isPresented: $showPhotos, selection: $picked, maxSelectionCount: 50, matching: .images)
        .onChange(of: picked) { new in
            guard !new.isEmpty else { return }
            picked = []
            Task { await library.add(new) }
        }
        .fileImporter(isPresented: $showFiles, allowedContentTypes: [.image], allowsMultipleSelection: true) {
            if case .success(let urls) = $0 { Task { await library.add(files: urls) } }
        }
        .alert("تنبيه", isPresented: Binding(get: { library.alert != nil }, set: { if !$0 { library.alert = nil } })) {
            Button("تمام", role: .cancel) {}
        } message: { Text(library.alert ?? "") }
        .overlay(alignment: .top) { notice }
        #if targetEnvironment(simulator)
        .task { await runDemo() }
        #endif
    }

    // MARK: Empty screen

    private var welcome: some View {
        ScrollView {
            VStack(spacing: 24) {
                CompareView(before: UIImage(named: "SampleBefore") ?? UIImage(),
                            after: UIImage(named: "SampleAfter") ?? UIImage(), zooms: false)
                    .aspectRatio(1, contentMode: .fit)
                    .clipShape(RoundedRectangle(cornerRadius: 20))
                    .frame(maxWidth: 480)

                VStack(spacing: 8) {
                    Text("كبّر صورك إلى 4K").font(.title.bold())
                    Text("اختر صورة أو أكثر. المعالجة كلها على جهازك، وصورك ما تطلع منه.")
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                }

                VStack(spacing: 12) {
                    Button("اختر من الصور") { showPhotos = true }.buttonStyle(PrimaryButton())
                    Button("اختر من الملفات") { showFiles = true }.buttonStyle(PrimaryButton(quiet: true))
                }
                .frame(maxWidth: 480)
            }
            .frame(maxWidth: .infinity)
            .padding(20)
        }
    }

    // MARK: Pictures

    private var grid: some View {
        ScrollView {
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 155), spacing: 12)], spacing: 12) {
                ForEach(library.items) { item in
                    Button { if item.result != nil { path.append(item.id) } } label: { Card(item: item) }
                        .buttonStyle(.plain)
                        .contextMenu { menu(item) }
                }
                ForEach(0..<library.importing, id: \.self) { _ in
                    ProgressView()
                        .frame(maxWidth: .infinity, minHeight: 200)
                        .background(Theme.card, in: RoundedRectangle(cornerRadius: 16))
                }
            }
            .padding(16)
        }
        .safeAreaInset(edge: .bottom) { controls }
    }

    @ViewBuilder private func menu(_ item: Item) -> some View {
        if case .running = item.state {} else {
            if item.result != nil {
                Button { Task { await library.save([item]) } } label: { Label("احفظ في الصور", systemImage: "square.and.arrow.down") }
                Button { library.retry(item.id) } label: { Label("كبّرها من جديد", systemImage: "arrow.clockwise") }
            }
            if case .failed = item.state {
                Button { library.retry(item.id) } label: { Label("حاول مرة ثانية", systemImage: "arrow.clockwise") }
            }
            Button(role: .destructive) { library.remove(item.id) } label: { Label("شيلها من القائمة", systemImage: "trash") }
        }
    }

    private var controls: some View {
        VStack(spacing: 12) {
            if library.running {
                Text(library.remaining ?? "جاري التكبير")
                    .font(.subheadline).foregroundStyle(.secondary).monospacedDigit()
                Button("إيقاف") { library.stop() }.buttonStyle(PrimaryButton(quiet: true))
            } else if library.waiting > 0 {
                Picker("الجودة", selection: $quality) {
                    ForEach(Quality.allCases) { Text($0.title).tag($0) }
                }
                .pickerStyle(.segmented)
                Text(quality == .best ? "تفاصيل أكثر، وياخذ وقت أطول" : "يخلص بسرعة، وتفاصيله أنعم")
                    .font(.footnote).foregroundStyle(.secondary)
                Button(library.waiting == 1 ? "كبّر الصورة إلى 4K" : "كبّر \(library.waiting) صور إلى 4K") {
                    library.start(quality)
                }
                .buttonStyle(PrimaryButton())
                .disabled(library.importing > 0)
            } else if !library.unsaved.isEmpty {
                Button(library.saving ? "جاري الحفظ" : library.unsaved.count == 1 ? "احفظ الصورة" : "احفظ الكل (\(library.unsaved.count))") {
                    Task { await library.save(library.unsaved) }
                }
                .buttonStyle(PrimaryButton())
                .disabled(library.saving)
            } else {
                Button("أضف صور") { showPhotos = true }.buttonStyle(PrimaryButton())
            }
        }
        .frame(maxWidth: 520)
        .padding(16)
        .frame(maxWidth: .infinity)
        .background(.bar)
    }

    @ToolbarContentBuilder private var toolbar: some ToolbarContent {
        if !library.items.isEmpty {
            ToolbarItem(placement: .navigationBarLeading) {
                Button { library.clear() } label: { Image(systemName: "trash") }
                    .accessibilityLabel("امسح القائمة")
                    .disabled(library.running)
            }
            ToolbarItem(placement: .navigationBarTrailing) {
                Menu {
                    Button { showPhotos = true } label: { Label("من الصور", systemImage: "photo") }
                    Button { showFiles = true } label: { Label("من الملفات", systemImage: "folder") }
                } label: { Image(systemName: "plus") }
                    .accessibilityLabel("أضف صور")
            }
        }
    }

    @ViewBuilder private var notice: some View {
        if let text = library.notice {
            Label(text, systemImage: "checkmark")
                .font(.subheadline.weight(.semibold))
                .padding(.horizontal, 18).padding(.vertical, 12)
                .foregroundStyle(Theme.onAccent)
                .background(Theme.accent, in: Capsule())
                .padding(.top, 8)
                .task(id: text) {
                    try? await Task.sleep(nanoseconds: 2_000_000_000)
                    library.notice = nil
                }
        }
    }

    // MARK: Simulator check, left out of the iPhone build

    #if targetEnvironment(simulator)
    private func runDemo() async {
        let args = UserDefaults.standard
        guard args.bool(forKey: "demo") else { return }
        let documents = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        let files = ((try? FileManager.default.contentsOfDirectory(at: documents.appendingPathComponent("demo"),
                                                                   includingPropertiesForKeys: nil)) ?? [])
            .sorted { $0.lastPathComponent < $1.lastPathComponent }
        await library.add(files: files)
        guard args.bool(forKey: "run") else { return }
        let began = Date()
        library.start(args.string(forKey: "mode") == "best" ? .best : .fast)
        while library.running { try? await Task.sleep(nanoseconds: 200_000_000) }
        var log = "seconds \(Date().timeIntervalSince(began))\n"
        for (i, item) in library.items.enumerated() {
            log += "\(files[i].lastPathComponent) \(item.width)x\(item.height) \(item.state)\n"
            if let url = item.result {
                try? FileManager.default.copyItem(at: url, to: documents.appendingPathComponent("out\(i).jpg"))
            }
        }
        if args.bool(forKey: "save") {
            await library.save(library.unsaved)
            log += "saved \(library.items.filter(\.saved).count) alert \(library.alert ?? "none")\n"
        }
        if args.bool(forKey: "open"), let first = library.items.first(where: { $0.result != nil }) { path = [first.id] }
        try? log.write(to: documents.appendingPathComponent("log.txt"), atomically: true, encoding: .utf8)
    }
    #endif
}

private struct Card: View {
    let item: Item

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Color.clear
                .aspectRatio(1, contentMode: .fit)
                .overlay { Image(uiImage: item.thumbnail).resizable().scaledToFill() }
                .clipped()
                .overlay { cover }
            VStack(alignment: .leading, spacing: 3) {
                Text(title).font(.subheadline.weight(.semibold)).foregroundStyle(titleColor)
                Text(detail).font(.caption).foregroundStyle(.secondary).monospacedDigit()
            }
            .lineLimit(2)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(12)
        }
        .background(Theme.card)
        .clipShape(RoundedRectangle(cornerRadius: 16))
        .contentShape(RoundedRectangle(cornerRadius: 16))
        .accessibilityElement(children: .combine)
    }

    @ViewBuilder private var cover: some View {
        if case .running(let value) = item.state {
            ZStack {
                Color.black.opacity(0.55)
                Circle().stroke(Color.white.opacity(0.25), lineWidth: 6).frame(width: 68, height: 68)
                Circle().trim(from: 0, to: value)
                    .stroke(Theme.accent, style: StrokeStyle(lineWidth: 6, lineCap: .round))
                    .rotationEffect(.degrees(-90))
                    .frame(width: 68, height: 68)
                Text("\(Int(value * 100))%").font(.subheadline.bold()).monospacedDigit()
            }
        }
    }

    private var title: String {
        switch item.state {
        case .waiting: return "جاهزة للتكبير"
        case .running: return "جاري التكبير"
        case .done: return item.saved ? "انحفظت" : "صارت 4K"
        case .alreadyLarge: return "أصلًا 4K أو أكبر"
        case .failed: return "ما ضبطت"
        }
    }

    private var titleColor: Color {
        switch item.state {
        case .done: return Theme.accent
        case .failed: return .red
        default: return .primary
        }
    }

    private var detail: String {
        switch item.state {
        case .failed(let reason): return reason
        case .alreadyLarge: return sizeText(item.width, item.height)
        case .done:
            let out = Upscaler.outputSize(width: item.width, height: item.height)
            return sizeText(out.width, out.height)
        default:
            let out = Upscaler.outputSize(width: item.width, height: item.height)
            return "من \(sizeText(item.width, item.height))\nإلى \(sizeText(out.width, out.height))"
        }
    }
}
