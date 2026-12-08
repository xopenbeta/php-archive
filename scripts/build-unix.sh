#!/usr/bin/env bash
#
# Build a relocatable PHP package (CLI, CGI, FPM, phpdbg) for macOS or Linux.
#
#   scripts/build-unix.sh <macos|linux> <arm64|x86_64> <php-version>
#
# All third-party libraries are linked statically from a dependency prefix
# produced by scripts/build-deps.sh, so the package only depends on the
# platform C library.

set -euo pipefail

PLATFORM="${1:-${PLATFORM:-}}"
ARCH="${2:-${ARCH:-}}"
PHP_VERSION="${3:-${PHP_VERSION:-}}"

usage() {
    echo "usage: $0 <macos|linux> <arm64|x86_64> <php-version>" >&2
    exit 2
}

case "$PLATFORM" in macos | linux) ;; *) usage ;; esac
case "$ARCH" in arm64 | x86_64) ;; *) usage ;; esac
[ -n "$PHP_VERSION" ] || usage

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
DEPS="${DEPS:-$ROOT/.deps}"
WORK="${WORK:-$ROOT/.work/php-${PHP_VERSION}-${PLATFORM}-${ARCH}}"
STAGE="${STAGE:-$ROOT/.stage/php-${PHP_VERSION}-${PLATFORM}-${ARCH}}"
MACOS_DEPLOYMENT_TARGET="${MACOS_DEPLOYMENT_TARGET:-12.0}"
JOBS="${JOBS:-$(getconf _NPROCESSORS_ONLN 2>/dev/null || echo 4)}"

INSTALL_DIR="php-${PHP_VERSION}-${PLATFORM}-${ARCH}"

# Static Zend OPcache only works out of the box on PHP 8.5+; 8.2-8.4 force a
# shared opcache that the relocatable package cannot load.
PHP_SHORT="${PHP_VERSION%.*}"
case "$PHP_SHORT" in
    8.2 | 8.3 | 8.4) OPCACHE_SUPPORTED=0 ;;
    *) OPCACHE_SUPPORTED=1 ;;
esac
export EXPECT_OPCACHE="$OPCACHE_SUPPORTED"
PKG="$ROOT/${INSTALL_DIR}.tar.gz"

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

sha256_of() {
    if command -v sha256sum >/dev/null 2>&1; then
        sha256sum "$1" | awk '{print $1}'
    else
        shasum -a 256 "$1" | awk '{print $1}'
    fi
}

# ── platform setup ────────────────────────────────────────────────────────────

if [ "$PLATFORM" = "macos" ]; then
    export MACOSX_DEPLOYMENT_TARGET="$MACOS_DEPLOYMENT_TARGET"
    SDKROOT="$(xcrun --sdk macosx --show-sdk-path)"
    export SDKROOT
    CC="$(xcrun --find clang)"
    CXX="$(xcrun --find clang++)"
    CFLAGS_BASE="-O2 -g -fPIC -arch $ARCH -mmacosx-version-min=$MACOS_DEPLOYMENT_TARGET -isysroot $SDKROOT"
    LDFLAGS_BASE="-L$DEPS/lib -arch $ARCH -mmacosx-version-min=$MACOS_DEPLOYMENT_TARGET -isysroot $SDKROOT"
    LIBS_EXTRA="-lc++ -liconv -lssl -lcrypto -lz -framework CoreFoundation -framework CoreServices -framework SystemConfiguration"
    export PKG_CONFIG_LIBDIR="$DEPS/lib/pkgconfig:$DEPS/lib64/pkgconfig"
else
    CFLAGS_BASE="-O2 -g -fPIC"
    LDFLAGS_BASE="-L$DEPS/lib"
    LIBS_EXTRA="-lssl -lcrypto -lz -lm -lpthread -ldl -lstdc++"
    CC="${CC:-cc}"
    CXX="${CXX:-c++}"
    export PKG_CONFIG_LIBDIR="$DEPS/lib/pkgconfig:$DEPS/lib64/pkgconfig"
fi

