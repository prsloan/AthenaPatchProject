/*
 * Athena Patch — IMediaObject Audio Resampler DMO (resampledmo.dll)
 *
 * Fixes Wine's stubbed IMediaObject::GetInputStatus (E_NOTIMPL) in
 * CLSID_CResamplerMediaObject ({f447b69e-1884-4a7e-8055-346f74d6edb3}),
 * which breaks NAudio.Wave.WasapiOut / ResamplerDmoStream (used by vPilot
 * Audio for VATSIM and other .NET WASAPI apps whenever mono/48kHz audio must
 * be upmixed/resampled to macOS CoreAudio stereo 44.1/48kHz endpoints).
 *
 * Part of Athena Patch -- https://github.com/prsloan/AthenaPatchProject
 * SPDX-License-Identifier: GPL-3.0-or-later
 */

#define COBJMACROS
#define CINTERFACE
#define WIN32_LEAN_AND_MEAN

#include <windows.h>
#include <objbase.h>
#include <mmreg.h>
#include <math.h>
#include <stddef.h>
#include <stdint.h>
#include <stdlib.h>
#include <string.h>

#include "resampler_core.h"

/* ---- GUIDs ---- */

static const GUID ATHENA_CLSID_CResamplerMediaObject = {
    0xf447b69e, 0x1884, 0x4a7e,
    { 0x80, 0x55, 0x34, 0x6f, 0x74, 0xd6, 0xed, 0xb3 }
};

static const GUID ATHENA_IID_IMediaObject = {
    0xd8ad0f58, 0x5494, 0x4102,
    { 0x97, 0xc5, 0xec, 0x79, 0x8e, 0x59, 0xbc, 0xf4 }
};

static const GUID ATHENA_IID_IWMResamplerProps = {
    0xe7e9984f, 0xf09f, 0x4da4,
    { 0x90, 0x3f, 0x6e, 0x2e, 0x0e, 0xfe, 0x56, 0xb5 }
};

static const GUID ATHENA_IID_IPropertyStore = {
    0x886d8eeb, 0x8cf2, 0x4446,
    { 0x8d, 0x02, 0xcd, 0xba, 0x1d, 0xbd, 0xcf, 0x99 }
};

static const GUID ATHENA_MEDIATYPE_Audio = {
    0x73647561, 0x0000, 0x0010,
    { 0x80, 0x00, 0x00, 0xaa, 0x00, 0x38, 0x9b, 0x71 }
};

static const GUID ATHENA_FORMAT_WaveFormatEx = {
    0x05589f81, 0xc356, 0x11ce,
    { 0xbf, 0x01, 0x00, 0xaa, 0x00, 0x55, 0x59, 0x5a }
};

static const GUID ATHENA_SUBTYPE_PCM = {
    0x00000001, 0x0000, 0x0010,
    { 0x80, 0x00, 0x00, 0xaa, 0x00, 0x38, 0x9b, 0x71 }
};

static const GUID ATHENA_SUBTYPE_IEEE_FLOAT = {
    0x00000003, 0x0000, 0x0010,
    { 0x80, 0x00, 0x00, 0xaa, 0x00, 0x38, 0x9b, 0x71 }
};

/* ---- DMO ABI Definitions ---- */

typedef LONGLONG REFERENCE_TIME;

#define DMO_E_INVALIDSTREAMINDEX ((HRESULT)0x80040201L)
#define DMO_E_INVALIDTYPE        ((HRESULT)0x80040202L)
#define DMO_E_TYPE_NOT_SET       ((HRESULT)0x80040203L)
#define DMO_E_NO_MORE_ITEMS      ((HRESULT)0x80040206L)

#define DMO_SET_TYPEF_TEST_ONLY  0x00000001
#define DMO_SET_TYPEF_CLEAR      0x00000002

#define DMO_INPUT_STATUSF_ACCEPT_DATA      0x00000001
#define DMO_OUTPUT_DATA_BUFFERF_INCOMPLETE 0x01000000

typedef struct _ATHENA_DMO_MEDIA_TYPE {
    GUID     majortype;
    GUID     subtype;
    BOOL     bFixedSizeSamples;
    BOOL     bTemporalCompression;
    ULONG    lSampleSize;
    GUID     formattype;
    IUnknown *pUnk;
    ULONG    cbFormat;
    BYTE     *pbFormat;
} ATHENA_DMO_MEDIA_TYPE;

typedef struct _ATHENA_IMediaBuffer ATHENA_IMediaBuffer;

typedef struct _ATHENA_IMediaBufferVtbl {
    HRESULT (STDMETHODCALLTYPE *QueryInterface)(ATHENA_IMediaBuffer *This, REFIID riid, void **ppv);
    ULONG   (STDMETHODCALLTYPE *AddRef)(ATHENA_IMediaBuffer *This);
    ULONG   (STDMETHODCALLTYPE *Release)(ATHENA_IMediaBuffer *This);
    HRESULT (STDMETHODCALLTYPE *SetLength)(ATHENA_IMediaBuffer *This, DWORD cbLength);
    HRESULT (STDMETHODCALLTYPE *GetMaxLength)(ATHENA_IMediaBuffer *This, DWORD *pcbMaxLength);
    HRESULT (STDMETHODCALLTYPE *GetBufferAndLength)(ATHENA_IMediaBuffer *This, BYTE **ppBuffer, DWORD *pcbLength);
} ATHENA_IMediaBufferVtbl;

