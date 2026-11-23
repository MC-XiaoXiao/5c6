#!/usr/bin/env bash
# No package manager, sudo, Python or USB access. Compatible with Bash 3.2.
source "$(dirname -- "${BASH_SOURCE[0]}")/../../lib/host.sh"

p5_source_sha() {
    if [ -x /usr/bin/shasum ]; then /usr/bin/shasum -a 256 "$1" | awk '{print $1}';
    else /usr/bin/openssl dgst -sha256 -r "$1" | awk '{print $1}'; fi
}
p5_source_valid_archive() {
    [ -f "$1" ] && [ "$(wc -c < "$1" | tr -d '[:space:]')" = "$2" ] && [ "$(p5_source_sha "$1")" = "$3" ]
}
p5_source_fetch() {
    local url=$1 bytes=$2 sha=$3 archive=$4
    if [ -e "$archive" ]; then
        p5_source_valid_archive "$archive" "$bytes" "$sha" || {
            printf 'Cached archive failed verification: %s\nRemove it and retry.\n' "$archive" >&2; return 2;
        }
        return 0
    fi
    case "$url" in https://*) ;; *) printf 'Source URL must use HTTPS.\n' >&2; return 2 ;; esac
    [ ! -L "$archive" ] && [ ! -L "$archive.part" ] || return 2
    printf '[FETCH] %s\n' "${archive##*/}" >&2
    /usr/bin/curl --fail --location --proto '=https' --proto-redir '=https' --tlsv1.2 \
        --retry 2 --connect-timeout 30 --max-time 1800 --max-filesize "$bytes" \
        --output "$archive.part" "$url" || return $?
    p5_source_valid_archive "$archive.part" "$bytes" "$sha" || {
        printf 'Downloaded archive failed verification: %s\n' "$archive.part" >&2; return 2;
    }
    mv -f -- "$archive.part" "$archive"
}
p5_source_probe() {
    local name=$1 prefix=$P5_SOURCE_PREFIX
    case "$name" in
        make) [ -x "$prefix/bin/make" ] ;;
        m4|autoconf|automake|jq|curl|flock) [ -x "$prefix/bin/$name" ] ;;
        libtool) [ -x "$prefix/bin/glibtoolize" ] ;;
        pkgconf) [ -x "$prefix/bin/pkg-config" ] ;;
        cmake) [ -x "$prefix/libexec/cmake/bin/cmake" ] ;;
        bzip2) [ -f "$prefix/lib/libbz2.a" ] ;;
        coreutils) [ -x "$prefix/bin/gtimeout" ] ;;
        openssl) [ -x "$prefix/bin/openssl" ] && [ -f "$prefix/lib/pkgconfig/openssl.pc" ] ;;
        libarchive) [ -x "$prefix/bin/bsdtar" ] && [ -f "$prefix/lib/pkgconfig/libarchive.pc" ] ;;
        libxml2) [ -x "$prefix/bin/xmllint" ] && [ -f "$prefix/lib/pkgconfig/libxml-2.0.pc" ] ;;
        xz) [ -f "$prefix/lib/pkgconfig/liblzma.pc" ] ;;
        libplist|libimobiledevice|libimobiledevice-glue|libirecovery|libusb)
            [ -f "$prefix/lib/pkgconfig/$name-$(case "$name" in libplist) printf 2.0 ;; *) printf 1.0 ;; esac).pc" ] ;;
        libusbmuxd) [ -f "$prefix/lib/pkgconfig/libusbmuxd-2.0.pc" ] ;;
        zlib|libtatsu|libzip|libpng) [ -f "$prefix/lib/pkgconfig/$name.pc" ] ;;
        *) printf 'Unknown source package: %s\n' "$name" >&2; return 2 ;;
    esac
}
p5_source_installed() {
    local name=$1 version=$2 sha=$3 receipt="$P5_SOURCE_PREFIX/.installed/$1"
    [ -r "$receipt" ] && [ "$(cat "$receipt")" = "$(printf '%s\t%s\t%s' "$version" "$sha" "$P5_SOURCE_PREFIX")" ] && p5_source_probe "$name"
}
p5_source_autotools() {
    ./configure --prefix="$P5_SOURCE_PREFIX" "$@" || return $?
    make -j"$P5_SOURCE_JOBS" || return $?
    make install
}
p5_source_recipe() {
    local name=$1 prefix=$P5_SOURCE_PREFIX
    case "$name" in
        make)
            ./configure --prefix="$prefix" || return $?
            # Bootstrap GNU make with the copy supplied by Command Line Tools.
            /usr/bin/make -j"$P5_SOURCE_JOBS" || return $?
            /usr/bin/make install ;;
        m4|autoconf|automake) p5_source_autotools ;;
        libtool) p5_source_autotools --program-prefix=g --disable-static ;;
        pkgconf)
            p5_source_autotools --disable-static --with-pkg-config-dir="$prefix/lib/pkgconfig:$prefix/share/pkgconfig" || return $?
            ln -sf pkgconf "$prefix/bin/pkg-config" ;;
        cmake)
            mkdir -p "$prefix/libexec/cmake" || return $?
            cp -R CMake.app/Contents/. "$prefix/libexec/cmake/" ;;
        zlib)
            ./configure --prefix="$prefix" || return $?
            make -j"$P5_SOURCE_JOBS" || return $?
            make install ;;
        bzip2)
            # A PIC static library is sufficient for libarchive and xpwn.
            make -j"$P5_SOURCE_JOBS" CC="$CC" CFLAGS="$CFLAGS -fPIC" || return $?
            make install PREFIX="$prefix" CC="$CC" CFLAGS="$CFLAGS -fPIC" ;;
        xz) p5_source_autotools --disable-static --disable-nls ;;
        openssl)
            ./Configure "darwin64-$P5_SOURCE_ARCH-cc" --prefix="$prefix" --libdir=lib --openssldir="$prefix/etc/ssl" shared no-tests || return $?
            make -j"$P5_SOURCE_JOBS" build_sw || return $?
            make install_sw || return $?
            # Use the macOS CA bundle without downloading a separate trust store.
            ln -sf /etc/ssl/cert.pem "$prefix/etc/ssl/cert.pem" ;;
        curl)
            p5_source_autotools --disable-static --disable-ldap --disable-ldaps --disable-docs \
                --with-openssl="$prefix" --with-zlib="$prefix" --with-ca-bundle=/etc/ssl/cert.pem \
                --without-libpsl --without-libidn2 --without-brotli --without-zstd \
                --without-libssh --without-libssh2 --without-nghttp2 --without-nghttp3 --without-ngtcp2 ;;
        libxml2)
            p5_source_autotools --disable-static --without-python --without-readline --without-history --without-icu --with-legacy ;;
        libarchive)
            p5_source_autotools --disable-static --without-openssl --without-nettle --without-lz4 --without-zstd --without-lzo2 ;;
        jq) p5_source_autotools --disable-shared --enable-static --disable-docs --with-oniguruma=builtin ;;
        coreutils)
            ./configure --prefix="$prefix" --program-prefix=g --disable-nls --without-libgmp --without-openssl --without-selinux || return $?
            # The default target generates gnulib's portability headers before
            # compilation. Building src/timeout directly can skip these headers.
            make -j"$P5_SOURCE_JOBS" || return $?
            # Install only timeout, without another set of system utilities.
            cp src/timeout "$prefix/bin/gtimeout" ;;
        flock) p5_source_autotools ;;
        libplist) p5_source_autotools --disable-static --without-cython --without-tests ;;
        libimobiledevice) p5_source_autotools --disable-static --without-cython --without-gnutls --without-mbedtls --with-openssl ;;
        libusb|libimobiledevice-glue|libusbmuxd|libtatsu|libirecovery|libpng) p5_source_autotools --disable-static ;;
        libzip)
            cmake -S . -B cmake-build -DCMAKE_INSTALL_PREFIX="$prefix" -DCMAKE_PREFIX_PATH="$prefix" \
                -DCMAKE_BUILD_TYPE=Release -DBUILD_SHARED_LIBS=ON -DENABLE_GNUTLS=OFF -DENABLE_MBEDTLS=OFF \
                -DENABLE_OPENSSL=ON -DENABLE_ZSTD=OFF -DBUILD_REGRESS=OFF -DBUILD_EXAMPLES=OFF -DBUILD_DOC=OFF || return $?
            cmake --build cmake-build --parallel "$P5_SOURCE_JOBS" || return $?
            cmake --install cmake-build ;;
        *) printf 'No build recipe for %s\n' "$name" >&2; return 2 ;;
    esac
}
p5_source_build() {
    local name=$1 archive=$2 build="$P5_SOURCE_ROOT/$P5_SOURCE_ARCH/build/$1"
    # Delete only this package's generated source tree; archives and logs survive.
    rm -rf -- "$build" || return $?
    mkdir -p "$build" || return $?
    /usr/bin/tar -xf "$archive" -C "$build" --strip-components 1 --no-same-owner || return $?
    cd -- "$build" || return $?
    p5_source_recipe "$name" || return $?
    p5_source_probe "$name"
}
p5_source_verify() {
    local mode=$1 package binary
    shift
    if [ "$#" -gt 0 ]; then
        for package in "$@"; do
            case "$package" in
                make|jq|flock) "$P5_SOURCE_PREFIX/bin/$package" --version >/dev/null || return $? ;;
                coreutils) "$P5_SOURCE_PREFIX/bin/gtimeout" --verbose --kill-after=1 2 true || return $? ;;
            esac
        done
        return 0
    fi
    p5_macos_source_build_env || return $?
    for binary in jq curl bsdtar plistutil gtimeout; do "$P5_SOURCE_PREFIX/bin/$binary" --version >/dev/null || return $?; done
    "$P5_SOURCE_PREFIX/bin/openssl" version >/dev/null || return $?
    "$P5_SOURCE_PREFIX/bin/idevice_id" --help >/dev/null || return $?
    for package in 'libplist-2.0 >= 2.3.0' openssl libxml-2.0; do "$P5_SOURCE_PREFIX/bin/pkg-config" --exists "$package" || return $?; done
    if [ "$mode" = build ]; then
        "$P5_SOURCE_PREFIX/libexec/cmake/bin/cmake" --version >/dev/null || return $?
        for package in 'libplist-2.0 >= 2.6.0' 'libimobiledevice-1.0 >= 1.4.0' 'libirecovery-1.0 >= 1.3.0' 'libusbmuxd-2.0 >= 2.0.2' 'libimobiledevice-glue-1.0 >= 1.3.0' 'libtatsu >= 1.0.4' libzip libcurl; do
            "$P5_SOURCE_PREFIX/bin/pkg-config" --exists "$package" || return $?
        done
    fi
}
p5_source_finish() {
    local status=$?
    if [ "$status" -ne 0 ] && [ -n "${P5_SOURCE_LOG:-}" ]; then
        printf '[FAIL] Dependency build failed (exit %s). Full log: %s\n' "$status" "$P5_SOURCE_LOG" >&2
        tail -n 60 "$P5_SOURCE_LOG" >&2 || :
    fi
    [ -z "${P5_SOURCE_LOCK:-}" ] || rmdir -- "$P5_SOURCE_LOCK" || :
    exit "$status"
}
p5_macos_install_main() {
    local action=${1:-runtime} mode=${1:-runtime} scope name version bytes sha url archive receipt compiler cxx sdk
    local selected=()
    case "$action" in
        runtime-tools)
            shift
            [ "$#" -gt 0 ] || { printf 'Specify at least one runtime tool.\n' >&2; return 2; }
            for name in "$@"; do
                case "$name" in jq|coreutils|flock) ;; *) printf 'Unknown standalone runtime tool: %s\n' "$name" >&2; return 2 ;; esac
            done
            selected=(make "$@"); mode=runtime
            [ "${TOOL_DEPS:-install}" != check ] || action=check ;;
        runtime|build) [ "${TOOL_DEPS:-install}" != check ] || action=check ;;
        fetch|check) mode=${2:-build} ;;
        -h|--help|help) printf 'Usage: bash deps/macos/install.sh [runtime|build|fetch [runtime|build]|check [runtime|build]]\n'; return 0 ;;
        *) printf 'Unknown dependency action: %s\n' "$action" >&2; return 2 ;;
    esac
    case "$mode" in runtime|build) ;; *) printf 'Unknown dependency mode: %s\n' "$mode" >&2; return 2 ;; esac
    p5_macos_source_env || return $?
    if [ "$action" != fetch ] && [ "$(uname -s)" != Darwin ]; then
        printf 'Compiling/checking these dependencies requires macOS. Use fetch to prepare an offline cache on other hosts.\n' >&2; return 2
    fi
    local missing=()
    while IFS=$'\t' read -r scope name version bytes sha url; do
        if [ -n "${selected[0]+yes}" ]; then case " ${selected[*]} " in *" $name "*) ;; *) continue ;; esac; fi
        case "$scope" in ''|'#'*) continue ;; build) [ "$mode" = build ] || continue ;; esac
        if ! p5_source_installed "$name" "$version" "$sha"; then missing+=("$name"); fi
    done < "$P5_MACOS_DEPS/sources.tsv"
    if [ "$action" = check ]; then
        [ -n "${missing[0]+yes}" ] || { p5_source_verify "$mode" ${selected[@]+"${selected[@]}"}; return $?; }
        printf 'Missing or outdated %s dependencies (source):' "$mode" >&2
        printf ' %s' ${missing[@]+"${missing[@]}"} >&2; printf '\n' >&2
        return 2
    fi
    if [ "$action" != fetch ]; then
        [ -n "${missing[0]+yes}" ] || { p5_source_verify "$mode" ${selected[@]+"${selected[@]}"}; return $?; }
        if [ "$(uname -m)" != "$P5_SOURCE_ARCH" ]; then
            printf 'Run the source installer in a native %s terminal, outside Rosetta.\n' "$P5_SOURCE_ARCH" >&2; return 2
        fi
        if ! xcrun --find clang >/dev/null 2>&1 || ! xcrun --sdk macosx --show-sdk-path >/dev/null 2>&1; then
            printf 'Install Apple Command Line Tools with: xcode-select --install\n' >&2; return 2
        fi
    fi
    case "$P5_SOURCE_ROOT" in *[[:space:]:]*)
        printf 'Source builds require a path without spaces or colons. Set TOOL_MACOS_DEPS_DIR to such a directory.\n' >&2; return 2 ;;
    esac
    mkdir -p "$P5_SOURCE_ROOT/cache" "$P5_SOURCE_ROOT/$P5_SOURCE_ARCH" || return $?
    P5_SOURCE_LOCK="$P5_SOURCE_ROOT/.install-lock"
    mkdir "$P5_SOURCE_LOCK" 2>/dev/null || {
        printf 'Another dependency installer holds %s. Remove this directory only if that installer has stopped.\n' "$P5_SOURCE_LOCK" >&2
        P5_SOURCE_LOCK=; return 2
    }
    P5_SOURCE_LOG=
    trap p5_source_finish EXIT
    trap 'exit 130' INT
    trap 'exit 143' TERM
    if [ "$action" != fetch ]; then
        p5_macos_source_build_env || return $?
        compiler=$(xcrun --find clang) || return $?
        cxx=$(xcrun --find clang++) || return $?
        sdk=$(xcrun --sdk macosx --show-sdk-path) || return $?
        export CC="$compiler" CXX="$cxx" SDKROOT="$sdk"
        export MACOSX_DEPLOYMENT_TARGET="${MACOSX_DEPLOYMENT_TARGET:-11.0}"
        export CFLAGS="-O2 -arch $P5_SOURCE_ARCH" CXXFLAGS="-O2 -arch $P5_SOURCE_ARCH"
        export CPPFLAGS="-I$P5_SOURCE_PREFIX/include" LDFLAGS="-arch $P5_SOURCE_ARCH -L$P5_SOURCE_PREFIX/lib"
        # Do not discover libraries or commands from an installed package manager.
        export PATH="$P5_SOURCE_PREFIX/bin:$P5_SOURCE_PREFIX/libexec/cmake/bin:/usr/bin:/bin:/usr/sbin:/sbin"
        unset CPATH C_INCLUDE_PATH CPLUS_INCLUDE_PATH LIBRARY_PATH CONFIG_SITE
        P5_SOURCE_JOBS=${TOOL_DEPS_JOBS:-2}
        case "$P5_SOURCE_JOBS" in ''|*[!0-9]*|0) printf 'TOOL_DEPS_JOBS must be a positive integer.\n' >&2; return 2 ;; esac
        mkdir -p "$P5_SOURCE_PREFIX/bin" "$P5_SOURCE_PREFIX/.installed" "$P5_SOURCE_ROOT/$P5_SOURCE_ARCH/logs" || return $?
    fi
    while IFS=$'\t' read -r scope name version bytes sha url; do
        if [ -n "${selected[0]+yes}" ]; then case " ${selected[*]} " in *" $name "*) ;; *) continue ;; esac; fi
        case "$scope" in ''|'#'*) continue ;; build) [ "$mode" = build ] || continue ;; esac
        [ "$action" = fetch ] || ! p5_source_installed "$name" "$version" "$sha" || continue
        archive="$P5_SOURCE_ROOT/cache/${url##*/}"
        p5_source_fetch "$url" "$bytes" "$sha" "$archive" || return $?
        [ "$action" != fetch ] || continue
        P5_SOURCE_LOG=$(mktemp "$P5_SOURCE_ROOT/$P5_SOURCE_ARCH/logs/$name-$version.XXXXXX") || return $?
        printf '[BUILD] %s %s | Log: %s\n' "$name" "$version" "$P5_SOURCE_LOG" >&2
        # Explicit stage failures also cover Bash 3.2 and conditional callers,
        # where errexit alone can allow make/install after configure failed.
        (p5_source_build "$name" "$archive") > "$P5_SOURCE_LOG" 2>&1 || return $?
        receipt="$P5_SOURCE_PREFIX/.installed/$name"
        printf '%s\t%s\t%s\n' "$version" "$sha" "$P5_SOURCE_PREFIX" > "$receipt.tmp" || return $?
        mv -f -- "$receipt.tmp" "$receipt" || return $?
        P5_SOURCE_LOG=
    done < "$P5_MACOS_DEPS/sources.tsv"
    if [ "$action" != fetch ]; then
        p5_source_verify "$mode" ${selected[@]+"${selected[@]}"} || return $?
        printf 'Dependencies ready: %s\n' "$P5_SOURCE_PREFIX" >&2
    fi
}
if [ "${BASH_SOURCE[0]}" = "$0" ]; then
    set -euo pipefail
    p5_macos_install_main "$@"
fi
