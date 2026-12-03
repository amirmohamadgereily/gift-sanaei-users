#!/usr/bin/env bash
# Safely add days to eligible Sanaei 3x-ui client expirations through the panel API.
# This script intentionally refuses unsupported database/API layouts.
set -Eeuo pipefail
umask 077

SCRIPT_NAME="gift_expiration.sh"
DEFAULT_DAYS=10
DEFAULT_GB=5
MAX_DAYS=3650
MAX_GB=100000
DRY_RUN=0
FORCE=0
DAYS=0
GB=0
ADD_BYTES=0
MODE=""
DAYS_SET=0
GB_SET=0

STATE_DIR="/var/lib/gift-expiration"
BACKUP_DIR="/var/backups/x-ui-gifts"
LOG_FILE="/var/log/gift-expiration.log"
LOCK_FILE="/run/lock/gift-expiration.lock"
LAST_SUCCESS="$STATE_DIR/last-success.txt"
INSTALL_PATH="/usr/local/bin/gift-sanaei-users"
UNINSTALL=0
PURGE=0
PENDING_FILE="$STATE_DIR/pending.txt"
TMP_DIR=""
BACKUP_PATH=""
DB_BACKEND=""
DB_PATH=""

usage() {
  cat <<'USAGE'
Usage:
  bash gift_expiration.sh                         Open the interactive menu
  bash gift_expiration.sh --menu                  Open the interactive menu
  bash gift_expiration.sh [DAYS] [--gb GB] [OPTIONS]
  gift-sanaei-users --uninstall [--purge]         Remove the installed command

Examples:
  bash gift_expiration.sh
  bash gift_expiration.sh --dry-run
  bash gift_expiration.sh 10 --dry-run
  bash gift_expiration.sh --gb 5 --dry-run
  bash gift_expiration.sh --days 10 --gb 5 --dry-run
  bash gift_expiration.sh 30 --force

Options:
  DAYS / --days N  Days to add (1..3650); positional DAYS is retained
  --gb N           GiB to add to finite traffic quotas (1..100000)
  --dry-run        Preview only; no backup or changes are made
  --menu           Open the interactive menu
  --force          Allow a new gift after a prior successful run
                   (cannot override an unresolved pending operation)
  --uninstall      Remove /usr/local/bin/gift-sanaei-users. State, log and backups are kept.
  --purge          Only with --uninstall: also delete the state and log files after a typed
                   confirmation. Database backups are deleted only after a second, separate
                   confirmation.
  -h, --help       Show this help

When DAYS and --gb are both provided, both fields are increased.
Unlimited expiry/quota fields (0) are never converted into limited values.
USAGE
}

log() {
  local msg="$*"
  local line
  line="[$(date '+%Y-%m-%d %H:%M:%S %z')] $msg"
  printf '%s\n' "$line" | tee -a "$LOG_FILE"
}

die() {
  log "ERROR: $*"
  exit 1
}

cleanup() {
  if [[ -n "${TMP_DIR:-}" && -d "$TMP_DIR" ]]; then
    rm -rf -- "$TMP_DIR"
  fi
}
trap cleanup EXIT

uninstall_main() {
  local confirm='' purge_backups=0
  if ((PURGE)); then
    if [[ ! -t 0 || ! -t 1 ]]; then
      printf -- '--purge needs an interactive terminal because it asks for confirmation. Run: gift-sanaei-users --uninstall --purge\n' >&2
      exit 2
    fi
    if [[ -e "$LOCK_FILE" ]]; then
      exec 9>"$LOCK_FILE"
      flock -n 9 || { printf 'A gift run is in progress; refusing to purge now.\n' >&2; exit 1; }
    fi
    printf '\nThis will permanently delete:\n  %s  (gift state)\n  %s  (log file)\n' "$STATE_DIR" "$LOG_FILE"
    if [[ -e "$PENDING_FILE" ]]; then
      printf '\nWARNING: an unresolved gift operation is recorded in %s.\nPurging removes that safety marker. Check the panel state first.\n' "$PENDING_FILE"
    fi
    read -r -p 'Type PURGE to continue: ' confirm || exit 0
    [[ "$confirm" == 'PURGE' ]] || { printf 'Cancelled; nothing was removed.\n'; exit 0; }
    if [[ -d "$BACKUP_DIR" ]]; then
      printf '\nDatabase backups in %s are your rollback copies and are kept by default.\n' "$BACKUP_DIR"
      confirm=''
      read -r -p 'Type DELETE-BACKUPS to delete them as well (anything else keeps them): ' confirm || confirm=''
      [[ "$confirm" == 'DELETE-BACKUPS' ]] && purge_backups=1
    fi
  fi

  if [[ -e "$INSTALL_PATH" || -L "$INSTALL_PATH" ]]; then
    rm -f -- "$INSTALL_PATH"
    printf 'Removed command: %s\n' "$INSTALL_PATH"
  else
    printf 'No command found at %s; nothing to remove there.\n' "$INSTALL_PATH"
  fi

  if ((PURGE)); then
    rm -rf -- "$STATE_DIR"
    rm -f -- "$LOG_FILE" "$LOCK_FILE"
    printf 'Removed state and log: %s, %s\n' "$STATE_DIR" "$LOG_FILE"
    if ((purge_backups)); then
      rm -rf -- "$BACKUP_DIR"
      printf 'Removed backups: %s\n' "$BACKUP_DIR"
    elif [[ -d "$BACKUP_DIR" ]]; then
      printf 'Kept backups: %s\n' "$BACKUP_DIR"
    fi
  else
    printf 'Kept: %s (state), %s (log), %s (backups).\n' "$STATE_DIR" "$LOG_FILE" "$BACKUP_DIR"
    printf 'To delete state and log as well: rm -rf %s %s\n' "$STATE_DIR" "$LOG_FILE"
  fi
}

