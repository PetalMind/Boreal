import AppKit
import SwiftUI
import UniformTypeIdentifiers

struct CustomCoverEditorView: View {
    let title: String
    let sourceLabel: String
    let statusLabel: String
    let onCancel: () -> Void
    let onSave: (Data, Data, ArtworkCrop) -> Void

    @State private var sourceData: Data
    @State private var sourceImage: NSImage?
    @State private var crop: ArtworkCrop
    @State private var dragStartCrop: ArtworkCrop?
    @State private var zoomStart: Double?

    init(
        title: String,
        sourceLabel: String,
        statusLabel: String,
        sourceData: Data,
        initialCrop: ArtworkCrop,
        onCancel: @escaping () -> Void,
        onSave: @escaping (Data, Data, ArtworkCrop) -> Void
    ) {
        self.title = title
        self.sourceLabel = sourceLabel
        self.statusLabel = statusLabel
        self.onCancel = onCancel
        self.onSave = onSave
        _sourceData = State(initialValue: sourceData)
        _sourceImage = State(initialValue: NSImage(data: sourceData))
        _crop = State(initialValue: initialCrop)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 20) {
            HStack {
                VStack(alignment: .leading, spacing: 3) {
                    Text("Change Cover").font(.title2.weight(.semibold))
                    Text(title).font(.callout).foregroundStyle(.secondary)
                }
                Spacer()
                Button(action: onCancel) {
                    Image(systemName: "xmark")
                }
                .buttonStyle(.borderless)
                .keyboardShortcut(.cancelAction)
            }

            HStack(alignment: .top, spacing: 28) {
                VStack(alignment: .leading, spacing: 12) {
                    Text("Crop preview").font(.headline)
                    cropCanvas
                    HStack {
                        Text("Zoom").font(.caption.weight(.semibold))
                        Slider(value: $crop.scale, in: 1...3)
                            .frame(width: 180)
                        Text("\(crop.scale, format: .number.precision(.fractionLength(1)))×")
                            .font(.caption.monospacedDigit())
                            .foregroundStyle(.secondary)
                    }
                    Button("Reset Crop", systemImage: "arrow.counterclockwise") {
                        crop = .centered
                    }
                    .buttonStyle(.borderless)
                }

                VStack(alignment: .leading, spacing: 12) {
                    Text("Library preview").font(.headline)
                    cardPreview
                    Text("The preview uses the same 2:3 cover ratio as the library card.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }

            Divider()

            HStack(spacing: 10) {
                Button("Choose Image…", systemImage: "photo.on.rectangle") {
                    chooseReplacementImage()
                }
                Button("Paste Image", systemImage: "clipboard") {
                    pasteImage()
                }
                Spacer()
                Button("Cancel", action: onCancel)
                    .keyboardShortcut(.cancelAction)
                Button("Save", action: save)
                    .buttonStyle(.borderedProminent)
                    .keyboardShortcut(.defaultAction)
                    .disabled(sourceImage == nil)
            }
        }
        .padding(24)
        .frame(minWidth: 700, minHeight: 560)
        .onPasteCommand(of: [UTType.image]) { _ in
            pasteImage()
        }
    }

    private var cropCanvas: some View {
        GeometryReader { geometry in
            ZStack {
                Color.black
                if let sourceImage {
                    Image(nsImage: sourceImage)
                        .resizable()
                        .scaledToFill()
                        .scaleEffect(crop.scale)
                        .offset(
                            x: crop.offsetX * geometry.size.width * 0.5,
                            y: crop.offsetY * geometry.size.height * 0.5
                        )
                } else {
                    ContentUnavailableView("Image unavailable", systemImage: "photo")
                }
            }
            .frame(width: geometry.size.width, height: geometry.size.height)
            .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .stroke(Color.accentColor.opacity(0.8), lineWidth: 2)
            }
            .contentShape(Rectangle())
            .gesture(dragGesture)
            .simultaneousGesture(zoomGesture)
        }
        .frame(width: 280, height: 420)
    }

    private var dragGesture: some Gesture {
        DragGesture()
            .onChanged { value in
                if dragStartCrop == nil { dragStartCrop = crop }
                guard let start = dragStartCrop else { return }
                let nextX = start.offsetX + value.translation.width / 140
                let nextY = start.offsetY + value.translation.height / 210
                crop.offsetX = min(1, max(-1, nextX))
                crop.offsetY = min(1, max(-1, nextY))
            }
            .onEnded { _ in
                dragStartCrop = nil
            }
    }

    private var zoomGesture: some Gesture {
        MagnificationGesture()
            .onChanged { value in
                if zoomStart == nil { zoomStart = crop.scale }
                crop.scale = min(3, max(1, (zoomStart ?? 1) * value))
            }
            .onEnded { _ in
                zoomStart = nil
            }
    }

    private var cardPreview: some View {
        ZStack(alignment: .bottomLeading) {
            if let image = croppedImage() {
                Image(nsImage: image)
                    .resizable()
                    .scaledToFill()
            } else {
                LinearGradient(colors: [.indigo, .cyan.opacity(0.65)], startPoint: .topLeading, endPoint: .bottomTrailing)
            }
            LinearGradient(colors: [.clear, .black.opacity(0.9)], startPoint: .top, endPoint: .bottom)
            VStack(alignment: .leading, spacing: 4) {
                Text(title).font(.headline.weight(.bold)).lineLimit(1)
                Text(sourceLabel).font(.caption).foregroundStyle(.white.opacity(0.8))
                Text(statusLabel).font(.caption2).foregroundStyle(.white.opacity(0.75))
            }
            .foregroundStyle(.white)
            .padding(14)
        }
        .frame(width: 220, height: 330)
        .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay { RoundedRectangle(cornerRadius: 14, style: .continuous).stroke(.white.opacity(0.2)) }
    }

    private func chooseReplacementImage() {
        let panel = NSOpenPanel()
        panel.title = "Choose Image"
        panel.allowedContentTypes = [.image]
        panel.allowsMultipleSelection = false
        panel.canChooseDirectories = false
        guard panel.runModal() == .OK, let url = panel.url else { return }
        let hasSecurityScope = url.startAccessingSecurityScopedResource()
        defer { if hasSecurityScope { url.stopAccessingSecurityScopedResource() } }
        guard let data = try? Data(contentsOf: url), let image = NSImage(data: data) else { return }
        sourceData = data
        sourceImage = image
        crop = .centered
    }

    private func pasteImage() {
        guard let image = NSImage(pasteboard: NSPasteboard.general), let data = image.tiffRepresentation else { return }
        sourceData = data
        sourceImage = image
        crop = .centered
    }

    private func save() {
        guard let renderedData = renderedImageData() else { return }
        onSave(sourceData, renderedData, crop)
    }

    private func croppedImage() -> NSImage? {
        guard let sourceImage,
              let sourceCGImage = sourceImage.cgImage(forProposedRect: nil, context: nil, hints: nil) else { return nil }
        let sourceWidth = CGFloat(sourceCGImage.width)
        let sourceHeight = CGFloat(sourceCGImage.height)
        let targetAspect: CGFloat = 2 / 3
        let baseWidth = min(sourceWidth, sourceHeight * targetAspect)
        let baseHeight = baseWidth / targetAspect
        let cropWidth = baseWidth / min(3, max(1, crop.scale))
        let cropHeight = baseHeight / min(3, max(1, crop.scale))
        let availableX = max(0, sourceWidth - cropWidth)
        let availableY = max(0, sourceHeight - cropHeight)
        let originX = (availableX / 2) - crop.offsetX * (availableX / 2)
        let originY = (availableY / 2) - crop.offsetY * (availableY / 2)
        let imageBounds = CGRect(x: 0, y: 0, width: sourceWidth, height: sourceHeight)
        let rect = CGRect(x: originX, y: originY, width: cropWidth, height: cropHeight)
            .integral
            .intersection(imageBounds)
        guard rect.width > 0, rect.height > 0 else { return nil }
        guard let cropped = sourceCGImage.cropping(to: rect) else { return nil }
        return NSImage(cgImage: cropped, size: NSSize(width: 600, height: 900))
    }

    private func renderedImageData() -> Data? {
        guard let image = croppedImage(),
              let bitmap = NSBitmapImageRep(
                  bitmapDataPlanes: nil,
                  pixelsWide: 600,
                  pixelsHigh: 900,
                  bitsPerSample: 8,
                  samplesPerPixel: 4,
                  hasAlpha: true,
                  isPlanar: false,
                  colorSpaceName: .deviceRGB,
                  bitmapFormat: [],
                  bytesPerRow: 0,
                  bitsPerPixel: 0
              ),
              let context = NSGraphicsContext(bitmapImageRep: bitmap) else { return nil }
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = context
        image.draw(
            in: NSRect(x: 0, y: 0, width: 600, height: 900),
            from: .zero,
            operation: .copy,
            fraction: 1
        )
        context.flushGraphics()
        NSGraphicsContext.restoreGraphicsState()
        return bitmap.representation(using: .png, properties: [:])
    }
}
