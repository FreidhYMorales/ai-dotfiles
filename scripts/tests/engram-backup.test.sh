#!/usr/bin/env bash
# Tests for bin/engram-backup. Run: bash scripts/tests/engram-backup.test.sh
# Uses real restic and sqlite3 against throwaway repositories.
set -u

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
SCRIPT="$ROOT/bin/engram-backup"
failures=0

for tool in restic sqlite3; do
  if ! command -v "$tool" >/dev/null 2>&1; then
    echo "SKIP  $tool not installed; engram-backup tests not run"
    exit 0
  fi
done

TMP_ROOT=$(mktemp -d)
trap 'rm -rf "$TMP_ROOT"' EXIT
# Isolate git from the user's config and global hooks (core.hooksPath).
: >"$TMP_ROOT/gitconfig"
export GIT_CONFIG_GLOBAL="$TMP_ROOT/gitconfig" GIT_CONFIG_NOSYSTEM=1

# sandbox NAME [REPO...]: HOME with an engram DB and a config listing REPOs
# (default: two local repos). Prints the HOME.
sandbox() {
  local home="$TMP_ROOT/$1" repos
  shift
  repos=${*:-"$home/repo-a $home/repo-b"}
  mkdir -p "$home/.engram" "$home/.config/restic" "$home/tmp"
  sqlite3 "$home/.engram/engram.db" \
    "CREATE TABLE observations(id INTEGER PRIMARY KEY, title TEXT, content TEXT, topic_key TEXT, normalized_hash TEXT,
       sync_id TEXT, embedding BLOB, embedding_model TEXT);
     CREATE TABLE user_prompts(id INTEGER PRIMARY KEY, content TEXT);
     INSERT INTO observations(title) VALUES ('kept');"
  printf '{"mode":"x"}\n' >"$home/.engram/protocol-mode.json"
  printf 'ENGRAM_BACKUP_REPOS="%s"\n' "$repos" >"$home/.config/restic/engram.env"
  printf '%s\n' "$home"
}

# backup HOME [ARGS...]: run engram-backup in the sandbox; output in $LAST_OUTPUT.
LAST_OUTPUT=""
LAST_EXIT=0
EXTRA_ENV=() # extra NAME=VALUE pairs for the next runs
backup() {
  local home=$1
  shift
  LAST_OUTPUT=$(env -u RESTIC_REPOSITORY -u RESTIC_PASSWORD -u RESTIC_PASSWORD_FILE \
    -u ENGRAM_BACKUP_REPOS -u XDG_CONFIG_HOME -u XDG_CACHE_HOME -u XDG_STATE_HOME \
    -u GITLEAKS_CONFIG -u GITLEAKS_CONFIG_TOML TMPDIR="$home/tmp" "${EXTRA_ENV[@]}" \
    ENGRAM_BACKUP_ALLOW_RUNNING=1 HOME="$home" ENGRAM_DATA_DIR="$home/.engram" RESTIC_CACHE_DIR="$home/.cache/restic" \
    bash "$SCRIPT" "$@" 2>&1)
  LAST_EXIT=$?
}

# snapshots HOME REPO: number of snapshots in REPO.
snapshots() {
  RESTIC_PASSWORD_FILE="$1/.config/restic/engram.pass" RESTIC_CACHE_DIR="$1/.cache/restic" \
    restic -r "$2" snapshots --json 2>/dev/null | jq 'length'
}

# assert LABEL CONDITION...: run a test command and record PASS/FAIL.
assert() {
  local label=$1
  shift
  if "$@"; then
    printf 'PASS  %s\n' "$label"
  else
    printf 'FAIL  %s\n' "$label"
    failures=$((failures + 1))
  fi
}

says() { [[ $LAST_OUTPUT == *"$1"* ]]; }
silent_on() { [[ $LAST_OUTPUT != *"$1"* ]]; }
json_ok() { jq -e "$2" "$1" >/dev/null 2>&1; }
same() { [[ $1 == "$2" ]]; }

echo "== init =="

home=$(sandbox init)
backup "$home" --init
assert 'init succeeds' test "$LAST_EXIT" -eq 0
assert 'init creates the password file' test -s "$home/.config/restic/engram.pass"
assert 'password file is private' same "$(stat -c %a "$home/.config/restic/engram.pass")" 600
assert 'init creates both repositories' test -f "$home/repo-a/config" -a -f "$home/repo-b/config"
assert 'init tells the user to save the password' says 'password manager'
password=$(<"$home/.config/restic/engram.pass")
backup "$home" --init
assert 'second init succeeds' test "$LAST_EXIT" -eq 0
assert 'second init keeps the password' same "$(<"$home/.config/restic/engram.pass")" "$password"

