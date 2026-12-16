import Foundation
import AVFoundation

struct Microphone: Identifiable, Equatable {
    let id: String
    let name: String
    static let preference = "microphoneUID"

    static func inputs() -> [Microphone] {
        AVCaptureDevice.DiscoverySession(deviceTypes: [.microphone, .external], mediaType: .audio,
                                         position: .unspecified).devices.map {
            Microphone(id: $0.uniqueID, name: $0.localizedName)
        }
    }

    /// An explicitly selected but disconnected input must not silently switch
    /// to another microphone.
    static func resolve(_ uid: String) -> AVCaptureDevice? {
        let device = uid.isEmpty ? AVCaptureDevice.default(for: .audio) : AVCaptureDevice(uniqueID: uid)
        guard let device, device.hasMediaType(.audio), device.isConnected else { return nil }
        return device
    }
}

/// Measures the input before echo suppression. No audio samples are retained.
struct MicrophoneSignal {
    private(set) var frames = 0
    private(set) var peak: Float = 0
    private var lastSignal: Double?
    mutating func observe(_ samples: UnsafeBufferPointer<Float>, now: Double) {
        frames += samples.count
        var amplitude: Float = 0
        for sample in samples where sample.isFinite { amplitude = max(amplitude, abs(sample)) }
        peak = max(peak, amplitude)
        if amplitude > 0.000001 { lastSignal = now }
    }
    func silent(since start: Double, now: Double) -> Bool {
        now - (lastSignal ?? start) >= 5
    }
}
