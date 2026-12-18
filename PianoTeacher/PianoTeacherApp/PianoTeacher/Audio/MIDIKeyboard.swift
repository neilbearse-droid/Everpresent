import AVFoundation
import CoreMIDI
import Foundation

/// A digital piano or MIDI keyboard, plugged in by USB or paired over
/// Bluetooth. Listens to every MIDI source and reports key presses with
/// their velocity and host time (the same clock as the microphone).
///
/// CoreMIDI calls back on its own thread; `onNote` and `onChange` are
/// handed the data there and hop to the main actor themselves.
final class MIDIKeyboard: @unchecked Sendable {
    typealias NoteHandler = @Sendable (_ midi: Int, _ velocity: Int, _ time: TimeInterval) -> Void
    typealias ChangeHandler = @Sendable (_ name: String?) -> Void

    private var client = MIDIClientRef()
    private var port = MIDIPortRef()
    private var started = false
    private let lock = NSLock()
    private var onNote: NoteHandler?
    private var onChange: ChangeHandler?

    func start(onNote: @escaping NoteHandler, onChange: @escaping ChangeHandler) {
        lock.lock(); defer { lock.unlock() }
        guard !started else { return }
        self.onNote = onNote
        self.onChange = onChange
        let status = MIDIClientCreateWithBlock("Piano Teacher" as CFString, &client) { [weak self] message in
            // A keyboard plugged in or unplugged, or a Bluetooth one paired.
            if message.pointee.messageID == .msgSetupChanged { self?.connectAll() }
        }
        guard status == noErr else { return }
        let portStatus = MIDIInputPortCreateWithProtocol(client, "Keys" as CFString, ._1_0, &port) { [weak self] list, _ in
            self?.receive(list)
        }
        guard portStatus == noErr else { return }
        started = true
        connectAllLocked()
    }

    private func connectAll() {
        lock.lock(); defer { lock.unlock() }
        connectAllLocked()
    }

    /// Connects every source (connecting twice is harmless) and reports the
    /// first keyboard's name, or nil when none is plugged in.
    private func connectAllLocked() {
        var names: [String] = []
        for i in 0..<MIDIGetNumberOfSources() {
            let source = MIDIGetSource(i)
            guard source != 0 else { continue }
            MIDIPortConnectSource(port, source, nil)
            if let name = Self.name(of: source) { names.append(name) }
        }
        onChange?(names.first)
    }

    private static func name(of endpoint: MIDIEndpointRef) -> String? {
        var cf: Unmanaged<CFString>?
        guard MIDIObjectGetStringProperty(endpoint, kMIDIPropertyDisplayName, &cf) == noErr,
              let s = cf?.takeRetainedValue() as String?, !s.isEmpty else { return nil }
        // The iPad's own network session isn't a keyboard.
        return s.lowercased().contains("network") ? nil : s
    }

    /// Universal MIDI Packets, MIDI 1.0 channel voice messages (type 2).
    private func receive(_ list: UnsafePointer<MIDIEventList>) {
        guard let onNote = lock.withLock({ self.onNote }) else { return }
        for packet in list.unsafeSequence() {
            let stamp = packet.pointee.timeStamp
            let time = AVAudioTime.seconds(forHostTime: stamp == 0 ? mach_absolute_time() : stamp)
            let count = Int(packet.pointee.wordCount)
            withUnsafeBytes(of: packet.pointee.words) { raw in
                let words = raw.bindMemory(to: UInt32.self)
                for i in 0..<min(count, words.count) {
                    let w = words[i]
                    guard w >> 28 == 0x2 else { continue }
                    let status = (w >> 16) & 0xF0
                    let note = Int((w >> 8) & 0x7F)
                    let velocity = Int(w & 0x7F)
                    // Note on with velocity 0 is a note off.
                    if status == 0x90 && velocity > 0 { onNote(note, velocity, time) }
                }
            }
        }
    }
}
