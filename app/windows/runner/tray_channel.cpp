#include "tray_channel.h"

#include <flutter/standard_method_codec.h>
#include <shellapi.h>

#include <cwchar>
#include <memory>
#include <string>
#include <variant>

#include "resource.h"

// NOTE: ASCII-only source file (MSVC without /utf-8 reads ANSI code page).
// Chinese UI strings use explicit UTF-16 \xXXXX escapes inside L"..." literals.

namespace {

constexpr UINT kTrayIconId = 1;
constexpr UINT kTrayCallbackMsg = WM_APP + 0x42;

constexpr UINT kCmdOpen = 1001;
constexpr UINT kCmdToggleAccepting = 1002;
constexpr UINT kCmdQuit = 1003;

// "Overhop"
constexpr wchar_t kDefaultTooltip[] = L"Overhop";
// "Overhop - <receiving on>"
constexpr wchar_t kTooltipAcceptingOn[] =
    L"Overhop - \x63A5\x6536\x5DF2\x5F00\x542F";
// "Overhop - <receiving off>"
constexpr wchar_t kTooltipAcceptingOff[] =
    L"Overhop - \x63A5\x6536\x5DF2\x5173\x95ED";

// "<Open> Overhop"
constexpr wchar_t kMenuOpen[] = L"\x6253\x5F00 Overhop";
// "<Receive mode>"
constexpr wchar_t kMenuToggleAccepting[] = L"\x63A5\x6536\x6A21\x5F0F";
// "<Quit> Overhop"
constexpr wchar_t kMenuQuit[] = L"\x9000\x51FA Overhop";

std::wstring Utf8ToWide(const std::string& utf8) {
  if (utf8.empty()) {
    return std::wstring();
  }
  const int needed = MultiByteToWideChar(CP_UTF8, 0, utf8.c_str(),
                                         static_cast<int>(utf8.size()), nullptr,
                                         0);
  if (needed <= 0) {
    return std::wstring();
  }
  std::wstring wide(static_cast<size_t>(needed), L'\0');
  MultiByteToWideChar(CP_UTF8, 0, utf8.c_str(), static_cast<int>(utf8.size()),
                      wide.data(), needed);
  return wide;
}

template <size_t N>
void CopyWideTruncated(wchar_t (&dest)[N], const std::wstring& src) {
  static_assert(N > 0, "destination buffer must be non-empty");
  size_t copy_len = src.size() < (N - 1) ? src.size() : (N - 1);
  if (copy_len > 0 && copy_len < src.size()) {
    const wchar_t last = src[copy_len - 1];
    if (last >= 0xD800 && last <= 0xDBFF) {
      --copy_len;
    }
  }
  if (copy_len > 0) {
    wmemcpy(dest, src.data(), copy_len);
  }
  dest[copy_len] = L'\0';
}

bool FindBool(const flutter::EncodableMap& map, const char* key, bool* out) {
  const auto it = map.find(flutter::EncodableValue(key));
  if (it == map.end()) {
    return false;
  }
  if (const auto* value = std::get_if<bool>(&it->second)) {
    *out = *value;
    return true;
  }
  return false;
}

bool FindString(const flutter::EncodableMap& map, const char* key,
                std::string* out) {
  const auto it = map.find(flutter::EncodableValue(key));
  if (it == map.end()) {
    return false;
  }
  if (const auto* value = std::get_if<std::string>(&it->second)) {
    *out = *value;
    return true;
  }
  return false;
}

}  // namespace

DesktopTrayController::DesktopTrayController(
    flutter::BinaryMessenger* messenger, HWND hwnd)
    : hwnd_(hwnd) {
  taskbar_created_msg_ = RegisterWindowMessageW(L"TaskbarCreated");
  icon_ =
      LoadIconW(GetModuleHandleW(nullptr), MAKEINTRESOURCEW(IDI_APP_ICON));
  if (!icon_) {
    icon_ = LoadIconW(nullptr, IDI_APPLICATION);
  }

  EnsureTrayIcon();

  if (messenger) {
    channel_ =
        std::make_unique<flutter::MethodChannel<flutter::EncodableValue>>(
            messenger, "overhop/desktop_tray",
            &flutter::StandardMethodCodec::GetInstance());
    channel_->SetMethodCallHandler(
        [this](const flutter::MethodCall<flutter::EncodableValue>& call,
               std::unique_ptr<flutter::MethodResult<flutter::EncodableValue>>
                   result) { HandleMethodCall(call, std::move(result)); });
  }
}

DesktopTrayController::~DesktopTrayController() {
  if (channel_) {
    channel_->SetMethodCallHandler(nullptr);
    channel_.reset();
  }
  RemoveIcon();
}

