#include "clipboard_channel.h"

#include <flutter/encodable_value.h>
#include <flutter/method_channel.h>
#include <flutter/standard_method_codec.h>

#include <windows.h>
#include <shellapi.h>
#include <wincodec.h>
#include <wrl/client.h>

#include <chrono>
#include <cstdint>
#include <fstream>
#include <memory>
#include <string>
#include <vector>

// NOTE: ASCII-only source file (MSVC without /utf-8 reads ANSI code page).

namespace {

using Microsoft::WRL::ComPtr;

std::string WideToUtf8(const std::wstring& wide) {
  if (wide.empty()) {
    return std::string();
  }
  const int needed = WideCharToMultiByte(CP_UTF8, 0, wide.c_str(),
                                         static_cast<int>(wide.size()), nullptr,
                                         0, nullptr, nullptr);
  if (needed <= 0) {
    return std::string();
  }
  std::string utf8(static_cast<size_t>(needed), '\0');
  WideCharToMultiByte(CP_UTF8, 0, wide.c_str(), static_cast<int>(wide.size()),
                      utf8.data(), needed, nullptr, nullptr);
  return utf8;
}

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

bool EncodeBitmapToPng(HBITMAP bitmap, std::vector<uint8_t>* out) {
  ComPtr<IWICImagingFactory> factory;
  if (FAILED(CoCreateInstance(CLSID_WICImagingFactory, nullptr,
                              CLSCTX_INPROC_SERVER, IID_PPV_ARGS(&factory)))) {
    return false;
  }
  ComPtr<IWICBitmap> frame;
  if (FAILED(factory->CreateBitmapFromHBITMAP(bitmap, nullptr,
                                              WICBitmapIgnoreAlpha, &frame))) {
    return false;
  }
  ComPtr<IStream> stream;
  if (FAILED(CreateStreamOnHGlobal(nullptr, TRUE, &stream))) {
    return false;
  }
  ComPtr<IWICBitmapEncoder> encoder;
  if (FAILED(factory->CreateEncoder(GUID_ContainerFormatPng, nullptr,
                                    &encoder)) ||
      FAILED(encoder->Initialize(stream.Get(), WICBitmapEncoderNoCache))) {
    return false;
  }
  ComPtr<IWICBitmapFrameEncode> frame_encode;
  ComPtr<IPropertyBag2> properties;
  if (FAILED(encoder->CreateNewFrame(&frame_encode, &properties)) ||
      FAILED(frame_encode->Initialize(properties.Get())) ||
      FAILED(frame_encode->WriteSource(frame.Get(), nullptr)) ||
      FAILED(frame_encode->Commit()) || FAILED(encoder->Commit())) {
    return false;
  }
  STATSTG stat{};
  if (FAILED(stream->Stat(&stat, STATFLAG_NONAME))) {
    return false;
  }
  const ULONG size = stat.cbSize.LowPart;
  if (size == 0) {
    return false;
  }
  LARGE_INTEGER begin{};
  if (FAILED(stream->Seek(begin, STREAM_SEEK_SET, nullptr))) {
    return false;
  }
  out->resize(size);
  ULONG read = 0;
  if (FAILED(stream->Read(out->data(), size, &read)) || read != size) {
    out->clear();
    return false;
  }
  return true;
}

std::vector<std::string> ReadClipboardFilesOrImage(const std::wstring& dir) {
  std::vector<std::string> paths;
  if (!OpenClipboard(nullptr)) {
    return paths;
  }

  // 1. Prefer copied file list (CF_HDROP) from Explorer.
  if (IsClipboardFormatAvailable(CF_HDROP)) {
    HANDLE handle = GetClipboardData(CF_HDROP);
    if (handle != nullptr) {
      HDROP drop = static_cast<HDROP>(handle);
      const UINT count = DragQueryFileW(drop, 0xFFFFFFFF, nullptr, 0);
      for (UINT i = 0; i < count; ++i) {
        const UINT len = DragQueryFileW(drop, i, nullptr, 0);
        if (len == 0) {
          continue;
        }
        std::wstring buf(static_cast<size_t>(len) + 1, L'\0');
        const UINT written = DragQueryFileW(drop, i, buf.data(), len + 1);
        if (written > 0) {
          buf.resize(written);
          const DWORD attrs = GetFileAttributesW(buf.c_str());
          if (attrs != INVALID_FILE_ATTRIBUTES) {
            paths.push_back(WideToUtf8(buf));
          }
        }
      }
    }
    CloseClipboard();
    return paths;
  }

  // 2. Fall back to bitmap screenshot (CF_BITMAP) encoded as PNG.
  if (IsClipboardFormatAvailable(CF_BITMAP) && !dir.empty()) {
    HBITMAP bitmap = static_cast<HBITMAP>(GetClipboardData(CF_BITMAP));
    if (bitmap != nullptr) {
      CoInitializeEx(nullptr, COINIT_APARTMENTTHREADED);
      std::vector<uint8_t> png;
      if (EncodeBitmapToPng(bitmap, &png) && !png.empty()) {
        CreateDirectoryW(dir.c_str(), nullptr);
        const auto ms = std::chrono::duration_cast<std::chrono::milliseconds>(
                            std::chrono::system_clock::now().time_since_epoch())
                            .count();
        std::wstring file_path = dir;
        if (!file_path.empty() && file_path.back() != L'\\' &&
            file_path.back() != L'/') {
          file_path.push_back(L'\\');
        }
        file_path += L"clipboard_" + std::to_wstring(ms) + L".png";
        std::ofstream ofs(file_path, std::ios::binary | std::ios::trunc);
        if (ofs.good()) {
          ofs.write(reinterpret_cast<const char*>(png.data()),
                    static_cast<std::streamsize>(png.size()));
          ofs.close();
          if (ofs.good()) {
            paths.push_back(WideToUtf8(file_path));
          }
        }
      }
    }
  }

  CloseClipboard();
  return paths;
}

std::unique_ptr<flutter::MethodChannel<flutter::EncodableValue>> g_clip_channel;

}  // namespace

void RegisterClipboardChannel(flutter::BinaryMessenger* messenger) {
  if (g_clip_channel) {
    return;
  }
  g_clip_channel =
      std::make_unique<flutter::MethodChannel<flutter::EncodableValue>>(
          messenger, "lanlink/clipboard",
          &flutter::StandardMethodCodec::GetInstance());

  g_clip_channel->SetMethodCallHandler(
      [](const flutter::MethodCall<flutter::EncodableValue>& call,
         std::unique_ptr<flutter::MethodResult<flutter::EncodableValue>>
             result) {
        if (call.method_name() != "readFilesOrImage") {
          result->NotImplemented();
          return;
        }
        std::wstring temp_dir;
        if (const auto* args =
                std::get_if<flutter::EncodableMap>(call.arguments())) {
          const auto it = args->find(flutter::EncodableValue("tempDir"));
          if (it != args->end()) {
            if (const auto* s = std::get_if<std::string>(&it->second)) {
              temp_dir = Utf8ToWide(*s);
            }
          }
        }
        const std::vector<std::string> paths =
            ReadClipboardFilesOrImage(temp_dir);
        flutter::EncodableList list;
        list.reserve(paths.size());
        for (const std::string& p : paths) {
          list.emplace_back(p);
        }
        result->Success(flutter::EncodableValue(list));
      });
}
