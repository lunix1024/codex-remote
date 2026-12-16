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

// 只探测指定站点本身。重定向已经说明收到了 HTTP 响应，不再访问跳转地址；
// 证书信任仍交给系统校验，其他认证挑战一律不提供用户凭据。
@interface CRDesktopProbeDelegate : NSObject <NSURLSessionTaskDelegate>
@end

@implementation CRDesktopProbeDelegate
- (void)URLSession:(NSURLSession *)session task:(NSURLSessionTask *)task
    willPerformHTTPRedirection:(NSHTTPURLResponse *)response newRequest:(NSURLRequest *)request
             completionHandler:(void (^)(NSURLRequest *))completionHandler {
    completionHandler(nil);
}

- (void)URLSession:(NSURLSession *)session task:(NSURLSessionTask *)task
    didReceiveChallenge:(NSURLAuthenticationChallenge *)challenge
      completionHandler:(void (^)(NSURLSessionAuthChallengeDisposition, NSURLCredential *))completionHandler {
    BOOL serverTrust = [challenge.protectionSpace.authenticationMethod
        isEqualToString:NSURLAuthenticationMethodServerTrust];
    completionHandler(serverTrust ? NSURLSessionAuthChallengePerformDefaultHandling
                                  : NSURLSessionAuthChallengeCancelAuthenticationChallenge, nil);
}
@end

// 仅在冷启动前从阻塞工作线程调用。使用系统网络和代理，但不携带桌面账号、
// Cookie 或主机口令。该检查不代表账号已登录，工作区状态需由真实后端另行判断。
int codex_desktop_service_reachable(void) {
    @autoreleasepool {
        if (NSThread.isMainThread) return 0;
        const NSTimeInterval timeout = 2.5;
        dispatch_time_t deadline = dispatch_time(DISPATCH_TIME_NOW, (int64_t)(timeout * NSEC_PER_SEC));
        NSURLSessionConfiguration *config = NSURLSessionConfiguration.ephemeralSessionConfiguration;
        config.timeoutIntervalForRequest = timeout;
        config.timeoutIntervalForResource = timeout;
        config.HTTPShouldSetCookies = NO;
        config.HTTPCookieStorage = nil;
        config.URLCredentialStorage = nil;
        config.URLCache = nil;
        config.requestCachePolicy = NSURLRequestReloadIgnoringLocalCacheData;
        NSURLSession *session = [NSURLSession sessionWithConfiguration:config
            delegate:[CRDesktopProbeDelegate new] delegateQueue:nil];
        NSMutableURLRequest *request = [NSMutableURLRequest
            requestWithURL:[NSURL URLWithString:@"https://chatgpt.com/"]];
        request.HTTPMethod = @"HEAD";
        dispatch_semaphore_t done = dispatch_semaphore_create(0);
        __block int reachable = 0;
        NSURLSessionDataTask *task = [session dataTaskWithRequest:request
            completionHandler:^(__unused NSData *data, NSURLResponse *response, NSError *error) {
                if (!error && [response isKindOfClass:NSHTTPURLResponse.class]) {
                    // 匿名 HEAD 可能收到 401、403 或 405。限流、超时和服务端错误
                    // 则交给 Rust 决定是否稍后重试，不读取或记录响应内容。
                    NSInteger status = ((NSHTTPURLResponse *)response).statusCode;
                    reachable = status >= 200 && status < 500 && status != 408 && status != 429;
                }
                dispatch_semaphore_signal(done);
            }];
        [task resume];
        // DNS、系统代理解析等也计入本次预算。超时不读仍可能被回调写入的结果。
        long wait = dispatch_semaphore_wait(done, deadline);
        [session invalidateAndCancel];
        return wait == 0 ? reachable : 0;
    }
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

// 仅从 Rust 的阻塞工作线程调用。让 Launch Services 按应用包启动桌面，沿用系统
// 图形登录环境；主机的当前目录、终端环境和连接口令都不应成为桌面的启动配置。
int codex_desktop_launch(const char *executable, const char *environmentJSON) {
    @autoreleasepool {
        if (!executable || !environmentJSON || NSThread.isMainThread) return -1;
        dispatch_time_t deadline = dispatch_time(DISPATCH_TIME_NOW, 10 * NSEC_PER_SEC);

        // Rust 传入已选定的 .app/Contents/MacOS/<主程序>。启动前重新核对包清单，
        // 不按名称或标识搜索，避免打开另一份同名安装或包内的辅助程序。
        NSString *expected = filesystemPath(executable).stringByResolvingSymlinksInPath;
        if (!expected.isAbsolutePath) return -3;
        NSString *bundlePath = expected.stringByDeletingLastPathComponent
            .stringByDeletingLastPathComponent.stringByDeletingLastPathComponent;
        NSBundle *bundle = [NSBundle bundleWithPath:bundlePath];
        if (![bundlePath.pathExtension isEqualToString:@"app"] ||
            ![bundle.bundleIdentifier isEqualToString:CodexBundleIdentifier] ||
            ![bundle.executableURL.path.stringByResolvingSymlinksInPath isEqualToString:expected]) {
            return -3;
        }

        // 仅接收 Rust 筛选的桥接变量和用于屏蔽旧环境的空值。防止错误的 JSON 值
        // 进入 AppKit。系统仍可自行补充应用所需的登录环境。
        NSData *data = [NSData dataWithBytes:environmentJSON length:strlen(environmentJSON)];
        NSDictionary *environment = [NSJSONSerialization JSONObjectWithData:data options:0 error:nil];
        if (![environment isKindOfClass:NSDictionary.class] || !environment.count) return -1;
        for (NSString *key in environment) {
            if (![environment[key] isKindOfClass:NSString.class]) return -1;
        }
        NSWorkspaceOpenConfiguration *configuration = NSWorkspaceOpenConfiguration.configuration;
        configuration.activates = YES;
        configuration.createsNewApplicationInstance = NO;
        configuration.allowsRunningApplicationSubstitution = NO;
        configuration.environment = environment;

        // 回调由系统并发队列执行。ARC 会保留信号量、路径和 __block 结果，
        // 即使等待超时，迟到的回调也不再接触 Rust 传入的原始指针或栈变量。
        dispatch_semaphore_t done = dispatch_semaphore_create(0);
        __block int result = -1;
        [NSWorkspace.sharedWorkspace openApplicationAtURL:bundle.bundleURL
            configuration:configuration
            completionHandler:^(NSRunningApplication *app, NSError *error) {
                if (!error && app && !app.terminated) {
                    pid_t pid = app.processIdentifier;
                    NSString *actual = app.executableURL.path.stringByResolvingSymlinksInPath;
                    if (![app.bundleIdentifier isEqualToString:CodexBundleIdentifier] ||
                        ![actual isEqualToString:expected]) {
                        result = -3;
                    } else if (pid > 1 && pid != getpid()) {
                        result = pid;
                    }
                }
                dispatch_semaphore_signal(done);
            }];
        // 超时只表示未能确认结果，系统仍可能完成启动。不得在此补开或退出应用。
        if (dispatch_semaphore_wait(done, deadline) != 0) return -2;
        return result;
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
            // 后台线程不运行 AppKit 主循环，应用退出后属性可能短暂保留旧值。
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
