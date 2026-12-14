#include "attachment_picker.h"

#include <flutter/method_channel.h>
#include <flutter/standard_method_codec.h>
#include <shlobj.h>
#include <wrl/client.h>

#include "attachment_download.h"
#include "utils.h"

namespace {
using flutter::EncodableList;
using flutter::EncodableValue;
using Microsoft::WRL::ComPtr;

// Keep one extra path so Dart can report overflow without copying extra files.
constexpr DWORD kPathLimit = 9;

HRESULT PickFiles(HWND owner, EncodableList& paths) {
  ComPtr<IFileOpenDialog> dialog;
  HRESULT hr = CoCreateInstance(CLSID_FileOpenDialog, nullptr, CLSCTX_INPROC_SERVER,
                                IID_PPV_ARGS(&dialog));
  if (FAILED(hr)) return hr;
  FILEOPENDIALOGOPTIONS options;
  hr = dialog->GetOptions(&options);
  if (FAILED(hr)) return hr;
  hr = dialog->SetOptions(options | FOS_FORCEFILESYSTEM | FOS_ALLOWMULTISELECT |
                          FOS_FILEMUSTEXIST | FOS_NOCHANGEDIR | FOS_DONTADDTORECENT);
  if (FAILED(hr)) return hr;
  hr = dialog->Show(owner);
  if (hr == HRESULT_FROM_WIN32(ERROR_CANCELLED)) return S_OK;
  if (FAILED(hr)) return hr;
  ComPtr<IShellItemArray> items;
  hr = dialog->GetResults(&items);
  if (FAILED(hr)) return hr;
  DWORD count = 0;
  hr = items->GetCount(&count);
  if (FAILED(hr)) return hr;
  for (DWORD i = 0; i < count && i < kPathLimit; ++i) {
    ComPtr<IShellItem> item;
    hr = items->GetItemAt(i, &item);
    if (FAILED(hr)) return hr;
    PWSTR path = nullptr;
    hr = item->GetDisplayName(SIGDN_FILESYSPATH, &path);
    if (FAILED(hr)) return hr;
    paths.emplace_back(Utf8FromUtf16(path));
    CoTaskMemFree(path);
  }
  return S_OK;
}

HRESULT ClipboardFiles(HWND owner, EncodableList& paths) {
  // Only Explorer's file list qualifies. Never interpret plain text as a path.
  if (!IsClipboardFormatAvailable(CF_HDROP)) return S_OK;
  if (!OpenClipboard(owner)) return E_FAIL;
  const auto drop = static_cast<HDROP>(GetClipboardData(CF_HDROP));
  HRESULT hr = drop ? S_OK : E_FAIL;
  const UINT count = drop ? DragQueryFileW(drop, 0xFFFFFFFF, nullptr, 0) : 0;
  for (UINT i = 0; i < count && i < kPathLimit; ++i) {
    const UINT length = DragQueryFileW(drop, i, nullptr, 0);
    if (!length || length > 32767) {
      hr = E_FAIL;
      break;
    }
    std::wstring path(length + 1, L'\0');
    if (DragQueryFileW(drop, i, path.data(), length + 1) != length) {
      hr = E_FAIL;
      break;
    }
    paths.emplace_back(Utf8FromUtf16(path.c_str()));
  }
  CloseClipboard();
  return hr;
}
}  // namespace

void RegisterAttachmentPicker(flutter::BinaryMessenger* messenger, HWND owner) {
  flutter::MethodChannel<EncodableValue> channel(
      messenger, "dev.codexremote/attachments",
      &flutter::StandardMethodCodec::GetInstance());
  // 选取、粘贴和另存为共用 Dart 侧的同一个通道，重复注册会覆盖原有处理器。
  auto downloads = MakeDownloadHandler(owner);
  channel.SetMethodCallHandler([owner, downloads](const auto& call, auto result) {
    EncodableList paths;
    HRESULT hr;
    if (call.method_name() == "pickFiles") {
      hr = PickFiles(owner, paths);
    } else if (call.method_name() == "clipboardFiles") {
      hr = ClipboardFiles(owner, paths);
    } else {
      downloads(call, std::move(result));
      return;
    }
    if (FAILED(hr)) {
      result->Error("file_access");
      return;
    }
    result->Success(EncodableValue(std::move(paths)));
  });
}
