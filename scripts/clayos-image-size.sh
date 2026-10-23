#!/bin/bash
# clayos-image-size.sh — THE ONE rule for how many MB the ext4 image gets.
#
# ONE RULE, IN ONE PLACE. The shared builder is the only place that makes the
# image, and the mutation harnesses rebuild that same image from that same
# staged tree, so they all ask this script instead of each carrying its own
# default that drifts from the tree it must hold (measured: L1 r2 died in
# mkfs.ext4 with "__populate_fs: Could not allocate block ... 200toonie
# _desc_ru.ogg" -- the app catalogue moved the tree to 5.4 GB while the image
# stayed at a remembered 4096).
#
# THE RULE. The image is the size of what it carries, with room to breathe:
# the staged tree measured with du (MB, rounded up) times 1.2, plus 256 MB for
# the guest's own writes, the ext4 journal and inode overhead. Not a guess about
# how big an image "should" be: an arithmetic that follows whatever tree is
# handed to it.
#
# THE KNOB. A caller that wants to force an exact size exports CLAYOS_IMAGE_MB
# and it wins -- the knob exists for a measured need, not as a second default.
#
# usage: clayos-image-size.sh <staged-tree>
# prints exactly one number, in MB, for mkfs.ext4 (the size argument is "N M").
set -euo pipefail

tree=${1:?"usage: clayos-image-size.sh <staged-tree>"}
if [ -n "${CLAYOS_IMAGE_MB:-}" ]; then
	printf '%s\n' "$CLAYOS_IMAGE_MB"
else
	du -sm "$tree" | awk '{ printf "%d\n", $1 * 1.2 + 256 }'
fi
