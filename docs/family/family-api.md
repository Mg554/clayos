# The CLAYOS Family app — the API and the model

**This file is the contract.** L3..L6 call the modules it names and
nothing else, so a change that breaks it is a change that breaks every
milestone after this one, and it has to be made here, in this file,
first.

## The model

A **kid** is a NORMAL Linux account the parent creates in the app:

| | |
|---|---|
| the account | a normal Linux account: its own home directory, its own group, and **not** in the sudo group and **not** in the adm group |
| the age group | one of `little`, `explorers`, `makers`, `grownups` — the SAME ids the L1 hub uses, so a child is not in one group for the family app and in another for the hub |
| the language | `en` or `ar` |

The **parent** is any member of the `sudo` group. Not "the owner of the
machine": a member of the sudo group.

The **policy** of one kid is ONE JSON file:

    /etc/clayos/family/kids.d/<user>.json

written **only** by the root helper. It is `root:root` and `0644` on
purpose: it holds no secret, it is readable so that the hub — running
as the kid — can hide the apps the kid may not use, and so that a
parent can read it with `cat`.

```json
{
 "user": "sara",
 "group": "little",
 "language": "ar",
 "apps": {"org.example.App.desktop": "blocked"},
 "internet": "filtered",
 "resolver": "9.9.9.9",
 "software": "no",
 "terminal": "no",
 "screen_time": "60",
 "ai": "local"
}
```

## The six settings

| setting | values | what enforces it |
|---|---|---|
| `apps` | `allowed` / `blocked` | a POSIX ACL on the app's executable, for that child alone; and the hub hides it |
| `internet` | `on` / `filtered` / `off` | an `nftables` table `inet clayos_family`, by the child's own uid |
| `software` | `no` / `yes` | a polkit rule that denies PackageKit to that child |
| `terminal` | `no` / `yes` | an ACL on every installed terminal emulator, and no shell on the text consoles |
| `screen_time` | minutes a day, or `unlimited` | a root systemd timer that counts the session and ends it at the limit |
| `ai` | `off` / `local` / `remote` | stored and exposed by the API; the NETWORK rule arrives in L6 |

### The values are FIXED, and the same on both sides of the privilege
boundary

`clayos_family.policy` holds the lists, and BOTH the helper and the
backend import it. A list that lived only in the helper would be a list
the backend could not check, and the backend's check is the one that
gives the parent a message without a password prompt.

An app that is **not** named in `apps` is **allowed**. The policy says
what is blocked; a default-deny would need an ACL on every app on the
machine, and would break every app the moment a new one was installed.

### The internet

| mode | what happens |
|---|---|
| `on` | nothing is filtered |
| `filtered` | the child's DNS is sent to `resolver` (udp AND tcp port 53), no other DNS and no DNS-over-TLS (853) may leave |
| `off` | nothing may leave the machine at all |

The rules are in `table inet clayos_family`, in a set of uids per mode,
and the drop is on the OUTPUT hook with `meta skuid`, so it is the
child's own traffic and not anybody else's.

The truth about 443, said plainly: DNS-over-HTTPS (DoH) rides on port
443, and a port cannot tell a DoH request from any other HTTPS request.
So `filtered` makes the child's DNS COHERENT -- every port-53 query,
udp or tcp, leaves only towards the one resolver the parent chose --
and it does not, and cannot, stop a browser that is allowed to reach
the internet from using a DoH service inside that web traffic. What
`filtered` promises is the resolver, not a web filter.

### The AI setting is STORED NOW and ENFORCED IN L6

The `ai` setting is stored and exposed through the API today. The
**network** enforcement of "local only" arrives in L6. The window says
so, and this file says so: a setting that is stored but not yet
enforced must not be shown as if it were a guarantee.

## The privilege boundary

```
the GUI   ─┐
           ├─→ clayos_family.backend ──→ pkexec ──→ /usr/libexec/clayos-family/helper
the CLI   ─┘                                    (root)        │
                                                             └─→ the policy file
                                                                 the ACLs
                                                                 the firewall rules
                                                                 the polkit rule
                                                                 the pam_access rules
                                                                 the screen-time accounting
```

There is ONE privileged program, and it is reached through `pkexec`
under a polkit action of its own, `org.clayos.family.manage`, whose
default is `auth_admin_keep`.

**The action is bound to ONE PROGRAM.** pkexec normally asks about
`org.freedesktop.policykit.exec`, which is the action for running ANY
program as another user. The `org.freedesktop.policykit.exec.path`
annotation binds the action to the family helper, so authorizing it
authorizes the family helper and nothing else. The `exec.argv1`
annotation names the helper's own `--family` flag.

**TWO LOCKS ON THE SAME DOOR.** polkit asks whether the CALLER may run
the helper, and the helper asks whether the caller is a PARENT (a
member of the `sudo` group). A kid is never in that group, so a kid can
neither authorize the helper nor make it act.

**The helper validates every argument.** The user must be a kid it
manages — never root, never the parent calling it, never a system
account — and every value must come from the fixed set. A value that
is not in the set is REFUSED, with a message and not a stack trace.

## The modules

```python
from clayos_family.policy import Policy, default_policy, parse_policy
from clayos_family.backend import Backend, BackendError
```

| | |
|---|---|
| `clayos_family.policy` | WHAT a parent's choice means: the fixed lists, and the policy file format. Imports nothing from the system, so it is testable without root and without a guest. |
| `clayos_family.backend` | the ONE way to ask for a change. Runs as the parent, unprivileged, and asks the root helper through `pkexec` and polkit. |
| `clayos_family.app` | the GTK 4 window. |

### The backend

```python
backend = Backend()
backend.refresh()               # every kid and their policy
backend.kids()                  # the names
backend.get("sara")             # one kid's policy
backend.apps()                  # the apps whose permissions can be set
backend.set("sara", "internet", "off")
backend.add("sara", group="little", language="ar", password=...)
backend.remove("sara")
backend.report("sara")          # their stars, badges and levels
backend.apply()                 # make every policy true again
```

`set` and `add` validate the value BEFORE the call, so a mistake is
refused with a clear message and without a password prompt. The helper
checks it again, because it does not trust the caller.

### The report

`backend.report(user)` reads the kid's own progress store through the
helper. The store is `0600` and belongs to the kid, so the parent is
READING the child's record and the child's record stays the child's.

## What the L2 gate measures

From INSIDE the guest, because the only way to know that a child
cannot run a program is to try, as that child, inside the machine.

For EVERY setting: the forbidden thing is **blocked** for the strict
child, the same thing **works** for the permissive child, and the
**parent is unaffected**. The last one is what catches a rule that is
too broad: a firewall rule that dropped everybody's traffic would block
the strict child perfectly well and would be useless.

## See also

* [the learning plan](../LEARNING-PLAN.md) — the track this belongs to
* [the progress API](../learn/progress-api.md) — the store the report reads
* the ROADMAP, for the milestone
