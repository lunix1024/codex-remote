# 界面设计来源

Codex Remote 的雾蓝主题、间距阶梯、连续圆角层级及动效节奏参考了 dsh-Go 中标注 MIT 的 PiPilot 主题规范。参考版本为 dsh-Go 提交 `f990e06943f21288b2527e2ce1895068e2ac4ac4`，相关文件为 `app/lib/ui/theme/shapes.dart`、`typography.dart` 和 `motion.dart`。

聊天主屏进一步参考该版本中同样标注 MIT 的 `app/lib/ui/chat/chat_header.dart` 与 `composer.dart` 的悬浮胶囊布局、44dp 顶栏按钮和 28dp 输入区圆角。顶栏测量、消息覆盖区、尺寸回报与按压反馈由本项目重新实现，业务继续使用现有 Workbench。

- PiPilot：https://github.com/CikeSeven/pi_pilot
- dsh-Go：https://github.com/ccch1mneyyy/dsh-Go
- Copyright (c) 2026 CikeSeven

本项目按自己的 Workbench、通信协议和 Flutter 控件重新组织界面；未引入 dsh-Go 的运行时、品牌标志、鲸鱼、鲸娘或桌宠素材。字体使用系统字体和系统等宽回退。

## MIT License

Copyright (c) 2026 CikeSeven

Permission is hereby granted, free of charge, to any person obtaining a copy
of this software and associated documentation files (the "Software"), to deal
in the Software without restriction, including without limitation the rights
to use, copy, modify, merge, publish, distribute, sublicense, and/or sell
copies of the Software, and to permit persons to whom the Software is
furnished to do so, subject to the following conditions:

The above copyright notice and this permission notice shall be included in all
copies or substantial portions of the Software.

THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR
IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY,
FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT. IN NO EVENT SHALL THE
AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER
LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING FROM,
OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS IN THE
SOFTWARE.
