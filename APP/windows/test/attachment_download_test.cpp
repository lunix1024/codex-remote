#include "attachment_download.h"

#include <flutter/method_result_functions.h>

#include <chrono>
#include <cstdlib>
#include <filesystem>
#include <fstream>
#include <future>
#include <iostream>
#include <iterator>
#include <vector>

namespace {
namespace fs = std::filesystem;
using Value = flutter::EncodableValue;
using Args = flutter::EncodableMap;
using Bytes = std::vector<uint8_t>;

// 发布构建会禁用 assert，测试需要在任何构建模式中都报告失败。
void Check(bool ok, const char* message) {
  if (!ok) {
    std::cerr << message << std::endl;
    std::exit(EXIT_FAILURE);
  }
}

// 自动化环境没有交互式桌面。只替换系统对话框的选址结果，后续的原生缓存
// 校验、后台复制、落盘、重命名以及失败清理均与正式版走相同的路径。
fs::path destination;
std::wstring suggestion;
HRESULT dialog_result = S_OK;
HRESULT Choose(HWND, const std::wstring& name, std::wstring& path) {
  suggestion = name;
  path = destination.wstring();
  return dialog_result;
}

struct Reply {
  Value value;
  std::string error;
};

// 一部分验证会同步返回，真正写盘时则在 Windows 线程池回调。等待平台回复
// 后才读取文件，避免用固定延时掩盖提前报告成功、未关闭句柄等问题。
Reply Invoke(const flutter::MethodCallHandler<Value>& handler,
             const char* method, Args args = {}) {
  std::promise<Reply> reply;
  auto ready = reply.get_future();
  auto result = std::make_unique<flutter::MethodResultFunctions<>>(
      [&](const Value* value) {
        reply.set_value({value ? *value : Value(), {}});
      },
      [&](const std::string& code, const std::string&, const Value*) {
        reply.set_value({Value(), code});
      },
      [] { Check(false, "未注册的平台方法"); });
  handler(flutter::MethodCall<>(method, std::make_unique<Value>(std::move(args))),
          std::move(result));
  Check(ready.wait_for(std::chrono::seconds(30)) == std::future_status::ready,
        "原生保存回复超时");
  return ready.get();
}

Bytes ReadSaved() {
  std::ifstream file(destination, std::ios::binary);
  Check(file.good(), "保存目标不存在");
  return Bytes(std::istreambuf_iterator<char>(file), {});
}
}  // namespace

int main() {
  // 使用独占的临时目录，测试即使重复运行也不会覆盖用户已有文件。
  const auto folder = fs::temp_directory_path() /
      (L"CodexRemote-另存为-" + std::to_wstring(GetCurrentProcessId()));
  Check(fs::create_directory(folder), "无法创建测试目录");
  destination = folder / L"需求 说明.pdf";
  const auto handler = MakeDownloadHandler(nullptr, Choose);
  const auto created = Invoke(handler, "createDownload");
  Check(created.error.empty() && std::holds_alternative<std::string>(created.value),
        "原生下载缓存创建失败");
  const auto path = fs::u8path(std::get<std::string>(created.value));
  const Args cache{{Value("path"), created.value}};
  Args file = cache;
  file.emplace(Value("name"), Value("需求 说明.pdf"));
  // 覆盖多次 64 KiB 复制及尾部不足一个缓冲区的情况，并模拟 Dart 写入缓存。
  Bytes original(20 * 1024 * 1024 + 37, 0x5A);
  original.front() = 0;
  original.back() = 0xFF;
  {
    std::ofstream out(path, std::ios::binary);
    out.write(reinterpret_cast<const char*>(original.data()), original.size());
    Check(out.good(), "无法写入已分配的原件缓存");
  }

  // 跨窗口传递的缓存路径必须被拒绝，清理请求也不能删除其他窗口的缓存。
  const auto other = MakeDownloadHandler(nullptr, Choose);
  Check(Invoke(other, "save", file).error == "INVALID_FILE" && suggestion.empty(),
        "错误接受了其他窗口的缓存");
  Invoke(other, "releaseDownload", cache);
  Check(fs::exists(path), "删除了其他窗口的缓存");
  dialog_result = HRESULT_FROM_WIN32(ERROR_CANCELLED);
  Check(Invoke(handler, "save", file).value == Value(false) &&
            !fs::exists(destination) && suggestion == L"需求 说明.pdf",
        "取消不应写盘，中文建议名应保持完整");
  dialog_result = S_OK;
  Check(Invoke(handler, "save", file).value == Value(true) &&
            ReadSaved() == original, "分块写入改变了原始内容");
  Invoke(handler, "releaseDownload", cache);
  Check(!fs::exists(path) && Invoke(handler, "save", file).error == "INVALID_FILE",
        "释放后仍允许读取原件");

  // 目标文件被占用时应保留旧内容，清理临时文件；解锁重试后只保留新原件。
  const Bytes image{0x89, 0x50, 0x00, 0xFF};
  const Args memory{{Value("name"), Value("CON.png")}, {Value("bytes"), Value(image)}};
  const HANDLE lock = CreateFileW(destination.c_str(), GENERIC_READ, 0, nullptr,
                                  OPEN_EXISTING, FILE_ATTRIBUTE_NORMAL, nullptr);
  Check(lock != INVALID_HANDLE_VALUE, "无法锁定测试目标");
  const auto failed = Invoke(handler, "save", memory);
  CloseHandle(lock);
  Check(failed.error == "SAVE_FAILED" && ReadSaved() == original,
        "保存失败破坏了原有文件");
  Check(Invoke(handler, "save", memory).value == Value(true) &&
            suggestion == L"_CON.png" && ReadSaved() == image,
        "保留名称处理或内联字节覆盖失败");
  Check(fs::remove(destination) && fs::is_empty(folder) && fs::remove(folder),
        "保存目录残留临时文件");
  std::cout << "Windows attachment download checks passed." << std::endl;
  return EXIT_SUCCESS;
}
