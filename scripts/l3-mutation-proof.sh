#!/bin/bash
# l3-mutation-proof.sh — prove that an L3 gate check can FAIL.
#
# WHAT IT IS. A gate that has never been seen to fail might not be able to. For
# each named mutation this script applies a change to the STAGED TREE (not to
# the instrument), rebuilds the image from it with mkfs.ext4, boots it, and
# reports WHICH NAMED CHECKS failed. The point is the name: the mutation table
# has to say which check broke, so the mutation and the check are in one run.
#
# IT IS NOT THE GATE. The gate is scripts/verify-l3.sh, unchanged, and it is
# what the milestone is judged by; this is the instrument that shows its checks
# bite.
#
# ONE MUTATION PER BOOT, ONE QEMU AT A TIME, WAITED FOR BY THE PIDFILE (the
# supervisor's rule, note C2-21 and its L3 repeats): no pattern matching, no
# polling loop that could start a run inside a check.
#
# The mutations each target the check supervisor note 2 item D was written for:
#
#   default-locale-forced-ar
#                        the builder pushes an Arabic default -> the
#                        default half of "the locales the product
#                        declares are generated and the default stays
#                        C.UTF-8" says what was set up behind the
#                        user's back (note 14: the carrier is the
#                        GENERATED locale ar_JO.UTF-8 plus LANGUAGE=ar;
#                        the system default stays C.UTF-8)
#   extra-locale-line    an undeclared locale line is enabled behind the
#                        product's one declaration -> the same named
#                        check fails on the /etc/locale.gen half
#                        (note 14 item 4a)
#   catalogue-group-off  an L3 entry moves to a wrong age group -> the hub's
#                        own module disagrees with the catalogue
#   desktop-file-gone    a catalogue entry whose app is not there -> the hub
#                        hides it and the launch checks fail BY NAME
#   family-allows-all    the ACL's deny branch is neutered -> the KERNEL no
#                        longer refuses the strict child
#   firewall-table-empty the nftables rules never applied -> the off-internet
#                        child reaches the test host, and only the counter
#                        refusal that measured NOTHING is left
#   family-language-dropped
#                        `add --language ar` is ignored -> every Arabic launch
#                        refuses to guess and fails with the child's language
#   zim-bundled          a .zim file is in the image -> the Kiwix check says so
#   thonny-seed-english  the first-run seed writes the base language -> the
#                        Arabic child's Thonny is English again and the proof
#                        fails by name (note 17 item 3; the expected code is
#                        derived from the installed package, so a constant
#                        can drift without anyone deciding to)
#
# A mutation is PROVEN only when EVERY check it names fails by name. A check
# that never reported is not a bite: nothing was measured.
#
# usage: l3-mutation-proof.sh [mutation-name ...]
set -uo pipefail
export LC_ALL=C

here=$(cd "$(dirname "$0")" && pwd)
project_root=$(cd "$here/.." && pwd)
work_root=${CLAYOS_L3_WORK:-/mnt/WD/clayos-work}
mkdir -p "$work_root" || exit 1

pidfile="$work_root/l3mutation/qemu.pid"
mkdir -p "$(dirname "$pidfile")"
wait_for_previous_boot() {
	[ -f "$pidfile" ] || return 0
	local old
	old=$(cat "$pidfile" 2>/dev/null) || return 0
	[ -n "$old" ] || return 0
	kill -0 "$old" 2>/dev/null || return 0
	printf 'waiting for the previous boot (pid %s)\n' "$old"
	while kill -0 "$old" 2>/dev/null; do sleep 2; done
}

dockerfile_sha=$(sha256sum "$project_root/build-env/Dockerfile" 2>/dev/null | cut -c1-12)
build_image=${CLAYOS_BUILD_IMAGE:-clayos-build-env:${dockerfile_sha:-nodigest}}

