#include "include/CaepoDSP.h"
#include "LockFreeRingBuffer.hpp"

#include <rubberband/RubberBandLiveShifter.h>
#include <rubberband/RubberBandStretcher.h>

#include <algorithm>
#include <atomic>
#include <cmath>
#include <cstdint>
#include <cstring>
#include <memory>
#include <vector>

namespace {

inline float dbToLinear(float db) {
    return std::pow(10.0f, db / 20.0f);
}

inline float linearToDb(float lin) {
    return 20.0f * std::log10(std::max(lin, 1e-6f));
}

// Fast stereo-linked lookahead peak limiter.
// Uses a sliding window maximum over ~2.5 ms lookahead with smooth exponential release.
// Zero allocations during process().
class StereoLookaheadLimiter {
public:
    void configure(double sampleRate, float ceilingDB = -0.3f, float lookaheadMs = 2.5f, float releaseMs = 60.0f) {
        m_sampleRate = sampleRate;
        m_ceiling = dbToLinear(ceilingDB);
        m_lookaheadSamples = std::max<size_t>(1, static_cast<size_t>(std::lround(sampleRate * lookaheadMs * 0.001)));
        m_delayL.assign(m_lookaheadSamples, 0.0f);
        m_delayR.assign(m_lookaheadSamples, 0.0f);
        m_peakRing.assign(m_lookaheadSamples, 0.0f);
        m_writePos = 0;

        // Release coefficient per sample.
        const double releaseSamples = std::max(1.0, sampleRate * releaseMs * 0.001);
        m_releaseCoeff = static_cast<float>(std::exp(-1.0 / releaseSamples));

        // Attack coefficient reaches target within lookahead window.
        const double attackSamples = std::max(1.0, static_cast<double>(m_lookaheadSamples) * 0.5);
        m_attackCoeff = static_cast<float>(std::exp(-1.0 / attackSamples));

        reset();
    }

    size_t lookaheadSamples() const { return m_lookaheadSamples; }

    void reset() {
        std::fill(m_delayL.begin(), m_delayL.end(), 0.0f);
        std::fill(m_delayR.begin(), m_delayR.end(), 0.0f);
        std::fill(m_peakRing.begin(), m_peakRing.end(), 0.0f);
        m_writePos = 0;
        m_gain = 1.0f;
        m_smoothedTarget = 1.0f;
        m_maxReductionDB = 0.0f;
    }

    void process(float* left, float* right, size_t count, bool enabled) {
        float minGain = 1.0f;
        for (size_t i = 0; i < count; ++i) {
            const float inL = left[i];
            const float inR = right[i];

            const float delayedL = m_delayL[m_writePos];
            const float delayedR = m_delayR[m_writePos];

            m_delayL[m_writePos] = inL;
            m_delayR[m_writePos] = inR;

            const float absPeak = std::max(std::fabs(inL), std::fabs(inR));
            m_peakRing[m_writePos] = absPeak;

            m_writePos = (m_writePos + 1) % m_lookaheadSamples;

            if (!enabled) {
                // Keep delay buffer aligned even when limiter is off, just relax gain to 1.
                m_gain += (1.0f - m_gain) * 0.005f;
                left[i] = delayedL;
                right[i] = delayedR;
                continue;
            }

            // Compute required peak gain over lookahead window (lookahead <= ~128 samples).
            float windowPeak = 0.0f;
            for (size_t k = 0; k < m_lookaheadSamples; ++k) {
                if (m_peakRing[k] > windowPeak) {
                    windowPeak = m_peakRing[k];
                }
            }

            float targetGain = 1.0f;
            if (windowPeak > m_ceiling) {
                targetGain = m_ceiling / windowPeak;
            }

            // Smooth attack down to target, smooth exponential release back up.
            if (targetGain < m_smoothedTarget) {
                m_smoothedTarget = targetGain + m_attackCoeff * (m_smoothedTarget - targetGain);
            } else {
                m_smoothedTarget = targetGain + m_releaseCoeff * (m_smoothedTarget - targetGain);
            }

            // Hard safety clamp ensures delayed sample never exceeds ceiling.
            const float delayedPeak = std::max(std::fabs(delayedL), std::fabs(delayedR));
            float appliedGain = m_smoothedTarget;
            if (delayedPeak * appliedGain > m_ceiling && delayedPeak > 0.0f) {
                appliedGain = m_ceiling / delayedPeak;
                m_smoothedTarget = appliedGain;
            }

            m_gain = appliedGain;
            if (appliedGain < minGain) {
                minGain = appliedGain;
            }

            left[i] = delayedL * appliedGain;
            right[i] = delayedR * appliedGain;
        }
        m_maxReductionDB = linearToDb(minGain); // negative or 0 dB
    }

