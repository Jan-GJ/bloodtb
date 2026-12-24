// A stand-in for Explorer: two "taskbars" with XAML in them, and a second XAML thread, so that
// bloodtb.exe can attach over and over without touching the real one. app\test.ps1 runs it.
//   host.exe <prefix>
#include <windows.h>
#include <unknwn.h>
#include <windows.ui.xaml.hosting.desktopwindowxamlsource.h>
#undef GetCurrentTime
#include <winrt/Windows.Foundation.Collections.h>
#include <winrt/Windows.UI.Xaml.Controls.h>
#include <winrt/Windows.UI.Xaml.Hosting.h>
#include <winrt/Windows.UI.Xaml.Media.h>
#include <winrt/Windows.UI.Xaml.Shapes.h>
#include <string>
#include <vector>
#pragma comment(lib, "windowsapp")
#pragma comment(lib, "user32")

using namespace winrt::Windows::UI::Xaml;
using namespace winrt::Windows::UI::Xaml::Controls;
using Hosting::DesktopWindowXamlSource;

static const UINT kState = WM_APP + 100;  // returns 1: all clear, 2: all original, 0: mixed
static const UINT kReplace = WM_APP + 101; // takes the second thread's XAML away and makes it anew, as Task View does
static const UINT kBusy = WM_APP + 102;   // wparam 1: change the tree all the time

static std::wstring g_prefix;
static HWND g_tray;
struct Bar { DesktopWindowXamlSource source{nullptr}; Shapes::Rectangle fill{nullptr}, stroke{nullptr}; Grid root{nullptr}; };
static std::vector<Bar> g_bars;
static Bar g_second;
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
    if (m == kReplace) {
        t_root = nullptr;
        g_second.source.Content(nullptr);
        g_second.source.Close();
        g_second = Fill(h, false);
        t_root = g_second.root;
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
    // Without this, XAML on this thread would end with its last source.
    auto manager = Hosting::WindowsXamlManager::InitializeForCurrentThread();
    g_second = Fill(h, false);
    t_root = g_second.root;
    Pump();
    return 0;
}

int wmain(int argc, wchar_t** argv) {
    if (argc < 2) return 2;
    g_prefix = argv[1];
    winrt::init_apartment(winrt::apartment_type::single_threaded);
    g_tray = MakeWindow(g_prefix + L".Tray", 0);
    g_bars.push_back(Fill(g_tray, true));
    g_bars.push_back(Fill(MakeWindow(g_prefix + L".Tray2", 50), true));
    t_root = g_bars[0].root;
    CloseHandle(CreateThread(nullptr, 0, Other, nullptr, 0, nullptr));
    Pump();
    return 0;
}
