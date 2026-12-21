// 只用于 macOS 集成测试。模拟 CLI 的固定终端对话和局部重绘，不加载用户配置，不访问网络。
#include <stdio.h>
#include <signal.h>
#include <string.h>
#include <termios.h>
#include <unistd.h>

// 本夹具只有短消息，完全没有断行歧义，收到调宽请求就让集成测试失败。
static void unexpected_resize(int sig) {
    (void)sig;
    _exit(12);
}

// 光标、输入框和底栏都要符合实际 Dot 界面，确保测试经过生产代码的目标核验。
static void empty_composer(void) {
    printf("\033[191;1H  Dot\033[192;1H\033[2K  ? for shortcuts  ⌃/ to switch · ⌃c to close"
           "\033[189;1H\033[2K› Ask Codex to do anything\033[189;3H");
}

int main(int argc, char **argv) {
    if (argc == 3 && !strcmp(argv[1], "features") && !strcmp(argv[2], "list")) {
        puts("tui_dots   under development  false");
        return 0;
    }
    // 只接受预期启动形态。检查命令菜单确认前的全部输入，拒绝额外文本。
    if (argc != 8 || strcmp(argv[1], "--enable") || strcmp(argv[2], "tui_dots")
        || strcmp(argv[3], "--no-daemon") || strcmp(argv[4], "--sandbox")
        || strcmp(argv[5], "read-only")) return 1;
    struct termios mode;
    if (tcgetattr(0, &mode)) return 2;
    cfmakeraw(&mode);
    if (tcsetattr(0, TCSANOW, &mode)) return 3;
    signal(SIGWINCH, unexpected_resize);
    setbuf(stdout, NULL);
    // 在控制序列中间断开，验证多次 read 仍然能识别终端查询。
    printf("\033[?2004h\033[?10");
    usleep(25000);
    printf("04h\033[192;1H? for shortcuts  gpt-5\033[189;1H› Type\033[189;3H");
    for (const char *p = "\033[O/dot"; *p; p++) if (getchar() != *p) return 4;
    printf("\033[2J\033[191;1Hopen your Dot conversation\033[189;1H› /dot");
    for (const char *p = "\033[O\r"; *p; p++) if (getchar() != *p) return 5;
    printf("\033[2J\033[180;1H    09:41 you │ 你好");
    empty_composer();
    // 相同内容重绘不产生新快照，真正新增第二行时应收到第二个事件。
    usleep(700000);
    printf("\033[180;1H    09:41 you │ 你好");
    usleep(500000);
    // 模拟同一帧先擦除页脚，再跨块恢复页脚并追加消息。中间的半帧不能导致断开。
    printf("\033[?2026h\033[192;1H\033[2K");
    usleep(250000);
    printf("\033[181;1H    09:42 dot │ 收到消息");
    empty_composer();
    printf("\033[?2026l");
    alarm(45);
    // 仅接受一个括号粘贴块，在原文回显前不会给出空输入框。
    for (const char *p = "\033[200~123\033[201~"; *p; p++)
        if (getchar() != (unsigned char)*p) return 6;
    // 用户阅读片刻后再发送时，初次同步已经为导航栏加上活动状态。
    printf("\033[192;1H\033[2K  Dot · idle · ⌃/ to switch · ⌃c to close\033[189;1H\033[2K› 123");
    if (getchar() != '\r') return 7;
    printf("\033[182;1H    09:43 you │ 123\033[183;1H              │ Sending…");
    empty_composer();
    usleep(700000);
    printf("\033[183;1H\033[2K              │ Delivered");
    empty_composer();
    usleep(550000);
    printf("\033[184;1H    09:44 dot │ 测试回复");
    empty_composer();
    // 第二次请求故意展示不匹配的草稿。不得重复提交第一条或对错误草稿按回车。
    for (const char *p = "\033[200~987\033[201~"; *p; p++)
        if (getchar() != (unsigned char)*p) return 8;
    printf("\033[192;1H\033[2K  Dot · idle · ⌃/ to switch · ⌃c to close\033[189;1H\033[2K› 984");
    return getchar() == EOF ? 0 : 6;
}
