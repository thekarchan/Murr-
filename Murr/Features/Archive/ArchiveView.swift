import AppKit
import SwiftUI

struct ArchiveView: View {
    let controller: MurrController

    @State private var search = ""
    @State private var sessions: [ArchiveEntry] = []
    @State private var groupedDays: [ArchiveDay] = []
    @State private var selected: UUID?
    @State private var captions: [Caption] = []
    @State private var rename: ArchiveEntry?
    @State private var renameTitle = ""
    @State private var deletion: ArchiveEntry?
    @State private var editing: Caption?
    @State private var failure: String?

    private var entry: ArchiveEntry? { sessions.first { $0.id == selected } }

    var body: some View {
        NavigationSplitView {
            List(selection: $selected) {
                ForEach(groupedDays) { day in
                    Section(day.date.formatted(date: .abbreviated, time: .omitted)) {
                        ForEach(day.sessions) { session in
                            VStack(alignment: .leading, spacing: 3) {
                                Text(session.title).lineLimit(1)
                                Text(session.started, format: .dateTime.hour().minute())
                                    .font(.caption).foregroundStyle(.secondary)
                            }
                            .padding(.vertical, 3)
                            .tag(session.id)
                            .contextMenu { sessionActions(session) }
                        }
                    }
                }
            }
            .listStyle(.sidebar)
            .navigationSplitViewColumnWidth(min: 190, ideal: 240, max: 360)
            .searchable(text: $search, placement: .sidebar, prompt: "Search Archives")
        } detail: {
            Group {
                if let entry {
                    transcript(entry)
                } else {
                    ContentUnavailableView(search.isEmpty ? "No Archive Selected" : "No Matching Archive",
                                           systemImage: search.isEmpty ? "text.bubble" : "magnifyingglass")
                }
            }
            .navigationTitle("Archives")
        }
        .frame(minWidth: 680, minHeight: 430)
        .toolbar {
            ToolbarItemGroup {
                Menu {
                    if let entry {
                        ForEach(ExportFormat.allCases) { format in
                            Button(format.name) { export(entry, format: format) }
                        }
                    }
                } label: { Label("Export", systemImage: "square.and.arrow.up") }
                .disabled(entry == nil)
                if let entry {
                    Menu { sessionActions(entry) } label: { Label("Archive Actions", systemImage: "ellipsis.circle") }
                        .menuIndicator(.hidden)
                }
            }
        }
        .task(id: SearchRequest(query: search, revision: controller.archiveVisible ? controller.archiveRevision : nil)) {
            guard controller.archiveVisible else { return }
            if !search.isEmpty { try? await Task.sleep(for: .milliseconds(160)) }
            guard !Task.isCancelled else { return }
            await reload()
        }
        .task(id: DetailRequest(id: selected, revision: controller.archiveVisible ? controller.archiveRevision : nil)) {
            if controller.archiveVisible { await loadCaptions() }
        }
        .sheet(item: $editing) { caption in
            CaptionEditor(caption: caption) { edited in
                perform { try await controller.archive.edit(edited) }
            }
        }
        .alert("Rename Archive", isPresented: present($rename)) {
            TextField("Archive name", text: $renameTitle)
            Button("Cancel", role: .cancel) {}
            Button("Rename") {
                guard let rename else { return }
                let title = renameTitle.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !title.isEmpty else { return }
                perform { try await controller.archive.rename(rename.id, to: title) }
            }
        }
        .confirmationDialog("Delete this archive?", isPresented: present($deletion), titleVisibility: .visible) {
            Button("Delete Archive", role: .destructive) {
                guard let deletion else { return }
                perform { try await controller.archive.remove(deletion.id) }
            }
        } message: {
            Text("Its captions will be permanently removed.")
        }
        .alert("Archives", isPresented: present($failure)) {
            Button("OK", role: .cancel) {}
        } message: { Text(failure ?? "") }
    }

