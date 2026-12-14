#include "attachment_download.h"

#include <shlobj.h>
#include <wrl/client.h>

#include <algorithm>
#include <array>
#include <map>
#include <memory>
#include <vector>

#include "utils.h"

namespace {
using flutter::EncodableMap;
using flutter::EncodableValue;
using Microsoft::WRL::ComPtr;
using Reply = std::unique_ptr<flutter::MethodResult<EncodableValue>>;
using Bytes = std::vector<uint8_t>;

// 文件句柄在取消、失败或提前退出时也必须关闭。Win32 的失败值不是空指针，
// 在接收句柄时统一转换，后面只需要检查智能指针本身。
using File = std::unique_ptr<void, decltype(&CloseHandle)>;
File TakeFile(HANDLE handle) {
  return File(handle == INVALID_HANDLE_VALUE ? nullptr : handle, CloseHandle);
}

std::wstring RandomId() {
  GUID id;
  wchar_t text[40];
  if (FAILED(CoCreateGuid(&id)) || !StringFromGUID2(id, text, 40)) return {};
  return text;
}

// 每个窗口拥有独立的随机临时目录。只接受本窗口实际发出去的路径，并一直保留
// 零访问权限的文件句柄，这样 Dart 可以自行打开、写入、关闭或在网络错误时删除。
// 保存和清理通过句柄重新打开原始文件，避免将外部传入的任意路径当成源文件。
class DownloadCache {
 public:
  ~DownloadCache() {
    while (!files_.empty()) Release(files_.begin()->first);
    if (!folder_.empty()) RemoveDirectoryW(folder_.c_str());
  }

  std::string Create() {
    if (folder_.empty()) {
      wchar_t temp[MAX_PATH + 1];
      const DWORD length = GetTempPathW(MAX_PATH + 1, temp);
      const auto id = RandomId();
      if (!length || length > MAX_PATH || id.empty()) return {};
      const auto folder = std::wstring(temp) + L"CodexRemote-" + id;
      if (!CreateDirectoryW(folder.c_str(), nullptr)) return {};
      folder_ = folder;
    }
    const auto id = RandomId();
    if (id.empty()) return {};
    const auto path = folder_ + L"\\" + id + L".part";
    const auto key = Utf8FromUtf16(path.c_str());
    if (key.empty()) return {};
    auto file = TakeFile(CreateFileW(path.c_str(), 0, kShare, nullptr, CREATE_NEW,
                                     FILE_ATTRIBUTE_NORMAL, nullptr));
    if (!file) return {};
    files_.emplace(key, std::move(file));
    return key;
  }

  File Open(const std::string& path) const {
    const auto it = files_.find(path);
    if (it == files_.end()) return TakeFile(nullptr);
    // 允许清理端提前标记删除。Windows 只会在所有读取句柄关闭后删除文件，
    // 已经开始的复制仍能读到完整内容，不会再接受其他写入。
    return TakeFile(ReOpenFile(it->second.get(), GENERIC_READ,
                               FILE_SHARE_READ | FILE_SHARE_DELETE,
                               FILE_FLAG_SEQUENTIAL_SCAN));
  }

  void Release(const std::string& path) {
    const auto it = files_.find(path);
    if (it == files_.end()) return;
    // 正常流程在保存结束后释放；若 Dart 已主动删除，直接关闭最后持有的句柄。
    // 即使提前收到了清理请求，也不按名称删除可能已经被替换的文件。
    TakeFile(ReOpenFile(it->second.get(), DELETE, kShare,
                        FILE_FLAG_DELETE_ON_CLOSE));
    files_.erase(it);
  }

