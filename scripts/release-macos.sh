#!/usr/bin/env bash
# Builds the Mac app and publishes it to a Paper server, whose Macs then update
# themselves (Sparkle). Docs/architecture/15-mac-app-updates.md.
#
#   scripts/release-macos.sh --target staging|production|http://host:port
#                            [--notes "What changed"] [--critical] [--no-publish]
#
# One build per server: the app has its server's address built in. "Promote to
# production" = the same command with --target production, on the same commit.
#
# Needs, once per computer (doc 15, "Signing on a new computer"):
#   - the "Paper Signing" certificate in the login keychain
#   - macos/Runner/Configs/Signing.local.xcconfig (not in git)
#   - the Sparkle update key in the keychain (account "paper")
set -euo pipefail

REPO="$(cd "$(dirname "$0")/.." && pwd)"
SPARKLE_BIN="${REPO}/macos/Pods/Sparkle/bin"
TARGET=""
NOTES=""
CRITICAL=""
PUBLISH=1

while [[ $# -gt 0 ]]; do
  case "$1" in
    --target) TARGET="$2"; shift 2 ;;
    --notes) NOTES="$2"; shift 2 ;;
    --critical) CRITICAL="--critical"; shift ;;
    --no-publish) PUBLISH=0; shift ;;
    *) echo "Unknown argument: $1" >&2; exit 2 ;;
  esac
done

case "${TARGET}" in
  staging) SERVER="http://16.170.236.173:18081"; NAME="staging" ;;
  production) SERVER="http://16.170.236.173:18080"; NAME="production" ;;
  http://*|https://*) SERVER="${TARGET%/}"; NAME="$(echo "${SERVER#*://}" | tr ':/' '__')" ;;
  *) echo "--target staging, production or a server URL" >&2; exit 2 ;;
esac

say() { printf '\n\033[1m== %s\033[0m\n' "$*"; }
die() { printf '\n\033[31mrelease-macos: %s\033[0m\n' "$*" >&2; exit 1; }

# --- before building: the things that make an update installable ------------
[[ -f "${REPO}/macos/Runner/Configs/Signing.local.xcconfig" ]] \
  || die "macos/Runner/Configs/Signing.local.xcconfig is missing — this computer would build ad-hoc, and Macs would refuse the update."
# (Checks read a command's output whole first: `cmd | grep -q` under pipefail
# fails when grep stops early and cmd gets SIGPIPE — a match read as a miss.)
IDENTITIES="$(security find-identity -p codesigning)"
grep -q '"Paper Signing"' <<<"${IDENTITIES}" \
  || die 'The "Paper Signing" certificate is not in this keychain (doc 15).'
[[ -x "${SPARKLE_BIN}/sign_update" ]] || die "Sparkle tools missing — run: cd macos && pod install"
PUBLIC_KEY="$("${SPARKLE_BIN}/generate_keys" --account paper -p 2>/dev/null | tail -1)"
PLIST_KEY="$(/usr/libexec/PlistBuddy -c 'Print :SUPublicEDKey' "${REPO}/macos/Runner/Info.plist")"
[[ -n "${PUBLIC_KEY}" && "${PUBLIC_KEY}" == "${PLIST_KEY}" ]] \
  || die "The update key in the keychain does not match SUPublicEDKey in Info.plist — Macs would refuse the update."

API_VERSION="$(sed -n 's/^const int kPaperApiVersion = \([0-9]*\);/\1/p' "${REPO}/packages/core_erp/lib/core/sync/api_version.dart")"
[[ -n "${API_VERSION}" ]] || die "Could not read kPaperApiVersion"

if [[ -n "$(git -C "${REPO}" status --porcelain --untracked-files=no)" ]]; then
  [[ "${NAME}" == "production" ]] && die "Uncommitted changes: production is built from a commit. Commit, then release."
  echo "Note: uncommitted changes are in this build."
fi
COMMIT="$(git -C "${REPO}" rev-parse --short HEAD)"

# 1.<YY>.<MMDDHHmm>: always goes up, across years too (1.0.MMDDHHmm went
# backwards every January), and above every 1.0.x already installed.
VERSION="1.$(date +%y).$(date +%m%d%H%M)"

if [[ "${NAME}" == "production" && "${PUBLISH}" == 1 ]]; then
  printf '\nPublish Paper %s (commit %s) to PRODUCTION %s?\nEvery Mac on the live system will be offered it. Type "production" to go on: ' \
    "${VERSION}" "${COMMIT}" "${SERVER}"
  read -r answer
  [[ "${answer}" == "production" ]] || die "Not published."
fi

