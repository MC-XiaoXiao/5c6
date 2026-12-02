#!/usr/bin/env bash
source "$(dirname -- "${BASH_SOURCE[0]}")/firmware.sh"
source "$P5_LIB/kernel.sh"
source "$P5_LIB/bootcheck.sh"
p5_ioreg_recovery_count() {
    # ioreg's XML includes DATA nodes unrelated to USB identity. XPath reads
    # only the numeric IDs, including on libplist 2.3 without JSON coercion.
    xmllint --nonet --xpath 'count(//dict[key[.="idVendor"]/following-sibling::*[1][self::integer and .=1452]][key[.="idProduct"]/following-sibling::*[1][self::integer and (.=4647 or .=4736 or .=4737 or .=4738 or .=4739)]])' "$1"
}
p5_ioreg_recovery_serials() {
    local nodes='//dict[key[.="idVendor"]/following-sibling::*[1][self::integer and .=1452]][key[.="idProduct"]/following-sibling::*[1][self::integer and (.=4647 or .=4736 or .=4737 or .=4738 or .=4739)]]' count index
    count=$(p5_ioreg_recovery_count "$1") || return $?
    for ((index=1; index<=count; index++)); do
        xmllint --nonet --xpath "string(($nodes)[$index]/key[.=\"USB Serial Number\"]/following-sibling::*[1][self::string])" "$1" || return $?
        printf '\n'
    done
}
p5_linux_recovery_serials() {
    local node vendor product serial
    for node in "${1:-/sys/bus/usb/devices}"/*; do
        [ -r "$node/idVendor" ] && [ -r "$node/idProduct" ] && [ -r "$node/serial" ] || continue
        vendor=$(cat "$node/idVendor") || continue; product=$(cat "$node/idProduct") || continue
        [ "$vendor" = 05ac ] || continue
        case "$product" in 1227|1280|1281|1282|1283) ;; *) continue ;; esac
        serial=$(cat "$node/serial") || continue
        printf '%s\n' "$serial"
    done
}
p5_5c_recovery_ecids() {
    # All models share the recovery USB IDs. Read the same hexadecimal
    # CPID/BDID/ECID tokens that libirecovery reads from the USB serial string.
    LC_ALL=C awk '
      function field(key, i, value) {
        for(i=1;i<=NF;i++) if(index($i,key ":")==1) {
          value=tolower(substr($i,length(key)+2));
          sub(/^0x/,"",value); sub(/^0+/,"",value); return value
        }
        return ""
      }
      { chip=field("CPID"); board=field("BDID");
        if(chip!="8950" || (board!="a" && board!="e")) next;
        ecid=field("ECID");
        if(ecid!~/^[0-9a-f]+$/ || length(ecid)>16) {bad=1; next}
        print "0x" ecid
      }
      END {if(bad)exit 2}' | LC_ALL=C sort -u
}
p5_ioreg_snapshot() {
    p5_run_timeout 10 "$(p5_host_bins)" /usr/sbin/ioreg -a -l -p "$1"
}
p5_macos_recovery_serials() {
    local plane serials status
    p5_temp || return $?
    # Read both registry views: the USB plane alone need not expose every
    # service's identity. Merge before filtering/counting to retain the
    # multiple-device guard; libirecovery also discovers devices via IOService.
    for plane in IOUSB IOService; do
        status=0
        p5_ioreg_snapshot "$plane" > "$P5_TMP/usb-$plane.plist" 2> "$P5_TMP/usb-$plane.err" || status=$?
        if [ "$status" = 0 ]; then
            serials=$(p5_ioreg_recovery_serials "$P5_TMP/usb-$plane.plist" 2>> "$P5_TMP/usb-$plane.err") || status=$?
        fi
        printf '%s\n' "$status" > "$P5_TMP/usb-$plane.status" || return $?
        if [ "$status" != 0 ]; then
            cat "$P5_TMP/usb-$plane.err" >&2
            # IOService is the authoritative, complete service inventory.
            # The supplementary USB plane may be unavailable on the host.
            [ "$plane" = IOUSB ] || return "$status"
            P5_LOG_LEVEL=WARN p5_log 'IOUSB registry view unavailable; checking IOService instead'
            continue
        fi
        printf '%s\n' "$serials"
    done
}
p5_recovery_ecids() {
    local serials
    case "$(uname -s)" in
        Linux) serials=$(p5_linux_recovery_serials) || return $? ;;
        Darwin) serials=$(p5_macos_recovery_serials) || return $? ;;
        *) p5_fail 'Device detection requires Linux or macOS'; return 2 ;;
    esac
    printf '%s\n' "$serials" | p5_5c_recovery_ecids
}
p5_recovery_fields() {
    local output status=0 record=${4:-} args=()
    [ -z "${3:-}" ] || args=(-i "$3")
    output=$(p5_run_timeout "${2:-15}" "$1" irecovery ${args[@]+"${args[@]}"} -q) || status=$?
    if [ -n "$record" ]; then
        printf '%s\n' "$output" > "$record" || return $?
        printf '%s\n' "$status" > "$record.status" || return $?
    fi
    [ "$status" = 0 ] || return "$status"
    printf '%s\n' "$output" | awk 'match($0,/^[A-Z]+:/) {key=substr($0,1,RLENGTH-1);value=substr($0,RLENGTH+1);sub(/^[ \t]+/,"",value);print key "\t" value}' | jq -Rne '[inputs|split("\t")|{key:.[0],value:.[1]}]|from_entries|select(.ECID)'
}
p5_check_dfu() {
    local fields=$1 ecid=$2 target=$3 actual chip board mode
    actual=$(printf '%s' "$fields"|jq -r '.ECID//"0"'); chip=$(printf '%s' "$fields"|jq -r '.CPID//"0"'); board=$(printf '%s' "$fields"|jq -r '.BDID//"0"'); mode=$(printf '%s' "$fields"|jq -r '.MODE//""')
    [ "$((actual))" = "$((ecid))" ] && [ "$((chip))" = "$((0x8950))" ] && [ "$((board))" = "$(p5_target "$target"|jq -r .board_id)" ] && [ "$mode" = DFU ] || {
        p5_log_dfu 'Rejected DFU query' "$fields"
        p5_fail "DFU device identity differs (expected ECID=$ecid, target=$target, CPID=0x8950, mode=DFU)"
        return 2
    }
}
p5_check_recovery() {
    local fields=$1 ecid=$2 target=$3 actual chip board mode
    actual=$(printf '%s' "$fields"|jq -r '.ECID//"0"'); chip=$(printf '%s' "$fields"|jq -r '.CPID//"0"'); board=$(printf '%s' "$fields"|jq -r '.BDID//"0"'); mode=$(printf '%s' "$fields"|jq -r '.MODE//""')
    [ "$((actual))" = "$((ecid))" ] && [ "$((chip))" = "$((0x8950))" ] && [ "$((board))" = "$(p5_target "$target"|jq -r .board_id)" ] && [[ "$mode" = Recovery* ]] || { p5_fail 'Recovery device identity differs'; return 2; }
}
p5_dfu_stage() {
    local fields=$1 flags srtg srnm
    flags=$(printf '%s' "$fields"|jq -r '.IBFL//"0"'); srtg=$(printf '%s' "$fields"|jq -r '.SRTG//empty'); srnm=$(printf '%s' "$fields"|jq -r '.SRNM//empty')
    if [ "$srtg" = N/A ] && [ "$srnm" = N/A ] && [ "$((flags))" = 27 ]; then printf 'pwned-ibss\n'; return; fi
    [ -n "$srtg" ] && [ "$srtg" != N/A ] || { p5_fail 'Unrecognized DFU stage; re-enter physical DFU'; return 2; }
    if printf '%s' "$fields"|jq -e 'has("PWND") or any(.[];contains("PWND:"))' >/dev/null; then printf 'pwned-dfu\n'; else printf 'rom-dfu\n'; fi
}
p5_exploit_binary() {
    if [ "$(uname -s)" = Darwin ]; then if [ "$P5_ARCH" = arm64 ]; then printf 'ipwnder\n'; else printf 'x86_64/ipwnder32\n'; fi; else printf 'a6meowing\n'; fi
}
p5_require_boot() { p5_require_tools "$1" irecovery gaster "$(p5_exploit_binary)"; }
p5_log_dfu() {
    p5_log "$1: $(printf '%s' "$2" | jq -c '{ECID,CPID,BDID,MODE,IBFL,SRTG,PWND,NONC}')"
}
p5_wait_dfu() {
    local bins=$1 ecid=$2 target=$3 expected=$4 fields last= stage=unavailable attempt
    # USB reset / iBSS execution briefly disconnects the device. Bound each
    # query as well as the retry count; never retry a different device.
    for attempt in 1 2 3 4 5 6 7 8 9 10; do
        if fields=$(p5_recovery_fields "$bins" 2 2>/dev/null) && printf '%s' "$fields" | jq -e 'has("ECID")' >/dev/null; then
            p5_check_dfu "$fields" "$ecid" "$target" || return $?
            stage=$(p5_dfu_stage "$fields") || return $?
            last=$fields
            case "$expected:$stage" in
                pwned:pwned-dfu|pwned:pwned-ibss|pwned-dfu:pwned-dfu|pwned-ibss:pwned-ibss) printf '%s\n' "$fields"; return ;;
            esac
        fi
        [ "$attempt" = 10 ] || sleep 1 || return $?
    done
    [ -z "$last" ] || p5_log_dfu 'Last DFU state while waiting for handoff' "$last"
    p5_fail "Timed out waiting for $expected (last stage: $stage); re-enter physical DFU"
}
p5_wait_recovery() {
    local bins=$1 ecid=$2 target=$3 fields last= mode=unavailable attempt
    for attempt in 1 2 3 4 5 6 7 8 9 10; do
        if fields=$(p5_recovery_fields "$bins" 2 2>/dev/null) && printf '%s' "$fields" | jq -e 'has("ECID")' >/dev/null; then
            mode=$(printf '%s' "$fields" | jq -r '.MODE//empty')
            if [ "$mode" = DFU ]; then
                # iBEC may not have re-enumerated yet. Check identity even
                # while the previous iBSS DFU descriptor is still visible.
                p5_check_dfu "$fields" "$ecid" "$target" || return $?
            else
                p5_check_recovery "$fields" "$ecid" "$target" || return $?
                printf '%s\n' "$fields"; return
            fi
            last=$fields
        fi
        [ "$attempt" = 10 ] || sleep 1 || return $?
    done
    [ -z "$last" ] || p5_log_dfu 'Last device state while waiting for iBEC' "$last"
    p5_fail "Timed out waiting for iBEC Recovery mode (last mode: $mode); re-enter physical DFU"
}
p5_ibss_transport() {
    local pwner
    pwner=$(printf '%s' "$1" | jq -r '(.PWND // ([.[]|select(type=="string")|scan("PWND:\\[([^]]+)\\]")|.[0]][0]) // "")|ascii_downcase') || return $?
    # iPwnder installs an A1/2 request handler. A normal DFU manifest/reset
    # does not invoke it; the native helper sends IMG3 and A1/2, wValue=FFFF.
    case "$pwner" in *wnder) printf 'ipwnder\n' ;; *) printf 'irecovery\n' ;; esac
}
p5_confirm_ibss() {
    local fields=$1 nonce=$2 transport=$3 stage
    stage=$(p5_dfu_stage "$fields") || return $?
    [ "$stage" = pwned-ibss ] || {
        p5_fail "Uploaded iBSS did not boot; device remains in $stage (transport=$transport, $(printf '%s' "$fields"|jq -c '{IBFL,SRTG,PWND}'))"
        return 2
    }
    [ "$(printf '%s' "$fields"|jq -r .NONC)" = "$nonce" ] || { p5_fail 'iBSS booted but nonce changed; re-enter physical DFU'; return 2; }
    p5_log 'Selected iBSS booted; DFU identity and nonce verified'
}
p5_prepare_ibss() {
    local bins ecid=$2 target=$3 ibss fields stage nonce exploit exploit_dir board transport library status=0
    bins=$(p5_abs "$1") || return $?; ibss=$(p5_abs "$4") || return $?
    fields=$(p5_recovery_fields "$bins") || return $?
    p5_log_dfu 'DFU before iBSS preparation' "$fields"
    p5_check_dfu "$fields" "$ecid" "$target" || return $?
    stage=$(p5_dfu_stage "$fields") || return $?
    if [ "$stage" = pwned-ibss ]; then
        p5_fail 'Preloaded iBSS cannot be verified as the selected PMGR image; re-enter physical DFU'
        return 2
    fi
    p5_require_boot "$bins" || return $?
    if [ "$stage" = rom-dfu ]; then
        exploit=$(p5_exploit_binary) || return $?
        exploit_dir=$bins
        nonce=$(printf '%s' "$fields"|jq -er .NONC) || return $?
        if [ "$exploit" = ipwnder ]; then
            # macOS arm64 iPwnder automatically boots its cached A6 iBSS.
            # Seed a private cache with this session's image so it cannot boot
            # a downloaded/stale 7.1.2 iBSS without our PMGR changes instead.
            p5_temp || return $?
            exploit_dir=$(mktemp -d "$P5_TMP/ipwnder.XXXXXX") || return $?
            board=$(p5_target "$target"|jq -r '.HardwareModel|ascii_downcase|.[0:3]') || return $?
            mkdir -p "$exploit_dir/image3" || return $?
            cp -- "$ibss" "$exploit_dir/image3/ibss.$board" || return $?
            p5_log "Use selected iBSS for iPwnder automatic handoff (SHA-256: $(p5_sha "$ibss"))"
        fi
        p5_log 'Prepare pwned DFU with checkm8'
        (cd -- "$exploit_dir" || exit $?; case "$exploit" in ipwnder) p5_run_live 180 "$bins" checkm8 ipwnder -pv ;; x86_64/ipwnder32) p5_run_live 180 "$bins" checkm8 x86_64/ipwnder32 -p --noibss ;; *) p5_run_live 180 "$bins" checkm8 a6meowing ;; esac) >&2 || status=$?
        if [ "$status" -ne 0 ]; then
            if [ "$status" = 124 ]; then p5_fail 'checkm8 timed out after 180 seconds; re-enter physical DFU and retry' || :
            else p5_fail "checkm8 exited with status $status" || :; fi
            return "$status"
        fi
        if [ "$exploit" = ipwnder ]; then
            # Legacy iOS Kit resets DFU after ipwnder_lite's automatic A6
            # upload, including when iPwnder has already jumped into iBSS.
            p5_log 'Reset DFU state after iPwnder automatic handoff'
            p5_run_timeout 30 "$bins" gaster reset >&2 || return $?
        fi
        sleep 1 || return $?
        fields=$(p5_wait_dfu "$bins" "$ecid" "$target" pwned) || return $?
        p5_log_dfu 'DFU after checkm8' "$fields"
        p5_check_dfu "$fields" "$ecid" "$target" || return $?
        stage=$(p5_dfu_stage "$fields") || return $?
        if [ "$exploit" = ipwnder ] && [ "$stage" = pwned-ibss ]; then
            p5_confirm_ibss "$fields" "$nonce" ipwnder
            return $?
        fi
        [ "$stage" = pwned-dfu ] || { p5_fail "checkm8 returned unexpected stage: $stage"; return 2; }
    fi
    transport=$(p5_ibss_transport "$fields") || return $?
    if [ "$transport" = ipwnder ]; then
        library="$bins/lib/libirecovery-1.0.5.dylib"
        [ -r "$library" ] || { p5_fail "iPwnder handoff requires the bundled libirecovery: $library"; return 2; }
    fi
    if [ "$transport" = irecovery ]; then
        p5_run_timeout 30 "$bins" gaster reset >&2 || return $?; sleep 1 || return $?
        fields=$(p5_wait_dfu "$bins" "$ecid" "$target" pwned-dfu) || return $?
        p5_log_dfu 'DFU after reset' "$fields"
        p5_check_dfu "$fields" "$ecid" "$target" || return $?
        [ "$(p5_dfu_stage "$fields")" = pwned-dfu ] || return 2
        [ "$(p5_ibss_transport "$fields")" = "$transport" ] || { p5_fail 'DFU transport changed after reset'; return 2; }
    fi
    nonce=$(printf '%s' "$fields"|jq -er .NONC) || return $?
    p5_log "Upload iBSS with $transport and verify DFU identity (SHA-256: $(p5_sha "$ibss"))"
    if [ "$transport" = ipwnder ]; then
        board=$(p5_target "$target"|jq -r .board_id) || return $?
        p5_native_ready || return $?
        p5_run_timeout 60 "$bins" "$P5_NATIVE" ipwnder-ibss "$library" "$ecid" "$board" "$ibss" >&2 || return $?
    else p5_upload "$bins" "$ibss" || return $?; fi
    sleep 2 || return $?
    fields=$(p5_wait_dfu "$bins" "$ecid" "$target" pwned-ibss) || return $?
    p5_log_dfu 'DFU after iBSS upload' "$fields"
    p5_check_dfu "$fields" "$ecid" "$target" || return $?
    p5_confirm_ibss "$fields" "$nonce" "$transport"
}
p5_device_lock() {
    # Keep the inode: deleting a lock file could allow two device operations.
    local path=${1:-"$HOME/.cache/project5c-native6-device.lock"} owner
    mkdir -p "$(dirname -- "$path")" || return $?
    exec 9>> "$path" || return $?
    if ! flock -n 9; then
        owner=$(cat "$path")
        exec 9>&-
        p5_fail "Another device operation is running (lock: $path${owner:+; owner PID: $owner})"
        return 2
    fi
    owner=$(sh -c 'echo "$PPID"') || return $?
    : > "$path"
    printf '%s\n' "$owner" >&9
}
p5_ramboot() {
    local bundle=$1 bins=$2 ecid=$3 execute=$4 report target args id fields kernel dependency
    report=$(p5_verify_bundle "$bundle" yes) || return $?; target=$(printf '%s' "$report"|jq -r .target.HardwareModel) || return $?
    kernel="$(p5_abs "$bundle")/boot/kernelcache.img3"; dependency=null
    if [ "$(printf '%s' "$report"|jq '.kernel_layout//1')" -lt 2 ]; then
        p5_temp || return $?; kernel="$P5_TMP/ramboot-kernel.img3"
        dependency=$(p5_restore_sensor_kernel "$bundle/boot/kernelcache.img3" "$kernel") || return $?
    fi
    local commands; commands=$(jq -n --arg bins "$bins" --arg bundle "$(p5_abs "$bundle")" --arg kernel "$kernel" '[[($bins+"/irecovery"),"-f",($bundle+"/boot/iBEC.dfu")],[($bins+"/irecovery"),"-f",($bundle+"/boot/DeviceTree.img3")],[($bins+"/irecovery"),"-c","devicetree"],[($bins+"/irecovery"),"-f",$kernel],[($bins+"/irecovery"),"-c","bootx"]]')
    if [ "$execute" = yes ]; then
        p5_device_lock || return $?; p5_prepare_ibss "$bins" "$ecid" "$target" "$bundle/boot/iBSS.dfu" || return $?
        p5_upload "$bins" "$bundle/boot/iBEC.dfu" || return $?; sleep 2 || return $?
        fields=$(p5_wait_recovery "$bins" "$ecid" "$target") || return $?
        p5_upload "$bins" "$bundle/boot/DeviceTree.img3" || return $?; p5_run_timeout 60 "$bins" irecovery -c devicetree >&2 || return $?
        p5_upload "$bins" "$kernel" || return $?; p5_run_timeout 60 "$bins" irecovery -c bootx >&2 || return $?
        p5_log 'Boot components sent; SpringBoard and display startup are not verified.'
        p5_log "If the Apple logo persists: ./tool.sh diagnose --ecid $ecid"
        p5_wait_boot "$bins" "$ecid" || return $?
    else printf '%s\n' "$commands" | jq -r '.[]|@sh' >&2; fi
    jq -n --argjson commands "$commands" --argjson dependency "$dependency" --arg execute "$execute" '{preview:($execute!="yes"),commands:$commands,nand_kernel_written:false,sensor_dependency:$dependency,boot_components_sent:($execute=="yes"),gui_verified:false}'
}
