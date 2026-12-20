#!/bin/bash
# Runs every headless test in tests/ and reports which fail.
#
#   tools/run_tests.sh                run them all
#   tools/run_tests.sh osm search     only tests whose name contains a word
#
# Tests run in parallel, each still in its own Godot process with its
# own log and watchdog: engine startup (~8s) dwarfs most test bodies,
# so the old one-at-a-time loop spent the hour starting Godot while
# the other cores idled. TEST_JOBS caps the pool (default 12; 1
# restores the serial loop). A test that writes a fixed user:// path
# shared with another test, or that flakes under parallel load,
# belongs in SERIAL below (extend it at run time with
# TEST_SERIAL_EXTRA="name1 name2").
#
# GODOT picks the binary (default: `godot` on PATH; locally that is the
# no-activation wrapper, see tools/godot_bg.sh). Each test gets
# TEST_TIMEOUT seconds (default 300) before it is killed and counted as
# failed. A test also fails when its log holds a "SCRIPT ERROR:" line, even
# if it exited 0. Logs of failing tests are kept in TEST_LOG_DIR
# (default: a fresh temp directory, printed at the end).
#
# Every run writes per-test durations to $TEST_LOG_DIR/durations.tsv.
# Point TEST_DURATIONS at a previous run's file to launch the longest
# tests first, which shrinks the tail where the pool drains.
#
# Skipped: tests that need a real window, and tests that call live
# network services. Run those by hand; the README lists them.
# Exit status is 1 when any test fails.

set -u
cd "$(dirname "$0")/.."

GODOT=${GODOT:-godot}
LIMIT=${TEST_TIMEOUT:-300}
LOGS=${TEST_LOG_DIR:-$(mktemp -d)}
JOBS=${TEST_JOBS:-12}
DURFILE=${TEST_DURATIONS:-}
mkdir -p "$LOGS"
RESULTS="$LOGS/.results"
rm -rf "$RESULTS"
mkdir -p "$RESULTS"

# Window needed: the headless dummy renderer cannot draw.
WINDOWED="screenshot_test world_cache_test panorama_render_test"
# Live services: results depend on the network and on rate limits.
NETWORK="dem_test fidelity_scorecard_test preset_snapshot_test"
SKIP=" $WINDOWED $NETWORK "
# Run one at a time, before the pool: shared fixed paths or load flakes.
# flow_test builds a full Paris world with worker threads and can hit
# TEST_TIMEOUT when competing with 11 other Godot processes.
SERIAL=" flow_test ${TEST_SERIAL_EXTRA:-} "

case "$JOBS" in
	''|*[!0-9]*)
		echo "run_tests.sh: TEST_JOBS must be a positive integer, got '$JOBS'" >&2
		exit 2
		;;
esac
if [ "$JOBS" -lt 1 ]; then
	echo "run_tests.sh: TEST_JOBS must be >= 1" >&2
	exit 2
fi

now_s() {
	python3 -c 'import time; print("%.2f" % time.time())' 2>/dev/null || date +%s
}

# Runs one test now and records "<name>.rc/.dur/.why" under $RESULTS.
# Called in a background subshell by the pool (and for serial tests),
# so the trap below only ever fires inside that subshell.
run_one() {
	local file=$1 name=$2 log="$LOGS/$name.log"
	local start end dur rc why godot_pid="" watchdog_pid="" nap
	start=$(now_s)
	trap 'kill ${godot_pid:-} ${watchdog_pid:-} 2>/dev/null; exit 130' TERM INT
	"$GODOT" --headless --path . --script "$file" > "$log" 2>&1 &
	godot_pid=$!
	(
		sleep "$LIMIT" &
		nap=$!
		trap 'kill "$nap" 2>/dev/null; exit 0' TERM
		wait "$nap"
		kill "$godot_pid" 2>/dev/null
	) > /dev/null 2>&1 &
	watchdog_pid=$!
	wait "$godot_pid"
	rc=$?
	kill "$watchdog_pid" 2>/dev/null
	wait "$watchdog_pid" 2>/dev/null
	trap - TERM INT
	end=$(now_s)
	dur=$(awk -v a="$start" -v b="$end" 'BEGIN { printf "%.1f", b - a }')
	why="exit $rc"
	if [ "$rc" -eq 0 ] && grep -q 'SCRIPT ERROR:' "$log"; then
		rc=1
		why="script errors in the log"
	fi
	printf '%s' "$rc" > "$RESULTS/$name.rc"
	printf '%s' "$dur" > "$RESULTS/$name.dur"
	printf '%s' "$why" > "$RESULTS/$name.why"
	if [ "$rc" -eq 0 ]; then
		rm -f "$log"
		printf 'PASS %s (%ss)\n' "$name" "$dur"
	else
		printf 'FAIL %s (%s, %ss)\n' "$name" "$why" "$dur"
	fi
}