# restic init costs ~3 s per repository (key derivation), so the cases below
# reuse these two empty, initialized repositories instead of creating new ones.
template=$home

# ready NAME: a sandbox holding copies of the template's repositories and password.
ready() {
  local home
  home=$(sandbox "$1")
  cp -a "$template/repo-a" "$template/repo-b" "$home/"
  cp -a "$template/.config/restic/engram.pass" "$home/.config/restic/"
  printf '%s\n' "$home"
}

echo "== backup =="

home=$(ready run)
backup "$home"
assert 'backup succeeds' test "$LAST_EXIT" -eq 0
assert 'first repository has a snapshot' same "$(snapshots "$home" "$home/repo-a")" 1
assert 'second repository has a snapshot' same "$(snapshots "$home" "$home/repo-b")" 1
backup "$home"
assert 'unchanged database adds no snapshot' same "$(snapshots "$home" "$home/repo-a")" 1
sqlite3 "$home/.engram/engram.db" "INSERT INTO observations(title) VALUES ('new');"
backup "$home"
assert 'changed database adds a snapshot' same "$(snapshots "$home" "$home/repo-a")" 2
status_file="$home/.local/state/engram-backup/backup.json"
assert 'a successful backup records its status' json_ok "$status_file" '.ok == true and .mode == "backup" and (.failed | length) == 0'
assert 'the status records when it ran' json_ok "$status_file" '(.time | fromdateiso8601) > (now - 300)'

echo "== verify =="

backup "$home" --verify
assert 'verify succeeds' test "$LAST_EXIT" -eq 0
assert 'verify checks database integrity' says 'integrity ok'
assert 'verify reads the restored data' says '2 observation'
assert 'verify records its own status' \
  json_ok "$home/.local/state/engram-backup/verify.json" '.ok == true and .mode == "verify"'

echo "== restore =="

# A new machine: the same repos and password, but no engram data at all.
fresh=$(ready restore-fresh)
backup "$home" --init
rm -rf "$fresh/repo-a" "$fresh/repo-b"
cp -a "$home/repo-a" "$home/repo-b" "$fresh/"
cp -a "$home/.config/restic/engram.pass" "$fresh/.config/restic/"
rm -rf "$fresh/.engram"
backup "$fresh" --restore
assert 'restore on a new machine succeeds' test "$LAST_EXIT" -eq 0
assert 'restore brings the database back' \
  test "$(sqlite3 "$fresh/.engram/engram.db" 'SELECT count(*) FROM observations' 2>/dev/null)" == 2
assert 'restore brings protocol-mode.json back' test -f "$fresh/.engram/protocol-mode.json"
assert 'restore reports where it came from' says 'restored'

echo "existing" >"$fresh/.engram/marker"
sqlite3 "$fresh/.engram/engram.db" "INSERT INTO observations(title) VALUES ('local only');"
backup "$fresh" --restore
assert 'restore refuses to overwrite existing data' test "$LAST_EXIT" -ne 0
assert 'the refusal points to --force' says '--force'
assert 'refused restore leaves the data alone' \
  test "$(sqlite3 "$fresh/.engram/engram.db" 'SELECT count(*) FROM observations')" == 3

backup "$fresh" --restore --force
assert 'forced restore succeeds' test "$LAST_EXIT" -eq 0
assert 'forced restore replaces the database' \
  test "$(sqlite3 "$fresh/.engram/engram.db" 'SELECT count(*) FROM observations')" == 2
assert 'forced restore keeps the old data aside' test -n "$(compgen -G "$fresh/.engram.before-restore-*")"

# A running engram (stub pgrep) must block a restore.
mkdir -p "$TMP_ROOT/running-bin"
printf '#!/usr/bin/env bash\nexit 0\n' >"$TMP_ROOT/running-bin/pgrep"
chmod +x "$TMP_ROOT/running-bin/pgrep"
rm -rf "$fresh/.engram"
LAST_OUTPUT=$(env -u XDG_CONFIG_HOME -u XDG_CACHE_HOME -u XDG_STATE_HOME PATH="$TMP_ROOT/running-bin:$PATH" \
  HOME="$fresh" ENGRAM_DATA_DIR="$fresh/.engram" RESTIC_CACHE_DIR="$fresh/.cache/restic" \
  bash "$SCRIPT" --restore 2>&1)