 private:
  static constexpr DWORD kShare =
      FILE_SHARE_READ | FILE_SHARE_WRITE | FILE_SHARE_DELETE;
  std::wstring folder_;
  std::map<std::string, File> files_;
};

// 文件名可能来自远端 Markdown 或 URL，只能作为建议名称，不能指定保存目录。
// 使用显式的 UTF-8 解码，保留中文与补充平面字符，并拒绝控制字符和路径分隔符。
std::wstring SuggestedName(const std::string& value) {
  if (value.empty() || value.size() > 1024 ||
      value.find_first_of("\\/:*?\"<>|") != std::string::npos ||
      std::any_of(value.begin(), value.end(), [](unsigned char c) {
        return c < 32 || c == 127;
      })) {
    return {};
  }
  std::wstring name(value.size(), L'\0');
  const int size = static_cast<int>(value.size());
  const int count = MultiByteToWideChar(CP_UTF8, MB_ERR_INVALID_CHARS,
                                        value.data(), size, name.data(), size);
  name.resize(count);
  name.erase(name.find_last_not_of(L" .") + 1);
  // Windows 即使带扩展名也会将这些名称当作设备名，添加前缀后保留原始扩展名。
  const auto stem = name.substr(0, name.find(L'.'));
  if (!_wcsicmp(stem.c_str(), L"CON") || !_wcsicmp(stem.c_str(), L"PRN") ||
      !_wcsicmp(stem.c_str(), L"AUX") || !_wcsicmp(stem.c_str(), L"NUL") ||
      (stem.size() == 4 && stem[3] >= L'0' && stem[3] <= L'9' &&
       (!_wcsnicmp(stem.c_str(), L"COM", 3) ||
        !_wcsnicmp(stem.c_str(), L"LPT", 3)))) {
    name.insert(0, L"_");
  }
  return name;
}

HRESULT ShowSaveDialog(HWND owner, const std::wstring& name,
                       std::wstring& destination) {
  ComPtr<IFileSaveDialog> dialog;
  HRESULT hr = CoCreateInstance(CLSID_FileSaveDialog, nullptr,
                                CLSCTX_INPROC_SERVER, IID_PPV_ARGS(&dialog));
  if (FAILED(hr)) return hr;
  FILEOPENDIALOGOPTIONS options;
  hr = dialog->GetOptions(&options);
  if (FAILED(hr)) return hr;
  // 覆盖确认交给系统对话框，取消时不创建目标文件，也不改变进程的工作目录。
  hr = dialog->SetOptions(options | FOS_FORCEFILESYSTEM | FOS_PATHMUSTEXIST |
                          FOS_OVERWRITEPROMPT | FOS_NOCHANGEDIR |
                          FOS_DONTADDTORECENT | FOS_NODEREFERENCELINKS);
  if (FAILED(hr)) return hr;
  hr = dialog->SetFileName(name.c_str());
  if (FAILED(hr)) return hr;
  const auto dot = name.rfind(L'.');
  if (dot != std::wstring::npos && dot > 0) {
    hr = dialog->SetDefaultExtension(name.c_str() + dot + 1);
    if (FAILED(hr)) return hr;
  }
  hr = dialog->Show(owner);
  if (FAILED(hr)) return hr;
  ComPtr<IShellItem> item;
  hr = dialog->GetResult(&item);
  if (FAILED(hr)) return hr;
  PWSTR path = nullptr;
  hr = item->GetDisplayName(SIGDN_FILESYSPATH, &path);
  if (FAILED(hr)) return hr;
  destination = path;
  CoTaskMemFree(path);
  return S_OK;
}

// 任务独占读取句柄或内联图片副本，不跨线程访问窗口、Dart 入参或缓存表。
// 平台通道的 BinaryReply 持有带锁的信使引用，允许从工作线程回复；引擎退出后
// Flutter 会丢弃迟到的回复，后台写盘不需要向可能已经销毁的 HWND 发送消息。
struct SaveJob {
  // 保存期间用户可能关闭整个窗口。这个引用只负责延长缓存生命周期，线程池
  // 不操作缓存表；声明在 source 前面，保证先关闭读取句柄，再清理文件及目录。
  std::shared_ptr<DownloadCache> cache_lifetime;
  File source = TakeFile(nullptr);
  Bytes bytes;
  std::wstring destination;
  bool overwrite = false;
  Reply reply;

  static bool Write(HANDLE output, const uint8_t* data, size_t size) {
    while (size) {
      const auto chunk = static_cast<DWORD>(std::min<size_t>(size, 65536));
      DWORD written = 0;
      if (!WriteFile(output, data, chunk, &written, nullptr) || !written) {
        return false;
      }
      data += written;
      size -= written;
    }
    return true;
  }

  bool Copy(HANDLE output) const {
    if (!source) return Write(output, bytes.data(), bytes.size());
    // 主机附件已经由 Dart 下载到缓存，大文件始终只占用固定大小的复制缓冲区。
    std::array<uint8_t, 65536> buffer;
    DWORD count = 0;
    while (ReadFile(source.get(), buffer.data(),
                    static_cast<DWORD>(buffer.size()), &count, nullptr)) {
      if (!count) return true;
      if (!Write(output, buffer.data(), count)) return false;
    }
    return false;
  }

