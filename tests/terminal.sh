#!/usr/bin/env bash
# Terminal tests of roadmap phases 1 and 2 (spec 8.3). Each case runs vinegar in a new
# pseudo-terminal with script(1), so the tests need no real terminal.
#
# - After q, a signal or a crash, the terminal is in its normal state.
# - Keys typed and pasted, and a window size change, go through the real input loop.
# - Motions put the cursor on the right column of the screen.
# - Insert mode: typed and pasted text, u, and the :q refusal while a buffer is changed.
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
		VINEGAR_CRASH="$C" VISUAL= EDITOR="$E" "$B" ${A:+"$A"} </dev/tty >/dev/tty 2>&1 &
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
	} | D=$dir C=$crash B=$bin S=$sig R=$resize A=$vinegar_dir E=$work/fake-editor timeout 10 script -q -e -c "sh -c '$inner'" "$dir/log" >/dev/null || true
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

# expect_file NAME FILE CONTENT
# The file FILE that the case wrote holds CONTENT.
expect_file() {
	local name=$1 file=$2 want=$3
	local got=""
	[[ -f $work/$name/$file ]] && got=$(<"$work/$name/$file")
	if [[ $got == "$want" ]]; then
		echo "ok   $name: $file"
	else
		fail "$name" "$file is '$got', want '$want'"
	fi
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

# expect_last_frame NAME TEXT...
# The last frame that vinegar drew has each TEXT, or does not have it when TEXT starts with !.
# A frame starts with the hide-cursor and home sequences.
expect_last_frame() {
	local name=$1
	shift
	local before=$failures
	local log text
	log=$(tr -d '\0' <"$work/$name/log")
	log=${log##*$'\e[?25l\e[H'}
	for text in "$@"; do
		if [[ $text == !* ]]; then
			[[ $log != *"${text#!}"* ]] || fail "$name" "'${text#!}' is in the last frame"
		else
			[[ $log == *"$text"* ]] || fail "$name" "'$text' is not in the last frame"
		fi
	done
	if ((failures == before)); then echo "ok   $name: last frame"; fi
}

# expect_cursor NAME POSITION...
# The cursor went through these positions on the screen (row;column), in this order, and no
# others. A position that repeats counts once.
expect_cursor() {
	local name=$1
	shift
	local got want="$* "
	got=$(tr -d '\0' <"$work/$name/log" | grep -ao $'\e\[[0-9]*;[0-9]*H' | tr -d $'\e[H' | uniq | tr '\n' ' ')
	if [[ $got == "$want" ]]; then
		echo "ok   $name: cursor"
	else
		fail "$name" "the cursor went through '$got', want '$want'"
	fi
}

# The exit status of a process ended by a signal is 128 + the signal number.
sigill=$((128 + $(kill -l ILL)))
if [[ $(uname -m) == aarch64 ]]; then sigill=$((128 + $(kill -l TRAP))); fi

run_case quit "" "" "" ':q\r'
check quit 0

for sig in INT TERM HUP QUIT; do
	run_case "$sig" "" "$sig" ""
	check "$sig" $((128 + $(kill -l "$sig")))
done

run_case assert assert "" ""
check assert "$sigill" "forced by VINEGAR_CRASH=assert"

run_case bounds bounds "" ""
check bounds "$sigill" "is out of range"

# The editor of the edit case: it writes the path it got, and the terminal settings while it runs.
# Then it sends SIGINT to vinegar (the first parent that is not sh), as a Ctrl-C in an editor that
# keeps ISIG on would. vinegar must ignore it while the editor runs.
cat >"$work/fake-editor" <<'EOF'
#!/bin/sh
printf '%s' "$1" >"$D/edited"
stty -g >"$D/editor-stty"
p=$PPID
while [ "$(cat /proc/$p/comm)" = sh ]; do p=$(cut -d' ' -f4 /proc/$p/stat); done
kill -INT "$p"
EOF
chmod +x "$work/fake-editor"

# A directory with hostile names (roadmap phase 1, exit test): each shows with ?, and none
# reaches the terminal as it is.
tree=$work/tree
mkdir -p "$tree/subdir"
touch "$tree"/$'\e]0;pwned\a' "$tree"/$'\e[2J' "$tree"/$'bad\xffname' "$tree/notes.txt"
ln -s subdir "$tree/link"
vinegar_dir=$tree

# Keys through the real loop: an arrow, a two-byte character, Ctrl-r, a paste with a newline, a
# lone Esc (it needs the timeout, so :q comes 0.1 s later), then :q. The newline of the paste is
# drawn as ?.
run_case keys "" "" "rows 30 cols 100" '\e[A' 'é' '\x12' '\e[200~a\nb\e[201~' '\e' ':q\r'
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

# Motions through the real loop: the cursor goes to the column of the motion on the screen. The
# rows: the title, link/, subdir/, the two hostile names, bad?name (row 6), notes.txt (row 7).
# G: notes.txt. $: its end. k: the end of bad?name. b: its start, because the bad byte is a
# keyword character, so bad?name is one word. $ then j: the end of notes.txt, which is one
# character longer, because $ keeps the end. Then the command line, on row 24.
run_case motions "" "" "rows 24 cols 80" G "\$" k b "\$" j ":q\r"
check motions 0
expect_cursor motions "2;1" "7;1" "7;9" "6;8" "6;1" "6;8" "7;9" "24;2" "24;3"

# Insert mode through the real loop (spec 6.4). G: notes.txt. o and new.txt: a new line. Esc. O
# and a paste with a line break and an OSC sequence: two lines, with the escape bytes dropped.
# Esc, then u takes the paste back. :q is refused while the buffer is changed, :q! quits. An empty
# input after each lone Esc waits 0.1 s more: an Esc and a key in the same read are an Alt key.
run_case insert "" "" "rows 24 cols 80" G o 'new.txt' '\e' '' O '\e[200~p1\nq\e]0;evil\a\e[201~' '\e' '' u ':q\r' ':q!\r'
check insert 0
expect_screen insert "INSERT" $'\e[6 q' "tree/ [+]" "p1" "q]0;evil" "1 buffer changed: :w or :q!"
expect_not_on_screen insert $'\e]0;evil'
expect_last_frame insert "notes.txt" "new.txt" "!p1" "!q]0;evil" $'\e[6 q'

# Enter on the first line (link/, a symlink to a directory: the title keeps the link), - back,
# then Enter on a file: the editor gets the path as $1, and runs with
# the terminal in its normal state. Then vinegar takes the terminal back. The fake editor writes
# what it got. The empty inputs wait 0.4 s for it, because input typed before vinegar is back in
# raw mode is dropped.
run_case edit "" "" "" '\r' '-' G '\r' '' '' '' ':q\r'
check edit 0
expect_screen edit "tree/link/"
expect_file edit edited "$tree/notes.txt"
expect_file edit editor-stty "$(<"$work/edit/before")"
enters=$(tr -d '\0' <"$work/edit/log" | grep -o $'\e\[?1049h' | wc -l)
((enters == 2)) || fail edit "vinegar entered the alternate screen $enters times, want 2"
vinegar_dir=""

if ((failures > 0)); then
	echo "$failures failure(s)"
	exit 1
fi