# The staged tree of a base image BUILD, untouched, mutated one way at a time.
# The tree is the CLONE's OWN staged tree: it has /dev/null and friends in it,
# and only root can create those, which is why it is not copied.
# The clone is REUSED only when it is this HEAD's: a second run used to die in
# `git clone` into the existing directory. A stale one is removed inside the
# build container, because the staged tree's files belong to the container's root.
clone_dir="$work_root/l3mutation/clone"
head_now=$(git -C "$project_root" rev-parse HEAD)
if [ -d "$clone_dir" ] && [ "$(git -C "$clone_dir" rev-parse HEAD 2>/dev/null)" != "$head_now" ]; then
	"$clone_dir/scripts/in-build-env.sh" --root --image "$build_image" --repo "$clone_dir" -- \
		rm -rf /clayos/build >/dev/null 2>&1
	rm -rf "$clone_dir" || { printf 'could not remove the stale clone %s\n' "$clone_dir"; exit 1; }
fi
if [ ! -d "$clone_dir/build/rootfs/usr/bin" ]; then
	rm -rf "$clone_dir"
	git clone --quiet --no-hardlinks "$project_root" "$clone_dir" 2>/dev/null || exit 1
	if ! "$clone_dir/scripts/in-build-env.sh" --root --net-admin --image "$build_image" \
		--repo "$clone_dir" -- \
		bash -c "cd /clayos && for p in packages/clayos-base packages/clayos-desktop packages/clayos-desktop-config packages/clayos-learn packages/clayos-learn-hub packages/clayos-family packages/clayos-learn-apps; do (cd \$p && dpkg-buildpackage -us -uc -b) || { echo BUILD FAILED for \$p; exit 1; }; done && mkdir -p /clayos/build && /clayos/scripts/l3-make-rootfs.sh /clayos /clayos/build/rootfs /clayos/build/base.img" \
		>"$work_root/l3mutation/base-build.log" 2>&1; then
		printf 'the base image could not be built; see %s\n' "$work_root/l3mutation/base-build.log"
		exit 1
	fi
fi
tree="$clone_dir/build/rootfs"

# The guest password and the report ports are the gate's own flows; the
# instrument borrows them so a report is shaped EXACTLY like the gate's.
guest_pw=$(tr -dc 'A-Za-z0-9' </dev/urandom | head -c 24)
cred_file="$work_root/l3mutation/guest-pass"

boot_and_collect() { # out-file, seconds, image-file
	local out=$1 secs=$2 boot_image=$3
	local kern initrd
	kern=$(find "$tree/boot" -maxdepth 1 -name 'vmlinuz-*' 2>/dev/null | sort | head -1)
	initrd=$(find "$tree/boot" -maxdepth 1 -name 'initrd.img-*' 2>/dev/null | sort | head -1)
	if [ -z "$kern" ] || [ -z "$initrd" ]; then
		printf 'no kernel or initrd in the staged tree\n' >"$out"
		return 1
	fi
	# The password is QEMU's INPUT only. path= is QEMU's OUTPUT and is opened with
	# truncation: the gate's r3 had path=$cred_file and the guest read 0 bytes, so
	# every login failed and EVERY check "bit" for that one reason.
	(umask 077; printf '%s\n' "$guest_pw" >"$cred_file")
	if [ "$(wc -c <"$cred_file")" -lt 8 ]; then
		printf 'the credential file is not a password before qemu starts\n' >"$out"
		return 1
	fi
	printf '%s\n' "$$" >"$pidfile"
	timeout --kill-after=30 "$secs" qemu-system-x86_64 \
		-accel kvm -m 3072 -smp 2 -nographic -display none -no-reboot \
		-kernel "$kern" -initrd "$initrd" \
		-append "root=/dev/vda rw console=ttyS0 systemd.unit=graphical.target" \
		-chardev "file,id=clayosreport,path=$out" \
		-device virtio-serial-pci -device virtserialport,chardev=clayosreport,name=clayos-report \
		-chardev "file,id=clayoscred,path=/dev/null,input-path=$cred_file" \
		-device virtserialport,chardev=clayoscred,name=clayos-cred \
		-audiodev none,id=snd0 -device intel-hda -device hda-duplex,audiodev=snd0 \
		-vga none -device virtio-gpu-pci \
		-drive "file=$boot_image,if=virtio,format=raw" \
		>"$(dirname "$out")/console-$(basename "$out" .txt).log" 2>&1 &
	qemu_pid=$!
	local waited=0
	while kill -0 "$qemu_pid" 2>/dev/null; do
		sleep 5
		waited=$((waited + 5))
		[ "$waited" -ge 1800 ] && break
	done
	wait "$qemu_pid" 2>/dev/null
	rm -f "$pidfile"
	qemu_pid=""
	[ -s "$out" ]
}

