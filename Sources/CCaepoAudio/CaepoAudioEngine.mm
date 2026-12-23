#import "include/CaepoAudioEngine.h"

#import <AppKit/AppKit.h>
#import <AudioToolbox/AudioToolbox.h>
#import <CoreAudio/AudioHardware.h>
#import <CoreAudio/AudioHardwareTapping.h>
#import <CoreAudio/CATapDescription.h>
#import <Foundation/Foundation.h>

#include <algorithm>
#include <atomic>
#include <cmath>
#include <cstdio>
#include <cstring>
#include <mutex>
#include <string>
#include <unistd.h>
#include <vector>

namespace {

static constexpr size_t kMaxIOFrames = 4096;

bool getStringProperty(AudioObjectID obj, AudioObjectPropertySelector selector, std::string& out) {
    AudioObjectPropertyAddress addr = {
        selector,
        kAudioObjectPropertyScopeGlobal,
        kAudioObjectPropertyElementMain
    };
    if (!AudioObjectHasProperty(obj, &addr)) return false;

    CFStringRef cfStr = nullptr;
    UInt32 size = sizeof(CFStringRef);
    OSStatus err = AudioObjectGetPropertyData(obj, &addr, 0, nullptr, &size, &cfStr);
    if (err != noErr || !cfStr) return false;

    char buf[512] = {0};
    Boolean ok = CFStringGetCString(cfStr, buf, sizeof(buf), kCFStringEncodingUTF8);
    CFRelease(cfStr);
    if (!ok) return false;
    out = buf;
    return true;
}

AudioDeviceID getDefaultOutputDevice() {
    AudioDeviceID deviceID = kAudioObjectUnknown;
    UInt32 size = sizeof(deviceID);
    AudioObjectPropertyAddress addr = {
        kAudioHardwarePropertyDefaultOutputDevice,
        kAudioObjectPropertyScopeGlobal,
        kAudioObjectPropertyElementMain
    };
    if (AudioObjectGetPropertyData(kAudioObjectSystemObject, &addr, 0, nullptr, &size, &deviceID) != noErr) {
        return kAudioObjectUnknown;
    }
    return deviceID;
}

double getDeviceSampleRate(AudioDeviceID deviceID) {
    if (deviceID == kAudioObjectUnknown) return 48000.0;
    Float64 rate = 48000.0;
    UInt32 size = sizeof(rate);
    AudioObjectPropertyAddress addr = {
        kAudioDevicePropertyNominalSampleRate,
        kAudioObjectPropertyScopeGlobal,
        kAudioObjectPropertyElementMain
    };
    if (AudioObjectGetPropertyData(deviceID, &addr, 0, nullptr, &size, &rate) != noErr || rate < 8000.0) {
        return 48000.0;
    }
    return static_cast<double>(rate);
}

AudioObjectID translatePIDToProcessObject(pid_t pid) {
    AudioObjectID processObj = kAudioObjectUnknown;
    pid_t pidIn = pid;
    UInt32 size = sizeof(processObj);
    AudioObjectPropertyAddress addr = {
        kAudioHardwarePropertyTranslatePIDToProcessObject,
        kAudioObjectPropertyScopeGlobal,
        kAudioObjectPropertyElementMain
    };
    if (AudioObjectGetPropertyData(kAudioObjectSystemObject, &addr, sizeof(pidIn), &pidIn, &size, &processObj) != noErr) {
        return kAudioObjectUnknown;
    }
    return processObj;
}

UInt32 countFramesInBufferList(const AudioBufferList* list, UInt32 defaultBytesPerFrame = sizeof(float)) {
    if (!list || list->mNumberBuffers == 0) return 0;
    const AudioBuffer& buf = list->mBuffers[0];
    if (!buf.mData || buf.mDataByteSize == 0 || buf.mNumberChannels == 0) return 0;
    const UInt32 bytesPerFrame = buf.mNumberChannels * defaultBytesPerFrame;
    return buf.mDataByteSize / bytesPerFrame;
}

void zeroOutputBufferList(AudioBufferList* list) {
    if (!list) return;
    for (UInt32 i = 0; i < list->mNumberBuffers; ++i) {
        if (list->mBuffers[i].mData && list->mBuffers[i].mDataByteSize > 0) {
            std::memset(list->mBuffers[i].mData, 0, list->mBuffers[i].mDataByteSize);
        }
    }
}

void readStereoFromBufferList(const AudioBufferList* inList, float* dstL, float* dstR, size_t offset, size_t frames) {
    if (!inList || inList->mNumberBuffers == 0) {
        std::memset(dstL, 0, frames * sizeof(float));
        std::memset(dstR, 0, frames * sizeof(float));
        return;
    }

    if (inList->mNumberBuffers == 1) {
        const AudioBuffer& buf = inList->mBuffers[0];
        const float* data = static_cast<const float*>(buf.mData);
        const UInt32 ch = buf.mNumberChannels;
        if (!data || ch == 0) {
            std::memset(dstL, 0, frames * sizeof(float));
            std::memset(dstR, 0, frames * sizeof(float));
            return;
        }
        const size_t totalFrames = buf.mDataByteSize / (ch * sizeof(float));
        for (size_t i = 0; i < frames; ++i) {
            const size_t idx = offset + i;
            if (idx >= totalFrames) {
                dstL[i] = 0.0f;
                dstR[i] = 0.0f;
            } else if (ch == 1) {
                const float s = data[idx];
                dstL[i] = s;
                dstR[i] = s;
            } else {
                dstL[i] = data[idx * ch];
                dstR[i] = data[idx * ch + 1];
            }
        }
        return;
    }

    // Non-interleaved (2+ buffers)
    const AudioBuffer& bL = inList->mBuffers[0];
    const AudioBuffer& bR = inList->mBuffers[std::min<UInt32>(1, inList->mNumberBuffers - 1)];
    const float* pL = static_cast<const float*>(bL.mData);
    const float* pR = static_cast<const float*>(bR.mData);
    const size_t maxL = pL ? (bL.mDataByteSize / sizeof(float)) : 0;
    const size_t maxR = pR ? (bR.mDataByteSize / sizeof(float)) : 0;

    for (size_t i = 0; i < frames; ++i) {
        const size_t idx = offset + i;
        dstL[i] = (pL && idx < maxL) ? pL[idx] : 0.0f;
        dstR[i] = (pR && idx < maxR) ? pR[idx] : 0.0f;
    }
}

void writeStereoToBufferList(AudioBufferList* outList, const float* srcL, const float* srcR, size_t offset, size_t frames) {
    if (!outList || outList->mNumberBuffers == 0) return;

    if (outList->mNumberBuffers == 1) {
        AudioBuffer& buf = outList->mBuffers[0];
        float* data = static_cast<float*>(buf.mData);
        const UInt32 ch = buf.mNumberChannels;
        if (!data || ch == 0) return;
        const size_t totalFrames = buf.mDataByteSize / (ch * sizeof(float));
        for (size_t i = 0; i < frames; ++i) {
            const size_t idx = offset + i;
            if (idx >= totalFrames) break;
            if (ch == 1) {
                data[idx] = 0.5f * (srcL[i] + srcR[i]);
            } else {
                data[idx * ch] = srcL[i];
                data[idx * ch + 1] = srcR[i];
                for (UInt32 c = 2; c < ch; ++c) {
                    data[idx * ch + c] = 0.0f;
                }
            }
        }
        return;
    }

    // Non-interleaved
    for (UInt32 b = 0; b < outList->mNumberBuffers; ++b) {
        AudioBuffer& buf = outList->mBuffers[b];
        float* data = static_cast<float*>(buf.mData);
        if (!data) continue;
        const size_t totalFrames = buf.mDataByteSize / sizeof(float);
        const size_t count = std::min(frames, (offset < totalFrames) ? (totalFrames - offset) : 0);
        if (count == 0) continue;
        if (b == 0) {
            std::memcpy(data + offset, srcL, count * sizeof(float));
        } else if (b == 1) {
            std::memcpy(data + offset, srcR, count * sizeof(float));
        } else {
            std::memset(data + offset, 0, count * sizeof(float));
        }
    }
}

void copyCString(char* dst, size_t dstSize, const std::string& src) {
    if (!dst || dstSize == 0) return;
    const size_t n = std::min(dstSize - 1, src.size());
    std::memcpy(dst, src.data(), n);
    dst[n] = '\0';
}

} // namespace

