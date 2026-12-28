import CoreML
import Foundation
import Metal

/// The Rust decoder owns the session. Only stateless full-context calls cross
/// this boundary, so falling back at any point preserves all streaming history.
final class GPUEncoder: @unchecked Sendable {
    private static let shared = GPUEncoder()
    private let lock = NSLock()
    private var model: MLModel?
    private var predictions = 0
    private let trace = ProcessInfo.processInfo.environment["KEYMIC_GPU_TRACE"] == "1"
    private static let capacity = 1607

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
        do {
            let config = MLModelConfiguration()
            config.computeUnits = .cpuAndGPU
            let url = folder.appendingPathComponent("Encoder.mlmodelc")
            let compiled = try MLModel(contentsOf: url, configuration: config)
            // Core ML can compile Metal kernels on the first prediction. Keep
            // this work off the capture path and use Rust until it finishes.
            let silence = [Float](repeating: 0, count: Self.capacity * 80)
            var output = [Float](repeating: 0, count: 400 * 512)
            guard try predict(compiled, 0, silence, Self.capacity, &output, 400) else { return }
            lock.withLock { model = compiled }
            keymic_set_encoder { language, input, frames, output, rows in
                guard let input, let output, (320...GPUEncoder.capacity).contains(frames),
                      (0..<3).contains(language), rows == ((frames - 7) / 2 + 1) / 2 else { return 0 }
                return autoreleasepool {
                    GPUEncoder.shared.encode(language, input, frames, output, rows)
                }
            }
        } catch {
            NSLog("KeyMic using CPU after Core ML startup failure: %@", error.localizedDescription)
        }
    }

    private func encode(_ lang: Int, _ input: UnsafePointer<Float>, _ frames: Int,
                        _ output: UnsafeMutablePointer<Float>, _ rows: Int) -> Int32 {
        lock.withLock {
            guard let model else { return 0 }
            do {
                if try predict(model, lang, input, frames, output, rows) {
                    predictions += 1
                    if trace { NSLog("Core ML encoded %d frames", frames) }
                    return 1
                }
            } catch {
                NSLog("KeyMic Core ML prediction failed: %@", error.localizedDescription)
            }
            self.model = nil
            return 0
        }
    }

    private func predict(_ model: MLModel, _ lang: Int, _ input: UnsafePointer<Float>, _ frames: Int,
                         _ output: UnsafeMutablePointer<Float>, _ rows: Int) throws -> Bool {
        let features = try MLMultiArray(shape: [NSNumber(value: Self.capacity), 80], dataType: .float32)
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
              encoded.dataType == .float32, encoded.shape == [400, 512],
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