struct _ATHENA_IMediaBuffer {
    const ATHENA_IMediaBufferVtbl *lpVtbl;
};

typedef struct _ATHENA_DMO_OUTPUT_DATA_BUFFER {
    ATHENA_IMediaBuffer *pBuffer;
    DWORD                dwStatus;
    REFERENCE_TIME       rtTimestamp;
    REFERENCE_TIME       rtTimelength;
} ATHENA_DMO_OUTPUT_DATA_BUFFER;

typedef struct _ATHENA_IMediaObject ATHENA_IMediaObject;

typedef struct _ATHENA_IMediaObjectVtbl {
    HRESULT (STDMETHODCALLTYPE *QueryInterface)(ATHENA_IMediaObject *This, REFIID riid, void **ppv);
    ULONG   (STDMETHODCALLTYPE *AddRef)(ATHENA_IMediaObject *This);
    ULONG   (STDMETHODCALLTYPE *Release)(ATHENA_IMediaObject *This);
    HRESULT (STDMETHODCALLTYPE *GetStreamCount)(ATHENA_IMediaObject *This, DWORD *pcInputStreams, DWORD *pcOutputStreams);
    HRESULT (STDMETHODCALLTYPE *GetInputStreamInfo)(ATHENA_IMediaObject *This, DWORD dwInputStreamIndex, DWORD *pdwFlags);
    HRESULT (STDMETHODCALLTYPE *GetOutputStreamInfo)(ATHENA_IMediaObject *This, DWORD dwOutputStreamIndex, DWORD *pdwFlags);
    HRESULT (STDMETHODCALLTYPE *GetInputType)(ATHENA_IMediaObject *This, DWORD dwInputStreamIndex, DWORD dwTypeIndex, ATHENA_DMO_MEDIA_TYPE *pmt);
    HRESULT (STDMETHODCALLTYPE *GetOutputType)(ATHENA_IMediaObject *This, DWORD dwOutputStreamIndex, DWORD dwTypeIndex, ATHENA_DMO_MEDIA_TYPE *pmt);
    HRESULT (STDMETHODCALLTYPE *SetInputType)(ATHENA_IMediaObject *This, DWORD dwInputStreamIndex, const ATHENA_DMO_MEDIA_TYPE *pmt, DWORD dwFlags);
    HRESULT (STDMETHODCALLTYPE *SetOutputType)(ATHENA_IMediaObject *This, DWORD dwOutputStreamIndex, const ATHENA_DMO_MEDIA_TYPE *pmt, DWORD dwFlags);
    HRESULT (STDMETHODCALLTYPE *GetInputCurrentType)(ATHENA_IMediaObject *This, DWORD dwInputStreamIndex, ATHENA_DMO_MEDIA_TYPE *pmt);
    HRESULT (STDMETHODCALLTYPE *GetOutputCurrentType)(ATHENA_IMediaObject *This, DWORD dwOutputStreamIndex, ATHENA_DMO_MEDIA_TYPE *pmt);
    HRESULT (STDMETHODCALLTYPE *GetInputSizeInfo)(ATHENA_IMediaObject *This, DWORD dwInputStreamIndex, DWORD *pcbSize, DWORD *pcbMaxLookahead, DWORD *pcbAlignment);
    HRESULT (STDMETHODCALLTYPE *GetOutputSizeInfo)(ATHENA_IMediaObject *This, DWORD dwOutputStreamIndex, DWORD *pcbSize, DWORD *pcbAlignment);
    HRESULT (STDMETHODCALLTYPE *GetInputMaxLatency)(ATHENA_IMediaObject *This, DWORD dwInputStreamIndex, REFERENCE_TIME *prtMaxLatency);
    HRESULT (STDMETHODCALLTYPE *SetInputMaxLatency)(ATHENA_IMediaObject *This, DWORD dwInputStreamIndex, REFERENCE_TIME rtMaxLatency);
    HRESULT (STDMETHODCALLTYPE *Flush)(ATHENA_IMediaObject *This);
    HRESULT (STDMETHODCALLTYPE *Discontinuity)(ATHENA_IMediaObject *This, DWORD dwInputStreamIndex);
    HRESULT (STDMETHODCALLTYPE *AllocateStreamingResources)(ATHENA_IMediaObject *This);
    HRESULT (STDMETHODCALLTYPE *FreeStreamingResources)(ATHENA_IMediaObject *This);
    HRESULT (STDMETHODCALLTYPE *GetInputStatus)(ATHENA_IMediaObject *This, DWORD dwInputStreamIndex, DWORD *dwFlags);
    HRESULT (STDMETHODCALLTYPE *ProcessInput)(ATHENA_IMediaObject *This, DWORD dwInputStreamIndex, ATHENA_IMediaBuffer *pBuffer, DWORD dwFlags, REFERENCE_TIME rtTimestamp, REFERENCE_TIME rtTimelength);
    HRESULT (STDMETHODCALLTYPE *ProcessOutput)(ATHENA_IMediaObject *This, DWORD dwFlags, DWORD cOutputBufferCount, ATHENA_DMO_OUTPUT_DATA_BUFFER *pOutputBuffers, DWORD *pdwStatus);
    HRESULT (STDMETHODCALLTYPE *Lock)(ATHENA_IMediaObject *This, LONG bLock);
} ATHENA_IMediaObjectVtbl;