# --- build -------------------------------------------------------------------
say "Building Paper ${VERSION} for ${SERVER} (API ${API_VERSION}, commit ${COMMIT})"
rm -rf "${REPO}/build/macos/Build/Products/Release"
( cd "${REPO}" && FLUTTER_XCODE_ARCHS=arm64 FLUTTER_XCODE_ONLY_ACTIVE_ARCH=YES flutter build macos --release \
    --build-name="${VERSION}" --build-number="${VERSION}" \
    --dart-define=PAPER_API_BASE_URL="${SERVER}" \
    --dart-define=PAPER_AUTO_LOGIN=false )
APP="${REPO}/build/macos/Build/Products/Release/paper.app"
[[ -d "${APP}" ]] || die "No app at ${APP}"

say "Checking the build"
SIGNED_BY="$(codesign -dvvv "${APP}" 2>&1)"
grep -q 'Authority=Paper Signing' <<<"${SIGNED_BY}" || die "Not signed with Paper Signing"
codesign --verify --deep --strict "${APP}" || die "The signature does not verify"
ENTITLEMENTS="$(codesign -d --entitlements - "${APP}" 2>/dev/null)"
grep -q -- '-spki' <<<"${ENTITLEMENTS}" || die "Sparkle's sandbox entitlements are missing"
[[ "$(/usr/libexec/PlistBuddy -c 'Print :CFBundleVersion' "${APP}/Contents/Info.plist")" == "${VERSION}" ]] \
  || die "CFBundleVersion is not ${VERSION}"
MIN_OS="$(/usr/libexec/PlistBuddy -c 'Print :LSMinimumSystemVersion' "${APP}/Contents/Info.plist")"

# --- package and sign ------------------------------------------------------------
OUT_ROOT="${REPO}/dist/releases/${NAME}"
OUT="${OUT_ROOT}/${VERSION}"
mkdir -p "${OUT}"
ditto "${APP}" "${OUT}/paper.app"
ZIP="${OUT}/paper-${VERSION}.zip"
ditto -c -k --keepParent "${APP}" "${ZIP}"
read -r SIG LEN < <("${SPARKLE_BIN}/sign_update" --account paper "${ZIP}" \
  | sed -E 's/.*sparkle:edSignature="([^"]+)" length="([0-9]+)".*/\1 \2/')
[[ -n "${SIG}" && -n "${LEN}" ]] || die "sign_update gave no signature"

# Deltas from the last two builds released to this server: what a Mac
# downloads is then only what changed.
DELTA_ARGS=()
for previous in $(ls -1 "${OUT_ROOT}" | grep -v "^${VERSION}$" | sort -t. -k2,2n -k3,3n | tail -2); do
  [[ -d "${OUT_ROOT}/${previous}/paper.app" ]] || continue
  DELTA="${OUT}/paper-${previous}-to-${VERSION}.delta"
  if "${SPARKLE_BIN}/BinaryDelta" create "${OUT_ROOT}/${previous}/paper.app" "${OUT}/paper.app" "${DELTA}" >/dev/null 2>&1; then
    read -r DSIG DLEN < <("${SPARKLE_BIN}/sign_update" --account paper "${DELTA}" \
      | sed -E 's/.*sparkle:edSignature="([^"]+)" length="([0-9]+)".*/\1 \2/')
    DELTA_ARGS+=(--delta "${previous}:${DELTA}:${DSIG}:${DLEN}")
    echo "Delta from ${previous}: $((DLEN / 1024)) KB (full: $((LEN / 1024)) KB)"
  else
    echo "No delta from ${previous} (BinaryDelta failed); Macs on it download the full build."
  fi
done

# For a Mac that has no Paper yet: the first install is by hand (doc 15).
DMG="${REPO}/dist/paper-macos-${VERSION}-${NAME}-arm64.dmg"
hdiutil create -volname "Paper" -srcfolder "${APP}" -ov -format UDZO "${DMG}" >/dev/null

# Keep the last three builds per server for deltas; the rest go.
KEPT=($(ls -1 "${OUT_ROOT}" | sort -t. -k2,2n -k3,3n))
for ((i = 0; i < ${#KEPT[@]} - 3; i++)); do
  rm -rf "${OUT_ROOT:?}/${KEPT[$i]}"
done

if [[ "${PUBLISH}" != 1 ]]; then
  say "Built, not published: ${ZIP}"
  exit 0
fi

# --- publish -----------------------------------------------------------------------
say "Publishing ${VERSION} to ${SERVER}"
node "${REPO}/scripts/app-release.js" publish --server "${SERVER}" \
  --build "${VERSION}" --version "${VERSION}" --api "${API_VERSION}" \
  --zip "${ZIP}" --signature "${SIG}" --length "${LEN}" --min-os "${MIN_OS}" \
  ${NOTES:+--notes "${NOTES} (commit ${COMMIT})"} ${CRITICAL} ${DELTA_ARGS[@]+"${DELTA_ARGS[@]}"}

say "Done. First install on a new Mac: ${DMG}"
