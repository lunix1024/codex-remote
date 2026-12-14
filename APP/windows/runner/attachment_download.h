#pragma once

#include <flutter/encodable_value.h>
#include <flutter/method_channel.h>
#include <windows.h>

#include <string>

// 保存位置只能来自系统对话框。测试可以替换这个边界，复用实际的缓存和写盘流程。
using SaveDialog = HRESULT (*)(HWND owner, const std::wstring& name,
                               std::wstring& destination);

// 每个 Flutter 窗口单独管理下载缓存，不允许其他窗口按路径访问或清理这些文件。
flutter::MethodCallHandler<flutter::EncodableValue> MakeDownloadHandler(
    HWND owner, SaveDialog dialog = nullptr);