    float lastGainReductionDB() const { return m_maxReductionDB; }

private:
    double m_sampleRate = 48000.0;
    float m_ceiling = 0.966f;
    float m_attackCoeff = 0.5f;
    float m_releaseCoeff = 0.999f;
    float m_gain = 1.0f;
    float m_smoothedTarget = 1.0f;
    float m_maxReductionDB = 0.0f;
    size_t m_lookaheadSamples = 120;
    size_t m_writePos = 0;
    std::vector<float> m_delayL;
    std::vector<float> m_delayR;
    std::vector<float> m_peakRing;
};

// Encapsulates either a RubberBandLiveShifter (fixed block, lowest R3 latency)
// or a RubberBandStretcher (R3 full multi-resolution) with pre-allocated scratch buffers.
struct ShifterSlot {
    CaepoLatencyMode mode = CAEPO_LATENCY_VIDEO;
    double sampleRate = 48000.0;
    int engineVersion = 3;
    size_t blockSize = 512;
    size_t algorithmicDelaySamples = 0;
    bool currentFormantPreserved = true;

    std::unique_ptr<RubberBand::RubberBandLiveShifter> liveShifter;
    std::unique_ptr<RubberBand::RubberBandStretcher> stretcher;

    caepo::StereoRingBuffer inputFIFO{32768};
    caepo::StereoRingBuffer outputFIFO{32768};

    std::vector<float> scratchInL;
    std::vector<float> scratchInR;
    std::vector<float> scratchOutL;
    std::vector<float> scratchOutR;