    private func transcript(_ entry: ArchiveEntry) -> some View {
        List {
            Section {
                ForEach(captions) { caption in
                    HStack(alignment: .top, spacing: 14) {
                        Text(TranscriptFile.timestamp(caption.start))
                            .font(.caption.monospacedDigit())
                            .foregroundStyle(.secondary)
                            .frame(width: 91, alignment: .leading)
                            .padding(.top, 2)
                        VStack(alignment: .leading, spacing: 5) {
                            Text(caption.original).textSelection(.enabled)
                            if caption.recoveredDraft == true {
                                Label("Recovered Draft", systemImage: "arrow.counterclockwise")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                            if let translation = caption.translation {
                                Text(translation).foregroundStyle(.secondary).textSelection(.enabled)
                            }
                        }
                        Spacer(minLength: 0)
                        Button { editing = caption } label: { Image(systemName: "pencil") }
                            .buttonStyle(.borderless)
                            .help("Edit Caption")
                            .accessibilityLabel("Edit Caption")
                    }
                    .padding(.vertical, 6)
                    .contextMenu {
                        Button("Edit Caption") { editing = caption }
                        Button("Copy Original") { copy(caption.original) }
                        if let translation = caption.translation { Button("Copy Translation") { copy(translation) } }
                    }
                }
            } header: {
                VStack(alignment: .leading, spacing: 6) {
                    Text(entry.title).font(.title2.weight(.semibold)).textCase(nil)
                    Text(entry.started.formatted(date: .long, time: .shortened) + "  ·  " + entry.source)
                        .font(.callout).foregroundStyle(.secondary).textCase(nil)
                }
                .padding(.vertical, 12)
            }
        }
        .listStyle(.inset)
    }

    @ViewBuilder private func sessionActions(_ session: ArchiveEntry) -> some View {
        Button("Rename…") { renameTitle = session.title; rename = session }
        Button("Copy Transcript") {
            Task {
                do {
                    let value = try await load(session)
                    let text = value.captions.map { [$0.original, $0.translation].compactMap { $0 }.joined(separator: "\n") }.joined(separator: "\n\n")
                    copy(text)
                } catch { failure = error.localizedDescription }
            }
        }
        Menu("Export") {
            ForEach(ExportFormat.allCases) { format in
                Button(format.name) { export(session, format: format) }
            }
        }
        if session.id != controller.currentArchiveID {
            Divider()
            Button("Delete…", role: .destructive) { deletion = session }
        }
    }

    private func reload() async {
        do {
            let items = try await controller.archive.sessions(matching: search)
            guard !Task.isCancelled else { return }
            sessions = items
            groupedDays = ArchiveDay.group(items)
        } catch { failure = error.localizedDescription }
    }

    private func loadCaptions() async {
        do {
            guard let selected else { captions = []; return }
            let message = try await controller.archive.captions(in: selected)
            if !Task.isCancelled { captions = message }
        } catch { failure = error.localizedDescription }
    }

    private func load(_ entry: ArchiveEntry) async throws -> ArchivedTranscript {
        ArchivedTranscript(session: entry, captions: try await controller.archive.captions(in: entry.id))
    }

    private func perform(_ operation: @escaping () async throws -> Void) {
        Task {
            do { try await operation(); controller.markArchiveChanged() }
            catch { failure = error.localizedDescription }
        }
    }

    private func export(_ entry: ArchiveEntry, format: ExportFormat) {
        Task {
            do {
                let value = try await load(entry)
                let data = try await Task.detached {
                    try TranscriptFile.encode(value, format: format)
                }.value
                let panel = NSSavePanel()
                let sanitized = entry.title
                    .replacingOccurrences(of: "/", with: "-")
                    .replacingOccurrences(of: ":", with: "-")
                    .drop(while: { $0 == "." })
                panel.nameFieldStringValue = (sanitized.isEmpty ? "Transcript" : String(sanitized)) + "." + format.rawValue
                panel.canCreateDirectories = true
                if panel.runModal() == .OK, let url = panel.url {
                    try await Task.detached { try data.write(to: url, options: .atomic) }.value
                }
            } catch { failure = error.localizedDescription }
        }
    }

    private func copy(_ text: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
    }

    private func present<T>(_ binding: Binding<T?>) -> Binding<Bool> {
        Binding(get: { binding.wrappedValue != nil }, set: { if !$0 { binding.wrappedValue = nil } })
    }
}

private struct SearchRequest: Hashable { let query: String; let revision: Int? }
private struct DetailRequest: Hashable { let id: UUID?; let revision: Int? }

private struct CaptionEditor: View {
    @Environment(\.dismiss) private var dismiss
    @State var caption: Caption
    let save: (Caption) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Edit Caption").font(.headline)
            Text("Original").foregroundStyle(.secondary)
            TextEditor(text: $caption.original).font(.body).frame(height: 90).accessibilityLabel("Original")
            Text("Translation").foregroundStyle(.secondary)
            TextEditor(text: Binding(get: { caption.translation ?? "" }, set: { caption.translation = $0.isEmpty ? nil : $0 }))
                .font(.body).frame(height: 90).accessibilityLabel("Translation")
            HStack {
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Save") {
                    var updated = caption
                    updated.original = caption.original.trimmingCharacters(in: .whitespacesAndNewlines)
                    let trimmedTranslation = caption.translation?.trimmingCharacters(in: .whitespacesAndNewlines)
                    updated.translation = trimmedTranslation?.isEmpty == false ? trimmedTranslation : nil
                    save(updated)
                    dismiss()
                }.keyboardShortcut(.defaultAction)
                    .disabled(caption.original.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }
        .padding(20)
        .frame(width: 470)
    }
}
