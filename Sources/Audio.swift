import AVFoundation
import Foundation
import Speech
import Synchronization

typealias AudioStream = AsyncThrowingStream<AnalyzerInput, Error>

/// This is also the input to the offline integration test. Every buffer given to
/// Speech owns its memory independently of AVFoundation's capture buffer pool.
enum AudioPCM {
    static func settings(rate: Double) -> [String: Any] {
        [
            AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: rate,
            AVNumberOfChannelsKey: 1, AVLinearPCMBitDepthKey: 16,
            AVLinearPCMIsBigEndianKey: false, AVLinearPCMIsFloatKey: false,
            AVLinearPCMIsNonInterleaved: false
        ]
    }

    static func read(_ sample: CMSampleBuffer, rate: Double) throws -> AVAudioPCMBuffer {
        let frames = CMSampleBufferGetNumSamples(sample)
        guard frames > 0, frames <= Int(Int32.max),
              let description = CMSampleBufferGetFormatDescription(sample),
              let asbd = CMAudioFormatDescriptionGetStreamBasicDescription(description)?.pointee,
              asbd.mFormatID == kAudioFormatLinearPCM, asbd.mBitsPerChannel == 16,
              asbd.mChannelsPerFrame == 1, asbd.mSampleRate == rate,
              asbd.mFormatFlags & kAudioFormatFlagIsBigEndian == 0,
              asbd.mFormatFlags & kAudioFormatFlagIsSignedInteger != 0,
              let format = AVAudioFormat(commonFormat: .pcmFormatInt16, sampleRate: rate,
                                         channels: 1, interleaved: true),
              let pcm = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(frames))
        else { throw DictationFailure.format }

        pcm.frameLength = AVAudioFrameCount(frames)
        let status = CMSampleBufferCopyPCMDataIntoAudioBufferList(sample, at: 0, frameCount: Int32(frames),
                                                                 into: pcm.mutableAudioBufferList)
        guard status == noErr else { throw DictationFailure.format }
        return pcm
    }

    static func level(_ pcm: AVAudioPCMBuffer) -> Double {
        guard let values = pcm.int16ChannelData?[0], pcm.frameLength > 0 else { return 0 }
        var sum: Double = 0
        for index in 0..<Int(pcm.frameLength) {
            let value = Double(values[index]) / 32_768
            sum += value * value
        }
        let db = 10 * log10(max(1e-10, sum / Double(pcm.frameLength)))
        return min(1, max(0, (db + 57) / 48))
    }
}

/// All mutable capture objects live on the single capture queue. Only the
/// thread-safe stream continuation and the stop signal cross queues.
final class Microphone: NSObject, AVCaptureAudioDataOutputSampleBufferDelegate, @unchecked Sendable {
    private let queue = DispatchQueue(label: "local.suisheng.capture", qos: .userInitiated)
    private let stopped = Mutex(false)
    private let rate: Double
    private let sink: AudioStream.Continuation
    private let meter: @MainActor @Sendable (Double) -> Void
    private var capture: AVCaptureSession?
    private var output: AVCaptureAudioDataOutput?
    private var lastMeterTime: TimeInterval = 0
    private var lastFrame: TimeInterval = 0
    private var guardTimer: DispatchSourceTimer?

    init(rate: Double, sink: AudioStream.Continuation, meter: @escaping @MainActor @Sendable (Double) -> Void) {
        self.rate = rate
        self.sink = sink
        self.meter = meter
    }

    func start() {
        queue.async { [self] in
            guard !stopped.withLock({ $0 }) else { return }
            do {
                guard AVCaptureDevice.authorizationStatus(for: .audio) == .authorized,
                      let device = AVCaptureDevice.default(for: .audio) else { throw DictationFailure.noInput }
                let session = AVCaptureSession()
                let input = try AVCaptureDeviceInput(device: device)
                let output = AVCaptureAudioDataOutput()
                guard session.canAddInput(input) else { throw DictationFailure.noInput }
                session.addInput(input)
                guard session.canAddOutput(output) else { throw DictationFailure.noInput }
                session.addOutput(output)
                output.audioSettings = AudioPCM.settings(rate: rate)
                output.setSampleBufferDelegate(self, queue: queue)
                guard !stopped.withLock({ $0 }) else {
                    output.setSampleBufferDelegate(nil, queue: nil)
                    return
                }
                self.capture = session
                self.output = output
                session.startRunning()
                guard session.isRunning else { throw DictationFailure.noInput }
                lastFrame = ProcessInfo.processInfo.systemUptime
                let timer = DispatchSource.makeTimerSource(queue: queue)
                timer.schedule(deadline: .now() + 3, repeating: 1)
                timer.setEventHandler { [weak self] in
                    guard let self, ProcessInfo.processInfo.systemUptime - self.lastFrame > 2.5 else { return }
                    self.stop(error: self.lastMeterTime == 0 ? .noInput : .interrupted)
                }
                guardTimer = timer
                timer.resume()
            } catch {
                stop(error: .noInput)
            }
        }
    }

    func captureOutput(_ output: AVCaptureOutput, didOutput sampleBuffer: CMSampleBuffer,
                       from connection: AVCaptureConnection) {
        guard !stopped.withLock({ $0 }), CMSampleBufferGetNumSamples(sampleBuffer) > 0 else { return }
        do {
            let pcm = try AudioPCM.read(sampleBuffer, rate: rate)
            lastFrame = ProcessInfo.processInfo.systemUptime
            if lastFrame - lastMeterTime >= 0.045 {
                lastMeterTime = lastFrame
                let volume = AudioPCM.level(pcm)
                Task { @MainActor [meter] in meter(volume) }
            }
            switch sink.yield(AnalyzerInput(buffer: pcm)) {
            case .enqueued: break
            case .dropped: stop(error: .busy)
            case .terminated: stop()
            @unknown default: stop(error: .interrupted)
            }
        } catch {
            stop(error: .format)
        }
    }

    func stop(error: DictationFailure? = nil) {
        let first = stopped.withLock { flag in
            guard !flag else { return false }
            flag = true
            return true
        }
        guard first else { return }
        if let error { sink.finish(throwing: error) }
        else { sink.finish() }
        queue.async { [self] in
            guardTimer?.cancel()
            guardTimer = nil
            output?.setSampleBufferDelegate(nil, queue: nil)
            capture?.stopRunning()
            capture = nil
            output = nil
        }
    }
}
