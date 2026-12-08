# php-archive

为 macOS / Linux / Windows 预编译的 PHP 二进制包，覆盖当前所有受支持的 PHP 8.x 分支。

每个平台与架构都是独立的绿色包：解压即用，不依赖 Homebrew、系统开发包或发行版仓库；
Unix 版本的所有第三方库（OpenSSL、libxml2、curl、ICU、GD、libpq 等）都以静态方式
链接进 `php` / `php-fpm` / `php-cgi`，产物只依赖平台 C 库。

## 触发构建

```bash
git tag v202611302000
git push origin v202611302000
```

构建完成后，GitHub Release 页面会自动发布全部支持版本、平台与架构的压缩包，以及
每个包的 SHA256 校验文件和汇总的 `SHA256SUMS`。

也可以在 Actions 页面手动触发 `workflow_dispatch`（可选只构建某些版本），该模式只上传
构建产物，不创建 Release。

## 支持版本

| 系列 | 版本 | 状态 | EOL |
|------|------|------|-----|
| 8.6 | 8.6.0 | Active | 2030-12-31 |
| 8.5 | 8.5.13 | Active | 2029-12-31 |
| 8.4 | 8.4.28 | Security | 2028-12-31 |
| 8.3 | 8.3.37 | Security | 2027-12-31 |
| 8.2 | 8.2.36 | Security | 2026-12-31 |

`versions.json` 是版本清单（含源码 SHA256 与 Windows 构建工具链）。升级补丁版本：

```bash
./scripts/check-versions.sh
```

## 产物命名

```
php-{version}-{os}-{arch}.tar.gz     # macOS / Linux
php-{version}-windows-x86_64.zip     # Windows
```

例如：

```
php-8.6.0-macos-arm64.tar.gz
php-8.6.0-macos-x86_64.tar.gz
php-8.6.0-linux-x86_64.tar.gz
php-8.6.0-linux-arm64.tar.gz
php-8.6.0-windows-x86_64.zip
```

## 构建环境

| 平台 | 架构 | Runner | 说明 |
|------|------|--------|------|
| macOS | arm64 (Apple Silicon) | `macos-14` | 最低 macOS 12.0；arm64 runner 容量紧张时会排队 |
| macOS | x86_64 (Intel) | `macos-15-intel` | 原生构建 |
| Linux | x86_64 | `ubuntu-22.04` | glibc ≥ 2.35 |
| Linux | arm64 | `ubuntu-22.04-arm` | glibc ≥ 2.35 |
| Windows | x86_64 | `windows-2022` | 官方 windows.php.net NTS 构建重新打包 |

第三方库只构建一次（`deps` job × 4），随后由 5 个 PHP 版本共享，避免重复编译 ICU。

## 包内容

Unix：

```
php-8.6.0-linux-x86_64/
├── bin/php                  # CLI
├── bin/php-cgi              # CGI
├── bin/phpdbg               # 调试器
├── bin/phpize               # 扩展构建工具
├── bin/php-config
├── bin/activate             # source 后自动使用包内 php.ini
├── sbin/php-fpm             # FPM
├── etc/php.ini
├── etc/php-fpm.conf
├── etc/conf.d/
├── include/php/             # 头文件
├── lib/php/build/           # phpize 支持文件
├── licenses/                # PHP 与全部静态依赖的许可证
└── README.md
```

Windows 包保持官方 zip 的平铺结构，额外提供 `php.ini`、`php-cli.cmd` 和 `licenses/`。

## 使用方法

### macOS / Linux

```bash
tar xzf php-8.6.0-linux-x86_64.tar.gz
cd php-8.6.0-linux-x86_64

# CLI（-c 指定包内 php.ini）
./bin/php -c "$PWD/etc/php.ini" -v
./bin/php -c "$PWD/etc/php.ini" -m

# 或者让 CLI 自动读取配置
source ./bin/activate
php -v

# PHP-FPM
./sbin/php-fpm -c "$PWD/etc/php.ini" -y "$PWD/etc/php-fpm.conf" -t
./sbin/php-fpm -c "$PWD/etc/php.ini" -y "$PWD/etc/php-fpm.conf" -F
```

FPM 默认监听 `127.0.0.1:9000`，nginx 侧：

```nginx
location ~ \.php$ {
    fastcgi_pass 127.0.0.1:9000;
    include fastcgi_params;
    fastcgi_param SCRIPT_FILENAME $document_root$fastcgi_script_name;
}
```

### Windows

