import CoreTransferable
import SwiftUI
import UIKit
import UniformTypeIdentifiers

/// PNG payload for `ShareLink` (Save Image to Photos, WeChat, AirDrop…). Wrapping plain `Data`
/// keeps the transfer representation `Sendable` without passing `UIImage` across concurrency domains.
struct ExportedReportPNG: Transferable, Sendable {
    let data: Data

    static var transferRepresentation: some TransferRepresentation {
        DataRepresentation(exportedContentType: .png) { png in png.data }
            .suggestedFileName("LabForge-科研战报.png")
    }
}

/// Renders `IOSReportCardContent` at 2× (1080 × 1440 PNG) with SwiftUI `ImageRenderer`.
@MainActor
enum IOSReportCardExporter {

    struct RenderedReport {
        let png: ExportedReportPNG
        let preview: UIImage
    }

    static func render(snapshot: IOSReportCardSnapshot, variant: IOSReportCardVariant) -> RenderedReport? {
        let card = IOSReportCardContent(snapshot: snapshot, variant: variant)
            .environment(\.colorScheme, variant == .dark ? .dark : .light)
        let renderer = ImageRenderer(content: card)
        renderer.scale = 2.0
        renderer.proposedSize = ProposedViewSize(width: IOSReportCardContent.size.width,
                                                 height: IOSReportCardContent.size.height)
        renderer.isOpaque = true
        guard let image = renderer.uiImage, let data = image.pngData() else { return nil }
        return RenderedReport(png: ExportedReportPNG(data: data), preview: image)
    }

    /// `LabForge-战报-YYYY-MM-DD.png`
    static func defaultFileName(for date: Date) -> String {
        let c = Calendar.current.dateComponents([.year, .month, .day], from: date)
        return String(format: "LabForge-战报-%04d-%02d-%02d.png", c.year ?? 0, c.month ?? 0, c.day ?? 0)
    }
}

// MARK: - Backup documents (`.fileExporter`)

/// JSON backup (`records.json` format).
struct IOSJSONBackupDocument: FileDocument, Sendable {
    static var readableContentTypes: [UTType] { [.json] }

    var data: Data

    init(data: Data) {
        self.data = data
    }

    init(configuration: ReadConfiguration) throws {
        guard let contents = configuration.file.regularFileContents else {
            throw CocoaError(.fileReadCorruptFile)
        }
        data = contents
    }

    func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper {
        FileWrapper(regularFileWithContents: data)
    }
}

/// UTF-8 (BOM) CSV of every session.
struct IOSCSVDocument: FileDocument, Sendable {
    static var readableContentTypes: [UTType] { [.commaSeparatedText] }

    var data: Data

    init(data: Data) {
        self.data = data
    }

    init(configuration: ReadConfiguration) throws {
        guard let contents = configuration.file.regularFileContents else {
            throw CocoaError(.fileReadCorruptFile)
        }
        data = contents
    }

    func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper {
        FileWrapper(regularFileWithContents: data)
    }
}
