#define _GNU_SOURCE
#include <errno.h>
#include <fcntl.h>
#include <limits.h>
#include <stdbool.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/file.h>
#include <sys/stat.h>
#include <sys/types.h>
#include <sys/wait.h>
#include <unistd.h>

#ifndef DOUBAO_VERSION
#define DOUBAO_VERSION "0.0.0"
#endif

static void print_update_blocked_msg(const char *cmd) {
    fprintf(stderr,
        "[doubao-cli-arm64] 已拦截 '%s'：当前为 Linux ARM64 移植版，已禁用官方 x86-64 在线自更新，以防覆盖并损坏 ARM64 运行环境。\n"
        "[doubao-cli-arm64] Blocked '%s': Self-update is disabled in this Linux ARM64 port to prevent overwriting the ARM64 runtime with x86-64 binaries.\n"
        "如需升级 / To upgrade:\n"
        "  1) 在构建仓库执行 / In the build repo: bash scripts/build-arm64.sh [version]\n"
        "  2) 重新安装 / Reinstall: bash ./dist/install-arm64.sh  或 / or  npm install -g ./dist/doubao-cli-<version>-linux-arm64.tgz\n",
        cmd, cmd);
}

static bool starts_with(const char *s, const char *prefix) {
    return strncmp(s, prefix, strlen(prefix)) == 0;
}

static void check_self_update_args(int argc, char **argv) {
    bool seen_positional = false;
    for (int i = 1; i < argc; i++) {
        const char *arg = argv[i];
        if (strcmp(arg, "--") == 0) {
            break;
        }
        if (strcmp(arg, "--internal-update") == 0 ||
            starts_with(arg, "--internal-update=") ||
            strcmp(arg, "--internal-update-worker") == 0 ||
            starts_with(arg, "--internal-update-worker=")) {
            print_update_blocked_msg(arg);
            exit(2);
        }
        /* Options taking a separate argument value that must not be treated as subcommand */
        if (strcmp(arg, "-p") == 0 || strcmp(arg, "--prompt") == 0 ||
            strcmp(arg, "-C") == 0 || strcmp(arg, "--cwd") == 0) {
            if (i + 1 < argc) {
                i++;
            }
            continue;
        }
        if (starts_with(arg, "-p=") || starts_with(arg, "--prompt=") ||
            starts_with(arg, "-C=") || starts_with(arg, "--cwd=")) {
            continue;
        }
        if (arg[0] == '-') {
            continue;
        }
        if (!seen_positional) {
            seen_positional = true;
            if (strcmp(arg, "update") == 0 || strcmp(arg, "upgrade") == 0) {
                print_update_blocked_msg(arg);
                exit(2);
            }
        }
    }
}

static int mkdir_p(const char *path, mode_t mode) {
    char tmp[PATH_MAX];
    size_t len = strlen(path);
    if (len == 0 || len >= sizeof(tmp)) {
        errno = ENAMETOOLONG;
        return -1;
    }
    memcpy(tmp, path, len + 1);
    if (tmp[len - 1] == '/' && len > 1) {
        tmp[len - 1] = '\0';
    }
    for (char *p = tmp + 1; *p; p++) {
        if (*p == '/') {
            *p = '\0';
            if (mkdir(tmp, mode) != 0 && errno != EEXIST) {
                return -1;
            }
            *p = '/';
        }
    }
    if (mkdir(tmp, mode) != 0 && errno != EEXIST) {
        return -1;
    }
    return 0;
}

static int run_cmd_capture_or_check(char *const cmd_argv[], const char *cwd) {
    pid_t pid = fork();
    if (pid < 0) {
        return -1;
    }
    if (pid == 0) {
        if (cwd && chdir(cwd) != 0) {
            _exit(127);
        }
        int devnull = open("/dev/null", O_WRONLY);
        if (devnull >= 0) {
            dup2(devnull, STDOUT_FILENO);
            close(devnull);
        }
        execvp(cmd_argv[0], cmd_argv);
        _exit(127);
    }
    int status = 0;
    while (waitpid(pid, &status, 0) < 0) {
        if (errno != EINTR) {
            return -1;
        }
    }
    if (WIFEXITED(status) && WEXITSTATUS(status) == 0) {
        return 0;
    }
    return -1;
}

