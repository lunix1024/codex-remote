#pragma once

#include <flutter/binary_messenger.h>
#include <windows.h>

void RegisterAttachmentPicker(flutter::BinaryMessenger* messenger, HWND owner);
