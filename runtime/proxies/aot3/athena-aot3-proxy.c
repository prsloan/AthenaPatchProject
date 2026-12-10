/*
 * athena-aot3-proxy.c — Steamworks export-forwarding compatibility proxy for
 * Attack on Titan 3 / A.O.T. 3 (Steam AppID 2916700) and A.O.T. 3 DEMO
 * (Steam AppID 4517540) on Apple Silicon macOS under NotProton / CrossOver +
 * D3DMetal 4.
 *
 * Addresses four independent compatibility faults without modifying any game
 * asset files on disk:
 *
 * 1. WASAPI / Spatial Audio crackle & IOProc teardown loop
 *    (ATHENA_AOT3_AUDIO_FIX=1, default ON):
 *    Hooks ole32.dll!CoCreateInstance in the game EXE (and XAudio2_9.dll if
 *    loaded) to intercept IMMDeviceEnumerator -> IMMDevice::Activate and refuse
 *    IID_ISpatialAudioClient, IID_ISpatialAudioClient2, and IID_IAudioClient3
 *    with E_NOINTERFACE. Katana Engine falls back cleanly to standard stereo
 *    IAudioClient, eliminating Wine SAO_* stub spam and CoreAudio IOProc churn.
 *
 * 2. Battle black screen & main-thread cursor-message storm deadlock
 *    (ATHENA_AOT3_CURSOR_FIX=1, default ON):
 *    When battle begins, Katana Engine captures and centers the cursor via
 *    ClipCursor / SetCursorPos / ShowCursor. Under CrossOver's winemac.so,
 *    those calls synthesize WM_MOUSEMOVE / WM_SETCURSOR messages back into the
 *    main thread's queue faster than while (PeekMessageA(...)) can drain,
 *    pegging the main thread at 100% CPU mid-fade-to-black until Alt-Tab drops
 *    focus. Deduplicating identical ClipCursor calls (within 250 ms),
 *    throttling re-entrant identical SetCursorPos calls (> 2 per 16 ms frame),
 *    and breaking runaway cursor-message streaks in PeekMessageA eliminates the
 *    hang completely with zero rendering hacks.
 *
 * 3. Graphics settings locked to Low / "exceeds recommended settings" revert
 *    (ATHENA_AOT3_GPU_TIER_FIX=1, default ON):
 *    D3DMetal reports VendorId=0x1002 ("AMD Compatibility Mode") with real
 *    unified VRAM, but macOS has no amdadlx64.dll. Katana's GPU tier check
 *    (get_gpu_tier) sees VendorId=0x1002, reads 0.0 TFLOPS from ADLX, fails
 *    every tier threshold, and falls back to Tier 0 (clamping all 19 settings
 *    to Low / FSR Performance). Mapping D3DMetal's generic compatibility string
 *    into the engine's own AMD tier table based on real DedicatedVideoMemory
 *    (>= 12 GB -> "AMD Radeon RX 6900 XT" High/unlocked; 8-12 GB -> "AMD Radeon
 *    RX 6700 XT" Medium) keeps VendorId=0x1002 intact while unlocking High,
 *    Custom, and Native AA settings. Also guards CreateDXGIFactory(IDXGIFactory6)
 *    and IDXGIAdapter3::QueryVideoMemoryInfo against driver fallback failures.
 *
 * 4. 192k-PSO pre-warm memory bloat (asset/shader/pso.bin)
 *    (ATHENA_AOT3_SKIP_PSO_BIN=1, default ON):
 *    Katana pre-compiles ~192,793 PSOs from asset/shader/pso.bin at startup,
 *    inflating unified memory by ~4.5-5.3 GB and triggering Metal's
 *    "AGX: exceeded compiled variants footprint limit" warning. Virtually hiding
 *    pso.bin via CreateFileW/CreateFileA/GetFileAttributesW returns
 *    ERROR_FILE_NOT_FOUND so the engine cleanly skips pre-warm and compiles only
 *    used PSOs on demand — without mutating or renaming any game files on disk.
 *
 * Carrier: original steam_api64.dll is preserved at steam_api64_real.dll and
 * all 1,046 Steamworks exports are forwarded via steam_api64.def.
 *
 * Optional opt-in diagnostics: set ATHENA_AOT3_LOG=1 to write C:\athena-aot3.log.
 *
 * Part of Athena Patch -- https://github.com/prsloan/AthenaPatchProject
 * SPDX-License-Identifier: GPL-3.0-or-later
 */

#define WIN32_LEAN_AND_MEAN
#define COBJMACROS
#define WIDL_C_INLINE_WRAPPERS
#include <windows.h>
#include <dxgi1_4.h>
#include <dxgi1_6.h>
#include <d3d12.h>
#include <stdarg.h>
#include <stdio.h>
#include <stdint.h>
#include <string.h>
#include <wchar.h>
#include <ctype.h>
#include <wctype.h>

#define ATHENA_AOT3_LOGFILE "C:\\athena-aot3.log"

/* ---- Configuration & Optional Diagnostics -------------------------------- */

static CRITICAL_SECTION g_log_cs;
static DWORD g_start_tick;
static int g_log_enabled = 0;
static int g_audio_fix = 1;
static int g_cursor_fix = 1;
static int g_gpu_tier_fix = 1;
static int g_skip_pso_bin = 1;

static int env_flag(const char *name, int def_val)
{
    char v[32];
    DWORD n = GetEnvironmentVariableA(name, v, sizeof(v));
    if (n == 0 || n >= sizeof(v)) return def_val;
    if (v[0] == '0' || v[0] == 'n' || v[0] == 'N' || v[0] == 'f' || v[0] == 'F') return 0;
    return 1;
}

