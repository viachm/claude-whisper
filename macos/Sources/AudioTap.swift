import AVFoundation
import ObjCException

/// Taps the microphone of an AVAudioEngine. While the microphone is being switched, or when the
/// chosen one has no input, AVAudioEngine raises an Objective-C exception from `installTap`
/// instead of returning an error, and that would end the app; here it becomes a thrown error.
enum AudioTap {
    struct Unavailable: LocalizedError {
        let reason: String
        var errorDescription: String? { "microphone unavailable: \(reason)" }
    }

    /// Installs the tap in the format the microphone delivers now and returns that format.
    @discardableResult
    static func install(on input: AVAudioInputNode, bufferSize: AVAudioFrameCount,
                        block: @escaping AVAudioNodeTapBlock) throws -> AVAudioFormat {
        let format = input.outputFormat(forBus: 0)
        guard format.sampleRate > 0, format.channelCount > 0 else {
            throw Unavailable(reason: "no input (\(Int(format.sampleRate)) Hz, \(format.channelCount) ch)")
        }
        do {
            try ObjCException.catching {
                input.installTap(onBus: 0, bufferSize: bufferSize, format: format, block: block)
            }
        } catch {
            throw Unavailable(reason: error.localizedDescription)
        }
        return format
    }
}
