--[[
    magicbullet.lua â€” Silent aim + magic bullet remote rewrite + bullet tracking
    for gui-library (iOS 26 liquid glass UI).

    Load:
        loadstring(game:HttpGet("https://raw.githubusercontent.com/kirty65/magicbullet/main/magicbullet.lua"))()

    Requires gui-library (fetched read-only from its own repo, never modified):
        https://raw.githubusercontent.com/kirty65/gui-library/main/gui_library.lua

    Layers (all optional, all share one target picked each frame):
      Silent aim   â€” mouse.Hit / Target / UnitRay + camera ray hooks, and
                     Workspace:Raycast / FindPartOnRay* redirected from camera origin.
      Magic bullet â€” __namecall hook on FireServer / InvokeServer rewrites Vector3,
                     CFrame, Vector2 and Instance target args to the selected target.
      Bullet track â€” watches Workspace.DescendantAdded for freshly spawned
                     projectiles; unanchored ones are steered by velocity, anchored
                     ones by CFrame.
]]

local REPO = "https://raw.githubusercontent.com/kirty65/gui-library/main/"
local Library = loadstring(game:HttpGet(REPO .. "gui_library.lua"))()

local Players = game:GetService("Players")
local RunService = game:GetService("RunService")
local UIS = game:GetService("UserInputService")
local Workspace = game:GetService("Workspace")

local LocalPlayer = Players.LocalPlayer
local mouse = LocalPlayer:GetMouse()

-- Config mirrored from the UI ------------------------------------------------------------------------------------------
local Cfg = {
    Enabled = false,
    Activation = "Hold key",           -- "Hold key" | "Toggle key" | "Always"
    TeamCheck = true,
    TargetNPCs = true,
    HitChance = 100,
    ShowFOV = true,
    TargetMode = "FOV",                -- "FOV" | "Distance"
    TargetPart = "Head",               -- "Head" | "Body" | "HumanoidRootPart"
    FOV = 160,
    MaxDistance = 500,
    Lead = true,
    LeadScale = 100,
    BulletSpeed = 600,
    SilentAim = true,
    MagicBullet = true,
    RemoteMode = "Weapon remotes",     -- "Weapon remotes" | "All remotes"
    RewriteInstances = true,
    BulletTrack = true,
    TrackRadius = 400,
}

local AUTO_REFRESH = 1
local NPC_SCAN_INTERVAL = 2
local NPC_SCAN_BUDGET = 500
local MAX_NPCS = 36
local MAX_AIM_NPCS = 24
local TEAM_REFRESH = 0.5
local RAY_ORIGIN_RADIUS = 5          -- ray origin this close to camera = shooter ray
local REMOTE_ORIGIN_RADIUS = 15      -- Vector3 arg this close to camera = muzzle/origin
local REMOTE_ORIGIN_CHAR_RADIUS = 8  -- or this close to the local character
local MAX_LEAD = 80                  -- studs, lead offset ceiling
local MAX_PART_SIZE = 12             -- studs, largest projectile dimension tracked
local TRACK_LIFETIME = 4             -- seconds a projectile stays steered
local MAX_TRACKED = 96

local holdingKey = false
local toggledOn = false

local currentAimPos, currentTargetPart, currentTargetModel
local frameHitOK = false

local function rollHit()
    return frameHitOK == true
end

-- UI -------------------------------------------------------------------------------------------------------------------
local Window = Library:CreateWindow({
    Title = "Magic Bullet",
    Author = "Silent aim Â· remote rewrite Â· bullet track",
    Icon = "âœ¦",
    Footer = "RightShift hides menu Â· hold MB2 to fire on target",
    Size = UDim2.fromOffset(760, 570),
    AutoShow = true,
})

local Tab = Window:AddTab("Magic Bullet")
local MainBox = Tab:AddGroupbox({ Name = "Main", Side = "Left" })
local LayerBox = Tab:AddGroupbox({ Name = "Layers", Side = "Left" })
local TargetBox = Tab:AddGroupbox({ Name = "Target", Side = "Right" })

local enabledToggle = MainBox:AddToggle("MB_Enabled", { Text = "Enable magic bullet", Default = false })
enabledToggle:OnChanged(function(v) Cfg.Enabled = v == true end)
local mbKeyPicker = enabledToggle:AddKeyPicker("MB_Key", { Default = "MB2", Mode = "Hold" })

MainBox:AddDropdown("MB_Activation", {
    Text = "Activation",
    Values = { "Hold key", "Toggle key", "Always" },
    Default = "Hold key",
}):OnChanged(function(v)
    Cfg.Activation = tostring(v)
    holdingKey = false
    toggledOn = false
end)
MainBox:AddSlider("MB_HitChance", { Text = "Hit chance", Default = 100, Min = 1, Max = 100, Rounding = 0, Suffix = " %" })
    :OnChanged(function(v) Cfg.HitChance = math.clamp(tonumber(v) or 100, 1, 100) end)
