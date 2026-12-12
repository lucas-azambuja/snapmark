// Snapmark — https://github.com/lucas-azambuja/snapmark — MIT License
import Cocoa
import Vision

// MARK: - Text recognition (OCR) with Vision

enum TextRecognizer {
    /// Recognizes the text in an image, line by line in reading order. Calls back on the main queue.
    ///
    /// Tries the accurate model first. On some Macs it fails inside the system's ML runtime
    /// (an "e5rt" error) or takes a very long time to load, so after an error or a few seconds
    /// it falls back to the fast model, which doesn't depend on it.
    static func recognize(_ image: CGImage, completion: @escaping (String) -> Void) {
        let lock = NSLock()
        var finished = false
        func finish(_ text: String) {
            lock.lock()
            defer { lock.unlock() }
            guard !finished else { return }
            finished = true
            DispatchQueue.main.async { completion(text) }
        }
        func fallback() {
            DispatchQueue.global(qos: .userInitiated).async {
                finish((try? run(image, level: .fast)) ?? "")
            }
        }
        DispatchQueue.global(qos: .userInitiated).async {
            do {
                let text = try run(image, level: .accurate)
                // An empty result from the accurate model is trusted only if it ran fine.
                finish(text)
            } catch {
                fallback()
            }
        }
        DispatchQueue.global().asyncAfter(deadline: .now() + 5) {
            lock.lock()
            let pending = !finished
            lock.unlock()
            if pending { fallback() }
        }
    }

    private static func run(_ image: CGImage, level: VNRequestTextRecognitionLevel) throws -> String {
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = level
        request.usesLanguageCorrection = level == .accurate
        if #available(macOS 13.0, *), level == .accurate { request.automaticallyDetectsLanguage = true }
        // Screenshots often have small UI text.
        request.minimumTextHeight = 0
        try VNImageRequestHandler(cgImage: image, options: [:]).perform([request])
        let lines = (request.results ?? []).compactMap { obs -> (CGRect, String)? in
            guard let text = obs.topCandidates(1).first?.string else { return nil }
            return (obs.boundingBox, text)
        }
        return join(lines)
    }

    /// Orders the recognized lines top to bottom, then left to right. Lines that sit on the same row
    /// (like table cells) are joined with a tab; rows are joined with new lines.
    static func join(_ lines: [(CGRect, String)]) -> String {
        // Vision's coordinates are normalized with the origin at the bottom-left.
        let sorted = lines.sorted { $0.0.midY > $1.0.midY }
        var rows: [[(CGRect, String)]] = []
        for line in sorted {
            if let last = rows.last?.last, abs(last.0.midY - line.0.midY) < min(last.0.height, line.0.height) * 0.5 {
                rows[rows.count - 1].append(line)
            } else {
                rows.append([line])
            }
        }
        // Pieces close together on a row are words of one line (space); far apart, they're columns (tab).
        return rows.map { row -> String in
            let items = row.sorted { $0.0.minX < $1.0.minX }
            var out = items.first?.1 ?? ""
            for (prev, cur) in zip(items, items.dropFirst()) {
                let gap = cur.0.minX - prev.0.maxX
                out += (gap > max(prev.0.height, cur.0.height) * 2 ? "\t" : " ") + cur.1
            }
            return out
        }
        .joined(separator: "\n")
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }
}
