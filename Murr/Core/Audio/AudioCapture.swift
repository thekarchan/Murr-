@preconcurrency import AVFoundation
import CoreAudio
import AudioToolbox
import Foundation

enum CaptureTrack: Int, Sendable { case system, microphone }

struct AudioFrame: Sendable {
    static let rate = 16_000
    let track: CaptureTrack
    let time: Double
    let samples: [Float]
    var duration: Double { Double(samples.count) / Double(Self.rate) }
}

enum CaptureEvent: Sendable {
    case frame(AudioFrame)
    case overflow
    case inputChanged(CaptureTrack)
}

struct CaptureTake: Sendable {
    let stream: AsyncStream<CaptureEvent>
    let origin: UInt64
    let started: Date
}

actor AudioCapture {
    private let clock = mach_absolute_time()
    private let router = AudioRoute()
    private var system: SystemTap?
    private var mic: MicrophoneInput?
    private var currentSource: CaptureSource?
    private var retireOutput: Task<Void, Never>?

    func start(_ source: CaptureSource, refreshing track: CaptureTrack? = nil) throws -> CaptureTake {
        let sameMic = currentSource?.deviceUID == source.deviceUID
        let nextSystem: SystemTap?
        if source.mode.usesSystem {
            if let system, track != .system {
                nextSystem = system
            } else {
                let tap = try SystemTap(origin: clock, route: router)
                try tap.start()
                nextSystem = tap
            }
        } else {
            nextSystem = nil
        }
        let nextMic: MicrophoneInput?
        if source.mode.usesMicrophone {
            if let mic, sameMic, track != .microphone {
                nextMic = mic
            } else {
                nextMic = try MicrophoneInput(uid: source.deviceUID, origin: clock, route: router)
            }
        } else {
            nextMic = nil
        }

        // A failed replacement never publishes frames or changes the current inputs.
        let requestedCutover = AVAudioTime.seconds(forHostTime: mach_absolute_time() - clock)
        let endpoints = Set([nextSystem?.id, nextMic?.id].compactMap { $0 })
        let take = router.activate(endpoints, at: requestedCutover)
        let origin = clock + AVAudioTime.hostTime(forSeconds: take.cutover)
        let started = Date().addingTimeInterval(take.cutover - requestedCutover)
        if system !== nextSystem { system?.stop() }
        if mic !== nextMic { mic?.stop() }
        system = nextSystem
        mic = nextMic
        currentSource = source

        retireOutput?.cancel()
        retireOutput = Task { [router, id = take.id] in
            do { try await Task.sleep(for: .milliseconds(250)) }
            catch { return }
            router.retirePrevious(for: id)
        }
        return CaptureTake(stream: take.stream, origin: origin, started: started)
    }

    func suspendSystem() {
        guard let active = system else { return }
        router.removeEndpoint(active.id)
        active.stop()
        system = nil
        router.flushSilence(track: .system, duration: 1.05)
    }

    func resumeSystem() throws {
        guard let source = currentSource, source.mode.usesSystem, system == nil else { return }
        let tap = try SystemTap(origin: clock, route: router)
        router.addEndpoint(tap.id)
        do {
            try tap.start()
            system = tap
        } catch {
            router.removeEndpoint(tap.id)
            tap.stop()
            throw error
        }
    }

    func stop() {
        retireOutput?.cancel()
        retireOutput = nil
        system?.stop()
        mic?.stop()
        system = nil
        mic = nil
        currentSource = nil
        router.finish()
    }

    static func nextFrameTime(seconds: Double, expected: Double?) -> Double {
        let clamped = seconds.isFinite ? max(0, seconds) : 0
        guard let expected else { return clamped }
        return abs(expected - clamped) < 0.12 ? expected : max(expected, clamped)
    }
}

private final class SystemTap {
    let id = UUID()
    private var tap = AudioObjectID(kAudioObjectUnknown)
    private var device = AudioObjectID(kAudioObjectUnknown)
    private var callback: AudioDeviceIOProcID?
    private var drain: AudioDrain?
    private let queue = DispatchQueue(label: "org.hellokar.Murr.audio.route")
    private var routeListener: AudioObjectPropertyListenerBlock?

