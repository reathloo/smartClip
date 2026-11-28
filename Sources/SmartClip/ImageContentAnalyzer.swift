import Foundation
import Vision

struct ImageAnalysisResult: Equatable, Sendable {
    let qrPayloads: [String]
    let recognizedText: String?

    var derivedTexts: [String] {
        var seen = Set<String>()
        return (qrPayloads + [recognizedText].compactMap { $0 })
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty && seen.insert($0).inserted }
    }
}

enum ImageContentAnalyzer {
    static func analyze(_ imageData: Data, detectQRCodes: Bool, recognizeText: Bool) throws -> ImageAnalysisResult {
        guard detectQRCodes || recognizeText else {
            return ImageAnalysisResult(qrPayloads: [], recognizedText: nil)
        }

        let barcodeRequest = detectQRCodes ? VNDetectBarcodesRequest() : nil
        barcodeRequest?.symbologies = [.qr]

        let textRequest = recognizeText ? VNRecognizeTextRequest() : nil
        textRequest?.recognitionLevel = .accurate
        textRequest?.usesLanguageCorrection = true

        let requests: [VNRequest] = [barcodeRequest, textRequest].compactMap { $0 }
        try VNImageRequestHandler(data: imageData, options: [:]).perform(requests)

        let qrPayloads = barcodeRequest?.results?.compactMap(\.payloadStringValue) ?? []
        let lines = textRequest?.results?.compactMap { $0.topCandidates(1).first?.string } ?? []
        let recognizedText = lines.isEmpty ? nil : lines.joined(separator: "\n")
        return ImageAnalysisResult(qrPayloads: qrPayloads, recognizedText: recognizedText)
    }
}