struct _ATHENA_IMediaObject {
    const ATHENA_IMediaObjectVtbl *lpVtbl;
};

typedef struct _ATHENA_IWMResamplerProps ATHENA_IWMResamplerProps;

typedef struct _ATHENA_IWMResamplerPropsVtbl {
    HRESULT (STDMETHODCALLTYPE *QueryInterface)(ATHENA_IWMResamplerProps *This, REFIID riid, void **ppv);
    ULONG   (STDMETHODCALLTYPE *AddRef)(ATHENA_IWMResamplerProps *This);
    ULONG   (STDMETHODCALLTYPE *Release)(ATHENA_IWMResamplerProps *This);
    HRESULT (STDMETHODCALLTYPE *SetHalfFilterLength)(ATHENA_IWMResamplerProps *This, LONG lhalfFilterLen);
    HRESULT (STDMETHODCALLTYPE *SetUserChannelMtx)(ATHENA_IWMResamplerProps *This, float *userChannelMtx);
} ATHENA_IWMResamplerPropsVtbl;

struct _ATHENA_IWMResamplerProps {
    const ATHENA_IWMResamplerPropsVtbl *lpVtbl;
};

typedef struct _ATHENA_IPropertyStore ATHENA_IPropertyStore;

typedef struct _ATHENA_IPropertyStoreVtbl {
    HRESULT (STDMETHODCALLTYPE *QueryInterface)(ATHENA_IPropertyStore *This, REFIID riid, void **ppv);
    ULONG   (STDMETHODCALLTYPE *AddRef)(ATHENA_IPropertyStore *This);
    ULONG   (STDMETHODCALLTYPE *Release)(ATHENA_IPropertyStore *This);
    HRESULT (STDMETHODCALLTYPE *GetCount)(ATHENA_IPropertyStore *This, DWORD *cProps);
    HRESULT (STDMETHODCALLTYPE *GetAt)(ATHENA_IPropertyStore *This, DWORD iProp, void *pkey);
    HRESULT (STDMETHODCALLTYPE *GetValue)(ATHENA_IPropertyStore *This, const void *key, void *pv);
    HRESULT (STDMETHODCALLTYPE *SetValue)(ATHENA_IPropertyStore *This, const void *key, const void *propvar);
    HRESULT (STDMETHODCALLTYPE *Commit)(ATHENA_IPropertyStore *This);
} ATHENA_IPropertyStoreVtbl;

struct _ATHENA_IPropertyStore {
    const ATHENA_IPropertyStoreVtbl *lpVtbl;
};

/* ---- Media Type Storage ---- */

typedef struct {
    BOOL                  valid;
    AthenaAudioStreamFmt  fmt;
    ATHENA_DMO_MEDIA_TYPE rawType;
    BYTE                  rawFormat[sizeof(WAVEFORMATEXTENSIBLE)];
} StoredMediaType;

static BOOL parse_media_type(const ATHENA_DMO_MEDIA_TYPE *pmt, StoredMediaType *out) {
    if (!pmt || !pmt->pbFormat || pmt->cbFormat < sizeof(WAVEFORMATEX)) return FALSE;
    if (!IsEqualGUID(&pmt->majortype, &ATHENA_MEDIATYPE_Audio)) return FALSE;
    if (!IsEqualGUID(&pmt->formattype, &ATHENA_FORMAT_WaveFormatEx)) return FALSE;

    const WAVEFORMATEX *wfx = (const WAVEFORMATEX *)pmt->pbFormat;
    if (wfx->nChannels == 0 || wfx->nChannels > 16 || wfx->nSamplesPerSec == 0) return FALSE;

    BOOL isFloat = FALSE;
    BOOL isPcm = FALSE;
    if (wfx->wFormatTag == WAVE_FORMAT_IEEE_FLOAT) {
        isFloat = TRUE;
    } else if (wfx->wFormatTag == WAVE_FORMAT_PCM) {
        isPcm = TRUE;
    } else if (wfx->wFormatTag == WAVE_FORMAT_EXTENSIBLE &&
               pmt->cbFormat >= sizeof(WAVEFORMATEXTENSIBLE)) {
        const WAVEFORMATEXTENSIBLE *wfxe = (const WAVEFORMATEXTENSIBLE *)pmt->pbFormat;
        if (IsEqualGUID(&wfxe->SubFormat, &ATHENA_SUBTYPE_IEEE_FLOAT)) isFloat = TRUE;
        else if (IsEqualGUID(&wfxe->SubFormat, &ATHENA_SUBTYPE_PCM)) isPcm = TRUE;
    }

    AthenaSampleFormat sf = ATHENA_FMT_NONE;
    if (isFloat && wfx->wBitsPerSample == 32) sf = ATHENA_FMT_FLOAT32;
    else if (isPcm && wfx->wBitsPerSample == 16) sf = ATHENA_FMT_PCM16;
    else if (isPcm && wfx->wBitsPerSample == 24) sf = ATHENA_FMT_PCM24;
    else if (isPcm && wfx->wBitsPerSample == 32) sf = ATHENA_FMT_PCM32;
    else return FALSE;

    if (wfx->nChannels == 0 || wfx->nChannels > ATHENA_RESAMPLER_MAX_CHANNELS) return FALSE;
    uint16_t expectedAlign = (uint16_t)(wfx->nChannels * (wfx->wBitsPerSample / 8));
    if (expectedAlign == 0) return FALSE;
    if (wfx->nBlockAlign != 0 && wfx->nBlockAlign != expectedAlign) return FALSE;

    if (out) {
        memset(out, 0, sizeof(*out));
        out->valid = TRUE;
        out->fmt.sampleFmt = sf;
        out->fmt.sampleRate = wfx->nSamplesPerSec;
        out->fmt.channels = wfx->nChannels;
        out->fmt.bitsPerSample = wfx->wBitsPerSample;
        out->fmt.blockAlign = expectedAlign;
        out->rawType = *pmt;
        out->rawType.pUnk = NULL;
        ULONG copyLen = pmt->cbFormat;
        if (copyLen > sizeof(out->rawFormat)) copyLen = sizeof(out->rawFormat);
        memcpy(out->rawFormat, pmt->pbFormat, copyLen);
        out->rawType.cbFormat = copyLen;
        out->rawType.pbFormat = out->rawFormat;
    }
    return TRUE;
}

