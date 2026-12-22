#ifndef RUNNER_TRAY_CHANNEL_H_
#define RUNNER_TRAY_CHANNEL_H_

#include <flutter/binary_messenger.h>
#include <flutter/encodable_value.h>
#include <flutter/method_channel.h>
#include <windows.h>

#include <memory>
#include <optional>
#include <string>

// NOTE: ASCII-only header file (MSVC without /utf-8 reads ANSI code page).
//
// Owns the Windows system tray icon, close-to-tray interception, native tray
// context menu, background receive notifications, and the
// "overhop/desktop_tray" MethodChannel bridge for Overhop.
class DesktopTrayController {
 public:
  DesktopTrayController(flutter::BinaryMessenger* messenger, HWND hwnd);
  ~DesktopTrayController();

  DesktopTrayController(const DesktopTrayController&) = delete;
  DesktopTrayController& operator=(const DesktopTrayController&) = delete;

  // Handles WM_CLOSE (close-to-tray), TaskbarCreated (Explorer restart), and
  // tray callback messages (left click, context menu, balloon click).
  std::optional<LRESULT> HandleWindowMessage(HWND hwnd, UINT message,
                                             WPARAM wparam, LPARAM lparam);

 private:
  void HandleMethodCall(
      const flutter::MethodCall<flutter::EncodableValue>& call,
      std::unique_ptr<flutter::MethodResult<flutter::EncodableValue>> result);

  bool EnsureTrayIcon();
  void RemoveIcon();
  void UpdateTooltip();
  std::wstring CurrentTooltip() const;
  void RestoreWindow();
  void ShowContextMenu();
  void ApplyWindowTheme(bool dark);

  HWND hwnd_ = nullptr;
  HICON icon_ = nullptr;
  UINT taskbar_created_msg_ = 0;

  bool icon_added_ = false;
  bool configured_ = false;
  bool close_to_tray_ = false;
  bool accepting_ = true;
  bool quitting_ = false;
  bool menu_open_ = false;

  std::string last_notification_peer_;
  std::unique_ptr<flutter::MethodChannel<flutter::EncodableValue>> channel_;
};

#endif  // RUNNER_TRAY_CHANNEL_H_