# --- the mutations --------------------------------------------------------------------
# Each returns, on stdout, the NAMED checks it is expected to break.
apply_mutation() { # name, tree-dir
	local name=$1 tree_dir=$2
	local helper="$tree_dir/usr/libexec/clayos-family/helper"
	case "$name" in

	default-locale-forced-ar)
		#: Note 4 item 5: the image fixture is GONE, so the old mutation has a
		#: new subject. What update-locale WRITES (/etc/default/locale, and
		#: /etc/locale.conf and /etc/environment with it) is the mutated
		#: product now: the default is pushed in Arabic, exactly what the
		#: gate says no one may do, and the checks read those files and the
		#: app environments and say so.
		for file_ in "$tree_dir/etc/default/locale" "$tree_dir/etc/locale.conf" "$tree_dir/etc/environment"; do
			if [ -f "$file_" ]; then
				python3 - "$file_" <<'PYEOF'
import sys
path = sys.argv[1]
text = open(path, encoding="utf-8").read()
if "C.UTF-8" not in text:
    sys.exit("no C.UTF-8 in %s -- nothing to mutate" % path)
open(path, "w", encoding="utf-8").write(text.replace("C.UTF-8", "ar_AE.UTF-8"))
print("MUTATION: the default is pushed in Arabic in %s" % path, file=sys.stderr)
PYEOF
			fi
		done
		printf "the locales the product declares are generated and the default stays C.UTF-8\n"
		;;

	extra-locale-line)
		#: NOTE 14 item 4a: the product declares EXACTLY ONE locale, so ONE
		#: undeclared locale line enabled in the image fails the declared-set
		#: check by name. The mutation appends the line to the staged tree's
		#: /etc/locale.gen (the file the newer clayos-base postinst owns):
		#: the check reads the enabled lines, the guest reads the mismatch,
		#: and nothing about the default is touched.
		if [ -f "$tree_dir/etc/locale.gen" ] && grep -qE '^[[:space:]]*en_US\.UTF-8[[:space:]]+UTF-8([[:space:]]|$)' "$tree_dir/etc/locale.gen"; then
			printf 'extra-locale-line: en_US.UTF-8 is already enabled in the tree; the mutation changed nothing\n' >&2
			return 1
		fi
		mkdir -p "$tree_dir/etc"
		if [ ! -f "$tree_dir/etc/locale.gen" ]; then
			printf 'extra-locale-line: /etc/locale.gen does not exist in the tree (the product did not declare its locale); the mutation changed nothing\n' >&2
			return 1
		fi
		printf 'en_US.UTF-8 UTF-8  # MUTATION (extra-locale-line): an undeclared locale\n' >>"$tree_dir/etc/locale.gen"
		if ! grep -qE 'en_US\.UTF-8[[:space:]]+UTF-8' "$tree_dir/etc/locale.gen"; then
			printf 'extra-locale-line: the append did not land\n' >&2
			return 1
		fi
		printf 'MUTATION: en_US.UTF-8 is enabled next to the declared ar_JO.UTF-8\n' >&2
		printf "the locales the product declares are generated and the default stays C.UTF-8\n"
		;;

	catalogue-group-off)
		#: KTouch's entry moves into the WRONG age group, in the package's own
		#: catalogue: the hub's own module reads 8 valid entries, and one of them
		#: disagrees with the age groups this milestone promises.
		catalog="$tree_dir/usr/share/clayos-learn/catalog.d/ktouch.json"
		python3 - "$catalog" <<'PYEOF'
