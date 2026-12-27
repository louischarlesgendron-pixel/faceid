/*
 * pam_faceunlock — optional face check for macOS PAM stacks (sudo, su, ...).
 *
 * Design rule: this module can only ever ADD a way in. It returns PAM_SUCCESS
 * when the helper reports a match, and PAM_IGNORE for everything else
 * (no match, timeout, no camera, no faces enrolled, helper missing, crash).
 * It never returns PAM_AUTH_ERR, so with `auth sufficient` the stack always
 * falls through to Touch ID (pam_tid) and the password.
 *
 * Options:
 *   helper=/path      helper binary (default /usr/local/libexec/faceunlock)
 *   timeout=N         seconds allowed for the camera (default 4, max 10). After a match the
 *                     helper asks you to approve the command, which may take APPROVAL_SECONDS
 *                     more. The helper itself gives up if the camera hangs.
 *   allow_remote      also run for remote sessions (default: skip them)
 */
#include <errno.h>
#include <fcntl.h>
#include <signal.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/stat.h>
#include <sys/types.h>
#include <sys/wait.h>
#include <syslog.h>
#include <time.h>
#include <unistd.h>

#define PAM_SM_AUTH
#include <security/pam_appl.h>
#include <security/pam_modules.h>

#ifdef __APPLE__
#include <Security/AuthSession.h>
#endif

#define DEFAULT_HELPER "/usr/local/libexec/faceunlock"
#define DEFAULT_TIMEOUT 4
#define MAX_TIMEOUT 10
#define APPROVAL_SECONDS 16   /* a little longer than SudoApproval.timeout */

/* Every folder above the helper must belong to root too, or it could be swapped as a whole. */
static int folders_are_trusted(const char *path) {
    char dir[1024];
    if (path[0] != '/' || strlen(path) >= sizeof dir) return 0;
    strcpy(dir, path);
    for (;;) {
        struct stat st;
        char *slash = strrchr(dir, '/');
        if (slash == dir) slash[1] = '\0'; else *slash = '\0';
        if (lstat(dir, &st) != 0 || !S_ISDIR(st.st_mode)) return 0;
        if (st.st_uid != 0 || (st.st_mode & (S_IWGRP | S_IWOTH))) return 0;
        if (dir[1] == '\0') return 1;
    }
}

static int helper_is_trusted(const char *path) {
    struct stat st;
    if (!folders_are_trusted(path)) return 0;
    if (lstat(path, &st) != 0) return 0;                /* a symlink is not a regular file */
    if (!S_ISREG(st.st_mode)) return 0;
    if (st.st_uid != 0) return 0;                       /* must be owned by root */
    if (st.st_mode & (S_IWGRP | S_IWOTH)) return 0;     /* nobody else may modify it */
    return 1;
}

static int is_remote(pam_handle_t *pamh) {
#ifdef __APPLE__
    /* The kernel's own record of the login session. Unlike the variables below, the caller
     * can't remove it: an SSH login has no access to the screen. */
    SecuritySessionId sid = 0;
    SessionAttributeBits bits = 0;
    if (SessionGetInfo(callerSecuritySession, &sid, &bits) != errSessionSuccess) return 1;
    if ((bits & sessionIsRemote) || !(bits & sessionHasGraphicAccess)) return 1;
#endif
    const void *rhost = NULL;
    if (pam_get_item(pamh, PAM_RHOST, &rhost) == PAM_SUCCESS && rhost && *(const char *)rhost) return 1;
    /* sudo keeps SSH_* out of the env by default, but check what PAM sees. */
    if (pam_getenv(pamh, "SSH_CONNECTION") || pam_getenv(pamh, "SSH_TTY")) return 1;
    if (getenv("SSH_CONNECTION") || getenv("SSH_TTY")) return 1;
    return 0;
}

static int run_helper(const char *helper, const char *user, int timeout_s) {
    pid_t pid = fork();
    if (pid < 0) return -1;
    if (pid == 0) {
        char *const argv[] = {(char *)helper, "verify", "--user", (char *)user, NULL};
        char *const envp[] = {"PATH=/usr/bin:/bin:/usr/sbin:/sbin", NULL};   /* clean env */
        int devnull = open("/dev/null", O_RDWR);
        if (devnull >= 0) { dup2(devnull, 0); dup2(devnull, 1); dup2(devnull, 2); }
        execve(helper, argv, envp);
        _exit(127);
    }

    struct timespec start, now;
    clock_gettime(CLOCK_MONOTONIC, &start);
    for (;;) {
        int status = 0;
        pid_t r = waitpid(pid, &status, WNOHANG);
        if (r == pid) return WIFEXITED(status) ? WEXITSTATUS(status) : -1;
        if (r < 0 && errno != EINTR) return -1;
        clock_gettime(CLOCK_MONOTONIC, &now);
        if (now.tv_sec - start.tv_sec >= timeout_s) {
            kill(pid, SIGKILL);
            waitpid(pid, &status, 0);
            return -1;
        }
        usleep(50 * 1000);
    }
}

PAM_EXTERN int pam_sm_authenticate(pam_handle_t *pamh, int flags, int argc, const char **argv) {
    (void)flags;
    const char *helper = DEFAULT_HELPER;
    int timeout_s = DEFAULT_TIMEOUT;
    int allow_remote = 0;

    for (int i = 0; i < argc; i++) {
        if (strncmp(argv[i], "helper=", 7) == 0) helper = argv[i] + 7;
        else if (strncmp(argv[i], "timeout=", 8) == 0) timeout_s = atoi(argv[i] + 8);
        else if (strcmp(argv[i], "allow_remote") == 0) allow_remote = 1;
    }
    if (timeout_s < 1) timeout_s = 1;
    if (timeout_s > MAX_TIMEOUT) timeout_s = MAX_TIMEOUT;

    if (!allow_remote && is_remote(pamh)) return PAM_IGNORE;
    if (getenv("FACEUNLOCK_DISABLE")) return PAM_IGNORE;    /* escape hatch */

    const char *user = NULL;
    if (pam_get_user(pamh, &user, NULL) != PAM_SUCCESS || !user || !*user) return PAM_IGNORE;
    if (strchr(user, '/') || strstr(user, "..")) return PAM_IGNORE;   /* used in a file path */

    if (!helper_is_trusted(helper)) {
        syslog(LOG_AUTHPRIV | LOG_WARNING, "pam_faceunlock: helper %s missing or not root-owned; skipping", helper);
        return PAM_IGNORE;
    }

    int rc = run_helper(helper, user, timeout_s + APPROVAL_SECONDS);
    if (rc == 0) {
        syslog(LOG_AUTHPRIV | LOG_NOTICE, "pam_faceunlock: face match for %s", user);
        return PAM_SUCCESS;
    }
    return PAM_IGNORE;
}

PAM_EXTERN int pam_sm_setcred(pam_handle_t *pamh, int flags, int argc, const char **argv) {
    (void)pamh; (void)flags; (void)argc; (void)argv;
    return PAM_IGNORE;
}
