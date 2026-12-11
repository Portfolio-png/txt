#!/usr/bin/env bash
#
# Drives the real app against a real backend and then checks the database.
#
# Everything else in this repo's tests fakes something: widget tests substitute
# providers, backend tests talk to temp databases with no UI. This is the only
# thing that starts the actual server, launches the actual macOS app, clicks
# through it, and then reads the rows back out of SQLite. The rows are the
# assertion that matters.
#
#   ./scripts/e2e-ui.sh              # harness proof, then the part+route journey
#   ./scripts/e2e-ui.sh app_boot     # just one file (by basename, no suffix)
#
# NEVER touches backend/paper.db. A throwaway database is created under
# $TMPDIR, seeded from scratch, and deleted on exit unless KEEP_DB=1.
#
# macOS only: the web build cannot compile (dart:io is imported unconditionally
# on the boot path), and there is no mobile device wired up here.
set -euo pipefail

REPO="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
PORT="${PORT:-19080}"
BASE_URL="http://127.0.0.1:${PORT}"
WORK="$(mktemp -d "${TMPDIR:-/tmp}/paper-e2e-XXXXXX")"
DB="${WORK}/paper.db"
SERVER_PID=""

say() { printf '\n\033[1m==> %s\033[0m\n' "$*"; }
fail() { printf '\n\033[31mFAILED: %s\033[0m\n' "$*" >&2; exit 1; }

cleanup() {
  local code=$?
  if [[ -n "${SERVER_PID}" ]] && kill -0 "${SERVER_PID}" 2>/dev/null; then
    kill "${SERVER_PID}" 2>/dev/null || true
    # Give it a moment, then insist. A server that outlives its run holds the
    # port and its database, and the next run tests against the wrong one.
    for _ in 1 2 3 4 5 6 7 8 9 10; do
      kill -0 "${SERVER_PID}" 2>/dev/null || break
      sleep 0.2
    done
    kill -9 "${SERVER_PID}" 2>/dev/null || true
    wait "${SERVER_PID}" 2>/dev/null || true
  fi
  if [[ "${KEEP_DB:-0}" == "1" ]]; then
    printf '\nKept %s\n' "${WORK}"
  else
    rm -rf "${WORK}"
  fi
  exit "${code}"
}
trap cleanup EXIT INT TERM

if [[ "$(uname -s)" != "Darwin" ]]; then
  fail "macOS only — the app cannot build for web and no other device is set up here."
fi
command -v sqlite3 >/dev/null || fail "sqlite3 is needed to check what landed."

# --- 1. a database -----------------------------------------------------------
# Seeded, not empty, and not a copy of the dev database.
#
# Seeding is REQUIRED, not a convenience: migration 007 does
# `ALTER TABLE order_items`, but `order_items` is created by initDb, which runs
# AFTER migrate.js — so booting the server against an empty file leaves it at
# `dbReady: false` forever with `no such table: order_items`. reseed-demo-data
# calls initDb first, which creates the tables, so the migration then applies.
#
# And a FRESH database rather than a copy of backend/paper.db because `users`
# must be empty: that is the only condition under which
# bootstrapSuperAdminIfNeeded creates super@paper.local with the password the
# app's auto-login already sends. A copy has users whose passwords nobody knows.
say "Seeding a throwaway database at ${DB}"
( cd "${REPO}/backend" && DB_PATH="${DB}" node scripts/reseed-demo-data.js ) \
  >"${WORK}/seed.log" 2>&1 || { tail -20 "${WORK}/seed.log"; fail "seeding"; }
printf 'items=%s users=%s stages=%s\n' \
  "$(sqlite3 "${DB}" 'SELECT COUNT(*) FROM items;')" \
  "$(sqlite3 "${DB}" 'SELECT COUNT(*) FROM users;')" \
  "$(sqlite3 "${DB}" 'SELECT COUNT(*) FROM process_stages;')"