std::optional<LRESULT> DesktopTrayController::HandleWindowMessage(
    HWND hwnd, UINT message, WPARAM wparam, LPARAM lparam) {
  if (message == WM_CLOSE) {
    if (close_to_tray_ && !quitting_) {
      EnsureTrayIcon();
      ShowWindow(hwnd, SW_HIDE);
      return 0;
    }
    RemoveIcon();
    return std::nullopt;
  }

  if (taskbar_created_msg_ != 0 && message == taskbar_created_msg_) {
    icon_added_ = false;
    EnsureTrayIcon();
    return 0;
  }

  if (message == kTrayCallbackMsg) {
    const UINT event = LOWORD(lparam);
    switch (event) {
      case WM_LBUTTONUP:
      case WM_LBUTTONDBLCLK:
        RestoreWindow();
        return 0;
      case WM_RBUTTONUP:
      case WM_CONTEXTMENU:
        ShowContextMenu();
        return 0;
      case NIN_BALLOONUSERCLICK:
        RestoreWindow();
        if (!last_notification_peer_.empty() && channel_) {
          channel_->InvokeMethod(
              "onNotificationTap",
              std::make_unique<flutter::EncodableValue>(
                  last_notification_peer_));
        }
        return 0;
      default:
        return 0;
    }
  }

  return std::nullopt;
}

void DesktopTrayController::HandleMethodCall(
    const flutter::MethodCall<flutter::EncodableValue>& call,
    std::unique_ptr<flutter::MethodResult<flutter::EncodableValue>> result) {
  const std::string& method = call.method_name();

  if (method == "configureTray") {
    if (const auto* args =
            std::get_if<flutter::EncodableMap>(call.arguments())) {
      bool close_to_tray = close_to_tray_;
      bool accepting = accepting_;
      if (FindBool(*args, "closeToTray", &close_to_tray)) {
        close_to_tray_ = close_to_tray;
      }
      if (FindBool(*args, "accepting", &accepting)) {
        accepting_ = accepting;
      }
    }
    configured_ = true;
    UpdateTooltip();
    result->Success();
    return;
  }

  if (method == "showNotification") {
    if (!hwnd_) {
      result->Success(flutter::EncodableValue(false));
      return;
    }

    std::string title;
    std::string body;
    std::string sender_fingerprint;
    if (const auto* args =
            std::get_if<flutter::EncodableMap>(call.arguments())) {
      FindString(*args, "title", &title);
      FindString(*args, "body", &body);
      FindString(*args, "senderFingerprint", &sender_fingerprint);
    }

    const bool in_background = !IsWindowVisible(hwnd_) || IsIconic(hwnd_) ||
                               GetForegroundWindow() != hwnd_;
    if (!in_background) {
      result->Success(flutter::EncodableValue(false));
      return;
    }

    if (!EnsureTrayIcon()) {
      result->Success(flutter::EncodableValue(false));
      return;
    }

    last_notification_peer_ = sender_fingerprint;

    const std::wstring wide_title = Utf8ToWide(title);
    const std::wstring wide_body = Utf8ToWide(body);

    NOTIFYICONDATAW nid{};
    nid.cbSize = sizeof(NOTIFYICONDATAW);
    nid.hWnd = hwnd_;
    nid.uID = kTrayIconId;
    nid.uFlags = NIF_INFO;
    nid.dwInfoFlags = NIIF_USER | NIIF_RESPECT_QUIET_TIME;
    nid.hBalloonIcon = icon_;
    CopyWideTruncated(nid.szInfoTitle, wide_title);
    CopyWideTruncated(nid.szInfo, wide_body);

    const BOOL shown = Shell_NotifyIconW(NIM_MODIFY, &nid);
    result->Success(flutter::EncodableValue(shown != FALSE));
    return;
  }

  if (method == "restoreWindow") {
    RestoreWindow();
    result->Success();
    return;
  }

  if (method == "setWindowTheme") {
    bool dark = false;
    if (const auto* args =
            std::get_if<flutter::EncodableMap>(call.arguments())) {
      FindBool(*args, "dark", &dark);
    }
    ApplyWindowTheme(dark);
    result->Success();
    return;
  }

  result->NotImplemented();
}

bool DesktopTrayController::EnsureTrayIcon() {
  if (icon_added_) {
    return true;
  }
  if (!hwnd_ || !IsWindow(hwnd_)) {
    return false;
  }
  NOTIFYICONDATAW nid{};
  nid.cbSize = sizeof(NOTIFYICONDATAW);
  nid.hWnd = hwnd_;
  nid.uID = kTrayIconId;
  nid.uFlags = NIF_MESSAGE | NIF_ICON | NIF_TIP;
  nid.uCallbackMessage = kTrayCallbackMsg;
  nid.hIcon = icon_;
  CopyWideTruncated(nid.szTip, CurrentTooltip());
  if (Shell_NotifyIconW(NIM_ADD, &nid) != FALSE) {
    icon_added_ = true;
    return true;
  }
  return false;
}

void DesktopTrayController::RemoveIcon() {
  if (!icon_added_ || !hwnd_) {
    return;
  }
  NOTIFYICONDATAW nid{};
  nid.cbSize = sizeof(NOTIFYICONDATAW);
  nid.hWnd = hwnd_;
  nid.uID = kTrayIconId;
  Shell_NotifyIconW(NIM_DELETE, &nid);
  icon_added_ = false;
}