  bool Save() const {
    // 先写入目标目录中的随机文件，再在同一卷内重命名。磁盘满、权限不足或
    // 目标被占用时只清理这次新建的文件，不会截断已有内容或留下半个目标文件。
    const auto separator = destination.find_last_of(L"\\/");
    const auto id = RandomId();
    if (separator == std::wstring::npos || id.empty()) return false;
    const auto stage = destination.substr(0, separator + 1) + id + L".part";
    auto output = TakeFile(CreateFileW(stage.c_str(), GENERIC_WRITE, 0, nullptr,
                                        CREATE_NEW, FILE_ATTRIBUTE_NORMAL, nullptr));
    if (!output) return false;
    const bool complete = Copy(output.get()) && FlushFileBuffers(output.get());
    output.reset();
    if (complete && MoveFileExW(stage.c_str(), destination.c_str(),
                                overwrite ? MOVEFILE_REPLACE_EXISTING : 0)) {
      return true;
    }
    DeleteFileW(stage.c_str());
    return false;
  }

  static void CALLBACK Run(PTP_CALLBACK_INSTANCE, void* context) {
    std::unique_ptr<SaveJob> job(static_cast<SaveJob*>(context));
    const bool saved = job->Save();
    // 先关闭读取句柄再通知 Dart，使 finally 中的 releaseDownload 能立即删除缓存。
    job->source.reset();
    if (saved) {
      job->reply->Success(EncodableValue(true));
    } else {
      job->reply->Error("SAVE_FAILED", "文件保存失败，请更换保存位置或检查磁盘空间。");
    }
  }
};

const EncodableValue* Argument(const EncodableMap* args, const char* key) {
  if (!args) return nullptr;
  const auto it = args->find(EncodableValue(key));
  return it == args->end() ? nullptr : &it->second;
}
}  // namespace

flutter::MethodCallHandler<EncodableValue> MakeDownloadHandler(HWND owner,
                                                              SaveDialog dialog) {
  if (!dialog) dialog = ShowSaveDialog;
  auto cache = std::make_shared<DownloadCache>();
  return [owner, dialog, cache](const auto& call, Reply reply) {
    if (call.method_name() == "createDownload") {
      const auto path = cache->Create();
      if (path.empty()) {
        reply->Error("CACHE_FAILED", "无法创建下载缓存，请检查临时目录。");
      } else {
        reply->Success(EncodableValue(path));
      }
      return;
    }
    const auto* args = std::get_if<EncodableMap>(call.arguments());
    const auto* path = std::get_if<std::string>(Argument(args, "path"));
    if (call.method_name() == "releaseDownload") {
      if (path) cache->Release(*path);
      reply->Success();
      return;
    }
    if (call.method_name() != "save") {
      reply->NotImplemented();
      return;
    }

    // 与安卓端保持相同协议。文件缓存和内联字节必须且只能提供一个。
    const auto* raw_name = std::get_if<std::string>(Argument(args, "name"));
    const auto name = raw_name ? SuggestedName(*raw_name) : std::wstring();
    const auto* bytes = std::get_if<Bytes>(Argument(args, "bytes"));
    if (name.empty() || (!path && !bytes) ||
        (Argument(args, "path") && Argument(args, "bytes"))) {
      reply->Error("INVALID_FILE", "附件内容或文件名无效。");
      return;
    }
    auto job = std::make_unique<SaveJob>();
    if (path) {
      job->cache_lifetime = cache;
      job->source = cache->Open(*path);
      if (!job->source) {
        reply->Error("INVALID_FILE", "下载缓存不可用，请重新下载。");
        return;
      }
    }
    const auto hr = dialog(owner, name, job->destination);
    if (hr == HRESULT_FROM_WIN32(ERROR_CANCELLED)) {
      job->source.reset();
      reply->Success(EncodableValue(false));
      return;
    }
    if (FAILED(hr) || job->destination.empty()) {
      job->source.reset();
      reply->Error("SAVE_UNAVAILABLE", "无法打开系统保存对话框，请重试。");
      return;
    }
    // 对话框未提示覆盖的新文件，后台传输期间若出现同名目标也不能将其覆盖。
    job->overwrite =
        GetFileAttributesW(job->destination.c_str()) != INVALID_FILE_ATTRIBUTES;
    if (bytes) job->bytes = *bytes;
    job->reply = std::move(reply);
    auto* pending = job.release();
    if (!TrySubmitThreadpoolCallback(SaveJob::Run, pending, nullptr)) {
      job.reset(pending);
      job->source.reset();
      job->reply->Error("SAVE_FAILED", "无法启动保存任务，请重试。");
    }
  };
}