static void logf_(const char *fmt, ...)
{
    if (!g_log_enabled) return;

    char buf[512], line[640];
    va_list ap;
    HANDLE h;
    DWORD wrote;
    int n;
    DWORD ms = GetTickCount() - g_start_tick;

    va_start(ap, fmt);
    n = vsnprintf(buf, sizeof(buf) - 2, fmt, ap);
    va_end(ap);
    if (n < 0) return;

    n = _snprintf(line, sizeof(line) - 2, "[%6lu.%03lu][t=%04lx] %s\r\n",
                  (unsigned long)(ms / 1000), (unsigned long)(ms % 1000),
                  (unsigned long)GetCurrentThreadId(), buf);
    if (n < 0) return;

    EnterCriticalSection(&g_log_cs);
    h = CreateFileA(ATHENA_AOT3_LOGFILE, FILE_APPEND_DATA, FILE_SHARE_READ | FILE_SHARE_WRITE,
                    NULL, OPEN_ALWAYS, FILE_ATTRIBUTE_NORMAL, NULL);
    if (h != INVALID_HANDLE_VALUE) {
        SetFilePointer(h, 0, NULL, FILE_END);
        WriteFile(h, line, (DWORD)n, &wrote, NULL);
        CloseHandle(h);
    }
    LeaveCriticalSection(&g_log_cs);
}

/* ---- Safe Vtable & IAT Patching Helpers ---------------------------------- */

static int patch_slot(void *obj, int slot, void *repl, void **orig)
{
    if (!obj) return 0;
    void **vtbl = *(void ***)obj;
    if (!vtbl) return 0;
    if (vtbl[slot] == repl) return 1;
    if (*orig && *orig != vtbl[slot]) return 0;
    DWORD old = 0;
    if (!VirtualProtect(&vtbl[slot], sizeof(void *), PAGE_READWRITE, &old)) return 0;
    if (!*orig) *orig = vtbl[slot];
    vtbl[slot] = repl;
    VirtualProtect(&vtbl[slot], sizeof(void *), old, &old);
    return 1;
}

static void *hook_iat_in_module(HMODULE base, const char *dll, const char *func, void *repl)
{
    if (!base) return NULL;
    IMAGE_DOS_HEADER *dos = (IMAGE_DOS_HEADER *)base;
    if (dos->e_magic != IMAGE_DOS_SIGNATURE) return NULL;
    IMAGE_NT_HEADERS *nt = (IMAGE_NT_HEADERS *)((char *)base + dos->e_lfanew);
    if (nt->Signature != IMAGE_NT_SIGNATURE) return NULL;
    DWORD rva = nt->OptionalHeader.DataDirectory[IMAGE_DIRECTORY_ENTRY_IMPORT].VirtualAddress;
    if (!rva) return NULL;

    for (IMAGE_IMPORT_DESCRIPTOR *imp = (IMAGE_IMPORT_DESCRIPTOR *)((char *)base + rva);
         imp->Name; ++imp)
    {
        if (lstrcmpiA((const char *)base + imp->Name, dll) != 0) continue;
        IMAGE_THUNK_DATA *orig = (IMAGE_THUNK_DATA *)((char *)base +
            (imp->OriginalFirstThunk ? imp->OriginalFirstThunk : imp->FirstThunk));
        IMAGE_THUNK_DATA *iat = (IMAGE_THUNK_DATA *)((char *)base + imp->FirstThunk);
        for (; orig->u1.AddressOfData; ++orig, ++iat) {
            if (IMAGE_SNAP_BY_ORDINAL(orig->u1.Ordinal)) continue;
            IMAGE_IMPORT_BY_NAME *n = (IMAGE_IMPORT_BY_NAME *)((char *)base + orig->u1.AddressOfData);
            if (lstrcmpiA((const char *)n->Name, func) != 0) continue;
            DWORD old = 0;
            if (!VirtualProtect(&iat->u1.Function, sizeof(void *), PAGE_READWRITE, &old))
                continue;
            void *was = (void *)(ULONG_PTR)iat->u1.Function;
            iat->u1.Function = (ULONG_PTR)repl;
            VirtualProtect(&iat->u1.Function, sizeof(void *), old, &old);
            return was;
        }
    }
    return NULL;
}

/* ---- 1. WASAPI / Spatial Audio Fix --------------------------------------- */

static const GUID CLSID_MMDeviceEnumerator_ =
    {0xBCDE0395, 0xE52F, 0x467C, {0x8E, 0x3D, 0xC4, 0x57, 0x92, 0x91, 0x69, 0x2E}};
static const GUID IID_IAudioClient3_ =
    {0x7ED4EE07, 0x8E67, 0x4CD4, {0x8C, 0x1A, 0x2B, 0x7A, 0x59, 0x87, 0xAD, 0x42}};
static const GUID IID_ISpatialAudioClient_ =
    {0xBBF8E066, 0xAAAA, 0x49BE, {0x9A, 0x4D, 0xFD, 0x2A, 0x85, 0x8E, 0xA2, 0x7F}};
static const GUID IID_ISpatialAudioClient2_ =
    {0xCAABE452, 0xA66A, 0x4BEE, {0xA9, 0x3E, 0xE3, 0x20, 0x46, 0x3F, 0x6A, 0x53}};

#define ENUM_GET_DEFAULT_AUDIO_ENDPOINT 4
#define ENUM_GET_DEVICE                 5
#define DEVICE_ACTIVATE                 3

