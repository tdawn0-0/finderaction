# Developer ID Release & Web Deployment Workflow

FinderAction is distributed outside the Mac App Store as a notarized drag-and-drop DMG installer and ZIP archive. Its promotional landing page is hosted on Cloudflare Workers with Static Assets.

---

## 1. One-Time Prerequisites

### For macOS App Release (DMG & ZIP)
- Active **Apple Developer Program** membership.
- `Developer ID Application` certificate and private key installed in macOS Keychain.
- Apple ID App-Specific Password for Apple's Notary Service.
- Command-line tools: `xcodegen` and `create-dmg`:
  ```bash
  brew install xcodegen create-dmg
  ```
- Run the setup wizard once to configure your Team ID and Keychain Notary Profile:
  ```bash
  ./Scripts/setup-signing.sh
  ```
  This creates the ignored `.release.env` file with `DEVELOPMENT_TEAM` and `NOTARY_PROFILE=FinderActions-notary`.
- For tag-triggered GitHub Actions releases, configure the repository once:
  ```bash
  ./Scripts/setup-release-secrets.sh \
    --p12 "Developer ID Application.p12" \
    --apple-id "you@example.com" \
    --team-id "ABCDE12345"
  ```
  This creates the protected `release` environment, limits it to `v*` tags,
  and stores `APPLE_ID` / `APPLE_TEAM_ID` as environment variables plus
  `MACOS_CERTIFICATE_P12` / `MACOS_CERTIFICATE_PASSWORD` /
  `APPLE_APP_PASSWORD` as environment secrets. Delete the `.p12` after the
  setup; GitHub has the certificate.
- For the automatic Cloudflare deployment, create an API token at
  **My Profile → API Tokens** with account **Workers Scripts: Edit** and zone
  **Workers Routes: Edit**, **DNS: Edit**, and **Zone: Read**, scoped to the
  account and the `jyeu.xyz` zone. Then store it in the release environment:
  ```bash
  gh variable set CLOUDFLARE_ACCOUNT_ID --env release
  gh secret set CLOUDFLARE_API_TOKEN --env release
  gh variable set CLOUDFLARE_DEPLOY_ENABLED --body true
  ```
  The deploy job is skipped unless the repository variable
  `CLOUDFLARE_DEPLOY_ENABLED` is `true`.

### For Promotional Web Deployment
- **Node.js 24** and **npm**.
- Use the project runtime and verify the site before deployment:
  ```bash
  cd web
  nvm use
  npm ci
  npm run lint
  npm run check:release-links
  npm run build
  ```
- Log in to Cloudflare with Wrangler once in your terminal:
  ```bash
  cd web
  npx wrangler login
  ```
  *(Authorizes Cloudflare Workers and Custom Domain deployments for your account)*.

---

## 2. Versioning

Before creating a new release, ensure version numbers match across all targets:
- `Apps/Host/Resources/Info.plist`
- `Apps/Settings/Resources/Info.plist`
- `Extensions/FinderSync/Info.plist`

Keys to update:
- `CFBundleShortVersionString`: Public semantic version (e.g. `1.0.0`).
- `CFBundleVersion`: Monotonically increasing build number (e.g. `1`).

---

## 3. macOS App Packaging & Release

### GitHub Actions Release (automatic)
Pushing a version tag runs `.github/workflows/release.yml`. The workflow:

1. Checks that the tag is on `main`, is not already released, and matches
   `CFBundleShortVersionString` in all three Info.plists.
2. Runs the Swift tests without the signing certificate on a macOS runner.
3. Imports the Developer ID certificate into a temporary Keychain and stores a
   `FinderAction-notary` profile for the job.
4. Runs `./Scripts/release.sh` to build, sign, notarize, staple, and produce the
   ZIP and DMG.
5. Validates both artifacts and their checksums, then publishes a GitHub Release
   with the DMG, ZIP, and both `.sha256` files. A tag such as
   `v1.0.8-rc.1` publishes as a prerelease.
6. For a stable release, runs the web checks and deploys `web/` to Cloudflare
   Workers at `finderaction.jyeu.xyz`.

