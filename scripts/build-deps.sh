#!/usr/bin/env bash
#
# Build every third-party library used by the PHP packages as a static
# library. The result is a relocatable dependency prefix (.deps) that the
# PHP build consumes; nothing in it points at Homebrew or distribution
# packages.
#
#   PLATFORM=macos ARCH=arm64 scripts/build-deps.sh
#   PLATFORM=linux ARCH=x86_64 scripts/build-deps.sh
#
# Optional environment:
#   DEPS            prefix to install into (default: .deps)
#   WORK            scratch directory (default: .work/deps)
#   DEPS_URL_PREFIX prefix for github.com release URLs, e.g. a mirror
#   KEEP_WORK=1     keep extracted sources for debugging

set -euo pipefail

PLATFORM="${PLATFORM:-${1:-}}"
ARCH="${ARCH:-${2:-}}"

usage() {
    echo "usage: PLATFORM=<macos|linux> ARCH=<arm64|x86_64> $0" >&2
    exit 2
}

case "$PLATFORM" in macos | linux) ;; *) usage ;; esac
case "$ARCH" in arm64 | x86_64) ;; *) usage ;; esac

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
# shellcheck source=scripts/deps.env
. "$ROOT/scripts/deps.env"

DEPS="${DEPS:-$ROOT/.deps}"
WORK="${WORK:-$ROOT/.work/deps}"
MACOS_DEPLOYMENT_TARGET="${MACOS_DEPLOYMENT_TARGET:-12.0}"
JOBS="${JOBS:-$(getconf _NPROCESSORS_ONLN 2>/dev/null || echo 4)}"
CMAKE_BIN="${CMAKE_BIN:-cmake}"

export LC_ALL=C

log() { printf '\n==> %s\n' "$*"; }
die() {
    printf 'error: %s\n' "$*" >&2
    exit 1
}

fetch() {
    local url="$1" out="$2"
    if [ -s "$WORK/$out" ]; then
        return
    fi
    log "download $out"
    mkdir -p "$WORK"
    curl -fsSL --retry 3 --retry-delay 3 --connect-timeout 30 \
        -o "$WORK/$out.part" "$url" || die "failed to download $url"
    mv "$WORK/$out.part" "$WORK/$out"
}

untar() {
    local archive="$1" dir="$2"
    if [ ! -d "$WORK/$dir" ]; then
        log "extract $archive"
        tar -xf "$WORK/$archive" -C "$WORK"
    fi
    [ -d "$WORK/$dir" ] || die "expected $WORK/$dir after extracting $archive"
}

gh() {
    printf '%shttps://github.com/%s' "${DEPS_URL_PREFIX:-}" "$1"
}

# ── platform setup ────────────────────────────────────────────────────────────

if [ "$PLATFORM" = "macos" ]; then
    export MACOSX_DEPLOYMENT_TARGET="$MACOS_DEPLOYMENT_TARGET"
    SDKROOT="$(xcrun --sdk macosx --show-sdk-path)"
    export SDKROOT
    CC="$(xcrun --find clang)"
    CXX="$(xcrun --find clang++)"
    CFLAGS_BASE="-O2 -fPIC -arch $ARCH -mmacosx-version-min=$MACOS_DEPLOYMENT_TARGET -isysroot $SDKROOT"
    LDFLAGS_BASE="-L$DEPS/lib -arch $ARCH -mmacosx-version-min=$MACOS_DEPLOYMENT_TARGET -isysroot $SDKROOT"
    CMAKE_PLATFORM=(
        "-DCMAKE_OSX_ARCHITECTURES=$ARCH"
        "-DCMAKE_OSX_DEPLOYMENT_TARGET=$MACOS_DEPLOYMENT_TARGET"
        "-DCMAKE_OSX_SYSROOT=$SDKROOT"
    )
    OPENSSL_TARGET="darwin64-${ARCH}-cc"
    OPENSSL_EXTRA=("-mmacosx-version-min=$MACOS_DEPLOYMENT_TARGET")
else
    if [ "$ARCH" = "x86_64" ]; then
        OPENSSL_TARGET="linux-x86_64"
    else
        OPENSSL_TARGET="linux-aarch64"
    fi
    CFLAGS_BASE="-O2 -fPIC"
    LDFLAGS_BASE="-L$DEPS/lib"
    CMAKE_PLATFORM=()
    OPENSSL_EXTRA=("-fPIC")
    CC="${CC:-cc}"
    CXX="${CXX:-c++}"
