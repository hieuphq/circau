#!/usr/bin/env bash
set -euo pipefail

# ─── Defaults ────────────────────────────────────────────────────────────────
CONFIG_PATH="${HOME}/.config/circau/credentials.json"
OPENAI_TARGET="${HOME}/.local/share/opencode/auth.json"
CODEX_TARGET="${HOME}/.codex/auth.json"
RESET_AT=""
STATUS_ONLY=0
VERBOSE=0
SUBCOMMAND=""

# ─── Helpers ─────────────────────────────────────────────────────────────────
log()   { echo "[circau] $*" >&2; }
debug() { [[ $VERBOSE -eq 1 ]] && echo "[circau] DEBUG $*" >&2 || true; }
die()   { log "ERROR: $*"; exit 1; }
hr()    { echo "  ────────────────────────────────────────"; }

yn() {
  # portable y/n helper: yn "prompt" [default=n] → returns 0 for yes, 1 for no
  local prompt="$1" default="${2:-n}"
  local hint; [[ "$default" == "y" ]] && hint="[Y/n]" || hint="[y/N]"
  printf "  %s %s " "$prompt" "$hint"
  read -r reply
  reply="$(echo "${reply:-$default}" | tr '[:upper:]' '[:lower:]')"
  [[ "$reply" == "y" ]]
}