MainBox:AddToggle("MB_TeamCheck", { Text = "Team check", Default = true }):OnChanged(function(v) Cfg.TeamCheck = v == true end)
MainBox:AddToggle("MB_NPCs", { Text = "Target NPCs", Default = true }):OnChanged(function(v) Cfg.TargetNPCs = v == true end)
MainBox:AddToggle("MB_FOVCircle", { Text = "Show FOV circle", Default = true }):OnChanged(function(v) Cfg.ShowFOV = v == true end)

LayerBox:AddToggle("MB_SilentAim", { Text = "Silent aim (mouse / ray hooks)", Default = true })
    :OnChanged(function(v) Cfg.SilentAim = v == true end)
LayerBox:AddToggle("MB_MagicBullet", { Text = "Magic bullet (remote rewrite)", Default = true })
    :OnChanged(function(v) Cfg.MagicBullet = v == true end)
LayerBox:AddDropdown("MB_RemoteMode", {
    Text = "Remote scope",
    Values = { "Weapon remotes", "All remotes" },
    Default = "Weapon remotes",
}):OnChanged(function(v) Cfg.RemoteMode = tostring(v) end)
LayerBox:AddToggle("MB_RewriteInstances", { Text = "Retarget character instances", Default = true })
    :OnChanged(function(v) Cfg.RewriteInstances = v == true end)
LayerBox:AddToggle("MB_BulletTrack", { Text = "Bullet track (steer projectiles)", Default = true })
    :OnChanged(function(v) Cfg.BulletTrack = v == true end)
LayerBox:AddSlider("MB_TrackRadius", { Text = "Track radius", Default = 400, Min = 50, Max = 2000, Rounding = 0, Suffix = " studs" })
    :OnChanged(function(v) Cfg.TrackRadius = tonumber(v) or 400 end)

TargetBox:AddDropdown("MB_TargetMode", {
    Text = "Target mode",
    Values = { "FOV", "Distance" },
    Default = "FOV",
}):OnChanged(function(v) Cfg.TargetMode = tostring(v) end)
TargetBox:AddDropdown("MB_TargetPart", {
    Text = "Target part",
    Values = { "Head", "Body", "HumanoidRootPart" },
    Default = "Head",
}):OnChanged(function(v) Cfg.TargetPart = tostring(v) end)
TargetBox:AddSlider("MB_FOV", { Text = "FOV radius", Default = 160, Min = 10, Max = 800, Rounding = 0, Suffix = " px" })
    :OnChanged(function(v) Cfg.FOV = tonumber(v) or 160 end)
TargetBox:AddSlider("MB_MaxDistance", { Text = "Max distance", Default = 500, Min = 10, Max = 3000, Rounding = 0, Suffix = " studs" })
    :OnChanged(function(v) Cfg.MaxDistance = tonumber(v) or 500 end)
TargetBox:AddToggle("MB_Lead", { Text = "Lead prediction", Default = true }):OnChanged(function(v) Cfg.Lead = v == true end)
TargetBox:AddSlider("MB_LeadScale", { Text = "Lead amount", Default = 100, Min = 0, Max = 200, Rounding = 0, Suffix = " %" })
    :OnChanged(function(v) Cfg.LeadScale = tonumber(v) or 100 end)
TargetBox:AddSlider("MB_Speed", { Text = "Projectile speed", Default = 600, Min = 50, Max = 3000, Rounding = 0, Suffix = " studs/s" })
    :OnChanged(function(v) Cfg.BulletSpeed = math.clamp(tonumber(v) or 600, 50, 3000) end)

-- Key helpers ----------------------------------------------------------------------------------------------------------
local function bindKeyName()
    local v = mbKeyPicker.Value
    if typeof(v) == "EnumItem" then return v.Name end
    return v
end

local function inputMatchesKey(input, key)
    if not key or key == "None" then return false end
    if key == "MB1" then
        return input.UserInputType == Enum.UserInputType.MouseButton1
    elseif key == "MB2" then
        return input.UserInputType == Enum.UserInputType.MouseButton2
    end
    return input.UserInputType == Enum.UserInputType.Keyboard and input.KeyCode.Name == key
end

mbKeyPicker:OnChanged(function()
    holdingKey = false
    toggledOn = false
end)

local function isActive()
    if not Cfg.Enabled or Library.Unloaded then return false end
    local act = Cfg.Activation
    if act == "Always" then return true end
    if act == "Toggle key" then return toggledOn end
    return holdingKey
end

-- Team check -----------------------------------------------------------------------------------------------------------
local TEAM_ATTRS = {
    "Team", "TeamId", "TeamName", "TeamColor", "TeamColorName",
    "Side", "Faction", "Allegiance",
}
local TEAM_VALUE_NAMES = {
    Team = true, TeamId = true, TeamName = true, TeamColor = true,
    TeamColorName = true, Side = true, Faction = true, Allegiance = true,
}
local DEFAULT_TEAM_COLORS = { ["White"] = true, ["Medium stone grey"] = true }

local function readValueObj(obj)
    local ok, v = pcall(function() return obj.Value end)
    if ok then return v end
    return nil
end

