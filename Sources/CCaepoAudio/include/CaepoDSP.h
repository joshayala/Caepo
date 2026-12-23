#ifndef CAEPO_DSP_H
#define CAEPO_DSP_H

#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

typedef enum CaepoLatencyMode {
    CAEPO_LATENCY_VIDEO = 0, // ~40-70ms (R3 LiveShifter OptionWindowShort)
    CAEPO_LATENCY_MUSIC = 1, // 100ms+   (R3 multi-resolution)
    CAEPO_LATENCY_MUSIC_STRETCHER = 2 // R3 Stretcher OptionWindowStandard (for CLI benchmarking / max quality)
} CaepoLatencyMode;

typedef struct CaepoDSPMetrics {
    float inputPeakDB;
    float outputPeakDB;
    float gainReductionDB;
    double algorithmicLatencyMs;
    size_t algorithmicLatencySamples;
    int engineVersion;
} CaepoDSPMetrics;

typedef struct CaepoDSP CaepoDSP;

CaepoDSP* caepo_dsp_create(double sampleRate, size_t maxHostFrames, CaepoLatencyMode mode);
void caepo_dsp_destroy(CaepoDSP* dsp);

// Reset internal buffers & limiter state (call only when audio thread is stopped).
void caepo_dsp_reset(CaepoDSP* dsp);

// Control thread parameter setters (RT-safe atomics unless noted).
void caepo_dsp_set_pitch(CaepoDSP* dsp, float semitones, float cents);
void caepo_dsp_set_bypass(CaepoDSP* dsp, bool bypassed);
void caepo_dsp_set_formant_preserved(CaepoDSP* dsp, bool preserved);
void caepo_dsp_set_limiter_enabled(CaepoDSP* dsp, bool enabled);
void caepo_dsp_set_headroom_db(CaepoDSP* dsp, float headroomDB);

// Builds a new internal engine on the caller (non-RT) thread and schedules a
// click-free crossfaded swap on the audio thread.
void caepo_dsp_prepare_latency_mode(CaepoDSP* dsp, CaepoLatencyMode mode);

// Frees any retired engine swapped out by the audio thread. Call periodically from control thread.
void caepo_dsp_gc_retired(CaepoDSP* dsp);

// Hard real-time processing entry point (de-interleaved float32 stereo, in-place safe if aliased=false).
// Zero allocations, zero locks, zero logging.
void caepo_dsp_process(
    CaepoDSP* dsp,
    const float* inLeft,
    const float* inRight,
    float* outLeft,
    float* outRight,
    size_t frameCount
);

// Query current latency & live peak/GR meters (lock-free).
void caepo_dsp_get_metrics(const CaepoDSP* dsp, CaepoDSPMetrics* outMetrics);

// Utility: query raw engine version (should be 3 for Rubber Band R3).
int caepo_dsp_get_engine_version(const CaepoDSP* dsp);

#ifdef __cplusplus
}
#endif

#endif // CAEPO_DSP_H