import json, sys
path = sys.argv[1]
data = json.load(open(path, encoding="utf-8"))
assert sorted(data["groups"]) == ["explorers", "makers"], data["groups"]
data["groups"] = ["little", "grownups"]  # MUTATION: the wrong groups
json.dump(data, open(path, "w", encoding="utf-8"), ensure_ascii=False)
print("MUTATION: ktouch's groups are little+grownups", file=sys.stderr)
PYEOF
		printf 'every L3 catalogue entry is valid in the right age groups\n'
		;;

	desktop-file-gone)
		#: The entry's app has no desktop file, exactly the case the catalogue has
		#: to handle: the hub hides the entry, and the LAUNCH checks fail BY NAME.
		rm -f "$tree_dir/usr/share/applications/org.kde.gcompris.desktop"
		printf 'the hub shows every L3 entry under its group\norg.kde.gcompris.desktop launches in the session in English\norg.kde.gcompris.desktop launches in the language its child set (Arabic)\norg.kde.gcompris.desktop the Arabic proof that its toolkit can give\n'
		;;

	hub-row-activation-dropped)
		#: L3 review C3: the hub's rows were labels and no package launched
		#: anything. This mutation drops the row-activated connection, so the
		#: child's AT-SPI do_action on the row does nothing, the app the hub
		#: should have started never appears, and the guest check fails by name
		#: on its own measurement (not on a missing report).
		hub="$tree_dir/usr/lib/python3/dist-packages/clayos_learn/hub.py"
		if [ ! -f "$hub" ]; then
			printf 'hub-row-activation-dropped: %s is not in the tree\n' "$hub" >&2
			return 2
		fi
		python3 - "$hub" <<'PYEOF'
import sys
path = sys.argv[1]
lines = open(path, encoding="utf-8").read().splitlines(keepends=True)
start = None
for i, line in enumerate(lines):
    if '"row-activated"' in line or "'row-activated'" in line:
        start = i
        break
if start is None:
    sys.exit("the row-activated connection is not in %s; there is no row "
             "activation to drop" % path)
depth = 0
end = start
for j in range(start, len(lines)):
    depth += lines[j].count("(") - lines[j].count(")")
    end = j
    if depth <= 0:
        break
indent = lines[start][:len(lines[start]) - len(lines[start].lstrip())]
lines[start:end + 1] = [indent + "pass  # MUTATION: the row activation is dropped\n"]
open(path, "w", encoding="utf-8").writelines(lines)
print("MUTATION: the hub's row-activated connection is dropped", file=sys.stderr)
PYEOF
		printf 'activating a hub row opens the app in Arabic\n'
		;;

	hub-carrier-dropped)
		#: The Arabic carrier is the one note 14 measured: LC_ALL removed,
		#: LC_MESSAGES=ar_JO.UTF-8, LANGUAGE=ar. This mutation changes the
		#: locale to C.UTF-8, so the app the hub starts is not Arabic. The
		#: guest check reads the child's /proc/<pid>/environ and fails on the
		#: LC_MESSAGES line it finds.
		launch_file="$tree_dir/usr/lib/python3/dist-packages/clayos_learn/launch.py"
		hub="$tree_dir/usr/lib/python3/dist-packages/clayos_learn/hub.py"
		python3 - "$launch_file" "$hub" <<'PYEOF'
import os, sys
hits = 0
for path in sys.argv[1:]:
    if not os.path.exists(path):
        continue
    text = open(path, encoding="utf-8").read()
    if "ar_JO.UTF-8" not in text:
        continue
    open(path, "w", encoding="utf-8").write(text.replace("ar_JO.UTF-8", "C.UTF-8"))
    hits += 1
if hits == 0:
    sys.exit("ar_JO.UTF-8 is in neither launch.py nor hub.py; the Arabic "
             "carrier is not where the tests contract says it is")
print("MUTATION: the Arabic carrier's locale is C.UTF-8", file=sys.stderr)
PYEOF
		printf 'activating a hub row opens the app in Arabic\n'
		;;

	family-allows-all)
		#: The ACL's deny branch is neutered, so a blocked app is set to
		#: r-x like an allowed one: exec as the STRICT child must then
		#: SUCCEED, which is the refusal check's failure. The anchor is the
		#: helper's own deny line, and the assert makes the anchor proveable.
		python3 - "$helper" <<'PYEOF'