running_pids=""
cleanup() {
	kill $running_pids 2>/dev/null
	exit 130
}
trap cleanup INT TERM

count_running() {
	local n=0 p
	for p in $running_pids; do
		n=$((n + 1))
	done
	printf '%s' "$n"
}

reap_done() {
	local still="" p
	for p in $running_pids; do
		if kill -0 "$p" 2>/dev/null; then
			still="$still $p"
		else
			wait "$p" 2>/dev/null
		fi
	done
	running_pids=$still
}

throttle() {
	while [ "$(count_running)" -ge "$JOBS" ]; do
		reap_done
		[ "$(count_running)" -lt "$JOBS" ] || sleep 0.2
	done
}

# Select tests: optional name filters, then the skip list. The order
# here is the summary order, so keep it unless durations reorder below.
selected=""
skipped=0
for file in tests/*_test.gd; do
	name=$(basename "$file" .gd)
	if [ "$#" -gt 0 ]; then
		match=0
		for word in "$@"; do
			case "$name" in *"$word"*) match=1 ;; esac
		done
		[ "$match" = 1 ] || continue
	fi
	case "$SKIP" in *" $name "*)
		skipped=$((skipped + 1))
		continue
		;;
	esac
	selected="$selected $name"
done

serial_names=""
parallel_names=""
for name in $selected; do
	case "$SERIAL" in
		*" $name "*) serial_names="$serial_names $name" ;;
		*) parallel_names="$parallel_names $name" ;;
	esac
done

# Longest-first when a previous durations file is supplied: unknown
# tests count as 0 and go last; ties break by name for determinism.
if [ -n "$DURFILE" ] && [ -f "$DURFILE" ]; then
	: > "$RESULTS/order.tsv"
	for name in $parallel_names; do
		dur=$(awk -F'\t' -v n="$name" '$1 == n { print $2; exit }' "$DURFILE")
		printf '%s\t%s\n' "$name" "${dur:-0}" >> "$RESULTS/order.tsv"
	done
	parallel_names=$(sort -t "$(printf '\t')" -k2,2nr -k1,1 "$RESULTS/order.tsv" | cut -f1 | tr '\n' ' ')
fi

run_start=$(now_s)
final_order=""

for name in $serial_names; do
	final_order="$final_order $name"
	run_one "tests/$name.gd" "$name" &
	wait $!
done

for name in $parallel_names; do
	final_order="$final_order $name"
	throttle
	run_one "tests/$name.gd" "$name" &
	running_pids="$running_pids $!"
done

while [ "$(count_running)" -gt 0 ]; do
	reap_done
	[ "$(count_running)" -gt 0 ] && sleep 0.2
done
trap - INT TERM

pass=0
fail=0
: > "$LOGS/durations.tsv"
: > "$RESULTS/failures.txt"
for name in $final_order; do
	rc=$(cat "$RESULTS/$name.rc" 2>/dev/null || printf '1')
	dur=$(cat "$RESULTS/$name.dur" 2>/dev/null || printf '?')
	why=$(cat "$RESULTS/$name.why" 2>/dev/null || printf 'no result (runner interrupted?)')
	printf '%s\t%s\n' "$name" "$dur" >> "$LOGS/durations.tsv"
	if [ "$rc" = "0" ]; then
		pass=$((pass + 1))
	else
		fail=$((fail + 1))
		printf '  %s (%s)\n' "$name" "$why" >> "$RESULTS/failures.txt"
	fi
done

run_end=$(now_s)
wall=$(awk -v a="$run_start" -v b="$run_end" 'BEGIN { printf "%.0f", b - a }')
echo "TESTS: $pass passed, $fail failed, $skipped skipped"
echo "WALL: ${wall}s (TEST_JOBS=$JOBS)"
echo "Durations: $LOGS/durations.tsv"
if [ "$fail" -gt 0 ]; then
	cat "$RESULTS/failures.txt"
	echo "Logs: $LOGS"
	exit 1
fi
exit 0