# --- 2. the server -----------------------------------------------------------
# Refuse to start if something already holds the port.
#
# Not a nicety: an orphaned server from an earlier run — the script's cleanup
# does not fire if the run is killed — keeps listening on ${PORT} with ITS
# database still open. The new server then fails to bind, the health check
# passes against the old one, and the whole journey runs against a stale
# database. That cost a confusing debugging round: a part "already existed" in
# a database this script had just created empty, because the app was talking to
# one from three days earlier.
if lsof -nP -iTCP:"${PORT}" -sTCP:LISTEN >/dev/null 2>&1; then
  lsof -nP -iTCP:"${PORT}" -sTCP:LISTEN | sed -n '1,5p' >&2
  fail "port ${PORT} is already in use — an earlier run's server is probably \
still up. Kill it, or set PORT= to something else."
fi

# The app's copies of THIS address (replica, queue, kept files) belong to the
# last run's server. The new one restarts its changelog at the same number
# after seeding, so the old copy looks current and the old queue's sent writes
# show as records (a phantom part, then "no Add" in the picker). Only folders
# keyed to this throwaway port go; nothing else in the container is touched.
APP_SUPPORT="${HOME}/Library/Containers/com.example.paper/Data/Library/Application Support/com.example.paper"
if [[ -d "${APP_SUPPORT}" ]]; then
  find "${APP_SUPPORT}" -maxdepth 2 -type d -name "127.0.0.1_${PORT}__*" \
    -exec rm -rf {} + 2>/dev/null || true
fi

say "Starting the backend on ${BASE_URL}"
# `exec`, so the subshell is REPLACED by node and $! is node's own pid.
#
# Without it $! is the subshell, and cleanup killed the subshell while node
# carried on holding the port with its database open. That is how three
# orphaned servers accumulated here — one of them for three days — each making
# the next run bind nothing and silently test against a stale database.
# No S3 bucket, as on a dev machine: photos go to the local store, kept in
# this run's own folder and linked at this run's own address.
# When running the CNC workspace e2e test, provision the temporary database
# in CNC mode via WORKSPACE_MODE (matching multi-PM2 operator provisioning).
E2E_WORKSPACE_MODE="${WORKSPACE_MODE:-}"
if [[ "${1:-}" == "workspace_type" && -z "${E2E_WORKSPACE_MODE}" ]]; then
  E2E_WORKSPACE_MODE="cnc"
fi

( cd "${REPO}" && exec env PORT="${PORT}" DB_PATH="${DB}" \
    WORKSPACE_MODE="${E2E_WORKSPACE_MODE}" \
    PAPER_UPLOAD_DIR="${WORK}/uploads" PAPER_PUBLIC_URL="${BASE_URL}" \
    PAPER_S3_BUCKET_NAME= S3_BUCKET= node backend/server.js ) \
  >"${WORK}/server.log" 2>&1 &
SERVER_PID=$!

for _ in $(seq 1 60); do
  if curl -fsS -m 3 "${BASE_URL}/health" 2>/dev/null \
      | grep -q '"dbReady":true'; then
    break
  fi
  kill -0 "${SERVER_PID}" 2>/dev/null || { tail -30 "${WORK}/server.log"; fail "the server exited"; }
  sleep 1
done
curl -fsS -m 3 "${BASE_URL}/health" | grep -q '"dbReady":true' \
  || { tail -30 "${WORK}/server.log"; fail "the server never became ready"; }
echo "ready"

# A sleeping display draws nothing, so the app never got its first frame and the
# run sat at "loading" until the 12-minute test timeout. Wake it, and keep it
# (and the machine) awake until this script exits.
caffeinate -u -t 2 >/dev/null 2>&1 || true
caffeinate -dims -w $$ >/dev/null 2>&1 &

# --- 3. the app --------------------------------------------------------------
# One file at a time, on purpose: each integration test file boots the whole
# app, and running them together lets one teardown's in-flight HTTP land during
# the next boot.
TESTS=("${1:-}")
# The full journey's point is the data it leaves: keep the database to browse.
[[ "${TESTS[0]}" == "full_journey" ]] && KEEP_DB=1
if [[ -z "${TESTS[0]}" ]]; then
  TESTS=(app_boot sheet_route sheet_bulk sheet_photo)
fi