export CC CXX
export CFLAGS="$CFLAGS_BASE"
export CXXFLAGS="$CFLAGS_BASE"
export LDFLAGS="$LDFLAGS_BASE"
export CPPFLAGS="-I$DEPS/include"
export PKG_CONFIG_PATH="$PKG_CONFIG_LIBDIR"
export PKG_CONFIG="pkg-config --static"
export LIBS="$LIBS_EXTRA"
export PATH="$DEPS/bin:$PATH"

[ -f "$DEPS/.complete" ] || die "dependency prefix $DEPS is incomplete; run scripts/build-deps.sh first"
for lib in \
    libssl.a libcrypto.a libz.a libsqlite3.a libxml2.a libonig.a libcurl.a libzip.a \
    libsodium.a libgmp.a libicuuc.a libicui18n.a libicudata.a libargon2.a \
    libpng16.a libjpeg.a libfreetype.a libpq.a libpgcommon_shlib.a libpgport_shlib.a; do
    [ -f "$DEPS/lib/$lib" ] || die "missing static library: $lib"
done
if [ "$PLATFORM" = "macos" ]; then
    [ -f "$DEPS/lib/libiconv.a" ] || die "missing static library: libiconv.a"
fi

# ── source ────────────────────────────────────────────────────────────────────

fetch "https://www.php.net/distributions/php-${PHP_VERSION}.tar.gz" "php-${PHP_VERSION}.tar.gz"
if [ -n "${PHP_SHA256:-}" ]; then
    actual="$(sha256_of "$WORK/php-${PHP_VERSION}.tar.gz")"
    [ "$actual" = "$PHP_SHA256" ] || die "sha256 mismatch for php-${PHP_VERSION}.tar.gz: $actual"
fi
if [ ! -d "$WORK/php-${PHP_VERSION}" ]; then
    log "extract php-${PHP_VERSION}.tar.gz"
    tar -xzf "$WORK/php-${PHP_VERSION}.tar.gz" -C "$WORK"
fi
SRC="$WORK/php-${PHP_VERSION}"

# opcache is hard-coded to build as a shared extension. Patch it to compile
# into the binaries so the packages do not need a relocatable extension_dir.
if [ "$OPCACHE_SUPPORTED" = "1" ]; then
log "patch opcache to build statically"
# Release tarballs ship a pre-generated configure script; patching config.m4
# alone has no effect. Force ext_shared=no inside the opcache block of the
# generated script (PHP 8.2-8.4 default to a shared opcache).
python3 - "$SRC/configure" <<'PYEOF'
import sys

path = sys.argv[1]
with open(path, encoding="utf-8") as handle:
    text = handle.read()

marker = 'if test "$PHP_OPCACHE" != "no"; then'
position = text.find(marker)
if position != -1:
    shared = text.find("ext_shared=yes", position)
    if shared != -1:
        text = text[:shared] + "ext_shared=no" + text[shared + len("ext_shared=yes") :]
        with open(path, "w", encoding="utf-8") as handle:
            handle.write(text)
PYEOF
fi

# ── configure ─────────────────────────────────────────────────────────────────

CONFIGURE_ARGS=(
    "--prefix=/$INSTALL_DIR"
    "--sysconfdir=/$INSTALL_DIR/etc"
    "--with-config-file-path=/$INSTALL_DIR/etc"
    "--with-config-file-scan-dir=/$INSTALL_DIR/etc/conf.d"
    --enable-fpm
    --with-fpm-user=nobody
    --with-fpm-group=nogroup
    --enable-mbstring
    --with-openssl="$DEPS"
    --with-curl
    --with-zlib="$DEPS"
    --with-zip
    --with-libxml
    --enable-dom
    --enable-simplexml
    --enable-xml
    --enable-xmlreader
    --enable-xmlwriter
    --enable-soap
    --with-sqlite3
    --with-pdo-sqlite
    --with-mysqli=mysqlnd
    --with-pdo-mysql=mysqlnd
    --with-pgsql="$DEPS"
    --with-pdo-pgsql="$DEPS"
    --enable-sockets
    --enable-pcntl
    --enable-shmop
    --enable-sysvmsg
    --enable-sysvsem
    --enable-sysvshm
    --enable-bcmath
    --enable-calendar
    --enable-exif
    --enable-ftp
    --enable-intl
    --enable-gd
    --with-jpeg
    --with-freetype
    --with-sodium
    --with-gmp
    --with-password-argon2
    --without-readline
    --without-pear
)