mask_email() {
  local email="$1" user domain
  user="${email%%@*}"; domain="${email#*@}"
  if [[ ${#user} -le 2 ]]; then echo "${user}***@${domain}"
  else echo "${user:0:1}***${user: -1}@${domain}"; fi
}

to_epoch() {
  local dt="$1"
  if date --version >/dev/null 2>&1; then
    date -d "$dt" +%s 2>/dev/null || die "Cannot parse datetime: '$dt'"
  else
    date -j -f "%Y-%m-%dT%H:%M:%S" "$dt" +%s 2>/dev/null \
      || date -j -f "%Y-%m-%d %H:%M:%S" "$dt" +%s 2>/dev/null \
      || date -j -f "%Y-%m-%d %H:%M" "$dt" +%s 2>/dev/null \
      || die "Cannot parse datetime: '$dt'  (use: 'YYYY-MM-DD HH:MM:SS')"
  fi
}

to_iso() {
  local dt="$1"
  if date --version >/dev/null 2>&1; then
    date -u -d "$dt" +"%Y-%m-%dT%H:%M:%SZ"
  else
    date -u -j -f "%Y-%m-%d %H:%M:%S" "$dt" +"%Y-%m-%dT%H:%M:%SZ" 2>/dev/null \
      || date -u -j -f "%Y-%m-%dT%H:%M:%S" "$dt" +"%Y-%m-%dT%H:%M:%SZ"
  fi
}

now_epoch() { date +%s; }
now_iso()   { date -u +"%Y-%m-%dT%H:%M:%SZ"; }

atomic_write() {
  local dest="$1" content="$2" dir tmp
  dir="$(dirname "$dest")"
  mkdir -p "$dir"
  tmp="$(mktemp "${dir}/.circau-tmp.XXXXXX")"
  trap 'rm -f "$tmp"' EXIT
  printf '%s' "$content" > "$tmp"
  chmod 0600 "$tmp"
  mv -f "$tmp" "$dest"
  trap - EXIT
  debug "atomic_write → $dest"
}

is_on_cooldown() {
  local until="$1"
  [[ "$until" == "null" || -z "$until" ]] && return 1
  local epoch; epoch="$(to_epoch "$until")" || return 1
  [[ $(now_epoch) -lt $epoch ]]
}

time_until() {
  local epoch; epoch="$(to_epoch "$1")" || { echo "unknown"; return; }
  local delta=$(( epoch - $(now_epoch) ))
  if   [[ $delta -le 0 ]];    then echo "now"
  elif [[ $delta -lt 60 ]];   then echo "${delta}s"
  elif [[ $delta -lt 3600 ]]; then echo "$(( delta/60 ))m $(( delta%60 ))s"
  else echo "$(( delta/3600 ))h $(( (delta%3600)/60 ))m"; fi
}

# Read the JWT email claim from a codex auth.json file
extract_email_from_auth() {
  local file="$1"
  local email id_token payload
  email="$(jq -r '.tokens.account_id // .email // empty' "$file" 2>/dev/null || true)"
  if [[ -z "$email" ]]; then
    id_token="$(jq -r '.tokens.id_token // empty' "$file" 2>/dev/null || true)"
    if [[ -n "$id_token" ]]; then
      payload="$(echo "$id_token" | cut -d. -f2 \
        | awk '{ n=length($0)%4; if(n==2) pad="=="; else if(n==3) pad="="; else pad=""; print $0 pad }' \
        | base64 -d 2>/dev/null || true)"
      email="$(echo "$payload" | jq -r '.email // empty' 2>/dev/null || true)"
    fi
  fi
  echo "$email"
}

require_config() {
  [[ -f "$CONFIG_PATH" ]] \
    || die "Config not found: $CONFIG_PATH\n  Run 'circau init' to set up."
}

require_arg() {
  [[ $# -ge 2 && -n "${2:-}" ]] || die "Option '$1' requires an argument."
}

# ─── Help ────────────────────────────────────────────────────────────────────
usage() {
  cat <<'EOF'

  circau — round-robin rotation of OpenAI/Codex credentials

  USAGE
    circau [subcommand] [options]

  SUBCOMMANDS
    init              First-time setup. Creates credentials.json by reading
                      your existing auth files and prompting for account info.

    add               Add a new account. Prompts you to run 'codex login',
                      then captures the resulting credentials automatically.

    remove <email>    Remove an account by email address.

    status            Show all accounts with their current state (alias: -s).

  ROTATION (default, no subcommand)
    circau                     Rotate to the next available account.
    circau -r "2026-04-22 18:00"
                                    Rotate and mark the current account as
                                    rate-limited until the given datetime.
                                    Accepts: 'YYYY-MM-DD HH:MM:SS' or ISO-8601.

  OPTIONS
    -c, --config PATH       Path to credentials.json
                            Default: ~/.config/circau/credentials.json
    -o, --openai-target PATH
                            Where to write active OpenAI creds
                            Default: ~/.local/share/opencode/auth.json
    -d, --codex-target PATH
                            Where to write active Codex creds
                            Default: ~/.codex/auth.json
    -r, --reset-at DATETIME Mark current account on cooldown until DATETIME
    -s, --status            Show account status table (same as 'status')
    -v, --verbose           Debug output
    -h, --help              Show this help

  EXAMPLES
    circau init
    circau add
    circau remove user@example.com
    circau status
    circau
    circau -r "2026-04-22 18:00:00"

EOF
  exit 0
}

# ─── Parse subcommand + flags ────────────────────────────────────────────────
if [[ $# -gt 0 && "$1" != -* ]]; then
  SUBCOMMAND="$1"; shift
fi

POSITIONAL_ARGS=()
while [[ $# -gt 0 ]]; do
  case "$1" in
    -c|--config)        require_arg "$1" "${2:-}"; CONFIG_PATH="$2";    shift 2 ;;
    -o|--openai-target) require_arg "$1" "${2:-}"; OPENAI_TARGET="$2";  shift 2 ;;
    -d|--codex-target)  require_arg "$1" "${2:-}"; CODEX_TARGET="$2";   shift 2 ;;
    -r|--reset-at)      require_arg "$1" "${2:-}"; RESET_AT="$2";       shift 2 ;;
    -s|--status)        STATUS_ONLY=1; shift ;;
    -v|--verbose)       VERBOSE=1;     shift ;;
    -h|--help)          usage ;;
    -*)
      die "Unknown option: $1  (run 'circau -h' for help)"
      ;;
    *)
      if [[ -n "$SUBCOMMAND" ]]; then
        POSITIONAL_ARGS+=("$1")
        shift
      else
        die "Unknown option: $1  (run 'circau -h' for help)"
      fi
      ;;
  esac
