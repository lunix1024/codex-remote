//! 每次查看创建一个独立 ConPTY 和 Job。窗口和网络任务只接触结构化快照，
//! 不持有控制台句柄，也不能指定命令行、工作目录或要结束的进程号。
use super::{TerminalInput, COLUMNS, ROWS};
use crate::platform::wide;
use std::{
    ffi::OsString,
    fs::File,
    io::{self, Read, Write},
    mem::{size_of, size_of_val},
    os::windows::{
        ffi::OsStrExt,
        io::{AsRawHandle, FromRawHandle, OwnedHandle},
    },
    process::Command,
    ptr::{null, null_mut},
    sync::{
        mpsc::{self, Receiver, RecvTimeoutError, SyncSender},
        Arc,
    },
    thread,
    time::{Duration, Instant},
};
use windows_sys::Win32::Foundation::{WAIT_OBJECT_0, WAIT_TIMEOUT};
use windows_sys::Win32::System::{
    Console::{ClosePseudoConsole, CreatePseudoConsole, ResizePseudoConsole, COORD, HPCON},
    JobObjects::{
        CreateJobObjectW, JobObjectBasicAccountingInformation, JobObjectExtendedLimitInformation,
        QueryInformationJobObject, SetInformationJobObject, TerminateJobObject,
        JOBOBJECT_BASIC_ACCOUNTING_INFORMATION, JOBOBJECT_EXTENDED_LIMIT_INFORMATION,
        JOB_OBJECT_LIMIT_KILL_ON_JOB_CLOSE,
    },
    Pipes::CreatePipe,
    Threading::{
        CreateProcessW, DeleteProcThreadAttributeList, InitializeProcThreadAttributeList,
        UpdateProcThreadAttribute, WaitForSingleObject, CREATE_UNICODE_ENVIRONMENT,
        EXTENDED_STARTUPINFO_PRESENT, LPPROC_THREAD_ATTRIBUTE_LIST, PROCESS_INFORMATION,
        PROC_THREAD_ATTRIBUTE_JOB_LIST, PROC_THREAD_ATTRIBUTE_PSEUDOCONSOLE, STARTF_USESTDHANDLES,
        STARTUPINFOEXW,
    },
};

struct Console(HPCON);

impl Drop for Console {
    fn drop(&mut self) {
        // SAFETY: 仅接管 CreatePseudoConsole 成功返回的唯一句柄。关闭期间仍有读线程
        // 排空最终重绘，兼容 ClosePseudoConsole 需要等待管道腾出空间的 Windows 版本。
        unsafe { ClosePseudoConsole(self.0) };
    }
}

/// Win32 要求属性列表在 CreateProcessW 返回前地址固定，且释放时仍有底层缓冲区。
struct Attributes(LPPROC_THREAD_ATTRIBUTE_LIST);

impl Drop for Attributes {
    fn drop(&mut self) {
        // SAFETY: 仅在初始化成功后构造，局部变量比下方分配的 storage 更早析构。
        unsafe { DeleteProcThreadAttributeList(self.0) };
    }
}

fn pipe() -> io::Result<(File, File)> {
    let (mut read, mut write) = (null_mut(), null_mut());
    // SAFETY: 匿名同步管道不允许子进程继承，两个新句柄分别且仅交由一个 File 管理。
    unsafe {
        if CreatePipe(&mut read, &mut write, null(), 65536) == 0 {
            return Err(io::Error::last_os_error());
        }
        Ok((File::from_raw_handle(read), File::from_raw_handle(write)))
    }
}

fn job() -> io::Result<OwnedHandle> {
    // SAFETY: Job 无名称、不继承，仅归本次查看所有。初始化失败立即释放。
    unsafe {
        let handle = CreateJobObjectW(null(), null());
        if handle.is_null() {
            return Err(io::Error::last_os_error());
        }
        let job = OwnedHandle::from_raw_handle(handle);
        let mut limits = JOBOBJECT_EXTENDED_LIMIT_INFORMATION::default();
        limits.BasicLimitInformation.LimitFlags = JOB_OBJECT_LIMIT_KILL_ON_JOB_CLOSE;
        if SetInformationJobObject(
            job.as_raw_handle(),
            JobObjectExtendedLimitInformation,
            (&limits as *const JOBOBJECT_EXTENDED_LIMIT_INFORMATION).cast(),
            size_of_val(&limits) as u32,
        ) == 0
        {
            return Err(io::Error::last_os_error());
        }
        Ok(job)
    }
}

