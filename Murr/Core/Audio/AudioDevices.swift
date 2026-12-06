import AppKit
import CoreAudio
import Darwin
import Foundation

struct AudioDeviceOption: Identifiable, Sendable {
    let id: AudioDeviceID
    let uid: String
    let name: String
}

enum AudioDevices {
    private static let system = AudioObjectID(kAudioObjectSystemObject)

    static func address(_ selector: AudioObjectPropertySelector, scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal) -> AudioObjectPropertyAddress {
        AudioObjectPropertyAddress(mSelector: selector, mScope: scope, mElement: kAudioObjectPropertyElementMain)
    }

    static func objects(_ id: AudioObjectID, _ selector: AudioObjectPropertySelector,
                        scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal) -> [AudioObjectID] {
        var property = address(selector, scope: scope)
        var bytes: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(id, &property, 0, nil, &bytes) == noErr, bytes > 0 else { return [] }
        var items = [AudioObjectID](repeating: 0, count: Int(bytes) / MemoryLayout<AudioObjectID>.size)
        guard AudioObjectGetPropertyData(id, &property, 0, nil, &bytes, &items) == noErr else { return [] }
        return Array(items.prefix(Int(bytes) / MemoryLayout<AudioObjectID>.size))
    }

    static func string(_ id: AudioObjectID, _ selector: AudioObjectPropertySelector) -> String? {
        var property = address(selector)
        var value: Unmanaged<CFString>?
        var size = UInt32(MemoryLayout.size(ofValue: value))
        guard AudioObjectGetPropertyData(id, &property, 0, nil, &size, &value) == noErr else { return nil }
        return value?.takeRetainedValue() as String?
    }

