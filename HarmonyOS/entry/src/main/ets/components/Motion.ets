// 所有全屏入口共用定时淡入淡出，避免根据窗口宽度猜测真机的物理对角线。
// 即使在大平板、折叠屏或分屏中也覆盖 300 ms 下限，额外给首尾帧留出余量。
// 使用系统缓动曲线。物理弹簧的实际时长取决于阻尼，无法用 duration 保证下限。
export function pageFade(): TransitionEffect {
  // 挂在发生插入 / 移除的页面上，不给工作台数据更新套全局动画。
  // 只改变合成透明度，键盘、滚动锚点和流式文字不会跟着做位移动画。
  // 旧字先淡出，新字后显现。两边都用对称的缓入缓出会让大段正文
  // 在中间帧以相同的半透明度重叠。分别设置曲线，不用定时器延迟交互。
  const duration = 320;
  return TransitionEffect.asymmetric(
    TransitionEffect.opacity(0).animation({ duration: duration, curve: Curve.EaseIn }),
    TransitionEffect.opacity(0).animation({ duration: duration, curve: Curve.EaseOut })
  );
}