LAST_EXIT=$?
assert 'restore refuses while engram is running' test "$LAST_EXIT" -ne 0
assert 'the refusal says to close Claude Code' says 'close every Claude Code session'
assert 'nothing is restored while engram runs' test ! -e "$fresh/.engram/engram.db"

echo "== the assistant's store =="

# assistant_store HOME TITLE: the npu-assistant's own engram store, with one observation.
assistant_store() {
  local dir="$1/.local/share/npu-assistant/engram"
  mkdir -p "$dir"
  sqlite3 "$dir/engram.db" \
    "CREATE TABLE observations(id INTEGER PRIMARY KEY, title TEXT, content TEXT);
     INSERT INTO observations(title) VALUES ('$2');"
}
# snapshot_db HOME REL: titles in the latest snapshot's database at REL (under the staging dir).
snapshot_db() {
  rm -rf "$1/restored"
  RESTIC_PASSWORD_FILE="$1/.config/restic/engram.pass" RESTIC_CACHE_DIR="$1/.cache/restic" \
    restic -r "$1/repo-a" restore latest --target "$1/restored" --quiet >/dev/null 2>&1
  sqlite3 "$1/restored$1/.cache/engram-backup/snapshot/$2" 'SELECT title FROM observations ORDER BY id' 2>/dev/null
}

home=$(ready assistant)
assistant_store "$home" 'prefers short answers'
backup "$home"
assert 'a backup with the assistant store succeeds' test "$LAST_EXIT" -eq 0
assert 'the snapshot holds the agents store' same "$(snapshot_db "$home" engram.db)" kept
assert 'the snapshot holds the assistant store in its own folder' \
  same "$(snapshot_db "$home" npu-assistant/engram.db)" 'prefers short answers'
home=$(ready assistant-change)
assistant_store "$home" 'first memory'
backup "$home"
backup "$home"
assert 'an unchanged assistant store adds no snapshot' same "$(snapshots "$home" "$home/repo-a")" 1
sqlite3 "$home/.local/share/npu-assistant/engram/engram.db" "INSERT INTO observations(title) VALUES ('second memory');"
backup "$home"
assert 'a change only in the assistant store adds a snapshot' same "$(snapshots "$home" "$home/repo-a")" 2
home=$(ready no-assistant)
backup "$home"
assert 'without the assistant store the backup still succeeds' test "$LAST_EXIT" -eq 0
assert 'without the assistant store the snapshot holds only the agents store' \
  same "$(snapshot_db "$home" engram.db)/$(cd "$home/restored$home/.cache/engram-backup/snapshot" && echo *)" \
  "kept/engram.db protocol-mode.json"

# titles DB: the titles in DB, oldest first.
titles() { sqlite3 "$1" 'SELECT title FROM observations ORDER BY id' 2>/dev/null; }
# fresh_from NAME HOME: a new machine holding HOME's repos and password, with no engram data.
fresh_from() {
  local fresh
  fresh=$(sandbox "$1")
  cp -a "$2/repo-a" "$2/repo-b" "$fresh/"
  cp -a "$2/.config/restic/engram.pass" "$fresh/.config/restic/"
  rm -rf "$fresh/.engram"
  printf '%s\n' "$fresh"
}

home=$(ready assistant-restore)
assistant_store "$home" 'prefers short answers'
backup "$home"
fresh=$(fresh_from assistant-restore-fresh "$home")
backup "$fresh" --restore
assert 'restore with the assistant store succeeds' test "$LAST_EXIT" -eq 0
assert 'restore puts the agents store back in ~/.engram' same "$(titles "$fresh/.engram/engram.db")" kept
assert 'restore puts the assistant store back in its own dir' \
  same "$(titles "$fresh/.local/share/npu-assistant/engram/engram.db")" 'prefers short answers'
assert 'the assistant store is not left inside ~/.engram' test ! -e "$fresh/.engram/npu-assistant"

fresh=$(fresh_from assistant-exists "$home")
assistant_store "$fresh" 'local only'
backup "$fresh" --restore
assert 'restore refuses to overwrite an existing assistant store' test "$LAST_EXIT" -ne 0
assert 'that refusal points to --force' says '--force'
assert 'the refused restore leaves the assistant store alone' \
  same "$(titles "$fresh/.local/share/npu-assistant/engram/engram.db")" 'local only'
backup "$fresh" --restore --force
assert 'forced restore over an assistant store succeeds' test "$LAST_EXIT" -eq 0
assert 'forced restore replaces the assistant store' \
  same "$(titles "$fresh/.local/share/npu-assistant/engram/engram.db")" 'prefers short answers'
