// Plays Ting's "ting" off the main thread. Starting audio output can block the caller for
// hundreds of milliseconds; on the main thread that held launcha and selecta on screen until
// after the opened app was already in front.
import AVFoundation
import CoreAudio
import TingCore

final class SoundPlayer: @unchecked Sendable {
    private let queue = DispatchQueue(label: "io.bobuk.ting.sound", qos: .userInitiated)
    // Only used on `queue`.
    /// Loaded players by name; nil marks a name that cannot be loaded.
    private var players: [String: AVAudioPlayer?] = [:]

    /// Plays `name` from the start at `volume` (0...1). A name that cannot be loaded plays the
    /// default sound. Nothing when the system output is muted.
    func play(_ name: String, volume: Float) {
        queue.async { [self] in
            guard !Self.systemOutputIsSilent(),
                  let player = player(name) ?? player(SystemSounds.defaultName) else { return }
            player.volume = volume
            player.currentTime = 0
            player.play()
        }
    }

    private func player(_ name: String) -> AVAudioPlayer? {
        if let cached = players[name] { return cached }
        let player = SystemSounds.url(named: name).flatMap { try? AVAudioPlayer(contentsOf: $0) }
        player?.prepareToPlay()
        players[name] = player
        return player
    }

    /// True when the default output is muted or at zero volume.
    static func systemOutputIsSilent() -> Bool {
        var device = AudioObjectID(kAudioObjectUnknown)
        var address = AudioObjectPropertyAddress(mSelector: kAudioHardwarePropertyDefaultOutputDevice,
                                                 mScope: kAudioObjectPropertyScopeGlobal,
                                                 mElement: kAudioObjectPropertyElementMain)
        guard read(AudioObjectID(kAudioObjectSystemObject), &address, into: &device) else { return false }
        address.mScope = kAudioDevicePropertyScopeOutput
        address.mSelector = kAudioDevicePropertyMute
        var muted: UInt32 = 0
        if read(device, &address, into: &muted), muted != 0 { return true }
        address.mSelector = kAudioHardwareServiceDeviceProperty_VirtualMainVolume
        var volume: Float32 = 1
        return read(device, &address, into: &volume) && volume <= 0
    }

    private static func read<Value: BitwiseCopyable>(_ object: AudioObjectID, _ address: inout AudioObjectPropertyAddress,
                                    into value: inout Value) -> Bool {
        guard AudioObjectHasProperty(object, &address) else { return false }
        var size = UInt32(MemoryLayout<Value>.size)
        return AudioObjectGetPropertyData(object, &address, 0, nil, &size, &value) == noErr
    }
}
