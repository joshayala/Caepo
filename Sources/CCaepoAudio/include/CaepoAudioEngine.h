#ifndef CAEPO_AUDIO_ENGINE_H
#define CAEPO_AUDIO_ENGINE_H

#include "CaepoDSP.h"
#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

typedef struct CaepoProcessInfo {
    int32_t pid;
    char name[128];
    char bundleID[192];
    bool isRunningOutput;
} CaepoProcessInfo;

typedef struct CaepoEngineStatus {
    bool isRunning;
    bool hasError;
    double sampleRate;
    CaepoDSPMetrics dspMetrics;
} CaepoEngineStatus;

typedef struct CaepoAudioEngine CaepoAudioEngine;

CaepoAudioEngine* caepo_engine_create(void);
void caepo_engine_destroy(CaepoAudioEngine* engine);

// targetPID == 0 captures All System Audio (excluding Caepo itself to prevent feedback).
// targetPID > 0 captures only that specific process.
bool caepo_engine_start(CaepoAudioEngine* engine, int32_t targetPID);
void caepo_engine_stop(CaepoAudioEngine* engine);

void caepo_engine_set_pitch(CaepoAudioEngine* engine, float semitones, float cents);
void caepo_engine_set_bypass(CaepoAudioEngine* engine, bool bypassed);
void caepo_engine_set_latency_mode(CaepoAudioEngine* engine, CaepoLatencyMode mode);
void caepo_engine_set_formant_preserved(CaepoAudioEngine* engine, bool preserved);
void caepo_engine_set_limiter_enabled(CaepoAudioEngine* engine, bool enabled);
void caepo_engine_set_headroom_db(CaepoAudioEngine* engine, float headroomDB);

void caepo_engine_get_status(CaepoAudioEngine* engine, CaepoEngineStatus* outStatus);
void caepo_engine_get_output_device_name(CaepoAudioEngine* engine, char* outBuf, size_t bufSize);
void caepo_engine_get_last_error(CaepoAudioEngine* engine, char* outBuf, size_t bufSize);

// Enumerates processes known to Core Audio. Returns number of entries written (up to maxCount).
int caepo_engine_list_audio_processes(CaepoProcessInfo* outList, int maxCount);

#ifdef __cplusplus
}
#endif

#endif // CAEPO_AUDIO_ENGINE_H
