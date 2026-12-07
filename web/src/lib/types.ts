/** 后端协议允许扩展工具字段；明确公共页面状态，扩展负载由对应渲染器安全展示。 */
export type RecordData = Record<string, any>;
export interface Project extends RecordData { id: string; name: string; path?: string }
export interface Thread extends RecordData { id: string; title?: string; preview?: string; status?: any; capabilities?: Record<string, boolean> }
export interface Turn extends RecordData { id: string; items?: RecordData[]; status?: string }
/** 单轮详情的独立读取状态，避免将摘要和已分页的完整历史混成同一个数组。 */
export interface TurnHistory { items: RecordData[]; loaded: boolean; loading: boolean; nextCursor: string | null; error: string }
/** 缓存范围仅限当前选中会话；工具正文不混入首屏时间线或持久化草稿。 */
export interface ItemDetail { item?: RecordData; loaded: boolean; loading: boolean; error: string }
export interface RequestItem extends RecordData { id: string; threadId: string; method: string; params: RecordData; status?: string }
export interface Operation extends RecordData { id: string; kind: string; threadId?: string; text?: string }
export interface Notice { message: string; kind: 'info' | 'error'; operationId?: string; canRelease?: boolean }
export interface WorkbenchState {
  phase: 'loading' | 'login' | 'ready'; loginBusy: boolean; loginError: string;
  status: RecordData; streamConnected: boolean;
  projects: Project[]; threads: Thread[]; selected: Thread | null; turns: Turn[]; requests: RequestItem[];
  projectId: string; search: string; archived: boolean; threadCursor: string | null; turnCursor: string | null;
  loadingThreads: boolean; loadingDetail: boolean; loadingOlder: boolean; detailError: string;
  draft: string; sending: boolean; stopping: boolean; operations: Operation[]; notice: Notice | null;
  newDialogOpen: boolean; newProjectId: string; newError: string; creating: boolean; sidebarOpen: boolean;
  sessionOptions: RecordData; newSettings: RecordData; loadingOptions: boolean;
  attachments?: import('./outgoing-attachments').OutgoingAttachment[];
  turnHistory?: Record<string, TurnHistory>;
  itemDetails?: Record<string, ItemDetail>;
  upload?: { threadId: string; label: string } | null;
}