import sys
path = sys.argv[1]
text = open(path, encoding="utf-8").read()
old = 'command = ["setfacl", "-m", "u:%s:---" % user, path]'
new = 'command = ["setfacl", "-m", "u:%s:r-x" % user, path]  # MUTATION: deny is allow'
assert text.count(old) == 1, "the deny anchor is not in the helper"
open(path, "w", encoding="utf-8").write(text.replace(old, new, 1))
print("MUTATION: the ACL deny branch grants r-x like the allow branch", file=sys.stderr)
PYEOF
		printf 'the strict child cannot run the blocked app\n'
		;;

	family-tryexec-dropped)
		#: The helper takes the FIRST Exec word and NOTHING ELSE -- the L3
		#: defect (Freebuff review #1). Thonny's entry has Exec=the wrapper
		#: and TryExec=/usr/bin/thonny, so the deny ACL lands on the wrapper
		#: and the real program stays executable for the strict child: the
		#: new check reads getfacl on /usr/bin/thonny and the exit code of
		#: exec'ing it as that child, and must fail by name.
		python3 - "$helper" <<'PYEOF'
import sys
path = sys.argv[1]
text = open(path, encoding="utf-8").read()
start = text.index("def app_executables(")
end = text.index("\ndef ", start + 1)
body = text[start:end]
if "TryExec" not in body:
    sys.exit("the mutation's target no longer mentions TryExec; nothing to drop")
replacement = '''def app_executables(desktop_id: str) -> List[str]:
    """MUTATION: the L3 defect -- only the first Exec word is returned."""
    path = os.path.join("/usr/share/applications", desktop_id)
    try:
        with open(path, "r", encoding="utf-8") as handle:
            for line in handle:
                line = line.strip()
                if not line.startswith("Exec="):
                    continue
                command = line[len("Exec="):].strip()
                if not command:
                    return []
                parts = command.split()
                if not parts:
                    return []
                program = parts[0]
                if program.startswith("/"):
                    return [program] if os.path.exists(program) else []
                found = shutil.which(program)
                return [found] if found else []
    except OSError:
        return []
    return []
'''
open(path, "w", encoding="utf-8").write(text[:start] + replacement + text[end:])
print("MUTATION: app_executables returns only the first Exec word (TryExec dropped)", file=sys.stderr)
PYEOF
		printf 'a blocked Thonny leaves /usr/bin/thonny without execute for the strict child\n'
		;;

	firewall-table-empty)
		#: The helper applies an EMPTY rule set: the table is deleted and nothing
		#: is in it, so the off-internet child's connection is not refused by
		#: nftables — and the counter that the check reads measures nothing.
		python3 - "$helper" <<'PYEOF'
import sys
path = sys.argv[1]
text = open(path, encoding="utf-8").read()
old = 'script = "\\n".join(nft_rules_for(policies))'
new = 'script = ""  # MUTATION: the rules are never applied'
assert text.count(old) == 1, "the rule-site anchor is not in the helper"
open(path, "w", encoding="utf-8").write(text.replace(old, new, 1))
print("MUTATION: the nftables script is empty", file=sys.stderr)
PYEOF
		printf 'the off-internet child cannot reach the test host\n'
		;;

	family-language-dropped)
		#: The helper forgets the language a parent gives at `add`: every child
		#: is created in English. The Arabic launch reads the child's OWN policy,
		#: so it must refuse to guess and fail with "language=en".
		python3 - "$helper" <<'PYEOF'
