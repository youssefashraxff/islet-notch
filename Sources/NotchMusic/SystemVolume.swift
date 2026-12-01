import AudioToolbox
import CoreAudio
import Foundation

/// The system output volume (the one the volume keys and Control Center change), kept live with
/// CoreAudio listeners and following the default output device as it changes (speakers, AirPods, …).
@MainActor
final class SystemVolume: ObservableObject {
    /// 0...1
    @Published private(set) var level: Float = 0
    @Published private(set) var isMuted = false
    /// False for outputs without software volume (some HDMI/DisplayPort displays); the bar hides then.
    @Published private(set) var isAvailable = false

    private var device = AudioObjectID(kAudioObjectUnknown)
    private var deviceListener: AudioObjectPropertyListenerBlock?
    private var valueListener: AudioObjectPropertyListenerBlock?

    init() {
        let listener: AudioObjectPropertyListenerBlock = { [weak self] _, _ in
            MainActor.assumeIsolated { self?.attachToDefaultDevice() }
        }
        var address = Self.defaultOutput
        if AudioObjectAddPropertyListenerBlock(AudioObjectID(kAudioObjectSystemObject), &address, .main, listener) == noErr {
            deviceListener = listener
        }
        attachToDefaultDevice()
    }

    // MARK: Changing

    func setLevel(_ value: Float) {
        let value = max(0, min(1, value))
        level = value // optimistic, so the bar doesn't lag behind the pointer
        set(Self.volume, value)
        if isMuted, value > 0 { setMuted(false) }
    }

    func toggleMute() {
        if canSet(Self.mute) {
            setMuted(!isMuted)
        } else {
            // No mute control on this output: fall back to zeroing the volume.
            setLevel(level > 0 ? 0 : 0.5)
        }
    }

    private func setMuted(_ muted: Bool) {
        isMuted = muted
        set(Self.mute, UInt32(muted ? 1 : 0))
    }

    // MARK: Device tracking

    private func attachToDefaultDevice() {
        if device != kAudioObjectUnknown, let valueListener {
            for selector in [Self.volume, Self.mute] {
                var address = selector
                AudioObjectRemovePropertyListenerBlock(device, &address, .main, valueListener)
            }
        }
        valueListener = nil

        var id = AudioObjectID(kAudioObjectUnknown)
        var size = UInt32(MemoryLayout<AudioObjectID>.size)
        var address = Self.defaultOutput
        let status = AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &address, 0, nil, &size, &id)
        device = status == noErr ? id : AudioObjectID(kAudioObjectUnknown)

        if device != kAudioObjectUnknown {
            let listener: AudioObjectPropertyListenerBlock = { [weak self] _, _ in
                MainActor.assumeIsolated { self?.read() }
            }
            for selector in [Self.volume, Self.mute] {
                var address = selector
                if AudioObjectHasProperty(device, &address) {
                    AudioObjectAddPropertyListenerBlock(device, &address, .main, listener)
                }
            }
            valueListener = listener
        }
        read()
    }

    private func read() {
        guard device != kAudioObjectUnknown, canSet(Self.volume) else {
            isAvailable = false
            return
        }
        isAvailable = true
        if let value: Float32 = get(Self.volume), value != level { level = value }
        let muted = (get(Self.mute) as UInt32?).map { $0 != 0 } ?? false
        if muted != isMuted { isMuted = muted }
    }

    // MARK: CoreAudio helpers

    private static let defaultOutput = AudioObjectPropertyAddress(
        mSelector: kAudioHardwarePropertyDefaultOutputDevice,
        mScope: kAudioObjectPropertyScopeGlobal,
        mElement: kAudioObjectPropertyElementMain)

    /// The device's overall volume, even when it only exposes per-channel controls.
    private static let volume = AudioObjectPropertyAddress(
        mSelector: kAudioHardwareServiceDeviceProperty_VirtualMainVolume,
        mScope: kAudioDevicePropertyScopeOutput,
        mElement: kAudioObjectPropertyElementMain)

    private static let mute = AudioObjectPropertyAddress(
        mSelector: kAudioDevicePropertyMute,
        mScope: kAudioDevicePropertyScopeOutput,
        mElement: kAudioObjectPropertyElementMain)

    private func canSet(_ selector: AudioObjectPropertyAddress) -> Bool {
        var address = selector
        guard device != kAudioObjectUnknown, AudioObjectHasProperty(device, &address) else { return false }
        var settable: DarwinBoolean = false
        return AudioObjectIsPropertySettable(device, &address, &settable) == noErr && settable.boolValue
    }

    private func get<T>(_ selector: AudioObjectPropertyAddress) -> T? {
        var address = selector
        guard AudioObjectHasProperty(device, &address) else { return nil }
        var size = UInt32(MemoryLayout<T>.size)
        let pointer = UnsafeMutablePointer<T>.allocate(capacity: 1)
        defer { pointer.deallocate() }
        guard AudioObjectGetPropertyData(device, &address, 0, nil, &size, pointer) == noErr else { return nil }
        return pointer.pointee
    }

    private func set<T>(_ selector: AudioObjectPropertyAddress, _ value: T) {
        guard canSet(selector) else { return }
        var address = selector
        let device = device
        withUnsafeBytes(of: value) { bytes in
            _ = AudioObjectSetPropertyData(device, &address, 0, nil, UInt32(bytes.count), bytes.baseAddress!)
        }
    }
}
