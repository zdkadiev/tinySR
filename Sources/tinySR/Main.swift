import AppKit

@main
enum DictationApp {
    @MainActor static func main() {
        let args = CommandLine.arguments
        #if TINYSR_COREML
        if let models = Bundle.main.resourceURL?.appendingPathComponent("Models") {
            GPUEncoder.start(in: models, wait: args.dropFirst().first == "--transcribe")
        }
        #endif
        if args.dropFirst().first == "--transcribe" {
            guard (3...4).contains(args.count), let language = Language(rawValue: args.count == 4 ? args[3] : "auto") else {
                FileHandle.standardError.write(Data("Usage: tinySR --transcribe FILE [auto|en|ru]\n".utf8))
                exit(64)
            }
            do {
                let audio = try SampleBuffer.read(URL(fileURLWithPath: args[2]))
                let folder = Bundle.main.resourceURL!.appendingPathComponent("Models")
                let transcript = try Recognizer(models: folder).transcribe(audio, language: language)
                print(transcript.text)
            } catch {
                FileHandle.standardError.write(Data((error.localizedDescription + "\n").utf8))
                exit(1)
            }
            return
        }
        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)
        Preferences.migrateSettings(in: .standard, from: "local.keymic.dictation")
        let controller = AppController()
        app.delegate = controller
        withExtendedLifetime(controller) { app.run() }
    }
}
