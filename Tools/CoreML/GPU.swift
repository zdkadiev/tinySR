import CoreML
import Foundation
import Metal

/// The Rust decoder owns the session. Only stateless full-context calls cross
/// this boundary, so falling back at any point preserves all streaming history.
final class GPUEncoder: @unchecked Sendable {
    private static let shared = GPUEncoder()
    private let lock = NSLock()
    private enum Window: Int {
        case compact = 647, short = 1007, full = 1607

        var outputRows: Int { (rawValue - 7) / 4 }
    }
    private var models: [Window: MLModel] = [:]
    private var predictions = 0
    private let trace = ProcessInfo.processInfo.environment["TINYSR_GPU_TRACE"] == "1"

    static var count: Int { shared.lock.withLock { shared.predictions } }

    static func start(in folder: URL, wait: Bool) {
        guard MTLCreateSystemDefaultDevice() != nil else { return }
        if wait {
            shared.load(folder)
        } else {
            DispatchQueue.global(qos: .utility).async { shared.load(folder) }
        }
    }

    private func load(_ folder: URL) {
        let url = folder.appendingPathComponent("Encoder.mlmodelc")
        // Publish each function only after its first Metal prediction.
        // Dictation can start while Core ML prepares the other window.
        warm(.full, from: url)
        tinysr_set_encoder { language, input, frames, output, rows in
            guard let input, let output, (160...Window.full.rawValue).contains(frames),
                  (0..<3).contains(language), rows == ((frames - 7) / 2 + 1) / 2 else { return 0 }
            return autoreleasepool {
                GPUEncoder.shared.encode(language, input, frames, output, rows)
            }
        }
        if #available(macOS 15, *) {
            warm(.compact, from: url)
            warm(.short, from: url)
        }
    }

    private func warm(_ window: Window, from url: URL) {
        do {
            let config = MLModelConfiguration()
            config.computeUnits = .cpuAndGPU
            if #available(macOS 15, *), window != .full {
                config.functionName = window == .compact ? "compact" : "short"
            }
            let model = try MLModel(contentsOf: url, configuration: config)
            let silence = [Float](repeating: 0, count: window.rawValue * 80)
            var output = [Float](repeating: 0, count: window.outputRows * 512)
            guard try predict(model, window, 0, silence, window.rawValue, &output, window.outputRows) else { return }
            lock.withLock { models[window] = model }
        } catch {
            NSLog("TinySR Core ML startup failed for %d frames: %@", window.rawValue, error.localizedDescription)
        }
    }

    private func encode(_ lang: Int, _ input: UnsafePointer<Float>, _ frames: Int,
                        _ output: UnsafeMutablePointer<Float>, _ rows: Int) -> Int32 {
        lock.withLock {
            let window: Window
            if frames <= Window.compact.rawValue, models[.compact] != nil {
                window = .compact
            } else if frames <= Window.short.rawValue, models[.short] != nil {
                window = .short
            } else {
                window = .full
            }
            guard let model = models[window] else { return 0 }
            do {
                if try predict(model, window, lang, input, frames, output, rows) {
                    predictions += 1
                    if trace { NSLog("Core ML encoded %d frames using %d", frames, window.rawValue) }
                    return 1
                }
            } catch {
                NSLog("TinySR Core ML prediction failed: %@", error.localizedDescription)
            }
            models[window] = nil
            return 0
        }
    }

    private func predict(_ model: MLModel, _ window: Window, _ lang: Int, _ input: UnsafePointer<Float>, _ frames: Int,
                         _ output: UnsafeMutablePointer<Float>, _ rows: Int) throws -> Bool {
        let features = try MLMultiArray(shape: [NSNumber(value: window.rawValue), 80], dataType: .float32)
        let copied = features.withUnsafeMutableBufferPointer(ofType: Float.self) { buffer, strides in
            guard strides == [80, 1], let base = buffer.baseAddress else { return false }
            base.update(from: input, count: frames * 80)
            buffer[(frames * 80)...].update(repeating: 0)
            return true
        }
        guard copied else { return false }
        let language = try MLMultiArray(shape: [1, 3], dataType: .float32)
        for i in 0..<3 { language[i] = i == lang ? 1 : 0 }
        let valid = try MLMultiArray(shape: [1], dataType: .int32)
        valid[0] = NSNumber(value: (frames - 7) / 2)
        let data = try MLDictionaryFeatureProvider(dictionary: [
            "features": features, "language": language, "valid": valid
        ])
        let result = try model.prediction(from: data)
        guard let encoded = result.featureValue(for: "encoded")?.multiArrayValue,
              encoded.dataType == .float32, encoded.shape == [NSNumber(value: window.outputRows), 512],
              encoded.strides == [512, 1] else { return false }
        return encoded.withUnsafeBufferPointer(ofType: Float.self) { buffer in
            let length = rows * 512
            guard buffer.count >= length, let base = buffer.baseAddress,
                  buffer.prefix(length).allSatisfy(\.isFinite) else { return false }
            output.update(from: base, count: length)
            return true
        }
    }
}
