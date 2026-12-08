#!/usr/bin/env bash
#
# Smoke test an extracted PHP package. This is intentionally run from a
# temporary directory so it also proves the package is relocatable.

set -euo pipefail

PKG="${1:-}"
[ -n "$PKG" ] || {
    echo "usage: $0 <extracted-php-package>" >&2
    exit 2
}
[ -x "$PKG/bin/php" ] || {
    echo "error: $PKG/bin/php not found" >&2
    exit 1
}

PHP="$PKG/bin/php"
PHP_CGI="$PKG/bin/php-cgi"
PHP_FPM="$PKG/sbin/php-fpm"
INI="$PKG/etc/php.ini"
RUN="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"

EXPECTED_VERSION="${EXPECTED_VERSION:-}"
[ -n "$EXPECTED_VERSION" ] || EXPECTED_VERSION="$(basename "$PKG" | sed -E 's/^php-([0-9.]+)-.*/\1/')"

log() { printf '\n==> %s\n' "$*"; }
die() {
    printf 'error: %s\n' "$*" >&2
    exit 1
}

log "php -v"
version_line="$("$PHP" -c "$INI" -v | head -n 1)"
printf '%s\n' "$version_line"
printf '%s\n' "$version_line" | grep -q "PHP ${EXPECTED_VERSION}" \
    || die "expected PHP ${EXPECTED_VERSION}, got: ${version_line}"

log "extension check"
modules="$("$PHP" -c "$INI" -m | tr '[:upper:]' '[:lower:]')"
missing=""
for ext in \
    bcmath calendar ctype curl dom exif fileinfo ftp gd gmp iconv intl \
    mbstring mysqli openssl pcntl pdo_mysql pdo_pgsql pdo_sqlite pgsql \
    phar posix shmop soap sockets sodium sqlite3 sysvmsg sysvsem sysvshm \
    tokenizer xmlreader xmlwriter zip; do
    printf '%s\n' "$modules" | grep -qx "$ext" || missing="$missing $ext"
done
if [ "${EXPECT_OPCACHE:-1}" = "1" ]; then
    printf '%s\n' "$modules" | grep -qx 'zend opcache' || missing="$missing Zend-OPcache"
fi
if [ -n "$missing" ]; then
    printf '%s\n' "$modules" >&2
    die "missing extensions:$missing"
fi

log "functional checks"
"$PHP" -c "$INI" "$RUN/scripts/php-smoke.php"

log "php-cgi check"
TMP="$(mktemp -d "${TMPDIR:-/tmp}/php-smoke.XXXXXX")"
trap 'rm -rf "$TMP"' EXIT
printf '<?php echo "cgi-ok";' >"$TMP/test.php"
cgi_out="$(REDIRECT_STATUS=1 REQUEST_METHOD=GET SCRIPT_FILENAME="$TMP/test.php" "$PHP_CGI" -q 2>&1 || true)"
printf '%s\n' "$cgi_out" | grep -q 'cgi-ok' || die "php-cgi did not execute a script: $cgi_out"

log "php-fpm check"
FPM_PORT="${FPM_PORT:-19090}"
sed \
    -e "s|^pid = .*|pid = $TMP/php-fpm.pid|" \
    -e "s|^error_log = .*|error_log = $TMP/php-fpm.log|" \
    -e "s|^listen = .*|listen = 127.0.0.1:$FPM_PORT|" \
    "$PKG/etc/php-fpm.conf" >"$TMP/php-fpm.conf"
"$PHP_FPM" -c "$INI" -y "$TMP/php-fpm.conf" -t

"$PHP_FPM" -c "$INI" -y "$TMP/php-fpm.conf" -F >"$TMP/fpm.out" 2>&1 &
fpm_pid=$!
cleanup_fpm() {
    kill "$fpm_pid" 2>/dev/null || true
    wait "$fpm_pid" 2>/dev/null || true
}
trap 'cleanup_fpm; rm -rf "$TMP"' EXIT

ready=0
for _ in $(seq 1 30); do
    if "$PHP" -r "\$s = @fsockopen('127.0.0.1', ${FPM_PORT}, \$e, \$m, 0.5); if (\$s) { fclose(\$s); exit(0); } exit(1);" 2>/dev/null; then
        ready=1
        break
    fi
    if ! kill -0 "$fpm_pid" 2>/dev/null; then
        break
    fi
    sleep 1
done

if [ "$ready" -ne 1 ]; then
    cat "$TMP/fpm.out" >&2 || true
    [ -f "$TMP/php-fpm.log" ] && cat "$TMP/php-fpm.log" >&2 || true
    die "php-fpm did not start on port ${FPM_PORT}"
fi

if command -v cgi-fcgi >/dev/null 2>&1; then
    fpm_body="$(
        SCRIPT_FILENAME="$TMP/test.php" \
            REQUEST_METHOD=GET \
            SCRIPT_NAME=/test.php \
            QUERY_STRING= \
            cgi-fcgi -bind -connect "127.0.0.1:$FPM_PORT" 2>/dev/null || true
    )"
    printf '%s\n' "$fpm_body" | grep -q 'cgi-ok' || die "php-fpm did not serve a FastCGI request"
else
    log "cgi-fcgi not available; skipping the FastCGI request (startup verified)"
fi

cleanup_fpm
trap 'rm -rf "$TMP"' EXIT

log "link audit"
if [ "$(uname -s)" = "Darwin" ]; then
    deps="$(otool -L "$PHP" | tail -n +2 | awk '{print $1}')"
    bad="$(printf '%s\n' "$deps" | grep -vE '^(/usr/lib/|/System/)' || true)"
    if [ -n "$bad" ]; then
        printf '%s\n' "$deps" >&2
        die "php links against non-system libraries"
    fi
else
    deps="$(ldd "$PHP" | grep '=>' | awk '{print $3}')"
    bad="$(printf '%s\n' "$deps" | grep -vE '^/(lib|usr/lib)' || true)"
    if [ -n "$bad" ]; then
        printf '%s\n' "$deps" >&2
        die "php links against non-system libraries"
    fi
fi
printf '%s\n' "$deps"

log "smoke test passed for $PKG"
