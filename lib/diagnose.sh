#!/usr/bin/env bash
# Collect USB mode evidence and available iOS logs without restoring or SSH.
set -euo pipefail
source "$(dirname -- "${BASH_SOURCE[0]}")/usb.sh"
p5_args "$@"; p5_required ecid
BINS=$(p5_get tools-dir "$P5_TOOLS")
EXPECTED=$(p5_get ecid); SECONDS_TO_CAPTURE=$(p5_get seconds 60)
case "$EXPECTED" in
    0x*|0X*)
        [[ "$EXPECTED" =~ ^0[xX][0-9a-fA-F]{1,16}$ ]] || { p5_fail 'Invalid ECID'; exit 2; }
        EXPECTED=$((EXPECTED)) ;;
    *)
        [[ "$EXPECTED" =~ ^[0-9]{1,16}$ ]] || { p5_fail 'Invalid ECID'; exit 2; }
        EXPECTED=$((10#$EXPECTED)) ;;
esac
[ "$EXPECTED" -gt 0 ] && [ "$EXPECTED" -le 9007199254740991 ] || { p5_fail 'Invalid A6 ECID'; exit 2; }
[[ "$SECONDS_TO_CAPTURE" =~ ^[1-9][0-9]{0,2}$ ]] && [ "$SECONDS_TO_CAPTURE" -le 300 ] || { p5_fail 'Capture duration must be 1..300 seconds'; exit 2; }
command -v jq >/dev/null || { p5_fail 'Missing jq'; exit 2; }
TIMEOUT=timeout; [ "$(uname -s)" != Darwin ] || TIMEOUT=gtimeout
command -v "$TIMEOUT" >/dev/null || { p5_fail "Missing $TIMEOUT (GNU coreutils)"; exit 2; }
OUT=$(p5_get out)
if [ -z "$OUT" ]; then
    mkdir -p "$P5_ROOT/runtime/logs"
    OUT=$(mktemp -d "$P5_ROOT/runtime/logs/diagnose.XXXXXX")
else
    OUT=$(p5_abs "$OUT"); mkdir "$OUT"
fi
printf 'Diagnostic directory: %s\n' "$OUT"
capture() {
    local file=$1 seconds=$2 status=0; shift 2
    p5_run_timeout "$seconds" "$BINS" "$@" > "$OUT/$file" 2> "$OUT/$file.err" || status=$?
    printf '%s\n' "$status" > "$OUT/$file.status"
    return "$status"
}
OBSERVATION=$(p5_boot_observe "$BINS" "$EXPECTED" "$OUT/recovery-query.txt")
printf '%s\n' "$OBSERVATION" > "$OUT/usb-state.json"
USB_MODE=$(printf '%s' "$OBSERVATION" | jq -r .mode)
case "$USB_MODE" in
    recovery|dfu)
        jq --argjson ecid "$EXPECTED" '.+{ecid:$ecid,gui_verified:false,boot_logs_collected:false}' "$OUT/usb-state.json" > "$OUT/report.json"
        printf 'Device is in %s; identity evidence saved: %s\n' "$USB_MODE" "$OUT"
        printf 'iOS syslog/crash services are unavailable in this mode. No erase, reset or NVRAM changes performed.\n'
        exit 0 ;;
    mismatch) p5_fail 'Recovery device ECID differs; no logs requested'; exit 2 ;;
esac
capture devices.txt 15 idevice_id -l || { p5_fail "USB enumeration failed; see $OUT/devices.txt.err"; exit 2; }
COUNT=$(awk 'NF{n++} END{print n+0}' "$OUT/devices.txt")
[ "$COUNT" = 1 ] || { p5_fail 'Connect exactly one normal-mode device; leave the phone at the stalled Apple logo, not DFU'; exit 2; }
UDID=$(awk 'NF{print;exit}' "$OUT/devices.txt")
# Some ported systems report iPhone5,1/5,2. Bind by ECID rather than guessing
# hardware from ProductType or pairing with an unverified phone.
if ! capture ecid.txt 15 ideviceinfo -s -u "$UDID" -k UniqueChipID || [ ! -s "$OUT/ecid.txt" ]; then
    capture ecid.txt 15 ideviceinfo -u "$UDID" -k UniqueChipID || { p5_fail "Device identity unavailable; see $OUT/ecid.txt.err"; exit 2; }
fi
ACTUAL=$(tr -d '\r\n' < "$OUT/ecid.txt")
[[ "$ACTUAL" =~ ^[0-9]{1,16}$ ]] && [ "$((10#$ACTUAL))" = "$EXPECTED" ] || { p5_fail 'Connected device ECID differs; no logs requested'; exit 2; }
for key in ProductType HardwareModel ProductVersion BuildVersion; do
    capture "$key.txt" 15 ideviceinfo -s -u "$UDID" -k "$key" || :
done
SYSLOG=missing; CRASH=missing
if [ -x "$BINS/idevicesyslog" ] || command -v idevicesyslog >/dev/null; then
    p5_log "Capture USB syslog for ${SECONDS_TO_CAPTURE}s (no SSH required)"
    SYSLOG=0
    capture syslog.txt "$SECONDS_TO_CAPTURE" idevicesyslog -u "$UDID" || SYSLOG=$?
    # 124 is the scheduled end of streaming, not proof of a boot failure.
    LC_ALL=C grep -aiE 'SpringBoard|backboardd|mediaserverd|fairplay|dyld|launchd|AppleKeyStore|CLCD|IOMobileFramebuffer|SGX|panic|watchdog|BCMWLAN|HSIC|wifid|exited|crash' "$OUT/syslog.txt" > "$OUT/boot-errors.txt" || :
fi
if [ -x "$BINS/idevicecrashreport" ] || command -v idevicecrashreport >/dev/null; then
    p5_log 'Copy crash reports, keeping device copies'
    mkdir "$OUT/crashes"; CRASH=0
    capture crashreport.txt 60 idevicecrashreport -u "$UDID" -k "$OUT/crashes" || CRASH=$?
fi
jq -n --argjson ecid "$EXPECTED" --arg udid "$UDID" --arg syslog "$SYSLOG" --arg crash "$CRASH" \
    '{ecid:$ecid,udid:$udid,syslog_exit:$syslog,crashreport_exit:$crash,gui_verified:false}' > "$OUT/report.json"
printf 'Evidence saved: %s\nNormal USB mode does not verify SpringBoard or the display.\n' "$OUT"
if [ "$SYSLOG" = missing ] || [ "$CRASH" = missing ]; then
    printf 'Install libimobiledevice-utils (Linux) or libimobiledevice (macOS) for the missing log tools.\n' >&2
fi
if { [ "$SYSLOG" = 0 ] || [ "$SYSLOG" = 124 ]; } && [ -s "$OUT/syslog.txt" ]; then exit 0; fi
if [ "$CRASH" = 0 ] && [ -n "$(ls -A "$OUT/crashes")" ]; then exit 0; fi
p5_fail "No boot logs collected; inspect $OUT/*.err for pairing, service or USB errors"
