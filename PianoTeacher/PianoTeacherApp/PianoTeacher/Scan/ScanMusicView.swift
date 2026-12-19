import PDFKit
import PhotosUI
import PianoLessons
import SwiftUI
import UniformTypeIdentifiers
import VisionKit

/// Scan music: photograph the pages a teacher handed out. The iPad reads
/// them, then the fix-up screen shows what it read next to the photo so
/// any wrong note can be tapped and fixed before saving.
struct ScanMusicView: View {
    /// Screenshot runs open straight into the fix-up screen with a sample.
    nonisolated(unsafe) static var smokeSample = false
    @Binding var path: [Route]
    @Environment(PlayerState.self) private var player
    @State private var pages: [UIImage] = []
    @State private var camera = false
    @State private var picked: [PhotosPickerItem] = []
    @State private var choosingPDF = false
    @State private var reading = false
    @State private var score: SheetScore?
    @State private var confidence = 1.0
    @State private var error: String?

    var body: some View {
        Group {
            if let score {
                SheetFixUpView(path: $path, pages: pages, score: score, confidence: confidence) { self.score = nil; pages = [] }
            } else {
                start
            }
        }
        .screenBackground(player.tint)
        .navigationTitle("Scan music")
        .fullScreenCover(isPresented: $camera) {
            DocumentCamera { images in
                camera = false
                if !images.isEmpty { read(images, flatten: false) }
            }
            .ignoresSafeArea()
        }
        .onAppear {
            guard Self.smokeSample, score == nil else { return }
            Self.smokeSample = false
            pages = [Self.samplePhoto()]
            confidence = 0.8
            score = SheetScore(title: "Little March", tempo: 96, timeSignature: [4, 4], keySignature: 0, measures: [
                .init(right: [.init(notes: ["E4"], duration: .quarter, fingers: [3]), .init(notes: ["D4"], duration: .quarter),
                              .init(notes: ["C4"], duration: .half)],
                      left: [.init(notes: ["C3", "G3"], duration: .whole)]),
                .init(right: [.init(notes: ["G4"], duration: .quarter), .init(notes: ["G4"], duration: .quarter),
                              .init(notes: ["E4"], duration: .quarter), .init(notes: ["C4"], duration: .quarter)],
                      left: [.init(notes: ["G2"], duration: .half), .init(notes: ["C3"], duration: .half)]),
                .init(right: [.init(notes: ["D4", "F4"], duration: .half, dotted: true)],
                      left: [.init(notes: ["G2"], duration: .whole)]),
            ])
        }
        .onChange(of: picked) { _, items in
            guard !items.isEmpty else { return }
            Task {
                var images: [UIImage] = []
                for item in items {
                    if let data = try? await item.loadTransferable(type: Data.self), let image = UIImage(data: data) {
                        images.append(image)
                    }
                }
                picked = []
                if !images.isEmpty { read(images, flatten: true) }
            }
        }
        .fileImporter(isPresented: $choosingPDF, allowedContentTypes: [.pdf]) { result in
            guard case .success(let url) = result else { return }
            let images = Self.pages(ofPDF: url)
            if images.isEmpty {
                error = "That PDF didn't open. Try saving it again, or take photos of the pages instead."
            } else {
                // PDF pages are already flat and straight: no flattening needed.
                read(images, flatten: false)
            }
        }
        .alert("Couldn't read that", isPresented: Binding(get: { error != nil }, set: { if !$0 { error = nil } })) {
            Button("OK") { error = nil }
        } message: {
            Text(error ?? "")
        }
    }

    private var start: some View {
        HStack(alignment: .top, spacing: 30) {
            VStack(spacing: 18) {
                Pip(mood: reading ? .thinking : .talking, size: 140)
                SpeechBubble(text: reading
                             ? "Reading your music… this takes a few seconds."
                             : "Show me the music from your teacher! Lay the page flat in good light, and I'll turn it into a lesson.")
                    .font(.title3)
                Spacer(minLength: 0)
            }
            .frame(width: 380)

            VStack(alignment: .leading, spacing: 18) {
                Text("Scan your sheet music").font(.display(34))
                if reading {
                    ProgressView().controlSize(.extraLarge).frame(maxWidth: .infinity, minHeight: 200)
                } else {
                    if VNDocumentCameraViewController.isSupported {
                        Button { camera = true } label: {
                            Label("Take photos of the pages", systemImage: "camera.viewfinder").font(.title2.bold()).frame(maxWidth: .infinity)
                        }
                        .glassButton(prominent: true, tint: player.tint)
                        .controlSize(.extraLarge)
                        .voiceButton("Take photos") { camera = true }
                    }
                    PhotosPicker(selection: $picked, maxSelectionCount: 8, matching: .images) {
                        Label("Choose photos I already took", systemImage: "photo.on.rectangle").font(.title3.bold()).frame(maxWidth: .infinity)
                    }
                    .glassButton(tint: .purple)
                    .controlSize(.large)
                    Button { choosingPDF = true } label: {
                        Label("Open a PDF from my teacher", systemImage: "doc.richtext").font(.title3.bold()).frame(maxWidth: .infinity)
                    }
                    .glassButton(tint: .indigo)
                    .controlSize(.large)
                    .voiceButton("Open a PDF") { choosingPDF = true }
                    tips
                }
                Spacer(minLength: 0)
            }
        }
        .padding(28)
    }

