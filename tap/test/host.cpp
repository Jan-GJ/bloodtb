// A stand-in for Explorer: two "taskbars" with XAML in them, so that the DLL can be loaded and
// unloaded over and over without touching the real one. test.ps1 builds and runs it.
//   host.exe <prefix> <dll> <cycles>   loads and unloads the DLL that many times and checks each one
//   host.exe <prefix> <dll> 0          only shows the taskbars, for a bloodtb.exe to attach to
#include <windows.h>
#include <psapi.h>
#include <unknwn.h>
#include <xamlom.h>
#include <windows.ui.xaml.hosting.desktopwindowxamlsource.h>
#undef GetCurrentTime
#include <winrt/Windows.Foundation.Collections.h>
#include <winrt/Windows.UI.Xaml.Controls.h>
#include <winrt/Windows.UI.Xaml.Hosting.h>
#include <winrt/Windows.UI.Xaml.Media.h>
#include <winrt/Windows.UI.Xaml.Shapes.h>
#include <string>
#include <vector>
#include <cstdio>
#pragma comment(lib, "windowsapp")
#pragma comment(lib, "user32")

using namespace winrt::Windows::UI::Xaml;
using namespace winrt::Windows::UI::Xaml::Controls;
using Hosting::DesktopWindowXamlSource;

// {7B1F0C52-3D6E-4E0B-9A57-2C8D1E64B0F1}
static const CLSID kTap = {0x7B1F0C52, 0x3D6E, 0x4E0B, {0x9A, 0x57, 0x2C, 0x8D, 0x1E, 0x64, 0xB0, 0xF1}};
static const UINT kState = WM_APP + 100;  // returns 1: all clear, 2: all original, 0: mixed
static const UINT kModal = WM_APP + 101;  // runs a message loop inside the taskbar's own procedure
static const UINT kBusy = WM_APP + 102;   // wparam 1: change the tree all the time

static std::wstring g_prefix, g_dll;
static HWND g_tray, g_other;
struct Bar { DesktopWindowXamlSource source{nullptr}; Shapes::Rectangle fill{nullptr}, stroke{nullptr}; Grid root{nullptr}; };
static std::vector<Bar> g_bars;
static thread_local Grid t_root{nullptr};
static thread_local unsigned t_tick;

static Shapes::Rectangle Rect(const wchar_t* name) {
    Shapes::Rectangle r;
    r.Name(name);
    r.Fill(Media::SolidColorBrush(winrt::Windows::UI::Color{255, 32, 32, 32}));
    return r;
}

static Bar Fill(HWND h, bool taskbar) {
    Bar b;
    b.source = DesktopWindowXamlSource();
    HWND island = nullptr;
    auto native = b.source.as<IDesktopWindowXamlSourceNative>();
    winrt::check_hresult(native->AttachToWindow(h));
    winrt::check_hresult(native->get_WindowHandle(&island));
    SetWindowPos(island, nullptr, 0, 0, 300, 40, SWP_SHOWWINDOW);
    b.root = Grid();
    b.root.Name(taskbar ? L"TaskbarFrame" : L"Other");
    b.fill = Rect(L"BackgroundFill");
    b.stroke = Rect(L"BackgroundStroke");
    Grid inner;
    inner.Children().Append(b.fill);
    inner.Children().Append(b.stroke);
    b.root.Children().Append(inner);
    b.source.Content(b.root);
    return b;
}

static LRESULT State() {
    int clear = 0, original = 0;
    for (auto& b : g_bars)
        for (auto& r : {b.fill, b.stroke}) {
            auto brush = r.Fill().try_as<Media::SolidColorBrush>();
            if (brush && brush.Color().A == 0) clear++;
            if (brush && brush.Color().A == 255) original++;
        }
    int all = (int)g_bars.size() * 2;
    return clear == all ? 1 : original == all ? 2 : 0;
}

static LRESULT CALLBACK Proc(HWND h, UINT m, WPARAM w, LPARAM l) {
    if (m == kState) return State();
    if (m == kBusy) { if (w) SetTimer(h, 1, 10, nullptr); else KillTimer(h, 1); return 0; }
    if (m == kModal) {
        MSG msg;
        for (ULONGLONG end = GetTickCount64() + w; GetTickCount64() < end;) {
            while (PeekMessageW(&msg, nullptr, 0, 0, PM_REMOVE)) DispatchMessageW(&msg);
            Sleep(1);
        }
        return 0;
    }
    if (m == WM_TIMER && t_root) {
        // Elements come and go, some with the names the DLL looks for.
        auto kids = t_root.Children();
        if (++t_tick % 8 == 0) while (kids.Size() > 1) kids.RemoveAtEnd();
        else { Grid g; g.Children().Append(Rect(L"BackgroundFill")); g.Children().Append(Button()); kids.Append(g); }
        InvalidateRect(h, nullptr, TRUE);
        return 0;
    }
    if (m == WM_DESTROY && h == g_tray) PostQuitMessage(0);
    return DefWindowProcW(h, m, w, l);
}

static HWND MakeWindow(const std::wstring& name, int y) {
    WNDCLASSW c{};
    c.lpfnWndProc = Proc;
    c.hInstance = GetModuleHandleW(nullptr);
    c.lpszClassName = name.c_str();
    RegisterClassW(&c);
    return CreateWindowExW(WS_EX_NOACTIVATE | WS_EX_TOOLWINDOW, name.c_str(), L"", WS_POPUP | WS_VISIBLE, 0, y, 300, 40, nullptr, nullptr, c.hInstance, nullptr);
}

