import SwiftUI

@MainActor
final class AdvancedSettings {
    private var window: NSWindow?

    func show(_ settings: Preferences, bindUndo: @escaping (Shortcut?) throws -> Void) {
        if let window, window.isVisible {
            window.makeKeyAndOrderFront(nil)
            return
        }
        let editor = ProfileEditor(settings: settings, bindUndo: bindUndo) { [weak self] in
            self?.window?.close()
        }
        let window = NSWindow(contentViewController: NSHostingController(rootView: editor))
        window.title = "TinySR Settings"
        window.isReleasedWhenClosed = false
        window.center()
        window.makeKeyAndOrderFront(nil)
        self.window = window
    }
}

private struct ProfileEditor: View {
    let settings: Preferences
    let bindUndo: (Shortcut?) throws -> Void
    @State private var undo: Shortcut?
    @State private var monitor: Any?
    @State private var profiles: Profiles
    @State private var bundle = ""
    @State private var newBundle = ""
    @State private var error = ""
    let dismiss: () -> Void

    init(settings: Preferences, bindUndo: @escaping (Shortcut?) throws -> Void, dismiss: @escaping () -> Void) {
        self.dismiss = dismiss
        self.bindUndo = bindUndo
        _undo = State(initialValue: settings.undoShortcut)
        self.settings = settings
        _profiles = State(initialValue: settings.profiles)
    }

    private func applicationName(_ id: String) -> String {
        guard let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: id) else { return id }
        return url.deletingPathExtension().lastPathComponent + " · " + id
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
                        Text(applicationName(id)).tag(id)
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
            Picker("Technical formatting", selection: profile.technical) {
                Text("Inherit").tag(nil as Bool?)
                Text("Off").tag(false as Bool?)
                Text("On").tag(true as Bool?)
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
            HStack {
                Text("Undo last dictation")
                Button(monitor == nil ? undo?.display ?? "Set shortcut…" : "Press shortcut…") {
                    stopCapture()
                    monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
                        if event.keyCode == 53 { stopCapture(); return nil }
                        if let key = Shortcut.recorded(code: event.keyCode, flags: event.modifierFlags,
                                                       characters: event.charactersIgnoringModifiers) {
                            undo = key
                            stopCapture()
                        }
                        return nil
                    }
                }
                Button("Clear") { stopCapture(); undo = nil }
            }.onDisappear { stopCapture() }
            .onReceive(NotificationCenter.default.publisher(for: NSWindow.didResignKeyNotification)) { _ in
                stopCapture()
            }
            Divider()
            Text("Dictionary").font(.headline)
            Text("Application entries take priority over defaults. Changes apply to the next recording.")
                .foregroundStyle(.secondary)
            List {
                ForEach(profile.terms) { entry in
                    HStack {
                        Toggle("Enabled", isOn: entry.enabled).labelsHidden()
                        TextField("Spoken (optional)", text: entry.spoken)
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
                Button("Cancel") { stopCapture(); dismiss() }.keyboardShortcut(.cancelAction)
                Button("Save") {
                    do {
                        stopCapture()
                        try bindUndo(undo)
                        do { try settings.save(profiles) }
                        catch { try? bindUndo(settings.undoShortcut); throw error }
                        settings.undoShortcut = undo
                        dismiss()
                    } catch { self.error = error.localizedDescription }
                }.keyboardShortcut(.defaultAction)
            }
        }.padding(20).frame(width: 590, height: 555)
    }

    private func stopCapture() {
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
    }

    private func weight(_ label: String, _ value: Binding<Float?>, _ fallback: Float) -> some View {
        let binding = Binding(get: { value.wrappedValue ?? fallback }, set: { value.wrappedValue = $0 })
        return HStack {
            Stepper("\(label) \(binding.wrappedValue, specifier: "%.1f")", value: binding, in: 0.1...3, step: 0.1)
            Button("Reset") { value.wrappedValue = nil }.disabled(value.wrappedValue == nil)
        }
    }
}

extension AdvancedSettings {
    func remember(_ phrase: InsertedPhrase, settings: Preferences) throws {
        let prompt = NSAlert()
        prompt.messageText = "Remember correction"
        prompt.informativeText = "Edit the spoken phrase and its replacement. Only this pair will be saved."
        prompt.addButton(withTitle: "Save")
        prompt.addButton(withTitle: "Cancel")
        let spoken = NSTextField(string: phrase.text)
        let replacement = NSTextField(string: phrase.text)
        let scope = NSPopUpButton()
        scope.addItem(withTitle: "Default dictionary")
        if let bundle = phrase.destination.bundleID { scope.addItem(withTitle: bundle) }
        let form = NSStackView(views: [NSTextField(labelWithString: "Spoken"), spoken,
                                       NSTextField(labelWithString: "Replace with"), replacement, scope])
        form.orientation = .vertical
        form.alignment = .leading
        for field in [spoken, replacement] {
            field.widthAnchor.constraint(equalToConstant: 360).isActive = true
            field.maximumNumberOfLines = 1
        }
        form.setFrameSize(form.fittingSize)
        prompt.accessoryView = form
        prompt.window.initialFirstResponder = replacement
        guard prompt.runModal() == .alertFirstButtonReturn else { return }
        let source = spoken.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        let target = replacement.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !source.isEmpty, !target.isEmpty, source != target else { return }
        let entry = VocabularyEntry(term: target, spoken: source)
        var profiles = settings.profiles
        if scope.indexOfSelectedItem == 1, let bundle = phrase.destination.bundleID {
            profiles.applications[bundle, default: AppProfile()].terms.insert(entry, at: 0)
        } else {
            profiles.defaults.terms.insert(entry, at: 0)
        }
        try settings.save(profiles)
    }
}
