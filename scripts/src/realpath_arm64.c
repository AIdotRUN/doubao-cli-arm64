#define _GNU_SOURCE
#include <errno.h>
#include <limits.h>
#include <stdbool.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

/* Lightweight native ARM64 realpath fallback compatible with common GNU/uutils flags */
int main(int argc, char **argv) {
    bool zero = false;
    bool quiet = false;
    int first_path = 1;

    for (int i = 1; i < argc; i++) {
        if (strcmp(argv[i], "--") == 0) {
            first_path = i + 1;
            break;
        }
        if (strcmp(argv[i], "--version") == 0) {
            printf("realpath (doubao-cli-arm64 native fallback) 1.0.0\n");
            return 0;
        }
        if (strcmp(argv[i], "--help") == 0) {
            printf("Usage: realpath [OPTION]... FILE...\n");
            return 0;
        }
        if (strcmp(argv[i], "-z") == 0 || strcmp(argv[i], "--zero") == 0) {
            zero = true;
            first_path = i + 1;
            continue;
        }
        if (strcmp(argv[i], "-q") == 0 || strcmp(argv[i], "--quiet") == 0) {
            quiet = true;
            first_path = i + 1;
            continue;
        }
        if (strcmp(argv[i], "-e") == 0 || strcmp(argv[i], "--canonicalize-existing") == 0 ||
            strcmp(argv[i], "-m") == 0 || strcmp(argv[i], "--canonicalize-missing") == 0) {
            first_path = i + 1;
            continue;
        }
        if (argv[i][0] == '-' && argv[i][1] != '\0') {
            first_path = i + 1;
            continue;
        }
        first_path = i;
        break;
    }

    if (first_path >= argc) {
        if (!quiet) {
            fprintf(stderr, "realpath: missing operand\n");
        }
        return 1;
    }

    int rc = 0;
    for (int i = first_path; i < argc; i++) {
        char resolved[PATH_MAX];
        if (!realpath(argv[i], resolved)) {
            if (!quiet) {
                fprintf(stderr, "realpath: %s: %s\n", argv[i], strerror(errno));
            }
            rc = 1;
            continue;
        }
        fputs(resolved, stdout);
        putchar(zero ? '\0' : '\n');
    }
    return rc;
}
