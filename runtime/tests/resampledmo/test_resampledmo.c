/*
 * Native macOS ASan/UBSan unit tests for Athena's resampler_core.h
 * (used by runtime/proxies/resampledmo/resampledmo.c).
 *
 * Part of Athena Patch -- https://github.com/prsloan/AthenaPatchProject
 * SPDX-License-Identifier: GPL-3.0-or-later
 */

#include <assert.h>
#include <math.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

#include "../../proxies/resampledmo/resampler_core.h"

static int g_passed = 0;

#define CHECK(cond) do { \
    if (!(cond)) { \
        fprintf(stderr, "FAIL %s:%d: %s\n", __FILE__, __LINE__, #cond); \
        exit(1); \
    } \
    g_passed++; \
} while (0)

static void test_mono_48k_to_stereo_48k(void) {
    AthenaResamplerCore c;
    memset(&c, 0, sizeof(c));
    c.inFmt = (AthenaAudioStreamFmt){ ATHENA_FMT_FLOAT32, 48000, 1, 32, 4 };
    c.outFmt = (AthenaAudioStreamFmt){ ATHENA_FMT_FLOAT32, 48000, 2, 32, 8 };

    float in[512];
    for (int i = 0; i < 512; ++i) in[i] = sinf((float)i * 0.1f) * 0.5f;

    CHECK(athena_resampler_push_input(&c, (const uint8_t *)in, sizeof(in)) == 1);
    float out[1024];
    int incomplete = 0;
    size_t written = athena_resampler_pull_output(&c, (uint8_t *)out, sizeof(out), &incomplete);
    CHECK(written == 512 * 8);
    CHECK(incomplete == 0);
    for (int i = 0; i < 512; ++i) {
        CHECK(fabsf(out[i * 2] - in[i]) < 1e-6f);
        CHECK(fabsf(out[i * 2 + 1] - in[i]) < 1e-6f);
    }
    athena_resampler_free(&c);
}

static void test_mono_48k_to_stereo_44k1_naudio_bounds(void) {
    AthenaResamplerCore c;
    memset(&c, 0, sizeof(c));
    c.inFmt = (AthenaAudioStreamFmt){ ATHENA_FMT_FLOAT32, 48000, 1, 32, 4 };
    c.outFmt = (AthenaAudioStreamFmt){ ATHENA_FMT_FLOAT32, 44100, 2, 32, 8 };

    /* Simulate NAudio ResamplerDmoStream.Read across awkward buffer sizes for 200 iterations */
    const size_t sizes[] = { 512, 1024, 1470, 1471, 4410, 4411 };
    uint8_t bigOutBuf[44100 * 8]; /* NAudio allocates 1-second output buffer */

    double phase = 0.0;
    const double step = 2.0 * 3.14159265358979323846 * 440.0 / 48000.0;

    for (size_t s = 0; s < sizeof(sizes) / sizeof(sizes[0]); ++s) {
        athena_resampler_reset(&c);
        size_t targetOutBytes = sizes[s] * 8;
        for (int iter = 0; iter < 50; ++iter) {
            size_t outputBytesRead = 0;
            int guard = 0;
            while (outputBytesRead < targetOutBytes && guard++ < 16) {
                size_t remOutBytes = targetOutBytes - outputBytesRead;
                /* NAudio's exact OutputToInputPosition */
                size_t inBytes = (size_t)(((uint64_t)remOutBytes * (48000ULL * 4ULL)) / (44100ULL * 8ULL));
                inBytes -= inBytes % 4;
                if (inBytes == 0) break;
                size_t inFrames = inBytes / 4;
                float *inBuf = (float *)malloc(inBytes);
                CHECK(inBuf != NULL);
                for (size_t i = 0; i < inFrames; ++i) {
                    inBuf[i] = (float)(0.25 * sin(phase));
                    phase += step;
                }
                CHECK(athena_resampler_push_input(&c, (const uint8_t *)inBuf, inBytes) == 1);
                free(inBuf);

                int incomplete = 0;
                size_t got = athena_resampler_pull_output(&c, bigOutBuf, sizeof(bigOutBuf), &incomplete);
                /* CRITICAL: never exceed remOutBytes (would overflow NAudio RetrieveData) */
                CHECK(got <= remOutBytes);
                CHECK((got % 8) == 0);
                if (got == 0) break;
                /* Verify stereo symmetry and bounded amplitude */
                const float *fOut = (const float *)bigOutBuf;
                for (size_t f = 0; f < got / 8; ++f) {
                    CHECK(fabsf(fOut[f * 2] - fOut[f * 2 + 1]) < 1e-6f);
                    CHECK(fabsf(fOut[f * 2]) <= 0.30f);
                }
                outputBytesRead += got;
            }
            CHECK(outputBytesRead == targetOutBytes);
            /* Zero latency drift: internal queue must never grow unboundedly */
            CHECK(c.inFrameCount <= 4);
        }
    }
    athena_resampler_free(&c);
}

