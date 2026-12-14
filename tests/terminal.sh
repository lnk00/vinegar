#!/usr/bin/env bash
# Terminal tests of roadmap phase 1 (spec 8.3). Each case runs vinegar in a new pseudo-terminal
# with script(1), so the tests need no real terminal.
#
# - After q, a signal or a crash, the terminal is in its normal state.
# - Keys typed and pasted, and a window size change, go through the real input loop.
#
# Usage: tests/terminal.sh BINARY
# BINARY must be built with -define:VINEGAR_TEST_HOOKS=true (just test does this).
set -euo pipefail

bin=$(realpath "${1:?usage: tests/terminal.sh BINARY}")
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT

failures=0

# vinegar shows this directory, or the current directory when it is empty.
vinegar_dir=""

# run_case NAME CRASH SIGNAL RESIZE [INPUT...]
# Runs vinegar with VINEGAR_CRASH=CRASH. When vinegar is in raw mode (or has ended), sends
# SIGNAL if it is not empty, gives the terminal the size RESIZE (stty arguments) if it is not
# empty, and types each INPUT, 0.1 s apart. INPUT takes the escapes of printf %b.
run_case() {
	local name=$1 crash=$2 sig=$3 resize=$4
	shift 4
	local dir=$work/$name
	mkdir -p "$dir"

	# Runs inside the pseudo-terminal. The shell has no job control, so `&` keeps vinegar in the
	# foreground process group, and the explicit </dev/tty replaces the /dev/null that sh
	# gives to background commands. Input typed before raw mode would be lost (TCSAFLUSH), so
	# the shell waits until the settings change, then writes the file "ready".
	local inner='
		stty -g > "$D/before"
		VINEGAR_CRASH="$C" "$B" ${A:+"$A"} </dev/tty >/dev/tty 2>&1 &
		pid=$!
		i=0
		while [ "$(stty -g)" = "$(cat "$D/before")" ] && kill -0 "$pid" 2>/dev/null && [ $i -lt 250 ]; do
			sleep 0.02
			i=$((i + 1))
		done
		touch "$D/ready"
		if [ -n "$R" ]; then stty $R; fi
		if [ -n "$S" ]; then kill -"$S" "$pid"; fi
		wait "$pid"
		echo $? > "$D/status"
		stty -g > "$D/after"
	'
	{
		for _ in $(seq 250); do [[ -f $dir/ready ]] && break; sleep 0.02; done
		local input
		for input in "$@"; do
			printf '%b' "$input"
			sleep 0.1
		done
	} | D=$dir C=$crash B=$bin S=$sig R=$resize A=$vinegar_dir timeout 10 script -q -e -c "sh -c '$inner'" "$dir/log" >/dev/null || true
}

fail() {
	echo "FAIL $1: $2"
	failures=$((failures + 1))
}

# check NAME STATUS [MESSAGE]
# STATUS is the expected exit status. MESSAGE, if given, must be in the output after the last
# switch back to the normal screen, where the user can read it.
check() {
	local name=$1 want=$2 message=${3:-}
	local dir=$work/$name
	local before=$failures
	if [[ ! -f $dir/status || ! -f $dir/after ]]; then
		fail "$name" "the case did not finish"
		return
	fi
	local got
	got=$(<"$dir/status")
	[[ $got == "$want" ]] || fail "$name" "exit status $got, want $want"
	cmp -s "$dir/before" "$dir/after" || fail "$name" "the terminal settings changed"

	local log
	log=$(tr -d '\0' <"$dir/log")
	# 1049: the alternate screen. 2004: bracketed paste. Both are on while vinegar runs, and
	# the last sequence of each turns it off.
	local mode tail
	for mode in 1049 2004; do
		[[ $log == *$'\e[?'$mode'h'* ]] || fail "$name" "mode $mode was never turned on"
		tail=${log##*$'\e[?'$mode}
		[[ $tail == l* ]] || fail "$name" "mode $mode is still on at the end"
	done
	tail=${log##*$'\e[?1049'}
	if [[ -n $message && $tail != *"$message"* ]]; then
		fail "$name" "'$message' is not on the normal screen"
	fi
	if ((failures == before)); then echo "ok   $name"; fi
}

# expect_not_on_screen NAME TEXT...
# No TEXT ever reached the terminal.
expect_not_on_screen() {
	local name=$1
	shift
	local before=$failures
	local log text
	log=$(tr -d '\0' <"$work/$name/log")
	for text in "$@"; do
		[[ $log != *"$text"* ]] || fail "$name" "$(printf %q "$text") reached the terminal"
	done
	if ((failures == before)); then echo "ok   $name: nothing raw"; fi
}

# expect_screen NAME TEXT...
# Each TEXT was on the screen at some time.
expect_screen() {
	local name=$1
	shift
	local before=$failures
	local log text
	log=$(tr -d '\0' <"$work/$name/log")
	for text in "$@"; do
		[[ $log == *"$text"* ]] || fail "$name" "'$text' was never on the screen"
	done
	if ((failures == before)); then echo "ok   $name: screen"; fi
}

# The exit status of a process ended by a signal is 128 + the signal number.
sigill=$((128 + $(kill -l ILL)))
if [[ $(uname -m) == aarch64 ]]; then sigill=$((128 + $(kill -l TRAP))); fi

run_case quit "" "" "" q
check quit 0

for sig in INT TERM HUP QUIT; do
	run_case "$sig" "" "$sig" ""
	check "$sig" $((128 + $(kill -l "$sig")))
done

run_case assert assert "" ""
check assert "$sigill" "forced by VINEGAR_CRASH=assert"

run_case bounds bounds "" ""
check bounds "$sigill" "is out of range"

# A directory with hostile names (roadmap phase 1, exit test): each shows with ?, and none
# reaches the terminal as it is.
tree=$work/tree
mkdir -p "$tree/subdir"
touch "$tree"/$'\e]0;pwned\a' "$tree"/$'\e[2J' "$tree"/$'bad\xffname' "$tree/notes.txt"
ln -s subdir "$tree/link"
vinegar_dir=$tree

# Keys through the real loop: an arrow, a two-byte character, Ctrl-r, a paste with a newline, a
# lone Esc (it needs the timeout, so q comes 0.1 s later), then q. The newline of the paste is
# drawn as ?.
run_case keys "" "" "rows 30 cols 100" '\e[A' 'é' '\x12' '\e[200~a\nb\e[201~' '\e' q
check keys 0
expect_screen keys \
	"tree/" \
	"subdir/" \
	"link/" \
	" → subdir" \
	"notes.txt" \
	"?]0;pwned?" \
	"?[2J" \
	"bad?name" \
	"size: 30 rows, 100 columns" \
	"last key: Unknown" \
	"last key: é" \
	"last key: Ctrl-r" \
	"last key: paste of 3 bytes: a?b" \
	"last key: Esc"
expect_not_on_screen keys $'\e]0;pwned' $'\e[2J' $'bad\xffname'
vinegar_dir=""

if ((failures > 0)); then
	echo "$failures failure(s)"
	exit 1
fi