    private static func samplePhoto() -> UIImage {
        UIGraphicsImageRenderer(size: CGSize(width: 850, height: 1100)).image { ctx in
            UIColor(white: 0.96, alpha: 1).setFill()
            ctx.fill(CGRect(x: 0, y: 0, width: 850, height: 1100))
            UIColor.darkGray.setStroke()
            for system in 0..<4 {
                for line in 0..<5 {
                    let y = 200 + CGFloat(system) * 220 + CGFloat(line) * 14
                    ctx.cgContext.move(to: CGPoint(x: 60, y: y)); ctx.cgContext.addLine(to: CGPoint(x: 790, y: y))
                }
            }
            ctx.cgContext.strokePath()
            ("Little March" as NSString).draw(at: CGPoint(x: 330, y: 80), withAttributes: [.font: UIFont.boldSystemFont(ofSize: 36)])
        }
    }

    private var tips: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("For the best result").font(.headline)
            tip("sun.max", "Bright, even light with no shadow across the page.")
            tip("rectangle.portrait", "The whole page in the photo, as flat and straight as you can.")
            tip("music.note", "Printed music reads best. Pencil marks are fine. A PDF reads best of all.")
            tip("wand.and.stars", "You'll check every note before it's saved. Hard pages can be sent to Claude to read.")
        }
        .font(.subheadline)
        .padding(18)
        .glassPanel(cornerRadius: 24)
    }

    private func tip(_ icon: String, _ text: String) -> some View {
        Label { Text(text) } icon: { Image(systemName: icon).foregroundStyle(player.tint) }
    }

    /// Draws each page of a PDF (up to 8) as a crisp white image, the same
    /// size a good photo would be, for the sheet reader.
    static func pages(ofPDF url: URL) -> [UIImage] {
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        guard let document = PDFDocument(url: url) else { return [] }
        var images: [UIImage] = []
        for i in 0..<min(document.pageCount, 8) {
            guard let page = document.page(at: i) else { continue }
            let bounds = page.bounds(for: .mediaBox)
            guard bounds.width > 0 else { continue }
            let scale = 2400 / bounds.width
            let size = CGSize(width: bounds.width * scale, height: bounds.height * scale)
            let format = UIGraphicsImageRendererFormat()
            format.scale = 1
            let image = UIGraphicsImageRenderer(size: size, format: format).image { context in
                UIColor.white.setFill()
                context.fill(CGRect(origin: .zero, size: size))
                let cg = context.cgContext
                // PDF space is upside down compared with UIKit.
                cg.translateBy(x: 0, y: size.height)
                cg.scaleBy(x: scale, y: -scale)
                cg.translateBy(x: -bounds.minX, y: -bounds.minY)
                page.draw(with: .mediaBox, to: cg)
            }
            images.append(image)
        }
        return images
    }

    private func read(_ images: [UIImage], flatten: Bool) {
        reading = true
        Task {
            var ready: [UIImage] = []
            for image in images { ready.append(flatten ? await SheetImage.flatten(image) : SheetImage.upright(image)) }
            pages = ready
            do {
                let outcome = try await SheetReading.onDevice(ready)
                confidence = outcome.confidence
                score = outcome.score
            } catch {
                // Nothing readable on the iPad: still open the fix-up screen
                // with an empty bar, so Claude (or the grown-up) can take over.
                confidence = 0
                score = SheetScore(title: "", tempo: 90, timeSignature: [4, 4], keySignature: 0,
                                   measures: [.init(right: [.init(notes: [], duration: .whole)])])
            }
            reading = false
        }
    }
}

/// The system's document camera: finds the page edges and flattens each page.
private struct DocumentCamera: UIViewControllerRepresentable {
    let done: ([UIImage]) -> Void

    func makeUIViewController(context: Context) -> VNDocumentCameraViewController {
        let controller = VNDocumentCameraViewController()
        controller.delegate = context.coordinator
        return controller
    }

    func updateUIViewController(_ controller: VNDocumentCameraViewController, context: Context) {}

    func makeCoordinator() -> Coordinator { Coordinator(done: done) }

    final class Coordinator: NSObject, VNDocumentCameraViewControllerDelegate {
        let done: ([UIImage]) -> Void
        init(done: @escaping ([UIImage]) -> Void) { self.done = done }

        func documentCameraViewController(_ controller: VNDocumentCameraViewController, didFinishWith scan: VNDocumentCameraScan) {
            done((0..<scan.pageCount).map { scan.imageOfPage(at: $0) })
        }

        func documentCameraViewControllerDidCancel(_ controller: VNDocumentCameraViewController) { done([]) }

        func documentCameraViewController(_ controller: VNDocumentCameraViewController, didFailWithError error: Error) { done([]) }
    }
}