done
if [[ ${#POSITIONAL_ARGS[@]} -gt 0 ]]; then
  set -- "${POSITIONAL_ARGS[@]}"
else
  set --
fi

# ─── Preflight ───────────────────────────────────────────────────────────────
command -v jq >/dev/null 2>&1 \
  || die "'jq' is required. Install: brew install jq"

# ═════════════════════════════════════════════════════════════════════════════
# SUBCOMMAND: init
# ═════════════════════════════════════════════════════════════════════════════
cmd_init() {
  echo ""
  echo "  circau init"
  hr

  if [[ -f "$CONFIG_PATH" ]]; then
    yn "Config already exists at $CONFIG_PATH. Overwrite?" "n" \
      || { echo "  Aborted."; exit 0; }
    echo ""
  fi

  mkdir -p "$(dirname "$CONFIG_PATH")"

  local detected_email=""
  [[ -f "$CODEX_TARGET" ]] && detected_email="$(extract_email_from_auth "$CODEX_TARGET")"

  local accounts_json="[]" first_email="" account_num=1

  while true; do
    echo "  Account #${account_num}"
    hr

    if [[ -n "$detected_email" && $account_num -eq 1 ]]; then
      printf "  Email [%s]: " "$detected_email"
      read -r input_email
      input_email="${input_email:-$detected_email}"
    else
      printf "  Email: "
      read -r input_email
    fi

    [[ -n "$input_email" ]] || { echo "  No email entered — done."; break; }
    [[ $account_num -eq 1 ]] && first_email="$input_email"

    local codex_blob="null" openai_blob="null"

    if [[ $account_num -eq 1 ]]; then
      if [[ -f "$CODEX_TARGET" ]]; then
        if yn "Import Codex creds from $CODEX_TARGET?" "y"; then
          codex_blob="$(cat "$CODEX_TARGET")"
          echo "  ✓ Codex credentials imported."
        fi
      else
        echo "  (No Codex auth file at $CODEX_TARGET — skipping)"
      fi

      if [[ -f "$OPENAI_TARGET" ]]; then
        local has_openai
        has_openai="$(jq -r '.openai // empty' "$OPENAI_TARGET" 2>/dev/null || true)"
        if [[ -n "$has_openai" ]]; then
          if yn "Import OpenAI creds from $OPENAI_TARGET?" "y"; then
            openai_blob="$(jq '.openai' "$OPENAI_TARGET")"
            echo "  ✓ OpenAI credentials imported."
          fi
        fi
      else
        echo "  (No OpenAI auth file at $OPENAI_TARGET — skipping)"
      fi
    else
      echo "  (credentials for additional accounts can be added via 'circau add')"
    fi

    local entry
    entry="$(jq -n \
      --arg email "$input_email" \
      --argjson codex "$codex_blob" \
      --argjson openai "$openai_blob" \
      '{email:$email, isActive:true,
        status:{rateLimitedUntil:null, lastUsedAt:null},
        openai:$openai, codex:$codex}')"

    accounts_json="$(jq --argjson e "$entry" '. + [$e]' <<< "$accounts_json")"
    echo "  ✓ Account added."
    echo ""

    yn "Add another account?" "n" || break
    echo ""
    (( account_num++ )) || true
  done

  [[ "$(jq 'length' <<< "$accounts_json")" -gt 0 ]] \
    || die "No accounts added. Nothing written."

  local final
  final="$(jq -n \
    --arg active "$first_email" \
    --argjson accounts "$accounts_json" \
    '{openai_codex:{activeEmail:$active, accounts:$accounts}}')"

  atomic_write "$CONFIG_PATH" "$final"

  echo ""
  echo "  ✓ Config written to $CONFIG_PATH"
  echo "  $(jq '.openai_codex.accounts|length' <<< "$final") account(s) registered."
  echo ""
  echo "  Next steps:"
  echo "    circau status    — verify accounts"
  echo "    circau add       — add more accounts"
  echo "    circau           — rotate"
  echo ""
}

# ═════════════════════════════════════════════════════════════════════════════
# SUBCOMMAND: add
# ═════════════════════════════════════════════════════════════════════════════
cmd_add() {
  require_config
  local creds; creds="$(cat "$CONFIG_PATH")"

  echo ""
  echo "  circau add"
  hr
  echo "  This will log in to a new account and add it to your rotation."
  echo ""
  echo "  Step 1: In a separate terminal, run:"
  echo ""
  echo "    codex login"
  echo ""
  echo "  Log in with the new account, then come back here."
  echo ""
  printf "  Press Enter when codex login is complete... "
  read -r

  # Read the new credentials from the codex auth file
  [[ -f "$CODEX_TARGET" ]] \
    || die "No auth file found at $CODEX_TARGET after login."

  local new_codex_blob; new_codex_blob="$(cat "$CODEX_TARGET")"
  local detected_email; detected_email="$(extract_email_from_auth "$CODEX_TARGET")"

  echo ""
  if [[ -n "$detected_email" ]]; then
    printf "  Email [detected: %s]: " "$detected_email"
  else
    printf "  Email for this account: "
  fi
  read -r input_email
  input_email="${input_email:-$detected_email}"
  [[ -n "$input_email" ]] || die "Email is required."

  # Check for duplicates
  local exists
  exists="$(jq --arg e "$input_email" \
    '[.openai_codex.accounts[].email] | index($e) != null' <<< "$creds")"
  [[ "$exists" == "true" ]] && die "Account '$input_email' already exists. Use 'circau status' to view accounts."

  local openai_blob="null"
  if [[ -f "$OPENAI_TARGET" ]]; then
    local has_openai
    has_openai="$(jq -r '.openai // empty' "$OPENAI_TARGET" 2>/dev/null || true)"
    if [[ -n "$has_openai" ]]; then
      if yn "Also import OpenAI creds from $OPENAI_TARGET?" "y"; then
        openai_blob="$(jq '.openai' "$OPENAI_TARGET")"
        echo "  ✓ OpenAI credentials imported."
      fi
    fi
  fi

  # Build the new account entry
  local entry
  entry="$(jq -n \
    --arg email "$input_email" \
    --argjson codex "$new_codex_blob" \
    --argjson openai "$openai_blob" \
    '{email:$email, isActive:true,
      status:{rateLimitedUntil:null, lastUsedAt:null},
      openai:$openai, codex:$codex}')"

  # Append to accounts and save
  local updated
  updated="$(jq --argjson e "$entry" \
    '.openai_codex.accounts += [$e]' <<< "$creds")"
  atomic_write "$CONFIG_PATH" "$updated"

  # Restore the previously active account's creds to the codex target
  local active_email; active_email="$(jq -r '.openai_codex.activeEmail' <<< "$creds")"
  local active_codex
  active_codex="$(jq --arg e "$active_email" \
    '.openai_codex.accounts[] | select(.email==$e) | .codex' <<< "$creds")"

  if [[ "$active_codex" != "null" && -n "$active_codex" ]]; then
    atomic_write "$CODEX_TARGET" "$active_codex"
    echo "  ✓ Restored active account creds to $CODEX_TARGET"
  fi

  echo ""
  echo "  ✓ Added $(mask_email "$input_email") to rotation."
  local total; total="$(jq '.openai_codex.accounts|length' <<< "$updated")"
  echo "  Total accounts: $total"
  echo ""
  echo "  Run 'circau status' to verify."
  echo ""
}

# ═════════════════════════════════════════════════════════════════════════════
# SUBCOMMAND: remove
# ═════════════════════════════════════════════════════════════════════════════
cmd_remove() {
  require_config
  local target_email="${1:-}"
  [[ -n "$target_email" ]] || die "Usage: circau remove <email>"

  local creds; creds="$(cat "$CONFIG_PATH")"

  # Check account exists
  local exists
  exists="$(jq --arg e "$target_email" \
    '[.openai_codex.accounts[].email] | index($e) != null' <<< "$creds")"
  [[ "$exists" == "true" ]] || die "Account '$target_email' not found."

  # Prevent removing the currently active account
  local active_email; active_email="$(jq -r '.openai_codex.activeEmail' <<< "$creds")"
  if [[ "$target_email" == "$active_email" ]]; then
    die "Cannot remove the currently active account.\n  Run 'circau' first to switch away, then remove."
  fi

  local total; total="$(jq '.openai_codex.accounts|length' <<< "$creds")"
  if [[ $total -le 1 ]]; then
    die "Cannot remove the only account."
  fi

  echo ""
  yn "Remove $(mask_email "$target_email") from rotation?" "n" \
    || { echo "  Aborted."; exit 0; }

  local updated
  updated="$(jq --arg e "$target_email" \
    'del(.openai_codex.accounts[] | select(.email==$e))' <<< "$creds")"
  atomic_write "$CONFIG_PATH" "$updated"

  local remaining; remaining="$(jq '.openai_codex.accounts|length' <<< "$updated")"
  echo "  ✓ Removed $(mask_email "$target_email")."
  echo "  Remaining accounts: $remaining"
  echo ""
}

# ═════════════════════════════════════════════════════════════════════════════
# SUBCOMMAND: status
# ═════════════════════════════════════════════════════════════════════════════
cmd_status() {
  require_config
  local creds; creds="$(cat "$CONFIG_PATH")"
  local active_email; active_email="$(jq -r '.openai_codex.activeEmail' <<< "$creds")"
  local account_count; account_count="$(jq '.openai_codex.accounts|length' <<< "$creds")"

  echo ""
  printf "  %-1s %-32s %-10s %-22s %s\n" "" "ACCOUNT" "STATE" "COOLDOWN UNTIL" "LAST USED"
  hr
  for i in $(seq 0 $(( account_count - 1 ))); do
    local email is_active rlu last_used state reset_display marker
    email="$(jq -r ".openai_codex.accounts[$i].email" <<< "$creds")"
    is_active="$(jq -r ".openai_codex.accounts[$i].isActive" <<< "$creds")"
    rlu="$(jq -r ".openai_codex.accounts[$i].status.rateLimitedUntil // \"null\"" <<< "$creds")"
    last_used="$(jq -r ".openai_codex.accounts[$i].status.lastUsedAt // \"-\"" <<< "$creds")"

    if [[ "$is_active" != "true" ]]; then
      state="disabled"
    elif is_on_cooldown "$rlu"; then
      state="cooldown"
    else
      state="ready"
    fi

    reset_display="-"
    [[ "$state" == "cooldown" ]] && reset_display="$rlu ($(time_until "$rlu"))"

    marker=" "
    [[ "$email" == "$active_email" ]] && marker="▶"

    printf "  %-1s %-32s %-10s %-22s %s\n" \
      "$marker" "$email" "$state" "$reset_display" "$last_used"
  done
  echo ""
}

# ─── Dispatch subcommand ─────────────────────────────────────────────────────
case "${SUBCOMMAND}" in
  init)   cmd_init;                 exit 0 ;;
  add)    cmd_add;                  exit 0 ;;
  remove) cmd_remove "${1:-}";      exit 0 ;;
  status) cmd_status;               exit 0 ;;
  "")     ;; # fall through to rotation
  *)      die "Unknown subcommand: '$SUBCOMMAND'  (run 'circau -h' for help)" ;;