fi

export CC CXX
export CFLAGS="$CFLAGS_BASE"
export CXXFLAGS="$CFLAGS_BASE"
export LDFLAGS="$LDFLAGS_BASE"
export CPPFLAGS="-I$DEPS/include"
export PKG_CONFIG_PATH="$DEPS/lib/pkgconfig:$DEPS/lib64/pkgconfig"
export PKG_CONFIG_LIBDIR="$PKG_CONFIG_PATH"

mkdir -p "$WORK" "$DEPS" "$DEPS/licenses"
command -v "$CMAKE_BIN" >/dev/null 2>&1 || die "cmake is required"

# ── build helpers ─────────────────────────────────────────────────────────────

copy_license() {
    local src="$1" dst="$2"
    [ -f "$src" ] || return 0
    mkdir -p "$(dirname "$DEPS/licenses/$dst")"
    cp "$src" "$DEPS/licenses/$dst"
}

cmake_build() {
    local src="$1" build="$2"
    shift 2
    log "cmake configure $(basename "$src")"
    "$CMAKE_BIN" -S "$src" -B "$build" \
        -DCMAKE_INSTALL_PREFIX="$DEPS" \
        -DCMAKE_BUILD_TYPE=Release \
        -DCMAKE_POSITION_INDEPENDENT_CODE=ON \
        -DCMAKE_PREFIX_PATH="$DEPS" \
        "${CMAKE_PLATFORM[@]}" \
        "$@"
    "$CMAKE_BIN" --build "$build" --parallel "$JOBS"
    "$CMAKE_BIN" --install "$build"
}

# ── dependencies ──────────────────────────────────────────────────────────────

build_zlib() {
    fetch "$(gh "madler/zlib/releases/download/v${ZLIB_VERSION}/zlib-${ZLIB_VERSION}.tar.gz")" \
        "zlib-${ZLIB_VERSION}.tar.gz"
    untar "zlib-${ZLIB_VERSION}.tar.gz" "zlib-${ZLIB_VERSION}"
    log "build zlib ${ZLIB_VERSION}"
    (
        cd "$WORK/zlib-${ZLIB_VERSION}"
        ./configure --prefix="$DEPS" --static
        make -j"$JOBS"
        make install
    )
    rm -f "$DEPS"/lib/libz.so* "$DEPS"/lib/libz.*dylib
    copy_license "$WORK/zlib-${ZLIB_VERSION}/LICENSE" "zlib/LICENSE"
}

build_sqlite3() {
    fetch "https://www.sqlite.org/2026/sqlite-amalgamation-${SQLITE_VERSION}.zip" \
        "sqlite-amalgamation-${SQLITE_VERSION}.zip"
    if [ ! -d "$WORK/sqlite-amalgamation-${SQLITE_VERSION}" ]; then
        log "extract sqlite-amalgamation-${SQLITE_VERSION}.zip"
        unzip -q "$WORK/sqlite-amalgamation-${SQLITE_VERSION}.zip" -d "$WORK"
    fi
    local src="$WORK/sqlite-amalgamation-${SQLITE_VERSION}"
    log "build SQLite ${SQLITE_VERSION}"
    "${CC:-cc}" $CFLAGS_BASE -I"$src" -c "$src/sqlite3.c" -o "$WORK/sqlite3.o"
    ar rcs "$DEPS/lib/libsqlite3.a" "$WORK/sqlite3.o"
    cp "$src/sqlite3.h" "$src/sqlite3ext.h" "$DEPS/include/"
    cat >"$DEPS/lib/pkgconfig/sqlite3.pc" <<EOF
prefix=${DEPS}
exec_prefix=\${prefix}
libdir=\${exec_prefix}/lib
includedir=\${prefix}/include

Name: SQLite
Description: SQLite embedded database
Version: 3.54.1
Libs: -L\${libdir} -lsqlite3
Libs.private: -lm -lpthread -ldl
Cflags: -I\${includedir}
EOF
    printf 'SQLite is in the public domain. See https://www.sqlite.org/copyright.html\n' \
        >"$DEPS/licenses/sqlite3.txt"
}

