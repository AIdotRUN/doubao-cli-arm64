#define _GNU_SOURCE
#include <errno.h>
#include <fcntl.h>
#include <limits.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/mman.h>
#include <sys/stat.h>
#include <unistd.h>

extern char **environ;

#define CAPSULE_MAGIC "DBARM64C"
#define CAPSULE_MASK 0xA5u
#define CAPSULE_FOOTER_SIZE 32

struct capsule_footer {
    char magic[8];
    uint64_t offset;
    uint64_t size;
    uint64_t fnv1a_64;
};

static uint64_t read_le64(const unsigned char *p) {
    uint64_t v = 0;
    for (int i = 7; i >= 0; i--) {
        v = (v << 8) | (uint64_t)p[i];
    }
    return v;
}

static int find_qemu_path(char out_path[PATH_MAX]) {
    const char *env_qemu = getenv("DOUBAO_ARM64_QEMU");
    if (env_qemu && env_qemu[0] != '\0' && access(env_qemu, X_OK) == 0) {
        if (snprintf(out_path, PATH_MAX, "%s", env_qemu) < PATH_MAX) {
            return 0;
        }
    }

    const char *env_root = getenv("DOUBAO_ARM64_RUNTIME_ROOT");
    if (env_root && env_root[0] != '\0') {
        if (snprintf(out_path, PATH_MAX, "%s/bin/qemu-x86_64", env_root) < PATH_MAX &&
            access(out_path, X_OK) == 0) {
            return 0;
        }
    }

    const char *home = getenv("HOME");
    if (home && home[0] != '\0') {
        if (snprintf(out_path, PATH_MAX, "%s/.local/opt/doubao-cli-arm64/current/runtime/bin/qemu-x86_64", home) < PATH_MAX &&
            access(out_path, X_OK) == 0) {
            return 0;
        }
    }

    char self_real[PATH_MAX];
    if (realpath("/proc/self/exe", self_real)) {
        char cur[PATH_MAX];
        snprintf(cur, sizeof(cur), "%s", self_real);
        for (int depth = 0; depth < 10; depth++) {
            char *slash = strrchr(cur, '/');
            if (!slash || slash == cur) {
                break;
            }
            *slash = '\0';
            if (snprintf(out_path, PATH_MAX, "%s/bin/qemu-x86_64", cur) < PATH_MAX &&
                access(out_path, X_OK) == 0) {
                return 0;
            }
            if (snprintf(out_path, PATH_MAX, "%s/runtime/bin/qemu-x86_64", cur) < PATH_MAX &&
                access(out_path, X_OK) == 0) {
                return 0;
            }
        }
    }

    return -1;
}

int main(int argc, char **argv) {
    int self_fd = open("/proc/self/exe", O_RDONLY | O_CLOEXEC);
    if (self_fd < 0) {
        fprintf(stderr, "[doubao-dlc-capsule] Failed to open /proc/self/exe: %s\n", strerror(errno));
        return 1;
    }

    struct stat st;
    if (fstat(self_fd, &st) != 0 || st.st_size < CAPSULE_FOOTER_SIZE) {
        fprintf(stderr, "[doubao-dlc-capsule] Invalid capsule binary size.\n");
        close(self_fd);
        return 1;
    }

    unsigned char raw_footer[CAPSULE_FOOTER_SIZE];
    if (pread(self_fd, raw_footer, CAPSULE_FOOTER_SIZE, st.st_size - CAPSULE_FOOTER_SIZE) != CAPSULE_FOOTER_SIZE) {
        fprintf(stderr, "[doubao-dlc-capsule] Failed to read capsule footer.\n");
        close(self_fd);
        return 1;
    }

    struct capsule_footer footer;
    memcpy(footer.magic, raw_footer, 8);
    footer.offset = read_le64(raw_footer + 8);
    footer.size = read_le64(raw_footer + 16);
    footer.fnv1a_64 = read_le64(raw_footer + 24);

    if (memcmp(footer.magic, CAPSULE_MAGIC, 8) != 0 ||
        footer.size == 0 ||
        footer.offset + footer.size + CAPSULE_FOOTER_SIZE != (uint64_t)st.st_size) {
        fprintf(stderr, "[doubao-dlc-capsule] Corrupted capsule footer.\n");
        close(self_fd);
        return 1;
    }

    int mfd = memfd_create("doubao_dlc_guest", 0);
    if (mfd < 0) {
        fprintf(stderr, "[doubao-dlc-capsule] memfd_create failed: %s\n", strerror(errno));
        close(self_fd);
        return 1;
    }
    /* Ensure FD_CLOEXEC is cleared so child qemu-x86_64 can open /proc/self/fd/<mfd> */
    (void)fcntl(mfd, F_SETFD, 0);

    unsigned char buf[65536];
    uint64_t remaining = footer.size;
    off_t cur_off = (off_t)footer.offset;
    uint64_t hash = 14695981039346656037ULL;

    while (remaining > 0) {
        size_t to_read = remaining > sizeof(buf) ? sizeof(buf) : (size_t)remaining;
        ssize_t n = pread(self_fd, buf, to_read, cur_off);
        if (n <= 0) {
            fprintf(stderr, "[doubao-dlc-capsule] Failed reading payload: %s\n", strerror(errno));
            close(mfd);
            close(self_fd);
            return 1;
        }
        for (ssize_t i = 0; i < n; i++) {
            unsigned char b = (unsigned char)(buf[i] ^ CAPSULE_MASK);
            buf[i] = b;
            hash ^= (uint64_t)b;
            hash *= 1099511628211ULL;
        }
        ssize_t written = 0;
        while (written < n) {
            ssize_t w = write(mfd, buf + written, (size_t)(n - written));
            if (w < 0) {
                if (errno == EINTR) continue;
                fprintf(stderr, "[doubao-dlc-capsule] Failed writing memfd: %s\n", strerror(errno));
                close(mfd);
                close(self_fd);
                return 1;
            }
            written += w;
        }
        cur_off += n;
        remaining -= (uint64_t)n;
    }
    close(self_fd);

    if (hash != footer.fnv1a_64) {
        fprintf(stderr, "[doubao-dlc-capsule] Payload checksum mismatch.\n");
        close(mfd);
        return 1;
    }

    if (lseek(mfd, 0, SEEK_SET) < 0) {
        close(mfd);
        return 1;
    }

    setenv("LARKSUITE_CLI_NO_UPDATE_NOTIFIER", "1", 1);

    char qemu_path[PATH_MAX];
    if (find_qemu_path(qemu_path) != 0) {
        fprintf(stderr, "[doubao-dlc-capsule] Cannot locate bundled qemu-x86_64. Set DOUBAO_ARM64_QEMU or DOUBAO_ARM64_RUNTIME_ROOT.\n");
        close(mfd);
        return 127;
    }

    char fd_path[64];
    snprintf(fd_path, sizeof(fd_path), "/proc/self/fd/%d", mfd);

    char **new_argv = calloc((size_t)argc + 5, sizeof(char *));
    if (!new_argv) {
        close(mfd);
        return 1;
    }
    new_argv[0] = (char *)"qemu-x86_64";
    new_argv[1] = (char *)"-0";
    new_argv[2] = argv[0];
    new_argv[3] = fd_path;
    for (int i = 1; i < argc; i++) {
        new_argv[3 + i] = argv[i];
    }
    new_argv[3 + argc] = NULL;

    execve(qemu_path, new_argv, environ);
    fprintf(stderr, "[doubao-dlc-capsule] execve(%s) failed: %s\n", qemu_path, strerror(errno));
    free(new_argv);
    close(mfd);
    return 127;
}