/* ---- Resampler COM Object ---- */

typedef struct {
    ATHENA_IMediaObject      mediaObj;
    ATHENA_IWMResamplerProps props;
    ATHENA_IPropertyStore    propStore;
    LONG                     refCount;
    CRITICAL_SECTION         cs;
    StoredMediaType          inType;
    StoredMediaType          outType;
    AthenaResamplerCore      core;
    LONG                     halfFilterLength;
} ResamplerObj;

static inline ResamplerObj *obj_from_media(ATHENA_IMediaObject *iface) {
    return (ResamplerObj *)iface;
}

static inline ResamplerObj *obj_from_props(ATHENA_IWMResamplerProps *iface) {
    return (ResamplerObj *)((BYTE *)iface - offsetof(ResamplerObj, props));
}

static inline ResamplerObj *obj_from_propstore(ATHENA_IPropertyStore *iface) {
    return (ResamplerObj *)((BYTE *)iface - offsetof(ResamplerObj, propStore));
}

static HRESULT STDMETHODCALLTYPE resampler_QueryInterface(ATHENA_IMediaObject *This, REFIID riid, void **ppv) {
    if (!ppv) return E_POINTER;
    *ppv = NULL;
    if (!riid) return E_INVALIDARG;
    ResamplerObj *obj = obj_from_media(This);

    if (IsEqualIID(riid, &IID_IUnknown) || IsEqualIID(riid, &ATHENA_IID_IMediaObject)) {
        *ppv = &obj->mediaObj;
        InterlockedIncrement(&obj->refCount);
        return S_OK;
    }
    if (IsEqualIID(riid, &ATHENA_IID_IWMResamplerProps)) {
        *ppv = &obj->props;
        InterlockedIncrement(&obj->refCount);
        return S_OK;
    }
    if (IsEqualIID(riid, &ATHENA_IID_IPropertyStore)) {
        *ppv = &obj->propStore;
        InterlockedIncrement(&obj->refCount);
        return S_OK;
    }
    return E_NOINTERFACE;
}

static ULONG STDMETHODCALLTYPE resampler_AddRef(ATHENA_IMediaObject *This) {
    return (ULONG)InterlockedIncrement(&obj_from_media(This)->refCount);
}

static ULONG STDMETHODCALLTYPE resampler_Release(ATHENA_IMediaObject *This) {
    ResamplerObj *obj = obj_from_media(This);
    ULONG rc = (ULONG)InterlockedDecrement(&obj->refCount);
    if (rc == 0) {
        DeleteCriticalSection(&obj->cs);
        athena_resampler_free(&obj->core);
        free(obj);
    }
    return rc;
}

static HRESULT STDMETHODCALLTYPE resampler_GetStreamCount(ATHENA_IMediaObject *This, DWORD *pcIn, DWORD *pcOut) {
    (void)This;
    if (!pcIn || !pcOut) return E_POINTER;
    *pcIn = 1;
    *pcOut = 1;
    return S_OK;
}

static HRESULT STDMETHODCALLTYPE resampler_GetInputStreamInfo(ATHENA_IMediaObject *This, DWORD idx, DWORD *pdwFlags) {
    (void)This;
    if (idx != 0) return DMO_E_INVALIDSTREAMINDEX;
    if (!pdwFlags) return E_POINTER;
    *pdwFlags = 0;
    return S_OK;
}

static HRESULT STDMETHODCALLTYPE resampler_GetOutputStreamInfo(ATHENA_IMediaObject *This, DWORD idx, DWORD *pdwFlags) {
    (void)This;
    if (idx != 0) return DMO_E_INVALIDSTREAMINDEX;
    if (!pdwFlags) return E_POINTER;
    *pdwFlags = 0;
    return S_OK;
}