static int read_sha256_file(const char *path, char out_hex[65]) {
    FILE *fp = fopen(path, "r");
    if (!fp) {
        return -1;
    }
    char buf[256];
    if (!fgets(buf, sizeof(buf), fp)) {
        fclose(fp);
        return -1;
    }
    fclose(fp);
    int n = 0;
    for (size_t i = 0; buf[i] && n < 64; i++) {
        char c = buf[i];
        if ((c >= '0' && c <= '9') || (c >= 'a' && c <= 'f') || (c >= 'A' && c <= 'F')) {
            out_hex[n++] = (c >= 'A' && c <= 'F') ? (char)(c - 'A' + 'a') : c;
        } else {
            break;
        }
    }
    if (n != 64) {
        return -1;
    }
    out_hex[64] = '\0';
    return 0;
}

static int verify_tarball_sha256(const char *tarball_path, const char *expected_hex) {
    int pipefd[2];
    if (pipe(pipefd) != 0) {
        return -1;
    }
    pid_t pid = fork();
    if (pid < 0) {
        close(pipefd[0]);
        close(pipefd[1]);
        return -1;
    }
    if (pid == 0) {
        close(pipefd[0]);
        dup2(pipefd[1], STDOUT_FILENO);
        close(pipefd[1]);
        char *args[] = { (char *)"sha256sum", (char *)tarball_path, NULL };
        execvp("sha256sum", args);
        _exit(127);
    }
    close(pipefd[1]);
    char buf[128];
    ssize_t total = 0;
    while (total < (ssize_t)sizeof(buf) - 1) {
        ssize_t r = read(pipefd[0], buf + total, sizeof(buf) - 1 - (size_t)total);
        if (r <= 0) break;
        total += r;
    }
    buf[total] = '\0';
    close(pipefd[0]);
    int status = 0;
    while (waitpid(pid, &status, 0) < 0) {
        if (errno != EINTR) return -1;
    }
    if (!WIFEXITED(status) || WEXITSTATUS(status) != 0 || total < 64) {
        return -1;
    }
    for (int i = 0; i < 64; i++) {
        char c = buf[i];
        if (c >= 'A' && c <= 'F') c = (char)(c - 'A' + 'a');
        if (c != expected_hex[i]) {
            return -1;
        }
    }
    return 0;
}

