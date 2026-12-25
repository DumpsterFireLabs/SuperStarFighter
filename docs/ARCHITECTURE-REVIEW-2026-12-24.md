# Super Star Fighter — architecture and code review

Reviewed 2026-12-24 at `8f14916`, release `0.1.0-beta.20`, protocol 53, packet format 18. This follows the [2026-11-09 review](ARCHITECTURE-REVIEW-2026-11-09.md), which looked at structure only. This one also looked for bugs, upgraded the engine, and lists features worth adding.

## Summary

- **The architecture is sound.** Server authority, shared simulation code, layering, and the replication path hold up. No rewrite is recommended.
- **Godot is upgraded from 4.7.2 to 4.8** in the same change as this document. Every gate that was run passes, and old and new builds can play together, so no protocol bump is needed.
- **Twelve bugs and gaps were found, and the first four are fixed** in the same change. Three affected players in ordinary matches. The fourth meant that running the tests overwrote the developer's own game settings.
- **Eight features are suggested.** Automatic reconnect and a recent-servers list give the most for the least work.

"Proven" means reproduced by running the code. "Read" means it follows from the code but was not executed.

## A. Bugs and gaps

| # | Finding | Impact | Size | Status |
| --- | --- | --- | --- | --- |
| A1 | Friends cannot join a match that started with NPC fill | High | M | **Fixed** |
| A2 | Fresh Rematch reshuffles teams after someone leaves | High | S | **Fixed** |
| A3 | The winner changes if they leave the results screen | High | S | **Fixed** |
| A4 | The unit suite overwrites the real settings file | High (developers) | S | **Fixed** |
| A5 | A damaged settings file stops all settings from saving | Medium | S | Proven |
| A6 | A damaged ban file silently unbans everyone | Medium | S | Proven |
| A7 | The match-loop CI gate has almost no time margin | Medium | S | Proven |
| A8 | Input sent before the handshake is answered without a rate limit | Medium | S | Read |
| A9 | Passive NPCs lay mines | Low | S | Proven |
| A10 | Behind a proxy, reconnecting clears the admin lockout | Low | S | Read |
| A11 | Rebinding gives no warning about a control already in use | Low | S | Read |
| A12 | Test runs in two worktrees can delete each other's files | Low | S | Proven |

### A1. Friends cannot join a match that started with NPC fill (fixed)

`ServerLobby.admit` refused with `SERVER_FULL` when every seat was taken and a match was active. NPC fill always takes every seat, so nobody could join until the match ended, although the spec says a late client becomes a spectator.

**Fixed:** during a match, only connected humans and held reconnect seats count toward the limit, so spectators can exceed the seat count. On return to the lobby they replace waiting NPCs.

Clients reject a roster above 32, so in a full 32-pilot match a joining spectator retires one NPC. The server picks the newest on the largest team, and refuses the join if that would empty a team or leave one competitor. LAN listings cap the NPC count, because clients drop a reply that exceeds the limit. Unmodified Beta 20 clients joined both a 4-seat and a 32-seat NPC match on the fixed server. Feature F3 builds on this.

### A2. Fresh Rematch reshuffles teams after someone leaves (fixed)

`ServerLobby.remove` reassigned automatic teams even during a match. The running match kept its own teams, but a fresh rematch is built from the lobby. With teams `{2:1, 3:2, 4:1, 5:2}`, pilot 3 leaving gave a rematch of `{2:1, 4:2, 5:1}`, which split partners 2 and 4.

**Fixed:** the lobby does not reassign teams while a match is active. Automatic teams balance again on return to the lobby. A rematch can therefore be uneven after a departure, which is what "same teams" promises.

### A3. The winner changes if they leave the results screen (fixed)

`MatchStateMachine.resolve_departures` awarded a forfeit whenever one participant or team remained, even in `MATCH_RESULT`. In a finished 1v1, the winner leaving made the loser the winner. The loser leaving sent a duplicate result.

**Fixed:** once results are shown, departures change neither the winner nor the scores. The results also stay open for spectators after every competitor has left. The client keeps showing the name of a winner who has left, and disables the rematch and extension buttons when too few competitors remain. A Beta 20 client on a fixed server shows "Pilot" and a number for a departed winner, and the server refuses a rematch that is no longer possible.

### A4. The unit suite overwrites the real settings file (fixed)

Tests that build a full client saved to `user://super_star_fighter_settings.cfg`, the file the game uses. A run replaced the pilot name, ship colour and pattern with test values.

**Fixed:** the runner points `SettingsStore.active_path` at the scratch folder, and the run fails if the real file changes. Close the game while testing, because a save from the game also trips that check.