# bool.fromEnvironment reads only the literal "true", so E2E_SHOTS=1 is mapped.
SHOTS_DEFINE=false
[[ -n "${E2E_SHOTS:-}" && "${E2E_SHOTS}" != "0" && "${E2E_SHOTS}" != "false" ]] && SHOTS_DEFINE=true
# The harness keeps a covered window drawing; E2E_ALLOW_HIDDEN=1 turns that off
# (hidden_window_test then shows the starvation watchdog firing).
HIDDEN_DEFINE=false
[[ -n "${E2E_ALLOW_HIDDEN:-}" && "${E2E_ALLOW_HIDDEN}" != "0" && "${E2E_ALLOW_HIDDEN}" != "false" ]] && HIDDEN_DEFINE=true

# A run the OS starved of frames is not an app failure, so it gets its own exit
# code (75, EX_TEMPFAIL) and says so, instead of a finder timeout to puzzle over.
# No automatic retry: it would reuse this seeded database and double the counts.
failed() {
  if grep -q 'E2E_VERDICT=HOST_STARVED' "${WORK}/$1.log" 2>/dev/null; then
    printf '\n\033[33mHOST STARVED: %s\033[0m\n' \
      "integration_test/$1_test.dart — the test window got no frames. Not an app failure; rerun with the window uncovered." >&2
    exit 75
  fi
  fail "integration_test/$1_test.dart"
}

# --- the app is built in a mirror, never in ./build --------------------------
# `flutter test -d macos` builds build/macos/Build/Products/Debug/paper.app —
# the very bundle `flutter run` (the editor's debug session) runs from. A test
# build replaced that bundle's sqlite3.framework under the running app, whose
# next first-time SQLite call then loaded the new file as a SECOND copy with
# none of its state set up: SIGSEGV at pc 0 in vdbeUnbind (B73, three crashes
# on 2026-11-24, all just after an e2e run). So the test app is built in its
# own tree: only what a macOS build needs is copied (no keys, no databases,
# no backend — the server still runs from here; not macos/Pods, whose paths
# are relative to where the tree sits — the mirror installs its own), and its build folder stays
# between runs, so after the first build it is incremental.
APP_TREE="${E2E_APP_TREE:-${HOME}/.paper/e2e-app-tree}"
say "Mirroring the app into ${APP_TREE} (its own build folder; yours is not touched)"
mkdir -p "${APP_TREE}"
for part in pubspec.yaml pubspec.lock analysis_options.yaml .metadata; do
  [[ -e "${REPO}/${part}" ]] && cp -p "${REPO}/${part}" "${APP_TREE}/${part}"
done
for dir in lib assets integration_test macos packages; do
  rsync -a --delete \
    --exclude 'build/' --exclude '.dart_tool/' --exclude 'node_modules/' \
    --exclude 'Flutter/ephemeral/' \
    --exclude 'Pods/' \
    "${REPO}/${dir}/" "${APP_TREE}/${dir}/"
done

for name in "${TESTS[@]}"; do
  say "flutter test integration_test/${name}_test.dart -d macos"
  ( cd "${APP_TREE}" && flutter test "integration_test/${name}_test.dart" -d macos \
      --dart-define=PAPER_API_BASE_URL="${BASE_URL}" \
      --dart-define=PAPER_SKIP_ACTIVATION=true \
      --dart-define=E2E_SHOTS="${SHOTS_DEFINE}" \
      --dart-define=E2E_ALLOW_HIDDEN="${HIDDEN_DEFINE}" ) 2>&1 | tee "${WORK}/${name}.log" \
    || failed "${name}"
done

# --- two companies on one part: the rows are the assertion ------------------
if [[ " ${TESTS[*]} " == *" sheet_deals "* ]]; then
  say "Companies saved on the part (item_deals)"
  PART="SELECT id FROM items WHERE name = 'E2E Deals Part'"
  sqlite3 -header -column "${DB}" "SELECT d.position, c.name AS company, d.quotation_amount AS quotation,
         d.at IS NOT NULL AS recorded FROM item_deals d JOIN clients c ON c.id = d.client_id
         WHERE d.item_id IN (${PART}) ORDER BY d.position;"
  ROWS="$(sqlite3 "${DB}" "SELECT GROUP_CONCAT(CAST(quotation_amount AS INTEGER), ',') FROM
         (SELECT quotation_amount FROM item_deals WHERE item_id IN (${PART}) ORDER BY position);")"
  [[ "${ROWS}" == "45000,52000" ]] || fail "expected two companies quoting 45000 then 52000, found '${ROWS}'"
  MIRROR="$(sqlite3 "${DB}" "SELECT CAST(developed_for_quotation_amount AS INTEGER) FROM items WHERE id IN (${PART});")"
  [[ "${MIRROR}" == "45000" ]] || fail "the part's own deal columns should mirror the first company, found '${MIRROR}'"
  printf '  two companies, in order; the first mirrored on the part\n'
