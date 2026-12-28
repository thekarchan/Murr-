import Foundation
import CryptoKit
import Observation
import os
import Speech

actor ModelAssets {
    private var downloading = false
    private static func folder(for model: SpeechModel) -> URL {
        MurrPaths.models.appending(path: model.directory, directoryHint: .isDirectory)
    }

    static func url(for model: SpeechModel) -> URL {
        folder(for: model).appending(path: model.files[0].name)
    }

    static var voiceprintFolder: URL {
        MurrPaths.models.appending(path: VoiceprintModel.directory, directoryHint: .isDirectory)
    }

    static var voiceprintModelURL: URL {
        voiceprintFolder.appending(path: VoiceprintModel.file.name)
    }

    static var vadFolder: URL {
        MurrPaths.models.appending(path: SileroVadModel.directory, directoryHint: .isDirectory)
    }

    static var vadModelURL: URL {
        vadFolder.appending(path: SileroVadModel.file.name)
    }

    func vadInstalled() -> Bool {
        let attributes = try? FileManager.default.attributesOfItem(atPath: Self.vadModelURL.path)
        return (attributes?[.size] as? NSNumber)?.int64Value == SileroVadModel.file.bytes
    }

    func downloadVad(progress: (@Sendable (Double) -> Void)? = nil) async throws {
        guard !downloading else { throw MurrError("Another model is already downloading.") }
        downloading = true
        defer { downloading = false }
        let files = FileManager.default
        let staging = MurrPaths.models.appending(path: UUID().uuidString, directoryHint: .isDirectory)
        try files.createDirectory(at: staging, withIntermediateDirectories: true)
        defer { try? files.removeItem(at: staging) }
        let file = SileroVadModel.file
        let destinationFile = staging.appending(path: file.name)
        progress?(0)
        try Task.checkCancellation()
        let response = try await Self.fetchFile(from: SileroVadModel.url, to: destinationFile) { written in
            progress?(min(1, max(0, Double(max(0, written)) / Double(file.bytes))))
        }
        guard let http = response as? HTTPURLResponse, http.statusCode == 200 else {
            throw MurrError("The model server could not complete the download.")
        }
        try verify(destinationFile, expected: file)
        progress?(1)
        let destination = Self.vadFolder
        if files.fileExists(atPath: destination.path) {
            _ = try files.replaceItemAt(destination, withItemAt: staging)
        } else {
            try files.moveItem(at: staging, to: destination)
        }
    }

    func deleteVadModel() throws {
        if FileManager.default.fileExists(atPath: Self.vadFolder.path) {
            try FileManager.default.removeItem(at: Self.vadFolder)
        }
    }

    func voiceprintInstalled() -> Bool {
        let attributes = try? FileManager.default.attributesOfItem(atPath: Self.voiceprintModelURL.path)
        return (attributes?[.size] as? NSNumber)?.int64Value == VoiceprintModel.file.bytes
    }

    func downloadVoiceprint(progress: (@Sendable (Double) -> Void)? = nil) async throws {
        guard !downloading else { throw MurrError("Another model is already downloading.") }
        downloading = true
        defer { downloading = false }
        let files = FileManager.default
        let staging = MurrPaths.models.appending(path: UUID().uuidString, directoryHint: .isDirectory)
        try files.createDirectory(at: staging, withIntermediateDirectories: true)
        defer { try? files.removeItem(at: staging) }
        let file = VoiceprintModel.file
        let destinationFile = staging.appending(path: file.name)
        progress?(0)
        try Task.checkCancellation()
        let response = try await Self.fetchFile(from: VoiceprintModel.url, to: destinationFile) { written in
            progress?(min(1, max(0, Double(max(0, written)) / Double(file.bytes))))
        }
        guard let http = response as? HTTPURLResponse, http.statusCode == 200 else {
            throw MurrError("The model server could not complete the download.")
        }
        try verify(destinationFile, expected: file)
        progress?(1)
        let destination = Self.voiceprintFolder
        if files.fileExists(atPath: destination.path) {
            _ = try files.replaceItemAt(destination, withItemAt: staging)
        } else {
            try files.moveItem(at: staging, to: destination)
        }
    }

    func deleteVoiceprintModel() throws {
        if FileManager.default.fileExists(atPath: Self.voiceprintFolder.path) {
            try FileManager.default.removeItem(at: Self.voiceprintFolder)
        }
    }

    func installed(_ model: SpeechModel) -> Bool {
        model.files.allSatisfy { file in
            let url = Self.folder(for: model).appending(path: file.name)
            let attributes = try? FileManager.default.attributesOfItem(atPath: url.path)
            return (attributes?[.size] as? NSNumber)?.int64Value == file.bytes
        }
    }

    func download(_ model: SpeechModel, progress: (@Sendable (Double) -> Void)? = nil) async throws {
        guard !downloading else { throw MurrError("Another model is already downloading.") }
        downloading = true
        defer { downloading = false }
        let files = FileManager.default
        let staging = MurrPaths.models.appending(path: UUID().uuidString, directoryHint: .isDirectory)
        try files.createDirectory(at: staging, withIntermediateDirectories: true)
        defer { try? files.removeItem(at: staging) }
        let totalBytes = max(1, model.files.reduce(Int64(0)) { $0 + $1.bytes })
        var completedBytes: Int64 = 0
        progress?(0)
        for file in model.files {
            try Task.checkCancellation()
            guard let source = URL(string: "https://huggingface.co/" + model.source + file.name) else {
                throw MurrError("The model URL is invalid.")
            }
            let destinationFile = staging.appending(path: file.name)
            let baseBytes = completedBytes
            let response = try await Self.fetchFile(from: source, to: destinationFile) { written in
                progress?(min(1, max(0, Double(baseBytes + max(0, written)) / Double(totalBytes))))
            }
            guard let http = response as? HTTPURLResponse, http.statusCode == 200 else {
                throw MurrError("The model server could not complete the download.")
            }
            try verify(destinationFile, expected: file)
            completedBytes += file.bytes
            progress?(min(1, Double(completedBytes) / Double(totalBytes)))
        }

        let destination = Self.folder(for: model)
        if files.fileExists(atPath: destination.path) {
            _ = try files.replaceItemAt(destination, withItemAt: staging)
        } else {
            try files.moveItem(at: staging, to: destination)
        }
    }

    private static func fetchFile(from source: URL, to destination: URL,
                                  onWrite: @escaping @Sendable (Int64) -> Void) async throws -> URLResponse {
        let box = DownloadTaskBox()
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                let task = URLSession.shared.downloadTask(with: source) { temporary, response, error in
                    box.stopObserving()
                    if let error {
                        continuation.resume(throwing: error)
                        return
                    }
                    guard let temporary, let response else {
                        continuation.resume(throwing: MurrError("The model server returned no file."))
                        return
                    }
                    do {
                        if FileManager.default.fileExists(atPath: destination.path) {
                            try FileManager.default.removeItem(at: destination)
                        }
                        try FileManager.default.moveItem(at: temporary, to: destination)
                        continuation.resume(returning: response)
                    } catch {
                        continuation.resume(throwing: error)
                    }
                }
                box.start(task: task, onWrite: onWrite)
            }
        } onCancel: {
            box.cancel()
        }
    }

    func delete(_ model: SpeechModel) throws {
        try FileManager.default.removeItem(at: Self.folder(for: model))
    }

    private func verify(_ file: URL, expected: ModelFile) throws {
        let handle = try FileHandle(forReadingFrom: file)
        defer { try? handle.close() }
        var hash = SHA256()
        var bytes: Int64 = 0
        while let chunk = try handle.read(upToCount: 1024 * 1024), !chunk.isEmpty {
            try Task.checkCancellation()
            bytes += Int64(chunk.count)
            guard bytes <= expected.bytes else { throw MurrError("The downloaded model has an unexpected size.") }
            hash.update(data: chunk)
        }
        let checksum = hash.finalize().map { String(format: "%02x", $0) }.joined()
        guard bytes == expected.bytes, checksum == expected.sha256 else {
            throw MurrError("The downloaded model failed its integrity check.")
        }
    }
}