typedef HRESULT (WINAPI *PFN_CoCreateInstance)(const GUID *, void *, DWORD, const GUID *, void **);
typedef HRESULT (STDMETHODCALLTYPE *PFN_GetDefaultAudioEndpoint)(void *, int, int, void **);
typedef HRESULT (STDMETHODCALLTYPE *PFN_GetDevice)(void *, const WCHAR *, void **);
typedef HRESULT (STDMETHODCALLTYPE *PFN_Activate)(void *, const GUID *, DWORD, void *, void **);

static PFN_CoCreateInstance real_CoCreateInstance;
static PFN_GetDefaultAudioEndpoint real_GetDefaultAudioEndpoint;
static PFN_GetDevice real_GetDevice;
static PFN_Activate real_Activate;
static volatile LONG g_audio_refusals = 0;

static HRESULT STDMETHODCALLTYPE hook_Activate(void *self, const GUID *iid, DWORD ctx,
                                               void *params, void **out)
{
    if (g_audio_fix && iid &&
        (memcmp(iid, &IID_ISpatialAudioClient_, sizeof(GUID)) == 0 ||
         memcmp(iid, &IID_ISpatialAudioClient2_, sizeof(GUID)) == 0 ||
         memcmp(iid, &IID_IAudioClient3_, sizeof(GUID)) == 0))
    {
        if (out) *out = NULL;
        if (InterlockedIncrement(&g_audio_refusals) <= 16) {
            logf_("AUDIO refused Spatial/IAudioClient3 -> E_NOINTERFACE");
        }
        return E_NOINTERFACE;
    }
    return real_Activate(self, iid, ctx, params, out);
}

static void wrap_audio_device(void *dev)
{
    if (dev) patch_slot(dev, DEVICE_ACTIVATE, (void *)hook_Activate, (void **)&real_Activate);
}

static HRESULT STDMETHODCALLTYPE hook_GetDefaultAudioEndpoint(void *self, int flow, int role, void **dev)
{
    HRESULT hr = real_GetDefaultAudioEndpoint(self, flow, role, dev);
    if (SUCCEEDED(hr) && dev && *dev) wrap_audio_device(*dev);
    return hr;
}

static HRESULT STDMETHODCALLTYPE hook_GetDevice(void *self, const WCHAR *id, void **dev)
{
    HRESULT hr = real_GetDevice(self, id, dev);
    if (SUCCEEDED(hr) && dev && *dev) wrap_audio_device(*dev);
    return hr;
}

static HRESULT WINAPI hook_CoCreateInstance(const GUID *clsid, void *outer, DWORD ctx,
                                            const GUID *iid, void **out)
{
    HRESULT hr = real_CoCreateInstance(clsid, outer, ctx, iid, out);
    if (SUCCEEDED(hr) && out && *out && clsid &&
        memcmp(clsid, &CLSID_MMDeviceEnumerator_, sizeof(GUID)) == 0)
    {
        int p1 = patch_slot(*out, ENUM_GET_DEFAULT_AUDIO_ENDPOINT,
                            (void *)hook_GetDefaultAudioEndpoint,
                            (void **)&real_GetDefaultAudioEndpoint);
        int p2 = patch_slot(*out, ENUM_GET_DEVICE,
                            (void *)hook_GetDevice, (void **)&real_GetDevice);
        logf_("AUDIO wrapped MMDeviceEnumerator (default=%d getdev=%d)", p1, p2);
    }
    return hr;
}

/* ---- 2. USER32 Cursor-Message Storm Deadlock Fix ------------------------- */

typedef BOOL (WINAPI *PFN_PeekMessageA)(LPMSG, HWND, UINT, UINT, UINT);
typedef BOOL (WINAPI *PFN_ClipCursor)(const RECT *);
typedef BOOL (WINAPI *PFN_SetCursorPos)(int, int);

static PFN_PeekMessageA real_PeekMessageA;
static PFN_ClipCursor   real_ClipCursor;
static PFN_SetCursorPos real_SetCursorPos;

static volatile LONG g_peek_streak = 0;
static volatile LONG g_storm_breaks = 0;
static volatile LONG g_clip_suppressed = 0;
static volatile LONG g_setpos_suppressed = 0;
static volatile LONG g_setpos_this_frame = 0;
static int   g_last_clip_valid = -1; /* -1=unknown, 0=NULL, 1=rect */
static RECT  g_last_clip_rect;
static DWORD g_last_clip_tick = 0;
static int   g_last_setpos_x = -99999;
static int   g_last_setpos_y = -99999;
static DWORD g_last_setpos_tick = 0;

static BOOL WINAPI hook_ClipCursor(const RECT *rc)
{
    if (g_cursor_fix) {
        DWORD now = GetTickCount();
        int same = 0;
        if (rc == NULL && g_last_clip_valid == 0) same = 1;
        else if (rc != NULL && g_last_clip_valid == 1 &&
                 memcmp(rc, &g_last_clip_rect, sizeof(RECT)) == 0) same = 1;
        if (same && (now - g_last_clip_tick) < 250) {
            LONG n = InterlockedIncrement(&g_clip_suppressed);
            if (n <= 3 || (n % 10000) == 0) {
                logf_("CURSOR suppressed duplicate ClipCursor #%ld (rc=%s)",
                      (long)n, rc ? "RECT" : "NULL");
            }
            return TRUE;
        }
        g_last_clip_tick = now;
        if (rc) { g_last_clip_valid = 1; g_last_clip_rect = *rc; }
        else    { g_last_clip_valid = 0; }
    }
    return real_ClipCursor(rc);
}

