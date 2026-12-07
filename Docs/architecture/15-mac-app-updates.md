# 15 — Mac app updates from our own servers

How a new Mac build reaches every Mac without anyone carrying a DMG around.
Started 2026-12-07 from the owner: "instead of giving every time a Mac build, I
want to push the updates through AWS itself." There is no Apple Developer ID,
so this is built on a self-signed certificate plus Sparkle's own signatures.

## The idea in one paragraph

Each Paper server (staging, production) keeps a list of the Mac builds its Macs
should run. The Mac app asks *its own* server for that list (an appcast feed)
when it opens and every 4 hours after that. When the server lists a newer build,
Sparkle downloads it from S3, checks that it was signed with Paper's update key,
and asks the person to restart. Restarting goes through the app's quit guard, so
unsaved work is asked about first. Unsent work in the outbox is kept (doc 14).

```mermaid
flowchart TD
  Dev["scripts/release-macos.sh --target staging|production"] --> Build["flutter build macos (arm64)\nsigned 'Paper Signing'\nversion 1.YY.MMDDHHmm"]
  Build --> Zip["zip + sign_update (EdDSA)\n+ deltas from the last 2 builds\n+ DMG for new Macs"]
  Zip --> Up["app-release.js: sign in as admin\nPOST /api/app/releases/upload-url → PUT to S3"]
  Up --> Pub["POST /api/app/releases\nrefused if: build not newer, API newer than the server, file missing"]
  Pub --> Feed["GET /api/app/macos/appcast.xml\n(public; only builds whose API ≤ the server's)"]
  Mac["Mac app: at launch (asked again after 10 s, up to 3 times)\nand every 4 h"] --> Feed
  Feed --> Dl["GET /api/app/macos/download/:build or /delta/:from/:build\n→ 302 to a 15-minute S3 link"]
  Dl --> Check{"EdDSA signature\n+ same code signer?"}
  Check -- no --> Refuse["'The update is improperly signed' — stays on the old build"]
  Check -- yes --> Ask["Sparkle window + sidebar 'Update ready — Restart to update'"]
  Ask --> Quit["Install and Relaunch → quit guard asks about unsaved work"]
  Quit --> New["New build opens, same data folder, outbox sent"]
```

## Where things are

