import CoreImage
import CoreImage.CIFilterBuiltins
import SwiftUI
#if os(iOS)
import Vision
import VisionKit
#endif

/// The pairing link (koda-cloud pairing.md, "Starting") as a QR code's grid of modules rather
/// than a picture, so pairing can draw, and move, every square of it on its own.
nonisolated struct PairingQR: Equatable, Sendable {
    let side: Int
    /// Row by row from the top left; true is a dark module.
    let modules: [Bool]

    func isDark(_ column: Int, _ row: Int) -> Bool { modules[row * side + column] }

    /// The three 7 × 7 finder patterns, which pairing draws as shapes of their own.
    func isFinder(_ column: Int, _ row: Int) -> Bool {
        (column < 7 && row < 7) || (column >= side - 7 && row < 7) || (column < 7 && row >= side - 7)
    }

    init?(link: String) {
        let filter = CIFilter.qrCodeGenerator()
        filter.message = Data(link.utf8)
        filter.correctionLevel = "M"
        guard let output = filter.outputImage,
              let image = CIContext().createCGImage(output, from: output.extent) else { return nil }
        let width = image.width, height = image.height
        var buffer = [UInt8](repeating: 255, count: width * height)
        let drawn = buffer.withUnsafeMutableBytes { bytes -> Bool in
            guard let context = CGContext(data: bytes.baseAddress, width: width, height: height, bitsPerComponent: 8,
                                          bytesPerRow: width, space: CGColorSpaceCreateDeviceGray(),
                                          bitmapInfo: CGImageAlphaInfo.none.rawValue) else { return false }
            context.interpolationQuality = .none
            context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
            return true
        }
        guard drawn else { return nil }
        let pixels = buffer
        func dark(_ x: Int, _ y: Int) -> Bool { pixels[y * width + x] < 128 }

        // The generator adds a quiet zone and may scale its modules: the code runs from the
        // first dark pixel to the last, and the top-left finder's top edge is seven modules long.
        var minX = width, minY = height, maxX = -1, maxY = -1
        for y in 0..<height {
            for x in 0..<width where dark(x, y) {
                minX = min(minX, x); maxX = max(maxX, x)
                minY = min(minY, y); maxY = max(maxY, y)
            }
        }
        guard maxX >= minX, maxY >= minY else { return nil }
        var run = 0
        while minX + run <= maxX, dark(minX + run, minY) { run += 1 }
        let scale = max(1, run / 7)
        let side = (maxX - minX + 1) / scale
        guard side >= 21 else { return nil }

        var modules = [Bool](repeating: false, count: side * side)
        for row in 0..<side {
            for column in 0..<side {
                modules[row * side + column] = dark(minX + column * scale + scale / 2, minY + row * scale + scale / 2)
            }
        }
        // A bitmap can come out bottom row first; then the top-right finder isn't there, and
        // drawing it so would mirror the code.
        if !(side - 7..<side).allSatisfy({ modules[$0] }) {
            var flipped = modules
            for row in 0..<side {
                for column in 0..<side { flipped[row * side + column] = modules[(side - 1 - row) * side + column] }
            }
            modules = flipped
        }
        self.side = side
        self.modules = modules
    }
}

#if os(iOS)
/// The camera, looking for a QR code Koda made: a pairing's, a friend's invite or a safety code
/// (`accepts`). `found` is called once, with its text and its four corners in window coordinates,
/// so the viewfinder can close on the code it read.
struct PairingScanner: UIViewControllerRepresentable {
    var accepts: (String) -> Bool = { $0.hasPrefix("koda-cloud://pair?") }
    let found: (String, [CGPoint]) -> Void

    static var isSupported: Bool { DataScannerViewController.isSupported }
    /// Also false once the listener said no to the camera.
    static var isAvailable: Bool { DataScannerViewController.isSupported && DataScannerViewController.isAvailable }

    func makeUIViewController(context: Context) -> DataScannerViewController {
        // Koda draws its own viewfinder over the camera, so the system's highlight stays off.
        let scanner = DataScannerViewController(recognizedDataTypes: [.barcode(symbologies: [.qr])],
                                                qualityLevel: .balanced, recognizesMultipleItems: false,
                                                isHighFrameRateTrackingEnabled: false, isHighlightingEnabled: false)
        scanner.delegate = context.coordinator
        try? scanner.startScanning()
        return scanner
    }

    func updateUIViewController(_ scanner: DataScannerViewController, context: Context) {
        if !scanner.isScanning, !context.coordinator.done { try? scanner.startScanning() }
    }

    static func dismantleUIViewController(_ scanner: DataScannerViewController, coordinator: Coordinator) {
        scanner.stopScanning()
    }

    func makeCoordinator() -> Coordinator { Coordinator(accepts: accepts, found: found) }

    final class Coordinator: NSObject, DataScannerViewControllerDelegate {
        let accepts: (String) -> Bool
        let found: (String, [CGPoint]) -> Void
        private(set) var done = false

        init(accepts: @escaping (String) -> Bool, found: @escaping (String, [CGPoint]) -> Void) {
            self.accepts = accepts
            self.found = found
        }

        func dataScanner(_ scanner: DataScannerViewController, didAdd items: [RecognizedItem], allItems: [RecognizedItem]) {
            for item in items {
                guard !done, case .barcode(let code) = item, let text = code.payloadStringValue,
                      accepts(text) else { continue }
                done = true
                scanner.stopScanning()
                let bounds = code.bounds
                let corners = [bounds.topLeft, bounds.topRight, bounds.bottomRight, bounds.bottomLeft]
                    .map { scanner.view.convert($0, to: nil) }
                found(text, corners)
            }
        }
    }
}
#endif