static BOOL WINAPI hook_SetCursorPos(int x, int y)
{
    if (g_cursor_fix) {
        DWORD now = GetTickCount();
        if ((now - g_last_setpos_tick) >= 16) {
            InterlockedExchange(&g_setpos_this_frame, 0);
        }
        LONG cnt = InterlockedIncrement(&g_setpos_this_frame);
        if (cnt > 2 && x == g_last_setpos_x && y == g_last_setpos_y &&
            (now - g_last_setpos_tick) < 100)
        {
            LONG n = InterlockedIncrement(&g_setpos_suppressed);
            if (n <= 3 || (n % 10000) == 0) {
                logf_("CURSOR suppressed re-entrant SetCursorPos(%d,%d) #%ld", x, y, (long)n);
            }
            return TRUE;
        }
        g_last_setpos_x = x;
        g_last_setpos_y = y;
        g_last_setpos_tick = now;
    }
    return real_SetCursorPos(x, y);
}

static BOOL WINAPI hook_PeekMessageA(LPMSG msg, HWND hwnd, UINT wMin, UINT wMax, UINT wRemove)
{
    BOOL ok = real_PeekMessageA(msg, hwnd, wMin, wMax, wRemove);
    if (!g_cursor_fix) return ok;

    if (!ok) {
        InterlockedExchange(&g_peek_streak, 0);
        return FALSE;
    }

    UINT m = msg ? msg->message : 0;
    int is_cursor_msg = (m == WM_MOUSEMOVE || m == WM_SETCURSOR || m == WM_NCMOUSEMOVE);
    if (!is_cursor_msg) {
        /* Never drop non-cursor messages (WM_SIZE, WM_WINDOWPOSCHANGED, input, etc.). */
        InterlockedExchange(&g_peek_streak, 0);
        return TRUE;
    }

    if (!(wRemove & PM_REMOVE)) {
        return TRUE;
    }

    LONG streak = InterlockedIncrement(&g_peek_streak);
    if (streak > 16) {
        LONG b = InterlockedIncrement(&g_storm_breaks);
        if (b <= 5 || (b % 500) == 0) {
            logf_("CURSOR broke PeekMessageA storm #%ld (streak=%ld msg=0x%04x)",
                  (long)b, (long)streak, m);
        }
        InterlockedExchange(&g_peek_streak, 0);
        return FALSE;
    }
    return TRUE;
}

/* ---- 3. GPU Tier & VRAM Budget Fix --------------------------------------- */

static const GUID IID_IDXGIAdapter1_ =
    {0x29038F61, 0x3839, 0x4626, {0x91, 0xFD, 0x08, 0x68, 0x79, 0x01, 0x1A, 0x05}};
static const GUID IID_IDXGIAdapter3_ =
    {0x645967A4, 0x1392, 0x4310, {0xA7, 0x98, 0x80, 0x53, 0xCE, 0x3E, 0x93, 0xFD}};
static const GUID IID_IDXGIFactory6_ =
    {0xC1B6694F, 0xFF09, 0x44A9, {0xB0, 0x3C, 0x77, 0x90, 0x0A, 0x0A, 0x1D, 0x17}};

typedef HRESULT (WINAPI *PFN_CreateDXGIFactory)(REFIID, void **);
typedef HRESULT (WINAPI *PFN_CreateDXGIFactory1)(REFIID, void **);
typedef HRESULT (WINAPI *PFN_CreateDXGIFactory2)(UINT, REFIID, void **);
typedef HRESULT (WINAPI *PFN_D3D12CreateDevice)(IUnknown *, D3D_FEATURE_LEVEL, REFIID, void **);
typedef HRESULT (STDMETHODCALLTYPE *PFN_FactoryQI)(IUnknown *, REFIID, void **);
typedef HRESULT (STDMETHODCALLTYPE *PFN_EnumAdapters)(IDXGIFactory *, UINT, IDXGIAdapter **);
typedef HRESULT (STDMETHODCALLTYPE *PFN_EnumAdapters1)(IDXGIFactory1 *, UINT, IDXGIAdapter1 **);
typedef HRESULT (STDMETHODCALLTYPE *PFN_EnumAdapterByGpuPreference)(
    IDXGIFactory6 *, UINT, DXGI_GPU_PREFERENCE, REFIID, void **);
typedef HRESULT (STDMETHODCALLTYPE *PFN_AdapterQI)(IUnknown *, REFIID, void **);
typedef HRESULT (STDMETHODCALLTYPE *PFN_AdapterGetDesc)(IDXGIAdapter *, DXGI_ADAPTER_DESC *);
typedef HRESULT (STDMETHODCALLTYPE *PFN_AdapterGetDesc1)(IDXGIAdapter1 *, DXGI_ADAPTER_DESC1 *);
typedef HRESULT (STDMETHODCALLTYPE *PFN_QueryVideoMemoryInfo)(
    IDXGIAdapter3 *, UINT, DXGI_MEMORY_SEGMENT_GROUP, DXGI_QUERY_VIDEO_MEMORY_INFO *);

static PFN_CreateDXGIFactory  real_CreateDXGIFactory;
static PFN_CreateDXGIFactory1 real_CreateDXGIFactory1;
static PFN_CreateDXGIFactory2 real_CreateDXGIFactory2;
static PFN_D3D12CreateDevice  real_D3D12CreateDevice;
static PFN_FactoryQI          real_FactoryQI;
static PFN_EnumAdapters       real_EnumAdapters;
static PFN_EnumAdapters1      real_EnumAdapters1;
static PFN_EnumAdapterByGpuPreference real_EnumAdapterByGpuPreference;
static PFN_AdapterQI          real_AdapterQI;
static PFN_AdapterGetDesc     real_AdapterGetDesc;
static PFN_AdapterGetDesc1    real_AdapterGetDesc1;
static PFN_QueryVideoMemoryInfo real_QueryVideoMemoryInfo;
static volatile LONG g_gpu_tier_logs = 0;

