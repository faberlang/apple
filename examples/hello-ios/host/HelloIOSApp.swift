import SwiftUI

private extension ScenePhase {
    var helloIOSPhaseToken: String {
        switch self {
        case .active:
            return Models.PHASE_ACTIVE
        case .inactive:
            return Models.PHASE_INACTIVE
        case .background:
            return Models.PHASE_BACKGROUND
        @unknown default:
            return Models.PHASE_UNKNOWN
        }
    }
}

@main
struct HelloIOSApp: App {
    @Environment(\.scenePhase) private var scenePhase
    private let store = HelloIOSStore.shared

    init() {
        store.prepare()
    }

    var body: some Scene {
        WindowGroup {
            ContentView(store: store)
        }
        .onChange(of: scenePhase, initial: true) { _, newPhase in
            store.handleScenePhase(newPhase.helloIOSPhaseToken)
        }
    }
}

struct ContentView: View {
    let store: HelloIOSStore

    var body: some View {
        NavigationStack {
            Form {
                if store.isProtected || !store.loadError.isEmpty {
                    Section {
                        VStack(alignment: .leading, spacing: 6) {
                            Label("Protected Load Error", systemImage: "exclamationmark.shield.fill")
                                .font(.headline)
                                .foregroundStyle(.red)
                            Text(store.loadError.isEmpty ? "Unable to load notes safely." : store.loadError)
                                .font(.subheadline)
                            Text("Existing file bytes are preserved. Editing is disabled.")
                                .font(.footnote)
                                .foregroundStyle(.secondary)
                        }
                        .padding(.vertical, 4)
                        .accessibilityIdentifier("error.protectedLoad")
                    }
                }

                if !store.saveError.isEmpty {
                    Section {
                        Label(store.saveError, systemImage: "exclamationmark.triangle.fill")
                            .font(.subheadline)
                            .foregroundStyle(.orange)
                            .accessibilityIdentifier("error.save")
                    }
                }

                if !store.hostError.isEmpty {
                    Section {
                        Label(store.hostError, systemImage: "bolt.trianglebadge.exclamationmark.fill")
                            .font(.subheadline)
                            .foregroundStyle(.orange)
                            .accessibilityIdentifier("error.host")
                    }
                }

                Section("Lifecycle & Storage") {
                    HStack {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("Phase")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                            Text(store.phase)
                                .font(.subheadline.monospaced())
                                .accessibilityIdentifier("lifecycle.phase")
                        }
                        Spacer()
                        VStack(alignment: .center, spacing: 2) {
                            Text("Ticks")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                            Text("\(store.tickCount)")
                                .font(.title3.monospacedDigit().bold())
                                .accessibilityIdentifier("lifecycle.tickCount")
                        }
                        Spacer()
                        VStack(alignment: .trailing, spacing: 2) {
                            Text("Timer")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                            Text(store.timerStatusSummary)
                                .font(.caption.monospaced())
                                .foregroundStyle(store.timerRunning ? .green : .secondary)
                                .accessibilityIdentifier("lifecycle.timerStatus")
                        }
                    }

                    HStack {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("Load State")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                            Text(store.loadState)
                                .font(.subheadline.monospaced())
                                .accessibilityIdentifier("store.loadState")
                        }
                        Spacer()
                        VStack(alignment: .trailing, spacing: 2) {
                            Text("Save Status")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                            Text(store.saveStatusSummary)
                                .font(.subheadline)
                                .foregroundStyle(store.isProtected ? .red : (store.dirty ? .orange : .green))
                                .accessibilityIdentifier("store.saveStatus")
                        }
                    }

                    HStack {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("Rev")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                            Text("\(store.revision)")
                                .font(.subheadline.monospacedDigit())
                                .accessibilityIdentifier("store.revision")
                        }
                        Spacer()
                        VStack(alignment: .center, spacing: 2) {
                            Text("Saved")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                            Text("\(store.lastSavedRevision)")
                                .font(.subheadline.monospacedDigit())
                                .accessibilityIdentifier("store.lastSavedRevision")
                        }
                        Spacer()
                        VStack(alignment: .center, spacing: 2) {
                            Text("Dirty")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                            Text(store.dirty ? "true" : "false")
                                .font(.subheadline.monospaced())
                                .accessibilityIdentifier("store.dirtyState")
                        }
                        Spacer()
                        VStack(alignment: .trailing, spacing: 2) {
                            Text("Notes")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                            Text("\(store.noteCount)")
                                .font(.subheadline.monospacedDigit())
                                .accessibilityIdentifier("store.noteCount")
                        }
                    }

                    HStack(spacing: 12) {
                        Button("Save") {
                            store.save()
                        }
                        .buttonStyle(.borderedProminent)
                        .disabled(!store.canEdit || !store.dirty)
                        .accessibilityIdentifier("action.save")

                        Button("Add Note") {
                            store.addNote(title: "Note \(store.noteCount + 1)", body: "")
                        }
                        .buttonStyle(.bordered)
                        .disabled(!store.canEdit)
                        .accessibilityIdentifier("action.addNote")

                        Button("Reload") {
                            store.reload()
                        }
                        .buttonStyle(.bordered)
                        .accessibilityIdentifier("action.reload")
                    }
                }

                Section("Notes") {
                    if store.notes.isEmpty {
                        Text("No notes")
                            .foregroundStyle(.secondary)
                            .accessibilityIdentifier("notes.empty")
                    } else {
                        ForEach(store.notes, id: \.id) { note in
                            VStack(alignment: .leading, spacing: 8) {
                                HStack {
                                    TextField("Title", text: titleBinding(for: note))
                                        .font(.headline)
                                        .disabled(!store.canEdit)
                                        .accessibilityIdentifier("notes.title.\(note.id)")

                                    Button(role: .destructive) {
                                        store.deleteNote(id: note.id)
                                    } label: {
                                        Image(systemName: "trash")
                                    }
                                    .buttonStyle(.borderless)
                                    .disabled(!store.canEdit)
                                    .accessibilityLabel("Delete note \(note.id)")
                                    .accessibilityIdentifier("notes.delete.\(note.id)")
                                }

                                TextField("Body", text: bodyBinding(for: note), axis: .vertical)
                                    .lineLimit(2...6)
                                    .font(.body)
                                    .disabled(!store.canEdit)
                                    .accessibilityIdentifier("notes.body.\(note.id)")
                            }
                            .padding(.vertical, 4)
                            .accessibilityIdentifier("notes.row.\(note.id)")
                        }
                    }
                }

                if !store.storagePath.isEmpty {
                    Section("Storage Path") {
                        Text(store.storagePath)
                            .font(.footnote.monospaced())
                            .foregroundStyle(.secondary)
                            .textSelection(.enabled)
                            .accessibilityIdentifier("store.storagePath")
                    }
                }
            }
            .navigationTitle("Hello iOS")
        }
    }

    private func titleBinding(for note: Models.Note) -> Binding<String> {
        Binding(
            get: {
                store.notes.first(where: { $0.id == note.id })?.title ?? note.title
            },
            set: { newTitle in
                let currentBody = store.notes.first(where: { $0.id == note.id })?.body ?? note.body
                store.editNote(id: note.id, title: newTitle, body: currentBody)
            }
        )
    }

    private func bodyBinding(for note: Models.Note) -> Binding<String> {
        Binding(
            get: {
                store.notes.first(where: { $0.id == note.id })?.body ?? note.body
            },
            set: { newBody in
                let currentTitle = store.notes.first(where: { $0.id == note.id })?.title ?? note.title
                store.editNote(id: note.id, title: currentTitle, body: newBody)
            }
        )
    }
}
