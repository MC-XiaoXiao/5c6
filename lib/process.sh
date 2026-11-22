#!/usr/bin/env bash
# Process trees cross session boundaries when script allocates a PTY. Keep a
# snapshot before signalling the parent, otherwise its children get reparented.
p5_stop_tree() {
    trap '' HUP INT TERM
    local root=$1 tree pid
    tree=$(ps -axo pid=,ppid= | LC_ALL=C awk -v root="$root" '
      { parent[$1]=$2 }
      END {
        for(pid in parent) {
          node=pid
          while(node in parent && node!=root && parent[node]!=node)node=parent[node]
          if(node==root)print pid
        }
      }')
    [ -n "$tree" ] || return 0
    for pid in $tree; do kill -TERM "$pid" 2>/dev/null || :; done
    # Cancellation must also finish when a USB tool ignores TERM. Do not wait
    # indefinitely in an EXIT trap (which would also keep the log FIFO open).
    sleep 1
    for pid in $tree; do kill -KILL "$pid" 2>/dev/null || :; done
}
p5_operation_alive() {
    [ -z "${P5_CLI_PID:-}" ] || kill -0 "$P5_CLI_PID" 2>/dev/null
}
p5_supervised_cleanup() {
    [ -z "$P5_CHILD_PID" ] || p5_stop_tree "$P5_CHILD_PID"
}
p5_run_supervised() (
    # Globals are private to this subshell and survive Bash 3.2 unwinding
    # function locals before an EXIT trap on a signal.
    P5_CHILD_PID=''
    P5_CHILD_LIMIT=$1; shift
    P5_CHILD_STARTED=$SECONDS
    P5_CHILD_INTERVAL=0.02
    trap p5_supervised_cleanup EXIT
    trap 'exit 129' HUP
    trap 'exit 130' INT
    trap 'exit 143' TERM
    # Only the operation shell owns descriptor 9. An orphaned executable must
    # never keep the device lock alive after its supervising shell has exited.
    # Isolate the child from terminal signals until we snapshot its tree.
    # Otherwise script can exit on Ctrl+C before we discover its PTY children.
    set -m
    "$@" <&0 9>&- &
    P5_CHILD_PID=$!
    set +m
    while kill -0 "$P5_CHILD_PID" 2>/dev/null; do
        p5_operation_alive || exit 129
        if [ "$P5_CHILD_LIMIT" -gt 0 ] && [ "$((SECONDS-P5_CHILD_STARTED))" -ge "$P5_CHILD_LIMIT" ]; then
            printf '[FAIL] Process supervisor time limit (%ss)\n' "$P5_CHILD_LIMIT" >&2
            exit 124
        fi
        sleep "$P5_CHILD_INTERVAL"
        P5_CHILD_INTERVAL=0.2
    done
    P5_CHILD_STATUS=0
    wait "$P5_CHILD_PID" || P5_CHILD_STATUS=$?
    P5_CHILD_PID=''
    exit "$P5_CHILD_STATUS"
)
