import Foundation
import AVFoundation
import Speech
import CoreMedia
@main struct Probe {
    static func main() {
        setbuf(stdout,nil)
        let kind = CommandLine.arguments.last == "int16" ? AVAudioCommonFormat.pcmFormatInt16 : .pcmFormatFloat32
        print("allocating buffer, kind: \(kind.rawValue)")
        let f = AVAudioFormat(commonFormat: kind, sampleRate: 16000, channels: 1, interleaved: false)!
        let b = AVAudioPCMBuffer(pcmFormat: f, frameCapacity: 160)!
        b.frameLength = 160
        print("created buffer. Constructing AnalyzerInput next")
        let input = AnalyzerInput(buffer:b, bufferStartTime: CMTime.zero)
        print("AnalyzerInput created, time: \(String(describing: input.bufferStartTime))")
    }
}
