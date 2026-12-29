import SwiftUI

struct DetailView: View {
    @EnvironmentObject private var library: Library
    let id: UUID
    @State private var before: UIImage?
    @State private var after: UIImage?

    private var item: Item? { library.items.first { $0.id == id } }

    var body: some View {
        VStack(spacing: 0) {
            if let before, let after {
                CompareView(before: before, after: after, zooms: true)
            } else {
                ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            if let item, let url = item.result {
                HStack(spacing: 12) {
                    Button(item.saved ? "انحفظت" : "احفظ في الصور") { Task { await library.save([item]) } }
                        .buttonStyle(PrimaryButton())
                        .disabled(item.saved || library.saving)
                    ShareLink(item: url) { Text("مشاركة") }.buttonStyle(PrimaryButton(quiet: true))
                }
                .frame(maxWidth: 520)
                .padding(16)
            }
        }
        .background(Theme.background.ignoresSafeArea())
        .navigationTitle("قبل وبعد")
        .navigationBarTitleDisplayMode(.inline)
        .task {
            guard let item, let result = item.result else { return }
            let loaded = await Task.detached(priority: .userInitiated) {
                (ImageFile.decode(item.url, maxSide: Upscaler.targetLongSide),
                 ImageFile.decode(result, maxSide: Upscaler.targetLongSide))
            }.value
            if let a = loaded.0, let b = loaded.1 {
                before = UIImage(cgImage: a)
                after = UIImage(cgImage: b)
            }
        }
    }
}

/// Drag the handle to compare. Pinch or double tap to zoom, drag the picture to move it.
struct CompareView: View {
    let before: UIImage
    let after: UIImage
    let zooms: Bool

    @State private var split: CGFloat = 0.5
    @State private var scale: CGFloat = 1
    @State private var startScale: CGFloat = 1
    @State private var offset: CGSize = .zero
    @State private var startOffset: CGSize = .zero

    var body: some View {
        GeometryReader { geo in
            let size = geo.size
            let x = min(max(size.width * split, 0), size.width)
            ZStack(alignment: .topLeading) {
                picture(after, size)
                picture(before, size)
                    .mask(alignment: .leading) { Rectangle().frame(width: x) }
                label("قبل").padding(12).opacity(split > 0.2 ? 1 : 0)
                label("بعد").padding(12)
                    .frame(maxWidth: .infinity, alignment: .trailing)
                    .opacity(split < 0.8 ? 1 : 0)
                handle(size).position(x: x, y: size.height / 2)
            }
            .contentShape(Rectangle())
            .clipped()
            .coordinateSpace(name: "compare")
            .gesture(move(size), including: zooms && scale > 1 ? .all : .subviews)
            .simultaneousGesture(pinch(size), including: zooms ? .all : .subviews)
            .onTapGesture(count: 2) {
                guard zooms else { return }
                withAnimation(.easeOut(duration: 0.25)) {
                    scale = scale > 1 ? 1 : 4
                    offset = .zero
                }
                startScale = scale
                startOffset = .zero
            }
        }
        .environment(\.layoutDirection, .leftToRight)
    }

    private func picture(_ image: UIImage, _ size: CGSize) -> some View {
        Image(uiImage: image)
            .resizable()
            .aspectRatio(after.size, contentMode: .fit)
            .frame(width: size.width, height: size.height)
            .scaleEffect(scale)
            .offset(offset)
    }

    private func label(_ text: String) -> some View {
        Text(text)
            .font(.footnote.weight(.semibold))
            .padding(.horizontal, 10).padding(.vertical, 5)
            .foregroundStyle(.white)
            .background(Color.black.opacity(0.6), in: Capsule())
            .allowsHitTesting(false)
    }

    private func handle(_ size: CGSize) -> some View {
        ZStack {
            Rectangle().fill(Color.white).frame(width: 2)
            Image(systemName: "chevron.left.chevron.right")
                .font(.subheadline.bold())
                .foregroundStyle(Theme.onAccent)
                .frame(width: 42, height: 42)
                .background(Theme.accent, in: Circle())
        }
        .frame(width: 56, height: size.height)
        .contentShape(Rectangle())
        .highPriorityGesture(
            DragGesture(minimumDistance: 1, coordinateSpace: .named("compare")).onChanged { value in
                split = min(max(value.location.x / size.width, 0), 1)
            }
        )
        .accessibilityElement()
        .accessibilityLabel("مقارنة قبل وبعد")
        .accessibilityValue("\(Int(split * 100))%")
        .accessibilityAdjustableAction { split = min(max(split + ($0 == .increment ? 0.1 : -0.1), 0), 1) }
    }

    private func move(_ size: CGSize) -> some Gesture {
        DragGesture()
            .onChanged { value in
                offset = limited(CGSize(width: startOffset.width + value.translation.width,
                                        height: startOffset.height + value.translation.height), size)
            }
            .onEnded { _ in startOffset = offset }
    }

    private func pinch(_ size: CGSize) -> some Gesture {
        MagnificationGesture()
            .onChanged { value in
                scale = min(max(startScale * value, 1), 12)
                offset = limited(offset, size)
            }
            .onEnded { _ in
                startScale = scale
                startOffset = offset
            }
    }

    private func limited(_ o: CGSize, _ size: CGSize) -> CGSize {
        let mx = size.width * (scale - 1) / 2, my = size.height * (scale - 1) / 2
        return CGSize(width: min(max(o.width, -mx), mx), height: min(max(o.height, -my), my))
    }
}