static void Pump() {
    MSG m;
    while (GetMessageW(&m, nullptr, 0, 0) > 0) { TranslateMessage(&m); DispatchMessageW(&m); }
}

// A second XAML thread, as Explorer has one for Alt+Tab.
static DWORD WINAPI Other(void*) {
    winrt::init_apartment(winrt::apartment_type::single_threaded);
    HWND h = MakeWindow(g_prefix + L".Other", 100);
    Bar b = Fill(h, false);
    t_root = b.root;
    g_other = h;
    Pump();
    return 0;
}

struct Use { SIZE_T bytes; DWORD handles, user, gdi, fls; };
static Use Usage() {
    PROCESS_MEMORY_COUNTERS_EX c{};
    GetProcessMemoryInfo(GetCurrentProcess(), (PROCESS_MEMORY_COUNTERS*)&c, sizeof c);
    Use u{c.PrivateUsage};
    GetProcessHandleCount(GetCurrentProcess(), &u.handles);
    u.user = GetGuiResources(GetCurrentProcess(), GR_USEROBJECTS);
    u.gdi = GetGuiResources(GetCurrentProcess(), GR_GDIOBJECTS);
    u.fls = FlsAlloc(nullptr);  // the lowest free slot: it would grow if the DLL left one behind
    FlsFree(u.fls);
    return u;
}

template <class F> static int WaitFor(F f, int ms) {
    ULONGLONG start = GetTickCount64();
    while (!f()) { if (GetTickCount64() - start > (ULONGLONG)ms) return -1; Sleep(2); }
    return (int)(GetTickCount64() - start);
}

static DWORD WINAPI Cycle(void* p) {
    int cycles = (int)(INT_PTR)p, failed = 0, slowest = 0;
    HANDLE leave = CreateEventW(nullptr, TRUE, FALSE, (g_prefix + L".Leave").c_str());
    HANDLE left = CreateEventW(nullptr, TRUE, TRUE, (g_prefix + L".Gone").c_str());
    HMODULE xaml = LoadLibraryExW(L"Windows.UI.Xaml.dll", nullptr, LOAD_LIBRARY_SEARCH_SYSTEM32);
    auto init = (decltype(&InitializeXamlDiagnosticsEx))GetProcAddress(xaml, "InitializeXamlDiagnosticsEx");
    auto gone = [&] { return WaitForSingleObject(left, 0) == 0 && !GetModuleHandleW(g_dll.c_str()); };
    Use first{};
    for (int i = 0; i < cycles; i++) {
        bool busy = i % 2, modal = i % 5 == 4, early = i % 7 == 6;
        for (HWND h : {g_tray, g_other}) SendMessageW(h, kBusy, busy, 0);
        ResetEvent(leave);
        ResetEvent(left);
        HRESULT hr = init(L"VisualDiagConnection1", GetCurrentProcessId(), nullptr, g_dll.c_str(), kTap, nullptr);
        // Every seventh time it is told to leave while it is still arriving.
        int on = early ? 0 : WaitFor([] { return SendMessageW(g_tray, kState, 0, 0) == 1; }, 5000);
        if (modal) { PostMessageW(g_tray, kModal, 700, 0); Sleep(20); }
        SetEvent(leave);
        int off = WaitFor([&] { return gone() && SendMessageW(g_tray, kState, 0, 0) == 2; }, 10000);
        if (hr < 0 || on < 0 || off < 0) { failed++; printf("cycle %d: hr=%08lx on=%d off=%d\n", i, hr, on, off); fflush(stdout); if (failed > 3) break; }
        if (off > slowest) slowest = off;
        if (i == 20) first = Usage();
    }
    for (HWND h : {g_tray, g_other}) SendMessageW(h, kBusy, 0, 0);
    Sleep(500);
    Use last = Usage();
    printf("cycles=%d failed=%d slowest unload=%dms, after cycle 20 -> end: private %zuK -> %zuK, handles %lu -> %lu, user %lu -> %lu, gdi %lu -> %lu, fls %lu -> %lu\n",
        cycles, failed, slowest, first.bytes / 1024, last.bytes / 1024, first.handles, last.handles, first.user, last.user, first.gdi, last.gdi, first.fls, last.fls);
    fflush(stdout);
    ExitProcess(failed ? 1 : 0);
}

int wmain(int argc, wchar_t** argv) {
    if (argc < 4) return 2;
    g_prefix = argv[1];
    g_dll = argv[2];
    int cycles = _wtoi(argv[3]);
    winrt::init_apartment(winrt::apartment_type::single_threaded);
    g_tray = MakeWindow(g_prefix + L".Tray", 0);
    g_bars.push_back(Fill(g_tray, true));
    g_bars.push_back(Fill(MakeWindow(g_prefix + L".Tray2", 50), true));
    t_root = g_bars[0].root;
    CloseHandle(CreateThread(nullptr, 0, Other, nullptr, 0, nullptr));
    if (cycles) {
        MakeWindow(g_prefix + L".App", 150);
        CloseHandle(CreateThread(nullptr, 0, [](void* p) -> DWORD { while (!g_other) Sleep(10); Sleep(300); return Cycle(p); }, (void*)(INT_PTR)cycles, 0, nullptr));
    }
    Pump();
    return 0;
}