struct CaepoAudioEngine {
    std::mutex mutex;

    AudioObjectID tapID = kAudioObjectUnknown;
    AudioDeviceID aggregateID = kAudioObjectUnknown;
    AudioDeviceID outputDeviceID = kAudioObjectUnknown;
    AudioDeviceIOProcID ioProcID = nullptr;

    CaepoDSP* dsp = nullptr;

    // Pre-allocated IOProc scratch buffers (never allocated inside IO callback).
    std::vector<float> ioInL;
    std::vector<float> ioInR;
    std::vector<float> ioOutL;
    std::vector<float> ioOutR;

    // Saved parameters for seamless device hot-plug / restart.
    float semitones = 0.0f;
    float cents = 0.0f;
    bool bypassed = true;
    CaepoLatencyMode latencyMode = CAEPO_LATENCY_VIDEO;
    bool formantPreserved = true;
    bool limiterEnabled = true;
    float headroomDB = -2.5f;
    pid_t targetPID = 0;

    std::atomic<bool> isRunning{false};
    std::atomic<bool> hasError{false};
    std::atomic<double> sampleRate{48000.0};
    std::atomic<bool> restartScheduled{false};
    std::atomic<bool> shuttingDown{false};

    std::string outputDeviceName = "Default Output";
    std::string lastError;