/// 不通过 cmd.exe，绝对程序路径单传给 CreateProcessW。只接受驱动写死的简单参数，
/// 聊天文字只走后续输入管道，不能出现在进程参数、环境快照或错误日志中。
fn spawn(cmd: &Command, console: &Console, job: &OwnedHandle) -> io::Result<OwnedHandle> {
    let binary = wide(cmd.get_program());
    let cwd = wide(cmd.get_current_dir().ok_or(io::ErrorKind::InvalidInput)?);
    let mut line = OsString::from("\"");
    line.push(cmd.get_program());
    line.push("\"");
    for arg in cmd.get_args() {
        let arg = arg.to_str().ok_or(io::ErrorKind::InvalidInput)?;
        if arg.is_empty()
            || !arg
                .bytes()
                .all(|c| c.is_ascii_alphanumeric() || b"-_=.".contains(&c))
        {
            return Err(io::ErrorKind::InvalidInput.into());
        }
        line.push(" ");
        line.push(arg);
    }
    let mut line = wide(line);
    // 父层已经清空环境并按白名单逐项添加。每项末尾一个 NUL，整个块再加一个 NUL。
    let mut env = Vec::new();
    for (key, value) in cmd.get_envs() {
        if let Some(value) = value {
            env.extend(key.encode_wide());
            env.push(b'=' as u16);
            env.extend(value.encode_wide());
            env.push(0);
        }
    }
    env.push(0);
    // SAFETY: 先查询所需字节数，再按指针宽度对齐。所有属性值和缓冲区在启动期间存活。
    // 创建时直接绑定 Job，避免先启动再加入期间子进程退出、创建后代或主机崩溃的竞态。
    unsafe {
        let mut bytes = 0;
        InitializeProcThreadAttributeList(null_mut(), 2, 0, &mut bytes);
        if bytes == 0 {
            return Err(io::Error::last_os_error());
        }
        let mut storage = vec![0usize; bytes.div_ceil(size_of::<usize>())];
        let list = storage.as_mut_ptr().cast();
        if InitializeProcThreadAttributeList(list, 2, 0, &mut bytes) == 0 {
            return Err(io::Error::last_os_error());
        }
        let attributes = Attributes(list);
        let jobs = [job.as_raw_handle()];
        if UpdateProcThreadAttribute(
            attributes.0,
            0,
            PROC_THREAD_ATTRIBUTE_PSEUDOCONSOLE as usize,
            console.0 as *const _,
            size_of::<HPCON>(),
            null_mut(),
            null(),
        ) == 0
            || UpdateProcThreadAttribute(
                attributes.0,
                0,
                PROC_THREAD_ATTRIBUTE_JOB_LIST as usize,
                jobs.as_ptr().cast(),
                size_of_val(&jobs),
                null_mut(),
                null(),
            ) == 0
        {
            return Err(io::Error::last_os_error());
        }
        let mut start = STARTUPINFOEXW::default();
        start.StartupInfo.cb = size_of_val(&start) as u32;
        // 显式使用空标准句柄使子进程绑定伪控制台。否则主机输出被重定向时，
        // 系统可能把它沿用到子进程，导致终端内容误入宿主日志。
        start.StartupInfo.dwFlags = STARTF_USESTDHANDLES;
        start.lpAttributeList = attributes.0;
        let mut info = PROCESS_INFORMATION::default();
        if CreateProcessW(
            binary.as_ptr(),
            line.as_mut_ptr(),
            null(),
            null(),
            0,
            EXTENDED_STARTUPINFO_PRESENT | CREATE_UNICODE_ENVIRONMENT,
            env.as_ptr().cast(),
            cwd.as_ptr(),
            &start.StartupInfo,
            &mut info,
        ) == 0
        {
            return Err(io::Error::last_os_error());
        }
        // 只有直接启动的 CLI 能证明本次对话仍在运行。后代可能在它退出后继续
        // 输出，不能依赖控制台 EOF，更不能按可能已被复用的进程号查找。
        drop(OwnedHandle::from_raw_handle(info.hThread));
        Ok(OwnedHandle::from_raw_handle(info.hProcess))
    }
}

fn require_running(root: &OwnedHandle) -> io::Result<()> {
    // SAFETY: 调用方持有有效的进程句柄，零等待只查询退出信号。查询失败也停止输入。
    match unsafe { WaitForSingleObject(root.as_raw_handle(), 0) } {
        WAIT_TIMEOUT => Ok(()),
        WAIT_OBJECT_0 => Err(io::ErrorKind::UnexpectedEof.into()),
        _ => Err(io::Error::last_os_error()),
    }
}

struct ProcessGroup {
    root: Arc<OwnedHandle>,
    job: OwnedHandle,
}