static UINT64 get_unified_gpu_budget_bytes(void)
{
    MEMORYSTATUSEX ms;
    memset(&ms, 0, sizeof(ms));
    ms.dwLength = sizeof(ms);
    if (GlobalMemoryStatusEx(&ms) && ms.ullTotalPhys >= (8ULL << 30)) {
        return (ms.ullTotalPhys * 3ULL) / 4ULL;
    }
    return 16ULL << 30;
}

static void rewrite_d3dmetal_desc(WCHAR *desc_buf, UINT vid, SIZE_T vram_bytes)
{
    if (!g_gpu_tier_fix || !desc_buf) return;
    if (vid == 0x1002 && wcsstr(desc_buf, L"Compatibility Mode") != NULL) {
        const WCHAR *mapped = NULL;
        if (vram_bytes >= (12ULL << 30)) {
            mapped = L"AMD Radeon RX 6900 XT";
        } else if (vram_bytes >= (8ULL << 30)) {
            mapped = L"AMD Radeon RX 6700 XT";
        }
        if (mapped) {
            wcsncpy(desc_buf, mapped, 127);
            desc_buf[127] = 0;
            if (InterlockedIncrement(&g_gpu_tier_logs) <= 4) {
                char out[128];
                WideCharToMultiByte(CP_UTF8, 0, desc_buf, -1, out, sizeof(out), NULL, NULL);
                logf_("GPU_TIER mapped 'AMD Compatibility Mode' (%llu MB) -> '%s'",
                      (unsigned long long)(vram_bytes / (1024 * 1024)), out);
            }
        }
    }
}

static HRESULT STDMETHODCALLTYPE hook_AdapterGetDesc(IDXGIAdapter *self, DXGI_ADAPTER_DESC *desc)
{
    HRESULT hr = real_AdapterGetDesc(self, desc);
    if (SUCCEEDED(hr) && desc) {
        rewrite_d3dmetal_desc(desc->Description, desc->VendorId, desc->DedicatedVideoMemory);
    }
    return hr;
}

static HRESULT STDMETHODCALLTYPE hook_AdapterGetDesc1(IDXGIAdapter1 *self, DXGI_ADAPTER_DESC1 *desc)
{
    HRESULT hr = real_AdapterGetDesc1(self, desc);
    if (SUCCEEDED(hr) && desc) {
        rewrite_d3dmetal_desc(desc->Description, desc->VendorId, desc->DedicatedVideoMemory);
    }
    return hr;
}

static HRESULT STDMETHODCALLTYPE hook_QueryVideoMemoryInfo(
    IDXGIAdapter3 *self, UINT node, DXGI_MEMORY_SEGMENT_GROUP group,
    DXGI_QUERY_VIDEO_MEMORY_INFO *info)
{
    HRESULT hr = real_QueryVideoMemoryInfo(self, node, group, info);
    if (g_gpu_tier_fix && group == DXGI_MEMORY_SEGMENT_GROUP_LOCAL && info) {
        UINT64 target = get_unified_gpu_budget_bytes();
        if (FAILED(hr) || info->Budget == 0) {
            if (FAILED(hr)) memset(info, 0, sizeof(*info));
            info->Budget = target;
            if (info->AvailableForReservation < target / 2) {
                info->AvailableForReservation = target / 2;
            }
            hr = S_OK;
        }
    }
    return hr;
}

static HRESULT STDMETHODCALLTYPE hook_AdapterQI(IUnknown *self, REFIID riid, void **out)
{
    HRESULT hr = real_AdapterQI(self, riid, out);
    if (SUCCEEDED(hr) && out && *out && riid) {
        if (memcmp(riid, &IID_IDXGIAdapter3_, sizeof(GUID)) == 0) {
            patch_slot(*out, 14, (void *)hook_QueryVideoMemoryInfo,
                       (void **)&real_QueryVideoMemoryInfo);
        } else if (memcmp(riid, &IID_IDXGIAdapter1_, sizeof(GUID)) == 0) {
            patch_slot(*out, 10, (void *)hook_AdapterGetDesc1,
                       (void **)&real_AdapterGetDesc1);
        }
    }
    return hr;
}

static void wrap_adapter(void *adapter)
{
    if (!adapter) return;
    patch_slot(adapter, 0, (void *)hook_AdapterQI, (void **)&real_AdapterQI);
    patch_slot(adapter, 8, (void *)hook_AdapterGetDesc, (void **)&real_AdapterGetDesc);

    void *a1 = NULL;
    HRESULT q1 = real_AdapterQI
        ? real_AdapterQI((IUnknown *)adapter, &IID_IDXGIAdapter1_, &a1)
        : IUnknown_QueryInterface((IUnknown *)adapter, &IID_IDXGIAdapter1_, &a1);
    if (SUCCEEDED(q1) && a1) {
        patch_slot(a1, 10, (void *)hook_AdapterGetDesc1, (void **)&real_AdapterGetDesc1);
        IUnknown_Release((IUnknown *)a1);
    }

    void *a3 = NULL;
    HRESULT q3 = real_AdapterQI
        ? real_AdapterQI((IUnknown *)adapter, &IID_IDXGIAdapter3_, &a3)
        : IUnknown_QueryInterface((IUnknown *)adapter, &IID_IDXGIAdapter3_, &a3);
    if (SUCCEEDED(q3) && a3) {
        patch_slot(a3, 14, (void *)hook_QueryVideoMemoryInfo,
                   (void **)&real_QueryVideoMemoryInfo);
        IUnknown_Release((IUnknown *)a3);
    }
}

static void wrap_factory(void *factory);

