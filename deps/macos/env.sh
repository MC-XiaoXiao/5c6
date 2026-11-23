#!/usr/bin/env bash
# Shared by the entry point, dependency installer and standalone builders.
P5_MACOS_DEPS=$(CDPATH= cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd -P)
p5_macos_method() {
    case "${TOOL_MACOS_DEPS:-auto}" in
        auto) if [ "$(p5_host_arch)" = x86_64 ]; then printf 'source\n'; else printf 'brew\n'; fi ;;
        source|brew) printf '%s\n' "$TOOL_MACOS_DEPS" ;;
        *) printf 'TOOL_MACOS_DEPS must be auto, source or brew.\n' >&2; return 2 ;;
    esac
}
p5_macos_source_env() {
    P5_SOURCE_ARCH=$(p5_host_arch) || return $?
    P5_SOURCE_ROOT=${TOOL_MACOS_DEPS_DIR:-"$P5_MACOS_DEPS/local"}
    case "$P5_SOURCE_ROOT" in /*) ;; *) P5_SOURCE_ROOT="$PWD/$P5_SOURCE_ROOT" ;; esac
    P5_SOURCE_ROOT=${P5_SOURCE_ROOT%/}
    [ -n "$P5_SOURCE_ROOT" ] || { printf 'TOOL_MACOS_DEPS_DIR must be a dedicated directory, not /.\n' >&2; return 2; }
    P5_SOURCE_PREFIX="$P5_SOURCE_ROOT/$P5_SOURCE_ARCH/prefix"
    # Resolve a relative override once, before a builder changes directory.
    export TOOL_MACOS_DEPS_DIR="$P5_SOURCE_ROOT"
    p5_prepend_path PATH "$P5_SOURCE_PREFIX/libexec/cmake/bin"
    p5_prepend_path PATH "$P5_SOURCE_PREFIX/bin"
}
p5_macos_source_build_env() {
    p5_macos_source_env || return $?
    # Only use this installation's headers/libraries. Inherited Kit and package
    # manager paths must not select a different libplist/OpenSSL during linking.
    unset LD_LIBRARY_PATH DYLD_LIBRARY_PATH PKG_CONFIG_SYSROOT_DIR
    export PKG_CONFIG_PATH="$P5_SOURCE_PREFIX/lib/pkgconfig:$P5_SOURCE_PREFIX/share/pkgconfig"
    export PKG_CONFIG_LIBDIR="$PKG_CONFIG_PATH"
    export CMAKE_PREFIX_PATH="$P5_SOURCE_PREFIX"
    export CMAKE_IGNORE_PREFIX_PATH='/opt/homebrew:/usr/local:/opt/local'
    export LIBTOOLIZE="$P5_SOURCE_PREFIX/bin/glibtoolize"
}