build_openssl() {
    fetch "$(gh "openssl/openssl/releases/download/openssl-${OPENSSL_VERSION}/openssl-${OPENSSL_VERSION}.tar.gz")" \
        "openssl-${OPENSSL_VERSION}.tar.gz"
    untar "openssl-${OPENSSL_VERSION}.tar.gz" "openssl-${OPENSSL_VERSION}"
    log "build OpenSSL ${OPENSSL_VERSION} (${OPENSSL_TARGET})"
    (
        cd "$WORK/openssl-${OPENSSL_VERSION}"
        # The darwin64 targets already supply -arch; do not feed the global
        # CFLAGS back into Configure or it treats the arch as a target.
        unset CFLAGS CXXFLAGS LDFLAGS CPPFLAGS
        perl ./Configure "$OPENSSL_TARGET" \
            --prefix="$DEPS" \
            --libdir="$DEPS/lib" \
            --openssldir="$DEPS/ssl" \
            no-shared no-tests no-docs no-apps \
            "${OPENSSL_EXTRA[@]}"
        make -j"$JOBS"
        make install_sw
    )
    copy_license "$WORK/openssl-${OPENSSL_VERSION}/LICENSE.txt" "openssl/LICENSE.txt"
}

build_libxml2() {
    fetch "$(gh "GNOME/libxml2/archive/refs/tags/v${LIBXML2_VERSION}.tar.gz")" \
        "libxml2-${LIBXML2_VERSION}.tar.gz"
    untar "libxml2-${LIBXML2_VERSION}.tar.gz" "libxml2-${LIBXML2_VERSION}"
    local iconv_cmake=()
    if [ "$PLATFORM" = "macos" ]; then
        iconv_cmake=(
            "-DIconv_INCLUDE_DIR=$DEPS/include"
            "-DIconv_LIBRARY=$DEPS/lib/libiconv.a"
        )
    fi
    cmake_build "$WORK/libxml2-${LIBXML2_VERSION}" "$WORK/build-libxml2" \
        -DBUILD_SHARED_LIBS=OFF \
        -DLIBXML2_WITH_PYTHON=OFF \
        -DLIBXML2_WITH_LZMA=OFF \
        -DLIBXML2_WITH_ZLIB=ON \
        -DLIBXML2_WITH_ICONV=ON \
        -DLIBXML2_WITH_HTTP=OFF \
        -DLIBXML2_WITH_FTP=OFF \
        -DZLIB_LIBRARY="$DEPS/lib/libz.a" \
        -DZLIB_INCLUDE_DIR="$DEPS/include" \
        "${iconv_cmake[@]+"${iconv_cmake[@]}"}"
    copy_license "$WORK/libxml2-${LIBXML2_VERSION}/Copyright" "libxml2/Copyright"
}

build_oniguruma() {
    fetch "$(gh "kkos/oniguruma/releases/download/v${ONIGURUMA_VERSION}/onig-${ONIGURUMA_VERSION}.tar.gz")" \
        "onig-${ONIGURUMA_VERSION}.tar.gz"
    untar "onig-${ONIGURUMA_VERSION}.tar.gz" "onig-${ONIGURUMA_VERSION}"
    log "build oniguruma ${ONIGURUMA_VERSION}"
    (
        cd "$WORK/onig-${ONIGURUMA_VERSION}"
        ./configure --prefix="$DEPS" --disable-shared --enable-static
        make -j"$JOBS"
        make install
    )
    copy_license "$WORK/onig-${ONIGURUMA_VERSION}/COPYING" "oniguruma/COPYING"
}

build_libpng() {
    fetch "https://download.sourceforge.net/libpng/libpng-${LIBPNG_VERSION}.tar.gz" \
        "libpng-${LIBPNG_VERSION}.tar.gz"
    untar "libpng-${LIBPNG_VERSION}.tar.gz" "libpng-${LIBPNG_VERSION}"
    log "build libpng ${LIBPNG_VERSION}"
    (
        cd "$WORK/libpng-${LIBPNG_VERSION}"
        ./configure --prefix="$DEPS" \
            --disable-shared --enable-static \
            --with-zlib-prefix="$DEPS"
        make -j"$JOBS"
        make install
    )
    copy_license "$WORK/libpng-${LIBPNG_VERSION}/LICENSE" "libpng/LICENSE"
}

