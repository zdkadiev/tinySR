import SwiftUI

@MainActor
final class AdvancedSettings {
    private var window: NSWindow?

    func show(_ settings: Preferences) {
        if let window, window.isVisible {
            window.makeKeyAndOrderFront(nil)
            return
        }
        let window = NSWindow(contentViewController: NSHostingController(rootView: ProfileEditor(settings: settings)))
        window.title = "TinySR Settings"
        window.isReleasedWhenClosed = false
        window.center()
        window.makeKeyAndOrderFront(nil)
        self.window = window
    }
}

private struct ProfileEditor: View {
    let settings: Preferences
    @State private var profiles: Profiles
    @State private var bundle = ""
    @State private var newBundle = ""
    @State private var error = ""
    @Environment(\.dismiss) private var dismiss

    init(settings: Preferences) {
        self.settings = settings
        _profiles = State(initialValue: settings.profiles)
    }

    private var profile: Binding<AppProfile> {
        let key = bundle
        if key.isEmpty { return $profiles.defaults }
        return Binding(get: { profiles.applications[key] ?? AppProfile() },
                       set: { profiles.applications[key] = $0 })
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Picker("Application", selection: $bundle) {
                    Text("Default").tag("")
                    ForEach(profiles.applications.keys.sorted(), id: \.self) { id in
                        Text(id).tag(id)
                    }
                }
                Button("Remove") {
                    profiles.applications.removeValue(forKey: bundle)
                    bundle = ""
                }.disabled(bundle.isEmpty)
            }
            HStack {
                TextField("Bundle identifier", text: $newBundle)
                Button("Add profile") {
                    let id = newBundle.trimmingCharacters(in: .whitespacesAndNewlines)
                    if profiles.applications[id] == nil { profiles.applications[id] = AppProfile() }
                    bundle = id
                    newBundle = ""
                }.disabled(!newBundle.contains("."))
            }
            Picker("Terminal output", selection: profile.finishedPhrases) {
                Text("Inherit").tag(nil as Bool?)
                Text("Live").tag(false as Bool?)
                Text("Finished phrases").tag(true as Bool?)
            }
            HStack {
                weight("Russian", profile.russianWeight, profiles.defaults.russianWeight ?? 1.3)
                weight("English", profile.englishWeight, profiles.defaults.englishWeight ?? 0.5)
            }
            Divider()
            Text("Dictionary").font(.headline)
            Text("Application entries take priority over defaults. Changes apply to the next recording.")
                .foregroundStyle(.secondary)
            List {
                ForEach(profile.terms) { entry in
                    HStack {
                        Toggle("Enabled", isOn: entry.enabled).labelsHidden()
                        TextField("Term or phrase", text: entry.term)
                        Button(role: .destructive) {
                            let id = entry.wrappedValue.id
                            profile.wrappedValue.terms.removeAll { $0.id == id }
                        } label: { Image(systemName: "trash") }.buttonStyle(.borderless)
                    }
                }
            }.id(bundle)
            HStack {
                Button("Add term") { profile.wrappedValue.terms.append(VocabularyEntry(term: "")) }
                Spacer()
                Text(error).foregroundStyle(.red)
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Save") {
                    do {
                        try settings.save(profiles)
                        dismiss()
                    } catch { self.error = error.localizedDescription }
                }.keyboardShortcut(.defaultAction)
            }
        }.padding(20).frame(width: 590, height: 510)
    }

    private func weight(_ label: String, _ value: Binding<Float?>, _ fallback: Float) -> some View {
        let binding = Binding(get: { value.wrappedValue ?? fallback }, set: { value.wrappedValue = $0 })
        return HStack {
            Stepper("\(label) \(binding.wrappedValue, specifier: "%.1f")", value: binding, in: 0.1...3, step: 0.1)
            Button("Reset") { value.wrappedValue = nil }.disabled(value.wrappedValue == nil)
        }
    }
}
