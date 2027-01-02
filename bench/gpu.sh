#!/usr/bin/env bash
# Take turns on the GPU: bench/gpu.sh check CMD... | bench/gpu.sh time CMD...
# "check" (correctness) shares the card with up to two others. "time" waits for
# them and runs alone. Plain `flock .local/gpu.lock` still means alone.
# "time" also looks for busy GPU programs that did not take the lock, before and
# after the command, and then prints "timing not valid". It never waits for them.
# With GPU_STRICT=1 it does not start beside one, and ends with 75 in both cases
# unless the command itself failed. One that starts and ends in between is missed.
# The turnstile queues both kinds in order, so checks cannot starve timings.
set -euo pipefail
kind=$1; shift
# A turn ends when the card is free again, so the compiler must not return before that (src/quick.cuh).
export BLOOD_GPU_WAIT=1
# Wait, ten seconds at most, for compilers that are still closing the card. A timing does so before it starts,
# since they may come from someone without the lock or with an older copy of this file, and before it ends.
settle() { python3 "$(dirname "$0")/gpu_busy.py" --settle >&2; }
if [[ -n "${BLOOD_GPU_LOCKED:-}" ]]; then exec "$@"; fi
common=$(cd "$(git -C "$(dirname "$0")" rev-parse --path-format=absolute --git-common-dir)/.." && pwd)/.local
export BLOOD_GPU_LOCKED=1
case $kind in
time)
    exec 7>"$common/gpu.turn" 9>>"$common/gpu.lock"
    flock 7; flock 9; exec 7>&-
    look() {
        python3 "$(dirname "$0")/gpu_busy.py" >&2 && return
        echo "timing not valid: other GPU program $1" >&2; others=1
    }
    others=0; code=0
    settle || { echo "timing not valid: the card is not free before the run" >&2; others=1; }
    look "before the run"
    if [[ $others = 1 && "${GPU_STRICT:-}" = 1 ]]; then echo "not started" >&2; exit 75; fi
    # The command must not outlive this shell, which holds the place in the queue.
    setpriv --pdeathsig TERM "$@" || code=$?
    settle || { echo "timing not valid: the card is not free after the run" >&2; others=1; }
    look "after the run"
    if [[ $others = 1 && $code = 0 && "${GPU_STRICT:-}" = 1 ]]; then code=75; fi
    exit $code;;
check)
    # A server takes about 3 GiB, mostly device stack, and up to 4.1 GiB with --std, so three fit in 16 GiB.
    exec 7>"$common/gpu.turn"
    flock 7
    while :; do
        for slot in 1 2 3; do
            exec 8>"$common/gpu.slot$slot"
            if flock -n 8; then break 2; fi
        done
        sleep 0.05
    done
    exec 9>>"$common/gpu.lock"; flock -s 9; exec 7>&-
    # The command replaces this shell, so a signal or a timeout meets the command itself. Someone else
    # has to keep the turn until the card is free: a process with the same locks, in a session of its
    # own, which no signal to our group meets. If it is killed, the command still has the locks.
    # Nobody hears it when it gives up on a compiler after ten seconds: the next timing finds that one itself.
    ( setsid python3 "$(dirname "$0")/gpu_busy.py" --hold $$ </dev/null >/dev/null 2>&1 & )
    exec "$@";;
*) echo "usage: $0 check|time CMD..." >&2; exit 2;;
esac
