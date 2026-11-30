// xyy-pinfo：查询进程累计 CPU 时间（mach 时间单位，只用于比较是否增长）。
//
// 为什么需要它：/bin/ps 和 /usr/bin/top 是 setuid / restricted 二进制，
// 从某些宿主（IDE、助手进程、sandbox）派生出来的 watchdog 里执行会被系统拒绝
// （"Operation not permitted"）。watchdog 以前用 `ps -o time=` 判断 Unity 的 CPU
// 是否还在走——拿到空串就永远判不成"冻结"，监控形同虚设。
// proc_pidinfo 是普通 libproc 调用，同用户进程可查，不受这个限制。
//
// 用法: xyy-pinfo <pid>      → 打印 CPU 时间；进程不存在则 exit 1
#include <libproc.h>
#include <stdio.h>
#include <stdlib.h>

int main(int argc, char **argv) {
    if (argc < 2) {
        fprintf(stderr, "usage: xyy-pinfo <pid>\n");
        return 2;
    }
    int pid = atoi(argv[1]);
    if (pid <= 0) return 2;
    struct proc_taskinfo ti;
    int n = proc_pidinfo(pid, PROC_PIDTASKINFO, 0, &ti, sizeof(ti));
    if (n != (int)sizeof(ti)) return 1;
    printf("%llu\n", (unsigned long long)(ti.pti_total_user + ti.pti_total_system));
    return 0;
}
