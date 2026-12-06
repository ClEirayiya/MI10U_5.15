/* casshd3.c —— A98 常驻 TCP shell 服务器 v3
 * 相对 A90 版的改动：
 *   1) backlog 16 -> 128，避免探测连接把 SYN 队列塞满；
 *   2) 心跳写盘挪到独立子进程，主循环永不被块设备 I/O 卡住（A97 现场：5557 SYN_SENT 无 SYN-ACK = accept 队列满 = 主循环卡死）；
 *   3) 每条 shell 子进程 alarm(1800)，防止死连接长期占用；
 *   4) 增加第三个端口 5559，任一端口可用即可。
 * 静态 aarch64，零依赖。
 */
#define _GNU_SOURCE
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <unistd.h>
#include <errno.h>
#include <fcntl.h>
#include <signal.h>
#include <time.h>
#include <poll.h>
#include <sys/types.h>
#include <sys/socket.h>
#include <sys/wait.h>
#include <netinet/in.h>
#include <netinet/tcp.h>
#include <arpa/inet.h>

#define NPORT 3
static int ports[NPORT] = { 5555, 5557, 5559 };

static void kmsg(const char *s)
{
    int fd = open("/dev/kmsg", O_WRONLY);
    if (fd >= 0) { (void)!write(fd, s, strlen(s)); close(fd); }
}

static void heartbeat_loop(void)
{
    for (;;) {
        int fd = open("/dev/block/sda29", O_WRONLY | O_NONBLOCK);
        if (fd < 0) fd = open("/dev/sda29", O_WRONLY | O_NONBLOCK);
        if (fd >= 0) {
            char up[32] = "?";
            int u = open("/proc/uptime", O_RDONLY);
            if (u >= 0) { int n = read(u, up, sizeof(up) - 1); if (n > 0) up[n] = 0; close(u); }
            char *dot = strchr(up, '.'); if (dot) *dot = 0;
            char buf[512];
            memset(buf, 0, sizeof(buf));
            snprintf(buf, sizeof(buf) - 1, "A98 casshd3 up=%ss pid=%d", up, (int)getpid());
            if (lseek(fd, (off_t)60800 * 4096, SEEK_SET) >= 0)
                (void)!write(fd, buf, sizeof(buf));
            close(fd);
        }
        sleep(10);
    }
}

static int make_listener(int port)
{
    int s = socket(AF_INET, SOCK_STREAM, 0);
    if (s < 0) return -1;
    int one = 1;
    setsockopt(s, SOL_SOCKET, SO_REUSEADDR, &one, sizeof(one));
    struct sockaddr_in a;
    memset(&a, 0, sizeof(a));
    a.sin_family = AF_INET;
    a.sin_addr.s_addr = htonl(INADDR_ANY);
    a.sin_port = htons((unsigned short)port);
    if (bind(s, (struct sockaddr *)&a, sizeof(a)) != 0) { close(s); return -1; }
    if (listen(s, 128) != 0) { close(s); return -1; }
    fcntl(s, F_SETFL, fcntl(s, F_GETFL, 0) | O_NONBLOCK);
    return s;
}

static void serve(int cfd)
{
    int one = 1;
    setsockopt(cfd, IPPROTO_TCP, TCP_NODELAY, &one, sizeof(one));
    dup2(cfd, 0); dup2(cfd, 1); dup2(cfd, 2);
    if (cfd > 2) close(cfd);
    alarm(1800);
    execl("/system/bin/sh", "sh", (char *)NULL);
    execl("/system/bin/toybox", "sh", (char *)NULL);
    _exit(127);
}

int main(int argc, char **argv)
{
    (void)argc; (void)argv;
    signal(SIGCHLD, SIG_IGN);
    signal(SIGPIPE, SIG_IGN);
    signal(SIGHUP, SIG_IGN);

    pid_t hb = fork();
    if (hb == 0) { heartbeat_loop(); _exit(0); }

    int ls[NPORT];
    int i;
    char msg[160];
    for (i = 0; i < NPORT; i++) ls[i] = make_listener(ports[i]);
    snprintf(msg, sizeof(msg), "casshd3: listening 5555/5557/5559 backlog=128 pid=%d\n", (int)getpid());
    kmsg(msg);

    struct pollfd pf[NPORT];
    for (;;) {
        int n = 0;
        for (i = 0; i < NPORT; i++) {
            if (ls[i] < 0) ls[i] = make_listener(ports[i]);
            pf[i].fd = ls[i];
            pf[i].events = POLLIN;
            pf[i].revents = 0;
            if (ls[i] >= 0) n++;
        }
        if (n == 0) { sleep(1); continue; }
        int pr = poll(pf, NPORT, 200);
        if (pr <= 0) continue;
        for (i = 0; i < NPORT; i++) {
            if (!(pf[i].revents & POLLIN)) continue;
            int k;
            for (k = 0; k < 8; k++) {
                int cfd = accept(ls[i], NULL, NULL);
                if (cfd < 0) break;
                pid_t p = fork();
                if (p == 0) { serve(cfd); _exit(127); }
                close(cfd);
            }
        }
    }
    return 0;
}