### A5. A damaged settings file stops all settings from saving

If the file cannot be parsed, `SettingsStore.update` (`src/client/settings_store.gd:14`) refuses to write so that it can preserve the file. The player gets defaults, and nothing saves again until they delete the file by hand. The only sign is a log warning. `ConfigFile.save` also writes in place, so a crash during a save can cause the damage.

**Do:** save to a temporary file and rename it, as the ban list does. When parsing fails, move the file to `.bad`, start fresh, and tell the player.

### A6. A damaged ban file silently unbans everyone

`NetworkSessionOwner._load_blocked_sources` (`src/shared/network/network_session_owner.gd:503`) logs a warning and continues with no bans if the file is unreadable, invalid, or too large. The next ban then overwrites the old list. A truncated file with three bans loaded none.

**Do:** keep the damaged file under another name, show the failure in `status` and the admin panel, and refuse to overwrite it without confirmation.

### A7. The match-loop CI gate has almost no time margin

`tools/verify-match-loop.ps1` allows 35 seconds for two matches. On both engines the run randomly takes one of two paths. The second lobby return came at about tick 1,610 on the fast path and 2,000 on the slow one, where 2,100 ticks is the whole window. It timed out once here, when run beside four other gates.

**Do:** raise the wait and `--test-server-duration` to 60 seconds. The gate still ends as soon as both matches finish. Then find what differs between runs with the same match seed; randomly assigned peer IDs are the likely cause.

### A8. Input sent before the handshake is answered without a rate limit

`NetworkBridge._accept_input_packet` (`src/shared/network/network_bridge.gd:846`) sends a reliable reply and writes a warning for every packet from a peer that has not been admitted. The ten-second handshake timeout limits each connection, but one client can still make the server do that work thousands of times.

**Do:** drop these packets silently after the first, or disconnect the peer.

### A9. Passive NPCs lay mines

In `src/shared/combat/npc_pilot_controller.gd:236`, missiles and drones require `fire_duty > 0.0` but mines do not. The spec and manual say Passive never fires. **Do:** add the same check to mines.

### A10. Behind a proxy, reconnecting clears the admin lockout

Behind a proxy, each connection's source is `proxied:<peer_id>` (`network_session_owner.gd:406`), so failed in-game admin passwords are counted per connection. **Do:** add a server-wide limit on failed admin attempts when running behind a proxy.

### A11. Rebinding gives no warning about a control already in use

`InputProfileManager.rebind` (`src/client/input/input_profile_manager.gd:198`) accepts an input that another action already uses. Some sharing is intended, such as A/D for movement and spectating. **Do:** warn only when two actions are active in the same context.

### A12. Test runs in two worktrees can delete each other's files

Every run clears all of `user://test-scratch` when it starts and ends (`tests/support/test_context.gd:78`), and all worktrees share that folder. This caused a false ban-list failure during this review. **Do:** give each run its own subfolder and remove only that.

## B. Architecture

**Keep as is:** authority boundaries, prediction and reconciliation, delta and correction ordering, interpolation timing, LAN discovery validation, the update checker's URL allowlist, the bounded log writer, and the package audit.

| # | Item | Priority |
| --- | --- | --- |
| B1 | Split `client_main.gd` (1,332 lines) further. HUD status text is the next piece, as the last review said. Player-name and team lookups and the tick-to-seconds formula are repeated there and in the standings screen. | P2 |
| B2 | `lobby_screen_controller.gd` (1,044 lines) holds the lobby, match setup, and ship customisation. Move ship customisation out first. | P2 |
| B3 | Match start, operator restart, and fresh rematch set up a match in three places in `network_bridge.gd`. One shared function would keep them in step. | P2 |
| B4 | Remove unused client physics. `CombatShipView` is a `CharacterBody2D` whose `simulate()` nothing calls, and `ArenaView` builds wall and cover bodies that nothing queries. The shared simulation does all collision. | P3 |
| B5 | `RemoteAdminService` sends with blocking `put_data` (`src/server/remote_admin_service.gd:238`), so a stalled admin client could hold up the server tick. Read, not reproduced. | P3 |
| B6 | Volume sliders rewrite the settings file on every step of a drag. Save when the drag ends. | P3 |
| B7 | Snapshots include other pilots' ammunition and cooldowns, which a modified client could display. Decide whether that is acceptable for semi-competitive play. | P3 |
| B8 | Over plain `ws://`, a captured handshake lets an attacker guess the lobby password offline. Recommend `wss://` for internet play in the manual. | P3 |
| B9 | PowerShell and Python still duplicate the build and foundation gates (V1 in the last review). | P3 |

