import Foundation
import PDFKit
import Vision
import os

extension TextReader {
    /// Each conversion owns its request so that cancelling one cat never interrupts another.
    static var system: TextReader {
        let scan = Recognition()
        return TextReader(linesInImage: { try scan.recognize(PDFProduct.image($0)) },
                          textInPDF: scan.textInPDF, cancel: scan.cancel)
    }
}

private final class Recognition: Sendable {
    private let active = OSAllocatedUnfairLock<VNRecognizeTextRequest?>(uncheckedState: nil)

    func cancel() {
        active.withLockUnchecked { $0?.cancel() }
    }

    func textInPDF(_ data: Data) throws -> String {
        let pdf = try PDFProduct.open(data, merging: false)
        guard let document = PDFDocument(data: data), document.allowsCopying, !document.isLocked else {
            throw FormOmission.locked
        }
        var pages: [String] = []
        var remaining = FormBudget.textLimit
        for number in 1...pdf.numberOfPages {
            try Task.checkCancellation()
            let text = try autoreleasepool { () throws -> String in
                guard let page = document.page(at: number - 1) else { throw FormOmission.damaged }
                if let text = page.string, text.contains(where: { !$0.isWhitespace }) { return text }
                guard let scan = pdf.page(at: number)?.image(maximum: 2400) else { throw FormOmission.damaged }
                return try recognize(scan).joined(separator: "\n")
            }
            guard text.utf8.count <= remaining else { throw FormOmission.tooLarge }
            remaining -= text.utf8.count
            if !text.isEmpty { pages.append(text) }
        }
        return pages.joined(separator: "\n\n")
    }

    func recognize(_ image: CGImage) throws -> [String] {
        try Task.checkCancellation()
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .accurate
        request.recognitionLanguages = ["ja-JP", "en-US"]
        request.usesLanguageCorrection = true
        active.withLockUnchecked { $0 = request }
        defer { active.withLockUnchecked { $0 = nil } }
        try Task.checkCancellation()
        try VNImageRequestHandler(cgImage: image).perform([request])
        return request.results?.compactMap { $0.topCandidates(1).first?.string } ?? []
    }
}