| Piece | Where |
|---|---|
| App side | `lib/core/services/mac_updates.dart` (`MacUpdates.instance.start(baseUrl)` in `main.dart`, release builds only); sidebar button in `lib/app/shell/app_sidebar.dart` |
| Sparkle settings | `macos/Runner/Info.plist`: `SUPublicEDKey`, `SUEnableInstallerLauncherService`, `SUEnableAutomaticChecks`, ATS `NSAllowsArbitraryLoads` (servers are plain HTTP on an IP) |
| Sandbox | `Release.entitlements` / `DebugProfile.entitlements`: mach-lookup `$(PRODUCT_BUNDLE_IDENTIFIER)-spks` and `-spki` (Sparkle's installer). The sandbox stays: dropping it would move the data folder and strand the outbox |
| Signing | `macos/Runner/Configs/AppInfo.xcconfig` includes `Signing.local.xcconfig` (gitignored). Without it (CI) builds stay ad-hoc |
| Server | `backend/kernel/app-releases.js` — tables `app_releases`, `app_release_deltas` (kernel); routes under `/api/app/` |
| Release command | `scripts/release-macos.sh` (build, check, sign, deltas, DMG, publish); `scripts/app-release.js` (publish / list / withdraw) |
| Tests | `backend/test/app-releases.test.js`, `test/mac_updates_test.dart` |

## Versions

`1.<YY>.<MMDDHHmm>`, the same for the build name and the build number (e.g.
`1.26.12071530`). It always goes up, across years too; the old `1.0.MMDDHHmm`
went backwards every January. It is above every `1.0.x` already installed.

Sparkle never goes down a version. **A rollback is a newer build of the old
code**: check out the good commit and release again. `withdraw` only stops a
build being offered; Macs already on it stay on it.

## Releasing

```bash
scripts/release-macos.sh --target staging --notes "What changed"
# try it on a staging Mac, then, on the same commit:
scripts/release-macos.sh --target production --notes "What changed"
node scripts/app-release.js list --server http://16.170.236.173:18080
node scripts/app-release.js withdraw --server http://16.170.236.173:18080 --build 1.26.12071530
```

- **Server first.** A build that needs a newer API than the server has is refused
  (`app_newer_than_server`). Deploy the backend, then release the app.
- Production needs a clean tree and the word `production` typed at the prompt.
  The production server is the client's live system: the owner says when.
- The admin password is asked at the prompt (or `PAPER_RELEASE_EMAIL` /
  `PAPER_RELEASE_PASSWORD`); it is never stored.
- `--critical` marks the update important in Sparkle's window. Nothing can force
  an install while someone is working.
- `dist/releases/<server>/` keeps the last 3 builds, so deltas can be made. A
  Mac on an older build downloads the full zip (~17 MB); one on the last build
  downloads only the change (~12 KB in the proof).

## Releasing from CI

`.github/workflows/release-macos.yml` runs the same script on a GitHub Mac:

- **A push to `main` that changes the app** (`lib/`, `packages/`, `macos/`,
  `assets/`, `pubspec.*`) **releases to staging**. When the same push changed
  the backend, it first waits until staging's `/health` reports that commit,
  so the app is never offered ahead of its server.
- **Production:** Actions → Release Mac app → Run workflow → `target:
  production` (+ notes, critical). Promote the backend to production first.
- It signs from secrets in a throwaway keychain, downloads the server's newest
  build to make a delta (`--fetch-previous`), and keeps the DMG as an
  artifact. Release notes default to the commit's first line.
- Versions are India time on every computer (`TZ=Asia/Kolkata`), so a build
  from CI and one from the owner's Mac stay in order.

Secrets: `MAC_SIGNING_P12_BASE64` (`base64 -i paper-signing.p12 | pbcopy`),
`MAC_SIGNING_P12_PASSWORD`, `SPARKLE_ED_PRIVATE_KEY` (`pbcopy <
sparkle-ed25519-private.key`), `PAPER_RELEASE_EMAIL_STAGING` /
`PAPER_RELEASE_PASSWORD_STAGING`, `…_PRODUCTION`. With the keys in GitHub,
anyone with admin on the repo can sign an update every Mac accepts.

## Once per Mac that already has Paper

The first build with Sparkle in it has to be installed by hand once; after that
every update arrives by itself.

1. Quit Paper (let it send anything waiting).
2. Open the DMG `dist/paper-macos-<version>-<server>-arm64.dmg`, drag Paper to
   Applications, replace, **eject the DMG**, and open Paper from
   Applications. Opened from inside the DMG window it runs from a read-only
   disk, and Sparkle never checks for updates at all (staging's first Mac,
   2026-12-07: no feed request in the server log).
3. First open: System Settings → Privacy & Security → **Open Anyway** (no
   Developer ID, so macOS asks once).
4. The data folder is kept: the bundle id (`com.example.paper`) does not change.
   Proven on the proof app: an ad-hoc build replaced by a Paper Signing build
   read the same `paper.log` and data. If the saved sign-in is lost, signing in
   again is all it costs.

**Never change the bundle id.** The sandbox data folder (replica, outbox) is
keyed by it.

**A client's Mac only ever gets a `-production-` DMG.** Staging and production
builds are the same app (same bundle id), so a staging DMG replaces the
production app and the client sees the empty staging server: "No machines
found", signed in as a "Super Admin" that exists on both servers (bug 8). How to
tell which one a Mac runs: production's sidebar reads the client's company name
(Sarvadnya Udyog Private Limited); the version in Settings is 1.0.x (old
production builds) or the DMG name it came from.

## Signing on a new computer

Releases can only be made on a computer that has both keys. They live in
`~/.paper/signing/` on the owner's Mac (outside git):

| File | What it is |
|---|---|
| `paper-signing.p12` + `p12-password.txt` | The "Paper Signing" code-signing certificate (self-signed, valid to 2046-12-02) |
| `sparkle-ed25519-private.key` | Sparkle's update key (public half = `SUPublicEDKey` in Info.plist) |

On the new computer:

```bash
security import paper-signing.p12 -k ~/Library/Keychains/login.keychain-db -P "$(cat p12-password.txt)" -T /usr/bin/codesign
security set-key-partition-list -S apple-tool:,apple:,codesign: -s -D "Paper Signing" -t private ~/Library/Keychains/login.keychain-db
macos/Pods/Sparkle/bin/generate_keys --account paper-2 -f sparkle-ed25519-private.key
printf 'CODE_SIGN_IDENTITY[config=Release] = Paper Signing\nCODE_SIGN_STYLE[config=Release] = Manual\nDEVELOPMENT_TEAM[config=Release] =\n' > macos/Runner/Configs/Signing.local.xcconfig
```

The second line stops the "codesign wants to access key" prompt coming back on
every build (it asks for the login password once).

## Replacing the update key

Macs check an update with the public key of the app they are running. So a new
key goes out in one build that **carries the new key and is signed with the
old one**; after it, everything is signed with the new key:

```bash
macos/Pods/Sparkle/bin/generate_keys --account paper-<n>                     # prints the public key only
macos/Pods/Sparkle/bin/generate_keys --account paper-<n> -x ~/.paper/signing/sparkle-ed25519-private.key
# SUPublicEDKey in macos/Runner/Info.plist = the new public key; the script's --account too
SPARKLE_TRANSITION_KEY_FILE=~/.paper/signing/<old key file> scripts/release-macos.sh --target staging
```

Release that transition build to every server whose Macs have the old key
before any build signed with the new key (CI signs with the new key: don't
push app changes in between). The certificate stays the same, which is what
lets Sparkle accept the key change.

Done 2026-12-07: the first key (`nOZ9…`) was printed into a working session by
mistake; replaced by `xMR7…` (keychain account `paper-2`) while only the
staging Mac had the old one; transition build 1.26.12071513 installed on the
staging Mac by itself. The old file is kept as
`sparkle-ed25519-private.OLD-exposed.key` until no Mac runs a build with it.

**Back up both keys somewhere other than this Mac.** If either is lost, Macs
cannot be updated automatically any more: Sparkle refuses a build signed by a
different certificate or key, and every Mac needs a hand install again.

Macs check that an update has the *same designated requirement* as the running
app: identifier + certificate root `H"c18a51a9eeb840ed662c7cd7605103372a31f640"`.
That holds across builds because the certificate does not change; no keychain
trust setting is needed on the client Macs.

## Proof (step 0, 2026-12-07)

Run on a separate app (`com.example.paper.updateproof` in
`~/Applications/PaperUpdateProof`) against a local backend on a throwaway DB,
so the real Paper and its data were never touched.

| Check | Result |
|---|---|
| Sparkle takes a plain-HTTP feed | ✅ |
| Sandboxed installer replaces the app and relaunches | ✅ "it updated and reopened, no warning" |
| No Gatekeeper prompt after the update | ✅ only `com.apple.provenance`, no quarantine |
| Tampered zip refused | ✅ "The update is improperly signed", stayed on the old version |
| Same data folder across updates | ✅ |
| Ad-hoc → Paper Signing by hand keeps the data | ✅ START lines of both builds in the same `paper.log` |
| Server feed → 302 → delta (12 KB instead of 17 MB) → installed | ✅ |
| Launch finds an update even right after a check | ✅ after bug 2 below |
| A delta that does not fit the installed app | ✅ Sparkle fetched the delta, then fell back to the full zip by itself |
| Unsaved work, then Install and Relaunch | ✅ owner: "it asked save or discard, then updated" |

## Checklist

- [x] Step 0 proof on this Mac
- [x] App: Sparkle settings, entitlements, signing include, `MacUpdates`, sidebar button
- [x] Backend: `app_releases`, appcast, download/delta redirects, admin publish/list/withdraw, tests
- [x] Release scripts
- [x] Launch check asked again until Sparkle answers (bug 2)
- [x] Unsaved work + "Install and Relaunch": quit guard asks first (owner, 2026-12-07)
- [x] `release-macos.sh` dry run (`--no-publish`): build, signature, entitlements, zip, sign_update, DMG — bug 4 found
- [x] Backend deployed to staging (2026-12-07; SSH key + host secrets fixed, security group opened 18081)
- [x] First staging publish: 1.26.12071243, feed → 302 → file checked from outside
- [x] Hand install on a staging Mac (1.26.12071243) → second publish 1.26.12071443 (12 KB delta) arrived by itself, installed and reopened (owner, 2026-12-07)
- [x] First production build 1.26.12071543 (built `--no-publish`), installed by hand on the client's Mac (owner, 2026-12-07)
- [ ] Publish 1.26.12071543 to production (owner types the production admin sign-in), then the next production build arrives by itself
- [ ] Both keys backed up off this Mac

## Bugs log

1. **"Signing for Runner requires a development team."** The Runner target's
   Release config set `CODE_SIGN_STYLE = Automatic`, which beat the xcconfig.
   Moved to `AppInfo.xcconfig`, so `Signing.local.xcconfig` can override it.
2. **No update found at launch.** Sparkle drops a background check asked for
   while it is still starting up (the plugin starts the updater when the app
   loads). The app only learned of a new build at Sparkle's own 4-hour
   schedule. Found by a logging build: the launch call did nothing, the same
   call 8 s later fetched the feed and found the update. `MacUpdates` now asks
   again every 10 s, up to 3 times, until Sparkle answers.
3. **Keychain prompt on every build** ("codesign wants to access key
   paper-signing"). Fixed by `set-key-partition-list` (above).
4. **Release script said "Not signed with Paper Signing" about a build that
   was.** `codesign … | grep -q` under `set -o pipefail`: grep stops at the
   first match, codesign gets SIGPIPE, the pipeline fails. Every check now
   reads the command's output into a variable first.
5. **Staging would have lost the published build on its next deploy.** No S3
   bucket on staging, so uploads go to the local disk — inside the release
   folder, which every deploy replaces. `deploy/release.sh` now links
   `uploads/` to `shared/uploads` like `data/`.
6. **The update key was printed into a working session** (a check meant to
   print the public half printed the private seed: the key file holds only
   the 32-byte seed). Replaced, see "Replacing the update key". Checks now
   derive the public half and compare it silently.
7. **Non-ASCII in a header** threw in Node (`→` in `X-Paper-Api-Converted`,
   doc 14) — headers stay ASCII.
8. **"Data loss" on the client's Mac (2026-12-07)** — it had the staging build
   1.26.x installed, so it showed staging's empty database. Production was
   untouched. Fixed by installing the first production build 1.26.12071543 by
   hand; the data was back at once. Rule above: client Macs get `-production-`
   DMGs only.

## Known limits

- First install on each Mac is by hand, with Open Anyway once. Only an Apple
  Developer ID removes that.
- arm64 only (Xcode 27's lipo breaks universal builds): an Intel Mac cannot
  run these builds.
- One build per server: the server address is built into the app.