static int ensure_npm_runtime(const char *pkg_root, char out_runtime[PATH_MAX]) {
    char tarball[PATH_MAX];
    char sha_file[PATH_MAX];
    if (snprintf(tarball, sizeof(tarball), "%s/runtime.tar.gz", pkg_root) >= (int)sizeof(tarball) ||
        snprintf(sha_file, sizeof(sha_file), "%s/runtime.sha256", pkg_root) >= (int)sizeof(sha_file)) {
        fprintf(stderr, "[doubao-cli-arm64] Path too long.\n");
        return -1;
    }
    if (access(tarball, R_OK) != 0 || access(sha_file, R_OK) != 0) {
        fprintf(stderr, "[doubao-cli-arm64] Missing runtime directory and runtime.tar.gz under %s\n", pkg_root);
        return -1;
    }

    char expected_sha[65];
    if (read_sha256_file(sha_file, expected_sha) != 0) {
        fprintf(stderr, "[doubao-cli-arm64] Invalid runtime.sha256 at %s\n", sha_file);
        return -1;
    }
    char sha12[13];
    memcpy(sha12, expected_sha, 12);
    sha12[12] = '\0';

    char cache_parent[PATH_MAX];
    const char *env_cache = getenv("DOUBAO_ARM64_CACHE_DIR");
    const char *xdg_data = getenv("XDG_DATA_HOME");
    const char *home = getenv("HOME");

    if (env_cache && env_cache[0] != '\0') {
        if (snprintf(cache_parent, sizeof(cache_parent), "%s", env_cache) >= (int)sizeof(cache_parent)) {
            return -1;
        }
    } else if (xdg_data && xdg_data[0] != '\0') {
        if (snprintf(cache_parent, sizeof(cache_parent), "%s/doubao-cli-arm64/runtime", xdg_data) >= (int)sizeof(cache_parent)) {
            return -1;
        }
    } else if (home && home[0] != '\0') {
        if (snprintf(cache_parent, sizeof(cache_parent), "%s/.local/share/doubao-cli-arm64/runtime", home) >= (int)sizeof(cache_parent)) {
            return -1;
        }
    } else {
        fprintf(stderr, "[doubao-cli-arm64] Neither DOUBAO_ARM64_CACHE_DIR, XDG_DATA_HOME, nor HOME is set.\n");
        return -1;
    }

    char target_dir[PATH_MAX];
    if (snprintf(target_dir, sizeof(target_dir), "%s/%s-%s", cache_parent, DOUBAO_VERSION, sha12) >= (int)sizeof(target_dir)) {
        return -1;
    }

    char ready_file[PATH_MAX];
    char qemu_bin[PATH_MAX];
    if (snprintf(ready_file, sizeof(ready_file), "%s/.ready", target_dir) >= (int)sizeof(ready_file) ||
        snprintf(qemu_bin, sizeof(qemu_bin), "%s/bin/qemu-x86_64", target_dir) >= (int)sizeof(qemu_bin)) {
        return -1;
    }

    /* Fast path */
    if (access(ready_file, F_OK) == 0 && access(qemu_bin, X_OK) == 0) {
        snprintf(out_runtime, PATH_MAX, "%s", target_dir);
        return 0;
    }

    if (mkdir_p(cache_parent, 0700) != 0) {
        fprintf(stderr, "[doubao-cli-arm64] Failed to create cache dir %s: %s\n", cache_parent, strerror(errno));
        return -1;
    }

    char lock_path[PATH_MAX];
    if (snprintf(lock_path, sizeof(lock_path), "%s/.%s-%s.lock", cache_parent, DOUBAO_VERSION, sha12) >= (int)sizeof(lock_path)) {
        return -1;
    }
    int lock_fd = open(lock_path, O_CREAT | O_RDWR | O_CLOEXEC, 0600);
    if (lock_fd < 0) {
        fprintf(stderr, "[doubao-cli-arm64] Failed to open lock file %s: %s\n", lock_path, strerror(errno));
        return -1;
    }
    if (flock(lock_fd, LOCK_EX) != 0) {
        fprintf(stderr, "[doubao-cli-arm64] Failed to acquire lock %s: %s\n", lock_path, strerror(errno));
        close(lock_fd);
        return -1;
    }

    /* Re-check after acquiring lock */
    if (access(ready_file, F_OK) == 0 && access(qemu_bin, X_OK) == 0) {
        flock(lock_fd, LOCK_UN);
        close(lock_fd);
        snprintf(out_runtime, PATH_MAX, "%s", target_dir);
        return 0;
    }

    if (verify_tarball_sha256(tarball, expected_sha) != 0) {
        fprintf(stderr, "[doubao-cli-arm64] SHA-256 verification failed for %s\n", tarball);
        flock(lock_fd, LOCK_UN);
        close(lock_fd);
        return -1;
    }

    char staging_dir[PATH_MAX];
    if (snprintf(staging_dir, sizeof(staging_dir), "%s/.staging-%ld", cache_parent, (long)getpid()) >= (int)sizeof(staging_dir)) {
        flock(lock_fd, LOCK_UN);
        close(lock_fd);
        return -1;
    }
    if (mkdir(staging_dir, 0755) != 0) {
        fprintf(stderr, "[doubao-cli-arm64] Failed to create staging dir %s: %s\n", staging_dir, strerror(errno));
        flock(lock_fd, LOCK_UN);
        close(lock_fd);
        return -1;
    }

    char *tar_argv[] = { (char *)"tar", (char *)"-xzf", tarball, (char *)"-C", staging_dir, NULL };
    if (run_cmd_capture_or_check(tar_argv, NULL) != 0) {
        fprintf(stderr, "[doubao-cli-arm64] Failed to extract %s into %s\n", tarball, staging_dir);
        char *rm_argv[] = { (char *)"rm", (char *)"-rf", staging_dir, NULL };
        run_cmd_capture_or_check(rm_argv, NULL);
        flock(lock_fd, LOCK_UN);
        close(lock_fd);
        return -1;
    }

    char staging_qemu[PATH_MAX];
    if (snprintf(staging_qemu, sizeof(staging_qemu), "%s/bin/qemu-x86_64", staging_dir) >= (int)sizeof(staging_qemu) ||
        access(staging_qemu, X_OK) != 0) {
        fprintf(stderr, "[doubao-cli-arm64] Extracted runtime missing bin/qemu-x86_64\n");
        char *rm_argv[] = { (char *)"rm", (char *)"-rf", staging_dir, NULL };
        run_cmd_capture_or_check(rm_argv, NULL);
        flock(lock_fd, LOCK_UN);
        close(lock_fd);
        return -1;
    }

    char staging_ready[PATH_MAX];
    if (snprintf(staging_ready, sizeof(staging_ready), "%s/.ready", staging_dir) >= (int)sizeof(staging_ready)) {
        flock(lock_fd, LOCK_UN);
        close(lock_fd);
        return -1;
    }
    int rfd = open(staging_ready, O_CREAT | O_WRONLY | O_TRUNC | O_CLOEXEC, 0644);
    if (rfd >= 0) {
        ssize_t ignored = write(rfd, expected_sha, 64);
        (void)ignored;
        close(rfd);
    }

    struct stat st;
    if (lstat(target_dir, &st) == 0) {
        char *rm_old[] = { (char *)"rm", (char *)"-rf", target_dir, NULL };
        run_cmd_capture_or_check(rm_old, NULL);
    }

    if (rename(staging_dir, target_dir) != 0) {
        fprintf(stderr, "[doubao-cli-arm64] Failed to atomically commit runtime to %s: %s\n", target_dir, strerror(errno));
        char *rm_argv[] = { (char *)"rm", (char *)"-rf", staging_dir, NULL };
        run_cmd_capture_or_check(rm_argv, NULL);
        flock(lock_fd, LOCK_UN);
        close(lock_fd);
        return -1;
    }

    flock(lock_fd, LOCK_UN);
    close(lock_fd);
    snprintf(out_runtime, PATH_MAX, "%s", target_dir);
    return 0;
}