static HRESULT STDMETHODCALLTYPE resampler_GetInputType(ATHENA_IMediaObject *This, DWORD idx, DWORD typeIdx, ATHENA_DMO_MEDIA_TYPE *pmt) {
    (void)This;
    if (idx != 0) return DMO_E_INVALIDSTREAMINDEX;
    if (typeIdx >= 2) return DMO_E_NO_MORE_ITEMS;
    if (pmt) {
        memset(pmt, 0, sizeof(*pmt));
        pmt->majortype = ATHENA_MEDIATYPE_Audio;
        pmt->subtype = (typeIdx == 0) ? ATHENA_SUBTYPE_IEEE_FLOAT : ATHENA_SUBTYPE_PCM;
    }
    return S_OK;
}

static HRESULT STDMETHODCALLTYPE resampler_GetOutputType(ATHENA_IMediaObject *This, DWORD idx, DWORD typeIdx, ATHENA_DMO_MEDIA_TYPE *pmt) {
    (void)This;
    if (idx != 0) return DMO_E_INVALIDSTREAMINDEX;
    if (typeIdx >= 2) return DMO_E_NO_MORE_ITEMS;
    if (pmt) {
        memset(pmt, 0, sizeof(*pmt));
        pmt->majortype = ATHENA_MEDIATYPE_Audio;
        pmt->subtype = (typeIdx == 0) ? ATHENA_SUBTYPE_IEEE_FLOAT : ATHENA_SUBTYPE_PCM;
    }
    return S_OK;
}

static HRESULT STDMETHODCALLTYPE resampler_SetInputType(ATHENA_IMediaObject *This, DWORD idx, const ATHENA_DMO_MEDIA_TYPE *pmt, DWORD dwFlags) {
    if (idx != 0) return DMO_E_INVALIDSTREAMINDEX;
    ResamplerObj *obj = obj_from_media(This);

    EnterCriticalSection(&obj->cs);
    if (dwFlags & DMO_SET_TYPEF_CLEAR) {
        obj->inType.valid = FALSE;
        athena_resampler_reset(&obj->core);
        LeaveCriticalSection(&obj->cs);
        return S_OK;
    }
    StoredMediaType parsed;
    if (!parse_media_type(pmt, &parsed)) {
        LeaveCriticalSection(&obj->cs);
        return DMO_E_INVALIDTYPE;
    }
    if (!(dwFlags & DMO_SET_TYPEF_TEST_ONLY)) {
        obj->inType = parsed;
        athena_resampler_free(&obj->core);
        obj->core.inFmt = parsed.fmt;
    }
    LeaveCriticalSection(&obj->cs);
    return S_OK;
}

static HRESULT STDMETHODCALLTYPE resampler_SetOutputType(ATHENA_IMediaObject *This, DWORD idx, const ATHENA_DMO_MEDIA_TYPE *pmt, DWORD dwFlags) {
    if (idx != 0) return DMO_E_INVALIDSTREAMINDEX;
    ResamplerObj *obj = obj_from_media(This);

    EnterCriticalSection(&obj->cs);
    if (dwFlags & DMO_SET_TYPEF_CLEAR) {
        obj->outType.valid = FALSE;
        athena_resampler_reset(&obj->core);
        LeaveCriticalSection(&obj->cs);
        return S_OK;
    }
    StoredMediaType parsed;
    if (!parse_media_type(pmt, &parsed)) {
        LeaveCriticalSection(&obj->cs);
        return DMO_E_INVALIDTYPE;
    }
    if (!(dwFlags & DMO_SET_TYPEF_TEST_ONLY)) {
        obj->outType = parsed;
        obj->core.outFmt = parsed.fmt;
        athena_resampler_reset(&obj->core);
    }
    LeaveCriticalSection(&obj->cs);
    return S_OK;
}

static HRESULT copy_current_type(const StoredMediaType *mt, ATHENA_DMO_MEDIA_TYPE *pmt) {
    if (!pmt) return E_POINTER;
    if (!mt->valid) return DMO_E_TYPE_NOT_SET;
    *pmt = mt->rawType;
    pmt->pUnk = NULL;
    if (mt->rawType.cbFormat > 0) {
        pmt->pbFormat = (BYTE *)CoTaskMemAlloc(mt->rawType.cbFormat);
        if (!pmt->pbFormat) {
            pmt->cbFormat = 0;
            return E_OUTOFMEMORY;
        }
        memcpy(pmt->pbFormat, mt->rawFormat, mt->rawType.cbFormat);
    } else {
        pmt->pbFormat = NULL;
    }
    return S_OK;
}

static HRESULT STDMETHODCALLTYPE resampler_GetInputCurrentType(ATHENA_IMediaObject *This, DWORD idx, ATHENA_DMO_MEDIA_TYPE *pmt) {
    if (idx != 0) return DMO_E_INVALIDSTREAMINDEX;
    ResamplerObj *obj = obj_from_media(This);
    EnterCriticalSection(&obj->cs);
    HRESULT hr = copy_current_type(&obj->inType, pmt);
    LeaveCriticalSection(&obj->cs);
    return hr;
}

static HRESULT STDMETHODCALLTYPE resampler_GetOutputCurrentType(ATHENA_IMediaObject *This, DWORD idx, ATHENA_DMO_MEDIA_TYPE *pmt) {
    if (idx != 0) return DMO_E_INVALIDSTREAMINDEX;
    ResamplerObj *obj = obj_from_media(This);
    EnterCriticalSection(&obj->cs);
    HRESULT hr = copy_current_type(&obj->outType, pmt);
    LeaveCriticalSection(&obj->cs);
    return hr;
}