import sys
path = sys.argv[1]
text = open(path, encoding="utf-8").read()
old = "policy = policy_module.default_policy(user, group=group, language=language)"
new = 'policy = policy_module.default_policy(user, group=group, language="en")  # MUTATION'
assert text.count(old) == 1, "the add anchor is not in the helper"
open(path, "w", encoding="utf-8").write(text.replace(old, new, 1))
print("MUTATION: add ignores --language", file=sys.stderr)
PYEOF
		for d in org.kde.gcompris.desktop tuxpaint.desktop org.kde.ktouch.desktop org.kde.kturtle.desktop \
			org.kde.kbruch.desktop org.kde.kgeography.desktop org.thonny.Thonny.desktop org.kde.marble.desktop; do
			printf '%s launches in the language its child set (Arabic)\n' "$d"
		done
		;;

	zim-bundled)
		#: Content sneaks into the image: one .zim file. The brief says the reader
		#: ships and the content does not.
		install -d "$tree_dir/usr/share/kiwix"
		printf 'ZIM\0mutation\n' >"$tree_dir/usr/share/kiwix/mutation.zim"
		printf 'the Kiwix reader is installed with no content bundled\n'
		;;

	thonny-seed-english)
		#: note 17 item 3: the wrapper clayos-learn-apps ships seeds Thonny's own
		#: Arabic code ("ar_AR" — its languages.py mapping and the
		#: thonny/locale/ar_AR catalogue in the built package) into an Arabic
		#: child's first configuration, and the L3 proof derives the expected code
		#: from the INSTALLED package at run time, never a constant. When the seed
		#: writes the base language instead, the Arabic child's Thonny is English
		#: again ("Language: English", r14) and the proof fails BY NAME. The
		#: English child is untouched by either: the wrapper seeds only under
		#: LANGUAGE starting with ar.
		w="$tree_dir/usr/libexec/clayos-learn-apps/thonny-first-run"
		if [ ! -f "$w" ]; then
			printf 'thonny-seed-english: the wrapper is not in the tree; the mutation changed nothing\n' >&2
			return 2
		fi
		python3 - "$w" <<'PYEOF'
import sys
path = sys.argv[1]
text = open(path, encoding="utf-8").read()
seed = "printf '[general]\\nlanguage = ar_AR\\n'"
if seed not in text:
    sys.exit("the seed line is not in %s where the wrapper ships it" % path)
open(path, "w", encoding="utf-8").write(text.replace(seed, "printf '[general]\\nlanguage = en_US\\n'", 1))
print("MUTATION: the first-run seed writes the base language for an Arabic child", file=sys.stderr)
PYEOF
		if ! grep -q "language = en_US" "$w"; then
			printf 'thonny-seed-english: the replace did not land\n' >&2
			return 2
		fi
		printf '%s the Arabic proof that its toolkit can give\n' org.thonny.Thonny.desktop
		;;

	*)
		printf 'unknown mutation %s\n' "$name" >&2
		return 2
		;;
	esac
}

ALL_MUTATIONS="default-locale-forced-ar extra-locale-line catalogue-group-off desktop-file-gone hub-row-activation-dropped hub-carrier-dropped family-allows-all family-tryexec-dropped firewall-table-empty family-language-dropped zim-bundled thonny-seed-english"
mutations=${*:-"$ALL_MUTATIONS"}