static void test_pcm16_stereo_to_mono_upsample(void) {
    AthenaResamplerCore c;
    memset(&c, 0, sizeof(c));
    c.inFmt = (AthenaAudioStreamFmt){ ATHENA_FMT_PCM16, 44100, 2, 16, 4 };
    c.outFmt = (AthenaAudioStreamFmt){ ATHENA_FMT_PCM16, 48000, 1, 16, 2 };

    int16_t in[441 * 2];
    for (int i = 0; i < 441; ++i) {
        in[i * 2] = 16384;     /* +0.5 */
        in[i * 2 + 1] = -8192; /* -0.25 -> mono avg = +0.125 (~4096) */
    }
    CHECK(athena_resampler_push_input(&c, (const uint8_t *)in, sizeof(in)) == 1);
    int16_t out[480];
    int incomplete = 0;
    size_t got = athena_resampler_pull_output(&c, (uint8_t *)out, sizeof(out), &incomplete);
    CHECK(got >= 478 * 2 && got <= 480 * 2);
    for (size_t i = 0; i < got / 2; ++i) {
        CHECK(abs((int)out[i] - 4096) <= 4);
    }
    athena_resampler_free(&c);
}

static void test_safety_guards(void) {
    AthenaResamplerCore c;
    memset(&c, 0, sizeof(c));
    /* Reject blockAlign smaller than channels * bytesPerSample (prevents buffer over-read). */
    c.inFmt = (AthenaAudioStreamFmt){ ATHENA_FMT_FLOAT32, 48000, 2, 32, 4 };
    c.outFmt = (AthenaAudioStreamFmt){ ATHENA_FMT_FLOAT32, 48000, 2, 32, 8 };
    uint8_t buf[16] = {0};
    CHECK(athena_resampler_push_input(&c, buf, sizeof(buf)) == 0);

    /* Reject oversized capacity request without infinite doubling loop. */
    c.inFmt = (AthenaAudioStreamFmt){ ATHENA_FMT_FLOAT32, 48000, 2, 32, 8 };
    CHECK(athena_resampler_ensure_capacity(&c, (size_t)0x90000000u) == 0);
    CHECK(athena_resampler_ensure_capacity(&c, ATHENA_RESAMPLER_MAX_FRAMES + 1) == 0);

    /* Reject > 16 channels (stack tmpIn/tmpOut bound). */
    c.inFmt = (AthenaAudioStreamFmt){ ATHENA_FMT_PCM16, 48000, 20, 16, 40 };
    CHECK(athena_resampler_push_input(&c, buf, sizeof(buf)) == 0);
    athena_resampler_free(&c);
}

int main(void) {
    test_mono_48k_to_stereo_48k();
    test_mono_48k_to_stereo_44k1_naudio_bounds();
    test_pcm16_stereo_to_mono_upsample();
    test_safety_guards();
    printf("PASS: %d resampler_core assertions succeeded.\n", g_passed);
    return 0;
}
