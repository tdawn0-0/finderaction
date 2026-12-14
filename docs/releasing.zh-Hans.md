# 打包公证与 Web 部署工作流

FinderAction 支持通过官方开发者签名与公证的拖拽安装 DMG 镜像与 ZIP 压缩包分发；宣传网站基于 Cloudflare Workers + Static Assets 边缘网络托管。

---

## 1. 首次配置与环境要求

### macOS App 打包与公证环境
- 有效的 **Apple Developer Program** 开发者账号。
- `Developer ID Application` 签名证书及私钥已导入 macOS 钥匙串。
- Apple ID App 专用密码（用于 Apple 公证服务 Notary Service）。
- 命令行工具安装（`xcodegen` 用于工程生成，`create-dmg` 用于制作拖拽安装镜像）：
  ```bash
  brew install xcodegen create-dmg
  ```
- 运行引导脚本配置团队 ID 与公证钥匙串档案：
  ```bash
  ./Scripts/setup-signing.sh
  ```
  *(脚本会自动在 `.release.env` 中保存 `DEVELOPMENT_TEAM` 与 `NOTARY_PROFILE=FinderActions-notary`)*。
- 如需使用打 Tag 自动发版的 GitHub Actions，首次执行：
  ```bash
  ./Scripts/setup-release-secrets.sh \
    --p12 "Developer ID Application.p12" \
    --apple-id "you@example.com" \
    --team-id "ABCDE12345"
  ```
  脚本会创建受保护的 `release` 环境、限制只有 `v*` 标签可访问，并写入
  `APPLE_ID` / `APPLE_TEAM_ID` 环境变量，以及
  `MACOS_CERTIFICATE_P12` / `MACOS_CERTIFICATE_PASSWORD` /
  `APPLE_APP_PASSWORD` 环境密钥。配置完成后请删除 `.p12` 文件，GitHub 已保存证书。
- 如需自动部署 Cloudflare 网站，在 **My Profile → API Tokens** 创建 Token：
  账号权限 **Workers Scripts: Edit**，Zone 权限 **Workers Routes: Edit**、
  **DNS: Edit** 和 **Zone: Read**，并限定到账号及 `jyeu.xyz` 区域。然后写入：
  ```bash
  gh variable set CLOUDFLARE_ACCOUNT_ID --env release
  gh secret set CLOUDFLARE_API_TOKEN --env release
  gh variable set CLOUDFLARE_DEPLOY_ENABLED --body true
  ```
  只有仓库变量 `CLOUDFLARE_DEPLOY_ENABLED` 为 `true` 时才会执行网站部署任务。

### 宣传网站部署环境
- **Node.js 24** 与 **npm**。
- 使用项目指定的 Node 版本，并在部署前验证网站：
  ```bash
  cd web
  nvm use
  npm ci
  npm run lint
  npm run check:release-links
  npm run build
  ```
- 在本地终端完成 Cloudflare 授权登录：
  ```bash
  cd web
  npx wrangler login
  ```
  *(授权成功后本地将获得部署至 Workers 及自定义域名的权限)*。

---

## 2. 版本号管理

在正式发版前，请保持以下三个组件的版本号一致：
- `Apps/Host/Resources/Info.plist`
- `Apps/Settings/Resources/Info.plist`
- `Extensions/FinderSync/Info.plist`

需同步更新的字段：
- `CFBundleShortVersionString`：面向公众的语义化版本号（如 `1.0.0`）。
- `CFBundleVersion`：单调自增的内部构建号（如 `1`）。

---

## 3. macOS App 打包、公证与 DMG 生成

### GitHub Actions 自动发布
推送版本 Tag 后会触发 `.github/workflows/release.yml`。流程会：

1. 校验 Tag 位于 `main`、尚未发布，且与三个 Info.plist 的
   `CFBundleShortVersionString` 一致。
2. 在 macOS Runner 上先运行 Swift 测试（此时尚未导入签名证书）。
3. 将 Developer ID 证书导入临时钥匙串，并创建 `FinderAction-notary` 公证档案。
4. 执行 `./Scripts/release.sh` 完成构建、签名、公证、装订，并生成 ZIP 与 DMG。
5. 校验产物与校验和，然后创建 GitHub Release 并上传 DMG、ZIP 及两个 `.sha256`。
   `v1.0.8-rc.1` 这类带后缀的 Tag 会发布为预发行版。
6. 正式版发布后运行网站检查，并把 `web/` 部署到 Cloudflare Workers
   （`finderaction.jyeu.xyz`）。

