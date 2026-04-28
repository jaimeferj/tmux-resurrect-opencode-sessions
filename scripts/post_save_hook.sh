#!/usr/bin/env bash
#
# post_save_hook.sh
#
# Called by tmux-resurrect after saving pane layout (via @resurrect-hook-post-save-layout).
# Receives the save file path as $1.
#
# For each pane running OpenCode, this script:
#   1. Extracts the session title from the pane title (set by OpenCode as "OC | <title>...")
#   2. Queries the OpenCode SQLite database to find the matching session ID
#   3. Rewrites the saved command from "opencode" / "opencode -c" to "opencode --session <id>"
#
# On restore, tmux-resurrect will re-run the rewritten command, resuming the exact session.
#
# License: GPL-3.0

set -euo pipefail

RESURRECT_FILE="${1:-}"
OPENCODE_DB="${XDG_DATA_HOME:-$HOME/.local/share}/opencode/opencode.db"

# --- Preflight checks ---

if [ -z "$RESURRECT_FILE" ] || [ ! -f "$RESURRECT_FILE" ]; then
	exit 0
fi

if ! command -v sqlite3 >/dev/null 2>&1; then
	exit 0
fi

if [ ! -f "$OPENCODE_DB" ]; then
	exit 0
fi

# --- Helper functions ---

# Escape single quotes for safe use in SQLite queries
sql_escape() {
	echo "$1" | sed "s/'/''/g"
}

# Look up an OpenCode session ID by its (possibly truncated) title
lookup_session_id() {
	local title="$1"
	local escaped
	escaped=$(sql_escape "$title")
	sqlite3 "$OPENCODE_DB" \
		"SELECT id FROM session WHERE title LIKE '${escaped}%' ORDER BY time_updated DESC LIMIT 1;" \
		2>/dev/null || true
}

is_opencode_pane() {
	local pane_cmd="$1"
	local full_cmd="$2"

	[[ "$pane_cmd" == "opencode" ]] || \
		[[ "$full_cmd" == ":opencode"* ]] || \
		[[ "$full_cmd" == *"/opencode"* ]] || \
		[[ "$full_cmd" == *" opencode"* ]]
}

# --- Main processing ---

tmpfile="$(mktemp "${RESURRECT_FILE}.XXXXXX")"
trap 'rm -f "$tmpfile"' EXIT

modified=0

while IFS= read -r line || [ -n "$line" ]; do
	# Only process pane lines (tab-delimited, starts with "pane")
	if [[ "$line" != pane$'\t'* ]]; then
		printf '%s\n' "$line" >> "$tmpfile"
		continue
	fi

	# Split into fields by tab
	IFS=$'\t' read -r line_type sess_name win_idx win_active win_flags \
		pane_idx pane_title pane_dir pane_active pane_cmd full_cmd <<< "$line"

	# Only process panes running opencode with an OpenCode pane title.
	# OpenCode may appear as a node process, with the executable only visible
	# in the saved full command (e.g. "node .../opencode").
	if is_opencode_pane "$pane_cmd" "$full_cmd" && [[ "$pane_title" == "OC | "* ]]; then
		# Extract the session title: strip "OC | " prefix and trailing "..."
		# The ellipsis may or may not have a preceding space depending on
		# where the title was truncated (e.g., "root ..." vs "moun...")
		title="${pane_title#OC | }"
		title="${title% ...}"
		title="${title%...}"

		if [ -n "$title" ]; then
			session_id=$(lookup_session_id "$title")

			if [ -n "$session_id" ]; then
				full_cmd=":opencode --session ${session_id}"
				modified=1
			fi
		fi
	fi

	printf '%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\n' \
		"$line_type" "$sess_name" "$win_idx" "$win_active" "$win_flags" \
		"$pane_idx" "$pane_title" "$pane_dir" "$pane_active" "$pane_cmd" \
		"$full_cmd" >> "$tmpfile"
done < "$RESURRECT_FILE"

# Only overwrite if we actually changed something
if [ "$modified" -eq 1 ]; then
	mv "$tmpfile" "$RESURRECT_FILE"
else
	rm -f "$tmpfile"
fi

trap - EXIT
