import AVFoundation
import MediaToolbox

/// Lets Apple's engine go past 100% volume, like VLC's 200%: an audio tap multiplies the samples
/// and soft-clips them so loud scenes don't crackle.
enum AudioBoost {
    final class Gain { var value: Float = 1; var isFloat = true }

    static func attach(to item: AVPlayerItem, asset: AVAsset, gain: Gain) {
        let tracks = asset.tracks(withMediaType: .audio)
        guard !tracks.isEmpty else { return }
        let params: [AVAudioMixInputParameters] = tracks.compactMap { track in
            guard let tap = makeTap(gain) else { return nil }
            let p = AVMutableAudioMixInputParameters(track: track)
            p.audioTapProcessor = tap
            return p
        }
        let mix = AVMutableAudioMix()
        mix.inputParameters = params
        item.audioMix = mix
    }

    private static func makeTap(_ gain: Gain) -> MTAudioProcessingTap? {
        var callbacks = MTAudioProcessingTapCallbacks(
            version: kMTAudioProcessingTapCallbacksVersion_0,
            clientInfo: Unmanaged.passRetained(gain).toOpaque(),
            init: { _, clientInfo, storageOut in storageOut.pointee = clientInfo },
            finalize: { tap in Unmanaged<Gain>.fromOpaque(MTAudioProcessingTapGetStorage(tap)).release() },
            prepare: { tap, _, format in
                let g = Unmanaged<Gain>.fromOpaque(MTAudioProcessingTapGetStorage(tap)).takeUnretainedValue()
                g.isFloat = format.pointee.mFormatFlags & kAudioFormatFlagIsFloat != 0 && format.pointee.mBitsPerChannel == 32
            },
            unprepare: nil,
            process: { tap, frames, _, buffers, framesOut, flagsOut in
                guard MTAudioProcessingTapGetSourceAudio(tap, frames, buffers, flagsOut, nil, framesOut) == noErr else { return }
                let g = Unmanaged<Gain>.fromOpaque(MTAudioProcessingTapGetStorage(tap)).takeUnretainedValue()
                let k = g.value
                guard k > 1.001, g.isFloat else { return }
                for buf in UnsafeMutableAudioBufferListPointer(buffers) {
                    guard let data = buf.mData else { continue }
                    let n = Int(buf.mDataByteSize) / MemoryLayout<Float>.size
                    let s = data.assumingMemoryBound(to: Float.self)
                    for i in 0..<n {
                        let x = s[i] * k
                        // Soft knee above 0.8 instead of a hard clip.
                        let a = abs(x)
                        s[i] = a <= 0.8 ? x : (x < 0 ? -1 : 1) * (0.8 + 0.2 * tanh((a - 0.8) / 0.2))
                    }
                }
            })
        var tap: MTAudioProcessingTap?
        let err = MTAudioProcessingTapCreate(kCFAllocatorDefault, &callbacks, kMTAudioProcessingTapCreationFlag_PostEffects, &tap)
        return err == noErr ? tap : nil
    }
}