    static func inputs() -> [AudioDeviceOption] {
        objects(system, kAudioHardwarePropertyDevices).compactMap { id in
            guard !objects(id, kAudioDevicePropertyStreams, scope: kAudioObjectPropertyScopeInput).isEmpty,
                  let uid = string(id, kAudioDevicePropertyDeviceUID),
                  let name = string(id, kAudioObjectPropertyName) else { return nil }
            return AudioDeviceOption(id: id, uid: uid, name: name)
        }.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    static func inputStream() -> AsyncStream<[AudioDeviceOption]> {
        AsyncStream(bufferingPolicy: .bufferingNewest(1)) { continuation in
            continuation.yield(inputs())
            let observer = DeviceObserver(continuation)
            continuation.onTermination = { _ in observer.stop() }
        }
    }

    static func processObject(for pid: pid_t) -> AudioObjectID? {
        var property = address(kAudioHardwarePropertyTranslatePIDToProcessObject)
        var result = AudioObjectID(kAudioObjectUnknown)
        var size = UInt32(MemoryLayout.size(ofValue: result))
        var pid = pid
        guard AudioObjectGetPropertyData(system, &property, UInt32(MemoryLayout.size(ofValue: pid)), &pid, &size, &result) == noErr,
              result != kAudioObjectUnknown else { return nil }
        return result
    }

    static func defaultInputName() -> String? {
        var property = address(kAudioHardwarePropertyDefaultInputDevice)
        var device = AudioDeviceID(kAudioObjectUnknown)
        var size = UInt32(MemoryLayout.size(ofValue: device))
        guard AudioObjectGetPropertyData(system, &property, 0, nil, &size, &device) == noErr,
              device != kAudioObjectUnknown else { return nil }
        return string(device, kAudioObjectPropertyName)
    }

    static func inputName(for uid: String?) -> String {
        if let uid, !uid.isEmpty, let matched = inputs().first(where: { $0.uid == uid }) {
            return matched.name
        }
        return defaultInputName() ?? "Microphone"
    }

    static func hasRunningSystemAudioOutput() -> Bool {
        let ownPID = getpid()
        for objectID in objects(system, kAudioHardwarePropertyProcessObjectList) {
            guard uint32(objectID, kAudioProcessPropertyIsRunningOutput) ?? 0 != 0,
                  let pid = pidValue(objectID), pid != ownPID else { continue }
            let bundleID = string(objectID, kAudioProcessPropertyBundleID) ?? ""
            if bundleID.hasPrefix("com.apple.audio.")
                || bundleID == "com.apple.systemsoundserverd"
                || bundleID == "com.apple.audiomxd" {
                continue
            }
            return true
        }
        return false
    }

    static func systemPlaybackStream() -> AsyncStream<Bool> {
        AsyncStream(bufferingPolicy: .bufferingNewest(1)) { continuation in
            continuation.yield(hasRunningSystemAudioOutput())
            let observer = PlaybackObserver(continuation)
            continuation.onTermination = { _ in observer.stop() }
        }
    }

    private static func uint32(_ id: AudioObjectID, _ selector: AudioObjectPropertySelector) -> UInt32? {
        var property = address(selector)
        var value: UInt32 = 0
        var size = UInt32(MemoryLayout.size(ofValue: value))
        guard AudioObjectGetPropertyData(id, &property, 0, nil, &size, &value) == noErr else { return nil }
        return value
    }

    private static func pidValue(_ id: AudioObjectID) -> pid_t? {
        var property = address(kAudioProcessPropertyPID)
        var value: pid_t = 0
        var size = UInt32(MemoryLayout.size(ofValue: value))
        guard AudioObjectGetPropertyData(id, &property, 0, nil, &size, &value) == noErr, value > 0 else { return nil }
        return value
    }

    private static func parentPID(of pid: pid_t) -> pid_t? {
        var info = kinfo_proc()
        var size = MemoryLayout<kinfo_proc>.size
        var mib: [Int32] = [CTL_KERN, KERN_PROC, KERN_PROC_PID, pid]
        guard sysctl(&mib, 4, &info, &size, nil, 0) == 0, size > 0 else { return nil }
        let ppid = info.kp_eproc.e_ppid
        return ppid > 1 ? ppid : nil
    }

    private static func outermostAppBundleURL(for url: URL) -> URL? {
        var candidate: URL?
        var current = url.standardizedFileURL
        while current.path != "/" && !current.path.isEmpty {
            if current.pathExtension.caseInsensitiveCompare("app") == .orderedSame {
                candidate = current
            }
            let parent = current.deletingLastPathComponent()
            if parent.path == current.path { break }
            current = parent
        }
        return candidate
    }

    @MainActor
    static func activeSystemAudioApp() -> (name: String, icon: NSImage?)? {
        let ownPID = getpid()
        let regularApps = NSWorkspace.shared.runningApplications.filter { $0.activationPolicy == .regular }
        var seen = Set<String>()
        var resolved: [(name: String, icon: NSImage?, isActive: Bool)] = []

        for objectID in objects(system, kAudioHardwarePropertyProcessObjectList) {
            guard uint32(objectID, kAudioProcessPropertyIsRunningOutput) ?? 0 != 0,
                  let pid = pidValue(objectID), pid != ownPID else { continue }
            let bundleID = string(objectID, kAudioProcessPropertyBundleID) ?? ""
            if bundleID.hasPrefix("com.apple.audio.")
                || bundleID == "com.apple.systemsoundserverd"
                || bundleID == "com.apple.audiomxd" {
                continue
            }

            if let app = resolveUserApp(pid: pid, bundleID: bundleID, regularApps: regularApps) {
                if seen.insert(app.key).inserted {
                    resolved.append((app.name, app.icon, app.isActive))
                }
            }
        }

        guard !resolved.isEmpty else { return nil }
        resolved.sort { lhs, rhs in
            if lhs.isActive != rhs.isActive { return lhs.isActive && !rhs.isActive }
            return false
        }
        let primary = resolved[0]
        let label = resolved.count > 1 ? "\(primary.name) +\(resolved.count - 1)" : primary.name
        return (label, primary.icon)
    }

    @MainActor
    private static func resolveUserApp(
        pid: pid_t,
        bundleID: String,
        regularApps: [NSRunningApplication]
    ) -> (key: String, name: String, icon: NSImage?, isActive: Bool)? {
        if let direct = NSRunningApplication(processIdentifier: pid) {
            if direct.activationPolicy == .regular, let name = direct.localizedName, !name.isEmpty {
                return (direct.bundleIdentifier ?? "\(pid)", name, direct.icon, direct.isActive)
            }
            if let url = direct.bundleURL ?? direct.executableURL,
               let outerURL = outermostAppBundleURL(for: url) {
                if let host = regularApps.first(where: { $0.bundleURL?.standardizedFileURL == outerURL }),
                   let name = host.localizedName, !name.isEmpty {
                    return (host.bundleIdentifier ?? outerURL.path, name, host.icon, host.isActive)
                }
                let bundle = Bundle(url: outerURL)
                let name = (bundle?.object(forInfoDictionaryKey: "CFBundleDisplayName") as? String)
                    ?? (bundle?.object(forInfoDictionaryKey: "CFBundleName") as? String)
                    ?? outerURL.deletingPathExtension().lastPathComponent
                if !name.isEmpty {
                    return (bundle?.bundleIdentifier ?? outerURL.path, name, NSWorkspace.shared.icon(forFile: outerURL.path), false)
                }
            }
        }

        var cursor = pid
        for _ in 0..<4 {
            guard let ppid = parentPID(of: cursor) else { break }
            if let parentApp = NSRunningApplication(processIdentifier: ppid),
               parentApp.activationPolicy == .regular,
               let name = parentApp.localizedName, !name.isEmpty {
                return (parentApp.bundleIdentifier ?? "\(ppid)", name, parentApp.icon, parentApp.isActive)
            }
            cursor = ppid
        }

        if bundleID.hasPrefix("com.apple.WebKit") {
            if let safari = regularApps.first(where: { $0.bundleIdentifier == "com.apple.Safari" }),
               let name = safari.localizedName {
                return ("com.apple.Safari", name, safari.icon, safari.isActive)
            }
        }
        if bundleID == "com.apple.avconferenced" {
            if let faceTime = regularApps.first(where: { $0.bundleIdentifier == "com.apple.FaceTime" }),
               let name = faceTime.localizedName {
                return ("com.apple.FaceTime", name, faceTime.icon, faceTime.isActive)
            }
        }
        if let fallback = NSRunningApplication(processIdentifier: pid),
           let name = fallback.localizedName, !name.isEmpty,
           !name.hasSuffix("Helper"), !name.contains("XPC") {
            return (bundleID.isEmpty ? "\(pid)" : bundleID, name, fallback.icon, fallback.isActive)
        }
        return nil
    }
}

private final class DeviceObserver: @unchecked Sendable {
    private let lock = NSLock()
    private let queue = DispatchQueue(label: "org.hellokar.Murr.audio.devices")
    private var listener: AudioObjectPropertyListenerBlock?

