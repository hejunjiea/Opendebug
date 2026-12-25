#include <arpa/inet.h>
#include <errno.h>
#include <fcntl.h>
#include <glob.h>
#include <limits.h>
#include <netinet/in.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/select.h>
#include <sys/socket.h>
#include <sys/stat.h>
#include <sys/time.h>
#include <unistd.h>

static int is_executable(const char *path) {
    return path && access(path, X_OK) == 0;
}

static int probe_tcp_loopback(const char *value) {
    char *end = NULL;
    long parsed;
    int fd;
    int flags;
    int rc;
    int so_error = 0;
    socklen_t so_length = sizeof(so_error);
    fd_set write_set;
    struct timeval timeout;
    struct sockaddr_in address;

    if (!value || !*value) return 0;
    errno = 0;
    parsed = strtol(value, &end, 10);
    if (errno != 0 || !end || *end != '\0' || parsed < 1 || parsed > 65535) return 0;

    fd = socket(AF_INET, SOCK_STREAM, 0);
    if (fd < 0) return 0;

    flags = fcntl(fd, F_GETFL, 0);
    if (flags < 0 || fcntl(fd, F_SETFL, flags | O_NONBLOCK) < 0) {
        close(fd);
        return 0;
    }

    memset(&address, 0, sizeof(address));
    address.sin_family = AF_INET;
    address.sin_port = htons((unsigned short)parsed);
    address.sin_addr.s_addr = htonl(INADDR_LOOPBACK);

    rc = connect(fd, (struct sockaddr *)&address, sizeof(address));
    if (rc != 0 && errno != EINPROGRESS) {
        close(fd);
        return 0;
    }

    if (rc != 0) {
        FD_ZERO(&write_set);
        FD_SET(fd, &write_set);
        timeout.tv_sec = 1;
        timeout.tv_usec = 0;
        rc = select(fd + 1, NULL, &write_set, NULL, &timeout);
        if (rc <= 0) {
            close(fd);
            return 0;
        }
        if (getsockopt(fd, SOL_SOCKET, SO_ERROR, &so_error, &so_length) != 0 || so_error != 0) {
            close(fd);
            return 0;
        }
    }

    close(fd);
    return 1;
}

static int is_valid_jbroot(const char *root) {
    char odebugd[PATH_MAX];
    char rescue[PATH_MAX];
    if (snprintf(odebugd, sizeof(odebugd), "%s/usr/bin/odebugd", root) >= (int)sizeof(odebugd)) return 0;
    if (snprintf(rescue, sizeof(rescue), "%s/usr/libexec/odebug-rescue", root) >= (int)sizeof(rescue)) return 0;
    return is_executable(odebugd) && access(rescue, R_OK) == 0;
}

static long long root_score(const char *root) {
    char binary[PATH_MAX];
    struct stat st;
    if (snprintf(binary, sizeof(binary), "%s/usr/bin/odebugd", root) >= (int)sizeof(binary)) return -1;
    if (stat(binary, &st) != 0) return -1;
    return (long long)st.st_mtime;
}

static int consider_root(const char *root, char *best, size_t best_size, long long *best_score) {
    long long score;
    if (!root || !is_valid_jbroot(root)) return 0;
    score = root_score(root);
    if (score > *best_score || (score == *best_score && strcmp(root, best) > 0)) {
        if (snprintf(best, best_size, "%s", root) >= (int)best_size) return 0;
        *best_score = score;
    }
    return 1;
}

static int find_jbroot(char *best, size_t best_size) {
    static const char *patterns[] = {
        "/private/var/containers/Bundle/Application/.jbroot-*",
        "/var/containers/Bundle/Application/.jbroot-*",
    };
    long long best_score = -2;
    int found = 0;
    size_t pi;

    const char *env_root = getenv("ODEBUG_RESCUE_JBROOT");
    if (consider_root(env_root, best, best_size, &best_score)) found = 1;

    for (pi = 0; pi < sizeof(patterns) / sizeof(patterns[0]); pi++) {
        glob_t matches;
        size_t i;
        memset(&matches, 0, sizeof(matches));
        if (glob(patterns[pi], GLOB_NOSORT, NULL, &matches) != 0) continue;
        for (i = 0; i < matches.gl_pathc; i++) {
            if (consider_root(matches.gl_pathv[i], best, best_size, &best_score)) found = 1;
        }
        globfree(&matches);
    }
    return found;
}

int main(int argc, char **argv) {
    char root[PATH_MAX] = {0};
    char script[PATH_MAX];
    char shell[PATH_MAX];
    char **child_argv;
    int i;

    /* Small native health probe used by the shell rescue helper. It avoids relying
       on nc, lsof or bash /dev/tcp being present in every Procursus bootstrap. */
    if (argc == 3 && strcmp(argv[1], "--probe-port") == 0) {
        return probe_tcp_loopback(argv[2]) ? 0 : 1;
    }

    if (!find_jbroot(root, sizeof(root))) {
        fprintf(stderr, "odebug-rescue-launcher: cannot locate an active jbroot\n");
        return 1;
    }
    if (snprintf(script, sizeof(script), "%s/usr/libexec/odebug-rescue", root) >= (int)sizeof(script) ||
        snprintf(shell, sizeof(shell), "%s/bin/sh", root) >= (int)sizeof(shell)) {
        fprintf(stderr, "odebug-rescue-launcher: jbroot path is too long\n");
        return 1;
    }
    if (!is_executable(shell)) {
        if (snprintf(shell, sizeof(shell), "%s/usr/bin/sh", root) >= (int)sizeof(shell) ||
            !is_executable(shell)) {
            if (!is_executable("/bin/sh")) {
                fprintf(stderr, "odebug-rescue-launcher: no executable shell found for %s\n", root);
                return 1;
            }
            snprintf(shell, sizeof(shell), "/bin/sh");
        }
    }

    setenv("ODEBUG_RESCUE_JBROOT", root, 1);
    child_argv = calloc((size_t)argc + 2, sizeof(char *));
    if (!child_argv) {
        fprintf(stderr, "odebug-rescue-launcher: allocation failed\n");
        return 1;
    }
    child_argv[0] = shell;
    child_argv[1] = script;
    for (i = 1; i < argc; i++) child_argv[i + 1] = argv[i];
    child_argv[argc + 1] = NULL;

    execv(shell, child_argv);
    fprintf(stderr, "odebug-rescue-launcher: execv(%s) failed: %s\n", shell, strerror(errno));
    free(child_argv);
    return 1;
}