    dispatch_queue_t controlQueue = nullptr;
    AudioObjectPropertyListenerBlock defaultOutputListener = nil;
    AudioObjectPropertyListenerBlock sampleRateListener = nil;

    CaepoAudioEngine() {
        ioInL.assign(kMaxIOFrames, 0.0f);
        ioInR.assign(kMaxIOFrames, 0.0f);
        ioOutL.assign(kMaxIOFrames, 0.0f);
        ioOutR.assign(kMaxIOFrames, 0.0f);
        controlQueue = dispatch_queue_create("com.caepo.audio.control", DISPATCH_QUEUE_SERIAL);

        // Pre-create DSP at current output device rate so UI shows accurate latency before starting.
        AudioDeviceID dev = getDefaultOutputDevice();
        outputDeviceID = dev;
        double sr = getDeviceSampleRate(dev);
        sampleRate.store(sr);
        getStringProperty(dev, kAudioObjectPropertyName, outputDeviceName);
        dsp = caepo_dsp_create(sr, 1024, latencyMode);

        installDefaultOutputListener();
    }

    ~CaepoAudioEngine() {
        shuttingDown.store(true);
        removeDefaultOutputListener();
        stopLocked();
        if (dsp) {
            caepo_dsp_destroy(dsp);
            dsp = nullptr;
        }
    }