int main(int argc, char **argv) {
    check_self_update_args(argc, argv);

    char exe_real[PATH_MAX];
    if (!realpath("/proc/self/exe", exe_real)) {
        fprintf(stderr, "[doubao-cli-arm64] Failed to resolve /proc/self/exe: %s\n", strerror(errno));
        return 1;
    }

    /* Strip /bin/doubao -> pkg_root */
    char *slash = strrchr(exe_real, '/');
    if (!slash) {
        fprintf(stderr, "[doubao-cli-arm64] Unexpected executable path: %s\n", exe_real);
        return 1;
    }
    *slash = '\0'; /* now <pkg_root>/bin */
    slash = strrchr(exe_real, '/');
    if (!slash) {
        fprintf(stderr, "[doubao-cli-arm64] Unexpected bin directory path: %s\n", exe_real);
        return 1;
    }
    *slash = '\0'; /* now <pkg_root> */
    const char *pkg_root = exe_real;

    char runtime_dir[PATH_MAX];
    char direct_qemu[PATH_MAX];
    if (snprintf(direct_qemu, sizeof(direct_qemu), "%s/runtime/bin/qemu-x86_64", pkg_root) < (int)sizeof(direct_qemu) &&
        access(direct_qemu, X_OK) == 0) {
        if (snprintf(runtime_dir, sizeof(runtime_dir), "%s/runtime", pkg_root) >= (int)sizeof(runtime_dir)) {
            fprintf(stderr, "[doubao-cli-arm64] Runtime path too long.\n");
            return 1;
        }
    } else {
        if (ensure_npm_runtime(pkg_root, runtime_dir) != 0) {
            return 1;
        }
    }

    /* Environment sanitization */
    static const char *const vars_to_unset[] = {
        "DOUBAO_CLI_NPM_INSTALLATION",
        "DOUBAO_CLI_NPM_PACKAGE",
        "DOUBAO_CLI_NPM_NODE",
        "DOUBAO_CLI_INSTALL_OPERATION",
        "DOUBAO_CLI_UPDATE_JOB",
        "DOUBAO_CLI_UPDATE_YES",
        "DOUBAO_CLI_WAIT_FOR_RUNTIME",
        "npm_execpath",
        NULL
    };
    for (int i = 0; vars_to_unset[i]; i++) {
        unsetenv(vars_to_unset[i]);
    }

    char qemu_path[PATH_MAX];
    char sysroot_path[PATH_MAX];
    char guest_doubao[PATH_MAX];
    if (snprintf(qemu_path, sizeof(qemu_path), "%s/bin/qemu-x86_64", runtime_dir) >= (int)sizeof(qemu_path) ||
        snprintf(sysroot_path, sizeof(sysroot_path), "%s/x86_64-capsule/sysroot", runtime_dir) >= (int)sizeof(sysroot_path) ||
        snprintf(guest_doubao, sizeof(guest_doubao), "%s/x86_64-capsule/guest/doubao", runtime_dir) >= (int)sizeof(guest_doubao)) {
        fprintf(stderr, "[doubao-cli-arm64] Runtime path too long.\n");
        return 1;
    }

    setenv("DOUBAO_CLI_NO_UPDATE_CHECK", "1", 1);
    setenv("LARKSUITE_CLI_NO_UPDATE_NOTIFIER", "1", 1);
    setenv("DOUBAO_ARM64_QEMU", qemu_path, 1);
    setenv("DOUBAO_ARM64_RUNTIME_ROOT", runtime_dir, 1);
    setenv("QEMU_LD_PREFIX", sysroot_path, 1);

    /* Protect local_control_linux.cc Unix Domain Socket & long-lived daemons against
       long, dangling, or ephemeral TMPDIR values */
    bool is_service_daemon = false;
    for (int i = 1; i < argc; i++) {
        if (strcmp(argv[i], "--") == 0) {
            break;
        }
        if (strcmp(argv[i], "--service-start") == 0 ||
            strcmp(argv[i], "--service-restart") == 0 ||
            strcmp(argv[i], "--type=service") == 0 ||
            strcmp(argv[i], "--type=service-daemon") == 0 ||
            starts_with(argv[i], "--type=service")) {
            is_service_daemon = true;
            break;
        }
    }
    const char *tmpdir = getenv("TMPDIR");
    if (is_service_daemon ||
        !tmpdir || tmpdir[0] == '\0' || strlen(tmpdir) > 64 ||
        access(tmpdir, W_OK | X_OK) != 0 ||
        strstr(tmpdir, "/acp-temp/") != NULL) {
        if (access("/tmp", W_OK | X_OK) == 0) {
            setenv("TMPDIR", "/tmp", 1);
        }
    }

    char **new_argv = calloc((size_t)argc + 5, sizeof(char *));
    if (!new_argv) {
        fprintf(stderr, "[doubao-cli-arm64] Out of memory.\n");
        return 1;
    }
    new_argv[0] = (char *)"qemu-x86_64";
    new_argv[1] = (char *)"-0";
    new_argv[2] = argv[0];
    new_argv[3] = guest_doubao;
    for (int i = 1; i < argc; i++) {
        new_argv[3 + i] = argv[i];
    }
    new_argv[3 + argc] = NULL;

    execv(qemu_path, new_argv);
    fprintf(stderr, "[doubao-cli-arm64] execv(%s) failed: %s\n", qemu_path, strerror(errno));
    free(new_argv);
    return 127;
}