```powershell
Expand-Archive php-8.6.0-windows-x86_64.zip -DestinationPath .
cd php-8.6.0-windows-x86_64

# 从包目录内运行（php.ini 中的 extension_dir 是相对路径）
.\php.exe -v

# 从任意目录运行（php-cli.cmd 会固定 extension_dir）
C:\path\to\php-8.6.0-windows-x86_64\php-cli.cmd -m
```

Windows 包使用官方 NTS 构建，需要安装 **Visual C++ 2015–2026 运行库**（官方 zip 不附带
vcruntime）。不提供 arm64 与 ZTS 变体。

## 扩展

所有扩展均编译进二进制（`php -m` 即完整列表），无需 `extension=` 加载：

| 类别 | 扩展 |
|------|------|
| 核心 | ctype、filter、hash、json、pcre、random、session、SPL、standard、tokenizer、Phar |
| 加密 | openssl、sodium、password-argon2 |
| 网络 | curl（OpenSSL + HTTP/1.1）、sockets、ftp（含 FTPS） |
| 数据库 | mysqli、pdo_mysql（mysqlnd，无 libmysqlclient）、pgsql、pdo_pgsql、sqlite3、pdo_sqlite |
| 文本 / 国际化 | mbstring（oniguruma）、iconv、intl（ICU） |
| XML | libxml、dom、simplexml、xml、xmlreader、xmlwriter、soap |
| 图像 | gd（PNG、JPEG、FreeType） |
| 系统 | pcntl、posix、shmop、sysvmsg、sysvsem、sysvshm、exif、fileinfo、bcmath、calendar |
| 性能 | Zend OPcache（含 JIT，静态编译；**仅 PHP 8.5/8.6**，8.2–8.4 暂未包含） |

不包含：xsl、ldap、imap、snmp、odbc、ffi、tidy、enchant、dba、bz2、readline。
PECL 扩展（redis、xdebug 等）可用包内 `phpize` 自行编译，但需要自行准备对应依赖。

## 构建配置

- **SAPI**：cli、cgi、fpm、phpdbg
- **FPM 默认**：`nobody:nogroup`、`127.0.0.1:9000`、`pm=dynamic`
- **第三方库**：全部 `--disable-shared --enable-static`，版本固定在 `scripts/deps.env`
- **ICU**：`--with-data-packaging=static`，数据内嵌，运行时不需要 `.dat` 文件
- **opcache**：上游强制 shared，构建时打补丁改为静态内建，并在构建后断言 `modules/opcache.so`
  不存在
- **链接校验**：打包后执行 `otool -L` / `ldd`，只允许系统库；出现 Homebrew 或发行版路径即失败
- **重定位校验**：解压到临时目录后强制执行完整冒烟测试（CLI、CGI、FPM、FastCGI 请求）

## 校验文件完整性

```bash
shasum -a 256 -c php-8.6.0-macos-arm64.tar.gz.sha256
sha256sum -c php-8.6.0-linux-x86_64.tar.gz.sha256
```

## 已知限制

- macOS 产物最低支持 macOS 12.0，未做 Apple 签名/公证。
- Linux 产物在 Ubuntu 22.04 上构建，要求 glibc ≥ 2.35；不支持 Alpine/musl。
- 只提供 NTS（非线程安全）Unix 版本；Windows 只提供 NTS。
- PHP 8.2–8.4 的包暂未包含 Zend OPcache；8.5/8.6 已静态内建。
- macOS arm64 资产因 GitHub 托管 runner 容量限制暂未发布，后续补发。
  - `.github/workflows/build-macos-arm64.yml` 每 6 小时重试一次；runner 可用后自动构建并补到 Release。
- 未编译 readline，CLI 交互模式没有历史记录与行编辑；脚本执行不受影响。
- FPM 配置文件不通过编译期路径自动发现，需要 `-c` / `-y`（或使用 `bin/activate`）。
- 包内路径在编译期写死为 `/<包名>`，不要依赖默认的 `php -i` 配置路径。

## 目录结构

```
.github/workflows/build.yml     # 构建与发布
scripts/
  deps.env                      # 第三方库版本
  build-deps.sh                 # 静态依赖（macOS/Linux）
  build-unix.sh                 # PHP 构建、打包、校验
  build-windows.ps1             # 官方 zip 重打包
  smoke-test.sh                 # CLI/CGI/FPM/链接审计
  php-smoke.php                 # 扩展功能测试
  check-versions.sh             # 更新 versions.json
  prepare-matrix.py             # CI 矩阵
  platforms.json
versions.json
```

## 许可证

本仓库的构建脚本使用根目录的 GPL-3.0 `LICENSE`。每个压缩包内的 `licenses/` 目录包含 PHP
（PHP License 3.01）及所有静态链接依赖的许可证；PHP 与第三方库仍遵循各自许可证。
