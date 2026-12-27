# magicbullet — Silent aim + magic bullet + bullet track

Universal aim-assist add-on for Roblox, built on `gui-library` (iOS 26 liquid glass UI). Three client-side layers, one target picked every frame, no game-specific offsets.

## Load

```lua
loadstring(game:HttpGet("https://raw.githubusercontent.com/kirty65/magicbullet/main/magicbullet.lua"))()
```

Fetches `gui-library` read-only from its own repo (never modified):

```lua
https://raw.githubusercontent.com/kirty65/gui-library/main/gui_library.lua
```

## Controls

| Control | Default | Notes |
|---|---|---|
| Enable magic bullet | off | keypicker `MB_Key`, default `MB2` |
| Activation | Hold key | Hold key / Toggle key / Always |
| Hit chance | 100 % | rolled once per frame; all layers agree |
| Team check | on | full team signature (Team object, attributes, Value objects, TeamColor) |
| Target NPCs | on | live Humanoid NPCs, nearest 24 |
| Show FOV circle | on | Drawing circle, ScreenGui fallback |
| Silent aim (mouse / ray hooks) | on | `mouse.Hit`, `Target`, `TargetSurface`, `UnitRay`; `Camera:ViewportPointToRay` / `ScreenPointToRay`; `Workspace:Raycast` and `FindPartOnRay*` from camera origin |
| Magic bullet (remote rewrite) | on | `__namecall` hook on `FireServer` / `InvokeServer` |
| Remote scope | Weapon remotes | Weapon remotes / All remotes |
| Retarget character instances | on | Instance args that are a character / Humanoid / body part are swapped to the target |
| Bullet track (steer projectiles) | on | unanchored projectiles steered by velocity, anchored moving ones by CFrame |
| Track radius | 400 studs | 50–2000 |
| Target mode | FOV | FOV / Distance |
| Target part | Head | Head / Body / HumanoidRootPart |
| FOV radius | 160 px | 10–800 |
| Max distance | 500 studs | 10–3000 |
| Lead prediction | on | per-target smoothed root velocity |
| Lead amount | 100 % | 0–200 |
| Projectile speed | 600 studs/s | 50–3000, used for lead time and steer speed |

## How the layers work

**Silent aim** — hooks the Mouse index and the instance namecall. While active, `mouse.Hit` returns the target position, `mouse.Target` the target part, `mouse.UnitRay` a ray from the camera to the target. Camera rays (`ViewportPointToRay`, `ScreenPointToRay`) and `Workspace` raycasts whose origin is within 5 studs of the camera are redirected to the target. Other origins pass through untouched.

**Magic bullet** — while active, outgoing `FireServer` / `InvokeServer` calls on weapon remotes are rewritten before they leave the client:

- `Vector3` with magnitude > 3 and farther than 15 studs from the camera (and 8 studs from your own character) — replaced with the target position. Origin args near the camera or muzzle are left alone.
- `Vector3` with magnitude <= 3 — treated as a direction and re-aimed at the target, length preserved.
- `CFrame` — moved to the target position, rotation preserved.
- `Vector2` inside the viewport — swapped for the target's screen point.
- `Instance` — a target character, Humanoid or body part is swapped for the selected target's equivalent.

Remote filter for "Weapon remotes": names containing weapon words (fire, shoot, bullet, projectile, attack, hit, damage, ray, beam, gun, weapon, punch, swing, slash, cast, throw, blast, etc.) and not blocked words (teleport, move, jump, chat, buy, shop, team, inventory, etc.). Generic remotes that carry a weapon string in the first three arguments are picked up too. "All remotes" rewrites every Fire/Invoke while active — sharp tool, map-movement style remotes can break.

**Bullet track** — `Workspace.DescendantAdded` feeds new BaseParts (max dimension 12 studs) into a bounded tracker. Unanchored ones are steered with `AssemblyLinearVelocity`, anchored ones are watched for movement and then moved by CFrame. Max 96 tracked, 4 s lifetime, dropped when out of range, parented away, or inside a character / Tool / Camera.

## Bench notes

- Client-side only. A game that validates hits **server-side** (server raycast, lag compensation, hit distance checks, rate limits) cannot be beaten from the client — remote rewrite only lands in places that trust client-supplied targets.
- `hookmetamethod`, `getnamecallmethod`, `newcclosure`, `getrawmetatable`, `setreadonly` are all guarded; missing ones disable that layer without erroring.
- Games overriding the camera or using `UserInputService:GetMouseLocation` for aim bypass the mouse hook — the remote rewrite layer still applies.
- Hooks are installed once at load and pass straight through when disabled or after unload; `Library:OnUnload` disconnects everything and removes FOV visuals.

## Files

- `magicbullet.lua` — the whole script.
- `README.md` — this file.
