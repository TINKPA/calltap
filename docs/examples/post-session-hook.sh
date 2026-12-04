#!/bin/sh
# Example calltap post-session hook.
#
# calltap runs this once per recorded session, after the transcript and the
# summary are written (or have failed). Choose it in Settings › Hook, make it
# executable first:   chmod +x post-session-hook.sh
#
# What calltap gives the hook (see docs/ARCHITECTURE.md §5.8):
#   - no arguments
#   - the working directory is the session folder, which holds session.json,
#     transcript.md, transcript.json, summary.md and the audio files
#   - stdin is the contents of session.json
#   - environment:
#       CALLTAP_SESSION_DIR  absolute path of the session folder
#       CALLTAP_SESSION_ID   the session's UUID
#       CALLTAP_EVENT        "session.finished", or "test" for Settings › Hook › Test
#   - 120 seconds to finish; after that the hook and everything it started is
#     stopped. The exit code and the last 4 KB of stderr are saved in
#     session.json, so write problems to stderr and exit non-zero on failure.
#
# To try it on a real session from a terminal (the app bundle ships the CLI):
#   CallTap.app/Contents/Helpers/calltap process "<session folder>" --hook ./post-session-hook.sh
#
# This example copies the transcript and summary into a notes folder and
# appends one line per session to a log. Change the two paths to taste.

set -eu

# Where the copies go. One sub-folder per session, named like the session folder.
NOTES_DIR="${CALLTAP_NOTES_DIR:-$HOME/Documents/Call Notes}"
LOG_FILE="$NOTES_DIR/calltap-hook.log"

# Read session.json from stdin. plutil ships with macOS and reads JSON, so no
# extra tools are needed; a missing field just gives an empty string.
manifest=$(cat)
field() {
    printf '%s' "$manifest" | plutil -extract "$1" raw -o - - 2>/dev/null || true
}
app=$(field app)
started=$(field startedAt)

session_name=$(basename "$CALLTAP_SESSION_DIR")
mkdir -p "$NOTES_DIR"

if [ "$CALLTAP_EVENT" = "test" ]; then
    # A test from Settings: prove the hook can run and write, but copy nothing.
    printf '%s\ttest\t%s\n' "$(date '+%Y-%m-%d %H:%M:%S')" "$session_name" >> "$LOG_FILE"
    echo "test run OK, log: $LOG_FILE"
    exit 0
fi

dest="$NOTES_DIR/$session_name"
mkdir -p "$dest"

# Copy whatever exists; a failed transcription leaves no transcript.md.
copied=""
for file in transcript.md summary.md; do
    if [ -f "$file" ]; then
        cp "$file" "$dest/$file"
        copied="$copied $file"
    else
        echo "note: $file is missing in $session_name" >&2
    fi
done

# Use the summary's first line ("# Title") as the log title when there is one.
title=""
if [ -f summary.md ]; then
    title=$(sed -n 's/^# //p' summary.md | head -n 1)
fi

# One tab-separated line per session: time, app, start, title, files copied.
printf '%s\t%s\t%s\t%s\t%s\n' "$(date '+%Y-%m-%d %H:%M:%S')" "$app" "$started" "$title" "${copied# }" >> "$LOG_FILE"

if [ -z "$copied" ]; then
    echo "nothing to copy for $session_name" >&2
    exit 1
fi