INTERACTIVE=0
if (($# == 0)); then
  INTERACTIVE=1
elif (($# == 1)) && [[ "$1" == "--menu" ]]; then
  INTERACTIVE=1
  set --
fi

if ((EUID != 0)); then
  printf 'Run as root: sudo bash %s [DAYS] [--gb GB] [--dry-run], or use the menu from a root shell.\n' "$SCRIPT_NAME" >&2
  exit 1
fi

if ((INTERACTIVE)); then
  if [[ ! -t 0 || ! -t 1 ]]; then
    printf 'Interactive menu needs a terminal. Use --dry-run or command-line options in non-interactive mode.\n' >&2
    exit 2
  fi

  while true; do
    printf '\n============================================================\n'
    printf '              Sanaei X-UI Gift Management\n'
    printf '============================================================\n'
    printf '1) Dry run (preview only; no changes)\n'
    printf '2) Apply gift\n'
    printf '3) Exit\n\n'
    read -r -p 'Choose an option [1-3]: ' MENU_ACTION || exit 0
    case "$MENU_ACTION" in
      1) DRY_RUN=1; break ;;
      2) DRY_RUN=0; break ;;
      3) printf 'Exiting without changes.\n'; exit 0 ;;
      *) printf 'Invalid choice. Enter 1, 2, or 3.\n' ;;
    esac
  done

  while true; do
    printf '\nWhat would you like to gift?\n'
    printf '1) Add subscription days\n'
    printf '2) Add traffic quota (GiB)\n'
    printf '3) Add both days and traffic quota\n'
    printf '0) Cancel\n'
    read -r -p 'Choose [0-3]: ' MENU_MODE || exit 0
    case "$MENU_MODE" in
      1) MODE="days"; DAYS_SET=1; GB_SET=0; break ;;
      2) MODE="quota"; DAYS_SET=0; GB_SET=1; break ;;
      3) MODE="both"; DAYS_SET=1; GB_SET=1; break ;;
      0) printf 'Operation cancelled; no changes were made.\n'; exit 0 ;;
      *) printf 'Invalid choice. Enter 0, 1, 2, or 3.\n' ;;
    esac
  done

  if [[ "$MODE" == "days" || "$MODE" == "both" ]]; then
    while true; do
      printf '\nChoose the number of gift days (1..%s):\n' "$MAX_DAYS"
      printf '1) 7 days\n2) 10 days (default)\n3) 15 days\n4) 30 days\n5) Custom number\n0) Cancel\n'
      read -r -p 'Choose [0-5] (Enter = 10 days): ' MENU_DAYS || exit 0
      [[ -z "$MENU_DAYS" ]] && MENU_DAYS=2
      case "$MENU_DAYS" in
        1) DAYS=7; break ;;
        2) DAYS=10; break ;;
        3) DAYS=15; break ;;
        4) DAYS=30; break ;;
        5)
          read -r -p "Enter number of days (1..$MAX_DAYS): " CUSTOM_DAYS || exit 0
          if [[ ! "$CUSTOM_DAYS" =~ ^[0-9]{1,4}$ ]]; then printf 'Invalid input. Enter a whole number only.\n'; continue; fi
          CUSTOM_DAYS=$((10#$CUSTOM_DAYS))
          if ((CUSTOM_DAYS < 1 || CUSTOM_DAYS > MAX_DAYS)); then printf 'Days must be between 1 and %s.\n' "$MAX_DAYS"; continue; fi
          DAYS=$CUSTOM_DAYS; break ;;
        0) printf 'Operation cancelled; no changes were made.\n'; exit 0 ;;
        *) printf 'Invalid choice. Enter a number from 0 to 5.\n' ;;
      esac
    done
  fi

  if [[ "$MODE" == "quota" || "$MODE" == "both" ]]; then
    while true; do
      printf '\nChoose the extra traffic quota in GiB (1..%s):\n' "$MAX_GB"
      printf '1) 1 GiB\n2) 5 GiB (default)\n3) 10 GiB\n4) 20 GiB\n5) 50 GiB\n6) Custom amount\n0) Cancel\n'
      read -r -p 'Choose [0-6] (Enter = 5 GiB): ' MENU_GB || exit 0
      [[ -z "$MENU_GB" ]] && MENU_GB=2
      case "$MENU_GB" in
        1) GB=1; break ;;
        2) GB=5; break ;;
        3) GB=10; break ;;
        4) GB=20; break ;;
        5) GB=50; break ;;
        6)
          read -r -p "Enter GiB (1..$MAX_GB): " CUSTOM_GB || exit 0
          if [[ ! "$CUSTOM_GB" =~ ^[0-9]{1,6}$ ]]; then printf 'Invalid input. Enter a whole number only.\n'; continue; fi
          CUSTOM_GB=$((10#$CUSTOM_GB))
          if ((CUSTOM_GB < 1 || CUSTOM_GB > MAX_GB)); then printf 'GiB must be between 1 and %s.\n' "$MAX_GB"; continue; fi
          GB=$CUSTOM_GB; break ;;
        0) printf 'Operation cancelled; no changes were made.\n'; exit 0 ;;
        *) printf 'Invalid choice. Enter a number from 0 to 6.\n' ;;
      esac
    done
  fi
fi