static HRESULT STDMETHODCALLTYPE hook_EnumAdapters(IDXGIFactory *self, UINT idx, IDXGIAdapter **out)
{
    HRESULT hr = real_EnumAdapters(self, idx, out);
    if (SUCCEEDED(hr) && out && *out) wrap_adapter(*out);
    return hr;
}

static HRESULT STDMETHODCALLTYPE hook_EnumAdapters1(IDXGIFactory1 *self, UINT idx, IDXGIAdapter1 **out)
{
    HRESULT hr = real_EnumAdapters1(self, idx, out);
    if (SUCCEEDED(hr) && out && *out) wrap_adapter(*out);
    return hr;
}

static HRESULT STDMETHODCALLTYPE hook_EnumAdapterByGpuPreference(
    IDXGIFactory6 *self, UINT idx, DXGI_GPU_PREFERENCE pref, REFIID riid, void **out)
{
    HRESULT hr = real_EnumAdapterByGpuPreference(self, idx, pref, riid, out);
    if (SUCCEEDED(hr) && out && *out) wrap_adapter(*out);
    return hr;
}

static HRESULT STDMETHODCALLTYPE hook_FactoryQI(IUnknown *self, REFIID riid, void **out)
{
    HRESULT hr = real_FactoryQI(self, riid, out);
    if (SUCCEEDED(hr) && out && *out && *out != (void *)self) {
        wrap_factory(*out);
    }
    return hr;
}

static void wrap_factory(void *factory)
{
    if (!factory) return;
    patch_slot(factory, 0,  (void *)hook_FactoryQI, (void **)&real_FactoryQI);
    patch_slot(factory, 7,  (void *)hook_EnumAdapters, (void **)&real_EnumAdapters);
    patch_slot(factory, 12, (void *)hook_EnumAdapters1, (void **)&real_EnumAdapters1);

    void *f6 = NULL;
    HRESULT qhr = real_FactoryQI
        ? real_FactoryQI((IUnknown *)factory, &IID_IDXGIFactory6_, &f6)
        : IUnknown_QueryInterface((IUnknown *)factory, &IID_IDXGIFactory6_, &f6);
    if (SUCCEEDED(qhr) && f6) {
        patch_slot(f6, 29, (void *)hook_EnumAdapterByGpuPreference,
                   (void **)&real_EnumAdapterByGpuPreference);
        IUnknown_Release((IUnknown *)f6);
    }
}

static HRESULT WINAPI hook_CreateDXGIFactory(REFIID riid, void **out)
{
    HRESULT hr = real_CreateDXGIFactory(riid, out);
    if (FAILED(hr) && g_gpu_tier_fix) {
        if (real_CreateDXGIFactory1) hr = real_CreateDXGIFactory1(riid, out);
        if (FAILED(hr) && real_CreateDXGIFactory2) hr = real_CreateDXGIFactory2(0, riid, out);
    }
    if (SUCCEEDED(hr) && out && *out) wrap_factory(*out);
    return hr;
}

static HRESULT WINAPI hook_CreateDXGIFactory1(REFIID riid, void **out)
{
    HRESULT hr = real_CreateDXGIFactory1(riid, out);
    if (SUCCEEDED(hr) && out && *out) wrap_factory(*out);
    return hr;
}

static HRESULT WINAPI hook_CreateDXGIFactory2(UINT flags, REFIID riid, void **out)
{
    HRESULT hr = real_CreateDXGIFactory2(flags, riid, out);
    if (SUCCEEDED(hr) && out && *out) wrap_factory(*out);
    return hr;
}

static HRESULT WINAPI hook_D3D12CreateDevice(IUnknown *adapter, D3D_FEATURE_LEVEL fl,
                                             REFIID riid, void **out)
{
    if (adapter && g_gpu_tier_fix) wrap_adapter(adapter);
    return real_D3D12CreateDevice(adapter, fl, riid, out);
}

/* ---- 4. Virtual asset/shader/pso.bin Pre-Warm Bypass --------------------- */

typedef HANDLE (WINAPI *PFN_CreateFileW)(
    LPCWSTR, DWORD, DWORD, LPSECURITY_ATTRIBUTES, DWORD, DWORD, HANDLE);
typedef HANDLE (WINAPI *PFN_CreateFileA)(
    LPCSTR, DWORD, DWORD, LPSECURITY_ATTRIBUTES, DWORD, DWORD, HANDLE);
typedef DWORD  (WINAPI *PFN_GetFileAttributesW)(LPCWSTR);
typedef HANDLE (WINAPI *PFN_FindFirstFileW)(LPCWSTR, LPWIN32_FIND_DATAW);
typedef HANDLE (WINAPI *PFN_FindFirstFileExW)(
    LPCWSTR, FINDEX_INFO_LEVELS, LPVOID, FINDEX_SEARCH_OPS, LPVOID, DWORD);
typedef BOOL   (WINAPI *PFN_FindNextFileW)(HANDLE, LPWIN32_FIND_DATAW);

static PFN_CreateFileW        real_CreateFileW;
static PFN_CreateFileA        real_CreateFileA;
static PFN_GetFileAttributesW real_GetFileAttributesW;
static PFN_FindFirstFileW     real_FindFirstFileW;
static PFN_FindFirstFileExW   real_FindFirstFileExW;
static PFN_FindNextFileW      real_FindNextFileW;
static volatile LONG g_pso_bin_blocked = 0;

static int is_pso_bin_path_w(LPCWSTR path)
{
    if (!path) return 0;
    size_t len = wcslen(path);
    /* Match "...\pso.bin", ".../pso.bin", or bare "pso.bin" (case-insensitive) */
    if (len < 7) return 0;
    const WCHAR *tail = path + (len - 7);
    if (len > 7 && tail[-1] != L'\\' && tail[-1] != L'/') return 0;
    static const WCHAR suffix[7] = { L'p', L's', L'o', L'.', L'b', L'i', L'n' };
    for (int i = 0; i < 7; i++) {
        if (towlower(tail[i]) != suffix[i]) return 0;
    }
    return 1;
}

