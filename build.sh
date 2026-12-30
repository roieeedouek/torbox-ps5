#!/usr/bin/env bash
# Builds TorBox for PS5.
#
#   ./build.sh host      Linux build for testing on the PC        -> build/host/torbox-ps5
#   ./build.sh payload   PS5 payload for elfldr (port 9021)       -> build/torbox-ps5.elf
#   ./build.sh title     PS5 title (home-screen tile) PPSA97630   -> build/PPSA97630/
#   ./build.sh package   payload + title + README in a zip        -> build/torbox-ps5-<version>.zip
#   ./build.sh all       all of the above
#
# Toolchains are used where they are (read-only, not copied into this repo):
#   PS5_PAYLOAD_SDK  payload SDK with curl/OpenSSL  (default ../deps/ps5-sdk-full)
#   PS5_DEPS         the deps folder                (default ../deps)
#   PS5_HOMEBREW     libcurl/OpenSSL for the payload (default $PS5_PAYLOAD_SDK/target/user/homebrew)
#   CA_BUNDLE        CA certificates to embed       (default /etc/ssl/certs/ca-certificates.crt, else /etc/ssl/cert.pem)
#   HOST_CURL        libcurl prefix for the host build (default: linuxbrew's or Homebrew's, else the system's)
set -euo pipefail
here=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)
deps=${PS5_DEPS:-$(cd -- "$here/.." && pwd)/deps}
sdk=${PS5_PAYLOAD_SDK:-$deps/ps5-sdk-full}
if [[ -n ${CA_BUNDLE:-} ]]; then
    ca=$CA_BUNDLE
elif [[ -f /etc/ssl/certs/ca-certificates.crt ]]; then
    ca=/etc/ssl/certs/ca-certificates.crt
else
    ca=/etc/ssl/cert.pem
fi
out=$here/build
version=$(sed -n 's/^#define APP_VERSION "\(.*\)"/\1/p' "$here/src/app.h")
srcs=("$here"/src/*.c)
warn=(-Wall -Wextra -Wno-unused-parameter -Wno-sign-compare -Wno-missing-field-initializers -Wno-format-truncation -Wno-unknown-warning-option)

gen_assets() {
    mkdir -p "$out/gen"
    python3 -I "$here/tools/embed.py" "$here/web" "$ca" "$out/gen/assets.c"
}

build_host() {
    gen_assets
    local curl=${HOST_CURL:-}
    if [[ -z $curl ]]; then
        for candidate in /home/linuxbrew/.linuxbrew/opt/curl /opt/homebrew/opt/curl /usr/local/opt/curl; do
            if [[ -d $candidate ]]; then curl=$candidate; break; fi
        done
    fi
    local cflags=() ldflags=(-lcurl -lpthread)
    if [[ -n $curl && -d $curl ]]; then
        cflags+=(-I"$curl/include")
        ldflags=(-L"$curl/lib" -Wl,-rpath,"$curl/lib" -lcurl -lpthread)
    fi
    mkdir -p "$out/host"
    cc -O2 -g "${warn[@]}" -I"$here/src" "${cflags[@]}" "${srcs[@]}" "$out/gen/assets.c" \
        "${ldflags[@]}" -o "$out/host/torbox-ps5"
    echo "host: $out/host/torbox-ps5"
}

build_payload() {
    gen_assets
    local hb=${PS5_HOMEBREW:-$sdk/target/user/homebrew}
    # The SDK's start-up code only knows the firmwares in its table; on others the payload quits before main().
    python3 -I -c 'import sys; sys.exit(b"\0\0\x42\x14" not in open(sys.argv[1], "rb").read())' "$sdk/target/lib/crt1.o" ||
        echo "warning: the payload won't start on firmware 14.42: $sdk needs ps5-payload-dev/sdk dfcd88c or newer" >&2
    local ppath=$PATH # macOS: the SDK's clang wrapper needs Homebrew's LLVM 18 on PATH
    for llvm in /opt/homebrew/opt/llvm@18/bin /usr/local/opt/llvm@18/bin; do
        if [[ -d $llvm ]]; then ppath="$llvm:$ppath"; break; fi
    done
    PATH=$ppath PS5_PAYLOAD_SDK=$sdk "$sdk/bin/prospero-clang" -O2 "${warn[@]}" -DCURL_STATICLIB -I"$here/src" -I"$hb/include" \
        "${srcs[@]}" "$out/gen/assets.c" -L"$hb/lib" -lcurl -lpsl -lssl -lcrypto -lzstd -lz -lpthread \
        -o "$out/torbox-ps5.elf"
    PATH=$ppath "$sdk/bin/llvm-strip" --strip-debug "$out/torbox-ps5.elf" 2>/dev/null || true
    echo "payload: $out/torbox-ps5.elf ($(wc -c < "$out/torbox-ps5.elf" | tr -d ' ') bytes)"
}

build_title() {
    bash "$here/title/build_title.sh" "$out"
}

package() {
    [[ -f $out/torbox-ps5.elf ]] || build_payload
    [[ -f $out/PPSA97630/eboot.bin ]] || build_title
    local pkg=$out/torbox-ps5-$version
    rm -rf "$pkg" "$pkg.zip"
    mkdir -p "$pkg"
    cp "$out/torbox-ps5.elf" "$pkg/"
    cp -r "$out/PPSA97630" "$pkg/"
    cp "$here/README.md" "$pkg/"
    (cd "$out" && python3 -I -m zipfile -c "torbox-ps5-$version.zip" "torbox-ps5-$version")
    echo "package: $pkg.zip"
}

case ${1:-all} in
host) build_host ;;
payload) build_payload ;;
title) build_title ;;
package) package ;;
all) build_host && build_payload && build_title && package ;;
*) echo "usage: $0 host|payload|title|package|all" >&2; exit 2 ;;
esac
