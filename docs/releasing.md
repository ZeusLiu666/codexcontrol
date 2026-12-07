# Cross-platform release process · 双平台发布流程

[English](#english) · [中文](#中文)

## English

macOS and Windows are two implementations of the same project. Put each platform's attachments in the same GitHub Release, and separately state its version, architecture, signing status, and completed validation. Use [this repository's Releases](https://github.com/ZeusLiu666/codexcontrol/releases), rather than an upstream repository, personal website, or personal Homebrew tap.

### Version and release record

1. Choose the project version and update the corresponding app version, package version, and `CHANGELOG.md`.
2. Review source, documentation, commit-author metadata, and every attachment for the publisher's private information.
3. Complete the relevant platform's build and validation, then tag the verified commit and create a Release, or add the other platform's attachments to an existing Release of the same version.
4. Claim only the validation actually completed on each platform. Existing macOS assets may be retained; Windows validation does not establish that a new macOS build was tested.

### Windows build

Use Windows x64, Python 3.12 x64, and the official Inno Setup 6.5.3 compiler. The script verifies the compiler hash. From the repository root:

```powershell
python -m venv .venv
.\.venv\Scripts\python.exe -m pip install -r .\windows\requirements-build.txt
$env:PYTHONPATH = (Resolve-Path .\windows).Path
.\.venv\Scripts\python.exe -m unittest discover -s .\windows\tests -v
powershell -ExecutionPolicy Bypass -File .\windows\package_release.ps1 `
  -Python .\.venv\Scripts\python.exe -Version 1.2.9 -Clean
```

Replace the example version with the release version. Pass `-InnoSetupCompiler <path-to-ISCC.exe>` when needed. Outputs are written to `ReleaseArtifacts`:

| Attachment | Purpose |
| --- | --- |
| `CodexControl-<version>-windows-x64-Setup.exe` | Per-user installer, Start Menu entry, and optional sign-in startup |
| `CodexControl-<version>-windows-x64-portable.zip` | Standalone executable, documentation, and licenses |
| `SHA256SUMS-windows.txt` | SHA-256 checksums for Windows downloads |

Use temporary directories or an isolated test user and synthetic accounts for installer, portable-package, and uninstall validation. Check startup, the main window, tray, exit, installed files, shortcuts, and uninstallation. Preserving user data on uninstall is expected; the test environment is responsible for clearing its own disposable data. Explicitly state when real sign-in has not been tested.

### macOS build and existing assets

The macOS arm64 `.dmg` / `.pkg` assets in an existing Release are separate platform builds. Preserve their descriptions, checksums, and validation scope. Adding Windows attachments alone does not imply that macOS was rebuilt or retested.

Building from source requires macOS 14 or later and the Swift 6.1 toolchain:

```bash
swift build
swift test
./Scripts/package_app.sh
./Scripts/build_release_artifacts.sh
```

The scripts generate `ReleaseArtifacts/CodexControl-macos.zip` and its `.sha256` file. This archive script recreates `ReleaseArtifacts`; build in an isolated checkout or preserve other platforms' completed assets first. Verify DMG/PKG creation and signing separately from this ZIP command.

With `CODE_SIGN_IDENTITY` and `NOTARY_KEYCHAIN_PROFILE`, the script can sign, notarize, and staple the app. Without those credentials, do not describe the build as Developer ID-signed or notarized. Before release, check app startup, the menu bar, account operations, and optional widgets on the target architecture. Signing and notarization credentials belong only in secure local configuration or repository Secrets.

### GitHub publication

Put Windows installers, the Windows portable archive, macOS assets, and their checksums in the same version's Release in this repository. Document supported systems and architectures, upgrade/data-retention behavior, and each platform's validation scope.

For a joint release, add bilingual notes to `docs/releases/v<version>.md`, update both app versions and push a `v<version>-zeusliu.1` tag on the reviewed commit. The tag workflow tests both platforms, builds the macOS arm64 DMG and PKG and the Windows x64 installer and portable ZIP, and uploads all four installers and two checksum lists to a draft. Verify its tag and downloads before publishing the draft.

For a Windows-only update, change the Windows version and add reviewed bilingual notes at `docs/releases/v<version>-windows.md` in the same commit on `main`. Pushing those notes triggers the Windows-only workflow. Manual dispatch from `main` is also supported. This workflow uses the same pinned Windows toolchain and publishes a verified Windows prerelease.

Deploying the website is not required to publish installers. Deploy only when you own the destination and have configured permission to deploy there. Do not describe the upstream domain as belonging to this repository.

### macOS-only releases

For a macOS-only release, update both macOS plists and the install readme, add bilingual notes at `docs/releases/v<version>-macos.md`, and push `v<version>-macos.1`. The macOS workflow tests and builds DMG, PKG, app ZIP and source ZIP attachments, checks privacy and hashes, then creates a draft. Verify the downloaded draft assets before publishing. Windows keeps its existing version.

Public builds default to ad-hoc signing. Use `CODE_SIGN_IDENTITY=-` explicitly for release builds; a personal development certificate must never be distributed.

### Privacy checks before release

Ignore rules are only a supporting measure; tracked files can still be committed. Before uploading, review the complete publication tree, Git metadata, images, build logs, and final binaries:

- No real emails, account IDs, tokens, private usernames, hosts, SSH ports, key paths, or personal absolute paths.
- No `auth.json`, live account lists, quota snapshots, Token ledgers, full sessions, auth backups, SSH configuration, or Desktop caches.
- No `.env`, private keys, browser state, personal certificates, signing passwords, or deployment credentials.
- Screenshots contain only clearly synthetic examples; exclude images whose origin cannot be verified.
- Packages contain only explicitly allowed programs, dependencies, documentation, and licenses; never recursively package a developer workspace or user-data directory.
- Python bytecode, PyInstaller archives, debug data, and compressed attachments contain no personal build paths.
- Keep `LICENSE` and required third-party notices. Mandatory copyright attribution is not the publisher's private data and must be retained.

After review, recalculate final attachment hashes and upload the checksums alongside the files. See [PRIVACY.md](./PRIVACY.md) for the data boundary.

---

## 中文

macOS 和 Windows 是同一项目的两个系统实现。在同一 GitHub Release 中上传两个系统各自的附件，并在说明中分别列出版本、架构、签名状态及实际完成的测试。下载入口使用[当前仓库的 Releases](https://github.com/ZeusLiu666/codexcontrol/releases)，不依赖上游仓库、个人网站或个人 Homebrew tap。

### 版本与发布记录

1. 选择项目版本号，并同步相应应用版本、打包版本及 `CHANGELOG.md`。
2. 审查源码、文档、提交作者元数据和待上传附件，确认不包含发布者私人信息。
3. 完成相应系统的构建和验证，再为已验证提交创建版本标签及 Release，或将另一个系统的附件补入同版本已有 Release。
4. 每个平台只声明实际验证过的结果；已有的 macOS 资产可以保留，但不能将 Windows 上的验证写成新 macOS 构建已经通过。

### Windows 构建

要求 Windows x64、Python 3.12 x64 和官方 Inno Setup 6.5.3。脚本会核对编译器哈希。在仓库根目录执行：

```powershell
python -m venv .venv
.\.venv\Scripts\python.exe -m pip install -r .\windows\requirements-build.txt
$env:PYTHONPATH = (Resolve-Path .\windows).Path
.\.venv\Scripts\python.exe -m unittest discover -s .\windows\tests -v
powershell -ExecutionPolicy Bypass -File .\windows\package_release.ps1 `
  -Python .\.venv\Scripts\python.exe -Version 1.2.9 -Clean
```

示例版本应替换为当前发布版本。必要时传入 `-InnoSetupCompiler <ISCC.exe路径>`。产物位于 `ReleaseArtifacts`：

| 附件 | 用途 |
| --- | --- |
| `CodexControl-<版本>-windows-x64-Setup.exe` | 当前用户安装程序，开始菜单入口及可选登录后自动启动 |
| `CodexControl-<版本>-windows-x64-portable.zip` | 解压运行的独立程序与许可证、说明 |
| `SHA256SUMS-windows.txt` | Windows 附件的 SHA-256 校验值 |

安装、便携包及卸载验证应使用临时目录或隔离的测试用户环境，并使用合成账号。检查启动后的主窗口、系统托盘、退出、安装目录、快捷方式和卸载结果。卸载保留用户数据是预期行为，测试数据由测试环境负责清理。没有真实登录验证时，应明确写出这一限制。

### macOS 构建与已有附件

已有 Release 中的 macOS arm64 `.dmg` / `.pkg` 是独立系统产物。保留其既有说明、校验文件与验证范围，不因补充 Windows 附件而声称已经重新构建或验证。

从源码构建要求 macOS 14 及以上与 Swift 6.1 工具链：

```bash
swift build
swift test
./Scripts/package_app.sh
./Scripts/build_release_artifacts.sh
```

源码脚本生成 `ReleaseArtifacts/CodexControl-macos.zip` 及同名 `.sha256` 文件。该脚本会重建 `ReleaseArtifacts`，请在独立工作目录中构建，或预先保存其他平台已生成的发布附件。此 ZIP 构建命令与现有 DMG / PKG 的制作、签名流程应分别核验。

配置 `CODE_SIGN_IDENTITY` 和 `NOTARY_KEYCHAIN_PROFILE` 后，脚本可以执行签名、公证和装订。未提供凭据时不得将产物描述为开发者签名或已公证。发布前在目标架构系统上检查应用启动、菜单栏、账号操作和可选桌面组件；签名、公证凭据只能存储在本机安全配置或仓库 Secrets 中。

### GitHub 发布

将 Windows 安装包、Windows 便携包、macOS 附件和各自校验文件放在本仓库同一版本 Release 下。描述中应说明支持的系统版本、架构、升级与数据保留行为，以及每个平台的测试范围。

双平台发布时，将中英文说明写入 `docs/releases/v<版本>.md`，同步两个应用的版本，再推送指向已审阅提交的 `v<版本>-zeusliu.1` 标签。标签工作流测试两个平台，构建 macOS arm64 DMG 和 PKG、Windows x64 安装包和便携 ZIP，将四个安装文件及两份校验文件上传至同一份草稿。核对标签与下载文件后发布草稿。

仅更新 Windows 时，在 `main` 的同一提交中更新 Windows 版本并添加 `docs/releases/v<版本>-windows.md` 中英文说明。推送该说明会触发 Windows 专属流程，也可从 `main` 手动运行。该流程复用固定版本的 Windows 工具链，校验附件后公开 Windows 预发布版。

网站源码和网站部署不属于安装包发布的必要步骤。只有拥有目标站点及明确配置的部署权限时才部署；不要在项目介绍中把上游域名描述为本仓库拥有。

### 仅更新 macOS

同步两个 macOS plist 及安装说明中的版本，添加 `docs/releases/v<版本>-macos.md` 中英文说明，再推送 `v<版本>-macos.1` 标签。工作流运行测试、构建 DMG、PKG、应用 ZIP 和源码 ZIP，检查隐私及校验值后创建草稿。下载核验草稿附件后再公开发布，Windows 保留原版本。

公开构建默认使用 ad-hoc 签名。发布时显式设置 `CODE_SIGN_IDENTITY=-`，不得分发个人开发者证书。

### 发布前隐私检查

忽略规则只是辅助措施，已经被 Git 跟踪的文件仍可能被提交。上传前检查整个待发布树、Git 提交元数据、图片、构建日志及最终二进制：

- 没有真实邮箱、账号 ID、令牌、私人用户名、主机名、SSH 端口、密钥路径或个人绝对路径。
- 没有 `auth.json`、账号清单、额度快照、Token 账本、完整会话、认证备份、SSH 配置或 Desktop 会话缓存。
- 没有 `.env`、私钥、浏览器状态、个人证书、签名密码或部署凭据。
- 截图仅含明确合成的示例信息；无法确认来源的截图不发布。
- 安装包只包含允许发布的程序、依赖、说明与许可证，不递归打包开发目录或用户数据。
- Python 编译文件、PyInstaller 归档、调试信息和压缩附件也没有嵌入构建机器的个人路径。
- 保留 `LICENSE` 和必要第三方授权声明。已有开源作者的版权署名属于必须保留的授权归属，不能当作发布者的私人数据删除。

完成检查后重新计算最终附件哈希，并将校验文件与附件一起上传。详细的数据范围见 [PRIVACY.md](./PRIVACY.md)。
