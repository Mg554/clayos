/* l2-pamcheck -- ask PAM whether an account may have a session.
 *
 * WHY THIS IS A PROGRAM AND NOT A SHELL COMMAND.
 *
 * The origin of a pam_access rule is the PAM ITEM PAM_TTY: for a local
 * login it is the tty the session is on, and the access table is scanned
 * for the first entry that matches the (user, tty) pair. PAM_TTY is NOT
 * the environment variable of the same name -- setting it changes
 * nothing -- so the only way to ask the question the product asks is to
 * ask PAM, with the item set the way a login on that console sets it.
 *
 * A shell that sets PAM_TTY in the environment would measure nothing and
 * would report that the deny does not work. Measured, and it is why this
 * program exists.
 *
 * USAGE
 *     l2-pamcheck <user> [tty]
 *
 * The exit status is 0 when the account may have a session and 6 when it
 * may not, so the caller can use it directly in an `if`.
 *
 * WHY IT IS BUILT IN THE BUILD CONTAINER. A compiler in the guest image
 * would put a build environment on every user's machine to measure one
 * thing, so the binary is compiled where the toolchain already is.
 */

#include <security/pam_appl.h>
#include <security/pam_modules.h>

#include <stdio.h>
#include <string.h>

int main(int argc, char **argv) {
    struct pam_conv conv;
    pam_handle_t *pam = NULL;
    int result;

    if (argc < 2) {
        fprintf(stderr, "usage: %s <user> [tty]\n", argv[0]);
        return 2;
    }

    /* The conversation is never used: this program asks the ACCOUNT
     * question, not the AUTHENTICATION one, so no password is ever
     * asked for and none can be given. */
    memset(&conv, 0, sizeof(conv));

    result = pam_start("login", argv[1], &conv, &pam);
    if (result != PAM_SUCCESS) {
        fprintf(stderr, "l2-pamcheck: PAM could not be started for %s\n", argv[1]);
        return 3;
    }

    if (argc > 2 && argv[2][0] != '\0') {
        /* THE POINT OF THE PROGRAM: the origin is set as the PAM ITEM,
         * which is what a login on that console does. */
        pam_set_item(pam, PAM_TTY, argv[2]);
    }

    result = pam_acct_mgmt(pam, 0);
    pam_end(pam, result);

    if (result == PAM_SUCCESS) {
        return 0;
    }
    /* PAM_PERM_DENIED (6) and PAM_AUTH_ERR (7) both mean "no", and the
     * caller does not care which: the account may not have a session. */
    return 6;
}
