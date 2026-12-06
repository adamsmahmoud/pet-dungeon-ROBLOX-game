# Dungeon Critters

Roblox game, written as files on disk and synced into Studio by Rojo.
Follows the roblox-code skill; this file is the short version for this project.

## Layout

| Path | Becomes in Studio | What goes there |
| --- | --- | --- |
| `src/server/` | ServerScriptService.Server | `Main.server.luau` (the only Script) and `*Service` modules |
| `src/server/Core/` | (server only) | Pure logic players must never see: loot rolls, anti-cheat maths, `RateLimit` |
| `src/client/` | StarterPlayerScripts.Client | `Main.client.luau` (the only LocalScript) and `*Controller` modules |
| `src/shared/Core/` | ReplicatedStorage.Shared.Core | Pure logic both sides use; never touches `game`, an Instance, `task` or a service |
| `src/shared/Config/` | ReplicatedStorage.Shared.Config | Gameplay tunables (damage, health, cooldowns, prices), one file per system |
| `src/shared/Net.luau` | ReplicatedStorage.Shared.Net | Every RemoteEvent, declared once |
| `tests/` | (PC only) | One Lune `*.spec.luau` per Core module |
| `Packages/` | ReplicatedStorage.Packages | Wally packages (gitignored; `wally install` recreates them) |
| `ServerPackages/` | ServerScriptService.ServerPackages | Server-only Wally packages, e.g. ProfileStore (gitignored; players never download them) |

## Rules

- **`check.py` must pass before anything goes to Studio:**
  `python ~/.claude/skills/roblox-code/scripts/check.py .` (`python3` on Mac)
  Gates: format (StyLua), lint (Selene), types (luau-lsp), tests (Lune). A syntax error
  fails the first gate; `rojo build` alone would not catch it.
- Never edit scripts in Studio: Rojo overwrites them from these files.
- **The live game must play exactly like the Studio playtest.** Nothing ships as
  "Studio-only": a new animation is uploaded (Animation asset, `.rbxm` built by Rojo into
  `build/anims/`) and its id added to `AnimationConfig.Published` in the same change.
  Before calling a version done, check for anything that only works in Studio.
- Tool versions are pinned in `rokit.toml`. Packages are only added with the user's OK.

## Testing in Studio

1. In a terminal here: `rojo serve`
2. In Studio: Rojo plugin -> Connect.
3. Press Play. The Output should show `[Server] started` and `[Client] started`.
