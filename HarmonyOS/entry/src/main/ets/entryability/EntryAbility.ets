import { UIAbility, Configuration, ConfigurationConstant } from '@kit.AbilityKit';
import { KeyboardAvoidMode, window } from '@kit.ArkUI';

// 保留系统安全区域，避免状态栏挤压标题。主题与系统配置分别保存，切回“跟随系统”
// 时可直接使用最新亮度。页面统一处理前后台和网络重连，窗口只负责初始化。
export default class EntryAbility extends UIAbility {
  onWindowStageCreate(stage: window.WindowStage): void {
    this.onConfigurationUpdate(this.context.config);
    stage.loadContent('pages/Index', (error) => {
      if (error.code) {
        console.error('加载会话界面失败，错误码 ' + error.code.toString());
        return;
      }
      // 键盘缩小可用高度，让输入框跟随键盘顶端，标题与返回操作留在屏内。
      // 若窗口已在异步加载期间销毁，交给下次 onWindowStageCreate 重新配置。
      try {
        stage.getMainWindowSync().getUIContext().setKeyboardAvoidMode(KeyboardAvoidMode.RESIZE);
      } catch (_) {
        console.warn('当前窗口无法设置键盘避让方式。');
      }
    });
  }

  // 系统选择器和分屏可能只改变 Ability 的生命周期。与页面自身的 show/hide
  // 合并判断，确保隐私会话在应用失去前台时及时释放，恢复时只触发一轮重连。
  onForeground(): void { AppStorage.setOrCreate('remoteForeground', true); }
  onBackground(): void { AppStorage.setOrCreate('remoteForeground', false); }

  onConfigurationUpdate(config: Configuration): void {
    AppStorage.setOrCreate('systemDark', config.colorMode === ConfigurationConstant.ColorMode.COLOR_MODE_DARK);
  }
}
