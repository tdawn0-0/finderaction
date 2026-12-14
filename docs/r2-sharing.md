# Share files with Cloudflare R2

FinderAction can upload selected files directly to a Cloudflare R2 bucket and
copy share links built from a custom domain. Uploads use the S3-compatible API;
the custom domain is only used for the copied links.

## Prerequisites

1. An R2 bucket.
2. An R2 API token with **Object Read & Write** permission for that bucket.
   The token gives you an **Access Key ID** and a **Secret Access Key**.
   Create tokens in the Cloudflare dashboard: **R2 → Manage R2 API Tokens**.
3. The bucket exposed through a custom domain. In the Cloudflare dashboard,
   open the bucket → **Settings → Custom Domains** and connect a domain such as
   `files.example.com`. The domain must be publicly readable for copied links
   to open without additional authentication. The bucket's `r2.dev` public URL
   also works as the base URL.

## Configure Settings

Open **Settings → Sharing** and fill in:

| Field | Value |
|-------|-------|
| Account ID | Cloudflare account ID from the R2 overview |
| Bucket | Bucket name, without a path |
| Custom Domain | Public base URL, e.g. `https://files.example.com` |
| Key Prefix | Optional prefix for generated object keys (default `shared`) |
| Access Key ID | From the R2 API token |
| Secret Access Key | From the R2 API token |

Press **Save**, then enable **Enable Sharing Action**. If a required field is
missing or the custom domain is invalid, the credentials are still saved as a
draft but the Finder action stays hidden.

## Upload and copy a link

1. Select one or more files in Finder.
2. Right-click and choose **Upload to Cloudflare R2**.
3. Every file is uploaded and the share links are copied to the clipboard, one
   per line. The notification and **Settings → Logs** report the result.

Object keys follow this pattern:

```
<key prefix>/<yyyy>/<MM>/<dd>/<8-character-id>-<file name>
```

The random identifier prevents a later upload from overwriting an earlier file
with the same name. For example:

```
shared/2026/12/14/a1b2c3d4-Report.pdf
https://files.example.com/shared/2026/12/14/a1b2c3d4-Report.pdf
```

## Behavior and limits

- Only files are uploaded. Folders are not expanded; archive a folder first if
  you need to share it as one object.
- The S3 `PutObject` path is used, so a single file is limited to **5 GiB**.
  Larger files need multipart upload, which this action does not implement.
- Multiple selections upload sequentially. If some uploads fail, links for the
  successful files are still copied and the failures are listed in the log.
- Object metadata includes an inferred `Content-Type` so images and documents
  render correctly in a browser.
- Links are permanent public URLs. Delete objects in R2 when they should no
  longer be available.

## Security

- The access key and secret are stored in
  `~/Library/Application Support/FinderActions/r2.json` with owner-only
  permissions (`0600`). Nothing is stored in the manifest or exported action
  packages.
- Uploads only happen when you explicitly choose the Finder action. No
  telemetry, background sync, or automatic uploads are added.
- Use an API token scoped to the sharing bucket with only Object Read & Write
  permission. Rotate the token if the local file may have been exposed.
- The custom domain is public by design. Do not upload confidential files
  unless the bucket and domain are protected appropriately.

## Troubleshooting

| Symptom | Check |
|---------|-------|
| `403 AccessDenied` | Token lacks Object Read & Write, or the account ID / bucket is wrong |
| `SignatureDoesNotMatch` | System clock is far off, or the secret was copied incorrectly |
| Upload succeeds but the link returns 404 | Custom domain is not connected to the bucket, or the bucket is not publicly readable |
| Action is missing from Finder | Sharing is disabled, a required field is empty, or the domain is invalid; check **Settings → Sharing** |
| `File is larger than the 5 GiB` | The single-file limit; split or archive the file first |