local function scanTeamValues(root)
    if not root then return nil, nil end
    local checked = 0
    for _, c in ipairs(root:GetChildren()) do
        checked += 1
        if checked > 30 then break end
        if c:IsA("ValueBase") and TEAM_VALUE_NAMES[c.Name] then
            local v = readValueObj(c)
            if v ~= nil and v ~= false then return c.Name, v end
        elseif c:IsA("Folder") or c:IsA("Configuration") then
            local n = 0
            for _, cc in ipairs(c:GetChildren()) do
                n += 1
                if n > 30 then break end
                if cc:IsA("ValueBase") and TEAM_VALUE_NAMES[cc.Name] then
                    local v = readValueObj(cc)
                    if v ~= nil and v ~= false then return cc.Name, v end
                end
            end
        end
    end
    return nil, nil
end

local function readTeam(plr, char)
    local team = plr.Team
    if team ~= nil then
        return "Team", team
    end
    for _, a in ipairs(TEAM_ATTRS) do
        local v = plr:GetAttribute(a)
        if v ~= nil and v ~= false then return "Attr:" .. a, v end
    end
    if char then
        for _, a in ipairs(TEAM_ATTRS) do
            local v = char:GetAttribute(a)
            if v ~= nil and v ~= false then return "Attr:" .. a, v end
        end
    end
    local k, v = scanTeamValues(plr)
    if k then return "Val:" .. k, v end
    if char then
        k, v = scanTeamValues(char)
        if k then return "Val:" .. k, v end
    end
    local tc = plr.TeamColor
    if tc ~= nil and not DEFAULT_TEAM_COLORS[tc.Name] then
        return "TeamColor", tc
    end
    return nil, nil
end

local teamCache = {}
local function getPlayerTeam(plr, now)
    local c = teamCache[plr]
    if c and now < c.at then return c.k, c.v end
    local k, v = readTeam(plr, plr.Character)
    teamCache[plr] = { at = now + TEAM_REFRESH, k = k, v = v }
    return k, v
end

local lpTeamAt, lpTeamKey, lpTeamVal, lpTeamObj = 0, nil, nil, nil
local function getLocalTeam(now)
    local curTeam = LocalPlayer.Team
    if now >= lpTeamAt or curTeam ~= lpTeamObj then
        lpTeamAt = now + TEAM_REFRESH
        lpTeamObj = curTeam
        lpTeamKey, lpTeamVal = readTeam(LocalPlayer, LocalPlayer.Character)
    end
    return lpTeamKey, lpTeamVal
end

local function areTeammates(plr, now)
    local k, v = getPlayerTeam(plr, now)
    local lk, lv = getLocalTeam(now)
    if k == nil or lk == nil then return false end
    return k == lk and v == lv
end

-- NPC scan -------------------------------------------------------------------------------------------------------------
local NPC_ATTRS = { "NPC", "IsNPC", "AI", "IsAI", "Hunter", "Seeker" }
local NPC_TAGS = { NPC = true, AI = true, Hunter = true, Seeker = true, Hider = true, Monster = true }

local function matchesNPC(inst)
    for _, attr in ipairs(NPC_ATTRS) do
        local v = inst:GetAttribute(attr)
        if v ~= nil and v ~= false then return true end
    end
    local ok, tags = pcall(inst.GetTags, inst)
    if ok and tags then
        for _, t in ipairs(tags) do
            if NPC_TAGS[t] then return true end
        end
    end
    return false
end

local npcHumanoids = {}
local npcScanAt = 0