    init(origin: UInt64, route: AudioRoute) throws {
        let own = AudioDevices.processObject(for: getpid()).map { [$0] } ?? []
        let description = CATapDescription(monoGlobalTapButExcludeProcesses: own)
        description.name = "Murr System Audio"
        description.isPrivate = true
        description.muteBehavior = .unmuted

        do {
            try checkAudio(AudioHardwareCreateProcessTap(description, &tap), "Could not create the audio tap")
            var address = AudioDevices.address(kAudioTapPropertyFormat)
            var format = AudioStreamBasicDescription()
            var size = UInt32(MemoryLayout.size(ofValue: format))
            try checkAudio(AudioObjectGetPropertyData(tap, &address, 0, nil, &size, &format), "Could not read the audio tap format")
            guard format.mFormatID == kAudioFormatLinearPCM, format.mBitsPerChannel == 32,
                  format.mFormatFlags & kAudioFormatFlagIsFloat != 0 else {
                throw MurrError("The current system audio format is unsupported.")
            }

            let settings: [String: Any] = [
                kAudioAggregateDeviceNameKey: "Murr System Audio",
                kAudioAggregateDeviceUIDKey: UUID().uuidString,
                kAudioAggregateDeviceIsPrivateKey: true,
                kAudioAggregateDeviceTapAutoStartKey: true,
                kAudioAggregateDeviceTapListKey: [
                    [kAudioSubTapUIDKey: description.uuid.uuidString, kAudioSubTapDriftCompensationKey: true]
                ]
            ]
            try checkAudio(AudioHardwareCreateAggregateDevice(settings as CFDictionary, &device), "Could not create the audio capture device")
            let receiver = try AudioDrain(rate: format.mSampleRate, track: .system, origin: origin, endpoint: id, route: route)
            drain = receiver
            try checkAudio(AudioDeviceCreateIOProcIDWithBlock(&callback, device, nil) { _, input, time, _, _ in
                receiver.accept(input, hostTime: time.pointee.mHostTime)
            }, "Could not attach the audio callback")
            let endpoint = id
            let listener: AudioObjectPropertyListenerBlock = { _, _ in
                route.send(.inputChanged(.system), from: endpoint)
            }
            var outputProperty = AudioDevices.address(kAudioHardwarePropertyDefaultOutputDevice)
            let systemObject = AudioObjectID(kAudioObjectSystemObject)
            if AudioObjectAddPropertyListenerBlock(systemObject, &outputProperty, queue, listener) == noErr {
                routeListener = listener
            }
        } catch {
            stop()
            throw error
        }
    }

    func start() throws {
        try checkAudio(AudioDeviceStart(device, callback), "Could not start system audio capture")
    }

    func stop() {
        if let routeListener {
            var property = AudioDevices.address(kAudioHardwarePropertyDefaultOutputDevice)
            AudioObjectRemovePropertyListenerBlock(AudioObjectID(kAudioObjectSystemObject), &property, queue, routeListener)
            self.routeListener = nil
        }
        if let callback {
            AudioDeviceStop(device, callback)
            AudioDeviceDestroyIOProcID(device, callback)
            self.callback = nil
        }
        drain?.finish()
        drain = nil
        if device != kAudioObjectUnknown {
            AudioHardwareDestroyAggregateDevice(device)
            device = kAudioObjectUnknown
        }
        if tap != kAudioObjectUnknown {
            AudioHardwareDestroyProcessTap(tap)
            tap = kAudioObjectUnknown
        }
    }

    deinit { stop() }
}

private final class MicrophoneInput {
    let id = UUID()
    private let engine = AVAudioEngine()
    private let drain: AudioDrain
    private var observer: (any NSObjectProtocol)?
    private var running = false

    init(uid: String?, origin: UInt64, route: AudioRoute) throws {
        let input = engine.inputNode
        if let uid {
            guard var id = AudioDevices.inputs().first(where: { $0.uid == uid })?.id else {
                throw MurrError("The selected microphone is disconnected.")
            }
            let select: (AudioUnit?) throws -> Void = { unit in
                guard let unit else { throw MurrError("The microphone’s audio unit is unavailable.") }
                try checkAudio(AudioUnitSetProperty(unit, kAudioOutputUnitProperty_CurrentDevice, kAudioUnitScope_Global, 0,
                                                    &id, UInt32(MemoryLayout.size(ofValue: id))), "Could not select the microphone")
            }
            if #available(macOS 27.0, *) { try input.withAudioUnit(select) }
            else { try select(input.audioUnit) }
        }
        // Keep the default microphone's processing mode stable when adding or removing a system tap.
        if uid == nil { try? input.setVoiceProcessingEnabled(true) }

        let format = input.outputFormat(forBus: 0)
        guard format.channelCount > 0, format.sampleRate > 0, format.commonFormat == .pcmFormatFloat32 else {
            throw MurrError("The microphone has no available audio format.")
        }
        let receiver = try AudioDrain(rate: format.sampleRate, track: .microphone, origin: origin, endpoint: id, route: route)
        drain = receiver
        if #available(macOS 27.0, *) {
            try input.installAudioTap(onBus: 0, bufferSize: 1024, format: format) { buffer, time in
                buffer.withUnsafeAudioBufferList { receiver.accept($0, hostTime: time.hostTime) }
            }
        } else {
            input.installTap(onBus: 0, bufferSize: 1024, format: format) { buffer, time in
                receiver.accept(buffer.audioBufferList, hostTime: time.hostTime)
            }
        }
        do {
            engine.prepare()
            try engine.start()
            running = true
            let endpoint = id
            observer = NotificationCenter.default.addObserver(forName: .AVAudioEngineConfigurationChange, object: engine, queue: nil) { _ in
                route.send(.inputChanged(.microphone), from: endpoint)
            }
        } catch {
            input.removeTap(onBus: 0)
            receiver.finish()
            throw error
        }
    }

    func stop() {
        guard running else { return }
        running = false
        if let observer { NotificationCenter.default.removeObserver(observer) }
        observer = nil
        engine.inputNode.removeTap(onBus: 0)
        engine.stop()
        drain.finish()
    }

    deinit { stop() }
}