build_libjpeg_turbo() {
    fetch "$(gh "libjpeg-turbo/libjpeg-turbo/releases/download/${LIBJPEG_TURBO_VERSION}/libjpeg-turbo-${LIBJPEG_TURBO_VERSION}.tar.gz")" \
        "libjpeg-turbo-${LIBJPEG_TURBO_VERSION}.tar.gz"
    untar "libjpeg-turbo-${LIBJPEG_TURBO_VERSION}.tar.gz" "libjpeg-turbo-${LIBJPEG_TURBO_VERSION}"
    cmake_build "$WORK/libjpeg-turbo-${LIBJPEG_TURBO_VERSION}" "$WORK/build-libjpeg-turbo" \
        -DENABLE_SHARED=OFF \
        -DENABLE_STATIC=ON \
        -DWITH_SIMD=OFF \
        -DWITH_TURBOJPEG=OFF
    copy_license "$WORK/libjpeg-turbo-${LIBJPEG_TURBO_VERSION}/LICENSE.md" "libjpeg-turbo/LICENSE.md"
}

build_freetype() {
    fetch "https://download.savannah.gnu.org/releases/freetype/freetype-${FREETYPE_VERSION}.tar.gz" \
        "freetype-${FREETYPE_VERSION}.tar.gz"
    untar "freetype-${FREETYPE_VERSION}.tar.gz" "freetype-${FREETYPE_VERSION}"
    log "build freetype ${FREETYPE_VERSION}"
    (
        cd "$WORK/freetype-${FREETYPE_VERSION}"
        ./configure --prefix="$DEPS" \
            --disable-shared --enable-static \
            --without-harfbuzz --without-brotli --without-bzip2 \
            --with-zlib="$DEPS" --with-png="$DEPS"
        make -j"$JOBS"
        make install
    )
    copy_license "$WORK/freetype-${FREETYPE_VERSION}/docs/FTL.TXT" "freetype/FTL.TXT"
    copy_license "$WORK/freetype-${FREETYPE_VERSION}/docs/GPLv2.TXT" "freetype/GPLv2.TXT"
}

build_libsodium() {
    fetch "$(gh "jedisct1/libsodium/releases/download/${LIBSODIUM_VERSION}-RELEASE/libsodium-${LIBSODIUM_VERSION}.tar.gz")" \
        "libsodium-${LIBSODIUM_VERSION}.tar.gz"
    untar "libsodium-${LIBSODIUM_VERSION}.tar.gz" "libsodium-${LIBSODIUM_VERSION}"
    log "build libsodium ${LIBSODIUM_VERSION}"
    # libsodium embeds its own Argon2 under the same public names as
    # libargon2. Rename its private copy so both extensions can be linked.
    local argon2_renames=(
        argon2_ctx argon2_hash argon2_verify
        argon2i_hash_encoded argon2i_hash_raw argon2i_verify
        argon2id_hash_encoded argon2id_hash_raw argon2id_verify
        argon2_fill_memory_blocks argon2_initialize argon2_finalize
        argon2_validate_inputs argon2_decode_string argon2_encode_string
        argon2_fill_segment_ref argon2_fill_segment_avx2
        argon2_fill_segment_avx512f argon2_fill_segment_ssse3
    )
    local argon2_flags="" symbol
    for symbol in "${argon2_renames[@]}"; do
        argon2_flags="$argon2_flags -D${symbol}=sodium_${symbol}"
    done
    (
        cd "$WORK/libsodium-${LIBSODIUM_VERSION}"
        export CPPFLAGS="$CPPFLAGS $argon2_flags"
        ./configure --prefix="$DEPS" --disable-shared --enable-static
        make -j"$JOBS"
        make install
    )
    if command -v nm >/dev/null 2>&1; then
        nm "$DEPS/lib/libsodium.a" >"$WORK/nm-libsodium.txt" 2>/dev/null || true
        grep -q 'sodium_argon2id_hash_raw' "$WORK/nm-libsodium.txt" \
            || die "libsodium argon2 symbol rename failed"
    fi
    copy_license "$WORK/libsodium-${LIBSODIUM_VERSION}/LICENSE" "libsodium/LICENSE"
}

