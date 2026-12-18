# hermes-shmulsidian

A [Hermes Agent](https://hermes-agent.nousresearch.com) memory provider plugin backed by a local [shmulsidian](https://github.com/cabanashmul/shmulsidian) Obsidian vault.

## What It Does

Replaces Hermes's built-in memory system with persistent knowledge stored in your Obsidian vault:

- **System prompt injection** — MEMORY.md vault index is injected into every session
- **Hybrid search** — FTS5 keyword + sqlite-vec semantic search over all vault notes
- **Memory mirroring** — built-in memory writes are replicated as vault notes
- **Vault-native notes** — created notes follow the vault's frontmatter conventions (id, tags, created, type, related)
- **4 tools** — `shmulsidian_search`, `shmulsidian_read`, `shmulsidian_create`, `shmulsidian_list`

## Setup

### NixOS (via cabanashmul)

Add as a flake input in `cabanashmul/flake.nix`:

```nix
hermes-shmulsidian.url = "github:shmul95/hermes-shmulsidian";
hermes-shmulsidian.inputs.nixpkgs.follows = "nixpkgs";
```

Import the NixOS module in `nixos/hermes.nix`:

```nix
imports = [
  inputs.hermes-agent.nixosModules.default
  inputs.hermes-shmulsidian.nixosModules.default
];
```

### Manual

```bash
# Copy the plugin
cp -r plugin/ ~/.hermes/plugins/shmulsidian/

# Install Python dependencies
pip install sqlite-vec fastembed

# Set vault path (default: ~/shmulsidian)
export SHMULSIDIAN_VAULT_PATH=~/shmulsidian

# Enable in config
hermes config set memory.provider shmulsidian
```

## Configuration

| Env var | Default | Description |
|---------|---------|-------------|
| `SHMULSIDIAN_VAULT_PATH` | `~/shmulsidian` | Path to the Obsidian vault |

## Requirements

- Python packages: `sqlite-vec`, `fastembed` (for semantic search)
- Falls back to FTS5-only keyword search if sqlite-vec/fastembed are unavailable
- A shmulsidian-structured Obsidian vault (PARA folders, MEMORY.md)

## Tools

| Tool | Description |
|------|-------------|
| `shmulsidian_search` | Hybrid search (semantic + keyword) over vault notes |
| `shmulsidian_read` | Read a note by vault-relative path |
| `shmulsidian_create` | Create a new note with frontmatter |
| `shmulsidian_list` | List notes, optionally filtered by folder |

## Home Manager

Import `hermes-shmulsidian.homeManagerModules.default` (alias `homeModules.default`) and set:

- `programs.hermes-shmulsidian.enable` — registers the plugin in `services.hermes-agent.extraPlugins` and installs the Hermes CLI.
- `programs.hermes-shmulsidian.package` — plugin package (defaults to `packages.<system>.default`).
- `programs.hermes-shmulsidian.vaultPath` — sets `SHMULSIDIAN_VAULT_PATH`; null keeps the `~/shmulsidian` default.
- `programs.hermes-shmulsidian.shmulsidian.enable` — also enables the shmulsidian vault CLI and scripts (`programs.shmulsidian`, from `shmulsidian-pack`) and forwards `vaultPath` to it. Both bridges use `mkDefault`, so the pack's own options stay writable.

The module imports hermes-agent's Home Manager module itself, so the host must not import it a second time.
Provider selection (`services.hermes-agent.settings.memory.provider = "shmulsidian"`) and the daemon are host settings and are not configured here.
Without a host-provisioned venv (`SHMULSIDIAN_VENV`), search falls back to FTS5 keyword only.

The pack module is imported by this module and carries a module key, so importing it from another module as well (for example shmulcode) is safe. To keep one copy of the pack in a parent flake, follow it from every consumer:

```nix
inputs.shmulsidian-pack.url = "github:shmul95/shmulsidian-pack";
inputs.hermes-shmulsidian.inputs.shmulsidian-pack.follows = "shmulsidian-pack";
inputs.shmulcode.inputs.shmulsidian-pack.follows = "shmulsidian-pack";
```

## NixOS modules

`nixosModules.default` is unchanged (plugin + isolated venv unit). Two further modules are separate outputs and do nothing unless their own `enable` is set. Neither imports hermes-agent's NixOS module: like `default`, they need the consumer to import `hermes-agent.nixosModules.default` itself.

### `nixosModules.container`

`services.hermes-shmulsidian.container.enable` turns on the generic Hermes container scaffolding: the `local-extract` (free `web_extract`) and `vault-perms` plugins, `settings.memory.provider`, `settings.web`, `settings.plugins.enabled`, `settings.platform_toolsets.cron`, the `discord.py` and `ddgs` Python extras, `container.enable`, and the host CA bundle mount. It requires `nixosModules.default` as well (asserted), which adds the shmulsidian plugin; the resulting `extraPlugins` order is `local-extract, vault-perms, hermes-shmulsidian` without any `mkForce`.

The host keeps: secrets and their mounts, workspace and vault paths, DNS and `gai.conf`, model and fallback providers, Discord settings, and tuning values.

### `nixosModules.general`

`services.hermes-shmulsidian.general` runs Hermes as a host service for one user (no container):

- `enable`
- `user` (required, no default)
- `apiKeyFile` (required, no default): runtime path of a file holding the raw XAI key. It is read at activation time and never copied into the store, so the module declares no secrets.
- `model.provider`, `model.default`: written to the seeded `config.yaml` only when it does not exist.
- `stateDir` (default `/home/<user>/.local/state/hermes`)

Which parts of the original host files moved and which stayed is classified in the spine vault note `02_Projects/spine/GSD/phases/14-dependency-tree-restructure/14-HERMES-SPLIT.md`.

## Tests

`nix build .#checks.x86_64-linux.split` evaluates both modules in fixture NixOS systems, compares them against the host's original files (`tests/fixtures/hosts`), and checks that existing consumers of `nixosModules.default` and the Home Manager options are unchanged (`tests/fixtures/*-main.json`, recorded by `tests/record-fixtures.sh` from the pre-change commit). `tests/mutate-check.sh` proves the check goes red for planted defects.