if [ "$PLATFORM" = "macos" ]; then
    CONFIGURE_ARGS+=(--with-iconv="$DEPS")
fi

if [ "$OPCACHE_SUPPORTED" = "0" ]; then
    CONFIGURE_ARGS+=(--disable-opcache)
fi

case "$PHP_VERSION" in
    8.2.*) CONFIGURE_ARGS+=(--enable-phpdbg) ;;
    8.4.* | 8.5.* | 8.6.* | 8.7.*) CONFIGURE_ARGS+=(--with-ftp-ssl) ;;
esac

log "configure php ${PHP_VERSION} (${PLATFORM}-${ARCH})"
if ! ( cd "$SRC" && ./configure "${CONFIGURE_ARGS[@]}" ); then
    printf '\n==> configure failed; tail of config.log:\n' >&2
    tail -n 200 "$SRC/config.log" >&2 || true
    exit 1
fi

# ── build ────────────────────────────────────────────────────────────────────

log "build php ${PHP_VERSION}"
(
    cd "$SRC"
    make -j"$JOBS"
)

if [ "$OPCACHE_SUPPORTED" = "1" ]; then
    [ ! -e "$SRC/modules/opcache.so" ] || die "opcache was built as a shared extension"
    "$SRC/sapi/cli/php" -n -m | grep -qx 'Zend OPcache' \
        || die "Zend OPcache is not compiled into the CLI binary"
fi

# ── install ──────────────────────────────────────────────────────────────────

log "install into $STAGE"
rm -rf "$STAGE"
mkdir -p "$STAGE"
(
    cd "$SRC"
    make install INSTALL_ROOT="$STAGE"
)