build_gmp() {
    fetch "https://ftp.gnu.org/gnu/gmp/gmp-${GMP_VERSION}.tar.xz" \
        "gmp-${GMP_VERSION}.tar.xz"
    untar "gmp-${GMP_VERSION}.tar.xz" "gmp-${GMP_VERSION}"
    log "build gmp ${GMP_VERSION}"
    (
        cd "$WORK/gmp-${GMP_VERSION}"
        local gmp_args=(--prefix="$DEPS" --disable-shared --enable-static --enable-cxx=no)
        # GMP's hand-written x86_64 assembly is not PIC on macOS and newer
        # linkers reject the text relocations when linking a PIE executable.
        if [ "$PLATFORM" = "macos" ]; then
            gmp_args+=(--disable-assembly)
        fi
        ./configure "${gmp_args[@]}"
        make -j"$JOBS"
        make install
    )
    copy_license "$WORK/gmp-${GMP_VERSION}/COPYINGv3" "gmp/COPYINGv3"
    copy_license "$WORK/gmp-${GMP_VERSION}/COPYING.LESSERv3" "gmp/COPYING.LESSERv3"
}

build_argon2() {
    fetch "$(gh "P-H-C/phc-winner-argon2/archive/refs/tags/${ARGON2_VERSION}.tar.gz")" \
        "argon2-${ARGON2_VERSION}.tar.gz"
    untar "argon2-${ARGON2_VERSION}.tar.gz" "phc-winner-argon2-${ARGON2_VERSION}"
    local src="$WORK/phc-winner-argon2-${ARGON2_VERSION}"
    log "build argon2 ${ARGON2_VERSION}"
    # libsodium also exports blake2b_* symbols. libargon2's internal blake2b
    # state layout differs, so prefix its copy to avoid the linker binding
    # argon2's calls to libsodium's implementation (stack corruption).
    local blake_renames=(
        blake2b blake2b_init blake2b_init_key blake2b_init_param
        blake2b_update blake2b_final blake2b_long
    )
    local blake_flags="" symbol
    for symbol in "${blake_renames[@]}"; do
        blake_flags="$blake_flags -D${symbol}=php_argon2_${symbol}"
    done
    (
        cd "$src"
        CFLAGS="$CFLAGS_BASE $blake_flags" make -j"$JOBS" OPTTARGET=none libargon2.a
    )
    [ -f "$src/libargon2.a" ] || die "argon2 static library was not produced"
    cp "$src/libargon2.a" "$DEPS/lib/libargon2.a"
    if command -v nm >/dev/null 2>&1; then
        nm "$DEPS/lib/libargon2.a" >"$WORK/nm-argon2.txt" 2>/dev/null || true
        grep -q 'php_argon2_blake2b_init' "$WORK/nm-argon2.txt" \
            || die "argon2 blake2b symbol rename failed"
    fi
    mkdir -p "$DEPS/include"
    cp "$src/include/argon2.h" "$DEPS/include/argon2.h"
    cat >"$DEPS/lib/pkgconfig/libargon2.pc" <<EOF
prefix=${DEPS}
exec_prefix=\${prefix}
libdir=\${exec_prefix}/lib
includedir=\${prefix}/include

Name: libargon2
Description: Argon2 password hashing library
Version: ${ARGON2_VERSION}
Libs: -L\${libdir} -largon2
Cflags: -I\${includedir}
EOF
    copy_license "$src/LICENSE" "argon2/LICENSE"
}

build_libzip() {
    fetch "$(gh "nih-at/libzip/releases/download/v${LIBZIP_VERSION}/libzip-${LIBZIP_VERSION}.tar.gz")" \
        "libzip-${LIBZIP_VERSION}.tar.gz"
    untar "libzip-${LIBZIP_VERSION}.tar.gz" "libzip-${LIBZIP_VERSION}"
    cmake_build "$WORK/libzip-${LIBZIP_VERSION}" "$WORK/build-libzip" \
        -DBUILD_SHARED_LIBS=OFF \
        -DBUILD_SHARED=OFF \
        -DBUILD_TOOLS=OFF \
        -DBUILD_REGRESS=OFF \
        -DBUILD_EXAMPLES=OFF \
        -DBUILD_DOC=OFF \
        -DENABLE_BZIP2=OFF \
        -DENABLE_LZMA=OFF \
        -DENABLE_ZSTD=OFF \
        -DENABLE_OPENSSL=OFF \
        -DZLIB_LIBRARY="$DEPS/lib/libz.a" \
        -DZLIB_INCLUDE_DIR="$DEPS/include"
    copy_license "$WORK/libzip-${LIBZIP_VERSION}/LICENSE" "libzip/LICENSE"
}