    ShifterSlot(double sr, size_t maxHostFrames, CaepoLatencyMode m, bool formantPreserved)
        : mode(m), sampleRate(sr), currentFormantPreserved(formantPreserved) {
        const size_t rate = static_cast<size_t>(std::lround(sr));

        if (m == CAEPO_LATENCY_MUSIC || m == CAEPO_LATENCY_MUSIC_STRETCHER) {
            RubberBand::RubberBandStretcher::Options opts =
                RubberBand::RubberBandStretcher::OptionProcessRealTime |
                RubberBand::RubberBandStretcher::OptionEngineFiner |
                RubberBand::RubberBandStretcher::OptionWindowStandard |
                RubberBand::RubberBandStretcher::OptionChannelsTogether |
                RubberBand::RubberBandStretcher::OptionThreadingNever |
                RubberBand::RubberBandStretcher::OptionPitchHighQuality |
                (formantPreserved
                     ? RubberBand::RubberBandStretcher::OptionFormantPreserved
                     : RubberBand::RubberBandStretcher::OptionFormantShifted);

            stretcher = std::make_unique<RubberBand::RubberBandStretcher>(rate, 2, opts, 1.0, 1.0);
            stretcher->setDebugLevel(0);
            stretcher->setMaxProcessSize(std::max<size_t>(maxHostFrames, 4096));
            engineVersion = stretcher->getEngineVersion();
            blockSize = std::max<size_t>(256, stretcher->getSamplesRequired());
            algorithmicDelaySamples = stretcher->getStartDelay();

            // Pre-fill scratch buffers sized generously so no reallocations occur.
            const size_t cap = std::max<size_t>(8192, maxHostFrames * 4);
            scratchInL.assign(cap, 0.0f);
            scratchInR.assign(cap, 0.0f);
            scratchOutL.assign(cap, 0.0f);
            scratchOutR.assign(cap, 0.0f);

            // Cushion variable block retrieval of full multi-resolution R3 (~100-115 ms total latency).
            const size_t prefill = (m == CAEPO_LATENCY_MUSIC)
                ? std::max<size_t>(static_cast<size_t>(std::lround(sr * 0.048)), maxHostFrames * 2)
                : std::max<size_t>(512, maxHostFrames);
            outputFIFO.writeSilence(prefill);
            algorithmicDelaySamples += prefill;
        } else {
            RubberBand::RubberBandLiveShifter::Options opts =
                RubberBand::RubberBandLiveShifter::OptionChannelsTogether |
                (m == CAEPO_LATENCY_VIDEO
                     ? RubberBand::RubberBandLiveShifter::OptionWindowShort
                     : RubberBand::RubberBandLiveShifter::OptionWindowMedium) |
                (formantPreserved
                     ? RubberBand::RubberBandLiveShifter::OptionFormantPreserved
                     : RubberBand::RubberBandLiveShifter::OptionFormantShifted);

            liveShifter = std::make_unique<RubberBand::RubberBandLiveShifter>(rate, 2, opts);
            liveShifter->setDebugLevel(0);
            liveShifter->setPitchScale(1.0);
            engineVersion = 3; // RubberBandLiveShifter is always R3.
            blockSize = std::max<size_t>(64, liveShifter->getBlockSize());
            algorithmicDelaySamples = liveShifter->getStartDelay();

            scratchInL.assign(blockSize, 0.0f);
            scratchInR.assign(blockSize, 0.0f);
            scratchOutL.assign(blockSize, 0.0f);
            scratchOutR.assign(blockSize, 0.0f);

            // Prime outputFIFO with one block so reading maxHostFrames never underflows
            // when host block size isn't aligned to shifter blockSize.
            const size_t alignPad = blockSize;
            outputFIFO.writeSilence(alignPad);
            algorithmicDelaySamples += alignPad;
        }
    }

    void reset() {
        inputFIFO.reset();
        outputFIFO.reset();
        if (liveShifter) {
            liveShifter->reset();
            outputFIFO.writeSilence(blockSize);
        } else if (stretcher) {
            stretcher->reset();
            outputFIFO.writeSilence(std::max<size_t>(512, blockSize));
        }
    }

    void setFormantPreserved(bool preserved) {
        if (preserved == currentFormantPreserved) return;
        currentFormantPreserved = preserved;
        if (liveShifter) {
            liveShifter->setFormantOption(
                preserved ? RubberBand::RubberBandLiveShifter::OptionFormantPreserved
                          : RubberBand::RubberBandLiveShifter::OptionFormantShifted
            );
        } else if (stretcher) {
            stretcher->setFormantOption(
                preserved ? RubberBand::RubberBandStretcher::OptionFormantPreserved
                          : RubberBand::RubberBandStretcher::OptionFormantShifted
            );
        }
    }

    void setPitchScale(double scale) {
        if (liveShifter) {
            liveShifter->setPitchScale(scale);
        } else if (stretcher) {
            stretcher->setPitchScale(scale);
        }
    }