**Out-of-date documentation:**

- `ARENA-MECHANICS-ROADMAP.md` and the manual's limitations section say destructible cover is not built. Dead Freight's cargo has shipped.
- `design/maps.md`, `docs/README.md`, and the root `README.md` still describe a ten-map roster in places. There are twelve maps.

## C. Godot 4.8 upgrade

### What changed

- The engine pin, `ENGINE_VERSION`, `project.godot`, current documentation, and the engine licence notices (now 104 components).
- **Alt+Enter:** 4.8 adds its own Alt+Enter fullscreen shortcut. Combined with the game's, one press toggled twice and did nothing. The engine's shortcut is now off, and a unit test guards the setting.
- **Bootstrap:** both bootstrap tools cached Godot's checksum list without a version in the name, so anyone with 4.7.2 installed would have failed verification after the upgrade. The cached name now includes the version.
- **macOS engine:** 4.8 replaces the universal Mac editor download with separate Apple Silicon and Intel ones, so the bootstrap now picks by processor. It also replaces an older `Godot.app`, whose path is the same in every release.
- Two image import files gained the parameters 4.8 adds.

### Results on 4.8

| Check | Result |
| --- | --- |
| Unit suite | 22,882 passed, 0 failed |
| `verify-foundation` | Passed, 256 checks |
| Network, NPC lobby, hardening, server operations, lobby flow | Passed |
| Match loop, local host | Passed when run alone. Each failed once beside other gates: see A7, and a clash over the fixed LAN discovery port |
| 4.7.2 and 4.8 builds together | Completed matches in both directions |
| Rendering, 75 screens at 1280×720 and 3440×1440 | No layout or styling change found |
| Export and package audit | Windows, Linux x64 and macOS clients; Windows and Linux x64 servers |
| Launch of exported builds | Windows client and Windows server only |
| Overload benchmark, six alternating pairs | Median tick 13.7 ms against 15.1 ms; p95 20.1 ms against 23.0 ms |

The machine was in use during the benchmark, so read it as "no slower" rather than an exact gain.

### Not run, and follow-up

- Not run on 4.8: soak, impairment, dense replication, the `wss://` proxy check, Linux ARM64 exports, and the Linux and macOS builds on their own systems. The first CI run and the dispatched `extended` job cover most of these.
- The CPU reference in `tests/fixtures/performance/` was recorded on 4.7.2, and the comparison requires a matching engine. Record a new one on an idle machine.
- Each checkout needs `.\tools\bootstrap.ps1` once after merging. It downloads about 1.3 GB.
- Consider turning on `input_devices/joypads/ignore_joypad_on_unfocused_application`, new in 4.8, so a controller does not fly the ship while the game is in the background.

## D. Features that would fit

These respect the spec's scope limits: no accounts, matchmaking, chat, or progression. Ordered by value for effort.

| # | Feature | Why it fits | Size |
| --- | --- | --- | --- |
| F1 | **Automatic reconnect** with a countdown and a Rejoin button | The server already holds a seat for 90 seconds, but the player must reconnect by hand. No protocol change. | S–M |
| F2 | **Recent servers** list | Passwords are remembered per server, but the address resets to `127.0.0.1` at every launch. | S |
| F3 | **Take over an NPC's seat** at the next draft | Lets a late friend play instead of watching. Needs a spec change. | M |
| F4 | **Controller vibration**, with an off switch | Controllers are fully supported, but nothing vibrates. | S |
| F5 | **Saved match setups and lab builds** | Hosts and testers re-enter the same choices. Stored locally. | S |
| F6 | **Team pings** (attack, defend, help) | Team modes have no way to communicate, and chat is out of scope. Needs a protocol bump and rate limits. | M |
| F7 | **Match summary export** to a local file | The server already collects per-heat observations. Useful for organised play and balance work. | M |
| F8 | **Teleporter relays** | The one roadmap arena mechanic with no version shipped yet. Needs rules for flags, projectiles, and NPC routes first. | L |

Replays and automatic port forwarding would also help, but both are large and the manual lists them as deliberate limits.

## E. Suggested order

1. A7 and A9: small, isolated fixes.
2. A5 and A6 together, since both need the same safe-write and recovery approach.
3. F1 and F2, then F3 now that A1 is done.
4. A8, A10, A11, and A12, then the remaining B items as those files are touched.

## Scope

Nearly all shared, server, and client code was read, along with the build tools and CI workflows. The rest of the audio, settings, standings, and HUD camera controllers was read only in part. Card balance was not reviewed, and nobody playtested the game.