build_curl() {
    fetch "https://curl.se/download/curl-${CURL_VERSION}.tar.gz" \
        "curl-${CURL_VERSION}.tar.gz"
    untar "curl-${CURL_VERSION}.tar.gz" "curl-${CURL_VERSION}"
    log "build curl ${CURL_VERSION}"
    local ca_bundle ca_path
    if [ "$PLATFORM" = "macos" ]; then
        ca_bundle="/etc/ssl/cert.pem"
        ca_path=""
    else
        ca_bundle="/etc/ssl/certs/ca-certificates.crt"
        ca_path="/etc/ssl/certs"
    fi
    (
        cd "$WORK/curl-${CURL_VERSION}"
        local args=(
            --prefix="$DEPS"
            --disable-shared --enable-static
            --with-openssl="$DEPS"
            --with-zlib="$DEPS"
            --without-libidn2 --without-libpsl --without-brotli --without-zstd
            --without-libssh2 --without-nghttp2
            --disable-ldap --disable-ldaps --disable-rtsp
            --disable-dict --disable-telnet --disable-tftp
            --disable-pop3 --disable-imap --disable-smb --disable-gopher
            --disable-manual
            --with-ca-bundle="$ca_bundle"
        )
        if [ -n "$ca_path" ]; then
            args+=("--with-ca-path=$ca_path")
        fi
        ./configure "${args[@]}"
        make -j"$JOBS"
        make install
    )
    copy_license "$WORK/curl-${CURL_VERSION}/COPYING" "curl/COPYING"
}

build_icu() {
    fetch "$(gh "unicode-org/icu/releases/download/release-${ICU_VERSION}/icu4c-${ICU_VERSION}-sources.tgz")" \
        "icu4c-${ICU_VERSION}-sources.tgz"
    untar "icu4c-${ICU_VERSION}-sources.tgz" "icu"
    local src="$WORK/icu/source"
    [ -x "$src/configure" ] || die "ICU configure not found under $src"
    log "build ICU ${ICU_VERSION}"
    (
        cd "$src"
        ./configure --prefix="$DEPS" \
            --disable-shared --enable-static \
            --with-data-packaging=static \
            --disable-samples --disable-tests --disable-extras \
            --disable-icuio --disable-layoutex
        make -j"$JOBS"
        make install
    )
    copy_license "$WORK/icu/LICENSE" "icu/LICENSE"
}

build_libiconv() {
    fetch "https://ftp.gnu.org/pub/gnu/libiconv/libiconv-${LIBICONV_VERSION}.tar.gz" \
        "libiconv-${LIBICONV_VERSION}.tar.gz"
    untar "libiconv-${LIBICONV_VERSION}.tar.gz" "libiconv-${LIBICONV_VERSION}"
    log "build libiconv ${LIBICONV_VERSION}"
    (
        cd "$WORK/libiconv-${LIBICONV_VERSION}"
        ./configure --prefix="$DEPS" --disable-shared --enable-static
        make -j"$JOBS"
        make install
    )
    copy_license "$WORK/libiconv-${LIBICONV_VERSION}/COPYING" "libiconv/COPYING"
}

