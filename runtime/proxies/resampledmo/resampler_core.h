/*
 * Portable PCM/Float decode, encode, channel mapping, and phase-continuous
 * linear resampling core shared between resampledmo.c (Win32 PE DLL) and
 * native macOS ASan/UBSan unit tests.
 *
 * Part of Athena Patch -- https://github.com/prsloan/AthenaPatchProject
 * SPDX-License-Identifier: GPL-3.0-or-later
 */

#ifndef ATHENA_RESAMPLER_CORE_H
#define ATHENA_RESAMPLER_CORE_H

#include <math.h>
#include <stddef.h>
#include <stdint.h>
#include <stdlib.h>
#include <string.h>

typedef enum {
    ATHENA_FMT_NONE = 0,
    ATHENA_FMT_PCM16,
    ATHENA_FMT_PCM24,
    ATHENA_FMT_PCM32,
    ATHENA_FMT_FLOAT32
} AthenaSampleFormat;

typedef struct {
    AthenaSampleFormat sampleFmt;
    uint32_t sampleRate;
    uint16_t channels;
    uint16_t bitsPerSample;
    uint16_t blockAlign;
} AthenaAudioStreamFmt;

typedef struct {
    AthenaAudioStreamFmt inFmt;
    AthenaAudioStreamFmt outFmt;
    float  *inFrames;
    size_t  inFrameCount;
    size_t  inFrameCapacity;
    double  srcPos;
    size_t  lastInputFrames;
} AthenaResamplerCore;

static inline float athena_clamp_f32(float v) {
    if (v > 1.0f) return 1.0f;
    if (v < -1.0f) return -1.0f;
    return v;
}

static inline void athena_decode_samples_to_float(
    const uint8_t *src, size_t sampleCount, AthenaSampleFormat fmt, float *dst
) {
    switch (fmt) {
    case ATHENA_FMT_FLOAT32:
        memcpy(dst, src, sampleCount * sizeof(float));
        break;
    case ATHENA_FMT_PCM16: {
        const int16_t *p = (const int16_t *)src;
        for (size_t i = 0; i < sampleCount; ++i) {
            dst[i] = (float)p[i] / 32768.0f;
        }
        break;
    }
    case ATHENA_FMT_PCM24:
        for (size_t i = 0; i < sampleCount; ++i) {
            const uint8_t *b = src + i * 3;
            int32_t v = (int32_t)((uint32_t)b[0] | ((uint32_t)b[1] << 8) | ((uint32_t)b[2] << 16));
            if (v & 0x00800000) v |= (int32_t)0xFF000000;
            dst[i] = (float)v / 8388608.0f;
        }
        break;
    case ATHENA_FMT_PCM32: {
        const int32_t *p = (const int32_t *)src;
        for (size_t i = 0; i < sampleCount; ++i) {
            dst[i] = (float)((double)p[i] / 2147483648.0);
        }
        break;
    }
    default:
        memset(dst, 0, sampleCount * sizeof(float));
        break;
    }
}

static inline void athena_encode_frame_from_float(
    const float *frame, uint16_t channels, AthenaSampleFormat fmt, uint8_t *dst
) {
    switch (fmt) {
    case ATHENA_FMT_FLOAT32:
        memcpy(dst, frame, channels * sizeof(float));
        break;
    case ATHENA_FMT_PCM16: {
        int16_t *p = (int16_t *)dst;
        for (uint16_t c = 0; c < channels; ++c) {
            float s = athena_clamp_f32(frame[c]);
            int32_t v = (int32_t)lrintf(s * 32767.0f);
            if (v > 32767) v = 32767;
            if (v < -32768) v = -32768;
            p[c] = (int16_t)v;
        }
        break;
    }
    case ATHENA_FMT_PCM24:
        for (uint16_t c = 0; c < channels; ++c) {
            float s = athena_clamp_f32(frame[c]);
            int32_t v = (int32_t)lrintf(s * 8388607.0f);
            if (v > 8388607) v = 8388607;
            if (v < -8388608) v = -8388608;
            uint32_t u = (uint32_t)v;
            dst[c * 3 + 0] = (uint8_t)(u & 0xFFu);
            dst[c * 3 + 1] = (uint8_t)((u >> 8) & 0xFFu);
            dst[c * 3 + 2] = (uint8_t)((u >> 16) & 0xFFu);
        }
        break;
    case ATHENA_FMT_PCM32: {
        int32_t *p = (int32_t *)dst;
        for (uint16_t c = 0; c < channels; ++c) {
            double s = (double)athena_clamp_f32(frame[c]);
            double v = s * 2147483647.0;
            if (v > 2147483647.0) v = 2147483647.0;
            if (v < -2147483648.0) v = -2147483648.0;
            p[c] = (int32_t)v;
        }
        break;
    }
    default:
        break;
    }
}