esac

# Handle -s / --status flag as alias for status subcommand
if [[ $STATUS_ONLY -eq 1 ]]; then
  cmd_status
  exit 0
fi

# ═════════════════════════════════════════════════════════════════════════════
# DEFAULT: rotate
# ═════════════════════════════════════════════════════════════════════════════
require_config

# ─── Read config ─────────────────────────────────────────────────────────────
creds="$(cat "$CONFIG_PATH")"
jq -e '.openai_codex' <<< "$creds" >/dev/null 2>&1 \
  || die "credentials.json is missing 'openai_codex' section"

account_count="$(jq '.openai_codex.accounts|length' <<< "$creds")"
[[ $account_count -gt 0 ]] || die "No accounts in credentials.json"

active_email="$(jq -r '.openai_codex.activeEmail' <<< "$creds")"
debug "active=$(mask_email "$active_email") total=$account_count"

# ─── Find current index ───────────────────────────────────────────────────────
current_index=-1
for i in $(seq 0 $(( account_count - 1 ))); do
  em="$(jq -r ".openai_codex.accounts[$i].email" <<< "$creds")"
  [[ "$em" == "$active_email" ]] && { current_index=$i; break; }
done
debug "currentIndex=$current_index"

# ─── Mark current account on cooldown if --reset-at given ────────────────────
if [[ -n "$RESET_AT" && $current_index -ge 0 ]]; then
  local_epoch="$(to_epoch "$RESET_AT")"
  [[ $local_epoch -gt $(now_epoch) ]] \
    || die "--reset-at '$RESET_AT' is in the past."

  reset_iso="$(to_iso "$RESET_AT")"
  creds="$(jq --arg iso "$reset_iso" --argjson idx "$current_index" \
    '.openai_codex.accounts[$idx].status.rateLimitedUntil = $iso' <<< "$creds")"
  log "$(mask_email "$active_email") on cooldown until $reset_iso ($(time_until "$reset_iso"))"
