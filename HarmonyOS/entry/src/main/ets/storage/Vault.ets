import { BusinessError } from '@kit.BasicServicesKit';
import { asset } from '@kit.AssetStoreKit';
import { relationalStore, preferences } from '@kit.ArkData';
import { common } from '@kit.AbilityKit';
import { util } from '@kit.ArkTS';
import { Row, str } from '../network/Protocol';

// 主机别名使用随机编号；Token 仅进入系统关键资产，普通偏好甚至不包含连接链接。
// 每台主机单独存放，某一台口令更换或失效不会清除其它主机。
export class Vault {
  private db?: relationalStore.RdbStore;
  private config?: preferences.Preferences;
  private queue: Promise<void> = Promise.resolve();

  // 统一排队，确保注销、重新登录、资产清理以及磁盘写入都按调用次序执行。例如旧主机
  // 401 后删除口令，即便用户随即更新了同一主机的口令，延迟的删除也不能抹掉新值。
  // 调用者仍然收到原始异常，只有内部队列吞掉异常，保证后续任务有机会继续执行。
  private enqueue<T>(work: () => Promise<T>): Promise<T> {
    const next = this.queue.then(work);
    this.queue = next.then(() => {}, () => {});
    return next;
  }

  async open(context: common.UIAbilityContext): Promise<void> {
    try {
      this.config = await preferences.getPreferences(context, { name: 'remote' });
      // 主机列表、草稿与待确认操作可能包含私有项目资料。由系统维护数据库密钥，
      // S3 指定数据安全等级，单独打开 encrypt 才会加密数据库。
      const db = await relationalStore.getRdbStore(context, {
        name: 'workbench.db', securityLevel: relationalStore.SecurityLevel.S3, encrypt: true
      });
      await db.executeSql('CREATE TABLE IF NOT EXISTS records (scope TEXT, name TEXT, value TEXT NOT NULL, PRIMARY KEY(scope, name))');
      this.db = db;
    } catch (_) {
      // 该库保存未确认操作，打开失败时不能切换成空白内存库。
      throw new Error('无法打开本机记录，请检查存储空间。');
    }
  }

  setting(name: string): string {
    try {
      const value = this.config?.getSync(name, '');
      return typeof value === 'string' ? value : '';
    } catch (_) {
      return '';
    }
  }

  async configure(name: string, value: string): Promise<void> {
    return this.enqueue<void>(async () => {
      if (!this.config) throw new Error('无法访问本地设置');
      this.config.putSync(name, value);
      await this.config.flush();
    });
  }

  // 读取时等待之前排队的草稿写入。所有 SQL 均使用参数绑定，路径和主机名里的特殊字符不会拼入 SQL。
  async read(scope: string, name: string): Promise<Row> {
    return this.enqueue<Row>(async (): Promise<Row> => {
      if (!this.db) throw new Error('本地记录尚未打开');
      const result = await this.db.querySql('SELECT value FROM records WHERE scope=? AND name=?', [scope, name]);
      try {
        if (!result.goToFirstRow()) return {};
        const record = JSON.parse(result.getString(0)) as Row;
        // “读取失败”和“没有待确认记录”必须分开。损坏的台账不能被当作新建空台账覆盖。
        if (!record || typeof record !== 'object' || Array.isArray(record)) throw new Error('本地记录格式错误');
        return record;
      } finally {
        result.close();
      }
    });
  }

  // 保存调用时的快照，防止异步任务执行前界面切换到另一会话。写失败必须告知调用者，
  // 特别是 operationId 尚未持久化时绝不能发请求；失败的任务也不能阻塞下一次保存。
  write(scope: string, name: string, data: Row): Promise<void> {
    const payload = JSON.stringify(data);
    return this.enqueue<void>(async () => {
      if (!this.db) throw new Error('本地记录尚未打开');
      await this.db.executeSql('INSERT OR REPLACE INTO records(scope,name,value) VALUES(?,?,?)', [scope, name, payload]);
    });
  }

  private key(id: string): asset.AssetMap {
    if (!id) throw new Error('主机编号无效');
    const key: asset.AssetMap = new Map();
    try {
      key.set(asset.Tag.ALIAS, new util.TextEncoder().encodeInto('codex.remote.' + id));
    } catch (_) {
      throw new Error('主机编号无效');
    }
    // API 14 起支持对附属属性加密。增、查、删均须指定相同标记，否则查询会落在未加密组。
    key.set(asset.Tag.REQUIRE_ATTR_ENCRYPTED, true);
    return key;
  }

  async remember(host: Row, token: string): Promise<void> {
    const key = this.key(str(host, 'id'));
    const address = str(host, 'address');
    if (!address || !token || token.length > 512) throw new Error('主机信息无效');
    // 主机以 UTF-16 单元计长，最多 512。直接编码口令，正好适配 ASSET 的 1024 字节上限。
    // 地址随同一份资产加密并受完整性保护，不挤占 SECRET，也不会被编码进资产别名。
    let bytes: Uint8Array | undefined = undefined;
    try {
      bytes = util.TextEncoder.create('utf-16le').encodeInto(token);
      key.set(asset.Tag.DATA_LABEL_CRITICAL_1, new util.TextEncoder().encodeInto(address));
      key.set(asset.Tag.SECRET, bytes);
      key.set(asset.Tag.CONFLICT_RESOLUTION, asset.ConflictResolution.OVERWRITE);
      await this.enqueue<void>(() => asset.add(key));
    } catch (_) {
      throw new Error('无法保存主机登录信息');
    } finally {
      bytes?.fill(0);
    }
  }

  async token(host: Row): Promise<string> {
    const key = this.key(str(host, 'id'));
    const address = str(host, 'address');
    if (!address) return '';
    key.set(asset.Tag.RETURN_TYPE, asset.ReturnType.ALL);
    try {
      const records = await this.enqueue<asset.AssetMap[]>(() => asset.query(key));
      if (records.length !== 1) return '';
      const bytes = records[0].get(asset.Tag.SECRET);
      const saved = records[0].get(asset.Tag.DATA_LABEL_CRITICAL_1);
      if (!(bytes instanceof Uint8Array)) return '';
      try {
        if (!(saved instanceof Uint8Array) || util.TextDecoder.create('utf-8').decodeToString(saved) !== address) return '';
        return util.TextDecoder.create('utf-16le', { ignoreBOM: true }).decodeToString(bytes);
      } finally {
        bytes.fill(0);
      }
    } catch (error) {
      if ((error as BusinessError).code === asset.ErrorCode.NOT_FOUND) return '';
      throw new Error('无法读取保存的口令');
    }
  }

  async forget(host: Row): Promise<void> {
    try {
      const key = this.key(str(host, 'id'));
      await this.enqueue<void>(() => asset.remove(key));
    } catch (error) {
      // 系统在重置密钥或删除资产后会返回“未找到”，与用户想要的最终状态一致。
      if ((error as BusinessError).code !== asset.ErrorCode.NOT_FOUND) throw new Error('无法删除保存的口令');
    }
  }
}