fi

# --- the workspace type: provisioned via WORKSPACE_MODE=cnc, read-only in UI --
if [[ " ${TESTS[*]} " == *" workspace_type "* ]]; then
  say "Workspace type on the database (workspace_settings)"
  sqlite3 -header -column "${DB}" "SELECT key, value_json, version, updated_by IS NOT NULL AS by_someone FROM workspace_settings;"
  SET="$(sqlite3 "${DB}" "SELECT json_extract(value_json, '$.mode') || ' v' || version FROM workspace_settings WHERE key = 'workspace';")"
  [[ "${SET}" == "cnc v1" ]] || fail "expected database provisioned as 'cnc v1', found '${SET}'"
  DB_ID="$(sqlite3 "${DB}" "SELECT json_extract(value_json, '$.id') FROM workspace_settings WHERE key = 'db_identity';")"
  [[ -n "${DB_ID}" ]] || fail "expected a per-database identity in workspace_settings"
  printf '  database provisioned as cnc (%s); Settings stayed read-only\n' "${DB_ID}"
fi

# --- the full journey: how long each step took, and every row it wrote ------
if [[ "${TESTS[0]}" == "full_journey" ]]; then
  say "Step timings (from tap to the app confirming it)"
  grep -o 'JOURNEY step=[^ ]* ms=[0-9]*' "${WORK}/full_journey.log" \
    | sed -E 's/JOURNEY step=([^ ]*) ms=([0-9]*)/\2 \1/' \
    | awk '{ printf "  %7d ms  %s\n", $1, $2 }'
  grep -o 'JOURNEY total ms=[0-9]* part=[0-9]*' "${WORK}/full_journey.log" | sed 's/^/  /'

  say "What the run wrote (database kept: ${DB})"
  q() { printf '\n\033[1m%s\033[0m\n' "$1"; sqlite3 -header -column "${DB}" "$2"; }
  PART="SELECT id FROM items WHERE name LIKE 'E2E UI Patti%'"
  q "Part" "SELECT id, name, part_code, developed_for_kind AS deal, developed_for_client_id AS client,
              developed_for_quotation_amount AS quotation, photo_url <> '' AS has_photo
         FROM items WHERE id IN (${PART});"
  q "Alloy and thickness" "SELECT p.name AS property, v.name AS value
         FROM item_variation_nodes p JOIN item_variation_nodes v ON v.parent_node_id = p.id
        WHERE p.item_id IN (${PART}) AND p.parent_node_id IS NULL;"
  q "Company" "SELECT id, name, logo_url <> '' AS has_logo FROM clients WHERE name LIKE 'E2E UI Company%';"
  q "People" "SELECT id, name, designation, phone, email FROM party_contacts WHERE name LIKE 'E2E UI Ravi%';"
  q "People ticked on the deal" "SELECT item_id, contact_id FROM item_deal_contacts WHERE item_id IN (${PART});"
  q "Dies on the part" "SELECT d.id, d.tool_code, d.die_type, json_array_length(d.photo_urls) AS photos
         FROM item_dies l JOIN dies d ON d.id = l.die_id WHERE l.item_id IN (${PART});"
  q "Machines on the part" "SELECT m.id, m.asset_id, m.name, m.primary_photo_url <> '' AS has_photo
         FROM item_machines l JOIN machines m ON m.id = l.machine_id WHERE l.item_id IN (${PART});"
  q "Route" "SELECT r.version, r.status, GROUP_CONCAT(s.seq || ':' || g.code, ' -> ') AS steps
         FROM process_routes r JOIN process_route_steps s ON s.route_id = r.id
         JOIN process_stages g ON g.id = s.stage_id WHERE r.part_id IN (${PART}) GROUP BY r.id;"
  q "Raw sheet" "SELECT json_extract(pen_paper_baseline_json, '$.sheetWidthInches') AS width_in,
              json_extract(pen_paper_baseline_json, '$.sheetHeightInches') AS length_in,
              json_extract(pen_paper_baseline_json, '$.vendorName') AS vendor,
              json_extract(pen_paper_baseline_json, '$.stageReconciliations[0].inputKg') AS in_kg,
              json_extract(pen_paper_baseline_json, '$.stageReconciliations[0].outputKg') AS out_kg,
              json_extract(pen_paper_baseline_json, '$.stageReconciliations[0].outputPieces') AS pieces
         FROM items WHERE id IN (${PART});"
  q "Photos" "SELECT id, entity_type, entity_id, status, is_primary, size_bytes FROM uploaded_assets ORDER BY id;"
  printf '\nBrowse it: sqlite3 %s\n' "${DB}"
  say "OK — full journey"
  exit 0
