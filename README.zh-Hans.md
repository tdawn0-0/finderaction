# FinderAction

开源的 macOS **Finder 自定义右键菜单**。

**架构：** 非沙盒 **Host** 是仅含 AppKit 的轻量常驻执行器；SwiftUI **Settings helper** 按需启动、窗口关闭即退出；**极薄 FinderSync** 只负责展示菜单快照并转发点击。无 Runner 进程、security-scoped 书签链路、遥测或内购。

> 一句话：Finder 右键脚本启动器 — 脚本即插件，可编辑、可 git、可分享。

## 环境要求

- macOS 15+
- 构建需 Xcode 16+
- [XcodeGen](https://github.com/yonaskolb/XcodeGen)（`brew install xcodegen`）
- 发布需加入 Apple Developer Program

## 开发

```bash
./Scripts/dev.sh   # 生成工程并构建 Debug
./Scripts/test.sh  # 运行 Swift 测试
```

`dev.sh` 根据 `project.yml` 生成 `FinderActions.xcodeproj`，因此 YAML 是工程配置的唯一事实来源。之后也可以用 Xcode 打开工程并运行 **FinderAction** scheme。
构建还会强制检查 Host 二进制没有链接 SwiftUI。

## Mac App Store 之外发布

发布流程使用 Developer ID 签名、Hardened Runtime、Apple 公证、票据装订和 Gatekeeper 验证。

```bash
./Scripts/setup-signing.sh        # 本地发版：每台开发 Mac 只需执行一次
./Scripts/setup-release-secrets.sh --p12 ... --apple-id ... --team-id ...  # Tag 自动发版：只需配置一次
./Scripts/release.sh              # 在本地生成已测试、签名、公证的发布 ZIP
```

在 `main` 上推送版本 Tag 也会触发 GitHub Actions，自动测试、签名、公证，
并把 ZIP 与 DMG 发布到 GitHub Release：

```bash
git tag v1.0.8 && git push origin main v1.0.8
```

### 自动发布

在 `main` 上推送版本 Tag 会运行 [`.github/workflows/release.yml`](.github/workflows/release.yml)：
校验 Tag 与三个 Info.plist 版本，先在没有证书的环境运行测试，再在受保护的 `release`
环境中完成 App 与 DMG 的签名、公证，发布 GitHub Release，随后把 `web/` 宣传站部署到
Cloudflare Workers。带后缀的预发行 Tag（如 `v1.0.9-rc.1`）只发布 GitHub 预发行版，
不部署网站。

首次配置 GitHub：

```bash
./Scripts/setup-release-secrets.sh --p12 ... --apple-id ... --team-id ...

gh variable set CLOUDFLARE_ACCOUNT_ID --env release
gh secret set CLOUDFLARE_API_TOKEN --env release
gh variable set CLOUDFLARE_DEPLOY_ENABLED --body true
```

在 **My Profile → API Tokens** 创建 Cloudflare Token，账号权限选择
**Workers Scripts: Edit**，Zone 权限选择 **Workers Routes: Edit**、**DNS: Edit** 和
**Zone: Read**，并限定到账号与 `jyeu.xyz` 区域。`release` 环境只允许 `v*` Tag 访问。
在 `CLOUDFLARE_DEPLOY_ENABLED` 为 `true` 之前，网站部署任务会被跳过。完整配置见
[docs/releasing.zh-Hans.md](docs/releasing.zh-Hans.md)。

产物位于 `build/releases/`。也可以继续手动部署网站：`./Scripts/deploy-web.sh`。

建议把生成的 `FinderAction.app` 放到 `/Applications`，便于扩展注册。

### 无界面检查

```bash
./build/DerivedData/Debug/Build/Products/Debug/FinderAction.app/Contents/MacOS/FinderAction --dump-actions
```

### 单元测试与 Shell 路径 harness

```bash
swift test
swift run ShellExecHarness /tmp/shell-exec.log
```

## 启用 Finder 扩展

1. 启动 **FinderAction**（菜单栏锤子图标）。
2. **系统设置 → 隐私与安全性 → 扩展 → 已添加的扩展**（不同系统版本文案可能不同），启用 FinderAction。
3. 在 Finder 中右键文件/文件夹。

### 菜单不出现时（Sequoia+）

```bash
pluginkit -a "/Applications/FinderAction.app/Contents/PlugIns/FAFinderSync.appex"
pluginkit -e use -i com.finderactions.host.FinderSync
pluginkit -m -i com.finderactions.host.FinderSync
killall Finder
```

Host 的 **扩展** 页也可打开系统设置、重启 Finder。

## 默认动作与应用程序

默认只启用少量项，避免菜单膨胀：

| 动作 | 类型 |
|------|------|
| 在终端中打开 | 选中的终端 |
| 复制路径 | `shell` |
| 复制文件名 | `shell` |
| 用 Visual Studio Code 打开 | 选中的编辑器 |
| 剪切 / 移动到此处 / 取消剪切 | 内置 |

在 **设置 → Applications** 中选择一个终端，以及一个或多个编辑器。
Finder 始终只显示一个通用的“在终端中打开”；每个已选编辑器各显示一个菜单项。
内置目录覆盖常见终端与编辑器，也可以通过“选择应用程序…”添加任意 macOS `.app`。

### 剪切与移动到此处

选中文件后右键点击 **剪切**：项目会进入 Host 的剪切队列，同时把文件 URL 写入系统剪贴板，
所以访达原生的 ⌘⌥V 仍然可用。随后在目标文件夹上右键，或在文件夹窗口空白处右键，即可看到
**移动到此处 (N)** 和 **取消剪切**。

移动不会覆盖已有文件：目标位置存在同名项目时会跳过，该项目保留在剪切队列中，并在日志里写明。
已移动、已在目标位置或已不存在的项目会从队列中移除；如果你已用访达的 ⌘⌥V 移动过这些项目，
移动到此处只会清空队列，不会报错。文件夹不能移动到它自己里面。
可在 **设置 → 通用 → 右键剪切与移动到此处** 中关闭该功能。

移动前，FinderAction 会询问"将 N 个项目移动到……？"。来自访达的请求目前还没有身份验证
（见 [ADR 0001](docs/adr/0001-authenticated-host-ipc.md)），这个确认可以防止其他应用在你不知情时借
FinderAction 移动文件。可在 **设置 → 通用 → 移动到此处前确认** 中关闭。

## 用 Cloudflare R2 分享文件

在 **设置 → 分享** 中填写 R2 存储桶、API 令牌（对象读取和写入权限）以及存储桶绑定的自定义域名。
之后在访达中右键一个或多个文件，选择 **上传到 Cloudflare R2**，文件会直接上传到 R2，
分享链接会复制到剪贴板（每行一个）。

链接使用你绑定的自定义域名，例如
`https://files.example.com/shared/2026/12/14/a1b2c3d4-Report.pdf`。存储桶必须通过该域名公开可读。
凭据只保存在本机的 `~/Library/Application Support/FinderActions/r2.json`，权限为仅当前用户可读写；
不会写入动作清单或导出的动作包。只有你主动选择该动作时才会上传。单个文件上限为 5 GiB。

配置步骤、对象键格式和故障排查见 [R2 分享指南](docs/r2-sharing.zh-Hans.md)。

## 编写 Shell 动作

脚本目录：

```
~/Library/Application Support/FinderActions/Actions/
```

清单：

```
~/Library/Application Support/FinderActions/manifest.json
```

脚本环境变量：

| 变量 | 含义 |
|------|------|
| `"$@"` | 选中路径列表（空格/中文/`'`/`$` 安全） |
| `FA_CWD` | Finder 当前目录 |
| `FA_PATHS` | 换行分隔路径 |
| `FA_PATH_COUNT` | 数量 |
| `FA_CONTAINER` | 容器路径 |
| `FA_ACTION_ID` | 动作 id |

详见 [docs/architecture.md](docs/architecture.md)、[docs/ipc.md](docs/ipc.md)、[docs/scripting.md](docs/scripting.md)、[docs/troubleshooting.md](docs/troubleshooting.md)、[docs/r2-sharing.zh-Hans.md](docs/r2-sharing.zh-Hans.md) 与 [docs/releasing.zh-Hans.md](docs/releasing.zh-Hans.md)（打包公证与网站部署）。

## 创建自己的 Finder 工作流程

- 从逐个处理文件、当前目录命令、打开应用或空白脚本模板创建动作。
  新动作默认停用，配置完成后再启用。
- 设置文件扩展名及文件／文件夹条件，让右键菜单只显示适用的动作。
- 选择或拖入真实测试输入，检查执行预览，再手动运行测试。
  测试会真实执行脚本，可能更改文件。
- 首次引导会带你在访达中成功执行一次“复制路径”。界面分别显示
  扩展已注册、已启用和已验证执行，避免把注册状态当作使用成功。
- 菜单栏显示正在运行的 Finder 任务；最近活动包含动作名称、文件数量和耗时。
  点击结果可查看日志，再进入对应动作编辑。通知可设为每次完成、仅失败或关闭。
- 将单个动作及其脚本导出为本地 `.faaction` 文件。导入前可预览脚本和依赖说明；
  导入后生成新标识符，并保持停用，等待你检查和启用。

详细行为及动作包限制见 [脚本指南](docs/scripting.md)。
[工作流程验证](docs/troubleshooting.md#verify-the-six-workflows)提供了可执行检查步骤。
Live Test 运行期间，设置窗口会保持打开。

## 架构

```
Settings helper（SwiftUI，关窗即退出）
              │ 保存配置 + 通知 Host 重载
              ▼
Host（AppKit、非沙盒）          FinderSync（沙盒、极薄）
  配置 / 脚本 / 日志       ←→      只渲染快照菜单
  执行 app/shell/终端/R2            只转发 actionId + 路径
  发布菜单快照                     不跑 Process / 脚本
```

## 隐私

- 无遥测、无账号；Host 默认不发起业务网络请求
- 只有配置并运行 R2 上传动作时才会联网
- 扩展不读文件内容、不上传
- 日志仅本地，可一键清空

## 许可证

MIT — 见 [LICENSE](LICENSE)。