assert 'forced restore keeps the old assistant store aside' \
  same "$(titles "$(compgen -G "$fresh/.local/share/npu-assistant/engram.before-restore-*")/engram.db")" 'local only'

# Whatever order the snapshot's files are listed in, the agents' db goes to ~/.engram
# and never the assistant's: a find wrapper on PATH fixes the listing order (story 51).
for order in assistant-first agents-first; do
  mkdir -p "$TMP_ROOT/find-$order"
  sort_flag=$([[ $order == assistant-first ]] && echo -r || echo)
  printf '#!/usr/bin/env bash\n%s "$@" | sort %s\n' "$(command -v find)" "$sort_flag" \
    >"$TMP_ROOT/find-$order/find"
  chmod +x "$TMP_ROOT/find-$order/find"
  fresh=$(fresh_from "assistant-$order" "$home")
  EXTRA_ENV=(PATH="$TMP_ROOT/find-$order:$PATH")
  backup "$fresh" --restore
  EXTRA_ENV=()
  assert "restore listed $order succeeds" test "$LAST_EXIT" -eq 0
  assert "restore listed $order puts the agents store in ~/.engram" \
    same "$(titles "$fresh/.engram/engram.db")" kept
  assert "restore listed $order puts the assistant store in its own dir" \
    same "$(titles "$fresh/.local/share/npu-assistant/engram/engram.db")" 'prefers short answers'
done

home=$(ready assistant-verify)
assistant_store "$home" 'first memory'
sqlite3 "$home/.local/share/npu-assistant/engram/engram.db" "INSERT INTO observations(title) VALUES ('second memory');"
backup "$home"
backup "$home" --verify
assert 'verify with the assistant store succeeds' test "$LAST_EXIT" -eq 0
assert 'verify reads the agents store' says "verified: $home/repo-a (integrity ok, 1 observation(s)"
assert 'verify checks the assistant store too' says "the assistant's store: integrity ok, 2 observation(s)"

home=$(ready old-snapshot)
backup "$home"
backup "$home" --verify
assert 'verify of a snapshot without the assistant store does not mention it' silent_on "assistant"
fresh=$(fresh_from old-snapshot-fresh "$home")
backup "$fresh" --restore
assert 'a snapshot without the assistant store restores' test "$LAST_EXIT" -eq 0
assert 'it brings the agents store back' same "$(titles "$fresh/.engram/engram.db")" kept
assert 'it creates nothing for the assistant' test ! -e "$fresh/.local/share/npu-assistant"

echo "== one run at a time =="

# Timers that fire together (e.g. both missed while the laptop was off) must
# not collide on restic's exclusive lock: a second run waits for the first.
home=$(ready serial)
lock="$home/.local/state/engram-backup/run.lock"
mkdir -p "${lock%/*}"
flock "$lock" sleep 2 &
holder=$!
sleep 0.3
backup "$home"
wait "$holder"
assert 'a run waits for the one holding the lock' test "$LAST_EXIT" -eq 0
assert 'the waiting run still backs up' says 'backed up'
flock "$lock" sleep 3 &
holder=$!
sleep 0.3
EXTRA_ENV=(ENGRAM_BACKUP_LOCK_WAIT=1)
backup "$home"
EXTRA_ENV=()
wait "$holder"
assert 'a run gives up after ENGRAM_BACKUP_LOCK_WAIT' test "$LAST_EXIT" -ne 0
assert 'giving up says another run is active' says 'another engram-backup run is still active'

echo "== failures =="

home=$(ready partial)
printf 'ENGRAM_BACKUP_REPOS="%s %s"\n' "$home/repo-a" "$home/missing-repo" \
  >"$home/.config/restic/engram.env"
backup "$home"
assert 'a failing repository fails the run' test "$LAST_EXIT" -ne 0
assert 'the failing repository is named' says 'missing-repo'
assert 'the healthy repository is still backed up' same "$(snapshots "$home" "$home/repo-a")" 1
assert 'a failed backup records the failing repository' \
  json_ok "$home/.local/state/engram-backup/backup.json" '.ok == false and (.failed | any(test("missing-repo")))'

home=$(sandbox nodb)
rm "$home/.engram/engram.db"
backup "$home"
assert 'missing database fails' test "$LAST_EXIT" -ne 0
assert 'missing database is reported' says 'engram.db not found'
assert 'missing database is recorded as a failure' \
  json_ok "$home/.local/state/engram-backup/backup.json" '.ok == false and (.failed | any(test("engram.db")))'