static HRESULT STDMETHODCALLTYPE resampler_GetInputSizeInfo(ATHENA_IMediaObject *This, DWORD idx, DWORD *pcbSize, DWORD *pcbMaxLookahead, DWORD *pcbAlignment) {
    if (idx != 0) return DMO_E_INVALIDSTREAMINDEX;
    if (!pcbSize || !pcbMaxLookahead || !pcbAlignment) return E_POINTER;
    ResamplerObj *obj = obj_from_media(This);
    EnterCriticalSection(&obj->cs);
    if (!obj->inType.valid) {
        LeaveCriticalSection(&obj->cs);
        return DMO_E_TYPE_NOT_SET;
    }
    *pcbSize = obj->inType.fmt.blockAlign;
    *pcbMaxLookahead = 0;
    *pcbAlignment = 1;
    LeaveCriticalSection(&obj->cs);
    return S_OK;
}

static HRESULT STDMETHODCALLTYPE resampler_GetOutputSizeInfo(ATHENA_IMediaObject *This, DWORD idx, DWORD *pcbSize, DWORD *pcbAlignment) {
    if (idx != 0) return DMO_E_INVALIDSTREAMINDEX;
    if (!pcbSize || !pcbAlignment) return E_POINTER;
    ResamplerObj *obj = obj_from_media(This);
    EnterCriticalSection(&obj->cs);
    if (!obj->outType.valid) {
        LeaveCriticalSection(&obj->cs);
        return DMO_E_TYPE_NOT_SET;
    }
    *pcbSize = obj->outType.fmt.blockAlign;
    *pcbAlignment = 1;
    LeaveCriticalSection(&obj->cs);
    return S_OK;
}

static HRESULT STDMETHODCALLTYPE resampler_GetInputMaxLatency(ATHENA_IMediaObject *This, DWORD idx, REFERENCE_TIME *prtMaxLatency) {
    (void)This;
    if (idx != 0) return DMO_E_INVALIDSTREAMINDEX;
    if (!prtMaxLatency) return E_POINTER;
    *prtMaxLatency = 0;
    return S_OK;
}

static HRESULT STDMETHODCALLTYPE resampler_SetInputMaxLatency(ATHENA_IMediaObject *This, DWORD idx, REFERENCE_TIME rtMaxLatency) {
    (void)This;
    (void)rtMaxLatency;
    if (idx != 0) return DMO_E_INVALIDSTREAMINDEX;
    return S_OK;
}

static HRESULT STDMETHODCALLTYPE resampler_Flush(ATHENA_IMediaObject *This) {
    ResamplerObj *obj = obj_from_media(This);
    EnterCriticalSection(&obj->cs);
    athena_resampler_reset(&obj->core);
    LeaveCriticalSection(&obj->cs);
    return S_OK;
}

static HRESULT STDMETHODCALLTYPE resampler_Discontinuity(ATHENA_IMediaObject *This, DWORD idx) {
    (void)This;
    if (idx != 0) return DMO_E_INVALIDSTREAMINDEX;
    return S_OK;
}

static HRESULT STDMETHODCALLTYPE resampler_AllocateStreamingResources(ATHENA_IMediaObject *This) {
    (void)This;
    return S_OK;
}

static HRESULT STDMETHODCALLTYPE resampler_FreeStreamingResources(ATHENA_IMediaObject *This) {
    (void)This;
    return S_OK;
}

static HRESULT STDMETHODCALLTYPE resampler_GetInputStatus(ATHENA_IMediaObject *This, DWORD idx, DWORD *dwFlags) {
    if (idx != 0) return DMO_E_INVALIDSTREAMINDEX;
    if (!dwFlags) return E_POINTER;
    ResamplerObj *obj = obj_from_media(This);
    EnterCriticalSection(&obj->cs);
    if (!obj->inType.valid || !obj->outType.valid) {
        LeaveCriticalSection(&obj->cs);
        return DMO_E_TYPE_NOT_SET;
    }
    *dwFlags = DMO_INPUT_STATUSF_ACCEPT_DATA;
    LeaveCriticalSection(&obj->cs);
    return S_OK;
}

static HRESULT STDMETHODCALLTYPE resampler_ProcessInput(
    ATHENA_IMediaObject *This,
    DWORD idx,
    ATHENA_IMediaBuffer *pBuffer,
    DWORD dwFlags,
    REFERENCE_TIME rtTimestamp,
    REFERENCE_TIME rtTimelength)
{
    (void)dwFlags;
    (void)rtTimestamp;
    (void)rtTimelength;
    if (idx != 0) return DMO_E_INVALIDSTREAMINDEX;
    if (!pBuffer) return E_POINTER;

    ResamplerObj *obj = obj_from_media(This);
    EnterCriticalSection(&obj->cs);
    if (!obj->inType.valid || !obj->outType.valid) {
        LeaveCriticalSection(&obj->cs);
        return DMO_E_TYPE_NOT_SET;
    }

    BYTE *srcData = NULL;
    DWORD srcLen = 0;
    HRESULT hr = pBuffer->lpVtbl->GetBufferAndLength(pBuffer, &srcData, &srcLen);
    if (FAILED(hr)) {
        LeaveCriticalSection(&obj->cs);
        return hr;
    }

    int ok = athena_resampler_push_input(&obj->core, srcData, srcLen);
    LeaveCriticalSection(&obj->cs);
    return ok ? S_OK : E_OUTOFMEMORY;
}

