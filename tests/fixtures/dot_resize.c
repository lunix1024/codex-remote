// 仅模拟本地 Dot 终端。通过真实 PTY 尺寸驱动 140 → 200 → 140，不读取账号或访问网络。
#include <poll.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/ioctl.h>
#include <termios.h>
#include <unistd.h>

static unsigned columns(void) {
    struct winsize size;
    if (ioctl(STDIN_FILENO, TIOCGWINSZ, &size) || size.ws_row != 192) exit(4);
    return size.ws_col;
}

// 重排阶段必须只读。包括额外的回车、粘贴、重开 /dot 在内的输入都使测试失败。
static void wait_quietly(void) {
    struct pollfd input = {.fd = STDIN_FILENO, .events = POLLIN};
    if (poll(&input, 1, 10) != 0) exit(5);
}

static void wait_resize(unsigned from, unsigned to) {
    // 只在主端确实发起调宽或恢复后重绘，避免依赖机器负载或主机的帧合并间隔。
    unsigned width;
    while ((width = columns()) == from) wait_quietly();
    if (width != to) exit(6);
}

static void finish_frame(void) {
    printf("\033[191;1H  ●  Dot\033[192;1H  ? for shortcuts  ⌃/ to switch · ⌃c to close"
           "\033[189;1H» Ask Codex to do anything\033[189;3H\033[?25h\033[?2026l");
}

static void redraw(unsigned width, int split) {
    char first[121] = {0};
    memset(first, 'x', 120);
    printf("\033[?2026h\033[?25l\033[2J\033[1;1H  ● Dot");
    // 宽屏能显示一条更早的历史。复核只应修正原消息的断行，不把这条额外历史推给客户端。
    if (width == 200) printf("\033[2;1H    09:40 you │ 宽屏旧消息");
    printf("\033[180;1H    09:41 dot │ %s", first);
    // 刻意让清屏和完整底栏跨越一次主机采样间隔。不能用残缺画面判定离开或取快照。
    if (split) usleep(180000);
    if (columns() != width) exit(7);
    // 140 列的正文恰好占满 120 列。到了 200 列仍另起一行，证明此处是硬换行。
    printf("\033[181;1H              │ 新段落");
    finish_frame();
}

int main(int argc, char **argv) {
    if (argc == 3 && !strcmp(argv[1], "features") && !strcmp(argv[2], "list")) {
        puts("tui_dots   under development  false");
        return 0;
    }
    if (argc != 8 || strcmp(argv[1], "--enable") || strcmp(argv[2], "tui_dots")
        || strcmp(argv[3], "--no-daemon") || strcmp(argv[4], "--sandbox")
        || strcmp(argv[5], "read-only") || strcmp(argv[6], "-c")
        || strcmp(argv[7], "check_for_update_on_startup=false")) return 1;
    alarm(30);
    struct termios mode;
    if (tcgetattr(STDIN_FILENO, &mode) || columns() != 140) return 2;
    cfmakeraw(&mode);
    if (tcsetattr(STDIN_FILENO, TCSANOW, &mode)) return 3;
    setbuf(stdout, NULL);

    // 与生产驱动一致，两次失焦，只有命令菜单就绪后允许一次确认。
    printf("\033[?2004h\033[?1004h\033[192;1H? for shortcuts  gpt-5\033[189;1H› Type\033[189;3H");
    for (const char *p = "\033[O/dot"; *p; p++) if (getchar() != *p) return 8;
    // 复现 macOS 0.180 在启动与命令确认之间切换提示符。菜单的选中箭头
    // 固定为 ›，输入框改用 »，二者之间保留一行空白。旧布局由 dot.c 覆盖。
    printf("\033[2J\033[187;1H› /dot  open your Dot conversation"
           "\033[191;1H  GPT-5\033[189;1H» /dot");
    for (const char *p = "\033[O\r"; *p; p++) if (getchar() != *p) return 9;

    redraw(140, 0);
    wait_resize(140, 200);
    redraw(200, 1);
    wait_resize(200, 140);
    redraw(140, 1);

    // 给修正后的快照单独的观察窗口。随后只追加一句短回复，旧消息仍须保留硬换行，
    // 同一终端不能因这次无歧义更新再次调宽。
    for (int i = 0; i < 90; ++i) {
        if (columns() != 140) return 10;
        wait_quietly();
    }
    printf("\033[?2026h\033[182;1H    09:42 dot │ 新回复");
    finish_frame();
    // 首次启动时协商的括号粘贴模式在窗口重绘后仍应有效。只在 140 列接收
    // 一份虚构正文，刻意不重新启用该模式，避免掩盖主机丢失终端状态的缺陷。
    for (const char *p = "\033[200~123\033[201~"; *p; p++)
        if (columns() != 140 || getchar() != (unsigned char)*p) return 12;
    printf("\033[192;1H\033[2K  Dot · idle · ⌃/ to switch · ⌃c to close\033[189;1H\033[2K» 123");
    if (getchar() != '\r' || columns() != 140) return 13;
    printf("\033[?2026h\033[183;1H    09:43 you │ 123\033[192;1H\033[2K");
    finish_frame();
    while (columns() == 140) wait_quietly();
    return 11;
}