static inline void athena_map_channels(
    const float *inFrame, uint16_t inCh, float *outFrame, uint16_t outCh
) {
    if (inCh == outCh) {
        for (uint16_t c = 0; c < outCh; ++c) outFrame[c] = inFrame[c];
    } else if (inCh == 1) {
        float mono = inFrame[0];
        if (outCh >= 2) {
            outFrame[0] = mono;
            outFrame[1] = mono;
            for (uint16_t c = 2; c < outCh; ++c) outFrame[c] = 0.0f;
        } else {
            outFrame[0] = mono;
        }
    } else if (outCh == 1) {
        float sum = 0.0f;
        for (uint16_t c = 0; c < inCh; ++c) sum += inFrame[c];
        outFrame[0] = sum / (float)inCh;
    } else {
        uint16_t common = (inCh < outCh) ? inCh : outCh;
        for (uint16_t c = 0; c < common; ++c) outFrame[c] = inFrame[c];
        for (uint16_t c = common; c < outCh; ++c) outFrame[c] = 0.0f;
    }
}

static inline void athena_resampler_reset(AthenaResamplerCore *core) {
    core->inFrameCount = 0;
    core->srcPos = 0.0;
    core->lastInputFrames = 0;
}

static inline void athena_resampler_free(AthenaResamplerCore *core) {
    free(core->inFrames);
    core->inFrames = NULL;
    core->inFrameCapacity = 0;
    athena_resampler_reset(core);
}

#define ATHENA_RESAMPLER_MAX_FRAMES   (4u * 1024u * 1024u)
#define ATHENA_RESAMPLER_MAX_CHANNELS 16u

static inline uint16_t athena_sample_byte_width(AthenaSampleFormat fmt) {
    switch (fmt) {
    case ATHENA_FMT_PCM16:   return 2;
    case ATHENA_FMT_PCM24:   return 3;
    case ATHENA_FMT_PCM32:   return 4;
    case ATHENA_FMT_FLOAT32: return 4;
    default:                 return 0;
    }
}

static inline int athena_resampler_ensure_capacity(AthenaResamplerCore *core, size_t neededFrames) {
    if (neededFrames > ATHENA_RESAMPLER_MAX_FRAMES) {
        return 0;
    }
    if (neededFrames <= core->inFrameCapacity) {
        return 1;
    }
    size_t newCap = core->inFrameCapacity ? core->inFrameCapacity : 8192;
    while (newCap < neededFrames) {
        if (newCap >= ATHENA_RESAMPLER_MAX_FRAMES / 2) {
            newCap = ATHENA_RESAMPLER_MAX_FRAMES;
            break;
        }
        newCap *= 2;
    }
    if (newCap > ATHENA_RESAMPLER_MAX_FRAMES) {
        return 0;
    }
    uint16_t ch = core->inFmt.channels ? core->inFmt.channels : 2;
    if (ch > ATHENA_RESAMPLER_MAX_CHANNELS) {
        return 0;
    }
    float *grown = (float *)realloc(core->inFrames, newCap * (size_t)ch * sizeof(float));
    if (!grown) {
        return 0;
    }
    core->inFrames = grown;
    core->inFrameCapacity = newCap;
    return 1;
}

static inline int athena_resampler_push_input(
    AthenaResamplerCore *core, const uint8_t *srcData, size_t srcLen
) {
    uint16_t inCh = core->inFmt.channels;
    uint16_t bps = athena_sample_byte_width(core->inFmt.sampleFmt);
    if (inCh == 0 || inCh > ATHENA_RESAMPLER_MAX_CHANNELS || bps == 0 ||
        core->inFmt.blockAlign < (uint16_t)(inCh * bps)) {
        return 0;
    }
    size_t frames = srcLen / core->inFmt.blockAlign;
    core->lastInputFrames = frames;
    if (frames == 0 || !srcData) return 1;
    if (core->inFrameCount > ATHENA_RESAMPLER_MAX_FRAMES ||
        frames > ATHENA_RESAMPLER_MAX_FRAMES - core->inFrameCount) {
        return 0;
    }
    if (!athena_resampler_ensure_capacity(core, core->inFrameCount + frames)) return 0;
    float *dst = core->inFrames + (core->inFrameCount * inCh);
    athena_decode_samples_to_float(srcData, frames * inCh, core->inFmt.sampleFmt, dst);
    core->inFrameCount += frames;
    return 1;
}

/*
 * Produces resampled output into dstData (capacity maxOutBytes).
 * Sets *outIncomplete = 1 if additional output frames remain queued.
 * Returns number of output BYTES written.
 */