static HRESULT STDMETHODCALLTYPE resampler_ProcessOutput(
    ATHENA_IMediaObject *This,
    DWORD dwFlags,
    DWORD cOutputBufferCount,
    ATHENA_DMO_OUTPUT_DATA_BUFFER *pOutputBuffers,
    DWORD *pdwStatus)
{
    (void)dwFlags;
    if (pdwStatus) *pdwStatus = 0;
    if (cOutputBufferCount < 1 || !pOutputBuffers) return E_INVALIDARG;

    ResamplerObj *obj = obj_from_media(This);
    EnterCriticalSection(&obj->cs);
    if (!obj->inType.valid || !obj->outType.valid) {
        LeaveCriticalSection(&obj->cs);
        return DMO_E_TYPE_NOT_SET;
    }

    pOutputBuffers[0].dwStatus = 0;
    ATHENA_IMediaBuffer *outBuf = pOutputBuffers[0].pBuffer;
    if (!outBuf) {
        athena_resampler_reset(&obj->core);
        LeaveCriticalSection(&obj->cs);
        return S_OK;
    }

    DWORD maxLen = 0;
    BYTE *dstData = NULL;
    DWORD curLen = 0;
    HRESULT hr = outBuf->lpVtbl->GetMaxLength(outBuf, &maxLen);
    if (FAILED(hr)) {
        LeaveCriticalSection(&obj->cs);
        return hr;
    }
    hr = outBuf->lpVtbl->GetBufferAndLength(outBuf, &dstData, &curLen);
    if (FAILED(hr) || !dstData) {
        LeaveCriticalSection(&obj->cs);
        return FAILED(hr) ? hr : E_FAIL;
    }

    int incomplete = 0;
    size_t written = athena_resampler_pull_output(&obj->core, dstData, maxLen, &incomplete);
    if (incomplete) {
        pOutputBuffers[0].dwStatus |= DMO_OUTPUT_DATA_BUFFERF_INCOMPLETE;
    }
    hr = outBuf->lpVtbl->SetLength(outBuf, (DWORD)written);
    LeaveCriticalSection(&obj->cs);
    return hr;
}

static HRESULT STDMETHODCALLTYPE resampler_Lock(ATHENA_IMediaObject *This, LONG bLock) {
    ResamplerObj *obj = obj_from_media(This);
    if (bLock) EnterCriticalSection(&obj->cs);
    else LeaveCriticalSection(&obj->cs);
    return S_OK;
}

static const ATHENA_IMediaObjectVtbl g_mediaObjVtbl = {
    resampler_QueryInterface,
    resampler_AddRef,
    resampler_Release,
    resampler_GetStreamCount,
    resampler_GetInputStreamInfo,
    resampler_GetOutputStreamInfo,
    resampler_GetInputType,
    resampler_GetOutputType,
    resampler_SetInputType,
    resampler_SetOutputType,
    resampler_GetInputCurrentType,
    resampler_GetOutputCurrentType,
    resampler_GetInputSizeInfo,
    resampler_GetOutputSizeInfo,
    resampler_GetInputMaxLatency,
    resampler_SetInputMaxLatency,
    resampler_Flush,
    resampler_Discontinuity,
    resampler_AllocateStreamingResources,
    resampler_FreeStreamingResources,
    resampler_GetInputStatus,
    resampler_ProcessInput,
    resampler_ProcessOutput,
    resampler_Lock
};

/* ---- IWMResamplerProps ---- */

static HRESULT STDMETHODCALLTYPE props_QueryInterface(ATHENA_IWMResamplerProps *This, REFIID riid, void **ppv) {
    return resampler_QueryInterface(&obj_from_props(This)->mediaObj, riid, ppv);
}
static ULONG STDMETHODCALLTYPE props_AddRef(ATHENA_IWMResamplerProps *This) {
    return resampler_AddRef(&obj_from_props(This)->mediaObj);
}
static ULONG STDMETHODCALLTYPE props_Release(ATHENA_IWMResamplerProps *This) {
    return resampler_Release(&obj_from_props(This)->mediaObj);
}
static HRESULT STDMETHODCALLTYPE props_SetHalfFilterLength(ATHENA_IWMResamplerProps *This, LONG lhalfFilterLen) {
    if (lhalfFilterLen < 1 || lhalfFilterLen > 60) return E_INVALIDARG;
    obj_from_props(This)->halfFilterLength = lhalfFilterLen;
    return S_OK;
}
static HRESULT STDMETHODCALLTYPE props_SetUserChannelMtx(ATHENA_IWMResamplerProps *This, float *userChannelMtx) {
    (void)This;
    (void)userChannelMtx;
    return S_OK;
}

static const ATHENA_IWMResamplerPropsVtbl g_propsVtbl = {
    props_QueryInterface,
    props_AddRef,
    props_Release,
    props_SetHalfFilterLength,
    props_SetUserChannelMtx
};

