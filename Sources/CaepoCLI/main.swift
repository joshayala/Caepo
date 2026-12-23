import Foundation
import CCaepoAudio

struct BenchmarkConfig {
    let name: String
    let mode: CaepoLatencyMode
}

func runBenchmark(_ config: BenchmarkConfig, sampleRate: Double = 48000, hostFrames: Int = 512, seconds: Double = 4.0) {
    guard let dsp = caepo_dsp_create(sampleRate, hostFrames, config.mode) else {
        print("[\(config.name)] Failed to create DSP")
        return
    }
    defer { caepo_dsp_destroy(dsp) }

    caepo_dsp_set_pitch(dsp, 5.0, 0.0) // +5 semitones
    caepo_dsp_set_formant_preserved(dsp, true)
    caepo_dsp_set_limiter_enabled(dsp, true)

    let totalFrames = Int(sampleRate * seconds)
    let impulsePos = Int(sampleRate * 0.5) // 500 ms in

    var inL = [Float](repeating: 0, count: hostFrames)
    var inR = [Float](repeating: 0, count: hostFrames)
    var outL = [Float](repeating: 0, count: hostFrames)
    var outR = [Float](repeating: 0, count: hostFrames)

    var firstImpulseOut: Int? = nil
    var maxOutPeak: Float = 0
    var worstGR: Float = 0

    // Measure wall-clock CPU time for polyphonic chord + transient signal
    var phase1 = 0.0
    var phase2 = 0.0
    var phase3 = 0.0

    let start = CFAbsoluteTimeGetCurrent()
    var processed = 0
    while processed < totalFrames {
        let count = min(hostFrames, totalFrames - processed)
        for i in 0..<count {
            let idx = processed + i
            // First 1.0s: silence + sharp impulse at 0.5s to measure real end-to-end latency.
            // After 1.0s: dense stereo polyphonic chord + periodic percussive bursts.
            if idx < Int(sampleRate * 1.0) {
                let s: Float = (idx >= impulsePos && idx < impulsePos + 4) ? 0.95 : 0.0
                inL[i] = s
                inR[i] = s
            } else {
                phase1 += 220.0 / sampleRate
                phase2 += 277.18 / sampleRate
                phase3 += 329.63 / sampleRate
                let tone = 0.30 * sin(2.0 * .pi * phase1)
                         + 0.25 * sin(2.0 * .pi * phase2)
                         + 0.25 * sin(2.0 * .pi * phase3)
                let burst = (idx % Int(sampleRate * 0.25) < 60) ? 0.45 : 0.0
                inL[i] = Float(tone + burst)
                inR[i] = Float(tone * 0.95 - burst * 0.6)
            }
        }

        caepo_dsp_process(dsp, inL, inR, &outL, &outR, count)

        for i in 0..<count {
            let idx = processed + i
            let peak = max(abs(outL[i]), abs(outR[i]))
            if idx >= impulsePos && idx < Int(sampleRate * 1.0) && firstImpulseOut == nil && peak > 0.05 {
                firstImpulseOut = idx
            }
            if peak > maxOutPeak {
                maxOutPeak = peak
            }
        }

        var metrics = CaepoDSPMetrics()
        caepo_dsp_get_metrics(dsp, &metrics)
        if metrics.gainReductionDB < worstGR {
            worstGR = metrics.gainReductionDB
        }

        processed += count
    }
    let elapsed = CFAbsoluteTimeGetCurrent() - start

    var metrics = CaepoDSPMetrics()
    caepo_dsp_get_metrics(dsp, &metrics)

    let measuredDelaySamples = firstImpulseOut.map { $0 - impulsePos } ?? -1
    let measuredDelayMs = measuredDelaySamples >= 0 ? Double(measuredDelaySamples) * 1000.0 / sampleRate : -1.0
    let cpuPct = (elapsed / seconds) * 100.0
    let peakDB = 20.0 * log10(max(maxOutPeak, 1e-6))

    config.name.withCString { cName in
        print(String(
            format: "[%-24s] v%d | reported: %5.1f ms (%5zu smp) | measured impulse: %5.1f ms (%5d smp) | CPU: %4.1f%% | outPeak: %5.2f dBFS | maxGR: %5.2f dB",
            cName,
            metrics.engineVersion,
            metrics.algorithmicLatencyMs,
            metrics.algorithmicLatencySamples,
            measuredDelayMs,
            measuredDelaySamples,
            cpuPct,
            peakDB,
            worstGR
        ))
    }
}

let configs = [
    BenchmarkConfig(name: "Video (LiveShifter S)", mode: CAEPO_LATENCY_VIDEO),
    BenchmarkConfig(name: "Music (R3 Stretcher)", mode: CAEPO_LATENCY_MUSIC),
]

print("=== Caepo Rubber Band R3 Benchmark (48 kHz, +5 st, formants ON, limiter ON) ===")
for c in configs {
    runBenchmark(c)
}