home=$(sandbox noconfig)
rm "$home/.config/restic/engram.env"
backup "$home"
assert 'missing config fails' test "$LAST_EXIT" -ne 0
assert 'missing config explains the fix' says 'engram.env'

echo "== init an off-site git repo =="

home=$(sandbox init-offsite)
cp -a "$template/.config/restic/engram.pass" "$home/.config/restic/"
git init -q --bare "$home/remote.git"
git clone -q "$home/remote.git" "$home/clone" 2>/dev/null
printf 'ENGRAM_BACKUP_REPOS="%s"\n' "$home/clone" >"$home/.config/restic/engram.env"
backup "$home" --init
assert 'init of an empty clone succeeds' test "$LAST_EXIT" -eq 0
assert 'init creates the restic repo in the clone' test -f "$home/clone/config"
assert 'init ignores restic locks' rg -qx 'locks/' "$home/clone/.gitignore"
assert 'init commits the new repo' \
  same "$(git --git-dir="$home/remote.git" log --format=%s --all 2>/dev/null)" 'init restic repository'
assert 'init pushes to the remote' \
  same "$(git --git-dir="$home/remote.git" ls-tree --name-only -r HEAD 2>/dev/null | rg -c '^(config|\.gitignore|keys/)')" 3
backup "$home" --init
assert 'second init of the clone succeeds' test "$LAST_EXIT" -eq 0
assert 'second init makes no commit' same "$(git -C "$home/clone" rev-list --count HEAD)" 1

echo "== secret scan =="

# A realistic fake GitHub token, built at runtime so this file holds no literal secret.
SECRET="ghp_$(printf 'Zq8rT2vKx9LmN4bW7cYd1PfHs6Ja3EgU0iRo')"
# leak HOME: store SECRET in a new observation.
leak() { sqlite3 "$1/.engram/engram.db" "INSERT INTO observations(title) VALUES ('token $SECRET');"; }
no_secret() { [[ $LAST_OUTPUT != *"$SECRET"* ]]; }
tmp_empty() { [[ -z $(compgen -G "$1/tmp/*") ]]; }

