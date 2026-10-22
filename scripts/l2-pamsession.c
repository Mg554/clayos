/* l2-pamsession -- open a REAL logind session for an account, and hold it.
 *
 * WHY A PROGRAM AND NOT `su`.
 *
 * The screen time is counted from logind's sessions: a session has to
 * EXIST, with the child's own account as its owner, for the counter to
 * have anything to count. `su` would make one -- and `su` is on the
 * list of commands no committed script may run, because the rule is
 * that nothing in this repository reaches for root on the maintainer's
 * server, and a script that has to break its own rule is a script that
 * has to be explained.
 *
 * So the session is opened the way the SYSTEM opens one: through PAM.
 * pam_systemd is in the session stack, and its pam_sm_open_session
 * creates the logind session -- so the session this program opens is a
 * real one, with the same owner, the same lifetime and the same
 * accounting as a session from a greeter.
 *
 * USAGE
 *     l2-pamsession <user> <seconds>
 *
 * The program opens the session, sleeps for the given number of
 * seconds, and closes it. Its exit status is 0 when the session was
 * opened and 6 when it was refused.
 *
 * WHY IT IS BUILT IN THE BUILD CONTAINER. A compiler in the guest image
 * would put a build environment on every user's machine to measure one
 * thing.
 */

#include <security/pam_appl.h>
#include <security/pam_modules.h>

#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <unistd.h>

int main(int argc, char **argv) {
    struct pam_conv conv;
    pam_handle_t *pam = NULL;
    int seconds = 30;
    int result;

    if (argc < 2) {
        fprintf(stderr, "usage: %s <user> [seconds]\n", argv[0]);
        return 2;
    }
    if (argc > 2) {
        seconds = atoi(argv[2]);
        if (seconds < 1) {
            seconds = 1;
        }
    }

    /* The conversation is never used: this program authenticates with
     * PAM_ACCOUNT, which asks the ACCOUNT question and not the
     * PASSWORD one. No password is asked for and none can be given. */
    memset(&conv, 0, sizeof(conv));

    result = pam_start("login", argv[1], &conv, &pam);
    if (result != PAM_SUCCESS) {
        fprintf(stderr, "l2-pamsession: PAM could not be started for %s\n", argv[1]);
        return 3;
    }

    result = pam_acct_mgmt(pam, 0);
    if (result != PAM_SUCCESS) {
        pam_end(pam, result);
        return 6;
    }

    /* THIS is the line that matters: pam_systemd's pam_sm_open_session
     * creates the logind session, and it is what the screen-time
     * counter reads. */
    result = pam_open_session(pam, 0);
    if (result != PAM_SUCCESS) {
        fprintf(stderr, "l2-pamsession: the session for %s was refused\n", argv[1]);
        pam_end(pam, result);
        return 6;
    }

    /* And the session is closed again, so the guest is not left with a
     * session nobody asked for. */
    sleep((unsigned int) seconds);
    pam_close_session(pam, 0);
    pam_end(pam, PAM_SUCCESS);
    return 0;
}