    void process(const float* inL, const float* inR, float* outL, float* outR, size_t frames) {
        if (liveShifter) {
            inputFIFO.write(inL, inR, frames);

            const float* inPtrs[2] = {scratchInL.data(), scratchInR.data()};
            float* outPtrs[2] = {scratchOutL.data(), scratchOutR.data()};

            while (inputFIFO.availableToRead() >= blockSize) {
                inputFIFO.read(scratchInL.data(), scratchInR.data(), blockSize);
                liveShifter->shift(inPtrs, outPtrs);
                outputFIFO.write(scratchOutL.data(), scratchOutR.data(), blockSize);
            }

            const size_t readCount = outputFIFO.read(outL, outR, frames);
            if (readCount < frames) {
                std::memset(outL + readCount, 0, (frames - readCount) * sizeof(float));
                std::memset(outR + readCount, 0, (frames - readCount) * sizeof(float));
            }
            return;
        }

        // RubberBandStretcher path (R3 full multi-resolution)
        if (stretcher) {
            const float* inPtrs[2] = {inL, inR};
            stretcher->process(inPtrs, frames, false);

            float* outPtrs[2] = {scratchOutL.data(), scratchOutR.data()};
            int avail = stretcher->available();
            while (avail > 0) {
                const size_t chunk = std::min<size_t>(static_cast<size_t>(avail), scratchOutL.size());
                const size_t retrieved = stretcher->retrieve(outPtrs, chunk);
                if (retrieved == 0) break;
                outputFIFO.write(scratchOutL.data(), scratchOutR.data(), retrieved);
                avail = stretcher->available();
            }

            const size_t readCount = outputFIFO.read(outL, outR, frames);
            if (readCount < frames) {
                std::memset(outL + readCount, 0, (frames - readCount) * sizeof(float));
                std::memset(outR + readCount, 0, (frames - readCount) * sizeof(float));
            }
        }
    }
};

} // namespace

struct CaepoDSP {
    double sampleRate = 48000.0;
    size_t maxHostFrames = 2048;

    // Active slot owned by RT thread while running.
    ShifterSlot* activeSlot = nullptr;
    // Staging slot prepared on non-RT thread, consumed by RT thread.
    std::atomic<ShifterSlot*> pendingSlot{nullptr};
    // Retired slot returned by RT thread to be freed on non-RT thread.
    std::atomic<ShifterSlot*> retiredSlot{nullptr};

    StereoLookaheadLimiter limiter;

    // Scratch buffers for pre/post processing (RT-safe, fixed capacity).
    std::vector<float> workInL;
    std::vector<float> workInR;
    std::vector<float> wetL;
    std::vector<float> wetR;

    // Atomic control parameters.
    std::atomic<float> targetSemitones{0.0f};
    std::atomic<float> targetCents{0.0f};
    std::atomic<bool> targetBypass{false};
    std::atomic<bool> targetFormantPreserved{true};
    std::atomic<bool> targetLimiterEnabled{true};
    std::atomic<float> targetHeadroomDB{-2.5f};

    // Smoothed state (RT thread only).
    float currentSemitones = 0.0f;
    float currentWetMix = 1.0f;
    float currentHeadroomLin = 1.0f;
    float currentMakeupLin = 1.0f;
    float swapFade = 1.0f;
    bool swappingOut = false;

    // Telemetry atomics.
    std::atomic<float> meterInputPeakDB{-96.0f};
    std::atomic<float> meterOutputPeakDB{-96.0f};
    std::atomic<float> meterGainReductionDB{0.0f};
    std::atomic<double> metricLatencyMs{0.0};
    std::atomic<size_t> metricLatencySamples{0};
    std::atomic<int> metricEngineVersion{3};

    void updateLatencyMetrics() {
        if (!activeSlot) return;
        const size_t totalSamples = activeSlot->algorithmicDelaySamples + limiter.lookaheadSamples();
        metricLatencySamples.store(totalSamples, std::memory_order_relaxed);
        metricLatencyMs.store((static_cast<double>(totalSamples) * 1000.0) / sampleRate, std::memory_order_relaxed);
        metricEngineVersion.store(activeSlot->engineVersion, std::memory_order_relaxed);
    }

    void ensureScratch(size_t frames) {
        if (frames > workInL.size()) {
            // Only called at creation (not during normal RT operation).
            workInL.assign(frames, 0.0f);
            workInR.assign(frames, 0.0f);
            wetL.assign(frames, 0.0f);
            wetR.assign(frames, 0.0f);
        }
    }
};