static inline size_t athena_resampler_pull_output(
    AthenaResamplerCore *core, uint8_t *dstData, size_t maxOutBytes, int *outIncomplete
) {
    if (outIncomplete) *outIncomplete = 0;
    uint16_t inCh = core->inFmt.channels;
    uint16_t outCh = core->outFmt.channels;
    uint16_t outAlign = core->outFmt.blockAlign;
    uint16_t outBps = athena_sample_byte_width(core->outFmt.sampleFmt);
    if (!dstData || outBps == 0 || inCh == 0 || outCh == 0 ||
        inCh > ATHENA_RESAMPLER_MAX_CHANNELS || outCh > ATHENA_RESAMPLER_MAX_CHANNELS ||
        outAlign < (uint16_t)(outCh * outBps) ||
        core->inFmt.sampleRate == 0 || core->outFmt.sampleRate == 0) {
        return 0;
    }

    size_t maxOutFrames = maxOutBytes / outAlign;
    /*
     * Bound output frames to ceil(lastInputFrames * outRate / inRate).
     * Since NAudio computes lastInputFrames = floor(remOutFrames * inRate / outRate),
     * ceil(lastInputFrames * outRate / inRate) <= remOutFrames ALWAYS — guaranteeing
     * both zero buffer overflow in NAudio's RetrieveData and zero latency drift.
     */
    if (core->lastInputFrames > 0) {
        size_t safeCap = (size_t)(((uint64_t)core->lastInputFrames * (uint64_t)core->outFmt.sampleRate
                                   + (uint64_t)core->inFmt.sampleRate - 1ULL)
                                  / (uint64_t)core->inFmt.sampleRate);
        if (safeCap == 0) safeCap = 1;
        if (maxOutFrames > safeCap) {
            maxOutFrames = safeCap;
        }
    }

    size_t outProduced = 0;
    float tmpIn[16];
    float tmpOut[16];

    if (core->inFmt.sampleRate == core->outFmt.sampleRate) {
        size_t avail = core->inFrameCount;
        size_t toEmit = (avail < maxOutFrames) ? avail : maxOutFrames;
        for (size_t i = 0; i < toEmit; ++i) {
            const float *srcF = core->inFrames + (i * inCh);
            athena_map_channels(srcF, inCh, tmpOut, outCh);
            athena_encode_frame_from_float(tmpOut, outCh, core->outFmt.sampleFmt, dstData + (i * outAlign));
        }
        outProduced = toEmit;
        if (toEmit < core->inFrameCount) {
            size_t rem = core->inFrameCount - toEmit;
            memmove(core->inFrames, core->inFrames + (toEmit * inCh), rem * inCh * sizeof(float));
            core->inFrameCount = rem;
        } else {
            core->inFrameCount = 0;
        }
        core->srcPos = 0.0;
        if (outIncomplete && core->inFrameCount > 0) {
            *outIncomplete = 1;
        }
    } else {
        double step = (double)core->inFmt.sampleRate / (double)core->outFmt.sampleRate;
        double pos = core->srcPos;
        size_t total = core->inFrameCount;

        while (outProduced < maxOutFrames && total >= 2 && (pos + 1.0) < (double)total) {
            size_t idx0 = (size_t)pos;
            size_t idx1 = idx0 + 1;
            float frac = (float)(pos - (double)idx0);
            const float *f0 = core->inFrames + (idx0 * inCh);
            const float *f1 = core->inFrames + (idx1 * inCh);
            for (uint16_t c = 0; c < inCh; ++c) {
                tmpIn[c] = f0[c] + (f1[c] - f0[c]) * frac;
            }
            athena_map_channels(tmpIn, inCh, tmpOut, outCh);
            athena_encode_frame_from_float(tmpOut, outCh, core->outFmt.sampleFmt, dstData + (outProduced * outAlign));
            outProduced++;
            pos += step;
        }

        size_t consumed = (size_t)floor(pos);
        if (consumed > 0) {
            if (consumed >= core->inFrameCount) {
                core->inFrameCount = 0;
                pos = 0.0;
            } else {
                size_t rem = core->inFrameCount - consumed;
                memmove(core->inFrames, core->inFrames + (consumed * inCh), rem * inCh * sizeof(float));
                core->inFrameCount = rem;
                pos -= (double)consumed;
            }
        }
        core->srcPos = pos;

        if (outIncomplete && core->inFrameCount >= 2 && (core->srcPos + 1.0) < (double)core->inFrameCount) {
            *outIncomplete = 1;
        }
    }

    core->lastInputFrames = 0;
    return outProduced * outAlign;
}

#endif /* ATHENA_RESAMPLER_CORE_H */