PKG_ROOT="$STAGE/$INSTALL_DIR"
[ -x "$PKG_ROOT/bin/php" ] || die "php binary was not installed"
rm -rf "$PKG_ROOT/php"          # man pages only
rm -f "$PKG_ROOT"/etc/*.default

# ── runtime configuration ────────────────────────────────────────────────────

mkdir -p "$PKG_ROOT/etc/conf.d"
cat >"$PKG_ROOT/etc/conf.d/README" <<'EOF'
Additional php.ini snippets can be dropped in this directory. The bundled
bin/activate script exports PHP_INI_SCAN_DIR pointing here.
EOF

cp "$SRC/php.ini-production" "$PKG_ROOT/etc/php.ini"
cat >>"$PKG_ROOT/etc/php.ini" <<'EOF'

; ── php-archive defaults ────────────────────────────────────────────────────
date.timezone = UTC
expose_php = Off
opcache.enable_cli = 0
EOF

cat >"$PKG_ROOT/etc/php-fpm.conf" <<'EOF'
[global]
pid = /tmp/php-fpm.pid
error_log = /tmp/php-fpm.log
daemonize = yes
emergency_restart_threshold = 10
emergency_restart_interval = 1m
process_control_timeout = 10s

[www]
user = nobody
group = nogroup
listen = 127.0.0.1:9000
listen.allowed_clients = 127.0.0.1
pm = dynamic
pm.max_children = 5
pm.start_servers = 2
pm.min_spare_servers = 1
pm.max_spare_servers = 3
pm.max_requests = 500
catch_workers_output = yes
decorate_workers_output = no
clear_env = no
security.limit_extensions = .php
EOF

cat >"$PKG_ROOT/bin/activate" <<'EOF'
#!/usr/bin/env bash
# Source this file from bash to use this PHP package without -c flags:
#
#     source ./bin/activate
#     php -v
#
if [ -z "${BASH_SOURCE[0]:-}" ]; then
    echo "activate: this file must be sourced from bash" >&2
    return 1 2>/dev/null || exit 1
fi
_root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
export PHPRC="$_root/etc"
export PHP_INI_SCAN_DIR="$_root/etc/conf.d"
export PATH="$_root/bin:$_root/sbin:$PATH"
unset _root
EOF
chmod 755 "$PKG_ROOT/bin/activate"

mkdir -p "$PKG_ROOT/licenses"
if [ -d "$DEPS/licenses" ]; then
    cp -R "$DEPS/licenses/." "$PKG_ROOT/licenses/"
fi
cp "$SRC/LICENSE" "$PKG_ROOT/licenses/LICENSE-PHP.txt"

cat >"$PKG_ROOT/README.md" <<EOF
# PHP ${PHP_VERSION} (${PLATFORM}-${ARCH})

预编译的 PHP，包含 CLI、CGI、FPM 与 phpdbg。所有第三方依赖均已静态链接，
不依赖 Homebrew 或发行版的开发包。

## 版本

\`\`\`
./bin/php -c "\$PWD/etc/php.ini" -v
\`\`\`

## CLI

\`\`\`bash
./bin/php -c "\$PWD/etc/php.ini" -r 'echo PHP_VERSION, PHP_EOL;'
\`\`\`

也可以 source 环境脚本，让 CLI 自动读取 etc/php.ini：

\`\`\`bash
source ./bin/activate
php -v
\`\`\`

## PHP-FPM

\`\`\`bash
# 检查配置
./sbin/php-fpm -c "\$PWD/etc/php.ini" -y "\$PWD/etc/php-fpm.conf" -t

# 前台运行（默认监听 127.0.0.1:9000）
./sbin/php-fpm -c "\$PWD/etc/php.ini" -y "\$PWD/etc/php-fpm.conf" -F
\`\`\`

nginx 侧示例：

\`\`\`nginx
location ~ \\.php\$ {
    fastcgi_pass 127.0.0.1:9000;
    include fastcgi_params;
    fastcgi_param SCRIPT_FILENAME \$document_root\$fastcgi_script_name;
}
\`\`\`

## 目录

| 路径 | 说明 |
|------|------|
| \`bin/php\` | CLI |
| \`bin/php-cgi\` / \`bin/phpdbg\` | CGI / 调试器 |
| \`sbin/php-fpm\` | FPM |
| \`etc/php.ini\` | 主配置 |
| \`etc/php-fpm.conf\` | FPM 配置 |
| \`include/php\` | 头文件（供 phpize 使用） |
| \`lib/php/build\` | phpize 构建文件 |
| \`licenses/\` | PHP 及所有静态依赖的许可证 |

## 注意

- 二进制内所有扩展均为静态编译，\`php -m\` 即为完整列表。
- 包内路径在编译期写死为 \`/${INSTALL_DIR}\`，解压后请通过 \`-c\` / \`-y\` 或
  \`bin/activate\` 指定配置路径。
EOF

# ── package ──────────────────────────────────────────────────────────────────

log "create ${INSTALL_DIR}.tar.gz"
(
    cd "$STAGE"
    tar -czf "$PKG" "$INSTALL_DIR"
)

if command -v sha256sum >/dev/null 2>&1; then
    ( cd "$ROOT" && sha256sum "${INSTALL_DIR}.tar.gz" >"${INSTALL_DIR}.tar.gz.sha256" )
else
    ( cd "$ROOT" && shasum -a 256 "${INSTALL_DIR}.tar.gz" >"${INSTALL_DIR}.tar.gz.sha256" )
fi

# ── verify (from a different directory, as a user would) ─────────────────────

log "verify ${INSTALL_DIR}"
TMP_VERIFY="$(mktemp -d "${TMPDIR:-/tmp}/php-verify.XXXXXX")"
trap 'rm -rf "$TMP_VERIFY"' EXIT
tar -xzf "$PKG" -C "$TMP_VERIFY"

if [ "$PLATFORM" = "linux" ] && command -v gdb >/dev/null 2>&1; then
    log "debug: backtrace for php-smoke.php"
    gdb -q -batch -ex run -ex "bt 25" --args \
        "$TMP_VERIFY/$INSTALL_DIR/bin/php" \
        -c "$TMP_VERIFY/$INSTALL_DIR/etc/php.ini" \
        "$ROOT/scripts/php-smoke.php" 2>&1 | tail -80 || true
fi

EXPECTED_VERSION="$PHP_VERSION" EXPECT_OPCACHE="$OPCACHE_SUPPORTED" \
    "$ROOT/scripts/smoke-test.sh" "$TMP_VERIFY/$INSTALL_DIR"

log "done: $PKG"
