import CoreTransferable
import SwiftUI

/// A piece in several pictures, to swipe through, with dots that show how far you are.
struct SlidesView: View {
    @EnvironmentObject private var works: WorksStore
    let block: Block
    @State private var shown: Int? = 0

    private var count: Int { block.pictures.count }
    private var current: Int { min(shown ?? 0, count - 1) }

    var body: some View {
        VStack(spacing: 8) {
            ScrollView(.horizontal) {
                LazyHStack(spacing: 0) {
                    ForEach(0..<count, id: \.self) { index in
                        slide(index).containerRelativeFrame(.horizontal)
                    }
                }
                .scrollTargetLayout()
            }
            .scrollTargetBehavior(.paging)
            .scrollPosition(id: $shown)
            .scrollIndicators(.hidden)
            // Every slide has the shape of the first.
            .aspectRatio(SVGCheck.aspect(block.pictures[0]), contentMode: .fit)
            .clipShape(RoundedRectangle(cornerRadius: 10))
            .overlay(alignment: .topTrailing) {
                Text("\(current + 1)/\(count)").font(.caption.weight(.semibold)).monospacedDigit().foregroundStyle(.white)
                    .padding(.horizontal, 10).padding(.vertical, 5).background(.black.opacity(0.55), in: Capsule())
                    .padding(10).accessibilityHidden(true)
            }
            HStack(spacing: 6) {
                ForEach(0..<count, id: \.self) { index in
                    Circle().fill(index == current ? AnyShapeStyle(Color.accentColor) : AnyShapeStyle(.quaternary)).frame(width: 7, height: 7)
                }
            }
            .frame(maxWidth: .infinity)
            .animation(.easeOut(duration: 0.15), value: current)
            .accessibilityHidden(true)
        }
        // The next one is ready before the swipe.
        .task(id: "\(block.updatedAt.timeIntervalSince1970)-\(current)") {
            await works.drawSlide(current, of: block)
            await works.drawSlide(current + 1, of: block)
        }
    }

    private func slide(_ index: Int) -> some View {
        Group {
            if let image = works.slide(index, of: block) {
                Image(uiImage: image).resizable().scaledToFit()
            } else {
                Rectangle().fill(.quaternary).overlay { ProgressView() }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Slide \(index + 1) of \(count). \(SVGCheck.words(block.pictures[index]))")
        .accessibilityAddTraits(.isImage)
    }
}

/// One slide as a picture file, drawn when it is shared, so that other apps get the whole series.
struct SlideFile: Transferable, Identifiable {
    let number: Int
    let name: String
    let svg: String
    /// Its piece in the commons, where painted pictures come from that are not here yet.
    var piece: String? = nil
    var id: Int { number }

    static func all(of b: Block) -> [SlideFile] {
        let name = VoiceClipStore.fileName(b.title.isEmpty ? "Slide" : b.title)
        return b.pictures.enumerated().map { SlideFile(number: $0 + 1, name: name, svg: $1, piece: b.commonsID) }
    }

    static var transferRepresentation: some TransferRepresentation {
        FileRepresentation(exportedContentType: .png) { slide in
            if let piece = slide.piece { await MadeFiles.fetch(for: slide.svg, piece: piece) }
            guard let data = await SVGRaster.render(slide.svg)?.pngData() else { throw CocoaError(.fileWriteUnknown) }
            let folder = FileManager.default.temporaryDirectory.appendingPathComponent("slides-" + UUID().uuidString, isDirectory: true)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            // Numbered, so that they stay in order wherever they are saved.
            let file = folder.appendingPathComponent("\(slide.name) \(slide.number).png")
            try data.write(to: file)
            return SentTransferredFile(file)
        }
    }
}