    void scheduleRestart() {
        if (shuttingDown.load() || !isRunning.load()) return;
        bool expected = false;
        if (!restartScheduled.compare_exchange_strong(expected, true)) return;

        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(200 * NSEC_PER_MSEC)), controlQueue, ^{
            this->restartScheduled.store(false);
            if (this->shuttingDown.load()) return;
            std::lock_guard<std::mutex> lock(this->mutex);
            if (!this->isRunning.load()) return;
            pid_t savedPID = this->targetPID;
            this->stopLocked();
            this->startLocked(savedPID);
        });
    }

    void installDefaultOutputListener() {
        AudioObjectPropertyAddress addr = {
            kAudioHardwarePropertyDefaultOutputDevice,
            kAudioObjectPropertyScopeGlobal,
            kAudioObjectPropertyElementMain
        };
        CaepoAudioEngine* self = this;
        defaultOutputListener = ^(UInt32 inNumberAddresses, const AudioObjectPropertyAddress* inAddresses) {
            AudioDeviceID newDev = getDefaultOutputDevice();
            std::string name;
            if (getStringProperty(newDev, kAudioObjectPropertyName, name)) {
                std::lock_guard<std::mutex> lock(self->mutex);
                self->outputDeviceName = name;
                self->outputDeviceID = newDev;
            }
            self->scheduleRestart();
        };
        AudioObjectAddPropertyListenerBlock(kAudioObjectSystemObject, &addr, controlQueue, defaultOutputListener);
    }

    void removeDefaultOutputListener() {
        if (!defaultOutputListener) return;
        AudioObjectPropertyAddress addr = {
            kAudioHardwarePropertyDefaultOutputDevice,
            kAudioObjectPropertyScopeGlobal,
            kAudioObjectPropertyElementMain
        };
        AudioObjectRemovePropertyListenerBlock(kAudioObjectSystemObject, &addr, controlQueue, defaultOutputListener);
        defaultOutputListener = nil;
    }

    void installSampleRateListener(AudioDeviceID devID) {
        removeSampleRateListener();
        if (devID == kAudioObjectUnknown) return;
        AudioObjectPropertyAddress addr = {
            kAudioDevicePropertyNominalSampleRate,
            kAudioObjectPropertyScopeGlobal,
            kAudioObjectPropertyElementMain
        };
        CaepoAudioEngine* self = this;
        sampleRateListener = ^(UInt32 inNumberAddresses, const AudioObjectPropertyAddress* inAddresses) {
            double newRate = getDeviceSampleRate(devID);
            if (std::fabs(newRate - self->sampleRate.load()) > 1.0) {
                self->scheduleRestart();
            }
        };
        AudioObjectAddPropertyListenerBlock(devID, &addr, controlQueue, sampleRateListener);
    }

    void removeSampleRateListener() {
        if (!sampleRateListener || outputDeviceID == kAudioObjectUnknown) return;
        AudioObjectPropertyAddress addr = {
            kAudioDevicePropertyNominalSampleRate,
            kAudioObjectPropertyScopeGlobal,
            kAudioObjectPropertyElementMain
        };
        AudioObjectRemovePropertyListenerBlock(outputDeviceID, &addr, controlQueue, sampleRateListener);
        sampleRateListener = nil;
    }

    void setError(const std::string& msg) {
        lastError = msg;
        hasError.store(true);
    }

    void applyParamsToDSP() {
        if (!dsp) return;
        caepo_dsp_set_pitch(dsp, semitones, cents);
        caepo_dsp_set_bypass(dsp, bypassed);
        caepo_dsp_set_formant_preserved(dsp, formantPreserved);
        caepo_dsp_set_limiter_enabled(dsp, limiterEnabled);
        caepo_dsp_set_headroom_db(dsp, headroomDB);
    }

    void stopLocked() {
        removeSampleRateListener();

        if (aggregateID != kAudioObjectUnknown) {
            if (ioProcID) {
                AudioDeviceStop(aggregateID, ioProcID);
                AudioDeviceDestroyIOProcID(aggregateID, ioProcID);
                ioProcID = nullptr;
            }
            AudioHardwareDestroyAggregateDevice(aggregateID);
            aggregateID = kAudioObjectUnknown;
        }

        if (tapID != kAudioObjectUnknown) {
            AudioHardwareDestroyProcessTap(tapID);
            tapID = kAudioObjectUnknown;
        }

        isRunning.store(false);
    }

    bool startLocked(pid_t requestedPID) {
        stopLocked();
        hasError.store(false);
        lastError.clear();
        targetPID = requestedPID;

        AudioDeviceID outDev = getDefaultOutputDevice();
        if (outDev == kAudioObjectUnknown) {
            setError("No default audio output device found.");
            return false;
        }
        outputDeviceID = outDev;

        std::string outUID;
        if (!getStringProperty(outDev, kAudioDevicePropertyDeviceUID, outUID)) {
            setError("Could not read default output device UID.");
            return false;
        }
        getStringProperty(outDev, kAudioObjectPropertyName, outputDeviceName);

        const double devRate = getDeviceSampleRate(outDev);
        sampleRate.store(devRate);

        // Recreate DSP if sample rate changed (safe here because IOProc is stopped).
        if (!dsp || std::fabs(caepo_dsp_get_engine_version(dsp) < 3 ? 1.0 : 0.0) > 0.5 ||
            std::fabs(sampleRate.load() - devRate) > 1.0) {
            // Always rebuild cleanly at active device sample rate.
        }
        if (dsp) {
            caepo_dsp_destroy(dsp);
            dsp = nullptr;
        }
        dsp = caepo_dsp_create(devRate, 1024, latencyMode);
        applyParamsToDSP();
        caepo_dsp_reset(dsp);

        // Build CATapDescription.
        CATapDescription* tapDesc = nil;
        if (requestedPID == 0) {
            AudioObjectID selfObj = translatePIDToProcessObject(getpid());
            NSArray<NSNumber*>* excluded = (selfObj != kAudioObjectUnknown) ? @[@(selfObj)] : @[];
            tapDesc = [[CATapDescription alloc] initStereoGlobalTapButExcludeProcesses:excluded];
            tapDesc.name = @"Caepo Global Tap";
        } else {
            AudioObjectID targetObj = translatePIDToProcessObject(requestedPID);
            if (targetObj == kAudioObjectUnknown) {
                setError("Selected app is no longer outputting audio. Refresh the source list or choose All System Audio.");
                return false;
            }
            tapDesc = [[CATapDescription alloc] initStereoMixdownOfProcesses:@[@(targetObj)]];
            tapDesc.name = @"Caepo App Tap";
        }

        NSUUID* tapUUID = [NSUUID UUID];
        tapDesc.UUID = tapUUID;
        tapDesc.privateTap = YES;
        // Original dry audio is muted ONLY while our aggregate IOProc is actively reading the tap.
        tapDesc.muteBehavior = CATapMutedWhenTapped;

        OSStatus err = AudioHardwareCreateProcessTap(tapDesc, &tapID);
        if (err != noErr || tapID == kAudioObjectUnknown) {
            char msg[192];
            std::snprintf(msg, sizeof(msg),
                          "System audio capture denied or failed (OSStatus %d). Enable Audio Capture permission in System Settings.",
                          static_cast<int>(err));
            setError(msg);
            tapID = kAudioObjectUnknown;
            return false;
        }

        // Create private aggregate device pairing the real output device with the tap.
        NSString* aggUID = [NSString stringWithFormat:@"com.caepo.aggregate.%@", [[NSUUID UUID] UUIDString]];
        NSString* outUIDStr = [NSString stringWithUTF8String:outUID.c_str()];

        NSDictionary* aggDesc = @{
            @kAudioAggregateDeviceNameKey: @"Caepo Aggregate",
            @kAudioAggregateDeviceUIDKey: aggUID,
            @kAudioAggregateDeviceMainSubDeviceKey: outUIDStr,
            @kAudioAggregateDeviceIsPrivateKey: @YES,
            @kAudioAggregateDeviceIsStackedKey: @NO,
            @kAudioAggregateDeviceTapAutoStartKey: @YES,
            @kAudioAggregateDeviceSubDeviceListKey: @[
                @{ @kAudioSubDeviceUIDKey: outUIDStr }
            ],
            @kAudioAggregateDeviceTapListKey: @[
                @{
                    @kAudioSubTapUIDKey: tapUUID.UUIDString,
                    @kAudioSubTapDriftCompensationKey: @YES
                }
            ]
        };

        err = AudioHardwareCreateAggregateDevice((__bridge CFDictionaryRef)aggDesc, &aggregateID);
        if (err != noErr || aggregateID == kAudioObjectUnknown) {
            char msg[160];
            std::snprintf(msg, sizeof(msg), "Failed to create audio aggregate device (OSStatus %d).", static_cast<int>(err));
            setError(msg);
            AudioHardwareDestroyProcessTap(tapID);
            tapID = kAudioObjectUnknown;
            aggregateID = kAudioObjectUnknown;
            return false;
        }

        err = AudioDeviceCreateIOProcID(aggregateID, &CaepoAudioEngine::ioProc, this, &ioProcID);
        if (err != noErr || !ioProcID) {
            char msg[160];
            std::snprintf(msg, sizeof(msg), "Failed to attach audio IO callback (OSStatus %d).", static_cast<int>(err));
            setError(msg);
            stopLocked();
            return false;
        }

        err = AudioDeviceStart(aggregateID, ioProcID);
        if (err != noErr) {
            char msg[160];
            std::snprintf(msg, sizeof(msg), "Failed to start audio capture stream (OSStatus %d).", static_cast<int>(err));
            setError(msg);
            stopLocked();
            return false;
        }

        installSampleRateListener(outDev);
        isRunning.store(true);
        return true;
    }

    static OSStatus ioProc(
        AudioObjectID /*inDevice*/,
        const AudioTimeStamp* /*inNow*/,
        const AudioBufferList* inInputData,
        const AudioTimeStamp* /*inInputTime*/,
        AudioBufferList* outOutputData,
        const AudioTimeStamp* /*inOutputTime*/,
        void* inClientData
    ) {
        auto* self = static_cast<CaepoAudioEngine*>(inClientData);
        if (!self || !outOutputData) return noErr;

        if (!self->dsp || !inInputData || inInputData->mNumberBuffers == 0) {
            zeroOutputBufferList(outOutputData);
            return noErr;
        }

        UInt32 outFrames = countFramesInBufferList(outOutputData);
        if (outFrames == 0) {
            zeroOutputBufferList(outOutputData);
            return noErr;
        }

        size_t offset = 0;
        while (offset < outFrames) {
            const size_t chunk = std::min<size_t>(kMaxIOFrames, outFrames - offset);
            readStereoFromBufferList(inInputData, self->ioInL.data(), self->ioInR.data(), offset, chunk);
            caepo_dsp_process(self->dsp,
                              self->ioInL.data(),
                              self->ioInR.data(),
                              self->ioOutL.data(),
                              self->ioOutR.data(),
                              chunk);
            writeStereoToBufferList(outOutputData, self->ioOutL.data(), self->ioOutR.data(), offset, chunk);
            offset += chunk;
        }

        return noErr;
    }
};