impl Drop for ProcessGroup {
    fn drop(&mut self) {
        // 先终止本次查看的整个 Job，再给 CLI 及其后代释放工作目录和管道的机会。
        // 根进程退出不代表后代也已退出，最多等半秒；异常时仍由最后一个 Job
        // 句柄的 KILL_ON_JOB_CLOSE 兜底。写线程只借用根进程，不延长 Job 生命周期。
        let deadline = Instant::now() + Duration::from_millis(500);
        let mut stats = JOBOBJECT_BASIC_ACCOUNTING_INFORMATION::default();
        // SAFETY: Job 只由本结构持有，查询缓冲区的类型、长度与信息类一致。
        unsafe {
            if TerminateJobObject(self.job.as_raw_handle(), 1) == 0 {
                return;
            }
            while Instant::now() < deadline {
                if QueryInformationJobObject(
                    self.job.as_raw_handle(),
                    JobObjectBasicAccountingInformation,
                    (&mut stats as *mut JOBOBJECT_BASIC_ACCOUNTING_INFORMATION).cast(),
                    size_of_val(&stats) as u32,
                    null_mut(),
                ) == 0
                    || stats.ActiveProcesses == 0
                {
                    break;
                }
                thread::sleep(Duration::from_millis(10));
            }
        }
    }
}

struct WriteRequest {
    bytes: Vec<u8>,
    deadline: Instant,
    valid: Box<dyn FnOnce() -> bool + Send>,
    reply: mpsc::Sender<io::Result<()>>,
}

/// 同步管道需要独立的读写线程。写端一次只受理一笔，并等待实际写完再推进状态机。
/// 如果子进程停止取输入，超时即退出整次查看，不重试可能已经写入的回车。
pub(super) struct Input(SyncSender<WriteRequest>);

impl Input {
    fn start(mut writer: File, root: Arc<OwnedHandle>) -> io::Result<Self> {
        let (sender, requests) = mpsc::sync_channel::<WriteRequest>(1);
        thread::Builder::new()
            .name("dot-input".into())
            .spawn(move || {
                for request in requests {
                    // 入队后可能失焦、登出或被撤销授权。真正写入前才执行许可回调，
                    // 回调本身若等得太久，或 CLI 已退出只剩后代，都不能补写迟到的回车。
                    let result = if Instant::now() >= request.deadline {
                        Err(io::ErrorKind::TimedOut.into())
                    } else if !(request.valid)() {
                        Err(io::ErrorKind::PermissionDenied.into())
                    } else if Instant::now() >= request.deadline {
                        Err(io::ErrorKind::TimedOut.into())
                    } else {
                        require_running(&root).and_then(|()| writer.write_all(&request.bytes))
                    };
                    if request.reply.send(result).is_err() {
                        break;
                    }
                }
            })?;
        Ok(Self(sender))
    }
}

impl TerminalInput for Input {
    fn write_checked(
        &mut self,
        bytes: &[u8],
        valid: impl FnOnce() -> bool + Send + 'static,
    ) -> io::Result<()> {
        // 调度、授权与管道写入共享同一个截止时间，不能在出队时重置计时。
        let deadline = Instant::now() + Duration::from_secs(1);
        let (done, result) = mpsc::channel();
        self.0
            .try_send(WriteRequest {
                bytes: bytes.to_vec(),
                deadline,
                valid: Box::new(valid),
                reply: done,
            })
            .map_err(|_| io::ErrorKind::BrokenPipe)?;
        result
            .recv_timeout(deadline.saturating_duration_since(Instant::now()))
            .map_err(|error| match error {
                RecvTimeoutError::Timeout => io::ErrorKind::TimedOut,
                RecvTimeoutError::Disconnected => io::ErrorKind::BrokenPipe,
            })?
    }
}

impl Write for Input {
    fn write(&mut self, bytes: &[u8]) -> io::Result<usize> {
        self.write_checked(bytes, || true)?;
        Ok(bytes.len())
    }

    fn flush(&mut self) -> io::Result<()> {
        Ok(())
    }
}

pub(super) struct Pty {
    // 字段按顺序析构。先断开消息队列让读线程转入排空模式，再结束本次 CLI 及其
    // 子进程，最后关闭 ConPTY。不会结束桌面 App、原有代码会话或其他控制台。
    pub(super) master: Input,
    output: Receiver<Vec<u8>>,
    group: ProcessGroup,
    console: Console,
}