local function refreshNpcTargets(origin)
    local chars = {}
    for _, p in ipairs(Players:GetPlayers()) do
        if p.Character then chars[p.Character] = true end
    end
    local queue = {}
    local head, tail = 1, 0
    for _, c in ipairs(Workspace:GetChildren()) do
        tail += 1
        queue[tail] = c
    end
    local humanoids = {}
    local visited = 0
    while head <= tail and visited < NPC_SCAN_BUDGET do
        local inst = queue[head]
        head += 1
        visited += 1
        if inst.Parent ~= nil and not chars[inst] then
            local matched = false
            if inst:IsA("Model") then
                if inst:FindFirstChildOfClass("Humanoid") then
                    matched = true
                    local ok, pivot = pcall(function() return inst:GetPivot().Position end)
                    if ok and pivot then
                        humanoids[#humanoids + 1] = { inst = inst, d = (pivot - origin).Magnitude }
                    end
                elseif matchesNPC(inst) then
                    matched = true
                end
            end
            if not matched and (inst:IsA("Folder") or inst:IsA("Model")) then
                local n = 0
                for _, c in ipairs(inst:GetChildren()) do
                    if not chars[c] and (c:IsA("Folder") or c:IsA("Model") or c:IsA("BasePart")) then
                        n += 1
                        if n > 120 then break end
                        tail += 1
                        queue[tail] = c
                    end
                end
            end
        end
    end
    table.sort(humanoids, function(a, b) return a.d < b.d end)
    local list = {}
    for i = 1, math.min(#humanoids, MAX_NPCS) do
        list[i] = humanoids[i].inst
    end
    npcHumanoids = list
end

local function ensureNpcScan(now, origin)
    if now >= npcScanAt then
        npcScanAt = now + NPC_SCAN_INTERVAL
        pcall(refreshNpcTargets, origin)
    end
end

-- Target selection -----------------------------------------------------------------------------------------------------
local BODY_ORDER = { "UpperTorso", "Torso", "LowerTorso" }

local function resolveAimPart(model, mode)
    if mode == "Head" then
        local head = model:FindFirstChild("Head") or model:FindFirstChild("Head", true)
        if head and head:IsA("BasePart") then return head end
    elseif mode == "Body" then
        for _, n in ipairs(BODY_ORDER) do
            local p = model:FindFirstChild(n) or model:FindFirstChild(n, true)
            if p and p:IsA("BasePart") then return p end
        end
    end
    local root = model:FindFirstChild("HumanoidRootPart")
    if root and root:IsA("BasePart") then return root end
    local prim = model.PrimaryPart
    if prim and prim.Parent ~= nil then return prim end
    return model:FindFirstChildWhichIsA("BasePart")
end

local velCache = {}
local function estimateVelocity(model, rootPos, now)
    local e = velCache[model]
    if not e then
        velCache[model] = { pos = rootPos, at = now, vel = Vector3.zero }
        return Vector3.zero
    end
    local dt = now - e.at
    if dt <= 0 or dt > 0.75 then
        e.pos = rootPos
        e.at = now
        e.vel = Vector3.zero
        return Vector3.zero
    end
    if dt >= 0.008 then
        local raw = (rootPos - e.pos) / dt
        local mag = raw.Magnitude
        if mag > 500 then raw = raw * (500 / mag) end
        e.vel = e.vel:Lerp(raw, 0.35)
        e.pos = rootPos
        e.at = now
    end
    if e.vel.Magnitude < 0.5 then return Vector3.zero end
    return e.vel
end

local function pickTarget(cam, now)
    local camCF = cam.CFrame
    local camPos = camCF.Position
    local vp = cam.ViewportSize
    local cx, cy = vp.X * 0.5, vp.Y * 0.5
    local fov = Cfg.FOV
    local maxDist = Cfg.MaxDistance
    local wantPart = Cfg.TargetPart
    local modeFov = Cfg.TargetMode == "FOV"
    local bestScore, bestModel, bestPart, bestPos, bestRootPos

    local function consider(model)
        local hum = model:FindFirstChildOfClass("Humanoid")
        if not hum or hum.Health <= 0 then return end
        local part = resolveAimPart(model, wantPart)
        if not part or part.Parent == nil then return end
        local aimPos = part.Position
        local dx, dy, dz = aimPos.X - camPos.X, aimPos.Y - camPos.Y, aimPos.Z - camPos.Z
        local dist = math.sqrt(dx * dx + dy * dy + dz * dz)
        if dist < 1 or dist > maxDist then return end
        local sp = cam:WorldToViewportPoint(aimPos)
        if sp.Z <= 0 then return end
        local sdx, sdy = sp.X - cx, sp.Y - cy
        local screenDist = math.sqrt(sdx * sdx + sdy * sdy)
        if modeFov and screenDist > fov then return end
        local score = modeFov and screenDist or dist
        if bestScore and score >= bestScore then return end
        bestScore = score
        bestModel, bestPart, bestPos = model, part, aimPos
        local root = model:FindFirstChild("HumanoidRootPart")
        if root and root:IsA("BasePart") then
            bestRootPos = root.Position
        else
            bestRootPos = aimPos
        end
    end

    for _, plr in ipairs(Players:GetPlayers()) do
        if plr.UserId ~= LocalPlayer.UserId then
            local skip = Cfg.TeamCheck and areTeammates(plr, now)
            if not skip then
                local char = plr.Character
                if char then consider(char) end
            end
        end
    end

    if Cfg.TargetNPCs then
        local limit = math.min(#npcHumanoids, MAX_AIM_NPCS)
        for i = 1, limit do
            local model = npcHumanoids[i]
            if model.Parent ~= nil then consider(model) end
        end
    end

    if not bestModel then return nil end

    local aimPos = bestPos
    if Cfg.Lead and Cfg.LeadScale > 0 then
        local vel = estimateVelocity(bestModel, bestRootPos, now)
        if vel.Magnitude > 0.5 then
            local dist = (bestPos - camPos).Magnitude
            local eta = dist / math.max(50, Cfg.BulletSpeed)
            local lead = vel * eta * (Cfg.LeadScale / 100)
            local lm = lead.Magnitude
            if lm > MAX_LEAD then lead = lead * (MAX_LEAD / lm) end
            aimPos = bestPos + lead
        end
    else
        velCache[bestModel] = { pos = bestRootPos, at = now, vel = Vector3.zero }
    end

    return aimPos, bestPart, bestModel
end

-- FOV circle -----------------------------------------------------------------------------------------------------------
local fovDrawing, fovFrame, fovFrameGui
local fovLastPos, fovLastRadius

local function ensureFovVisual()
    if fovDrawing or fovFrame then return end
    if Drawing and Drawing.new then
        local ok, circle = pcall(function()
            local c = Drawing.new("Circle")
            c.Color = Color3.fromRGB(255, 255, 255)
            c.Thickness = 1.5
            c.Transparency = 0.85
            c.Filled = false
            c.NumSides = 48
            c.Visible = false
            return c
        end)
        if ok and circle then
            fovDrawing = circle
            return
        end
    end
    local parent
    if gethui then
        local ok, h = pcall(gethui)
        if ok and h then parent = h end
    end
    if not parent then parent = LocalPlayer:FindFirstChild("PlayerGui") end
    if not parent then return end
    local gui = Instance.new("ScreenGui")
    gui.Name = "Library_MagicBullet_FOV"
    gui.IgnoreGuiInset = true
    gui.ResetOnSpawn = false
    gui.DisplayOrder = 998
    gui.Parent = parent
    local frame = Instance.new("Frame")
    frame.AnchorPoint = Vector2.new(0.5, 0.5)
    frame.BackgroundTransparency = 1
    frame.BorderSizePixel = 0
    frame.Visible = false
    frame.Parent = gui
    local corner = Instance.new("UICorner")
    corner.CornerRadius = UDim.new(1, 0)
    corner.Parent = frame
    local stroke = Instance.new("UIStroke")
    stroke.Thickness = 1.5
    stroke.Color = Color3.fromRGB(255, 255, 255)
    stroke.Transparency = 0.15
    stroke.Parent = frame
    fovFrameGui = gui
    fovFrame = frame
end

local function updateFovVisual(cam)
    local show = cam ~= nil and Cfg.Enabled and Cfg.ShowFOV and not Library.Unloaded
    if show then ensureFovVisual() end
    if fovDrawing then
        if fovDrawing.Visible ~= show then fovDrawing.Visible = show end
        if show then
            local vp = cam.ViewportSize
            local cx, cy = vp.X * 0.5, vp.Y * 0.5
            if fovLastPos == nil or fovLastPos.X ~= cx or fovLastPos.Y ~= cy then
                fovLastPos = Vector2.new(cx, cy)
                fovDrawing.Position = fovLastPos
            end
            if fovLastRadius ~= Cfg.FOV then
                fovLastRadius = Cfg.FOV
                fovDrawing.Radius = Cfg.FOV
            end
        end
    end
    if fovFrame then
        if fovFrameGui and fovFrameGui.Parent == nil then
            fovFrameGui = nil
            fovFrame = nil
            return
        end
        if fovFrame.Visible ~= show then fovFrame.Visible = show end
        if show then
            local vp = cam.ViewportSize
            local diameter = math.max(2, math.floor(Cfg.FOV * 2))
            fovFrame.Position = UDim2.fromOffset(math.floor(vp.X * 0.5), math.floor(vp.Y * 0.5))
            fovFrame.Size = UDim2.fromOffset(diameter, diameter)
        end
    end
end

-- Bullet tracking ------------------------------------------------------------------------------------------------------
local trackedBullets = {}   -- [BasePart] = { expires, origin, born }
local watchedParts = {}     -- [BasePart] = { pos, at }   anchored candidates waiting to move
local pendingParts = {}     -- queue filled by DescendantAdded
local trackedCount = 0

local function excludedPart(part)
    if part:FindFirstAncestorWhichIsA("Tool") ~= nil then return true end
    if part:FindFirstAncestorWhichIsA("Accoutrement") ~= nil then return true end
    local cam = Workspace.CurrentCamera
    if cam and part:IsDescendantOf(cam) then return true end
    for _, p in ipairs(Players:GetPlayers()) do
        local ch = p.Character
        if ch and part:IsDescendantOf(ch) then return true end
    end
    return false
end

local function onDescendantAdded(inst)
    if not Cfg.Enabled or not Cfg.BulletTrack or Library.Unloaded then return end
    if not inst:IsA("BasePart") then return end
    if #pendingParts >= 200 then return end
    pendingParts[#pendingParts + 1] = inst
end

local function updateBullets(now, cam, aimPos, dt)
    local camPos = cam.CFrame.Position
    local radius = Cfg.TrackRadius

    if #pendingParts > 0 then
        local batch = pendingParts
        pendingParts = {}
        for i = 1, #batch do
            local part = batch[i]
            if part.Parent ~= nil and trackedBullets[part] == nil and watchedParts[part] == nil and not excludedPart(part) then
                local sz = part.Size
                if math.max(sz.X, sz.Y, sz.Z) <= MAX_PART_SIZE then
                    local dist = (part.Position - camPos).Magnitude
                    if dist <= radius then
                        if part.Anchored then
                            watchedParts[part] = { pos = part.Position, at = now }
                        elseif trackedCount < MAX_TRACKED then
                            trackedBullets[part] = { expires = now + TRACK_LIFETIME, origin = part.Position, born = now }
                            trackedCount += 1
                        end
                    end
                end
            end
        end
    end

    for part, w in pairs(watchedParts) do
        if part.Parent == nil or now - w.at > 0.75 then
            watchedParts[part] = nil
        elseif (part.Position - w.pos).Magnitude > 0.6 then
            watchedParts[part] = nil
            if trackedCount < MAX_TRACKED then
                trackedBullets[part] = { expires = now + TRACK_LIFETIME, origin = part.Position, born = now }
                trackedCount += 1
            end
        end
    end

    for part, tb in pairs(trackedBullets) do
        local pos = part.Position
        local dead = part.Parent == nil or now > tb.expires or (pos - camPos).Magnitude > radius * 2.5
        if not dead and excludedPart(part) then dead = true end
        if dead then
            trackedBullets[part] = nil
            trackedCount -= 1
        elseif aimPos then
            local dir = aimPos - pos
            local d = dir.Magnitude
            if d > 0.05 then
                local unit = dir / d
                local speed = Cfg.BulletSpeed
                if part.Anchored then
                    local step = math.min(d, speed * dt)
                    part.CFrame = part.CFrame + unit * step
                else
                    local cur = part.AssemblyLinearVelocity.Magnitude
                    if cur > speed then speed = cur end
                    part.AssemblyLinearVelocity = unit * speed
                end
            end
        end
    end
end

local function clearBulletTracking()
    trackedBullets = {}
    watchedParts = {}
    pendingParts = {}
    trackedCount = 0
end

-- Hooks ----------------------------------------------------------------------------------------------------------------
local rawHookMethod = hookmetamethod
local rawGetNamecallMethod = getnamecallmethod
local rawNewCclosure = newcclosure
local rawGetRawMetatable = getrawmetatable
local rawSetReadonly = setreadonly

local function wrap(fn)
    if type(rawNewCclosure) == "function" then
        local ok, res = pcall(rawNewCclosure, fn)
        if ok and type(res) == "function" then return res end
    end
    return fn
end

local hookState = { namecall = false, index = false, mouse = false }
local oldNamecall, oldIndex

local WEAPON_WORDS = {
    "fire", "shoot", "shot", "bullet", "projectile", "attack", "hit", "damage",
    "ray", "beam", "arrow", "cast", "throw", "blast", "gun", "weapon", "punch",
    "swing", "strike", "slash", "combat", "sword", "melee", "click", "trigger",
    "snipe", "launch", "knife", "stab", "slice", "blast",
}
local BLOCK_WORDS = {
    "teleport", "move", "walk", "sprint", "jump", "dash", "position", "cframe",
    "vel", "speed", "cam", "view", "chat", "buy", "sell", "trade", "purchase",
    "claim", "inventory", "equip", "shop", "coin", "cash", "gem", "admin",
    "kick", "ban", "report", "friend", "party", "team", "join", "leave",
    "gamepass", "prompt", "music", "sound", "emote", "dance", "anim",
    "respawn", "checkpoint", "stage", "level", "mouse", "hitscan",
}

local function hasWordLower(s, list)
    s = string.lower(s)
    for i = 1, #list do
        if string.find(s, list[i], 1, true) then return true end
    end
    return false
end

local function remoteNameIsWeapon(name)
    if hasWordLower(name, BLOCK_WORDS) then return false end
    return hasWordLower(name, WEAPON_WORDS)
end

local function argsLookLikeWeaponFire(packed)
    local n = math.min(packed.n, 3)
    for i = 1, n do
        local v = packed[i]
        if typeof(v) == "string" and remoteNameIsWeapon(v) then
            return true
        end
    end
    return false
end

local function shouldRewriteRemote(remote, packed)
    if Cfg.RemoteMode == "All remotes" then return true end
    local ok, name = pcall(function() return remote.Name end)
    if ok and type(name) == "string" and remoteNameIsWeapon(name) then
        return true
    end
    return argsLookLikeWeaponFire(packed)
end

local function nearLocalCharacter(pos)
    local ch = LocalPlayer.Character
    if not ch then return false end
    local n = 0
    for _, d in ipairs(ch:GetChildren()) do
        if d:IsA("BasePart") then
            n += 1
            if n > 30 then break end
            if (d.Position - pos).Magnitude <= REMOTE_ORIGIN_CHAR_RADIUS then
                return true
            end
        end
    end
    return false
end

local function rewriteInstanceArg(inst, aimPart, aimModel)
    if inst == nil or aimModel == nil then return nil end
    local lpChar = LocalPlayer.Character
    if lpChar then
        if inst == lpChar then return nil end
        local okd, desc = pcall(function() return inst:IsDescendantOf(lpChar) end)
        if okd and desc then return nil end
    end
    local isModelChar = inst:IsA("Model") and inst:FindFirstChildOfClass("Humanoid") ~= nil
    if inst == aimModel or isModelChar or inst:IsA("Humanoid") then
        if inst:IsA("Model") then return aimModel end
        if inst:IsA("Humanoid") then return aimModel:FindFirstChildOfClass("Humanoid") or inst end
        if inst:IsA("BasePart") then return aimPart end
        return nil
    end
    if inst:IsA("BasePart") or inst:IsA("Accessory") or inst:IsA("Accoutrement") then
        if inst:IsDescendantOf(aimModel) then return aimPart end
        local cur = inst
        for _ = 1, 10 do
            cur = cur.Parent
            if cur == nil or cur == Workspace then return nil end
            if cur:IsA("Model") and cur:FindFirstChildOfClass("Humanoid") then
                return aimPart
            end
        end
    end
    return nil
end

local function rewriteFireArgs(origin, camPos, aimPos, aimPart, aimModel)
    local cam = Workspace.CurrentCamera
    if not cam then return nil end
    local vp = cam.ViewportSize
    local spAim = cam:WorldToViewportPoint(aimPos)
    local out = {}
    local changed = false
    for i = 1, origin.n do
        local v = origin[i]
        local tv = typeof(v)
        if tv == "Vector3" then
            local mag = v.Magnitude
            if mag > 0.001 then
                if mag <= 3 then
                    local dir = aimPos - camPos
                    if dir.Magnitude > 0.01 then
                        out[i] = dir.Unit * mag
                        changed = true
                    else
                        out[i] = v
                    end
                elseif (v - camPos).Magnitude > REMOTE_ORIGIN_RADIUS and not nearLocalCharacter(v) then
                    out[i] = aimPos
                    changed = true
                else
                    out[i] = v
                end
            else
                out[i] = v
            end
        elseif tv == "CFrame" then
            out[i] = CFrame.new(aimPos) * (v - v.Position)
            changed = true
        elseif tv == "Vector2" then
            if spAim.Z > 0 and v.X >= 0 and v.Y >= 0 and v.X <= vp.X and v.Y <= vp.Y then
                out[i] = Vector2.new(spAim.X, spAim.Y)
                changed = true
            else
                out[i] = v
            end
        elseif tv == "Instance" and Cfg.RewriteInstances then
            local r = rewriteInstanceArg(v, aimPart, aimModel)
            if r then
                out[i] = r
                changed = true
            else
                out[i] = v
            end
        else
            out[i] = v
        end
    end
    if not changed then return nil end
    out.n = origin.n
    return out
end

local function redirectRay(origin, aimPos)
    local cam = Workspace.CurrentCamera
    if not cam then return nil end
    local camPos = cam.CFrame.Position
    local dir = aimPos - origin
    if dir.Magnitude < 0.05 then return nil end
    return dir
end

local function rewriteRaycall(method, self, ...)
    if self ~= Workspace then return nil end
    local cam = Workspace.CurrentCamera
    if not cam or not currentAimPos then return nil end
    local camPos = cam.CFrame.Position
    local args = table.pack(...)
    if method == "Raycast" then
        local origin = args[1]
        local direction = args[2]
        if typeof(origin) ~= "Vector3" or typeof(direction) ~= "Vector3" then return nil end
        if (origin - camPos).Magnitude > RAY_ORIGIN_RADIUS then return nil end
        local dir = redirectRay(origin, currentAimPos)
        if not dir then return nil end
        local range = math.max(direction.Magnitude, dir.Magnitude + 1)
        args[2] = dir.Unit * range
        return args
    elseif method == "FindPartOnRay" or method == "FindPartOnRayWithIgnoreList" or method == "FindPartOnRayWithWhitelist" then
        local ray = args[1]
        if typeof(ray) ~= "Ray" then return nil end
        if (ray.Origin - camPos).Magnitude > RAY_ORIGIN_RADIUS then return nil end
        local dir = redirectRay(ray.Origin, currentAimPos)
        if not dir then return nil end
        local range = math.max(ray.Direction.Magnitude, dir.Magnitude + 1)
        args[1] = Ray.new(ray.Origin, dir.Unit * range)
        return args
    end
    return nil
end

local function mouseRedirect(key, fallback)
    if isActive() and Cfg.SilentAim and currentAimPos and rollHit() then
        local cam = Workspace.CurrentCamera
        if cam then
            local camPos = cam.CFrame.Position
            if key == "Hit" then
                local look = currentAimPos - camPos
                if look.Magnitude > 0.01 then
                    local cf = CFrame.lookAt(camPos, currentAimPos)
                    return cf - cf.Position + currentAimPos
                end
            elseif key == "Target" then
                if currentTargetPart then return currentTargetPart end
            elseif key == "TargetSurface" then
                return Enum.NormalId.Front
            elseif key == "UnitRay" then
                local dir = currentAimPos - camPos
                if dir.Magnitude > 0.05 then
                    return Ray.new(camPos, dir.Unit * 1000)
                end
            end
        end
    end
    return fallback(key)
end

local function namecallHook(self, ...)
    if not isActive() then
        return oldNamecall(self, ...)
    end
    local method = rawGetNamecallMethod()
    if method == "FireServer" or method == "InvokeServer" then
        if Cfg.MagicBullet and currentAimPos and rollHit() then
            local args = table.pack(...)
            if shouldRewriteRemote(self, args) then
                local cam = Workspace.CurrentCamera
                if cam then
                    local ok, rewritten = pcall(rewriteFireArgs, args, cam.CFrame.Position, currentAimPos, currentTargetPart, currentTargetModel)
                    if ok and rewritten then
                        return oldNamecall(self, table.unpack(rewritten, 1, rewritten.n))
                    end
                end
            end
        end
        return oldNamecall(self, ...)
    elseif method == "Raycast" or method == "FindPartOnRay" or method == "FindPartOnRayWithIgnoreList" or method == "FindPartOnRayWithWhitelist" then
        if Cfg.SilentAim and currentAimPos and rollHit() then
            local ok, rewritten = pcall(rewriteRaycall, method, self, ...)
            if ok and rewritten then
                return oldNamecall(self, table.unpack(rewritten, 1, rewritten.n))
            end
        end
        return oldNamecall(self, ...)
    elseif method == "ViewportPointToRay" or method == "ScreenPointToRay" then
        if Cfg.SilentAim and currentAimPos and rollHit() then
            local cam = Workspace.CurrentCamera
            if cam and self == cam then
                local camPos = cam.CFrame.Position
                local dir = currentAimPos - camPos
                if dir.Magnitude > 0.05 then
                    return Ray.new(camPos, dir.Unit * 1000)
                end
            end
        end
        return oldNamecall(self, ...)
    end
    return oldNamecall(self, ...)
end

local function indexHook(self, key)
    if self == mouse and (key == "Hit" or key == "Target" or key == "TargetSurface" or key == "UnitRay") then
        return mouseRedirect(key, function(k) return oldIndex(self, k) end)
    end
    return oldIndex(self, key)
end

local function installHooks()
    if type(rawHookMethod) == "function" then
        if type(rawGetNamecallMethod) == "function" then
            pcall(function()
                oldNamecall = rawHookMethod(game, "__namecall", wrap(namecallHook))
                hookState.namecall = oldNamecall ~= nil
            end)
        end
        pcall(function()
            oldIndex = rawHookMethod(game, "__index", wrap(indexHook))
            hookState.index = oldIndex ~= nil
        end)
    end
    if type(rawGetRawMetatable) == "function" and type(rawSetReadonly) == "function" then
        pcall(function()
            local mmt = rawGetRawMetatable(mouse)
            if mmt == nil then return end
            local gameMt = rawGetRawMetatable(game)
            if gameMt ~= nil and rawequal(mmt, gameMt) then
                return -- covered by the game __index hook
            end
            local oldMouseIndex = rawget(mmt, "__index")
            if type(oldMouseIndex) ~= "function" then return end
            rawSetReadonly(mmt, false)
            mmt.__index = wrap(function(self, key)
                return mouseRedirect(key, function(k) return oldMouseIndex(self, k) end)
            end)
            rawSetReadonly(mmt, true)
            hookState.mouse = true
        end)
    end
end
installHooks()

-- Main loop ------------------------------------------------------------------------------------------------------------
local renderConn
local lastFrame = 0

local function onRender(dt)
    if Library.Unloaded then return end
    local now = os.clock()
    local cam = Workspace.CurrentCamera
    if not Cfg.Enabled or not cam then
        currentAimPos, currentTargetPart, currentTargetModel = nil, nil, nil
        frameHitOK = false
        updateFovVisual(nil)
        if trackedCount > 0 or next(watchedParts) ~= nil then clearBulletTracking() end
        return
    end
    updateFovVisual(cam)
    ensureNpcScan(now, cam.CFrame.Position)

    if isActive() then
        frameHitOK = Cfg.HitChance >= 100 or (math.random() * 100 <= Cfg.HitChance)
        local aimPos, part, model = pickTarget(cam, now)
        currentAimPos, currentTargetPart, currentTargetModel = aimPos, part, model
    else
        frameHitOK = false
        currentAimPos, currentTargetPart, currentTargetModel = nil, nil, nil
    end

    if Cfg.BulletTrack then
        local step = math.clamp(tonumber(dt) or 0.016, 0, 0.1)
        updateBullets(now, cam, currentAimPos, step)
    elseif trackedCount > 0 or next(watchedParts) ~= nil or #pendingParts > 0 then
        clearBulletTracking()
    end
end

-- Wiring ---------------------------------------------------------------------------------------------------------------
local conns = {}
table.insert(conns, RunService.RenderStepped:Connect(onRender))
table.insert(conns, Workspace.DescendantAdded:Connect(onDescendantAdded))
table.insert(conns, UIS.InputBegan:Connect(function(input)
    if Library.Unloaded then return end
    if UIS:GetFocusedTextBox() then return end
    if inputMatchesKey(input, bindKeyName()) then
        holdingKey = true
        if Cfg.Activation == "Toggle key" then
            toggledOn = not toggledOn
        end
    end
end))
table.insert(conns, UIS.InputEnded:Connect(function(input)
    if inputMatchesKey(input, bindKeyName()) then
        holdingKey = false
    end
end))
table.insert(conns, Players.PlayerRemoving:Connect(function(plr)
    teamCache[plr] = nil
    local ch = plr.Character
    if ch then velCache[ch] = nil end
end))

Library:OnUnload(function()
    for _, c in ipairs(conns) do
        pcall(function() c:Disconnect() end)
    end
    conns = {}
    clearBulletTracking()
    velCache = {}
    teamCache = {}
    npcHumanoids = {}
    if fovDrawing then
        pcall(function() fovDrawing:Remove() end)
        fovDrawing = nil
    end
    if fovFrameGui then
        pcall(function() fovFrameGui:Destroy() end)
        fovFrameGui = nil
        fovFrame = nil
    end
end)