签名凭据只存在于 `release` 环境，该环境的 Tag 策略限制为 `v*`。首次配置执行
`./Scripts/setup-release-secrets.sh`，并按上文写入 Cloudflare `gh` 配置
（见[首次配置](#1-首次配置与环境要求)）。网站部署需要同一环境中的
`CLOUDFLARE_API_TOKEN`（密钥）和 `CLOUDFLARE_ACCOUNT_ID`（环境变量）；只有正式版
Tag 且仓库变量 `CLOUDFLARE_DEPLOY_ENABLED` 为 `true` 时才会执行。

```bash
git tag v1.0.8
git push origin main v1.0.8
```

如果工作流因临时问题失败，可在 GitHub Actions 中重跑失败任务；如果源码需要修改，
删除尚未发布的 Tag，修复后重新打 Tag。

### 本地一键发布（`./Scripts/release.sh`）
一条命令自动执行测试、编译、导出、签名校验、公证、票据装订并同时生成 ZIP 与拖拽 DMG 安装包：
```bash
./Scripts/release.sh
```

**底层执行的 8 个流水线步骤：**
1. **自动化测试**：运行 Swift 单元测试（`./Scripts/test.sh`）。
2. **生成 Xcode 工程**：基于 `project.yml` 自动生成干净的 `FinderActions.xcodeproj`。
3. **Release Archive 归档**：使用 Developer ID 证书及安全时间戳编译 Release 归档。
4. **Developer ID 导出**：导出最终的 `FinderAction.app`（包含宿主程序、Settings 辅助程序及 FinderSync 扩展）。
5. **Apple 公证（App）**：压缩并提交至苹果公证服务器（`xcrun notarytool submit`）。
6. **装订公证票据**：执行 `xcrun stapler staple` 装订票据，并通过 `spctl` 验证 Gatekeeper 合规性。
7. **生成发布 ZIP**：打包生成 `FinderAction-<version>-<build>.zip` 及 `.sha256` 校验和。
8. **制作并公证 DMG**：调用 `create-dmg` 生成带 `/Applications` 替身的安装界面，对 DMG 进行 Developer ID 二次签名，提交公证并装订票据，生成 `.dmg.sha256`。

所有产物输出至带时间戳的独立目录：
```text
build/releases/<version>-<build>-<timestamp>/
├── FinderAction.xcarchive
├── export/FinderAction.app
├── FinderAction-<version>-<build>.zip
├── FinderAction-<version>-<build>.zip.sha256
├── FinderAction-<version>.dmg
├── FinderAction-<version>.dmg.sha256
├── FinderActions.entitlements.plist
├── FinderActionSettings.entitlements.plist
├── FAFinderSync.entitlements.plist
├── notarization.json
└── notarization-dmg.json
```

### 单独打包 DMG 镜像（`./Scripts/build-dmg.sh`）
如果本地已有编译并公证好的 `FinderAction.app`，仅需制作或重新打包 DMG 镜像：
```bash
# 自动寻找最新编译好的 FinderAction.app 并生成 DMG：
./Scripts/build-dmg.sh

# 或手动指定输入 App 路径与输出 DMG 路径：
./Scripts/build-dmg.sh build/releases/.../export/FinderAction.app dist/FinderAction-1.0.0.dmg
```

---

## 4. 宣传网站部署 (finderaction.jyeu.xyz)

宣传网页位于 `web/` 目录，采用 Vite + React 19 + Tailwind CSS v4 架构，部署在 **Cloudflare Workers with Static Assets** 平台。

正式版本 Tag 在 GitHub Release 发布后会自动部署网站。手动部署或无需发版时，可使用以下命令。

### 一键部署脚本
```bash
./Scripts/deploy-web.sh
```

### 或直接使用 npm
```bash
cd web
npm run deploy
```

**部署机制说明：**
1. 构建前端产物：`tsc -b && vite build`，编译生成静态资源（`dist/client/`）与 Worker 脚本（`dist/finderaction/`）。
2. 调用 `wrangler deploy` 上传资源至 Cloudflare 全球 CDN。
3. `wrangler.jsonc` 中已预置路由规则，请求将自动映射至 `finderaction.jyeu.xyz`，并支持 SPA 页面回退路由与双语实时渲染。

---

## 5. GitHub Release 发布清单

第 2–3 步已由 Tag 触发的自动流程完成。

1. 更新三个 Info.plist 的版本号，提交并推送：
   ```bash
   git add .
   git commit -m "chore: release v1.0.8"
   git push origin main
   ```
2. 打 Tag 并推送：
   ```bash
   git tag v1.0.8
   git push origin main v1.0.8
   ```
   发布工作流会自动构建、公证、生成校验和并创建 GitHub Release。可在 Actions
   页面查看，或执行：
   ```bash
   gh run list --workflow release.yml
   gh run watch
   ```
3. 如果无法使用工作流，可本地回退：
   ```bash
   ./Scripts/release.sh
   git tag v1.0.8
   git push origin main v1.0.8
   gh release create v1.0.8 \
     build/releases/<version>-<build>-<timestamp>/FinderAction-1.0.8.dmg \
     build/releases/<version>-<build>-<timestamp>/FinderAction-1.0.8.dmg.sha256 \
     build/releases/<version>-<build>-<timestamp>/FinderAction-1.0.8-9.zip \
     build/releases/<version>-<build>-<timestamp>/FinderAction-1.0.8-9.zip.sha256 \
     --title "FinderAction v1.0.8" \
     --generate-notes
   ```
4. 正式版 Tag 会自动部署网站。如果需要在没有 Release 的情况下手动部署，或自动任务失败，可执行：
   ```bash
   ./Scripts/deploy-web.sh
   ```

---

## 6. 常见问题排查

### `No Developer ID Application certificate was found`
请确认您的 Apple 开发者证书及关联私钥已导入系统的 `login.keychain-db`。可通过终端查询：
```bash
security find-identity -v -p codesigning
```

### `The notarization Keychain profile is unavailable or invalid`
可重新执行 `./Scripts/setup-signing.sh` 刷新 App 专用密码并写入口令链。

### `Wrangler: fetch failed / 网络连接超时`
在境内环境如果遇到 Cloudflare API 连接问题，可为终端配置代理环境变量后重试：
```bash
export https_proxy=http://127.0.0.1:7890 http_proxy=http://127.0.0.1:7890
./Scripts/deploy-web.sh
```

### DMG 校验模式

`release.sh` 调用 `build-dmg.sh --release`。签名、公证 Accepted 状态、
票据装订和 Gatekeeper 校验必须全部成功。凭据缺失、状态解析失败或
`SKIP_NOTARIZATION=true` 都会使发布失败。残留的半成品不代表成功。
本地打包使用 `build-dmg.sh --local <app> <output.dmg>`，输出明确标记为
未验证，不能作为正式发布产物。两种模式均不自动上传。
运行 `bash Scripts/test-dmg-release.sh` 可在不访问凭据的情况下验证失败分支。