private final class AudioDrain: @unchecked Sendable {
    private let ring: OpaquePointer
    private let wake: any DispatchSourceUserDataAdd
    private let queue: DispatchQueue
    private let input: AVAudioPCMBuffer
    private let converted: AVAudioPCMBuffer?
    private let converter: AVAudioConverter?
    private let feed = ConverterFeed()
    private let origin: UInt64
    private let track: CaptureTrack
    private let endpoint: UUID
    private let route: AudioRoute
    private var dropped = false
    private var nextHostTime: Double?

    init(rate: Double, track: CaptureTrack, origin: UInt64, endpoint: UUID, route: AudioRoute) throws {
        let targetRate = Double(AudioFrame.rate)
        guard rate.isFinite, rate >= 1_000,
              let from = AVAudioFormat(standardFormatWithSampleRate: rate, channels: 1),
              let input = AVAudioPCMBuffer(pcmFormat: from, frameCapacity: AVAudioFrameCount(MRRingFrameCapacity)),
              let ring = MRRingCreate() else { throw MurrError("Could not allocate the audio buffer.") }

        if rate == targetRate {
            self.converter = nil
            self.converted = nil
        } else {
            guard let to = AVAudioFormat(standardFormatWithSampleRate: targetRate, channels: 1),
                  let converter = AVAudioConverter(from: from, to: to),
                  let converted = AVAudioPCMBuffer(pcmFormat: to, frameCapacity: AVAudioFrameCount(ceil(Double(MRRingFrameCapacity) * targetRate / rate) + 64)) else {
                MRRingDestroy(ring)
                throw MurrError("Could not allocate the audio buffer.")
            }
            converter.primeMethod = .none
            self.converter = converter
            self.converted = converted
        }

        self.track = track
        self.origin = origin
        self.endpoint = endpoint
        self.route = route
        self.ring = ring
        self.input = input
        queue = DispatchQueue(label: "org.hellokar.Murr.audio.\(track.rawValue)", qos: .userInitiated)
        wake = DispatchSource.makeUserDataAddSource(queue: queue)
        wake.setEventHandler { [weak self] in self?.drain() }
        wake.activate()
    }

    func accept(_ audio: UnsafePointer<AudioBufferList>, hostTime: UInt64) {
        MRRingWrite(ring, audio, hostTime)
        wake.add(data: 1)
    }

    func finish() {
        queue.sync { drain() }
        wake.cancel()
    }

    private func drain() {
        guard let scratch = input.floatChannelData?[0] else { return }
        if MRRingTakeOverflow(ring) { dropped = true }
        while true {
            var hostTime: UInt64 = 0
            let frames = MRRingRead(ring, scratch, UInt32(MRRingFrameCapacity), &hostTime)
            guard frames > 0 else { break }
            let samples: [Float]
            if let converter, let converted, let result = converted.floatChannelData?[0] {
                input.frameLength = frames
                var error: NSError?
                feed.reset(input)
                let status = converter.convert(to: converted, error: &error) { _, state in self.feed.read(state) }
                guard status != .error else { dropped = true; continue }
                samples = Array(UnsafeBufferPointer(start: result, count: Int(converted.frameLength)))
            } else {
                samples = Array(UnsafeBufferPointer(start: scratch, count: Int(frames)))
            }
            if dropped, route.send(.overflow, from: endpoint) { dropped = false }

            let clock = hostTime == 0 ? mach_absolute_time() : hostTime
            let seconds = clock >= origin ? AVAudioTime.seconds(forHostTime: clock - origin) : 0
            let time = AudioCapture.nextFrameTime(seconds: seconds, expected: nextHostTime)
            let frame = AudioFrame(track: track, time: time, samples: samples)
            nextHostTime = time + frame.duration
            if !frame.samples.isEmpty, !route.publish(frame, from: endpoint) { dropped = true }
        }
    }

    deinit {
        wake.cancel()
        MRRingDestroy(ring)
    }
}

final class ConverterFeed: @unchecked Sendable {
    private var buffer: AVAudioPCMBuffer?
    init(_ buffer: AVAudioPCMBuffer? = nil) { self.buffer = buffer }
    func reset(_ buffer: AVAudioPCMBuffer) { self.buffer = buffer }
    func read(_ state: UnsafeMutablePointer<AVAudioConverterInputStatus>) -> AVAudioBuffer? {
        let value = buffer
        buffer = nil
        state.pointee = value == nil ? .noDataNow : .haveData
        return value
    }
}
