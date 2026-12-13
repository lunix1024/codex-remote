// 通过应用包标识识别 Codex 桌面。新版安装名可能是 ChatGPT.app，
// 与不包含 Codex 的独立 ChatGPT 安装不能仅按名称区分。
#import <AppKit/AppKit.h>
#include <errno.h>
#include <signal.h>
#include <string.h>
#include <unistd.h>

static NSString *const CodexBundleIdentifier = @"com.openai.codex";

static NSString *filesystemPath(const char *path) {
    return [[NSFileManager defaultManager] stringWithFileSystemRepresentation:path
                                                                       length:strlen(path)];
}

// NSBundle 只解析清单，不加载或执行候选程序，兼容 XML 与二进制 Info.plist。
int codex_desktop_executable(const char *bundlePath, char *output, size_t capacity) {
    @autoreleasepool {
        NSBundle *bundle = [NSBundle bundleWithPath:filesystemPath(bundlePath)];
        if (![bundle.bundleIdentifier isEqualToString:CodexBundleIdentifier]) return 0;
        // NSBundle 可能把 /private/var 简写为 /var，路径由 Rust 根据规范包路径拼接。
        return [bundle.executableURL.lastPathComponent getFileSystemRepresentation:output
                                                                         maxLength:capacity];
    }
}

// 只查询当前用户的图形应用，匹配真实路径后再向具体实例发出正常退出请求。
// 不按进程名或从连接记录读出的 PID 结束进程，也不强制退出未响应的桌面。
int codex_desktop_running(const char *executable, int requestQuit) {
    @autoreleasepool {
        NSString *expected = filesystemPath(executable).stringByResolvingSymlinksInPath;
        NSArray *apps = [NSRunningApplication
            runningApplicationsWithBundleIdentifier:CodexBundleIdentifier];
        // Launch Services 不可用时不能据此判定桌面已经退出。
        if (!apps || (!apps.count && !NSWorkspace.sharedWorkspace.runningApplications.count)) {
            return -1;
        }
        int running = 0;
        for (NSRunningApplication *app in apps) {
            if (app.terminated) continue;
            NSString *actual = app.executableURL.path.stringByResolvingSymlinksInPath;
            if (!actual) return -1;
            if (![actual isEqualToString:expected]) continue;
            // 终端模式没有 AppKit 主循环，应用退出后属性可能短暂保留旧值。
            pid_t pid = app.processIdentifier;
            if (pid <= 1 || pid == getpid()) return -1;
            if (kill(pid, 0) == -1) {
                if (errno == ESRCH) continue;
                return -1;
            }
            if (requestQuit && ![app terminate]) return -1;
            running = 1;
        }
        return running;
    }
}

// 仅接收主机生成的 HTTP(S) 链接，避免把口令交给外部命令行。
int cr_open_browser(const char *address) {
    @autoreleasepool {
        NSURL *url = [NSURL URLWithString:[NSString stringWithUTF8String:address]];
        if (![url.scheme isEqualToString:@"http"] && ![url.scheme isEqualToString:@"https"]) return 0;
        return [[NSWorkspace sharedWorkspace] openURL:url];
    }
}