extern "C" {

CaepoAudioEngine* caepo_engine_create(void) {
    return new CaepoAudioEngine();
}

void caepo_engine_destroy(CaepoAudioEngine* engine) {
    delete engine;
}

bool caepo_engine_start(CaepoAudioEngine* engine, int32_t targetPID) {
    if (!engine) return false;
    std::lock_guard<std::mutex> lock(engine->mutex);
    return engine->startLocked(static_cast<pid_t>(targetPID));
}

void caepo_engine_stop(CaepoAudioEngine* engine) {
    if (!engine) return;
    std::lock_guard<std::mutex> lock(engine->mutex);
    engine->stopLocked();
}

void caepo_engine_set_pitch(CaepoAudioEngine* engine, float semitones, float cents) {
    if (!engine) return;
    engine->semitones = semitones;
    engine->cents = cents;
    if (engine->dsp) {
        caepo_dsp_set_pitch(engine->dsp, semitones, cents);
    }
}

void caepo_engine_set_bypass(CaepoAudioEngine* engine, bool bypassed) {
    if (!engine) return;
    engine->bypassed = bypassed;
    if (engine->dsp) {
        caepo_dsp_set_bypass(engine->dsp, bypassed);
    }
}

void caepo_engine_set_latency_mode(CaepoAudioEngine* engine, CaepoLatencyMode mode) {
    if (!engine) return;
    std::lock_guard<std::mutex> lock(engine->mutex);
    engine->latencyMode = mode;
    if (engine->dsp) {
        caepo_dsp_prepare_latency_mode(engine->dsp, mode);
    }
}

void caepo_engine_set_formant_preserved(CaepoAudioEngine* engine, bool preserved) {
    if (!engine) return;
    engine->formantPreserved = preserved;
    if (engine->dsp) {
        caepo_dsp_set_formant_preserved(engine->dsp, preserved);
    }
}

void caepo_engine_set_limiter_enabled(CaepoAudioEngine* engine, bool enabled) {
    if (!engine) return;
    engine->limiterEnabled = enabled;
    if (engine->dsp) {
        caepo_dsp_set_limiter_enabled(engine->dsp, enabled);
    }
}

void caepo_engine_set_headroom_db(CaepoAudioEngine* engine, float headroomDB) {
    if (!engine) return;
    engine->headroomDB = headroomDB;
    if (engine->dsp) {
        caepo_dsp_set_headroom_db(engine->dsp, headroomDB);
    }
}

void caepo_engine_get_status(CaepoAudioEngine* engine, CaepoEngineStatus* outStatus) {
    if (!engine || !outStatus) return;
    std::memset(outStatus, 0, sizeof(*outStatus));
    outStatus->isRunning = engine->isRunning.load();
    outStatus->hasError = engine->hasError.load();
    outStatus->sampleRate = engine->sampleRate.load();
    if (engine->dsp) {
        caepo_dsp_gc_retired(engine->dsp);
        caepo_dsp_get_metrics(engine->dsp, &outStatus->dspMetrics);
    }
}

void caepo_engine_get_output_device_name(CaepoAudioEngine* engine, char* outBuf, size_t bufSize) {
    if (!engine || !outBuf || bufSize == 0) return;
    std::lock_guard<std::mutex> lock(engine->mutex);
    copyCString(outBuf, bufSize, engine->outputDeviceName);
}

void caepo_engine_get_last_error(CaepoAudioEngine* engine, char* outBuf, size_t bufSize) {
    if (!engine || !outBuf || bufSize == 0) return;
    std::lock_guard<std::mutex> lock(engine->mutex);
    copyCString(outBuf, bufSize, engine->lastError);
}

int caepo_engine_list_audio_processes(CaepoProcessInfo* outList, int maxCount) {
    if (!outList || maxCount <= 0) return 0;

    AudioObjectPropertyAddress listAddr = {
        kAudioHardwarePropertyProcessObjectList,
        kAudioObjectPropertyScopeGlobal,
        kAudioObjectPropertyElementMain
    };
    if (!AudioObjectHasProperty(kAudioObjectSystemObject, &listAddr)) return 0;

    UInt32 dataSize = 0;
    if (AudioObjectGetPropertyDataSize(kAudioObjectSystemObject, &listAddr, 0, nullptr, &dataSize) != noErr) {
        return 0;
    }

    const size_t count = dataSize / sizeof(AudioObjectID);
    if (count == 0) return 0;

    std::vector<AudioObjectID> objs(count);
    if (AudioObjectGetPropertyData(kAudioObjectSystemObject, &listAddr, 0, nullptr, &dataSize, objs.data()) != noErr) {
        return 0;
    }

    int written = 0;
    const pid_t myPID = getpid();

    for (AudioObjectID obj : objs) {
        if (written >= maxCount) break;

        pid_t pid = 0;
        UInt32 pidSize = sizeof(pid);
        AudioObjectPropertyAddress pidAddr = {
            kAudioProcessPropertyPID,
            kAudioObjectPropertyScopeGlobal,
            kAudioObjectPropertyElementMain
        };
        if (AudioObjectGetPropertyData(obj, &pidAddr, 0, nullptr, &pidSize, &pid) != noErr || pid <= 0 || pid == myPID) {
            continue;
        }

        UInt32 runningOut = 0;
        UInt32 runSize = sizeof(runningOut);
        AudioObjectPropertyAddress runAddr = {
            kAudioProcessPropertyIsRunningOutput,
            kAudioObjectPropertyScopeGlobal,
            kAudioObjectPropertyElementMain
        };
        AudioObjectGetPropertyData(obj, &runAddr, 0, nullptr, &runSize, &runningOut);

        std::string bundleID;
        getStringProperty(obj, kAudioProcessPropertyBundleID, bundleID);

        // Include processes with a bundle ID (user apps) or anything actively outputting audio.
        if (bundleID.empty() && !runningOut) continue;

        CaepoProcessInfo info;
        std::memset(&info, 0, sizeof(info));
        info.pid = pid;
        info.isRunningOutput = (runningOut != 0);
        copyCString(info.bundleID, sizeof(info.bundleID), bundleID);
        copyCString(info.name, sizeof(info.name), bundleID);

        outList[written++] = info;
    }

    return written;
}

} // extern "C"