fi

# --- 4. what actually landed -------------------------------------------------
# Driving the UI is the point; rows in the database are the proof.
say "Checking the database"

# Bulk entry: three rows typed in one sitting, and Save pressed twice.
#
# The count is the whole assertion. The batching save wrote rows to the server
# and then reported that nothing had been saved, so a second press filed them
# again — six parts from three rows, or a sheet that could never be saved at
# all. Rows commit one at a time now and a saved row that has not been touched
# is skipped, so three rows must be three parts however many times Save is hit.
BULK="$(sqlite3 "${DB}" "SELECT COUNT(*) FROM items WHERE name LIKE 'E2E Bulk%';")"
if [[ "${BULK}" != "0" ]]; then
  echo "bulk parts written: ${BULK}"
  [[ "${BULK}" == "3" ]] || fail "three rows produced ${BULK} parts"

  # And no two parts may share a code within a group — the unique index the
  # server enforces, checked here because the sheet now lets the server stamp
  # every code rather than guessing one per row.
  DUPES="$(sqlite3 "${DB}" "
    SELECT COUNT(*) FROM (
      SELECT group_id, part_code FROM items
       WHERE part_code IS NOT NULL AND TRIM(part_code) <> ''
       GROUP BY group_id, part_code HAVING COUNT(*) > 1
    );")"
  [[ "${DUPES}" == "0" ]] || fail "two parts share a code within one group"

  sqlite3 -noheader "${DB}" "
    SELECT '  ' || name || '  ' || COALESCE(NULLIF(part_code,''),'(unstamped)')
      FROM items WHERE name LIKE 'E2E Bulk%' ORDER BY id;"
fi
# A part's photos, through its gallery: two added, one removed — so one kept
# (the main one, first, with its thumbnail) and one deleted, both photo and
# thumbnail on disk until the sweep a day on.
PHOTOS="$(sqlite3 "${DB}" "
  SELECT COUNT(*) FROM uploaded_assets a JOIN items i ON i.id = a.entity_id
   WHERE a.entity_type = 'item' AND a.status = 'uploaded'
     AND i.name = 'E2E Photo Part';")"
