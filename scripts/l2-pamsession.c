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
 *     l2-pamsession <user> [seconds] [tty]
 *
 * The program opens the session, sleeps for the given number of
 * seconds, and closes it. Its exit status is 0 when the session was
 * opened and 6 when it was refused.
 *
 * THE TTY IS THE DIFFERENCE BETWEEN A SESSION THAT COUNTS AND ONE THAT
 * DOES NOT. The counter counts a session that logind has made ACTIVE,
 * and logind makes a session active when it is the FOREGROUND session
 * of its seat: a session on a VT. The greeter holds seat0 on tty1, so a
 * session WITHOUT a tty waits behind it at "online" and is never
 * counted. A tty is what a getty carries with it when a login happens;
 * the caller names one that is free -- tty7, which the family's access
 * table deliberately does not forbid -- and PAM gives the session the
 * same TTY item a getty does. Everything downstream, the access table
 * and logind's VT, reads the same name.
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
    const char *tty = NULL;
    int result;

    if (argc < 2) {
        fprintf(stderr, "usage: %s <user> [seconds] [tty]\n", argv[0]);
        return 2;
    }
    if (argc > 2) {
        seconds = atoi(argv[2]);
        if (seconds < 1) {
            seconds = 1;
        }
    }
    if (argc > 3 && argv[3][0] != '\0') {
        tty = argv[3];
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

    if (tty != NULL) {
        /* THE ORIGIN AND THE SEAT. The TTY item is what a getty sets
         * for a login on a console: the access table reads it as the
         * origin, and logind reads it as the VT the session claims.
         * Behind the greeter a vt-less session stays at "online" and
         * the counter -- which counts ACTIVE sessions -- counts
         * nothing. */
        result = pam_set_item(pam, PAM_TTY, tty);
        if (result != PAM_SUCCESS) {
            fprintf(stderr, "l2-pamsession: the tty %s could not be set for %s\n",
                    tty, argv[1]);
            pam_end(pam, result);
            return 4;
        }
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
