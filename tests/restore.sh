#!/usr/bin/env bash
# Exit test of roadmap phase 1, terminal part: after q, a signal or a crash, the terminal is in
# its normal state (spec 8.3). Each case runs vinegar in a new pseudo-terminal with script(1),
# so the test needs no real terminal.
#
# Usage: tests/restore.sh BINARY
# BINARY must be built with -define:VINEGAR_TEST_HOOKS=true (just test does this).
set -euo pipefail

bin=$(realpath "${1:?usage: tests/restore.sh BINARY}")
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT

failures=0

# run_case NAME CRASH SIGNAL INPUT
# Runs vinegar with VINEGAR_CRASH=CRASH. When vinegar is in raw mode (or has ended), sends
# SIGNAL if it is not empty, and types INPUT.
run_case() {
	local name=$1 crash=$2 sig=$3 input=$4
	local dir=$work/$name
	mkdir -p "$dir"

	# Runs inside the pseudo-terminal. The shell has no job control, so `&` keeps vinegar in the
	# foreground process group, and the explicit </dev/tty replaces the /dev/null that sh
	# gives to background commands. Input typed before raw mode would be lost (TCSAFLUSH), so
	# the shell waits until the settings change, then writes the file "ready".
	local inner='
		stty -g > "$D/before"
		VINEGAR_CRASH="$C" "$B" </dev/tty >/dev/tty 2>&1 &
		pid=$!
		i=0
		while [ "$(stty -g)" = "$(cat "$D/before")" ] && kill -0 "$pid" 2>/dev/null && [ $i -lt 250 ]; do
			sleep 0.02
			i=$((i + 1))
		done
		touch "$D/ready"
		if [ -n "$S" ]; then kill -"$S" "$pid"; fi
		wait "$pid"
		echo $? > "$D/status"
		stty -g > "$D/after"
	'
	{
		for _ in $(seq 250); do [[ -f $dir/ready ]] && break; sleep 0.02; done
		printf '%s' "$input"
	} | D=$dir C=$crash B=$bin S=$sig timeout 10 script -q -e -c "sh -c '$inner'" "$dir/log" >/dev/null || true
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
	[[ $log == *$'\e[?1049h'* ]] || fail "$name" "vinegar never entered the alternate screen"
	local tail=${log##*$'\e[?1049'}
	[[ $tail == l* ]] || fail "$name" "vinegar did not leave the alternate screen"
	if [[ -n $message && $tail != *"$message"* ]]; then
		fail "$name" "'$message' is not on the normal screen"
	fi
	if ((failures == before)); then echo "ok   $name"; fi
}

# The exit status of a process ended by a signal is 128 + the signal number.
sigill=$((128 + $(kill -l ILL)))
if [[ $(uname -m) == aarch64 ]]; then sigill=$((128 + $(kill -l TRAP))); fi

run_case quit "" "" q
check quit 0

for sig in INT TERM HUP QUIT; do
	run_case "$sig" "" "$sig" ""
	check "$sig" $((128 + $(kill -l "$sig")))
done

run_case assert assert "" ""
check assert "$sigill" "forced by VINEGAR_CRASH=assert"

run_case bounds bounds "" ""
check bounds "$sigill" "is out of range"

if ((failures > 0)); then
	echo "$failures failure(s)"
	exit 1
fi
