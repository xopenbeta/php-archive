<?php

declare(strict_types=1);

fwrite(STDERR, "php-smoke start (opcache=" . (getenv('EXPECT_OPCACHE') !== '0' ? 'yes' : 'no') . ")\n");
flush();

$failures = [];

function check(string $name, bool $ok): void
{
    global $failures;
    fwrite(STDERR, "  check: {$name}\n");
    flush();
    if (!$ok) {
        $failures[] = $name;
    }
}

check('mbstring', function_exists('mb_strlen') && mb_strlen('中文') === 2);
check('intl', class_exists('IntlDateFormatter') && class_exists('Collator'));
check('gd', function_exists('imagecreatetruecolor'));
check('gd-png', function_exists('gd_info') && (gd_info()['PNG Support'] ?? false));
check('curl', function_exists('curl_init'));
check('curl-ssl', (curl_version()['features'] & CURL_VERSION_SSL) !== 0);
check('openssl', function_exists('openssl_encrypt'));
check('sodium', function_exists('sodium_crypto_box_keypair'));
check('gmp', function_exists('gmp_add'));
check('argon2', defined('PASSWORD_ARGON2ID') && password_verify('php-archive', password_hash('php-archive', PASSWORD_ARGON2ID)));
check('sqlite', (new PDO('sqlite::memory:'))->query('SELECT 1')->fetchColumn() == 1);
check('pdo-mysql', extension_loaded('pdo_mysql'));
check('pdo-pgsql', extension_loaded('pdo_pgsql') && extension_loaded('pgsql'));
check('zip', class_exists('ZipArchive'));
check('dom', class_exists('DOMDocument'));
check('soap', class_exists('SoapClient'));
if (getenv('EXPECT_OPCACHE') !== '0') {
    check('opcache', function_exists('opcache_get_status'));
}
check('json', json_encode(['ok' => true]) === '{"ok":true}');

if (class_exists('ZipArchive')) {
    $zipPath = tempnam(sys_get_temp_dir(), 'php-archive-zip-');
    $zip = new ZipArchive();
    if ($zip->open($zipPath, ZipArchive::CREATE | ZipArchive::OVERWRITE) === true) {
        $zip->addFromString('hello.txt', 'hello');
        $zip->close();
        $read = new ZipArchive();
        $ok = $read->open($zipPath) === true && $read->getFromName('hello.txt') === 'hello';
        $read->close();
        check('zip-read-write', $ok);
    } else {
        check('zip-read-write', false);
    }
    @unlink($zipPath);
}

if (function_exists('imagecreatetruecolor')) {
    $image = imagecreatetruecolor(4, 4);
    check('gd-image', $image instanceof GdImage);
    imagedestroy($image);
}

if ($failures !== []) {
    fwrite(STDERR, 'failed checks: ' . implode(', ', $failures) . PHP_EOL);
    exit(1);
}

echo "all functional checks passed\n";
