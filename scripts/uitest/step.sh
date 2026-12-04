#!/bin/zsh
# step.sh <name> [id...]: press each id in order, print the windows' tree
# (depth 25, bare structural lines dropped) and save <name>-<n>.png per window,
# downscaled to 700 px. Needs ./axdrive next to it (see README.md).
cd "${0:A:h}" || exit 1
name=$1; shift
for id in "$@"; do ./axdrive press "$id"; sleep 0.8; done
sleep 0.5
./axdrive tree 25 | grep -vE '^\s*AX[A-Za-z]+$' | cut -c1-150
for f in ${name}-*.png(N); do mv $f ~/.Trash/; done
./axdrive shot $name >/dev/null
for f in ${name}-*.png(N); do sips -Z 700 $f >/dev/null; done
ls ${name}-*.png(N)