extern "C" {

CaepoDSP* caepo_dsp_create(double sampleRate, size_t maxHostFrames, CaepoLatencyMode mode) {
    auto* dsp = new CaepoDSP();
    dsp->sampleRate = (sampleRate >= 8000.0 && sampleRate <= 192000.0) ? sampleRate : 48000.0;
    dsp->maxHostFrames = std::max<size_t>(512, maxHostFrames);

    const size_t scratchCap = std::max<size_t>(8192, dsp->maxHostFrames * 2);
    dsp->ensureScratch(scratchCap);

    dsp->limiter.configure(dsp->sampleRate, -0.3f, 2.5f, 60.0f);

    const bool formants = dsp->targetFormantPreserved.load(std::memory_order_relaxed);
    dsp->activeSlot = new ShifterSlot(dsp->sampleRate, dsp->maxHostFrames, mode, formants);

    const float hd = dsp->targetHeadroomDB.load(std::memory_order_relaxed);
    dsp->currentHeadroomLin = dbToLinear(hd);
    dsp->currentMakeupLin = dbToLinear(-hd);
    dsp->updateLatencyMetrics();
    return dsp;
}

void caepo_dsp_destroy(CaepoDSP* dsp) {
    if (!dsp) return;
    caepo_dsp_gc_retired(dsp);
    delete dsp->pendingSlot.exchange(nullptr);
    delete dsp->activeSlot;
    dsp->activeSlot = nullptr;
    delete dsp;
}

void caepo_dsp_reset(CaepoDSP* dsp) {
    if (!dsp) return;
    if (dsp->activeSlot) {
        dsp->activeSlot->reset();
    }
    dsp->limiter.reset();
    dsp->currentSemitones = dsp->targetSemitones.load() + dsp->targetCents.load() * 0.01f;
    dsp->currentWetMix = dsp->targetBypass.load() ? 0.0f : 1.0f;
    dsp->swapFade = 1.0f;
    dsp->swappingOut = false;
}

void caepo_dsp_set_pitch(CaepoDSP* dsp, float semitones, float cents) {
    if (!dsp) return;
    dsp->targetSemitones.store(std::clamp(semitones, -12.0f, 12.0f), std::memory_order_relaxed);
    dsp->targetCents.store(std::clamp(cents, -50.0f, 50.0f), std::memory_order_relaxed);
}

void caepo_dsp_set_bypass(CaepoDSP* dsp, bool bypassed) {
    if (!dsp) return;
    dsp->targetBypass.store(bypassed, std::memory_order_relaxed);
}

void caepo_dsp_set_formant_preserved(CaepoDSP* dsp, bool preserved) {
    if (!dsp) return;
    dsp->targetFormantPreserved.store(preserved, std::memory_order_relaxed);
}

void caepo_dsp_set_limiter_enabled(CaepoDSP* dsp, bool enabled) {
    if (!dsp) return;
    dsp->targetLimiterEnabled.store(enabled, std::memory_order_relaxed);
}

void caepo_dsp_set_headroom_db(CaepoDSP* dsp, float headroomDB) {
    if (!dsp) return;
    dsp->targetHeadroomDB.store(std::clamp(headroomDB, -12.0f, 0.0f), std::memory_order_relaxed);
}

void caepo_dsp_prepare_latency_mode(CaepoDSP* dsp, CaepoLatencyMode mode) {
    if (!dsp) return;
    // Free any previously retired slot first.
    caepo_dsp_gc_retired(dsp);

    // If same mode is already active and no pending swap, nothing to do.
    if (dsp->activeSlot && dsp->activeSlot->mode == mode && dsp->pendingSlot.load() == nullptr) {
        return;
    }

    const bool formants = dsp->targetFormantPreserved.load(std::memory_order_relaxed);
    auto* nextSlot = new ShifterSlot(dsp->sampleRate, dsp->maxHostFrames, mode, formants);
    const float targetTotal = dsp->targetSemitones.load() + dsp->targetCents.load() * 0.01f;
    nextSlot->setPitchScale(std::pow(2.0, static_cast<double>(targetTotal) / 12.0));

    ShifterSlot* prevPending = dsp->pendingSlot.exchange(nextSlot, std::memory_order_acq_rel);
    delete prevPending;
}

void caepo_dsp_gc_retired(CaepoDSP* dsp) {
    if (!dsp) return;
    ShifterSlot* old = dsp->retiredSlot.exchange(nullptr, std::memory_order_acq_rel);
    delete old;
}

void caepo_dsp_process(
    CaepoDSP* dsp,
    const float* inLeft,
    const float* inRight,
    float* outLeft,
    float* outRight,
    size_t frameCount
) {
    if (!dsp || frameCount == 0) return;

    // Handle chunking if caller passes more frames than our pre-allocated scratch buffer.
    const size_t maxChunk = dsp->workInL.size();
    if (frameCount > maxChunk) {
        size_t offset = 0;
        while (offset < frameCount) {
            const size_t n = std::min(maxChunk, frameCount - offset);
            caepo_dsp_process(dsp, inLeft + offset, inRight + offset, outLeft + offset, outRight + offset, n);
            offset += n;
        }
        return;
    }

    // Measure input peak.
    float inPeak = 0.0f;
    for (size_t i = 0; i < frameCount; ++i) {
        const float p = std::max(std::fabs(inLeft[i]), std::fabs(inRight[i]));
        if (p > inPeak) inPeak = p;
    }
    dsp->meterInputPeakDB.store(linearToDb(inPeak), std::memory_order_relaxed);

    // Check for click-free latency-mode swap.
    const bool hasPending = (dsp->pendingSlot.load(std::memory_order_acquire) != nullptr);
    const bool canRetire = (dsp->retiredSlot.load(std::memory_order_acquire) == nullptr);
    if (hasPending && canRetire && !dsp->swappingOut) {
        dsp->swappingOut = true;
    }

    const float fadeStep = static_cast<float>(1.0 / std::max(1.0, dsp->sampleRate * 0.020)); // 20 ms

    // Smoothly ramp pitch target (exponential ~18 ms time constant).
    const float targetTotalSt = dsp->targetSemitones.load(std::memory_order_relaxed) +
                                dsp->targetCents.load(std::memory_order_relaxed) * 0.01f;
    const float pitchAlpha = 1.0f - std::exp(-static_cast<float>(frameCount) / static_cast<float>(dsp->sampleRate * 0.018));
    dsp->currentSemitones += (targetTotalSt - dsp->currentSemitones) * pitchAlpha;
    if (std::fabs(targetTotalSt - dsp->currentSemitones) < 1e-4f) {
        dsp->currentSemitones = targetTotalSt;
    }

    // Update active shifter params.
    const bool formants = dsp->targetFormantPreserved.load(std::memory_order_relaxed);
    const bool limiterOn = dsp->targetLimiterEnabled.load(std::memory_order_relaxed);
    const float targetHeadroom = limiterOn ? dsp->targetHeadroomDB.load(std::memory_order_relaxed) : 0.0f;
    const float targetHdLin = dbToLinear(targetHeadroom);
    const float targetMakeupLin = dbToLinear(-targetHeadroom);
    const float gainStep = 1.0f - std::exp(-1.0f / static_cast<float>(dsp->sampleRate * 0.010));

    // Apply smoothed pre-DSP headroom trim into scratch input.
    for (size_t i = 0; i < frameCount; ++i) {
        dsp->currentHeadroomLin += (targetHdLin - dsp->currentHeadroomLin) * gainStep;
        dsp->workInL[i] = inLeft[i] * dsp->currentHeadroomLin;
        dsp->workInR[i] = inRight[i] * dsp->currentHeadroomLin;
    }

    // Run pitch shifter.
    if (dsp->activeSlot) {
        dsp->activeSlot->setFormantPreserved(formants);
        dsp->activeSlot->setPitchScale(std::pow(2.0, static_cast<double>(dsp->currentSemitones) / 12.0));
        dsp->activeSlot->process(dsp->workInL.data(), dsp->workInR.data(), dsp->wetL.data(), dsp->wetR.data(), frameCount);
    } else {
        std::memcpy(dsp->wetL.data(), dsp->workInL.data(), frameCount * sizeof(float));
        std::memcpy(dsp->wetR.data(), dsp->workInR.data(), frameCount * sizeof(float));
    }

    // Apply matching makeup gain before ceiling limiter so loudness matches dry signal cleanly.
    for (size_t i = 0; i < frameCount; ++i) {
        dsp->currentMakeupLin += (targetMakeupLin - dsp->currentMakeupLin) * gainStep;
        dsp->wetL[i] *= dsp->currentMakeupLin;
        dsp->wetR[i] *= dsp->currentMakeupLin;
    }

    // Transparent stereo-linked lookahead limiter.
    dsp->limiter.process(dsp->wetL.data(), dsp->wetR.data(), frameCount, limiterOn);
    dsp->meterGainReductionDB.store(dsp->limiter.lastGainReductionDB(), std::memory_order_relaxed);

    // Smooth wet/dry bypass crossfade & mode-swap fade.
    const float targetWet = dsp->targetBypass.load(std::memory_order_relaxed) ? 0.0f : 1.0f;
    const float mixStep = static_cast<float>(1.0 / std::max(1.0, dsp->sampleRate * 0.018)); // 18 ms

    float outPeak = 0.0f;
    for (size_t i = 0; i < frameCount; ++i) {
        if (dsp->currentWetMix < targetWet) {
            dsp->currentWetMix = std::min(targetWet, dsp->currentWetMix + mixStep);
        } else if (dsp->currentWetMix > targetWet) {
            dsp->currentWetMix = std::max(targetWet, dsp->currentWetMix - mixStep);
        }

        if (dsp->swappingOut) {
            dsp->swapFade = std::max(0.0f, dsp->swapFade - fadeStep);
        } else if (dsp->swapFade < 1.0f) {
            dsp->swapFade = std::min(1.0f, dsp->swapFade + fadeStep);
        }

        const float w = dsp->currentWetMix * dsp->swapFade;
        const float dryMix = (1.0f - dsp->currentWetMix);
        // When swapping latency modes while wet, gracefully duck toward silence at the switch point.
        const float sL = dsp->wetL[i] * w + inLeft[i] * dryMix;
        const float sR = dsp->wetR[i] * w + inRight[i] * dryMix;
        outLeft[i] = sL;
        outRight[i] = sR;

        const float p = std::max(std::fabs(sL), std::fabs(sR));
        if (p > outPeak) outPeak = p;
    }

    dsp->meterOutputPeakDB.store(linearToDb(outPeak), std::memory_order_relaxed);

    // Complete swap at the silence trough (off-RT thread will delete retired slot).
    if (dsp->swappingOut && dsp->swapFade <= 0.0f) {
        ShifterSlot* incoming = dsp->pendingSlot.exchange(nullptr, std::memory_order_acq_rel);
        if (incoming) {
            ShifterSlot* old = dsp->activeSlot;
            dsp->activeSlot = incoming;
            dsp->retiredSlot.store(old, std::memory_order_release);
            dsp->limiter.reset();
            dsp->updateLatencyMetrics();
        }
        dsp->swappingOut = false;
    }
}

void caepo_dsp_get_metrics(const CaepoDSP* dsp, CaepoDSPMetrics* outMetrics) {
    if (!dsp || !outMetrics) return;
    outMetrics->inputPeakDB = dsp->meterInputPeakDB.load(std::memory_order_relaxed);
    outMetrics->outputPeakDB = dsp->meterOutputPeakDB.load(std::memory_order_relaxed);
    outMetrics->gainReductionDB = dsp->meterGainReductionDB.load(std::memory_order_relaxed);
    outMetrics->algorithmicLatencyMs = dsp->metricLatencyMs.load(std::memory_order_relaxed);
    outMetrics->algorithmicLatencySamples = dsp->metricLatencySamples.load(std::memory_order_relaxed);
    outMetrics->engineVersion = dsp->metricEngineVersion.load(std::memory_order_relaxed);
}

int caepo_dsp_get_engine_version(const CaepoDSP* dsp) {
    if (!dsp) return 0;
    return dsp->metricEngineVersion.load(std::memory_order_relaxed);
}

} // extern "C"