if command -v gitleaks >/dev/null 2>&1; then
  home=$(sandbox scan)
  backup "$home" --scan
  assert 'scan of a clean database succeeds' test "$LAST_EXIT" -eq 0
  assert 'clean scan records its status' \
    json_ok "$home/.local/state/engram-backup/scan.json" '.mode == "scan" and .ok == true and .findings == 0'
  assert 'clean scan removes its temp dump' tmp_empty "$home"
  leak "$home"
  backup "$home" --scan
  assert 'scan with a secret fails' test "$LAST_EXIT" -eq 1
  assert 'scan records the findings' \
    json_ok "$home/.local/state/engram-backup/scan.json" '.ok == false and .findings == 1 and (.time | fromdateiso8601) > (now - 300)'
  assert 'scan names the rule' says 'github-pat'
  assert 'scan points to the observation' says 'observations id=2'
  assert 'scan never prints the secret' no_secret
  assert 'scan with findings removes its temp dump' tmp_empty "$home"
  ENGRAM_BACKUP_GITLEAKS=no-such-gitleaks backup "$home" --scan
  assert 'scan without gitleaks fails' test "$LAST_EXIT" -ne 0
  assert 'scan without gitleaks says so' says 'gitleaks not installed'

  # stub NAME EXIT REPORT: a fake gitleaks that writes REPORT and exits EXIT.
  stub() {
    # shellcheck disable=SC2016 # the $1/$2 belong to the generated script
    printf '#!/usr/bin/env bash\nwhile (($#)); do [[ $1 == --report-path ]] && printf %%s %q >"$2"; shift; done\nexit %s\n' \
      "$3" "$2" >"$TMP_ROOT/$1"
    chmod +x "$TMP_ROOT/$1"
    printf '%s\n' "$TMP_ROOT/$1"
  }
  ENGRAM_BACKUP_GITLEAKS=$(stub gitleaks-crash 2 '[]') backup "$home" --scan
  assert 'a gitleaks error is not a clean scan' test "$LAST_EXIT" -ne 0
  assert 'a gitleaks error says the scan could not run' says 'could not run'
  assert 'a gitleaks error is recorded' \
    json_ok "$home/.local/state/engram-backup/scan.json" '.ok == false and has("error")'
  ENGRAM_BACKUP_GITLEAKS=$(stub gitleaks-odd 0 '[{"RuleID":"x","StartLine":1}]') backup "$home" --scan
  assert 'findings with exit 0 are not trusted' says 'could not run'

  printf 'title = "no rules"\n[[rules]]\nid = "never"\nregex = """x{999}"""\n' >"$TMP_ROOT/norules.toml"
  EXTRA_ENV=("GITLEAKS_CONFIG=$TMP_ROOT/norules.toml" "GITLEAKS_CONFIG_TOML=$(<"$TMP_ROOT/norules.toml")")
  backup "$home" --scan
  EXTRA_ENV=()
  assert 'a GITLEAKS_CONFIG from the environment cannot hide findings' says 'github-pat'
  sqlite3 "$home/.engram/engram.db" "INSERT INTO observations(title) VALUES ('ghp_$(printf 'Ab3dE5gH7jK9mN1pQ3sT5vW7yZ9bC1dF3hJ5') gitleaks:allow');"
  backup "$home" --scan
  assert 'a gitleaks:allow comment in a memory cannot hide it' says '2 finding(s)'

  echo "== scan source: one value per line =="

  # Real engram rows: a topic_key ending in "config-secrets" next to a sha256
  # normalized_hash made generic-api-key fire when a row was one INSERT line.
  home=$(sandbox scan-columns)
  db="$home/.engram/engram.db"
  note='Keep engram.env per machine; secrets stay out of the repo.'
  hash=$(printf '%s' "$note" | sha256sum | cut -d' ' -f1)
  sqlite3 "$db" "INSERT INTO observations(title, content, topic_key, normalized_hash, sync_id, embedding_model)
      VALUES ('config secrets', '$note', 'foundation/x/config-secrets', '$hash', 'obs-$hash', 'nomic-embed');
    CREATE TABLE sync_mutations(seq INTEGER PRIMARY KEY, entity_key TEXT);
    INSERT INTO sync_mutations(entity_key) VALUES ('obs-9f86d081884c7d659a2feaa0c55ad015');"
  backup "$home" --scan
  assert 'adjacent columns of a row are not read as one secret' test "$LAST_EXIT" -eq 0
  assert 'a clean row reports no finding' says 'no secrets found'
  assert 'a clean column scan removes its temp dump' tmp_empty "$home"

  # Derived columns (hashes, sync ids, embeddings) are computed by engram, never
  # typed by the user, so they are not scanned: only user text is.
  sqlite3 "$db" "UPDATE observations SET normalized_hash = '$SECRET', sync_id = '$SECRET',
    embedding = CAST('$SECRET' AS BLOB), embedding_model = '$SECRET' WHERE id = 2;"
  backup "$home" --scan
  assert 'derived columns are not scanned' test "$LAST_EXIT" -eq 0

  sqlite3 "$db" "INSERT INTO observations(id, title, content) VALUES (7, 'notes',
    'line one' || char(10) || '## observations id=99' || char(10) || 'token $SECRET');"
  backup "$home" --scan
  assert 'a secret in a multi-line content is found' test "$LAST_EXIT" -eq 1
  assert 'the finding names its table and row' says 'github-pat in observations id=7'
  assert 'a header-like line in a memory cannot misname the row' silent_on 'id=99'
  assert 'a content finding never prints the secret' no_secret
  assert 'a content finding removes its temp dump' tmp_empty "$home"

  sqlite3 "$db" "INSERT INTO observations(id, title) VALUES (8, 'token $SECRET');
    INSERT INTO user_prompts(id, content) VALUES (5, 'my token is $SECRET');"
  backup "$home" --scan
  assert 'secrets in titles and other tables are found too' says '3 finding(s)'
  assert 'a title finding names its row' says 'github-pat in observations id=8'
  assert 'a finding in another table names that table' says 'github-pat in user_prompts id=5'
  assert 'no finding prints the secret' no_secret
  assert 'every scan removes its temp dump' tmp_empty "$home"

  echo "== deleted data stays out of the backup =="

  home=$(ready freepages)
  sqlite3 "$home/.engram/engram.db" "PRAGMA secure_delete=OFF; INSERT INTO observations(title) VALUES ('token $SECRET');
    DELETE FROM observations WHERE title LIKE 'token %';" >/dev/null
  has_secret() { rg -a -q -F "$SECRET" "$1"; }
  lacks_secret() { ! rg -a -q -F "$SECRET" "$1"; }
  assert 'the deleted secret is still in the free pages' has_secret "$home/.engram/engram.db"
  backup "$home"
  assert 'backup of a database with free pages succeeds' test "$LAST_EXIT" -eq 0
  RESTIC_PASSWORD_FILE="$home/.config/restic/engram.pass" RESTIC_CACHE_DIR="$home/.cache/restic" \
    restic -r "$home/repo-a" restore latest --target "$home/restored" --quiet >/dev/null 2>&1
  restored_db="$home/restored$home/.cache/engram-backup/snapshot/engram.db"
  assert 'the snapshot holds a database' test -f "$restored_db"
  assert 'the snapshot leaves deleted data out' lacks_secret "$restored_db"
  assert 'the snapshot database is intact' same "$(sqlite3 "$restored_db" 'PRAGMA integrity_check;' 2>/dev/null)" ok

  echo "== off-site git repo =="

  # offsite HOME NAME: a clone (HOME/NAME) of a local bare repo standing in for
  # GitHub (HOME/NAME-remote.git), holding a copy of the template's restic repo.
  offsite() {
    git init -q --bare "$1/$2-remote.git"
    git clone -q "$1/$2-remote.git" "$1/$2" 2>/dev/null
    cp -a "$template/repo-a/." "$1/$2/"
    printf '%s\n' "$1/$2"
  }
  repos() { printf 'ENGRAM_BACKUP_REPOS="%s"\n' "${*:2}" >"$1/.config/restic/engram.env"; }
  commits() { git -C "$1" rev-list --count HEAD 2>/dev/null || echo 0; }
  pushed() { git --git-dir="$1" rev-list --count --all 2>/dev/null || echo 0; }
  failed_with() { json_ok "$1/.local/state/engram-backup/backup.json" ".ok == false and (.failed | any(contains(\"$2\")))"; }

  home=$(ready offsite)
  clone=$(offsite "$home" git)
  remote="$home/git-remote.git"
  repos "$home" "$home/repo-a" "$clone"
  backup "$home"
  assert 'backup to an off-site git repo succeeds' test "$LAST_EXIT" -eq 0
  assert 'the off-site repo is pushed' same "$(pushed "$remote")" 1
  assert 'the push is reported' says "pushed: $clone"
  assert 'the off-site repo ignores restic locks' rg -qx 'locks/' "$clone/.gitignore"
  assert 'the local repo is backed up too' same "$(snapshots "$home" "$home/repo-a")" 1
  git clone -q "$remote" "$home/check-clone" 2>/dev/null
  assert 'a fresh clone of the remote holds the snapshot' same "$(snapshots "$home" "$home/check-clone")" 1

  backup "$home"
  assert 'unchanged database makes no commit' same "$(commits "$clone")" 1
  assert 'unchanged database pushes nothing' same "$(pushed "$remote")" 1

  sqlite3 "$home/.engram/engram.db" "INSERT INTO observations(title) VALUES ('more');"
  backup "$home"
  assert 'changed database is committed and pushed' same "$(pushed "$remote")" 2

  leak "$home"
  backup "$home"
  assert 'a secret in the database fails the run' test "$LAST_EXIT" -ne 0
  assert 'the local repo is still backed up' says "backed up: $home/repo-a"
  assert 'the off-site repo is not backed up' same "$(snapshots "$home" "$clone")" 2
  assert 'nothing is pushed while secrets are found' same "$(pushed "$remote")" 2
  assert 'the block is recorded' failed_with "$home" "$clone (blocked: secrets found, see engram-backup --scan)"
  assert 'the blocked run never prints the secret' no_secret
  assert 'the blocked run removes its temp dump' tmp_empty "$home"

  # Back to the content already pushed: a compacted copy is byte-identical.
  sqlite3 "$home/.engram/engram.db" "DELETE FROM observations WHERE title LIKE 'token %';"
  backup "$home"
  assert 'removing the secret restores the unchanged state' says "unchanged: $clone"
  sqlite3 "$home/.engram/engram.db" "INSERT INTO observations(title) VALUES ('cleaned');"
  backup "$home"
  assert 'removing the secret unblocks the off-site repo' same "$(pushed "$remote")" 3

  mv "$remote" "$home/away.git"
  sqlite3 "$home/.engram/engram.db" "INSERT INTO observations(title) VALUES ('offline');"
  backup "$home"
  assert 'a failed push fails the run' test "$LAST_EXIT" -ne 0
  assert 'the failed push is recorded' failed_with "$home" "$clone"
  assert 'the local commit is kept' same "$(commits "$clone")" 4
  mv "$home/away.git" "$remote"
  backup "$home"
  assert 'the next run succeeds' test "$LAST_EXIT" -eq 0
  assert 'the next run pushes the kept commit' same "$(pushed "$remote")" 4

  sqlite3 "$home/.engram/engram.db" "INSERT INTO observations(title) VALUES ('no scanner');"
  ENGRAM_BACKUP_GITLEAKS=no-such-gitleaks backup "$home"
  assert 'without gitleaks the run fails' test "$LAST_EXIT" -ne 0
  assert 'without gitleaks the user is warned' says 'gitleaks not installed'
  assert 'without gitleaks the off-site repo is blocked' failed_with "$home" "$clone (blocked"
  assert 'without gitleaks nothing is pushed' same "$(pushed "$remote")" 4
  assert 'without gitleaks the local repo is backed up' says "backed up: $home/repo-a"

  echo "== off-site commit failures =="

  hooked=$(ready hooked)
  hclone=$(offsite "$hooked" git)
  repos "$hooked" "$hclone"
  printf '#!/usr/bin/env bash\nexit 1\n' >"$hclone/.git/hooks/pre-commit"
  chmod +x "$hclone/.git/hooks/pre-commit"
  backup "$hooked"
  assert 'a failed commit fails the run' test "$LAST_EXIT" -ne 0
  assert 'a failed commit is reported as such' failed_with "$hooked" "$hclone (commit failed)"
  assert 'a failed commit pushes nothing' same "$(pushed "$hooked/git-remote.git")" 0
  rm "$hclone/.git/hooks/pre-commit"
  backup "$hooked"
  assert 'after a failed commit the next run succeeds' test "$LAST_EXIT" -eq 0
  assert 'the next run commits and pushes the unchanged data' same "$(pushed "$hooked/git-remote.git")" 1
  assert 'the next run leaves a clean work tree' same "$(git -C "$hclone" status --porcelain)" ""

  echo "== restore from a clone =="

  fresh=$(sandbox clone-restore)
  rm -rf "$fresh/.engram"
  cp -a "$home/.config/restic/engram.pass" "$fresh/.config/restic/"
  git clone -q "$remote" "$fresh/clone" 2>/dev/null
  repos "$fresh" "$fresh/clone"
  backup "$fresh" --restore
  assert 'restore from a fresh clone succeeds' test "$LAST_EXIT" -eq 0
  assert 'restore from a clone brings the data back' \
    test "$(sqlite3 "$fresh/.engram/engram.db" 'SELECT count(*) FROM observations' 2>/dev/null)" == 4
  backup "$fresh" --verify
  assert 'verify works on a clone' test "$LAST_EXIT" -eq 0

  echo "== plain directories stay plain =="

  home=$(ready plain)
  git init -q "$home/repo-b"
  git init -q --bare "$home/outer-remote.git"
  git init -q "$home"
  git -C "$home" remote add origin "$home/outer-remote.git"
  backup "$home"
  assert 'git dirs without a remote, or inside another tree, back up as before' test "$LAST_EXIT" -eq 0
  assert 'no .gitignore is added to plain repos' test ! -e "$home/repo-a/.gitignore" -a ! -e "$home/repo-b/.gitignore"
  assert 'nothing is committed in plain repos' same "$(commits "$home/repo-b")$(commits "$home")" 00
  assert 'no scan runs without off-site repos' test ! -e "$home/.local/state/engram-backup/scan.json"

  echo "== the assistant's store is scanned too =="

  home=$(ready assistant-secret)
  assistant_store "$home" 'prefers short answers'
  sqlite3 "$home/.local/share/npu-assistant/engram/engram.db" \
    "INSERT INTO observations(title) VALUES ('token $SECRET');"
  backup "$home" --scan
  assert 'a secret in the assistant store fails the scan' test "$LAST_EXIT" -eq 1
  assert 'the finding names the assistant store and its row' says 'github-pat in npu-assistant observations id=2'
  assert 'the assistant finding never prints the secret' no_secret
  aclone=$(offsite "$home" git)
  repos "$home" "$home/repo-a" "$aclone"
  backup "$home"
  assert 'a secret in the assistant store blocks the off-site repo' \
    failed_with "$home" "$aclone (blocked: secrets found, see engram-backup --scan)"
  assert 'nothing is pushed while the assistant store holds a secret' same "$(pushed "$home/git-remote.git")" 0
  assert 'the local repo still gets the assistant store' says "backed up: $home/repo-a"
  assert 'the blocked assistant run never prints the secret' no_secret
else
  echo "SKIP  gitleaks not installed; secret scan and off-site cases not run"
fi

echo
if [[ $failures -gt 0 ]]; then
  echo "$failures case(s) failed"
  exit 1
fi
echo "All cases passed"
