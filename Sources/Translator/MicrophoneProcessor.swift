import Foundation

/// Per-stream state for mono Int16 PCM, owned by SpeechInput under its lock.
/// Shared by the automatic caption paths. Only the microphone gets the
/// high-pass filter and background attenuation. Keep every PCM sample.
struct MicrophoneProcessor {
    private let microphone: Bool
    private let rate: Double
    private let frameSize: Int
    private let b0, a1, a2: Double
    private var z1 = 0.0, z2 = 0.0
    private var power = 0.0, peak = 0.0
    private var samples = 0
    private var gain = 1.0, roomGain = 1.0
    private var floor = 0.001, level = 0.025
    private var initialized = false
    private var speaking = false
    private var silent = 0.0
    // A speculative endpoint for the auxiliary recognizer. It must never
    // cause Apple to finalize or change the samples delivered to it.
    private(set) var reviewSpan: (start: Double, end: Double)?
    private var streamTime = 0.0
    private var quietSum = 0.0, quietPower = 0.0
    private var voiced = 0.0, quiet = 0.0, elapsed = 0.0

    init(sampleRate: Double, microphone: Bool = true) {
        self.microphone = microphone
        rate = sampleRate
        frameSize = max(1, Int((sampleRate / 100).rounded()))
        // Second-order Butterworth high-pass for desk vibration and low hum.
        let k = tan(.pi * min(110 / sampleRate, 0.2))
        let scale = 1 / (1 + sqrt(2) * k + k * k)
        b0 = scale
        a1 = 2 * (k * k - 1) * scale
        a2 = (1 - sqrt(2) * k + k * k) * scale
    }

    /// Return the position in this buffer of the latest requested boundary.
    mutating func process(_ pcm: UnsafeMutableBufferPointer<Int16>) -> Int? {
        reviewSpan = nil
        var boundary: Int?
        for i in pcm.indices {
            let input = Double(pcm[i]) / 32768
            let high = b0 * input + z1
            z1 = z2 - 2 * b0 * input - a1 * high
            z2 = b0 * input - a2 * high
            let signal = microphone ? high : input
            power += signal * signal
            peak = max(peak, abs(signal))
            let amplified = signal * gain * (microphone ? roomGain : 1)
            // A smooth knee avoids wrapping Int16 when someone speaks nearby.
            let magnitude = abs(amplified)
            let limited = magnitude < 0.8 ? magnitude : 0.8 + 0.2 * tanh(5 * (magnitude - 0.8))
            pcm[i] = Int16((amplified < 0 ? -limited : limited) * 32767)
            samples += 1
            if samples == frameSize {
                if observe(rms: sqrt(power / Double(samples)), peak: peak, dt: Double(samples) / rate) {
                    boundary = i + 1
                }
                samples = 0; power = 0; peak = 0
            }
        }
        return boundary
    }

    private mutating func observe(rms: Double, peak: Double, dt: Double) -> Bool {
        // Track the lower envelope. Speech must not raise the noise estimate
        // as quickly as a sustained change in the room's background level.
        if !initialized {
            floor = min(0.003, max(0.00008, rms))
            initialized = true
        }
        let time = rms < floor ? 0.10 : (rms < floor * 2.2 ? 0.45 : 6.0)
        floor += (min(rms, floor * 2) - floor) * min(1, dt / time)
        floor = min(0.015, max(0.000045, floor))
        speaking = rms > max(0.00016, floor * (speaking ? 1.48 : 2.25))

        // If the next phrase begins before the normal hangover, use the
        // preceding trough instead of cutting in the middle of a later word.
        // A return to steady room noise is a stronger boundary than a
        // fluctuating weak syllable. Check relative spread in the trough,
        // independently of the microphone's gain, before taking a short cut.
        let frames = max(1, quiet / dt)
        let mean = quietSum / frames
        let variance = max(0, quietPower / frames - mean * mean)
        let audibleRoom = microphone && mean > 0.0005
        let steady = audibleRoom && variance < 0.16 * mean * mean
        // Noise-gated streams can fall well below the measured background.
        // A sustained deep gap is stronger evidence than a weak syllable.
        let deepGap = silent >= 0.12
        let valley = deepGap || steady || elapsed >= 5 ? 0.14 : (audibleRoom ? 0.19 : 0.24)
        let resumed = speaking && elapsed >= 1.2 && quiet >= valley && voiced >= 0.60
        if resumed { voiced = 0; elapsed = 0 }
        if speaking {
            voiced += dt
            quiet = 0; silent = 0; quietSum = 0; quietPower = 0
            if voiced >= 0.05 {
                level += (rms - level) * min(1, dt / (rms > level ? 0.08 : 0.9))
            }
        } else {
            quiet += dt
            silent = rms < min(0.00008, level / 500) ? silent + dt : 0
            quietSum += rms; quietPower += rms * rms
        }
        // Gently attenuate steady room sound after a pause. Keep every sample
        // and restore the level within one frame when speech resumes.
        let target = quiet > 0.12 ? 0.25 : 1.0
        roomGain += (target - roomGain) * min(1, dt / (target > roomGain ? 0.01 : 0.08))
        // Limit gain both by the estimated speech level and the noise floor.
        // Never increase it from a click or from silence.
        let boost = (microphone ? 0.060 : 0.025) / max(level, 0.001)
        let desired = min(14, max(microphone ? 0.5 : 1, boost), 0.012 / floor, 0.92 / max(peak, 0.001))
        if desired < gain || (speaking && voiced >= 0.08) {
            gain += (max(0.5, desired) - gain) * min(1, dt / (desired < gain ? 0.035 : 0.4))
        }

        streamTime += dt
        if voiced > 0 { elapsed += dt }
        if quiet >= 0.13 && quiet - dt < 0.13 && voiced >= 0.40 && elapsed >= 0.68 {
            reviewSpan = (streamTime - elapsed, streamTime - quiet)
        }
        if resumed { return true }
        // Short pauses within a sentence are common. Prefer an actual gap
        // near a long segment's end over chopping at a fixed interval.
        let pause = elapsed >= 7 ? 0.09 : (elapsed >= 5 ? 0.27 : 0.48)
        guard quiet >= pause || elapsed >= 8.6 else { return false }
        let cut = voiced >= 0.14
        voiced = 0; elapsed = 0; quiet = 0; silent = 0; quietSum = 0; quietPower = 0
        return cut
    }
}