private final class DownloadTaskBox: @unchecked Sendable {
    private let lock = NSLock()
    private var task: URLSessionDownloadTask?
    private var observation: NSKeyValueObservation?
    private var cancelled = false

    func start(task: URLSessionDownloadTask, onWrite: @escaping @Sendable (Int64) -> Void) {
        lock.lock()
        if cancelled {
            lock.unlock()
            task.cancel()
            return
        }
        self.task = task
        observation = task.progress.observe(\.completedUnitCount, options: [.new]) { progress, _ in
            onWrite(progress.completedUnitCount)
        }
        lock.unlock()
        task.resume()
    }

    func stopObserving() {
        lock.lock()
        observation?.invalidate()
        observation = nil
        task = nil
        lock.unlock()
    }

    func cancel() {
        lock.lock()
        cancelled = true
        observation?.invalidate()
        observation = nil
        let active = task
        task = nil
        lock.unlock()
        active?.cancel()
    }
}

@MainActor @Observable
final class ModelDownloads {
    private let assets: ModelAssets
    private(set) var installed: Set<SpeechModel> = []
    private(set) var downloading: SpeechModel?
    private(set) var progress = 0.0
    private(set) var voiceprintInstalled = false
    private(set) var downloadingVoiceprint = false
    private(set) var voiceprintProgress = 0.0
    private(set) var vadInstalled = false
    private(set) var downloadingVad = false
    private(set) var vadProgress = 0.0
    var failure: String?
    @ObservationIgnored private var downloadTask: Task<Void, Never>?

