#!/usr/bin/env bash
set -euo pipefail
source "$(dirname -- "${BASH_SOURCE[0]}")/usb.sh"
source "$P5_LIB/http.sh"
p5_fetch_locked() {
    local row=$1 destination=$2 url size sha mode
    url=$(printf '%s' "$row"|jq -r .url); size=$(printf '%s' "$row"|jq -r .bytes); sha=$(printf '%s' "$row"|jq -r .sha256)
    mode=$(printf '%s' "$row"|jq -r '.mode//420'); printf -v mode '%o' "$mode"
    if [ -f "$destination" ]; then p5_check_file "$destination" "$size" "$sha" || return $?; chmod "$mode" "$destination" || return $?; p5_log "Use cached ${destination##*/}"; return; fi
    [[ "$url" = https://* ]] || return 2
    [ ! -L "$destination" ] || return 2
    mkdir -p "$(dirname -- "$destination")"
    p5_log "Fetch ${destination##*/}"
    p5_http_fetch tool "Download ${destination##*/}" "$url" "$destination.part" "$size" --location --max-filesize "$size" >/dev/null || return $?
    p5_check_file "$destination.part" "$size" "$sha" || return $?
    chmod "$mode" "$destination.part" || return $?; mv -n -- "$destination.part" "$destination"
}
p5_check_host_tools() {
    local out=$1 scope=$2 version
    if [ "$scope" = detection ]; then p5_require_tools "$out" irecovery; return; fi
    p5_require_boot "$out"
    if [ "$scope" = restore ]; then
        p5_require_tools "$out" hfsplus xpwntool iBoot32Patcher dmg idevicerestore pzb
        if [ ! -x "$out/bspatch" ]; then command -v bspatch >/dev/null || { p5_fail 'Missing bspatch'; return 2; }; fi
        version=$(p5_restore_version "$out/idevicerestore") || return $?
        [[ "$version" = *native6-5c-no-baseband* || "$version" = *native6-5c-bb-native-v[12]* ]] || { p5_fail 'Use a Project5C patched restore host'; return 2; }
    fi
}
p5_install_custom_binary() {
    local src=$1 dest=$2
    cp -- "$src" "$dest.tmp.$$" || return $?
    chmod 755 "$dest.tmp.$$" || return $?
    mv -f -- "$dest.tmp.$$" "$dest"
}
p5_upgrade_restore_host() {
    local out=$1 version='' build row
    if [ -x "$out/idevicerestore" ]; then version=$(p5_restore_version "$out/idevicerestore") || return $?; fi
    [[ "$version" != *native6-5c-bb-native-v2* ]] || return 0
    bash "$P5_ROOT/lib/deps.sh" build "$out" setup || return $?
    row=$(p5_source_tool idevicerestore) || return $?
    p5_fetch_locked "$row" "$out/sources/idevicerestore.tar.gz" || return $?
    mkdir -p "$out/build" || return $?
    build=$(mktemp -d "$out/build/native-baseband-host.XXXXXX") || return $?
    bash "$P5_ROOT/src/host/build-restore.sh" --source-archive "$out/sources/idevicerestore.tar.gz" --out "$build/host" || return $?
    [ ! -f "$out/idevicerestore" ] || cp -p -- "$out/idevicerestore" "$build/previous-idevicerestore" || return $?
    p5_install_custom_binary "$build/host/src/idevicerestore" "$out/idevicerestore" || return $?
    p5_log "Installed native BasebandData host; previous binary/build retained in $build"
}
p5_build_custom() {
    local out=$1 name row work="$1/build" status=0
    local sources=() generated=() dmg=no restore=no
    if [ ! -x "$out/dmg" ]; then
        sources+=(xpwn); generated+=("$work/xpwn-source" "$work/xpwn-build" "$work/explicit-zero-dmg")
        dmg=yes
    fi
    if [ ! -x "$out/idevicerestore" ]; then
        sources+=(idevicerestore); generated+=("$work/restore-host")
        restore=yes
    fi
    if [ -z "${sources[0]+yes}" ]; then p5_check_host_tools "$out" restore; return; fi
    bash "$P5_ROOT/lib/deps.sh" build "$out" setup || return $?
    for name in "${sources[@]}"; do
        row=$(p5_source_tool "$name") || return $?
        p5_fetch_locked "$row" "$out/sources/$name.tar.gz" || return $?
    done
    mkdir -p "$work" || return $?
    (
        # These directories are generated from locked archives. Re-extract on
        # retry, including after a failure with an older version of the tool.
        rm -rf -- "${generated[@]}" || exit $?
        if [ "$dmg" = yes ]; then
            mkdir -p "$work/xpwn-source" || exit $?
            bsdtar -xf "$out/sources/xpwn.tar.gz" -C "$work/xpwn-source" --strip-components 1 --no-same-owner || exit $?
            # The status handler below disables errexit in this subshell; each
            # stage must stop explicitly so a later success cannot hide a failure.
            p5_build_env || exit $?
            cd -- "$work/xpwn-source" || exit $?
            git apply --check "$P5_ROOT/patches/host/xpwn.patch" || exit $?
            git apply "$P5_ROOT/patches/host/xpwn.patch" || exit $?
            cmake -S "$work/xpwn-source" -B "$work/xpwn-build" -DCMAKE_POLICY_VERSION_MINIMUM=3.5 || exit $?
            cmake --build "$work/xpwn-build" --target dmg-bin -j2 || exit $?
            # Include compiler output from the failed builder in the main log.
            bash "$P5_ROOT/src/host/build-dmg.sh" --source "$work/xpwn-source" --build "$work/xpwn-build" --out "$work/explicit-zero-dmg" || {
                status=$?
                [ ! -f "$work/explicit-zero-dmg/build.log" ] || cat "$work/explicit-zero-dmg/build.log"
                exit "$status"
            }
        fi
        if [ "$restore" = yes ]; then
            bash "$P5_ROOT/src/host/build-restore.sh" --source-archive "$out/sources/idevicerestore.tar.gz" --out "$work/restore-host" || {
                status=$?
                [ ! -f "$work/restore-host/build.log" ] || cat "$work/restore-host/build.log"
                exit "$status"
            }
        fi
    ) > "$work/build.log" 2>&1 || status=$?
    if [ "$status" -ne 0 ]; then
        printf '[FAIL] Host tool build failed (exit %s). Full log: %s\n' "$status" "$work/build.log" >&2
        tail -n 60 "$work/build.log" >&2 || :
        rm -rf -- "${generated[@]}" || :
        return "$status"
    fi
    if [ "$dmg" = yes ]; then p5_install_custom_binary "$work/explicit-zero-dmg/dmg" "$out/dmg" || return $?; fi
    if [ "$restore" = yes ]; then p5_install_custom_binary "$work/restore-host/src/idevicerestore" "$out/idevicerestore" || return $?; fi
}
if [ "${BASH_SOURCE[0]}" = "$0" ]; then
    COMMAND=${1:-help}; [ "$#" -eq 0 ] || shift; p5_args "$@"
    OUT=$(p5_abs "$(p5_get out "$P5_TOOLS")"); SCOPE=$(p5_get scope restore)
    case "$COMMAND" in
        restore-host) p5_upgrade_restore_host "$OUT" ;;
        check) p5_check_host_tools "$OUT" "$SCOPE" ;;
        setup|fetch|detection)
            PLATFORM=$(p5_get platform "$(if [ "$(uname -s)" = Darwin ]; then printf macos; else printf linux; fi)"); ARCH=$(p5_get arch "$P5_ARCH")
            ROWS=$(p5_tool_rows "$PLATFORM" "$ARCH")
            while IFS= read -r ROW; do
                PATH_NAME=$(printf '%s' "$ROW"|jq -r .path)
                if [ "$COMMAND" = detection ]; then case "$PATH_NAME" in irecovery|ideviceinfo|lib/*) ;; *) continue ;; esac; fi
                p5_fetch_locked "$ROW" "$(p5_relative "$OUT" "$PATH_NAME")"
            done < <(printf '%s\n' "$ROWS")
            if [ "$COMMAND" = setup ]; then p5_build_custom "$OUT"; fi ;;
        help|--help) printf 'Usage: setup.sh setup|fetch|detection|check [--out PATH] [--scope detection|boot|restore]\n'; exit 0 ;;
        *) p5_fail 'Unknown host tool operation'; exit 2 ;;
    esac
    if [ "$(p5_get json no)" = yes ]; then jq -n --arg scope "$SCOPE" --arg out "$OUT" '{passed:true,scope:$scope,tools_directory:$out,device_accessed:false}'; else p5_log "Host tools $COMMAND complete: $OUT"; fi
fi