static int is_pso_bin_path_a(LPCSTR path)
{
    if (!path) return 0;
    size_t len = strlen(path);
    if (len < 7) return 0;
    const char *tail = path + (len - 7);
    if (len > 7 && tail[-1] != '\\' && tail[-1] != '/') return 0;
    static const char suffix[7] = { 'p', 's', 'o', '.', 'b', 'i', 'n' };
    for (int i = 0; i < 7; i++) {
        if (tolower((unsigned char)tail[i]) != suffix[i]) return 0;
    }
    return 1;
}

static HANDLE WINAPI hook_CreateFileW(
    LPCWSTR name, DWORD access, DWORD share, LPSECURITY_ATTRIBUTES sa,
    DWORD disp, DWORD flags, HANDLE tmpl)
{
    if (g_skip_pso_bin && is_pso_bin_path_w(name)) {
        if (InterlockedIncrement(&g_pso_bin_blocked) <= 4) {
            logf_("PSO_BYPASS blocked CreateFileW(pso.bin) -> ERROR_FILE_NOT_FOUND");
        }
        SetLastError(ERROR_FILE_NOT_FOUND);
        return INVALID_HANDLE_VALUE;
    }
    return real_CreateFileW(name, access, share, sa, disp, flags, tmpl);
}

static HANDLE WINAPI hook_CreateFileA(
    LPCSTR name, DWORD access, DWORD share, LPSECURITY_ATTRIBUTES sa,
    DWORD disp, DWORD flags, HANDLE tmpl)
{
    if (g_skip_pso_bin && is_pso_bin_path_a(name)) {
        if (InterlockedIncrement(&g_pso_bin_blocked) <= 4) {
            logf_("PSO_BYPASS blocked CreateFileA(pso.bin) -> ERROR_FILE_NOT_FOUND");
        }
        SetLastError(ERROR_FILE_NOT_FOUND);
        return INVALID_HANDLE_VALUE;
    }
    return real_CreateFileA(name, access, share, sa, disp, flags, tmpl);
}

static DWORD WINAPI hook_GetFileAttributesW(LPCWSTR name)
{
    if (g_skip_pso_bin && is_pso_bin_path_w(name)) {
        if (InterlockedIncrement(&g_pso_bin_blocked) <= 8) {
            logf_("PSO_BYPASS blocked GetFileAttributesW(pso.bin) -> ERROR_FILE_NOT_FOUND");
        }
        SetLastError(ERROR_FILE_NOT_FOUND);
        return INVALID_FILE_ATTRIBUTES;
    }
    return real_GetFileAttributesW(name);
}

static HANDLE WINAPI hook_FindFirstFileW(LPCWSTR name, LPWIN32_FIND_DATAW data)
{
    if (g_skip_pso_bin && is_pso_bin_path_w(name)) {
        if (InterlockedIncrement(&g_pso_bin_blocked) <= 8) {
            logf_("PSO_BYPASS blocked FindFirstFileW(pso.bin) -> ERROR_FILE_NOT_FOUND");
        }
        SetLastError(ERROR_FILE_NOT_FOUND);
        return INVALID_HANDLE_VALUE;
    }
    HANDLE h = real_FindFirstFileW(name, data);
    if (g_skip_pso_bin && h != INVALID_HANDLE_VALUE && data && is_pso_bin_path_w(data->cFileName)) {
        while (real_FindNextFileW && real_FindNextFileW(h, data)) {
            if (!is_pso_bin_path_w(data->cFileName)) return h;
        }
        FindClose(h);
        SetLastError(ERROR_FILE_NOT_FOUND);
        return INVALID_HANDLE_VALUE;
    }
    return h;
}

static HANDLE WINAPI hook_FindFirstFileExW(
    LPCWSTR name, FINDEX_INFO_LEVELS info_level, LPVOID data,
    FINDEX_SEARCH_OPS search_op, LPVOID filter, DWORD flags)
{
    if (g_skip_pso_bin && is_pso_bin_path_w(name)) {
        if (InterlockedIncrement(&g_pso_bin_blocked) <= 8) {
            logf_("PSO_BYPASS blocked FindFirstFileExW(pso.bin) -> ERROR_FILE_NOT_FOUND");
        }
        SetLastError(ERROR_FILE_NOT_FOUND);
        return INVALID_HANDLE_VALUE;
    }
    HANDLE h = real_FindFirstFileExW(name, info_level, data, search_op, filter, flags);
    if (g_skip_pso_bin && h != INVALID_HANDLE_VALUE && data &&
        (info_level == FindExInfoStandard || info_level == FindExInfoBasic))
    {
        LPWIN32_FIND_DATAW fd = (LPWIN32_FIND_DATAW)data;
        if (is_pso_bin_path_w(fd->cFileName)) {
            while (real_FindNextFileW && real_FindNextFileW(h, fd)) {
                if (!is_pso_bin_path_w(fd->cFileName)) return h;
            }
            FindClose(h);
            SetLastError(ERROR_FILE_NOT_FOUND);
            return INVALID_HANDLE_VALUE;
        }
    }
    return h;
}

static BOOL WINAPI hook_FindNextFileW(HANDLE h, LPWIN32_FIND_DATAW data)
{
    BOOL ok = real_FindNextFileW(h, data);
    while (g_skip_pso_bin && ok && data && is_pso_bin_path_w(data->cFileName)) {
        ok = real_FindNextFileW(h, data);
    }
    return ok;
}

