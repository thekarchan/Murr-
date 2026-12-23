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
    @State private var claiming: SpeakerClaimRequest?
    @State private var failure: String?

    private var entry: ArchiveEntry? { sessions.first { $0.id == selected } }

    var body: some View {
        NavigationSplitView {
            List(selection: $selected) {
                ForEach(groupedDays) { day in
                    Section(dayLabel(day.date)) {
                        ForEach(day.sessions) { session in
                            SessionRow(session: session, live: session.id == controller.currentArchiveID)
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
                        .navigationTitle(entry.title)
                        .navigationSubtitle(subtitle(entry))
                } else {
                    ContentUnavailableView(search.isEmpty ? "No Archive Selected" : "No Matching Archive",
                                           systemImage: search.isEmpty ? "text.bubble" : "magnifyingglass")
                        .navigationTitle("Archives")
                }
            }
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
        .sheet(item: $claiming) { request in
            SpeakerClaimSheet(
                request: request,
                enrolledNames: controller.voiceprint.speakers.map(\.name)
            ) { newName, remember in
                perform {
                    try await controller.claimSpeaker(
                        from: request.speaker,
                        to: newName,
                        in: request.sessionID,
                        rememberVoiceprint: remember
                    )
                }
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

    private func dayLabel(_ date: Date) -> String {
        let calendar = Calendar.current
        if calendar.isDateInToday(date) { return String(localized: "Today") }
        if calendar.isDateInYesterday(date) { return String(localized: "Yesterday") }
        if calendar.isDate(date, equalTo: .now, toGranularity: .year) {
            return date.formatted(.dateTime.weekday(.abbreviated).month(.abbreviated).day())
        }
        return date.formatted(date: .abbreviated, time: .omitted)
    }

    private func subtitle(_ entry: ArchiveEntry) -> String {
        var parts = [entry.started.formatted(date: .abbreviated, time: .shortened)]
        if entry.title != entry.source { parts.append(entry.source) }
        if let duration = SessionRow.duration(entry) { parts.append(duration) }
        return parts.joined(separator: " · ")
    }

    @ViewBuilder private func transcript(_ entry: ArchiveEntry) -> some View {
        if captions.isEmpty {
            ContentUnavailableView("No Captions", systemImage: "text.bubble",
                                   description: Text("Nothing was transcribed in this session."))
        } else {
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 2) {
                    ForEach(captions) { caption in
                        CaptionRow(
                            caption: caption,
                            hoursWide: (captions.last?.start ?? 0) >= 3600,
                            edit: { editing = caption },
                            claimSpeaker: { speaker in beginClaim(speaker, in: entry.id) }
                        )
                        .contextMenu {
                            if let speaker = caption.speaker, !speaker.isEmpty {
                                Button("Name “\(speaker)”…") { beginClaim(speaker, in: entry.id) }
                            }
                            Button("Edit Caption") { editing = caption }
                            Button("Copy Original") { copy(caption.original) }
                            if let translation = caption.translation { Button("Copy Translation") { copy(translation) } }
                        }
                    }
                }
                .frame(maxWidth: 760, alignment: .leading)
                .padding(.horizontal, 16)
                .padding(.vertical, 14)
                .frame(maxWidth: .infinity)
            }
            .background(Color(nsColor: .textBackgroundColor))
            .id(entry.id)
        }
    }

    @ViewBuilder private func sessionActions(_ session: ArchiveEntry) -> some View {
        Button("Rename…") { renameTitle = session.title; rename = session }
        Button("Copy Transcript") {
            Task {
                do {
                    let value = try await load(session)
                    let text = value.captions.map { caption in
                        let body = [caption.original, caption.translation].compactMap { $0 }.joined(separator: "\n")
                        return caption.speaker.map { "\($0): \(body)" } ?? body
                    }.joined(separator: "\n\n")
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

    private func beginClaim(_ speaker: String, in sessionID: UUID) {
        Task {
            let hasEmbeddings = (try? await controller.archive.speakerEmbeddings(label: speaker, in: sessionID).isEmpty) == false
            claiming = SpeakerClaimRequest(sessionID: sessionID, speaker: speaker, hasVoiceprint: hasEmbeddings)
        }
    }

    private func present<T>(_ binding: Binding<T?>) -> Binding<Bool> {
        Binding(get: { binding.wrappedValue != nil }, set: { if !$0 { binding.wrappedValue = nil } })
    }
}

private struct SessionRow: View {
    let session: ArchiveEntry
    let live: Bool

    /// Untitled sessions are named after their source, so lead with the time instead of
    /// repeating "System Audio" on every row.
    private var untitled: Bool { session.title == session.source }

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Group {
                if untitled {
                    Text(session.started, format: .dateTime.hour().minute()).monospacedDigit()
                } else {
                    Text(session.title)
                }
            }
            .lineLimit(1)
            HStack(spacing: 4) {
                if live {
                    Circle().fill(.red).frame(width: 6, height: 6)
                    Text("Recording")
                } else {
                    Text(details)
                }
            }
            .font(.caption)
            .foregroundStyle(.secondary)
            .lineLimit(1)
        }
        .padding(.vertical, 2)
    }

    private var details: String {
        var parts: [String] = []
        parts.append(untitled ? session.source : session.started.formatted(.dateTime.hour().minute()))
        if let duration = Self.duration(session) { parts.append(duration) }
        return parts.joined(separator: " · ")
    }

    static func duration(_ session: ArchiveEntry) -> String? {
        guard let ended = session.ended else { return nil }
        let seconds = ended.timeIntervalSince(session.started)
        guard seconds >= 1 else { return nil }
        let formatter = DateComponentsFormatter()
        formatter.unitsStyle = .abbreviated
        formatter.allowedUnits = seconds >= 3600 ? [.hour, .minute] : seconds >= 60 ? [.minute] : [.second]
        return formatter.string(from: seconds)
    }
}

private struct CaptionRow: View {
    let caption: Caption
    let hoursWide: Bool
    let edit: () -> Void
    let claimSpeaker: (String) -> Void
    @State private var hovering = false

    private var time: String {
        let total = Int(max(0, caption.start.isFinite ? caption.start : 0))
        let h = total / 3600, m = total / 60 % 60, s = total % 60
        return hoursWide ? String(format: "%d:%02d:%02d", h, m, s) : String(format: "%02d:%02d", m, s)
    }

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 14) {
            Text(time)
                .font(.callout.monospacedDigit())
                .foregroundStyle(.tertiary)
                .frame(width: hoursWide ? 60 : 42, alignment: .trailing)
                .help(TranscriptFile.timestamp(caption.start))
            VStack(alignment: .leading, spacing: 4) {
                if let speaker = caption.speaker, !speaker.isEmpty {
                    let tint = SpeakerAppearance.color(for: speaker)
                    Button {
                        claimSpeaker(speaker)
                    } label: {
                        HStack(spacing: 3) {
                            Text(speaker)
                            if hovering {
                                Image(systemName: "pencil")
                                    .font(.system(size: 8, weight: .semibold))
                            }
                        }
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(tint)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 1.5)
                        .background(tint.opacity(hovering ? 0.22 : 0.14), in: Capsule())
                    }
                    .buttonStyle(.plain)
                    .help("Click to name this speaker and optionally remember their voiceprint")
                }
                Text(caption.original)
                    .font(.body)
                    .lineSpacing(2)
                    .textSelection(.enabled)
                if let translation = caption.translation, !translation.isEmpty {
                    Text(translation)
                        .font(.body)
                        .lineSpacing(2)
                        .foregroundStyle(.secondary)
                        .textSelection(.enabled)
                }
                if caption.recoveredDraft == true {
                    Label("Recovered Draft", systemImage: "arrow.counterclockwise")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            Button(action: edit) { Image(systemName: "pencil") }
                .buttonStyle(.borderless)
                .foregroundStyle(.secondary)
                .opacity(hovering ? 1 : 0)
                .help("Edit Caption")
                .accessibilityLabel("Edit Caption")
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 7)
        .background(.quaternary.opacity(hovering ? 0.5 : 0), in: .rect(cornerRadius: 6))
        .contentShape(.rect)
        .onHover { hovering = $0 }
        .animation(.easeOut(duration: 0.12), value: hovering)
    }
}

private struct SearchRequest: Hashable { let query: String; let revision: Int? }
private struct DetailRequest: Hashable { let id: UUID?; let revision: Int? }

private struct SpeakerClaimRequest: Identifiable {
    let id = UUID()
    let sessionID: UUID
    let speaker: String
    let hasVoiceprint: Bool
}

private struct SpeakerClaimSheet: View {
    @Environment(\.dismiss) private var dismiss
    let request: SpeakerClaimRequest
    let enrolledNames: [String]
    let save: (String, Bool) -> Void

    @State private var name: String
    @State private var rememberVoiceprint: Bool

    init(request: SpeakerClaimRequest, enrolledNames: [String], save: @escaping (String, Bool) -> Void) {
        self.request = request
        self.enrolledNames = enrolledNames
        self.save = save
        _name = State(initialValue: request.speaker.hasPrefix("Speaker ") ? "" : request.speaker)
        _rememberVoiceprint = State(initialValue: request.hasVoiceprint)
    }

    private var trimmedName: String {
        name.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Name “\(request.speaker)”")
                .font(.headline)

            if !enrolledNames.isEmpty {
                VStack(alignment: .leading, spacing: 6) {
                    Text("Match existing person")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    HStack(spacing: 6) {
                        ForEach(enrolledNames.prefix(6), id: \.self) { existing in
                            let tint = SpeakerAppearance.color(for: existing)
                            let selected = trimmedName.caseInsensitiveCompare(existing) == .orderedSame
                            Button {
                                name = existing
                            } label: {
                                Text(existing)
                                    .font(.caption.weight(.medium))
                                    .foregroundStyle(selected ? .white : tint)
                                    .padding(.horizontal, 9)
                                    .padding(.vertical, 4)
                                    .background(selected ? tint : tint.opacity(0.15), in: Capsule())
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
            }

            TextField("Speaker name (e.g. Me, Alice)", text: $name)
                .textFieldStyle(.roundedBorder)

            if request.hasVoiceprint {
                Toggle("Remember voiceprint on this Mac", isOn: $rememberVoiceprint)
                Text("Renames all “\(request.speaker)” captions in this archive and saves their local voiceprint vector for future sessions. Never uploaded.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            } else {
                Text("Renames all “\(request.speaker)” captions in this archive.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            HStack {
                Spacer()
                Button("Cancel") { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button("Save") {
                    save(trimmedName, request.hasVoiceprint && rememberVoiceprint)
                    dismiss()
                }
                .keyboardShortcut(.defaultAction)
                .disabled(trimmedName.isEmpty)
            }
        }
        .padding(20)
        .frame(width: 400)
    }
}

private struct CaptionEditor: View {
    @Environment(\.dismiss) private var dismiss
    @State var caption: Caption
    let save: (Caption) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Edit Caption").font(.headline)
            Text("Speaker").foregroundStyle(.secondary)
            TextField("Optional speaker name", text: Binding(
                get: { caption.speaker ?? "" },
                set: { caption.speaker = $0.isEmpty ? nil : $0 }
            ))
            .textFieldStyle(.roundedBorder)
            .accessibilityLabel("Speaker")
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
                    let trimmedSpeaker = caption.speaker?.trimmingCharacters(in: .whitespacesAndNewlines)
                    updated.speaker = trimmedSpeaker?.isEmpty == false ? trimmedSpeaker : nil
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