The signing credentials are only available to the `release` environment, whose
tag policy is limited to `v*`. Configure it once with
`./Scripts/setup-release-secrets.sh` and the Cloudflare `gh` commands above
(see [One-Time Prerequisites](#1-one-time-prerequisites)). The website deployment
needs `CLOUDFLARE_API_TOKEN` (secret) and `CLOUDFLARE_ACCOUNT_ID` (environment
variable) in the same environment, and runs only for stable tags when the
repository variable `CLOUDFLARE_DEPLOY_ENABLED` is `true`.

```bash
git tag v1.0.8
git push origin main v1.0.8
```

To fix a failed workflow without changing the source, re-run the failed job from
the GitHub Actions run. If the source needs a change, delete the unreleased tag
and create it again after the fix.

### One-Click Local Release (`./Scripts/release.sh`)
To run tests, build, export, sign, notarize, staple, and generate both the ZIP and DMG on this Mac:
```bash
./Scripts/release.sh
```

The script executes 8 automated stages:
1. **Tests**: Runs Swift package unit tests (`./Scripts/test.sh`).
2. **Xcode Project**: Regenerates `FinderActions.xcodeproj` cleanly via `xcodegen`.
3. **Archive**: Compiles Release archive with Developer ID signing and secure timestamps.
4. **Export**: Exports `FinderAction.app` with Developer ID distribution options.
5. **App Notarization**: Submits app archive to Apple's Notary Service (`xcrun notarytool submit`).
6. **Stapling**: Staples ticket (`xcrun stapler staple`) and validates Gatekeeper assessment (`spctl`).
7. **ZIP Distribution**: Creates `FinderAction-<version>-<build>.zip` and `.sha256`.
8. **DMG Installer**: Uses `create-dmg` to produce `FinderAction-<version>.dmg`, signs the DMG with Developer ID, submits DMG to Apple Notary Service, staples the ticket, and calculates `.sha256`.

All artifacts are placed in an immutable timestamped directory:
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

### Standalone DMG Packaging (`./Scripts/build-dmg.sh`)
If you already have a built `FinderAction.app` and only want to create or recreate the DMG installer:
```bash
# Auto-detects latest built app and creates DMG in the same directory:
./Scripts/build-dmg.sh

# Or specify custom paths:
./Scripts/build-dmg.sh build/releases/.../export/FinderAction.app dist/FinderAction-1.0.0.dmg
```

---

## 4. Promotional Web Deployment

The landing page in `web/` is powered by Vite, React 19, Tailwind CSS v4, and deployed directly to **Cloudflare Workers with Static Assets** bound to custom domain `finderaction.jyeu.xyz`.

Stable version tags deploy the site automatically after the GitHub Release is published. Use the commands below for a manual deployment or to deploy without a release.

### One-Click Script
```bash
./Scripts/deploy-web.sh
```

### Or Direct npm Command
```bash
cd web
npm run deploy
```

What this does:
1. Compiles production assets: `tsc -b && vite build`.
2. Static assets are placed in `dist/client/` and Worker entry in `dist/finderaction/`.
3. `wrangler deploy` syncs the assets to Cloudflare Workers edge network with Single Page Application routing (`not_found_handling: "single-page-application"`).
4. Routes traffic through `finderaction.jyeu.xyz` with automatic TLS/SSL and global CDN caching.

---

## 5. GitHub Release Checklist

The tag-triggered workflow performs steps 2–3 automatically.

1. Bump the version in all three Info.plists, commit, and push:
   ```bash
   git add .
   git commit -m "chore: release v1.0.8"
   git push origin main
   ```
2. Push the version tag:
   ```bash
   git tag v1.0.8
   git push origin main v1.0.8
   ```
   The release workflow builds, notarizes, checksums, and publishes the GitHub
   Release. Watch it with:
   ```bash
   gh run list --workflow release.yml
   gh run watch
   ```
3. If the workflow is unavailable, use the local fallback:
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
4. The release workflow deploys the website for stable tags. If you need to
   deploy without a release, or the automatic job failed, run:
   ```bash
   ./Scripts/deploy-web.sh
   ```

---

## 6. Troubleshooting

### `No Developer ID Application certificate was found`
Ensure your Apple Developer ID certificate and private key are installed in `login.keychain-db`. Verify with:
```bash
security find-identity -v -p codesigning
```

### `The notarization Keychain profile is unavailable or invalid`
Re-run `./Scripts/setup-signing.sh` to generate a fresh app-specific password and store it in the Keychain.

### `Wrangler: fetch failed / connectivity issue`
If using a proxy or VPN in China, ensure terminal proxy environment variables (`http_proxy`, `https_proxy`) are set:
```bash
export https_proxy=http://127.0.0.1:7890 http_proxy=http://127.0.0.1:7890
cd web && npm run deploy
```

### DMG verification modes

`release.sh` calls `build-dmg.sh --release`: signing, Accepted notarization,
stapling and Gatekeeper assessment must all succeed. Missing credentials, malformed
status, or `SKIP_NOTARIZATION=true` fail the release. A partially created DMG is
never success. Use `build-dmg.sh --local <app> <output.dmg>` for local packaging;
its output is explicitly unverified and not release-ready. Neither mode publishes.
Run `bash Scripts/test-dmg-release.sh` for the credential-free failure matrix.