    var hasInstalledModel: Bool { !installed.isEmpty }
    var isDownloadingAny: Bool { downloading != nil || downloadingVoiceprint || downloadingVad }

    init(assets: ModelAssets) {
        self.assets = assets
    }

    func refresh() async {
        var result = Set<SpeechModel>()
        for model in SpeechModel.allCases where await assets.installed(model) {
            result.insert(model)
        }
        installed = result
        voiceprintInstalled = await assets.voiceprintInstalled()
        vadInstalled = await assets.vadInstalled()
    }

    func download(_ model: SpeechModel) {
        guard !isDownloadingAny else { return }
        downloading = model
        progress = 0
        failure = nil
        let assets = self.assets
        let lastReported = OSAllocatedUnfairLock(initialState: -1.0)
        downloadTask = Task { [weak self] in
            do {
                try await assets.download(model) { [weak self] value in
                    let shouldEmit = lastReported.withLock { last -> Bool in
                        guard value >= 1.0 || value - last >= 0.005 else { return false }
                        last = value
                        return true
                    }
                    guard shouldEmit else { return }
                    Task { @MainActor in
                        guard let self, self.downloading == model else { return }
                        self.progress = value
                    }
                }
            } catch {
                if !Task.isCancelled, (error as? URLError)?.code != .cancelled {
                    self?.failure = error.localizedDescription
                }
            }
            await self?.refresh()
            self?.downloading = nil
            self?.progress = 0
            self?.downloadTask = nil
        }
    }

    func cancel() {
        downloadTask?.cancel()
    }

    func delete(_ model: SpeechModel) {
        guard downloading != model else { return }
        let assets = self.assets
        Task {
            do {
                try await assets.delete(model)
                await refresh()
            } catch {
                failure = error.localizedDescription
            }
        }
    }