build_libpq() {
    fetch "https://ftp.postgresql.org/pub/source/v${POSTGRES_VERSION}/postgresql-${POSTGRES_VERSION}.tar.bz2" \
        "postgresql-${POSTGRES_VERSION}.tar.bz2"
    untar "postgresql-${POSTGRES_VERSION}.tar.bz2" "postgresql-${POSTGRES_VERSION}"
    log "build libpq ${POSTGRES_VERSION}"
    (
        cd "$WORK/postgresql-${POSTGRES_VERSION}"
        ./configure --prefix="$DEPS" \
            --without-readline --without-zlib --without-icu \
            --with-openssl --disable-rpath
        # The libpq "must not call exit()" check matches pthread_exit from the
        # statically linked OpenSSL and aborts the build. We only ship libpq.a,
        # so drop the shared-library check.
        if [ -f src/interfaces/libpq/Makefile ]; then
            sed -i.bak 's/^all: all-lib libpq-refs-stamp$/all: all-lib/' \
                src/interfaces/libpq/Makefile
        fi
        make -j"$JOBS"
        make -C src/interfaces/libpq install
        make -C src/include install
        make -C src/bin/pg_config install
        # Static libpq calls the *public* encoding helpers, which only the
        # _shlib variants provide; the plain .a variants compile them with
        # -DUSE_PRIVATE_ENCODING_FUNCS.
        cp src/common/libpgcommon_shlib.a "$DEPS/lib/"
        cp src/port/libpgport_shlib.a "$DEPS/lib/"
    )
    # libpq, libpgcommon and libpgport reference each other. Merge them into
    # a single archive so a plain "-lpq" resolves the circular references.
    if [ "$PLATFORM" = "macos" ]; then
        libtool -static -o "$DEPS/lib/libpq-merged.a" \
            "$DEPS/lib/libpq.a" "$DEPS/lib/libpgcommon_shlib.a" "$DEPS/lib/libpgport_shlib.a"
        mv "$DEPS/lib/libpq-merged.a" "$DEPS/lib/libpq.a"
    else
        (
            cd "$DEPS/lib"
            ar -M <<'AREOF'
CREATE libpq-merged.a
ADDLIB libpq.a
ADDLIB libpgcommon_shlib.a
ADDLIB libpgport_shlib.a
SAVE
END
AREOF
            mv libpq-merged.a libpq.a
        )
    fi
    rm -f "$DEPS"/lib/libpq.so*
    copy_license "$WORK/postgresql-${POSTGRES_VERSION}/COPYRIGHT" "postgresql/COPYRIGHT"
}

# ── main ──────────────────────────────────────────────────────────────────────

build_zlib
build_sqlite3
build_openssl
if [ "$PLATFORM" = "macos" ]; then
    build_libiconv
fi
build_libxml2
build_oniguruma
build_libpng
build_libjpeg_turbo
build_freetype
build_libsodium
build_gmp
build_argon2
build_libzip
build_curl
build_icu
build_libpq

log "remove shared libraries"
find "$DEPS/lib" -maxdepth 2 \( -name '*.so' -o -name '*.so.*' -o -name '*.dylib' \) -delete

log "check static libraries"
for lib in \
    libssl.a libcrypto.a libz.a libsqlite3.a libxml2.a libonig.a libcurl.a libzip.a \
    libsodium.a libgmp.a libicuuc.a libicui18n.a libicudata.a libargon2.a \
    libpng16.a libjpeg.a libfreetype.a libpq.a libpgcommon_shlib.a libpgport_shlib.a; do
    [ -f "$DEPS/lib/$lib" ] || die "missing static library: $lib"
done
if [ "$PLATFORM" = "macos" ]; then
    [ -f "$DEPS/lib/libiconv.a" ] || die "missing static library: libiconv.a"
fi

{
    echo "platform=$PLATFORM"
    echo "arch=$ARCH"
    echo "openssl=$OPENSSL_VERSION"
    echo "zlib=$ZLIB_VERSION"
    echo "libxml2=$LIBXML2_VERSION"
    echo "oniguruma=$ONIGURUMA_VERSION"
    echo "curl=$CURL_VERSION"
    echo "libzip=$LIBZIP_VERSION"
    echo "libsodium=$LIBSODIUM_VERSION"
    echo "gmp=$GMP_VERSION"
    echo "icu=$ICU_VERSION"
    echo "argon2=$ARGON2_VERSION"
    echo "libpng=$LIBPNG_VERSION"
    echo "libjpeg-turbo=$LIBJPEG_TURBO_VERSION"
    echo "freetype=$FREETYPE_VERSION"
    echo "postgresql=$POSTGRES_VERSION"
} >"$DEPS/deps-versions.txt"
touch "$DEPS/.complete"

if [ "${KEEP_WORK:-0}" != "1" ]; then
    rm -rf "$WORK"
fi

log "done: $DEPS"