void DesktopTrayController::UpdateTooltip() {
  if (!hwnd_) {
    return;
  }
  if (!icon_added_) {
    EnsureTrayIcon();
    return;
  }
  NOTIFYICONDATAW nid{};
  nid.cbSize = sizeof(NOTIFYICONDATAW);
  nid.hWnd = hwnd_;
  nid.uID = kTrayIconId;
  nid.uFlags = NIF_TIP;
  CopyWideTruncated(nid.szTip, CurrentTooltip());
  if (Shell_NotifyIconW(NIM_MODIFY, &nid) == FALSE) {
    icon_added_ = false;
    EnsureTrayIcon();
  }
}

std::wstring DesktopTrayController::CurrentTooltip() const {
  if (!configured_) {
    return std::wstring(kDefaultTooltip);
  }
  return std::wstring(accepting_ ? kTooltipAcceptingOn : kTooltipAcceptingOff);
}

void DesktopTrayController::RestoreWindow() {
  if (!hwnd_ || !IsWindow(hwnd_)) {
    return;
  }
  if (IsIconic(hwnd_)) {
    ShowWindow(hwnd_, SW_RESTORE);
  } else {
    ShowWindow(hwnd_, SW_SHOW);
  }
  SetForegroundWindow(hwnd_);
}

void DesktopTrayController::ShowContextMenu() {
  if (menu_open_ || !hwnd_ || !IsWindow(hwnd_)) {
    return;
  }
  menu_open_ = true;

  HMENU menu = CreatePopupMenu();
  if (!menu) {
    menu_open_ = false;
    return;
  }

  AppendMenuW(menu, MF_STRING, kCmdOpen, kMenuOpen);
  AppendMenuW(menu, MF_STRING | (accepting_ ? MF_CHECKED : MF_UNCHECKED),
              kCmdToggleAccepting, kMenuToggleAccepting);
  AppendMenuW(menu, MF_SEPARATOR, 0, nullptr);
  AppendMenuW(menu, MF_STRING, kCmdQuit, kMenuQuit);
  SetMenuDefaultItem(menu, kCmdOpen, FALSE);

  POINT pt{};
  GetCursorPos(&pt);
  SetForegroundWindow(hwnd_);
  const BOOL selected = TrackPopupMenuEx(
      menu, TPM_RIGHTBUTTON | TPM_RETURNCMD, pt.x, pt.y, hwnd_, nullptr);
  PostMessageW(hwnd_, WM_NULL, 0, 0);
  DestroyMenu(menu);

  menu_open_ = false;

  if (selected <= 0) {
    return;
  }

  switch (static_cast<UINT>(selected)) {
    case kCmdOpen:
      RestoreWindow();
      break;
    case kCmdToggleAccepting:
      if (channel_) {
        channel_->InvokeMethod("onToggleAccepting", nullptr);
      }
      break;
    case kCmdQuit:
      quitting_ = true;
      RemoveIcon();
      PostMessageW(hwnd_, WM_CLOSE, 0, 0);
      break;
    default:
      break;
  }
}

void DesktopTrayController::ApplyWindowTheme(bool dark) {
  if (!hwnd_ || !IsWindow(hwnd_)) {
    return;
  }

  using DwmSetWindowAttributeFn =
      HRESULT(WINAPI*)(HWND, DWORD, LPCVOID, DWORD);

  HMODULE dwmapi = LoadLibraryW(L"dwmapi.dll");
  if (!dwmapi) {
    return;
  }

  const auto set_window_attribute = reinterpret_cast<DwmSetWindowAttributeFn>(
      GetProcAddress(dwmapi, "DwmSetWindowAttribute"));
  if (set_window_attribute) {
    constexpr DWORD kDwmwaUseImmersiveDarkModeBefore20H1 = 19;
    constexpr DWORD kDwmwaUseImmersiveDarkMode = 20;
    constexpr DWORD kDwmwaCaptionColor = 35;
    constexpr COLORREF kDwmwaColorDefault = 0xFFFFFFFFu;

    const BOOL use_dark = dark ? TRUE : FALSE;
    const HRESULT hr = set_window_attribute(
        hwnd_, kDwmwaUseImmersiveDarkMode, &use_dark,
        static_cast<DWORD>(sizeof(use_dark)));
    if (FAILED(hr)) {
      static_cast<void>(set_window_attribute(
          hwnd_, kDwmwaUseImmersiveDarkModeBefore20H1, &use_dark,
          static_cast<DWORD>(sizeof(use_dark))));
    }

    const COLORREF caption_color =
        dark ? RGB(0x13, 0x17, 0x20) : kDwmwaColorDefault;
    static_cast<void>(set_window_attribute(
        hwnd_, kDwmwaCaptionColor, &caption_color,
        static_cast<DWORD>(sizeof(caption_color))));
  }

  FreeLibrary(dwmapi);
}