# Keep the old positional-days syntax, while also supporting explicit --days and --gb.
CLI_DAYS_SEEN=0
CLI_GB_SEEN=0
while (($#)); do
  case "$1" in
    --dry-run) DRY_RUN=1; shift ;;
    --force) FORCE=1; shift ;;
    --menu) shift ;;
    --uninstall) UNINSTALL=1; shift ;;
    --purge) PURGE=1; shift ;;
    --days)
      (($# >= 2)) || { printf 'Missing value after --days.\n' >&2; exit 2; }
      [[ "$2" =~ ^[0-9]{1,4}$ ]] || { printf 'Invalid --days value.\n' >&2; exit 2; }
      DAYS=$((10#$2)); ((DAYS >= 1 && DAYS <= MAX_DAYS)) || { printf 'Days must be 1..%s.\n' "$MAX_DAYS" >&2; exit 2; }
      CLI_DAYS_SEEN=1; shift 2 ;;
    --gb)
      (($# >= 2)) || { printf 'Missing value after --gb.\n' >&2; exit 2; }
      [[ "$2" =~ ^[0-9]{1,6}$ ]] || { printf 'Invalid --gb value.\n' >&2; exit 2; }
      GB=$((10#$2)); ((GB >= 1 && GB <= MAX_GB)) || { printf 'GiB must be 1..%s.\n' "$MAX_GB" >&2; exit 2; }
      CLI_GB_SEEN=1; shift 2 ;;
    -h|--help) usage; exit 0 ;;
    --) shift; (($# == 0)) || { printf 'Unexpected positional arguments after --\n' >&2; usage >&2; exit 2; } ;;
    *)
      if [[ "$1" =~ ^[0-9]{1,4}$ ]] && ((CLI_DAYS_SEEN == 0)); then
        DAYS=$((10#$1)); ((DAYS >= 1 && DAYS <= MAX_DAYS)) || { printf 'Days must be 1..%s.\n' "$MAX_DAYS" >&2; exit 2; }
        CLI_DAYS_SEEN=1; shift
      else
        printf 'Unknown or invalid argument: %s\n' "$1" >&2; usage >&2; exit 2
      fi ;;
  esac
done

if ((PURGE && !UNINSTALL)); then
  printf -- '--purge can only be used together with --uninstall.\n' >&2
  exit 2
fi
if ((UNINSTALL)); then
  if ((CLI_DAYS_SEEN || CLI_GB_SEEN || DRY_RUN || FORCE)); then
    printf -- '--uninstall cannot be combined with gift options.\n' >&2
    exit 2
  fi
  uninstall_main
  exit 0
fi

if ((INTERACTIVE == 0)); then
  if ((CLI_DAYS_SEEN == 1 && CLI_GB_SEEN == 1)); then MODE="both"
  elif ((CLI_GB_SEEN == 1)); then MODE="quota"; DAYS=0
  else MODE="days"; GB=0; ((CLI_DAYS_SEEN == 1)) || DAYS=$DEFAULT_DAYS
  fi
fi

if ((DAYS == 0 && GB == 0)); then
  printf 'Nothing selected: specify gift days, GiB, or both.\n' >&2
  exit 2
fi
ADD_BYTES=$((GB * 1073741824))
MODE_LABEL="$MODE"
printf '\nSelected operation: %s' "$MODE_LABEL"
((DAYS > 0)) && printf '; add_days=%s' "$DAYS"
((GB > 0)) && printf '; add_traffic=%s GiB (%s bytes)' "$GB" "$ADD_BYTES"
printf '; mode=%s\n' "$([[ "$DRY_RUN" == 1 ]] && printf 'dry-run' || printf 'live')"

for cmd in systemctl curl jq python3 flock tr mktemp sha256sum; do
  command -v "$cmd" >/dev/null 2>&1 || {
    printf 'Missing required command: %s\n' "$cmd" >&2
    exit 1
  }
done

install -d -o root -g root -m 0700 "$STATE_DIR" "$BACKUP_DIR"
install -d -o root -g root -m 0755 /run/lock
touch "$LOG_FILE"
chown root:root "$LOG_FILE"
chmod 0600 "$LOG_FILE"

exec 9>"$LOCK_FILE"
if ! flock -n 9; then
  die 'Another gift_expiration.sh run is in progress; refusing concurrent execution.'
fi

SERVICE_STATE="$(systemctl show -p ActiveState --value x-ui 2>/dev/null || true)"
[[ "$SERVICE_STATE" == "active" ]] || die "x-ui systemd service is not active (state: ${SERVICE_STATE:-unknown})."
PID="$(systemctl show -p MainPID --value x-ui 2>/dev/null || true)"
[[ "$PID" =~ ^[1-9][0-9]*$ && -r "/proc/$PID/environ" ]] || die 'Could not inspect the running x-ui process environment.'

ACTIVE_DB_TYPE=""
ACTIVE_DB_DSN=""
ACTIVE_DB_FOLDER=""
while IFS= read -r envline; do
  case "$envline" in
    XUI_DB_TYPE=*) ACTIVE_DB_TYPE="${envline#XUI_DB_TYPE=}" ;;
    XUI_DB_DSN=*) ACTIVE_DB_DSN="${envline#XUI_DB_DSN=}" ;;
    XUI_DB_FOLDER=*) ACTIVE_DB_FOLDER="${envline#XUI_DB_FOLDER=}" ;;
  esac
done < <(tr '\0' '\n' < "/proc/$PID/environ")

ACTIVE_DB_TYPE="${ACTIVE_DB_TYPE,,}"
case "$ACTIVE_DB_TYPE" in
  postgres|postgresql|pg) DB_BACKEND="postgres"; DB_BACKEND_LABEL="PostgreSQL" ;;
  sqlite|sqlite3|"") DB_BACKEND="sqlite"; DB_BACKEND_LABEL="SQLite (default)" ;;
  *) die "Unsupported or unknown active database type '${ACTIVE_DB_TYPE:-unknown}'. Official supported types are SQLite and PostgreSQL; refusing to guess." ;;
esac

BIN="/usr/local/x-ui/x-ui"
[[ -x "$BIN" ]] || die "x-ui binary not found at $BIN."
BIN_HASH="$(sha256sum "$BIN" | awk '{print $1}')"
BUILD_META=""
if command -v go >/dev/null 2>&1; then
  BUILD_META="$(go version -m "$BIN" 2>/dev/null | awk '$1=="path" || $1=="mod" || /vcs\.revision=|vcs\.time=/' | head -n 4 | tr '\n' ';' || true)"
fi
if [[ -z "$BUILD_META" ]] && command -v strings >/dev/null 2>&1; then
  BUILD_META="$(strings "$BIN" 2>/dev/null | grep -E -m 3 'github\.com/mhsanaei/3x-ui/v3|vcs\.revision=|vcs\.time=' | tr '\n' ';' || true)"
fi
log "x-ui service active; PID=$PID; active database=$DB_BACKEND_LABEL; binary_sha256=$BIN_HASH"
if [[ -n "$BUILD_META" ]]; then
  log "Binary build metadata (if present): $BUILD_META"
else
  log 'Build version metadata not embedded/readable; API capability will be checked directly.'
fi

TMP_DIR="$(mktemp -d /run/gift-expiration.XXXXXXXX)"
chmod 0700 "$TMP_DIR"

if [[ "$DB_BACKEND" == "postgres" ]]; then
  command -v psql >/dev/null 2>&1 || die 'Missing required command: psql (install postgresql-client).'
  command -v pg_dump >/dev/null 2>&1 || die 'Missing required command: pg_dump (install postgresql-client).'
  command -v pg_restore >/dev/null 2>&1 || die 'Missing required command: pg_restore (install postgresql-client).'
  [[ -n "$ACTIVE_DB_DSN" ]] || die 'The running x-ui process does not expose XUI_DB_DSN; refusing to back up a possibly different database.'
  PG_SERVICE_FILE="$TMP_DIR/pg_service.conf"
  cat > "$TMP_DIR/make_pg_service.py" <<'PY'
import os, sys, pwd
from urllib.parse import urlsplit, unquote, parse_qsl
service_path, passfile_path = sys.argv[1:3]
dsn = sys.stdin.read().strip()
if not dsn: raise SystemExit('Active PostgreSQL DSN is empty')
try:
    u = urlsplit(dsn)
    if u.scheme not in ('postgres', 'postgresql'): raise ValueError('unsupported scheme')
    uri_port = u.port
except Exception:
    raise SystemExit('Unsupported or malformed XUI_DB_DSN; expected a valid postgres:// or postgresql:// URI.')
fields = {}
if u.hostname: fields['host'] = u.hostname
if uri_port: fields['port'] = str(uri_port)
if u.path and u.path != '/': fields['dbname'] = unquote(u.path.lstrip('/'))
if u.username is not None: fields['user'] = unquote(u.username)
if u.password is not None: fields['password'] = unquote(u.password)
for key, value in parse_qsl(u.query, keep_blank_values=True): fields[key] = value
if not fields.get('dbname'): raise SystemExit('PostgreSQL URI has no database name; stopped safely.')
password = fields.pop('password', None)
fields.pop('passfile', None)
if 'service' in fields or 'servicefile' in fields: raise SystemExit('Nested PostgreSQL service-file parameters are not supported.')
allowed = {
    'host', 'hostaddr', 'port', 'dbname', 'user', 'channel_binding', 'connect_timeout',
    'client_encoding', 'options', 'application_name', 'fallback_application_name',
    'keepalives', 'keepalives_idle', 'keepalives_interval', 'keepalives_count',
    'tcp_user_timeout', 'sslmode', 'requiressl', 'sslcompression', 'sslcert', 'sslkey',
    'sslrootcert', 'sslcrl', 'sslcrldir', 'ssl_min_protocol_version',
    'ssl_max_protocol_version', 'gssencmode', 'krbsrvname', 'gsslib', 'replication',
    'target_session_attrs', 'load_balance_hosts', 'sslpassword', 'sslsni', 'sslcertmode',
    'sslrootcertdir', 'require_auth', 'sslnegotiation', 'sslkeylogfile',
}
for key, value in fields.items():
    if key not in allowed: raise SystemExit('Unsupported PostgreSQL connection parameter in URI; stopped safely.')
    if any(ch in str(value) for ch in ('\n', '\r', '\x00')): raise SystemExit('A PostgreSQL connection parameter contains a line break or NUL; stopped safely.')
    if str(value).endswith((' ', '\t')): raise SystemExit('A PostgreSQL connection parameter ends in whitespace; stopped safely.')
with open(service_path, 'w', encoding='utf-8') as f:
    f.write('[gift_expiration]\n')
    for key, value in fields.items(): f.write(f'{key}={value}\n')
os.chmod(service_path, 0o600)
if password is not None:
    if any(ch in password for ch in ('\n', '\r', '\x00')): raise SystemExit('PostgreSQL password contains a line break or NUL; stopped safely.')
    user = fields.get('user') or os.environ.get('PGUSER') or pwd.getpwuid(os.geteuid()).pw_name
    host = fields.get('host') or 'localhost'
    port = fields.get('port') or '5432'
    dbname = fields['dbname']
    def pgpass_escape(value): return str(value).replace('\\', '\\\\').replace(':', '\\:')
    line = ':'.join(pgpass_escape(x) for x in (host, port, dbname, user, password)) + '\n'
    with open(passfile_path, 'w', encoding='utf-8') as f: f.write(line)
    os.chmod(passfile_path, 0o600)
PY
  printf '%s' "$ACTIVE_DB_DSN" | python3 "$TMP_DIR/make_pg_service.py" "$PG_SERVICE_FILE" "$TMP_DIR/pgpass" || die 'Could not safely prepare a private PostgreSQL connection service.'
  unset ACTIVE_DB_DSN
  export PGSERVICEFILE="$PG_SERVICE_FILE"
  if [[ -f "$TMP_DIR/pgpass" ]]; then export PGPASSFILE="$TMP_DIR/pgpass"; fi
else
  # The running process environment is authoritative. If XUI_DB_FOLDER is not
  # set there, use the official SQLite default; do not source a shell config.
  [[ -n "$ACTIVE_DB_FOLDER" ]] || ACTIVE_DB_FOLDER="/etc/x-ui"
  if [[ "$ACTIVE_DB_FOLDER" == /* ]]; then DB_PATH="$ACTIVE_DB_FOLDER/x-ui.db"
  else DB_PATH="$(dirname "$BIN")/$ACTIVE_DB_FOLDER/x-ui.db"; fi
  for fd in /proc/"$PID"/fd/*; do
    target="$(readlink "$fd" 2>/dev/null || true)"
    if [[ "$target" == */x-ui.db && -f "$target" ]]; then DB_PATH="$target"; break; fi
  done
  [[ -f "$DB_PATH" && -r "$DB_PATH" ]] || die "SQLite selected by the running process, but the expected active database file was not found/readable: $DB_PATH"
  DB_PATH="$(readlink -f "$DB_PATH")"
  [[ -n "$DB_PATH" && -f "$DB_PATH" ]] || die 'Could not resolve active SQLite database path.'
fi

if [[ "$DB_BACKEND" == "postgres" ]]; then
  DB_SCHEMA_OK="$(psql -X -v ON_ERROR_STOP=1 -At -d 'service=gift_expiration' -c "
SELECT CASE WHEN
  to_regclass('public.clients') IS NOT NULL AND
  to_regclass('public.client_traffics') IS NOT NULL AND
  to_regclass('public.client_inbounds') IS NOT NULL AND
  to_regclass('public.inbounds') IS NOT NULL AND
  EXISTS (SELECT 1 FROM information_schema.columns WHERE table_schema='public' AND table_name='clients' AND column_name='email') AND
  EXISTS (SELECT 1 FROM information_schema.columns WHERE table_schema='public' AND table_name='clients' AND column_name='expiry_time' AND data_type='bigint') AND
  EXISTS (SELECT 1 FROM information_schema.columns WHERE table_schema='public' AND table_name='clients' AND column_name='total_gb') AND
  EXISTS (SELECT 1 FROM information_schema.columns WHERE table_schema='public' AND table_name='client_traffics' AND column_name='email') AND
  EXISTS (SELECT 1 FROM information_schema.columns WHERE table_schema='public' AND table_name='client_traffics' AND column_name='expiry_time' AND data_type='bigint') AND
  EXISTS (SELECT 1 FROM information_schema.columns WHERE table_schema='public' AND table_name='client_traffics' AND column_name='total')
THEN 'OK' ELSE 'NO' END;")" || die 'Could not connect to the active PostgreSQL database or inspect its schema.'
  [[ "$DB_SCHEMA_OK" == "OK" ]] || die 'Unexpected PostgreSQL schema; required client/traffic/inbound tables or quota columns are missing. No changes made.'
  DB_COUNTS="$(psql -X -v ON_ERROR_STOP=1 -At -F $'\t' -d 'service=gift_expiration' -c "
SELECT
  (SELECT count(*) FROM public.clients c WHERE (($DAYS > 0 AND c.expiry_time <> 0) OR ($GB > 0 AND c.total_gb <> 0))),
  (SELECT count(*) FROM public.client_traffics t JOIN public.clients c ON c.email=t.email WHERE (($DAYS > 0 AND c.expiry_time <> 0) OR ($GB > 0 AND c.total_gb <> 0))),
  (SELECT count(DISTINCT ci.inbound_id) FROM public.client_inbounds ci JOIN public.clients c ON c.id=ci.client_id WHERE (($DAYS > 0 AND c.expiry_time <> 0) OR ($GB > 0 AND c.total_gb <> 0)));")" || die 'Could not count eligible clients and related records in PostgreSQL.'
else
  DB_COUNTS="$(python3 - "$DB_PATH" "$DAYS" "$GB" <<'PY'
import sqlite3, sys
from urllib.parse import quote
path, days, gb = sys.argv[1], int(sys.argv[2]), int(sys.argv[3])
uri = 'file:' + quote(path, safe='/') + '?mode=ro'
try:
    con = sqlite3.connect(uri, uri=True, timeout=10)
    con.row_factory = sqlite3.Row
    tables = {r['name'] for r in con.execute("SELECT name FROM sqlite_master WHERE type='table'")}
    required = {'clients', 'client_traffics', 'client_inbounds', 'inbounds'}
    if not required.issubset(tables): raise RuntimeError('Required SQLite tables are missing')
    required_cols = {
        'clients': {'email', 'expiry_time', 'total_gb', 'id'},
        'client_traffics': {'email', 'expiry_time', 'total'},
        'client_inbounds': {'client_id', 'inbound_id'},
        'inbounds': {'settings'},
    }
    for table, cols in required_cols.items():
        actual = {r['name'] for r in con.execute(f'PRAGMA table_info("{table}")')}
        if not cols.issubset(actual): raise RuntimeError(f'Required columns missing from {table}')
    predicate = '((? > 0 AND c.expiry_time <> 0) OR (? > 0 AND c.total_gb <> 0))'
    args = (days, gb)
    eligible = con.execute(f'SELECT count(*) FROM clients c WHERE {predicate}', args).fetchone()[0]
    traffics = con.execute(f'SELECT count(*) FROM client_traffics t JOIN clients c ON c.email=t.email WHERE {predicate}', args).fetchone()[0]
    inbounds = con.execute(f'SELECT count(DISTINCT ci.inbound_id) FROM client_inbounds ci JOIN clients c ON c.id=ci.client_id WHERE {predicate}', args).fetchone()[0]
    print(f'{eligible}\t{traffics}\t{inbounds}')
    con.close()
except Exception as e:
    print(f'SQLite inspection failed: {e}', file=sys.stderr)
    raise SystemExit(1)
PY
  )" || die 'Could not inspect the active SQLite database/schema.'
fi
IFS=$'\t' read -r DB_ELIGIBLE DB_TRAFFIC_ROWS DB_INBOUND_COUNT <<< "$DB_COUNTS"
[[ "$DB_ELIGIBLE" =~ ^[0-9]+$ && "$DB_TRAFFIC_ROWS" =~ ^[0-9]+$ && "$DB_INBOUND_COUNT" =~ ^[0-9]+$ ]] || die 'Unexpected database count output.'

printf '\nPanel API connection\n'
read -r -p 'Panel base URL including any web base path (not /panel/api): ' PANEL_BASE
PANEL_BASE="${PANEL_BASE//[[:space:]]/}"
[[ "$PANEL_BASE" == *://* ]] || PANEL_BASE="https://$PANEL_BASE"
while [[ "$PANEL_BASE" == */ ]]; do PANEL_BASE="${PANEL_BASE%/}"; done
PANEL_BASE="${PANEL_BASE%/panel/api}"
[[ "$PANEL_BASE" =~ ^https?://[^[:space:]?#]+$ ]] || die 'Invalid base URL. Use http:// or https:// and include any configured web base path.'
# Any panel URL is accepted (local or remote). Plain HTTP to a non-local host sends
# the admin token unencrypted, so warn about it instead of refusing.
if [[ "$PANEL_BASE" == http://* ]]; then
  PANEL_HOST="$(python3 -c 'import sys; from urllib.parse import urlsplit; print((urlsplit(sys.argv[1]).hostname or "").lower())' "$PANEL_BASE" 2>/dev/null || true)"
  case "$PANEL_HOST" in
    localhost|127.0.0.1|::1) ;;
    *) log 'WARNING: the panel URL uses plain HTTP to a non-local host; the admin API token is sent unencrypted. Prefer HTTPS.' ;;
  esac
fi
API_BASE="$PANEL_BASE/panel/api"

read -r -p 'Admin-scope 3x-ui API token (input visible): ' API_TOKEN
API_TOKEN="${API_TOKEN//[[:space:]]/}"
[[ "$API_TOKEN" =~ ^[-A-Za-z0-9._~+/=]{16,2048}$ ]] || die 'Token format is invalid or contains unsupported characters. No API request was sent.'
CURL_CONFIG="$TMP_DIR/curl.conf"
printf 'header = "Authorization: Bearer %s"\n' "$API_TOKEN" > "$CURL_CONFIG"
if [[ "${GIFT_INSECURE_TLS:-0}" == 1 ]]; then
  printf 'insecure\n' >> "$CURL_CONFIG"
  log 'WARNING: TLS certificate verification is disabled (GIFT_INSECURE_TLS=1).'
fi
chmod 0600 "$CURL_CONFIG"
unset API_TOKEN

api_get() {
  local url="$1" dest="$2"
  curl --silent --show-error --fail \
    --connect-timeout 8 --max-time 60 \
    --config "$CURL_CONFIG" \
    --output "$dest" "$url"
}

OPENAPI_CODE="$(curl --silent --show-error --connect-timeout 8 --max-time 60 \
  --config "$CURL_CONFIG" --output "$TMP_DIR/openapi.json" --write-out '%{http_code}' \
  "$API_BASE/openapi.json")" || die 'Could not connect to the panel (network, port, or TLS error). Check the scheme (http/https), host and port. No changes made.'
if [[ ! "$OPENAPI_CODE" =~ ^2[0-9][0-9]$ ]]; then
  PROBE_CODE="$(curl --silent --connect-timeout 8 --max-time 60 --config "$CURL_CONFIG" \
    --output /dev/null --write-out '%{http_code}' "$API_BASE/clients/list" || true)"
  if [[ "$PROBE_CODE" =~ ^2[0-9][0-9]$ ]]; then
    die "The token and base path work, but this panel build does not serve /panel/api/openapi.json (HTTP $OPENAPI_CODE), so bulkAdjust support cannot be verified. The panel is probably too old for this script. No changes made."
  fi
  die "Panel API refused the request (openapi.json: HTTP $OPENAPI_CODE; clients/list: HTTP ${PROBE_CODE:-000}). Most likely the API token is wrong or revoked (a v3 token is shown only once, when created: Settings > Security > API Token) or the web base path is wrong. No changes made."
fi
jq -e '.paths["/panel/api/clients/bulkAdjust"].post != null' "$TMP_DIR/openapi.json" >/dev/null || die 'This installed panel does not advertise POST /panel/api/clients/bulkAdjust. No changes made.'
jq -e '.paths["/panel/api/clients/list"].get != null' "$TMP_DIR/openapi.json" >/dev/null || die 'This installed panel does not advertise GET /panel/api/clients/list. No changes made.'

api_get "$API_BASE/clients/list" "$TMP_DIR/before.json" || die 'Could not fetch the client list from the panel API.'
jq -e '
  .success == true and
  (.obj | type == "array") and
  all(.obj[];
    ((.email | type) == "string") and ((.email | length) > 0) and
    (((.expiryTime | type) == "number") or
     (((.expiryTime | type) == "string") and ((.expiryTime | test("^-?[0-9]+$"))))) and
    (((.totalGB | type) == "number") or
     (((.totalGB | type) == "string") and ((.totalGB | test("^-?[0-9]+$")))))
  )
' "$TMP_DIR/before.json" >/dev/null || die 'Unexpected client-list API response (expected obj array with email, expiryTime, and totalGB). No changes made.'

jq -c --argjson days "$DAYS" --argjson gb "$GB" '
  def num: if type == "number" then . else tonumber end;
  [.obj[] | select((($days > 0) and ((.expiryTime | num) != 0)) or (($gb > 0) and ((.totalGB | num) != 0))) | .email] | unique
' "$TMP_DIR/before.json" > "$TMP_DIR/emails.json" || die 'Could not build the eligible email list.'
CANDIDATE_COUNT="$(jq 'length' "$TMP_DIR/emails.json")"
[[ "$CANDIDATE_COUNT" =~ ^[0-9]+$ ]] || die 'Could not count eligible clients.'

jq -c --argjson days "$DAYS" --argjson gb "$GB" '
  def num: if type == "number" then . else tonumber end;
  [.obj[] | select((($days > 0) and ((.expiryTime | num) != 0)) or (($gb > 0) and ((.totalGB | num) != 0)))
   | select((($days > 0) and ((.expiryTime | num) == 0)) or (($gb > 0) and ((.totalGB | num) == 0)))
   | .email] | unique
' "$TMP_DIR/before.json" > "$TMP_DIR/expected-skipped-emails.json" || die 'Could not calculate expected per-field skips.'

API_FINITE_EXPIRY="$(jq '[.obj[] | select((if (.expiryTime|type)=="number" then .expiryTime else (.expiryTime|tonumber) end) != 0)] | length' "$TMP_DIR/before.json")"
API_FINITE_QUOTA="$(jq '[.obj[] | select((if (.totalGB|type)=="number" then .totalGB else (.totalGB|tonumber) end) != 0)] | length' "$TMP_DIR/before.json")"

# Cross-check API and database views. A mismatch may indicate a stale DB,
# unexpected schema/build, or a concurrent edit; do not proceed in that case.
if [[ "$CANDIDATE_COUNT" != "$DB_ELIGIBLE" ]]; then
  die "API/database count mismatch (API candidates=$CANDIDATE_COUNT; database candidates=$DB_ELIGIBLE). No changes made."
fi

printf '\n'
if ((DAYS > 0)); then log "Gift component: add_days=$DAYS"; fi
if ((GB > 0)); then log "Gift component: add_traffic=${GB}GiB (${ADD_BYTES} bytes)"; fi
log "Preview: mode=$MODE; candidate_clients=$CANDIDATE_COUNT; API_finite_expiry_clients=$API_FINITE_EXPIRY; API_finite_quota_clients=$API_FINITE_QUOTA; related_client_traffics_rows=$DB_TRAFFIC_ROWS; affected_inbound_count_estimate=$DB_INBOUND_COUNT; database=$DB_BACKEND_LABEL"
log 'Unlimited expiry (expiryTime=0) and unlimited quota (totalGB=0) are never converted into finite limits.'
log 'Past finite expiry dates are extended from their stored expiry; delayed-start negative timestamps follow the panel API logic.'

if ((DRY_RUN)); then
  log 'DRY-RUN complete. No database backup was created and no panel data was changed.'
  exit 0
fi

if ((CANDIDATE_COUNT == 0)); then
  log 'No eligible finite-expiry/quota clients were found for the selected operation. Nothing to change; no backup or API mutation was performed.'
  exit 0
fi

if [[ -e "$PENDING_FILE" ]]; then
  die "An unresolved previous operation exists at $PENDING_FILE. Inspect panel state and backup before any new run; --force cannot override this safety lock."
fi
if [[ -e "$LAST_SUCCESS" && $FORCE -ne 1 ]]; then
  if ((INTERACTIVE)) && [[ -t 0 ]]; then
    printf '\nA previous successful gift is recorded at %s. A new gift will add quota/days again to eligible clients.\n' "$LAST_SUCCESS"
    read -r -p 'To deliberately run another gift, type FORCE: ' FORCE_CONFIRM
    [[ "$FORCE_CONFIRM" == 'FORCE' ]] || die 'Repeat gift cancelled; no changes made.'
    FORCE=1
  else
    die "A previous successful gift operation is recorded at $LAST_SUCCESS. Refusing an accidental duplicate. Use --force only for a deliberate new gift."
  fi
fi
if [[ -e "$LAST_SUCCESS" && $FORCE -eq 1 ]]; then
  log 'WARNING: a previous successful gift exists; this is an explicitly allowed new gift and may increase the same clients again.'
fi

printf '\nDatabase backend: %s\n' "$DB_BACKEND_LABEL"
printf 'Eligible clients in this operation: %s\n' "$CANDIDATE_COUNT"
((DAYS > 0)) && printf 'Extra subscription time: %s day(s)\n' "$DAYS"
((GB > 0)) && printf 'Extra traffic quota: %s GiB (%s bytes)\n' "$GB" "$ADD_BYTES"
printf 'Related traffic rows: %s; attached inbound count estimate: %s.\n' "$DB_TRAFFIC_ROWS" "$DB_INBOUND_COUNT"
printf 'The official API can re-enable clients that were auto-disabled only because their expiry/quota limit was depleted.\n'
printf 'Type exactly GIFT-%s-%s to confirm: ' "$DAYS" "$GB"
read -r CONFIRMATION
[[ "$CONFIRMATION" == "GIFT-$DAYS-$GB" ]] || die 'Confirmation did not match; no changes made.'

STAMP="$(date -u '+%Y%m%dT%H%M%SZ')"
if [[ "$DB_BACKEND" == "postgres" ]]; then
  BACKUP_PATH="$BACKUP_DIR/x-ui-before-gift-${STAMP}-pid$$.dump"
  log 'Creating a custom-format PostgreSQL backup of the active database before changing clients...'
  if ! pg_dump --format=custom --file="$BACKUP_PATH" 'service=gift_expiration'; then
    rm -f -- "$BACKUP_PATH"
    die 'pg_dump failed; no client changes were requested.'
  fi
  [[ -s "$BACKUP_PATH" ]] || die 'Backup file is empty; no client changes were requested.'
  if ! pg_restore --list "$BACKUP_PATH" >/dev/null 2>&1; then
    rm -f -- "$BACKUP_PATH"
    die 'PostgreSQL backup verification failed; no client changes were requested.'
  fi
else
  BACKUP_PATH="$BACKUP_DIR/x-ui-before-gift-${STAMP}-pid$$.sqlite3"
  log "Creating a consistent SQLite backup from the active database: $DB_PATH"
  if ! python3 - "$DB_PATH" "$BACKUP_PATH" <<'PY'
import os, sqlite3, sys
from urllib.parse import quote
src_path, dst_path = sys.argv[1:3]
src_uri = 'file:' + quote(src_path, safe='/') + '?mode=ro'
try:
    src = sqlite3.connect(src_uri, uri=True, timeout=30)
    dst = sqlite3.connect(dst_path, timeout=30)
    src.backup(dst)
    dst.close()
    src.close()
    check = sqlite3.connect(dst_path, timeout=10)
    integrity = check.execute('PRAGMA integrity_check').fetchone()[0]
    check.close()
    if integrity != 'ok': raise RuntimeError('integrity_check did not return ok')
except Exception as exc:
    try: os.unlink(dst_path)
    except OSError: pass
    print(f'SQLite backup failed: {exc}', file=sys.stderr)
    raise SystemExit(1)
PY
  then
    rm -f -- "$BACKUP_PATH"
    die 'SQLite backup failed or integrity check failed; no client changes were requested.'
  fi
  [[ -s "$BACKUP_PATH" ]] || die 'Backup file is empty; no client changes were requested.'
fi
chmod 0600 "$BACKUP_PATH"
BACKUP_SHA256="$(sha256sum "$BACKUP_PATH" | awk '{print $1}')"
log "Verified backup created: $BACKUP_PATH; sha256=$BACKUP_SHA256"

# Record an unresolved operation before the one-shot POST. If the connection is
# lost after the server commits, a second run will be blocked instead of double-gifting.
{
  printf 'started_utc=%s\n' "$STAMP"
  printf 'mode=%s\n' "$MODE"
  printf 'days=%s\n' "$DAYS"
  printf 'gib=%s\n' "$GB"
  printf 'candidate_clients=%s\n' "$CANDIDATE_COUNT"
  printf 'database=%s\n' "$DB_BACKEND_LABEL"
  printf 'backup_sha256=%s\n' "$BACKUP_SHA256"
  printf 'backup=%s\n' "$BACKUP_PATH"
  printf 'status=pending\n'
} > "$PENDING_FILE"
chmod 0600 "$PENDING_FILE"

jq -n --argjson emails "$(cat "$TMP_DIR/emails.json")" --argjson days "$DAYS" --argjson bytes "$ADD_BYTES" \
  '{emails:$emails, addDays:$days, addBytes:$bytes, flow:"", adTag:""}' > "$TMP_DIR/payload.json"
chmod 0600 "$TMP_DIR/payload.json"

HTTP_CODE="$(curl --silent --show-error \
  --connect-timeout 8 --max-time 180 \
  --config "$CURL_CONFIG" \
  --header 'Content-Type: application/json' \
  --data-binary "@$TMP_DIR/payload.json" \
  --output "$TMP_DIR/adjust-response.json" \
  --write-out '%{http_code}' \
  "$API_BASE/clients/bulkAdjust")" || die "Bulk-adjust request failed or timed out. The pending marker was kept to prevent an accidental duplicate operation. Check the panel before retrying. Backup: $BACKUP_PATH"

[[ "$HTTP_CODE" =~ ^2[0-9][0-9]$ ]] || die "Panel API returned HTTP $HTTP_CODE. The pending marker was kept. Check the panel before retrying. Backup: $BACKUP_PATH"
jq -e '.success == true and (.obj | type == "object") and ((.obj.adjusted | type) == "number")' \
  "$TMP_DIR/adjust-response.json" >/dev/null || die "Panel API did not confirm success. The pending marker was kept to prevent duplicate gifts. Backup: $BACKUP_PATH"

ADJUSTED_COUNT="$(jq -r '.obj.adjusted' "$TMP_DIR/adjust-response.json")"
SKIPPED_COUNT="$(jq -r '(.obj.skipped // []) | length' "$TMP_DIR/adjust-response.json")"

# Verify every requested field, per candidate, by reading the official panel API.
api_get "$API_BASE/clients/list" "$TMP_DIR/after.json" || die "The adjustment response was received, but post-change verification could not fetch the client list. Pending marker kept. Check the panel before retrying. Backup: $BACKUP_PATH"

if ! python3 - "$TMP_DIR/before.json" "$TMP_DIR/after.json" "$DAYS" "$ADD_BYTES" "$TMP_DIR/emails.json" "$TMP_DIR/expected-skipped-emails.json" "$TMP_DIR/adjust-response.json" <<'PY'
import json, sys
before_path, after_path, days_s, bytes_s, candidates_path, expected_skips_path, response_path = sys.argv[1:]
days, add_bytes = int(days_s), int(bytes_s)
expiry_ms = days * 24 * 60 * 60 * 1000

def num(value, label):
    try: return int(value)
    except (TypeError, ValueError): raise ValueError(f'{label} is missing or not an integer')

def load_clients(path):
    with open(path, encoding='utf-8') as f: data = json.load(f)
    if data.get('success') is not True or not isinstance(data.get('obj'), list):
        raise ValueError(f'Invalid client-list response: {path}')
    result = {}
    for item in data['obj']:
        email = item.get('email')
        if not isinstance(email, str) or not email: raise ValueError('Client email missing')
        result[email] = {
            'expiry': num(item.get('expiryTime'), f'{email}.expiryTime'),
            'total': num(item.get('totalGB'), f'{email}.totalGB'),
        }
    return result

try:
    before = load_clients(before_path)
    after = load_clients(after_path)
    with open(candidates_path, encoding='utf-8') as f: candidates = json.load(f)
    with open(expected_skips_path, encoding='utf-8') as f: expected_skips = sorted(json.load(f))
    with open(response_path, encoding='utf-8') as f: response = json.load(f)
    if response.get('success') is not True or not isinstance(response.get('obj'), dict):
        raise ValueError('Bulk-adjust response is invalid')
    skip_rows = response['obj'].get('skipped') or []
    if not isinstance(skip_rows, list): raise ValueError('Bulk-adjust skipped field is not an array')
    actual_skips = []
    for row in skip_rows:
        if not isinstance(row, dict) or not isinstance(row.get('email'), str):
            raise ValueError('Bulk-adjust skipped report has an unexpected shape')
        actual_skips.append(row['email'])
    actual_skips = sorted(set(actual_skips))
except Exception as exc:
    print(f'Verification could not parse API data: {exc}', file=sys.stderr)
    raise SystemExit(2)

expiry_total = expiry_ok = quota_total = quota_ok = client_ok = 0
for email in candidates:
    old = before.get(email)
    new = after.get(email)
    if old is None or new is None:
        print(f'Client missing before/after operation: {email}', file=sys.stderr)
        continue
    this_ok = True
    if days:
        if old['expiry'] != 0:
            expiry_total += 1
            expected = old['expiry'] + expiry_ms if old['expiry'] > 0 else old['expiry'] - expiry_ms
        else:
            expected = 0
        if new['expiry'] == expected:
            if old['expiry'] != 0: expiry_ok += 1
        else:
            this_ok = False
            print(f'Expiry mismatch for {email}: expected {expected}, got {new["expiry"]}', file=sys.stderr)
    if add_bytes:
        if old['total'] != 0:
            quota_total += 1
            expected = old['total'] + add_bytes
        else:
            expected = 0
        if new['total'] == expected:
            if old['total'] != 0: quota_ok += 1
        else:
            this_ok = False
            print(f'Quota mismatch for {email}: expected {expected}, got {new["total"]}', file=sys.stderr)
    if this_ok: client_ok += 1

extra_skips = sorted(set(actual_skips) - set(expected_skips))
missing_skips = sorted(set(expected_skips) - set(actual_skips))
print(f'Post-change verification: {client_ok}/{len(candidates)} candidate clients match expected fields.')
if days: print(f'Expiry fields verified: {expiry_ok}/{expiry_total}.')
if add_bytes: print(f'Quota fields verified: {quota_ok}/{quota_total}; added {add_bytes} bytes per finite quota.')
print(f'API skipped report: actual={len(actual_skips)}, expected for unlimited/unselected fields={len(expected_skips)}.')
if extra_skips: print(f'Unexpected API skips: {", ".join(extra_skips[:10])}', file=sys.stderr)
if missing_skips: print(f'Expected skip entries missing from API report: {", ".join(missing_skips[:10])}', file=sys.stderr)
raise SystemExit(0 if client_ok == len(candidates) and not extra_skips and not missing_skips else 1)
PY
then
  die "Post-change validation found a mismatch. Pending marker kept; do not rerun until reconciled. Backup: $BACKUP_PATH (API adjusted=$ADJUSTED_COUNT, skipped=$SKIPPED_COUNT)"
fi

if [[ "$ADJUSTED_COUNT" != "$CANDIDATE_COUNT" ]]; then
  die "API adjusted count mismatch (candidates=$CANDIDATE_COUNT, adjusted=$ADJUSTED_COUNT, skipped=$SKIPPED_COUNT). Pending marker kept; inspect before retrying. Backup: $BACKUP_PATH"
fi

{
  printf 'completed_utc=%s\n' "$(date -u '+%Y%m%dT%H%M%SZ')"
  printf 'mode=%s\n' "$MODE"
  printf 'days=%s\n' "$DAYS"
  printf 'gib=%s\n' "$GB"
  printf 'clients_updated=%s\n' "$ADJUSTED_COUNT"
  printf 'api_skipped=%s\n' "$SKIPPED_COUNT"
  printf 'database=%s\n' "$DB_BACKEND_LABEL"
  printf 'backup_sha256=%s\n' "$BACKUP_SHA256"
  printf 'backup=%s\n' "$BACKUP_PATH"
  printf 'result=success\n'
} > "$LAST_SUCCESS"
chmod 0600 "$LAST_SUCCESS"
rm -f -- "$PENDING_FILE"
log "SUCCESS: mode=$MODE; updated_clients=$ADJUSTED_COUNT; days_added=$DAYS; GiB_added=$GB; API_skipped=$SKIPPED_COUNT; requested fields verified."
log "Backup retained at: $BACKUP_PATH"
log "Operation recorded at: $LAST_SUCCESS"