rc=0
for m in $mutations; do
	printf '\n=== mutation %s ===\n' "$m"
	wait_for_previous_boot

	backup="$work_root/l3mutation/backup-$m"
	rm -rf "$backup"
	mkdir -p "$backup/manifest.d"
	: >"$backup/manifest"
	# Back up EVERY file this run's mutations may touch, so the next mutation
	# starts from the product and not from the last mutation.
	for f in \
		usr/libexec/clayos-family/helper \
		usr/share/clayos-learn/catalog.d/ktouch.json \
		usr/share/applications/org.kde.gcompris.desktop \
		usr/libexec/clayos-learn-apps/thonny-first-run \
		usr/lib/python3/dist-packages/clayos_learn/hub.py \
		usr/lib/python3/dist-packages/clayos_learn/launch.py \
		usr/share/kiwix/mutation.zim \
		etc/default/locale \
		etc/locale.conf \
		etc/environment \
		etc/locale.gen; do
		if [ -e "$tree/$f" ]; then
			mkdir -p "$backup/$(dirname "$f")"
			cp -pR "$tree/$f" "$backup/$f"
			echo "$f" >>"$backup/manifest"
		fi
	done

	expected=$(apply_mutation "$m" "$tree") || {
		printf 'mutation %s: the mutation itself failed\n' "$m"
		rc=1
		continue
	}
	printf 'expected to break: %s\n' "$(printf '%s' "$expected" | tr '\n' ',')"

	mut_image="$clone_dir/build/mutated.img"
	# The rebuilt image is the size of the tree it mutates, by the ONE rule in
	# scripts/clayos-image-size.sh (the builder's own rule).
	mb=$("$clone_dir/scripts/in-build-env.sh" --root --image "$build_image" --repo "$clone_dir" -- \
		/clayos/scripts/clayos-image-size.sh /clayos/build/rootfs 2>/dev/null | tail -n 1)
	mb=${mb:-8192}
	rm -f "$mut_image"
	if ! "$clone_dir/scripts/in-build-env.sh" --root --image "$build_image" --repo "$clone_dir" -- \
		mkfs.ext4 -q -F -L clayos -d /clayos/build/rootfs /clayos/build/mutated.img \
		"${mb}M" >"$work_root/l3mutation/mkfs-$m.log" 2>&1; then
		printf 'mutation %s: the image could not be built from the mutated tree\n' "$m"
		tail -3 "$work_root/l3mutation/mkfs-$m.log"
		rc=1
		continue
	fi

	report="$work_root/l3mutation/report-$m.txt"
	: >"$report"
	boot_and_collect "$report" 1800 "$mut_image"

	broken=""
	n_ok=0
	n_never=0
	n_expected=$(printf '%s\n' "$expected" | grep -c .)
	while IFS= read -r c; do
		[ -n "$c" ] || continue
		if printf '%s' "$expected" | grep -qx "$c"; then
			if grep -qF "CHECK FAIL $c ::" "$report"; then
				detail=$(printf '%s' "$(grep -F "CHECK FAIL $c ::" "$report" | head -1)" | sed 's/^CHECK FAIL .* :: //' | cut -c1-140)
				printf '  BITE  %s\n        detail: %s\n' "$c" "$detail"
				broken="$broken $c"
				n_ok=$((n_ok + 1))
			elif grep -qF "CHECK PASS $c ::" "$report"; then
				printf '  STILL PASSING  %s — the mutation did not break it\n' "$c"
			else
				# A check that never reported proves nothing: the run may have died
				# before it for a reason that has nothing to do with the mutation.
				printf '  NEVER REPORTED  %s — NOT a bite: nothing was measured\n' "$c"
				n_never=$((n_never + 1))
			fi
		fi
	done <<EOF
$expected
EOF

	# The files the mutation touched go back, so the NEXT mutation is clean.
	if [ -s "$backup/manifest" ]; then
		while IFS= read -r f; do
			[ -n "$f" ] || continue
			if [ -f "$backup/$f" ]; then
				cp -p "$backup/$f" "$tree/$f"
			else
				rm -f "$tree/$f"
			fi
		done <"$backup/manifest"
	fi
	# A file a mutation CREATES was not there to back up, so it is not in the
	# manifest: it is removed by name, or the next mutation starts from it.
	rm -f "$tree/usr/share/kiwix/mutation.zim"
	rm -rf "$backup" "$mut_image"

	# EVERY expected check must fail BY NAME; one that still passes, or never
	# reported, means this mutation is not proven.
	if [ "$n_ok" -eq "$n_expected" ] && [ "$n_ok" -gt 0 ]; then
		printf 'mutation %s: all %d expected check(s) failed as they should\n' "$m" "$n_ok"
	else
		printf 'mutation %s: NOT PROVEN — %d of %d expected checks failed, %d never reported\n' "$m" "$n_ok" "$n_expected" "$n_never"
		rc=1
	fi
	printf '  other failures this run (allowed to be many, they share a cause): %s\n' \
		"$(grep -E '^CHECK FAIL ' "$report" | sed -E 's/^CHECK FAIL (.*) ::.*/\1/' | tr '\n' ',')"
done

# The BIG files go back, the small evidence stays: the reports, the logs and
# the console captures, each in $work_root/l3mutation.
printf '\nthe clone (and the staged tree) stay in %s until you rm them\n' "$clone_dir"
exit "$rc"