    init(_ continuation: AsyncStream<[AudioDeviceOption]>.Continuation) {
        let block: AudioObjectPropertyListenerBlock = { _, _ in
            continuation.yield(AudioDevices.inputs())
        }
        var property = AudioDevices.address(kAudioHardwarePropertyDevices)
        if AudioObjectAddPropertyListenerBlock(AudioObjectID(kAudioObjectSystemObject), &property, queue, block) == noErr {
            listener = block
        }
    }

    func stop() {
        lock.lock()
        let block = listener
        listener = nil
        lock.unlock()
        guard let block else { return }
        var property = AudioDevices.address(kAudioHardwarePropertyDevices)
        AudioObjectRemovePropertyListenerBlock(AudioObjectID(kAudioObjectSystemObject), &property, queue, block)
    }

    deinit { stop() }
}

private final class PlaybackObserver: @unchecked Sendable {
    private let lock = NSLock()
    private let queue = DispatchQueue(label: "org.hellokar.Murr.audio.playback")
    private let continuation: AsyncStream<Bool>.Continuation
    private var processListListener: AudioObjectPropertyListenerBlock?
    private var processListeners: [AudioObjectID: AudioObjectPropertyListenerBlock] = [:]
    private var stopped = false
    private var lastValue: Bool?

    init(_ continuation: AsyncStream<Bool>.Continuation) {
        self.continuation = continuation
        queue.async { [weak self] in
            self?.startOnQueue()
        }
    }

    private func startOnQueue() {
        lock.lock()
        let isStopped = stopped
        lock.unlock()
        guard !isStopped else { return }

        let listBlock: AudioObjectPropertyListenerBlock = { [weak self] _, _ in
            self?.syncProcessesOnQueue()
            self?.emitIfChangedOnQueue()
        }
        var listProperty = AudioDevices.address(kAudioHardwarePropertyProcessObjectList)
        if AudioObjectAddPropertyListenerBlock(AudioObjectID(kAudioObjectSystemObject), &listProperty, queue, listBlock) == noErr {
            processListListener = listBlock
        }
        syncProcessesOnQueue()
        emitIfChangedOnQueue()
    }

    private func syncProcessesOnQueue() {
        let current = Set(AudioDevices.objects(AudioObjectID(kAudioObjectSystemObject), kAudioHardwarePropertyProcessObjectList))
        var runningProperty = AudioDevices.address(kAudioProcessPropertyIsRunningOutput)

        for (id, block) in processListeners where !current.contains(id) {
            AudioObjectRemovePropertyListenerBlock(id, &runningProperty, queue, block)
            processListeners.removeValue(forKey: id)
        }

        for id in current where processListeners[id] == nil {
            let block: AudioObjectPropertyListenerBlock = { [weak self] _, _ in
                self?.emitIfChangedOnQueue()
            }
            if AudioObjectAddPropertyListenerBlock(id, &runningProperty, queue, block) == noErr {
                processListeners[id] = block
            }
        }
    }

    private func emitIfChangedOnQueue() {
        let active = AudioDevices.hasRunningSystemAudioOutput()
        guard lastValue != active else { return }
        lastValue = active
        continuation.yield(active)
    }

    func stop() {
        lock.lock()
        let alreadyStopped = stopped
        stopped = true
        lock.unlock()
        guard !alreadyStopped else { return }

        queue.async { [self] in
            if let listBlock = processListListener {
                var listProperty = AudioDevices.address(kAudioHardwarePropertyProcessObjectList)
                AudioObjectRemovePropertyListenerBlock(AudioObjectID(kAudioObjectSystemObject), &listProperty, queue, listBlock)
                processListListener = nil
            }
            var runningProperty = AudioDevices.address(kAudioProcessPropertyIsRunningOutput)
            for (id, block) in processListeners {
                AudioObjectRemovePropertyListenerBlock(id, &runningProperty, queue, block)
            }
            processListeners.removeAll()
        }
    }

    deinit { stop() }
}

func checkAudio(_ status: OSStatus, _ operation: String) throws {
    guard status == noErr else { throw MurrError("\(operation) (Core Audio \(status)). Check the audio source and recording permission.") }
}