fi

# ─── Round-robin to next available account ───────────────────────────────────
next_index=-1
for offset in $(seq 1 "$account_count"); do
  candidate=$(( (current_index + offset) % account_count ))
  ia="$(jq -r ".openai_codex.accounts[$candidate].isActive" <<< "$creds")"
  [[ "$ia" == "true" ]] || { debug "skip[$candidate]: disabled"; continue; }

  rlu="$(jq -r ".openai_codex.accounts[$candidate].status.rateLimitedUntil // \"null\"" <<< "$creds")"
  if is_on_cooldown "$rlu"; then
    debug "skip[$candidate]: cooldown until $rlu ($(time_until "$rlu"))"
    continue
  fi

  next_index=$candidate
  break
done

[[ $next_index -ge 0 ]] \
  || { log "All accounts are disabled or on cooldown. Run 'circau status' to check."; exit 1; }

next_email="$(jq -r ".openai_codex.accounts[$next_index].email" <<< "$creds")"
debug "selected[$next_index]=$(mask_email "$next_email")"

# ─── Stamp lastUsedAt and update activeEmail ──────────────────────────────────
creds="$(jq --arg ts "$(now_iso)" --argjson idx "$next_index" \
  '.openai_codex.accounts[$idx].status.lastUsedAt = $ts' <<< "$creds")"

updated="$(jq --arg email "$next_email" '.openai_codex.activeEmail = $email' <<< "$creds")"
atomic_write "$CONFIG_PATH" "$updated"

# ─── Write OpenAI target ──────────────────────────────────────────────────────
openai_blob="$(jq ".openai_codex.accounts[$next_index].openai" <<< "$updated")"
if [[ "$openai_blob" != "null" ]]; then
  existing="{}"; [[ -f "$OPENAI_TARGET" ]] && existing="$(cat "$OPENAI_TARGET")"
  atomic_write "$OPENAI_TARGET" "$(jq --argjson b "$openai_blob" '.openai=$b' <<< "$existing")"
  debug "OpenAI target written"
fi

# ─── Write Codex target ───────────────────────────────────────────────────────
codex_blob="$(jq ".openai_codex.accounts[$next_index].codex" <<< "$updated")"
if [[ "$codex_blob" != "null" ]]; then
  atomic_write "$CODEX_TARGET" "$codex_blob"
  debug "Codex target written"
fi

# ─── Done ────────────────────────────────────────────────────────────────────
log "rotated: $(mask_email "$active_email") → $(mask_email "$next_email")  ($((next_index+1)) of $account_count)"