/* ---- Entry Point --------------------------------------------------------- */

BOOL WINAPI DllMain(HINSTANCE inst, DWORD reason, void *reserved)
{
    (void)reserved;
    if (reason == DLL_PROCESS_ATTACH) {
        DisableThreadLibraryCalls(inst);
        InitializeCriticalSection(&g_log_cs);
        g_start_tick = GetTickCount();

        g_log_enabled  = env_flag("ATHENA_AOT3_LOG", 0);
        g_audio_fix    = env_flag("ATHENA_AOT3_AUDIO_FIX", 1);
        g_cursor_fix   = env_flag("ATHENA_AOT3_CURSOR_FIX", 1);
        g_gpu_tier_fix = env_flag("ATHENA_AOT3_GPU_TIER_FIX", 1);
        g_skip_pso_bin = env_flag("ATHENA_AOT3_SKIP_PSO_BIN", 1);

        logf_("=== athena-aot3-proxy attached (audio=%d cursor=%d gpu_tier=%d skip_pso=%d) ===",
              g_audio_fix, g_cursor_fix, g_gpu_tier_fix, g_skip_pso_bin);

        HMODULE exe = GetModuleHandleA(NULL);

        if (g_audio_fix) {
            HMODULE ole = GetModuleHandleA("ole32.dll");
            if (!ole) ole = LoadLibraryA("ole32.dll");
            if (ole) {
                real_CoCreateInstance = (PFN_CoCreateInstance)(void *)GetProcAddress(ole, "CoCreateInstance");
            }
            if (real_CoCreateInstance) {
                void *w1 = hook_iat_in_module(exe, "ole32.dll", "CoCreateInstance", (void *)hook_CoCreateInstance);
                HMODULE xa = GetModuleHandleA("XAudio2_9.dll");
                void *w2 = xa ? hook_iat_in_module(xa, "ole32.dll", "CoCreateInstance", (void *)hook_CoCreateInstance) : NULL;
                logf_("IAT AUDIO: exe=%d XAudio2_9=%d", w1 != NULL, w2 != NULL);
            }
        }

        if (g_cursor_fix) {
            real_PeekMessageA = (PFN_PeekMessageA)hook_iat_in_module(exe, "USER32.dll", "PeekMessageA", (void *)hook_PeekMessageA);
            real_ClipCursor   = (PFN_ClipCursor)hook_iat_in_module(exe, "USER32.dll", "ClipCursor", (void *)hook_ClipCursor);
            real_SetCursorPos = (PFN_SetCursorPos)hook_iat_in_module(exe, "USER32.dll", "SetCursorPos", (void *)hook_SetCursorPos);
            logf_("IAT CURSOR: PeekMessageA=%d ClipCursor=%d SetCursorPos=%d",
                  real_PeekMessageA != NULL, real_ClipCursor != NULL, real_SetCursorPos != NULL);
        }

        if (g_gpu_tier_fix) {
            real_CreateDXGIFactory  = (PFN_CreateDXGIFactory)hook_iat_in_module(exe, "sl.interposer.dll", "CreateDXGIFactory", (void *)hook_CreateDXGIFactory);
            real_CreateDXGIFactory1 = (PFN_CreateDXGIFactory1)hook_iat_in_module(exe, "sl.interposer.dll", "CreateDXGIFactory1", (void *)hook_CreateDXGIFactory1);
            real_CreateDXGIFactory2 = (PFN_CreateDXGIFactory2)hook_iat_in_module(exe, "sl.interposer.dll", "CreateDXGIFactory2", (void *)hook_CreateDXGIFactory2);
            real_D3D12CreateDevice  = (PFN_D3D12CreateDevice)hook_iat_in_module(exe, "sl.interposer.dll", "D3D12CreateDevice", (void *)hook_D3D12CreateDevice);
            logf_("IAT GPU_TIER: F=%d F1=%d F2=%d D3D12=%d",
                  real_CreateDXGIFactory != NULL, real_CreateDXGIFactory1 != NULL,
                  real_CreateDXGIFactory2 != NULL, real_D3D12CreateDevice != NULL);
        }

        if (g_skip_pso_bin) {
            real_CreateFileW        = (PFN_CreateFileW)hook_iat_in_module(exe, "KERNEL32.dll", "CreateFileW", (void *)hook_CreateFileW);
            real_CreateFileA        = (PFN_CreateFileA)hook_iat_in_module(exe, "KERNEL32.dll", "CreateFileA", (void *)hook_CreateFileA);
            real_GetFileAttributesW = (PFN_GetFileAttributesW)hook_iat_in_module(exe, "KERNEL32.dll", "GetFileAttributesW", (void *)hook_GetFileAttributesW);
            real_FindFirstFileW     = (PFN_FindFirstFileW)hook_iat_in_module(exe, "KERNEL32.dll", "FindFirstFileW", (void *)hook_FindFirstFileW);
            real_FindFirstFileExW   = (PFN_FindFirstFileExW)hook_iat_in_module(exe, "KERNEL32.dll", "FindFirstFileExW", (void *)hook_FindFirstFileExW);
            real_FindNextFileW      = (PFN_FindNextFileW)hook_iat_in_module(exe, "KERNEL32.dll", "FindNextFileW", (void *)hook_FindNextFileW);
            logf_("IAT PSO_BYPASS: CreateW=%d CreateA=%d AttrW=%d FindW=%d FindExW=%d NextW=%d",
                  real_CreateFileW != NULL, real_CreateFileA != NULL, real_GetFileAttributesW != NULL,
                  real_FindFirstFileW != NULL, real_FindFirstFileExW != NULL, real_FindNextFileW != NULL);
        }
    }
    return TRUE;
}