impl Pty {
    pub(super) fn start(cmd: &mut Command) -> io::Result<Self> {
        let (input, writer) = pipe()?;
        let (mut reader, output) = pipe()?;
        let size = COORD {
            X: COLUMNS as i16,
            Y: ROWS as i16,
        };
        let mut handle = 0;
        // SAFETY: 两个同步管道在创建期间都有效，flags=0 不继承桌面光标或标准流。
        let hr = unsafe {
            CreatePseudoConsole(
                size,
                input.as_raw_handle(),
                output.as_raw_handle(),
                0,
                &mut handle,
            )
        };
        if hr < 0 {
            return Err(io::Error::from_raw_os_error(hr));
        }
        let console = Console(handle);
        let job = job()?;
        let (tx, rx) = mpsc::sync_channel(8);
        thread::Builder::new()
            .name("dot-output".into())
            .spawn(move || {
                let mut buf = [0u8; 32 * 1024];
                while let Ok(n) = reader.read(&mut buf) {
                    if n == 0 {
                        break;
                    }
                    if tx.send(buf[..n].to_vec()).is_err() {
                        // 不保留关闭时的任何输出，只让控制台能完成最后一次写入。
                        let _ = io::copy(&mut reader, &mut io::sink());
                        break;
                    }
                }
            })?;
        let root = Arc::new(spawn(cmd, &console, &job)?);
        let group = ProcessGroup { root, job };
        // 控制台已取得自己的管道端，不能在主机中继续保留副本阻止 EOF。
        drop((input, output));
        let master = Input::start(writer, group.root.clone())?;
        Ok(Self {
            master,
            output: rx,
            group,
            console,
        })
    }

    /// 仅改变本次查看的缓冲区列数。高度不变，不能通过重启 CLI 重新打开会话。
    pub(super) fn resize(&self, columns: u16) -> io::Result<()> {
        require_running(&self.group.root)?;
        let size = COORD {
            X: i16::try_from(columns).map_err(|_| io::ErrorKind::InvalidInput)?,
            Y: ROWS as i16,
        };
        // SAFETY: 句柄由当前 Pty 独占，关闭前始终有效。成功仅表示尺寸请求已受理，
        // CLI 的重绘仍从原输出管道异步到达，调用方在恢复前不会粘贴或提交文字。
        let hr = unsafe { ResizePseudoConsole(self.console.0, size) };
        if hr < 0 {
            return Err(io::Error::from_raw_os_error(hr));
        }
        Ok(())
    }

    pub(super) fn read(&mut self, buf: &mut [u8]) -> io::Result<usize> {
        let result = self.output.recv_timeout(Duration::from_millis(100));
        // 无论超时、有积压数据还是后代持续重绘，取到下一批输出后都必须检查 CLI。
        // 失去根进程就丢弃该批数据，不把残留画面误认为仍可接收输入的对话。
        require_running(&self.group.root)?;
        match result {
            Ok(bytes) => {
                let n = bytes.len();
                buf.get_mut(..n)
                    .ok_or(io::ErrorKind::InvalidInput)?
                    .copy_from_slice(&bytes);
                Ok(n)
            }
            Err(RecvTimeoutError::Timeout) => Ok(0),
            Err(RecvTimeoutError::Disconnected) => Err(io::ErrorKind::UnexpectedEof.into()),
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::sync::atomic::{AtomicBool, Ordering};
    use windows_sys::Win32::System::Threading::{OpenProcess, PROCESS_SYNCHRONIZE};

    #[test]
    fn queued_enter_is_rejected_when_authorization_changes_before_write() {
        // 仅借本测试进程的等待权限模拟存活的 CLI，写端接匿名临时文件。
        // 不创建 Job、不启动任何外部进程，也不会向当前终端发出真实回车。
        // SAFETY: 只申请当前进程的同步权限，检查返回值后将唯一句柄移交 OwnedHandle。
        let root = unsafe {
            let handle = OpenProcess(PROCESS_SYNCHRONIZE, 0, std::process::id());
            assert!(!handle.is_null());
            OwnedHandle::from_raw_handle(handle)
        };
        let file = tempfile::tempfile().unwrap();
        let mut input = Input::start(file.try_clone().unwrap(), Arc::new(root)).unwrap();
        let allowed = Arc::new(AtomicBool::new(true));
        let permission = allowed.clone();
        let (entered, waiting) = mpsc::channel();
        let (resume, ready) = mpsc::channel();
        let driver = thread::spawn(move || {
            let driver_id = thread::current().id();
            input.write_checked(b"\r", move || {
                // 用通道控制出队与最后一次核验的顺序，不靠固定延时碰运气。
                assert_ne!(thread::current().id(), driver_id);
                entered.send(()).unwrap();
                ready.recv_timeout(Duration::from_secs(2)).unwrap();
                permission.load(Ordering::Acquire)
            })
        });
        waiting.recv_timeout(Duration::from_secs(2)).unwrap();
        allowed.store(false, Ordering::Release);
        resume.send(()).unwrap();
        let error = driver.join().unwrap().unwrap_err();
        assert_eq!(error.kind(), io::ErrorKind::PermissionDenied);
        assert_eq!(file.metadata().unwrap().len(), 0);
    }
}
