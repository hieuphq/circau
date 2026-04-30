# circau

A single bash script that rotates your OpenAI and Codex credentials across multiple accounts in round-robin order. Useful for avoiding rate limits by cycling through a pool of accounts automatically.

Inspired by [lmquang/auth-rotate](https://github.com/lmquang/auth-rotate) — this is a zero-dependency bash reimplementation.

## Requirements

- macOS or Linux
- [`jq`](https://jqlang.github.io/jq/) — `brew install jq`

## Installation

```bash
make install
```

By default this installs `circau` to `/usr/local/bin/circau`. To install somewhere
else:

```bash
make install PREFIX="$HOME/.local"
```

Uninstall with:

```bash
make uninstall
```

## Getting Started

### 1. Initialize

Run this once to create your credentials file. It will auto-detect your current logged-in account from `~/.codex/auth.json`:

```bash
circau init
```

Follow the prompts to import your existing credentials and optionally register additional accounts.

### 2. Add more accounts

For each additional account, run `codex login` in a separate terminal to log in with that account, then:

```bash
circau add
```

The script captures the new credentials and restores your previously active account automatically — your current session is not interrupted.

### 3. Check status

```bash
circau status
```

```
    ACCOUNT                          STATE      COOLDOWN UNTIL         LAST USED
  ────────────────────────────────────────
▶   user1@gmail.com                  ready      -                      2026-04-22T10:30:00Z
    user2@gmail.com                  cooldown   2026-04-22T18:00:00Z   2026-04-22T09:00:00Z
    user3@gmail.com                  disabled   -                      -
```

- `▶` marks the currently active account
- `ready` — available for rotation
- `cooldown` — rate-limited, skipped until the reset time passes
- `disabled` — manually disabled via `isActive: false` in credentials.json

### 4. Rotate

```bash
circau
```

Advances to the next available account and writes the credentials to `~/.codex/auth.json` (and `~/.local/share/opencode/auth.json` if configured). Skips accounts on cooldown or disabled.

If the current account just hit a rate limit, pass the reset time so it gets skipped next time:

```bash
circau -r "2026-04-22 18:00:00"
```

## Commands

| Command                 | Description                                 |
| ----------------------- | ------------------------------------------- |
| `circau init`           | First-time setup                            |
| `circau add`            | Add a new account                           |
| `circau remove <email>` | Remove an account                           |
| `circau status`         | Show account status table                   |
| `circau`                | Rotate to the next account                  |
| `circau -r "DATETIME"`  | Rotate and mark current account on cooldown |

## Options

| Flag                       | Default                             | Description                                     |
| -------------------------- | ----------------------------------- | ----------------------------------------------- |
| `-c, --config PATH`        | `~/.config/circau/credentials.json` | Path to credentials file                        |
| `-o, --openai-target PATH` | `~/.local/share/opencode/auth.json` | Where to write OpenAI creds                     |
| `-d, --codex-target PATH`  | `~/.codex/auth.json`                | Where to write Codex creds                      |
| `-r, --reset-at DATETIME`  | —                                   | Mark current account on cooldown until DATETIME |
| `-s, --status`             | —                                   | Show status table (alias for `status`)          |
| `-v, --verbose`            | —                                   | Print debug output                              |
| `-h, --help`               | —                                   | Show help                                       |

## Credentials File

Located at `~/.config/circau/credentials.json`. Managed by the script — you generally don't need to edit it manually.

```json
{
  "openai_codex": {
    "activeEmail": "user1@gmail.com",
    "accounts": [
      {
        "email": "user1@gmail.com",
        "isActive": true,
        "status": {
          "rateLimitedUntil": null,
          "lastUsedAt": "2026-04-22T10:30:00Z"
        },
        "openai": { ... },
        "codex": { ... }
      }
    ]
  }
}
```

To disable an account without removing it, set `"isActive": false` in the file.

## Typical Workflow

```bash
# Hit a rate limit on the current account? Rotate away and set a cooldown:
circau -r "2026-04-22 18:00:00"

# Check what's available:
circau status

# Just rotate normally:
circau
```