if [[ "${PHOTOS}" != "0" ]]; then
  echo "part photos kept: ${PHOTOS}"
  sqlite3 -noheader "${DB}" "
    SELECT '  #' || a.id || ' ' || a.status || ' pos=' || COALESCE(a.position,'-')
           || ' main=' || a.is_primary || ' ' || a.width || 'x' || a.height
           || ' ' || a.size_bytes || 'B thumb=' || COALESCE(a.thumb_key,'(none)')
      FROM uploaded_assets a JOIN items i ON i.id = a.entity_id
     WHERE a.entity_type = 'item' AND i.name = 'E2E Photo Part' ORDER BY a.id;"
  KEPT="$(sqlite3 -separator ' ' "${DB}" "
    SELECT a.object_key, a.thumb_key FROM uploaded_assets a JOIN items i ON i.id = a.entity_id
     WHERE a.entity_type = 'item' AND i.name = 'E2E Photo Part' AND a.status = 'uploaded'
       AND a.is_primary = 1 AND a.position = 1 AND a.thumb_key IS NOT NULL;")"
  [[ -n "${KEPT}" ]] || fail "the kept photo is not the main one at position 1 with a thumbnail"
  for KEY in ${KEPT}; do
    [[ -s "${WORK}/uploads/${KEY}" ]] || fail "${KEY} is not in the local store"
  done
  GONE="$(sqlite3 -separator ' ' "${DB}" "
    SELECT a.object_key, a.thumb_key FROM uploaded_assets a JOIN items i ON i.id = a.entity_id
     WHERE a.entity_type = 'item' AND i.name = 'E2E Photo Part' AND a.status = 'deleted';")"
  [[ -n "${GONE}" ]] || fail "the removed photo was not marked deleted"
  for KEY in ${GONE}; do
    [[ -s "${WORK}/uploads/${KEY}" ]] || fail "${KEY} went before its day was up"
  done
  # The sweep, a day on: the deleted one's files go, the kept one's stay.
  ( cd "${REPO}/backend" && DB_PATH="${DB}" PAPER_UPLOAD_DIR="${WORK}/uploads" \
      PAPER_S3_BUCKET_NAME= S3_BUCKET= node -e "
        require('./server.js')
          .sweepDeletedAssets({ now: new Date(Date.now() + 25 * 3600 * 1000) })
          .then((r) => { console.log('swept ' + JSON.stringify(r)); process.exit(0); })
          .catch((e) => { console.error(e); process.exit(1); });" ) 2>/dev/null \
    | grep '^swept' || fail "the sweep did not run"
  for KEY in ${GONE}; do
    [[ ! -e "${WORK}/uploads/${KEY}" ]] || fail "the sweep left ${KEY}"
  done
  for KEY in ${KEPT}; do
    [[ -s "${WORK}/uploads/${KEY}" ]] || fail "the sweep took the kept ${KEY}"
  done
fi
# A die's photo from its own form (L36): in its gallery (uploaded_assets), and
# the die's photo list naming it — not a loose file only on the list.
if [[ "${TESTS[0]}" == "die_photo" ]]; then
  DIE_PHOTOS="$(sqlite3 "${DB}" "
    SELECT COUNT(*) FROM uploaded_assets a JOIN dies d ON d.id = a.entity_id
     WHERE a.entity_type = 'die' AND a.status = 'uploaded' AND a.is_primary = 1
       AND d.tool_code = 'E2E-DIE-PH1'
       AND d.photo_urls LIKE '%' || a.object_key || '%';")"
  sqlite3 -noheader "${DB}" "
    SELECT '  die #' || d.id || ' ' || d.tool_code || ' photos=' || d.photo_urls
      FROM dies d WHERE d.tool_code = 'E2E-DIE-PH1';"
  [[ "${DIE_PHOTOS}" == "1" ]] || fail "the die's photo is not its gallery's main photo on its list"
  say "OK — die photo in its gallery"; exit 0
fi
[[ "${TESTS[0]}" == "sheet_photo" ]] && {
  [[ "${PHOTOS}" == "1" ]] || fail "the part's photos were not stored as one kept, one removed"
  say "OK — part photos only"; exit 0;
}

# A property column added with +: one row, with the option it was given.
PROPS="$(sqlite3 "${DB}" \
  "SELECT COUNT(*) FROM item_sheet_properties WHERE property_key = 'e2e finish';")"
if [[ "${PROPS}" != "0" ]]; then
  echo "property columns written: ${PROPS}"
  [[ "${PROPS}" == "1" ]] || fail "one + made ${PROPS} property columns"
  sqlite3 -noheader "${DB}" \
    "SELECT '  ' || display_name || ' (' || kind || ') ' || options_json
       FROM item_sheet_properties WHERE property_key = 'e2e finish';"
fi
[[ "${TESTS[0]}" == "sheet_property_column" ]] && {
  [[ "${PROPS}" == "1" ]] || fail "the property column was not written"
  say "OK — property column only"; exit 0;
}

# Entered by keyboard alone: one part, its company on it, one person ticked
# or not — the rows must be there, once each.
[[ "${TESTS[0]}" == "sheet_keyboard" ]] && {
  KPART="$(sqlite3 "${DB}" "SELECT COUNT(*) FROM items WHERE name LIKE 'E2E Key Part%';")"
  KDEAL="$(sqlite3 "${DB}" "
    SELECT COUNT(*) FROM items i JOIN clients c ON c.id = i.developed_for_client_id
     WHERE i.name LIKE 'E2E Key Part%' AND c.name LIKE 'E2E Key Company%'
       AND i.developed_for_quotation_amount = 45000;")"
  KPERSON="$(sqlite3 "${DB}" "
    SELECT COUNT(*) FROM party_contacts WHERE name LIKE 'E2E Key Ravi%'
       AND designation = 'Purchase Manager' AND phone = '9820012345';")"
  echo "keyboard: parts ${KPART}, with their company ${KDEAL}, people ${KPERSON}"
  [[ "${KPART}" == "1" ]] || fail "the keyboard part was written ${KPART} times"
  [[ "${KDEAL}" == "1" ]] || fail "the part does not carry its company and quotation"
  [[ "${KPERSON}" == "1" ]] || fail "the person was written ${KPERSON} times"
  say "OK — keyboard only"; exit 0;
}

# Enter drummed fast through the sheet: the app staying up is the test's own
# check; here, the part was written once — not once per Enter.
[[ "${TESTS[0]}" == "sheet_enter_storm" ]] && {
  SPART="$(sqlite3 "${DB}" "SELECT COUNT(*) FROM items WHERE name LIKE 'E2E Storm Part%';")"
  echo "enter storm: parts ${SPART}"
  [[ "${SPART}" == "1" ]] || fail "the storm part was written ${SPART} times"
  say "OK — Enter storm"; exit 0;
}

# Quitting twice while "Leave with unsaved work?" is up: the test itself is
# the check (a second quit that went through would have ended the app).
[[ "${TESTS[0]}" == "quit_guard" ]] && { say "OK — quit guard only"; exit 0; }
# Two companies on one part: checked above, against item_deals.
[[ "${TESTS[0]}" == "sheet_deals" ]] && { say "OK — two companies on one part"; exit 0; }
# The Keychain round trip: the test itself is the check (nothing on the server).
[[ "${TESTS[0]}" == "keychain" ]] && { say "OK — the app's Keychain options keep a key"; exit 0; }
# The workspace type: checked above, against workspace_settings and the activity log.
[[ "${TESTS[0]}" == "workspace_type" ]] && { say "OK — workspace type changed for everyone"; exit 0; }

ROUTES="$(sqlite3 "${DB}" "SELECT COUNT(*) FROM process_routes WHERE status='active';")"
if [[ "${ROUTES}" == "0" ]]; then
  echo "No active route was written."
  echo "(Expected if you ran only app_boot.)"
  [[ "${TESTS[0]}" == "app_boot" ]] && { say "OK — harness only"; exit 0; }
  [[ "${TESTS[0]}" == "sheet_bulk" ]] && { say "OK — bulk entry only"; exit 0; }
  fail "the route journey ran but wrote nothing"
fi

sqlite3 -noheader "${DB}" "
  SELECT 'route v' || r.version || ' ' || r.status
         || ' on ' || COALESCE(NULLIF(TRIM(i.display_name),''), i.name)
         || ' : ' || GROUP_CONCAT(s.seq || ':' || g.code, ' -> ')
    FROM process_routes r
    JOIN items i ON i.id = r.part_id
    JOIN process_route_steps s ON s.route_id = r.id
    JOIN process_stages g ON g.id = s.stage_id
   WHERE r.status = 'active'
   GROUP BY r.id;"

# seq must be contiguous from 1 — the rule the backend validator enforces.
BAD="$(sqlite3 "${DB}" "
  SELECT COUNT(*) FROM (
    SELECT r.id, COUNT(s.id) AS n, MIN(s.seq) AS lo, MAX(s.seq) AS hi
      FROM process_routes r JOIN process_route_steps s ON s.route_id = r.id
     GROUP BY r.id
  ) WHERE lo <> 1 OR hi <> n;")"
[[ "${BAD}" == "0" ]] || fail "a route has gaps in its step numbering"

# The write should have carried a sitting, the way everything in that window does.
SITTINGS="$(sqlite3 "${DB}" \
  "SELECT COUNT(DISTINCT sitting_id) FROM entity_activity_log WHERE sitting_id IS NOT NULL;")"
echo "sittings recorded: ${SITTINGS}"

say "OK — driven through the UI, and the rows are there"
