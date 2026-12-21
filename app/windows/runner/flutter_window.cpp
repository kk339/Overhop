#include "flutter_window.h"

#include <optional>

#include "flutter/generated_plugin_registrant.h"
#include "clipboard_channel.h"
#include "drag_out_channel.h"
#include "thumbnail_channel.h"
#include "tray_channel.h"

FlutterWindow::FlutterWindow(const flutter::DartProject& project)
    : project_(project) {}

FlutterWindow::~FlutterWindow() {}

bool FlutterWindow::OnCreate() {
  if (!Win32Window::OnCreate()) {
    return false;
  }

  RECT frame = GetClientArea();

  // The size here must match the window dimensions to avoid unnecessary surface
  // creation / destruction in the startup path.
  flutter_controller_ = std::make_unique<flutter::FlutterViewController>(
      frame.right - frame.left, frame.bottom - frame.top, project_);
  // Ensure that basic setup of the controller was successful.
  if (!flutter_controller_->engine() || !flutter_controller_->view()) {
    return false;
  }
  RegisterPlugins(flutter_controller_->engine());
  // Video frames: Windows' own shell thumbnail service, so the desktop can show
  // what a video looks like without bundling a decoder (docs/19 section 9.5).
  RegisterThumbnailChannel(flutter_controller_->engine()->messenger());
  // Dragging a conversation file **out** of the app (0.2.45): a real OLE drag
  // source over `CF_HDROP`, copy-only. Handed the top-level window because
  // `DoDragDrop` needs one to own its modal loop.
  RegisterDragOutChannel(flutter_controller_->engine()->messenger(), GetHandle());
  RegisterClipboardChannel(flutter_controller_->engine()->messenger());
  tray_controller_ = std::make_unique<DesktopTrayController>(
      flutter_controller_->engine()->messenger(), GetHandle());
  SetChildContent(flutter_controller_->view()->GetNativeWindow());

  flutter_controller_->engine()->SetNextFrameCallback([&]() {
    this->Show();
  });

  // Flutter can complete the first frame before the "show window" callback is
  // registered. The following call ensures a frame is pending to ensure the
  // window is shown. It is a no-op if the first frame hasn't completed yet.
  flutter_controller_->ForceRedraw();

  return true;
}

void FlutterWindow::OnDestroy() {
  if (tray_controller_) {
    tray_controller_.reset();
  }
  if (flutter_controller_) {
    flutter_controller_ = nullptr;
  }

  Win32Window::OnDestroy();
}

LRESULT
FlutterWindow::MessageHandler(HWND hwnd, UINT const message,
                              WPARAM const wparam,
                              LPARAM const lparam) noexcept {
  // Handle tray callbacks, taskbar recreation, and close-to-tray before
  // Flutter or Win32Window processes the message.
  if (tray_controller_) {
    std::optional<LRESULT> tray_result =
        tray_controller_->HandleWindowMessage(hwnd, message, wparam, lparam);
    if (tray_result) {
      return *tray_result;
    }
  }

  // Give Flutter, including plugins, an opportunity to handle window messages.
  if (flutter_controller_) {
    std::optional<LRESULT> result =
        flutter_controller_->HandleTopLevelWindowProc(hwnd, message, wparam,
                                                      lparam);
    if (result) {
      return *result;
    }
  }

  switch (message) {
    case WM_FONTCHANGE:
      flutter_controller_->engine()->ReloadSystemFonts();
      break;
  }

  return Win32Window::MessageHandler(hwnd, message, wparam, lparam);
}