/* ---- IPropertyStore ---- */

static HRESULT STDMETHODCALLTYPE propstore_QueryInterface(ATHENA_IPropertyStore *This, REFIID riid, void **ppv) {
    return resampler_QueryInterface(&obj_from_propstore(This)->mediaObj, riid, ppv);
}
static ULONG STDMETHODCALLTYPE propstore_AddRef(ATHENA_IPropertyStore *This) {
    return resampler_AddRef(&obj_from_propstore(This)->mediaObj);
}
static ULONG STDMETHODCALLTYPE propstore_Release(ATHENA_IPropertyStore *This) {
    return resampler_Release(&obj_from_propstore(This)->mediaObj);
}
static HRESULT STDMETHODCALLTYPE propstore_GetCount(ATHENA_IPropertyStore *This, DWORD *cProps) {
    (void)This;
    if (!cProps) return E_POINTER;
    *cProps = 0;
    return S_OK;
}
static HRESULT STDMETHODCALLTYPE propstore_GetAt(ATHENA_IPropertyStore *This, DWORD iProp, void *pkey) {
    (void)This; (void)iProp; (void)pkey;
    return E_INVALIDARG;
}
static HRESULT STDMETHODCALLTYPE propstore_GetValue(ATHENA_IPropertyStore *This, const void *key, void *pv) {
    (void)This; (void)key;
    if (!pv) return E_POINTER;
    memset(pv, 0, 16);
    return S_OK;
}
static HRESULT STDMETHODCALLTYPE propstore_SetValue(ATHENA_IPropertyStore *This, const void *key, const void *propvar) {
    (void)This; (void)key; (void)propvar;
    return S_OK;
}
static HRESULT STDMETHODCALLTYPE propstore_Commit(ATHENA_IPropertyStore *This) {
    (void)This;
    return S_OK;
}

static const ATHENA_IPropertyStoreVtbl g_propStoreVtbl = {
    propstore_QueryInterface,
    propstore_AddRef,
    propstore_Release,
    propstore_GetCount,
    propstore_GetAt,
    propstore_GetValue,
    propstore_SetValue,
    propstore_Commit
};

/* ---- IClassFactory ---- */

static HRESULT STDMETHODCALLTYPE cf_QueryInterface(IClassFactory *This, REFIID riid, void **ppv) {
    if (!ppv) return E_POINTER;
    *ppv = NULL;
    if (!riid) return E_INVALIDARG;
    if (IsEqualIID(riid, &IID_IUnknown) || IsEqualIID(riid, &IID_IClassFactory)) {
        *ppv = This;
        return S_OK;
    }
    return E_NOINTERFACE;
}
static ULONG STDMETHODCALLTYPE cf_AddRef(IClassFactory *This) { (void)This; return 2; }
static ULONG STDMETHODCALLTYPE cf_Release(IClassFactory *This) { (void)This; return 1; }

static HRESULT STDMETHODCALLTYPE cf_CreateInstance(IClassFactory *This, IUnknown *pUnkOuter, REFIID riid, void **ppv) {
    (void)This;
    if (!ppv) return E_POINTER;
    *ppv = NULL;
    if (pUnkOuter) return CLASS_E_NOAGGREGATION;

    ResamplerObj *obj = (ResamplerObj *)calloc(1, sizeof(ResamplerObj));
    if (!obj) return E_OUTOFMEMORY;

    obj->mediaObj.lpVtbl = &g_mediaObjVtbl;
    obj->props.lpVtbl = &g_propsVtbl;
    obj->propStore.lpVtbl = &g_propStoreVtbl;
    obj->refCount = 1;
    obj->halfFilterLength = 30;
    InitializeCriticalSection(&obj->cs);

    HRESULT hr = resampler_QueryInterface(&obj->mediaObj, riid, ppv);
    resampler_Release(&obj->mediaObj);
    return hr;
}

static HRESULT STDMETHODCALLTYPE cf_LockServer(IClassFactory *This, BOOL fLock) {
    (void)This; (void)fLock;
    return S_OK;
}

static IClassFactoryVtbl g_cfVtbl = {
    cf_QueryInterface,
    cf_AddRef,
    cf_Release,
    cf_CreateInstance,
    cf_LockServer
};

static IClassFactory g_classFactory = { &g_cfVtbl };

/* ---- DLL Exports ---- */

HRESULT WINAPI DllGetClassObject(REFCLSID rclsid, REFIID riid, LPVOID *ppv) {
    if (!ppv) return E_POINTER;
    *ppv = NULL;
    if (!rclsid || !riid) return E_INVALIDARG;
    if (IsEqualCLSID(rclsid, &ATHENA_CLSID_CResamplerMediaObject)) {
        return cf_QueryInterface(&g_classFactory, riid, ppv);
    }
    return CLASS_E_CLASSNOTAVAILABLE;
}

HRESULT WINAPI DllCanUnloadNow(void) {
    return S_FALSE;
}

BOOL WINAPI DllMain(HINSTANCE hinstDLL, DWORD fdwReason, LPVOID lpReserved) {
    (void)hinstDLL; (void)lpReserved;
    if (fdwReason == DLL_PROCESS_ATTACH) {
        DisableThreadLibraryCalls(hinstDLL);
    }
    return TRUE;
}
