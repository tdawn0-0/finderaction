#!/usr/bin/env bash
# Gives GitHub what it needs to sign and notarize FinderAction releases, after
# checking that it works. It keeps the signing secret in the "release"
# environment, which only v* tags can use, and prints no secret.
#
#   Scripts/setup-release-secrets.sh --p12 developer-id.p12 \
#       --apple-id <you> --team-id <team> [--check-only]
#
# --p12        the Developer ID Application certificate with its private key,
#              exported from Keychain Access. It asks for that password.
# --apple-id   the Apple ID of the Apple Developer Program.
# --team-id    its Team ID, ten letters or digits.
# --check-only check the certificate and Apple credentials; send GitHub nothing.
#
# APPLE_ID and APPLE_TEAM_ID are environment variables because they are not
# secrets. The certificate, its password, and the app-specific password are
# environment secrets.
set -euo pipefail
cd "$(dirname "$0")/.."

P12_KEY_TMP="$(mktemp "${TMPDIR:-/tmp}/finderaction-p12-key.XXXXXX")"
chmod 600 "$P12_KEY_TMP"
trap 'rm -f "$P12_KEY_TMP"' EXIT

die() {
  echo "error: $*" >&2
  exit 1
}

p12=''
apple_id=''
team_id=''
check_only=0
while [ $# -gt 0 ]; do
  case "$1" in
    --p12 | --apple-id | --team-id)
      [ $# -ge 2 ] || die "$1 needs a value"
      case "$1" in
        --p12) p12=$2 ;;
        --apple-id) apple_id=$2 ;;
        --team-id) team_id=$2 ;;
      esac
      shift 2
      ;;
    --check-only)
      check_only=1
      shift
      ;;
    -h | --help)
      sed -n '2,17p' "$0" | sed 's/^# \{0,1\}//'
      exit 0
      ;;
    *) die "unknown argument: $1 (see --help)" ;;
  esac
done
[ -n "$p12" ] && [ -n "$apple_id" ] && [ -n "$team_id" ] || die "--p12, --apple-id and --team-id are needed (see --help)"
[ -f "$p12" ] || die "no file $p12"
[[ $team_id =~ ^[A-Z0-9]{10}$ ]] || die "--team-id must be 10 letters or digits"

if [ -z "${P12_PASSWORD+set}" ]; then
  read -rsp "Password of $p12: " P12_PASSWORD
  echo
fi
export P12_PASSWORD
if [ -z "${APPLE_APP_PASSWORD+set}" ]; then
  read -rsp "App-specific password for $apple_id: " APPLE_APP_PASSWORD
  echo
fi
[ -n "$P12_PASSWORD" ] || die "the certificate password is empty"
[ -n "$APPLE_APP_PASSWORD" ] || die "the app-specific password is empty"

echo "==> Checking the certificate"
# macOS' own openssl reads the older ciphers Keychain Access exports with.
certificate=$(/usr/bin/openssl pkcs12 -in "$p12" -passin env:P12_PASSWORD -nokeys -clcerts 2>/dev/null) ||
  die "cannot read $p12: is the password right?"
/usr/bin/openssl pkcs12 -in "$p12" -passin env:P12_PASSWORD -nocerts -nodes 2>/dev/null > "$P12_KEY_TMP" ||
  die "cannot read the private key from $p12: is the password right?"
if ! grep -q "PRIVATE KEY" "$P12_KEY_TMP"; then
  rm -f "$P12_KEY_TMP"
  die "$p12 has no private key: export the certificate from My Certificates in Keychain Access"
fi
rm -f "$P12_KEY_TMP"
subject=$(printf '%s\n' "$certificate" | /usr/bin/openssl x509 -noout -subject)
case "$subject" in
  *"Developer ID Application"*) ;;
  *) die "$p12 is not a Developer ID Application certificate: $subject" ;;
esac
printf '%s\n' "$certificate" | /usr/bin/openssl x509 -noout -checkend 0 >/dev/null || die "the certificate has expired"
printf '%s\n' "$certificate" | /usr/bin/openssl x509 -noout -subject -enddate | sed 's/^/    /'

echo "==> Checking the Apple ID with Apple"
xcrun notarytool history --apple-id "$apple_id" --password "$APPLE_APP_PASSWORD" --team-id "$team_id" >/dev/null ||
  die "Apple refuses this Apple ID for notarizing"
echo "    Apple accepts it"

if [ "$check_only" = 1 ]; then
  echo "==> All good. --check-only: GitHub was sent nothing."
  exit 0
fi

command -v gh >/dev/null || die "gh is needed"
gh auth status >/dev/null 2>&1 || die "gh is not authenticated"
echo "==> Making the environment \"release\", for v* tags only"
gh api -X PUT 'repos/{owner}/{repo}/environments/release' --silent --input - <<'EOF'
{"deployment_branch_policy": {"protected_branches": false, "custom_branch_policies": true}}
EOF
custom=$(gh api 'repos/{owner}/{repo}/environments/release' --jq '.deployment_branch_policy.custom_branch_policies')
[ "$custom" = true ] || die "the release environment does not limit which tags can use it"
policies=$(gh api 'repos/{owner}/{repo}/environments/release/deployment-branch-policies' --jq '.branch_policies // [] | .[].name')
if ! grep -qxF 'v*' <<< "$policies"; then
  gh api -X POST 'repos/{owner}/{repo}/environments/release/deployment-branch-policies' \
    --silent -f name='v*' -f type=tag
fi
echo "    v*"

echo "==> Setting the environment variables"
printf '%s' "$apple_id" | gh variable set APPLE_ID --env release
printf '%s' "$team_id" | gh variable set APPLE_TEAM_ID --env release

echo "==> Setting the environment secrets"
base64 -i "$p12" | gh secret set MACOS_CERTIFICATE_P12 --env release
printf '%s' "$P12_PASSWORD" | gh secret set MACOS_CERTIFICATE_PASSWORD --env release
printf '%s' "$APPLE_APP_PASSWORD" | gh secret set APPLE_APP_PASSWORD --env release

echo "==> Done. Release with:"
version=$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' Apps/Host/Resources/Info.plist)
echo "    git tag v$version && git push origin main v$version"
echo "    Delete $p12 after this; GitHub has the certificate."