    func downloadVoiceprint() async -> Bool {
        if await assets.voiceprintInstalled() {
            voiceprintInstalled = true
            return true
        }
        guard !isDownloadingAny else { return false }
        downloadingVoiceprint = true
        voiceprintProgress = 0
        failure = nil
        let assets = self.assets
        let lastReported = OSAllocatedUnfairLock(initialState: -1.0)
        var succeeded = false
        let task = Task { [weak self] in
            do {
                try await assets.downloadVoiceprint { [weak self] value in
                    let shouldEmit = lastReported.withLock { last -> Bool in
                        guard value >= 1.0 || value - last >= 0.005 else { return false }
                        last = value
                        return true
                    }
                    guard shouldEmit else { return }
                    Task { @MainActor in
                        guard let self, self.downloadingVoiceprint else { return }
                        self.voiceprintProgress = value
                    }
                }
                succeeded = true
            } catch {
                if !Task.isCancelled, (error as? URLError)?.code != .cancelled {
                    self?.failure = error.localizedDescription
                }
            }
            await self?.refresh()
            self?.downloadingVoiceprint = false
            self?.voiceprintProgress = 0
            self?.downloadTask = nil
        }
        downloadTask = task
        await task.value
        return succeeded && voiceprintInstalled
    }

    func deleteVoiceprintModel() {
        guard !downloadingVoiceprint else { return }
        let assets = self.assets
        Task {
            do {
                try await assets.deleteVoiceprintModel()
                await refresh()
            } catch {
                failure = error.localizedDescription
            }
        }
    }

    func downloadVad() async -> Bool {
        if await assets.vadInstalled() {
            vadInstalled = true
            return true
        }
        guard !isDownloadingAny else { return false }
        downloadingVad = true
        vadProgress = 0
        failure = nil
        let assets = self.assets
        let lastReported = OSAllocatedUnfairLock(initialState: -1.0)
        var succeeded = false
        let task = Task { [weak self] in
            do {
                try await assets.downloadVad { [weak self] value in
                    let shouldEmit = lastReported.withLock { last -> Bool in
                        guard value >= 1.0 || value - last >= 0.005 else { return false }
                        last = value
                        return true
                    }
                    guard shouldEmit else { return }
                    Task { @MainActor in
                        guard let self, self.downloadingVad else { return }
                        self.vadProgress = value
                    }
                }
                succeeded = true
            } catch {
                if !Task.isCancelled, (error as? URLError)?.code != .cancelled {
                    self?.failure = error.localizedDescription
                }
            }
            await self?.refresh()
            self?.downloadingVad = false
            self?.vadProgress = 0
            self?.downloadTask = nil
        }
        downloadTask = task
        await task.value
        return succeeded && vadInstalled
    }

    func deleteVadModel() {
        guard !downloadingVad else { return }
        let assets = self.assets
        Task {
            do {
                try await assets.deleteVadModel()
                await refresh()
            } catch {
                failure = error.localizedDescription
            }
        }
    }
}

@available(macOS 26.0, *)
enum AppleSpeechAssets {
    static func module(for language: String, lowLatency: Bool = true) async -> (any SpeechModule)? {
        let locale = Locale(identifier: language)
        if SpeechTranscriber.isAvailable, let supported = await SpeechTranscriber.supportedLocale(equivalentTo: locale) {
            return SpeechTranscriber(locale: supported, transcriptionOptions: [],
                                     reportingOptions: lowLatency ? [.volatileResults, .fastResults] : [.volatileResults],
                                     attributeOptions: [.audioTimeRange])
        }
        if let supported = await DictationTranscriber.supportedLocale(equivalentTo: locale) {
            return DictationTranscriber(locale: supported, preset: .progressiveLongDictation)
        }
        return nil
    }

    static func install(language: String) async throws {
        guard let module = await module(for: language) else { throw MurrError("Apple Speech does not provide this language on this Mac.") }
        if let request = try await AssetInventory.assetInstallationRequest(supporting: [module]) {
            try await request.downloadAndInstall()
        }
    }
}
