#!/usr/bin/env bash
# Read-only USB observations; normal USB does not verify the display.
source "$(dirname -- "${BASH_SOURCE[0]}")/common.sh"
p5_boot_observe() {
    local bins=$1 ecid=$2 record=${3:-} fields mode devices udid actual query_ecid error=/dev/null
    [ -z "$record" ] || error="$record.err"
    # irecovery -i accepts hexadecimal; -q prints 16 padded hexadecimal digits.
    printf -v query_ecid '0x%x' "$((ecid))"
    if fields=$(p5_recovery_fields "$bins" 2 "$query_ecid" "$record" 2> "$error"); then
        mode=$(printf '%s' "$fields" | jq -r '.MODE//"unknown"') || return $?
        case "$mode" in DFU) mode=dfu ;; Recovery*) mode=recovery ;; *) mode=unknown ;; esac
        actual=$(printf '%s' "$fields" | jq -r .ECID)
        if ! [[ "$actual" =~ ^0[xX][0-9a-fA-F]{1,16}$|^[0-9]{1,16}$ ]]; then
            mode=mismatch
        elif [[ "$actual" = 0[xX]* ]]; then
            [ "$((actual))" = "$((ecid))" ] || mode=mismatch
        else
            [ "$((10#$actual))" = "$((ecid))" ] || mode=mismatch
        fi
        jq -nc --arg mode "$mode" --argjson fields "$fields" '{mode:$mode,recovery:$fields}'
        return
    fi
    if devices=$(p5_run_timeout 2 "$bins" idevice_id -l 2>/dev/null); then
        while IFS= read -r udid; do
            [ -n "$udid" ] || continue
            actual=$(p5_run_timeout 2 "$bins" ideviceinfo -s -u "$udid" -k UniqueChipID 2>/dev/null) || actual=
            actual=$(printf '%s' "$actual" | tr -d '\r\n')
            if ! [[ "$actual" =~ ^[0-9]{1,16}$ ]]; then
                actual=$(p5_run_timeout 2 "$bins" ideviceinfo -u "$udid" -k UniqueChipID 2>/dev/null) || actual=
                actual=$(printf '%s' "$actual" | tr -d '\r\n')
            fi
            if [[ "$actual" =~ ^[0-9]{1,16}$ ]] && [ "$((10#$actual))" = "$((ecid))" ]; then
                jq -nc --arg udid "$udid" '{mode:"normal",udid:$udid}'
                return
            fi
        done <<< "$devices"
    fi
    printf '{"mode":"unknown"}\n'
}
p5_wait_boot() {
    local bins=$1 ecid=$2 directory observation mode=unknown attempt
    directory=${P5_TOOL_LOG_DIR:-"$P5_ROOT/runtime/logs/tools"}
    mkdir -p "$directory" || return $?
    P5_BOOT_TRACE=$(mktemp "$directory/boot-status.XXXXXX") || return $?
    p5_log "Observe USB after bootx (up to 30 probes); JSONL evidence: $P5_BOOT_TRACE"
    for ((attempt=1; attempt<=30; attempt++)); do
        observation=$(p5_boot_observe "$bins" "$ecid") || return $?
        printf '%s\n' "$observation" | jq -c --argjson probe "$attempt" --arg at "$(date -u '+%Y-%m-%dT%H:%M:%SZ')" '.+{probe:$probe,observed_at:$at}' >> "$P5_BOOT_TRACE" || return $?
        mode=$(printf '%s' "$observation" | jq -r .mode) || return $?
        case "$mode" in
            normal) p5_log 'Matching ECID reached normal USB mode; SpringBoard and display remain unverified'; return 0 ;;
            mismatch) p5_fail "USB identity changed; see $P5_BOOT_TRACE"; return 2 ;;
        esac
        [ "$attempt" = 30 ] || sleep 2 || return $?
    done
    p5_fail "Normal USB startup not observed (last mode: $mode). Upload/bootx success does not verify iOS startup. Keep the current state and run ./tool.sh diagnose --ecid $ecid; evidence: $P5_BOOT_TRACE"
}
