import { common } from '@kit.AbilityKit';
import { preferences } from '@kit.ArkData';
import { util } from '@kit.ArkTS';

// 单独维护同意状态。启动阶段只读安装包里的政策和这一个本地偏好文件，
// 不打开主机数据库，不读取凭据，也不依赖网络或某个主机是否在线。
export class PrivacyConsent {
  policy: string = '';
  private store?: preferences.Preferences;

  async load(context: common.UIAbilityContext): Promise<boolean> {
    this.policy = '';
    this.store = undefined;
    const bytes = await context.resourceManager.getRawFileContent('privacy.md');
    // 商店网页和应用读取同一个源文件。原生阅读页自行绘制标题，移除 Markdown 标题前缀。
    const text = util.TextDecoder.create('utf-8', { fatal: true }).decodeToString(bytes)
      .replace(new RegExp('^#{1,2} ', 'gm'), '').trim();
    if (!text) throw new Error('缺少随包隐私政策');
    const store = await preferences.getPreferences(context, { name: 'privacy' });
    // 按政策全文判断，而非应用版本。文案或运营者变动需要重新告知，
    // 纯功能升级且政策相同时，无须让用户每次重新确认。
    const saved = store.getSync('acceptedPolicy', '');
    this.store = store;
    this.policy = text;
    return saved === text;
  }

  async setAccepted(value: boolean): Promise<void> {
    const store = this.store;
    if (!store || !this.policy) throw new Error('尚未加载隐私政策');
    if (value) store.putSync('acceptedPolicy', this.policy);
    else store.deleteSync('acceptedPolicy');
    try {
      await store.flush();
    } catch (_) {
      // putSync 会先更新进程内缓存。写盘失败后清除未确认的同意，
      // 避免用户刚刚点击重试或页面重建时，误用没有保存成功的记录。
      store.deleteSync('acceptedPolicy');
      throw new Error('无法保存隐私选择');
    }
  }
}
