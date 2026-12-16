import Foundation
import AVFoundation
import ScreenCaptureKit
import CoreMedia

final class AudioCapture: NSObject, SCStreamOutput, SCStreamDelegate, AVCaptureAudioDataOutputSampleBufferDelegate, @unchecked Sendable {
    private var microphoneSession: AVCaptureSession?
    private var stream: SCStream?
    private var picker: SystemAudioPicker?
    private var micSignal = MicrophoneSignal()
    private(set) var microphoneName = ""
    private(set) var microphoneStarted: Double?
    var signal: MicrophoneSignal { lock.withLock { micSignal } }
    private let audioQueue = DispatchQueue(label: "caption.audio", qos: .userInitiated)
    private let lock = NSLock()
    private var converter: AVAudioConverter?
    private var inputFormat: AVAudioFormat?
    private var conversionBuffer: AVAudioPCMBuffer?
    /// System audio is a stereo program mix: fold both channels into the mono
    /// recognizer input. AVAudioConverter otherwise remaps, keeping only the left
    /// channel. The microphone keeps channel 0, its capsule on multichannel inputs.
    private var downmix = false
    private let output = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: 16000, channels: 1, interleaved: false)!
    var onPCM: ((Data) -> Void)?
    var onError: ((String) -> Void)?
    /// Meeting mode deliberately does not use macOS voice processing (echo
    /// cancellation): on a MacBook Pro with built-in mic and speakers it failed
    /// with -10875 and left the input device delivering no audio (2026-11-24).
    /// Echo of the other side is filtered from the text instead (EchoFilter).
    @MainActor func startMicrophone(uid: String = "") async throws {
        let permission = AsyncStream<Bool> { continuation in
            AVCaptureDevice.requestAccess(for: .audio) { granted in
                continuation.yield(granted); continuation.finish()
            }
        }
        var iterator = permission.makeAsyncIterator()
        let granted = await iterator.next() ?? false
        try Task.checkCancellation()
        guard granted else { throw NSError(domain:"麦克风权限未开启，请在系统设置 → 隐私与安全性 → 麦克风中允许雪笺。",code:1) }
        guard let device = Microphone.resolve(uid) else {
            throw NSError(domain:"所选麦克风未连接，请在音频来源菜单重新选择麦克风。", code:3)
        }
        microphoneName = device.localizedName
        let input = try AVCaptureDeviceInput(device: device)
        let session = AVCaptureSession()
        let audio = AVCaptureAudioDataOutput()
        guard session.canAddInput(input) else { throw NSError(domain:"无法打开麦克风 \(device.localizedName)", code:4) }
        session.addInput(input)
        guard session.canAddOutput(audio) else { throw NSError(domain:"无法接收麦克风音频", code:5) }
        session.addOutput(audio)
        audio.setSampleBufferDelegate(self, queue: audioQueue)
        microphoneSession = session
        let started = await withCheckedContinuation { continuation in
            audioQueue.async { [self] in
                microphoneSession?.startRunning()
                continuation.resume(returning: microphoneSession?.isRunning == true)
            }
        }
        try Task.checkCancellation()
        guard started else { throw NSError(domain:"麦克风启动失败，请检查输入设备。", code:6) }
        microphoneStarted = ProcessInfo.processInfo.systemUptime
    }
    @MainActor func startSystem() async throws {
        let selection = SystemAudioPicker(); picker = selection
        let filter = try await selection.choose()
        try Task.checkCancellation()
        let config = SCStreamConfiguration()
        config.capturesAudio = true; config.excludesCurrentProcessAudio = true
        config.sampleRate = 48000; config.channelCount = 2
        config.width = 2; config.height = 2; config.minimumFrameInterval = CMTime(value: 1, timescale: 1)
        config.queueDepth = 3; config.showsCursor = false
        lock.withLock { downmix = true }
        let capture = SCStream(filter: filter, configuration: config, delegate: self)
        try capture.addStreamOutput(self, type: .audio, sampleHandlerQueue: audioQueue)
        stream = capture; try await capture.startCapture()
    }
    @MainActor func stop() async {
        if microphoneSession != nil {
            await withCheckedContinuation { (continuation: CheckedContinuation<Void,Never>) in
                audioQueue.async { [self] in
                    microphoneSession?.stopRunning()
                    microphoneSession = nil
                    continuation.resume()
                }
            }
        }
        if let s = stream { try? await s.stopCapture() }; stream = nil
        await MainActor.run { self.picker?.cancel(); self.picker = nil }
        lock.withLock { converter = nil; inputFormat = nil; conversionBuffer = nil }
    }
    private func convert(_ buffer: AVAudioPCMBuffer) {
        lock.lock(); defer { lock.unlock() }
        if inputFormat != buffer.format {
            inputFormat = buffer.format
            converter = AVAudioConverter(from: buffer.format, to: output)
            converter?.downmix = downmix
            conversionBuffer = nil
        }
        guard let converter else { return }
        let count = AVAudioFrameCount(ceil(Double(buffer.frameLength) * 16000 / buffer.format.sampleRate) + 32)
        if conversionBuffer == nil || conversionBuffer!.frameCapacity < count {
            conversionBuffer = AVAudioPCMBuffer(pcmFormat:output,frameCapacity:count)
        }
        guard let target = conversionBuffer else { return }
        target.frameLength = 0
        var supplied = false; var error: NSError?
        converter.convert(to: target, error: &error) { _, status in
            if supplied { status.pointee = .noDataNow; return nil }
            supplied = true; status.pointee = .haveData; return buffer
        }
        if let error { onError?(error.localizedDescription); return }
        if let pointer = target.floatChannelData?[0], target.frameLength > 0 {
            if !downmix {
                micSignal.observe(UnsafeBufferPointer(start: pointer, count: Int(target.frameLength)),
                                  now: ProcessInfo.processInfo.systemUptime)
            }
            onPCM?(Data(bytes: pointer, count: Int(target.frameLength) * 4))
        }
    }
    func stream(_ stream: SCStream, didOutputSampleBuffer sampleBuffer: CMSampleBuffer, of type: SCStreamOutputType) {
        if type == .audio { receive(sampleBuffer) }
    }
    func captureOutput(_ output: AVCaptureOutput, didOutput sampleBuffer: CMSampleBuffer, from connection: AVCaptureConnection) {
        receive(sampleBuffer)
    }
    private func receive(_ sampleBuffer: CMSampleBuffer) {
        guard sampleBuffer.isValid, sampleBuffer.numSamples > 0,
              let description = sampleBuffer.formatDescription else { return }
        let format = AVAudioFormat(cmAudioFormatDescription: description)
        guard let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(sampleBuffer.numSamples)) else { return }
        buffer.frameLength = buffer.frameCapacity
        let status = CMSampleBufferCopyPCMDataIntoAudioBufferList(sampleBuffer, at: 0, frameCount: Int32(sampleBuffer.numSamples), into: buffer.mutableAudioBufferList)
        if status == noErr { convert(buffer) } else { onError?("音频格式转换失败：\(status)") }
    }
    func stream(_ stream: SCStream, didStopWithError error: Error) { onError?(error.localizedDescription) }
}
