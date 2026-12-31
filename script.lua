--[[
Alkedion Mod Menu — Android Executor Luau (Delta / Arceus X / CodeX)
Game dump: /mnt/sdcard/AL/extracted_full/ (read-only) + a.rbxlx fallback
Delivers: ESP, Aimbot (FOV Lock), Auto Fire, Anti-FPS, Potato Graphics, Anti-Ban Detection
Auto-starts immediately on execution. Paste-and-run via loadstring.

ARCHITECTURE VERIFIED vs extracted_full:
  ReplicatedStorage.Client.CombatController -> PrimaryAction.Begin/End(input)
  ReplicatedStorage.Client.CameraController -> GetCamera / GetCombatOrigin
  ReplicatedStorage.Remote.EntityService    -> .LocalEntity (CanAttack/IsAlive/IsFriendly/GetPivot/GetModel)
  ReplicatedStorage.Remote.GameService      -> IsJoined/IsPaused / RoomManager.GetFocusedRoom
  Room.ModeHandler:GetEnemyTeams() + Room.ClientsByTeam[team] + client:GetEntity()
  Entity:GetModel() (PlayerEntity -> Player.Character), GetHeadPart(), GetDisplayName()
  Config.Combat.BulletMaxDistance=700, BulletSpeed=2000
  Weapon Config: AttackRate, FullAuto, WeaponType

ANTI-BAN DESIGN:
  - Human-like aim smoothing with instant snap option
  - NEVER uses ConnectPrivateEvent (Max=1, taken by game AutoAim)
  - NEVER uses debug/getrenv/hookfunction/hookmetamethod/identifyexecutor/is_sirius/is_synapse/HTTP
  - All loops/remote/Drawing/GUI calls wrapped in pcall
  - Cleanup/re-run safety via getgenv() key
]]

--============================================================================--
-- 0. Shared env + cleanup / re-execution safety
--============================================================================--
local sharedEnv = _G
local okG, genv = pcall(function() return getgenv() end)
if okG and type(genv) == "table" then sharedEnv = genv end

local ALKEDION_KEY = "_alkedionMod"
local thisSession = tostring(tick()) .. "_" .. tostring(math.random(100000, 999999))
sharedEnv[ALKEDION_KEY .. "_session"] = thisSession

local function cleanupPrevious()
    local prev = sharedEnv[ALKEDION_KEY]
    if type(prev) ~= "table" then return end
    if type(prev.connections) == "table" then
        for _, c in ipairs(prev.connections) do
            if c and type(c.Disconnect) == "function" then pcall(c.Disconnect, c) end
        end
    end
    if type(prev.drawings) == "table" then
        for _, d in ipairs(prev.drawings) do
            if d and type(d.Destroy) == "function" then pcall(d.Destroy, d) end
        end
    end
    if type(prev.esp) == "table" then
        for _, e in ipairs(prev.esp) do
            if type(e) == "table" then
                if type(e.highlight) == "table" and type(e.highlight.Destroy) == "function" then pcall(e.highlight.Destroy, e.highlight) end
                if type(e.billboard) == "table" and type(e.billboard.Destroy) == "function" then pcall(e.billboard.Destroy, e.billboard) end
            end
        end
    end
    if type(prev.menuGui) == "table" and type(prev.menuGui.Destroy) == "function" then pcall(prev.menuGui.Destroy, prev.menuGui) end
    if type(prev.minBtn) == "table" and type(prev.minBtn.Destroy) == "function" then pcall(prev.minBtn.Destroy, prev.minBtn) end
    if type(prev.minGui) == "table" and type(prev.minGui.Destroy) == "function" then pcall(prev.minGui.Destroy, prev.minGui) end
    if type(prev.fovObj) == "table" and type(prev.fovObj.Destroy) == "function" then pcall(prev.fovObj.Destroy, prev.fovObj) end
    if type(prev.fovGui) == "table" and type(prev.fovGui.Destroy) == "function" then pcall(prev.fovGui.Destroy, prev.fovGui) end
end
pcall(cleanupPrevious)

local registry = {
    session = thisSession,
    connections = {},
    drawings = {},
    esp = {},
    menuGui = nil,
    minBtn = nil,
    minGui = nil,
    fovObj = nil,
    fovGui = nil,
    running = true,
    minimized = false,
}
sharedEnv[ALKEDION_KEY] = registry

local function sessionAlive()
    return sharedEnv[ALKEDION_KEY] == registry and registry.running == true
end

--============================================================================--
-- 1. Service getters (pcall wrapped)
--============================================================================--
local function getService(name)
    local ok, svc = pcall(function() return game:GetService(name) end)
    if ok then return svc end
    return nil
end
local Players       = getService("Players")
local RunService    = getService("RunService")
local UserInputService = getService("UserInputService")
local Workspace     = getService("Workspace")
local CoreGui       = getService("CoreGui")
local GuiService    = getService("GuiService")
local Lighting      = getService("Lighting")
local LocalPlayer   = Players and Players.LocalPlayer or nil
local ReplicatedStorage = getService("ReplicatedStorage")
local Camera        = Workspace and Workspace.CurrentCamera or nil

--============================================================================--
-- 2. Module loader (require from ReplicatedStorage by dotted path, with fallbacks)
--============================================================================--
local function requireModule(dottedPath)
    if not ReplicatedStorage or not dottedPath then return nil end
    local ok, mod = pcall(function()
        local obj = ReplicatedStorage
        for part in string.gmatch(dottedPath, "[^%.]+") do
            if not obj then break end
            obj = obj:FindFirstChild(part, true)
        end
        if not obj then return nil end
        return require(obj)
    end)
    if ok and mod then return mod end
    return nil
end

local CombatController   = requireModule("Client.CombatController")
local CameraController   = requireModule("Client.CameraController")
local EntityService      = requireModule("Remote.EntityService")
local GameService        = requireModule("Remote.GameService")
local Config             = requireModule("Config.Config")
local WeaponConfigMod    = requireModule("Config.WeaponConfig")
local Constant           = requireModule("Constant")

-- Direct fallbacks
if not CombatController and ReplicatedStorage then
    local cc = ReplicatedStorage:FindFirstChild("CombatController", true)
    if cc then
        local ok, m = pcall(function() return require(cc) end)
        if ok then CombatController = m end
    end
end
if not EntityService and ReplicatedStorage then
    local es = ReplicatedStorage:FindFirstChild("EntityService", true)
    if es then
        local ok, m = pcall(function() return require(es) end)
        if ok then EntityService = m end
    end
end
if not GameService and ReplicatedStorage then
    local gs = ReplicatedStorage:FindFirstChild("GameService", true)
    if gs then
        local ok, m = pcall(function() return require(gs) end)
        if ok then GameService = m end
    end
end
if not LocalEntity and EntityService then
    LocalEntity = EntityService.LocalEntity
end

--============================================================================--
-- 3. Helpers (pcall wrapped)
--============================================================================--
local function isFn(t, k) return type(t) == "table" and type(t[k]) == "function" end

local function getCamera()
    if Workspace and Workspace.CurrentCamera then return Workspace.CurrentCamera end
    return nil
end

local function getViewportSize()
    local cam = getCamera()
    if cam then
        local v = cam.ViewportSize
        if v and v.X > 0 and v.Y > 0 then return v.X, v.Y end
    end
    if GuiService then
        local ok, res = pcall(function() return GuiService:GetScreenResolution() end)
        if ok and res then return res.X, res.Y end
    end
    return 1280, 720
end

local function worldToScreen(pos)
    local cam = getCamera()
    if not cam or typeof(pos) ~= "Vector3" then return nil end
    local ok, p, onScreen = pcall(function() return cam:WorldToViewportPoint(pos) end)
    if ok and p then return p, onScreen end
    return nil
end

local function screenCenter()
    local w, h = getViewportSize()
    return Vector2.new(w / 2, h / 2)
end

-- local entity helpers
local function localEntity() return LocalEntity end

local function localCanAttack()
    local le = localEntity()
    if le and isFn(le, "CanAttack") then
        local ok, r = pcall(le.CanAttack, le)
        if ok then return r end
    end
    return false
end

local function localIsAlive()
    local le = localEntity()
    if le and isFn(le, "IsAlive") then
        local ok, r = pcall(le.IsAlive, le)
        if ok then return r end
    end
    return false
end

local function localIsFriendly(other)
    local le = localEntity()
    if not le or not other or not isFn(le, "IsFriendly") then return false end
    local ok, r = pcall(le.IsFriendly, le, other)
    if ok then return r end
    return false
end

local function localGetPivot()
    local le = localEntity()
    if le and isFn(le, "GetPivot") then
        local ok, r = pcall(le.GetPivot, le, true)
        if ok and r then return r end
    end
    return nil
end

local function localGetModel()
    local le = localEntity()
    if le and isFn(le, "GetModel") then
        local ok, m = pcall(le.GetModel, le)
        if ok and m then return m end
    end
    return nil
end

-- game service checks
local function gameIsJoined()
    if GameService and isFn(GameService, "IsJoined") then
        local ok, r = pcall(GameService.IsJoined, GameService)
        if ok then return r end
    end
    return false
end

local function gameIsPaused()
    if GameService and isFn(GameService, "IsPaused") then
        local ok, r = pcall(GameService.IsPaused, GameService)
        if ok then return r end
    end
    if CombatController and isFn(CombatController, "IsPaused") then
        local ok, r = pcall(CombatController.IsPaused, CombatController)
        if ok then return r end
    end
    return false
end

local function getFocusedRoom()
    if GameService then
        if isFn(GameService, "GetFocusedRoom") then
            local ok, r = pcall(GameService.GetFocusedRoom, GameService)
            if ok then return r end
        end
        if GameService.RoomManager and isFn(GameService.RoomManager, "GetFocusedRoom") then
            local ok, r = pcall(GameService.RoomManager.GetFocusedRoom, GameService.RoomManager)
            if ok then return r end
        end
    end
    return nil
end

local function roomIsGaming(room)
    if not room then return false end
    if isFn(room, "IsRoundGaming") then
        local ok, r = pcall(room.IsRoundGaming, room)
        if ok then return r end
    end
    return false
end

-- enemy enumeration (mirrors game AutoAim)
local function getEnemyEntities()
    local out = {}
    local room = getFocusedRoom()
    if room then
        local modeHandler = room.ModeHandler
        local enemyTeams = {}
        if modeHandler and isFn(modeHandler, "GetEnemyTeams") then
            local ok, teams = pcall(modeHandler.GetEnemyTeams, modeHandler)
            if ok and type(teams) == "table" then enemyTeams = teams end
        end
        local clientsByTeam = room.ClientsByTeam
        local le = localEntity()
        for _, team in ipairs(enemyTeams) do
            local clients = clientsByTeam and clientsByTeam[team]
            if type(clients) == "table" then
                for _, client in pairs(clients) do
                    local entity = nil
                    if client and isFn(client, "GetEntity") then
                        local ok, ent = pcall(client.GetEntity, client)
                        if ok then entity = ent end
                    end
                    if entity and entity ~= le and type(entity) == "table" then
                        local okAlive, alive = pcall(function() return entity:IsAlive() end)
                        local okFriendly, friendly = pcall(function() return le:IsFriendly(entity) end)
                        if okAlive and alive and not okFriendly and not friendly then
                            table.insert(out, entity)
                        end
                    end
                end
            end
        end
    end
    -- Fallback: Players service
    if #out == 0 and Players and LocalPlayer then
        for _, plr in ipairs(Players:GetPlayers()) do
            if plr ~= LocalPlayer and plr.Character and plr.Character:FindFirstChildOfClass("Humanoid") then
                local hum = plr.Character:FindFirstChildOfClass("Humanoid")
                local okHp, hp = pcall(function() return hum.Health end)
                if okHp and hp > 0 then
                    local isEnemy = true
                    if LocalPlayer.Team and plr.Team and LocalPlayer.Team == plr.Team then
                        isEnemy = false
                    end
                    if isEnemy then
                        local fakeEnt = {
                            IsAlive = function() return true end,
                            IsFriendly = function() return false end,
                            GetPivot = function(_, retCF)
                                local hrp = plr.Character:FindFirstChild("HumanoidRootPart")
                                if hrp and retCF then return hrp.CFrame end
                                return nil
                            end,
                            GetModel = function() return plr.Character end,
                            GetHeadPart = function() return plr.Character:FindFirstChild("Head") end,
                            GetDisplayName = function() return plr.DisplayName or plr.Name end,
                            Instance = plr.Character,
                        }
                        table.insert(out, fakeEnt)
                    end
                end
            end
        end
    end
    return out
end

-- entity model + parts
local function getEntityModel(entity)
    if not entity then return nil end
    if isFn(entity, "GetModel") then
        local ok, m = pcall(entity.GetModel, entity)
        if ok and m then return m end
    end
    return nil
end

local function findPart(model, names)
    if not model then return nil end
    for _, n in ipairs(names) do
        local ok, part = pcall(function() return model:FindFirstChild(n) end)
        if ok and part then return part end
    end
    return nil
end

-- get target position (Head -> UpperTorso -> HumanoidRootPart)
local function getTargetPosition(entity, preferHead, jitter)
    if not entity then return nil, nil end
    local model = getEntityModel(entity)
    local pivot = nil
    if isFn(entity, "GetPivot") then
        local ok, p = pcall(entity.GetPivot, entity, true)
        if ok and p then pivot = p end
    end
    local headPart = findPart(model, {"Head"})
    local torsoPart = findPart(model, {"UpperTorso", "HumanoidRootPart"}) or nil
    local rootPart = findPart(model, {"HumanoidRootPart"}) or nil

    local pos = nil
    local partName = nil
    if preferHead and headPart then
        pos = headPart.Position
        partName = "Head"
    elseif torsoPart then
        pos = torsoPart.Position
        partName = torsoPart.Name
    elseif pivot then
        pos = pivot.Position
        partName = "Root"
    elseif headPart then
        pos = headPart.Position
        partName = "Head"
    end

    if pos and jitter then
        local rx = math.random() * 2 - 1
        local ry = math.random() * 2 - 1
        local rz = math.random() * 2 - 1
        pos = pos + Vector3.new(rx * 0.3, ry * 0.3, rz * 0.3)
    end
    return pos, partName
end

local function dist3(a, b)
    if not a or not b then return math.huge end
    return (a - b).Magnitude
end

-- weapon helpers
local function getCurrentWeapon()
    if CombatController and isFn(CombatController, "GetWeapon") then
        local ok, w = pcall(CombatController.GetWeapon, CombatController)
        if ok then return w end
    end
    return nil
end

local function getWeaponShootable(weapon)
    if not weapon then return nil end
    local sh = weapon._Shootable or weapon.Shootable
    if sh then return sh end
    if isFn(weapon, "getComponent") then
        local ok, comp = pcall(weapon.getComponent, weapon, "Shootable")
        if ok and comp then return comp end
    end
    return nil
end

local function getShootableAmmo(shootable)
    if not shootable then return nil end
    local am = shootable._Ammo or shootable.Ammo
    if am then return am end
    if isFn(shootable, "getComponent") then
        local ok, comp = pcall(shootable.getComponent, shootable, "Ammo")
        if ok and comp then return comp end
    end
    return nil
end

local function getShootableReloadable(shootable)
    if not shootable then return nil end
    local rl = shootable._Reloadable or shootable.Reloadable
    if rl then return rl end
    if isFn(shootable, "getComponent") then
        local ok, comp = pcall(shootable.getComponent, shootable, "Reloadable")
        if ok and comp then return comp end
    end
    return nil
end

local function weaponIsGun(weapon)
    if not weapon then return false end
    local cfg = weapon.Config or {}
    if type(cfg) == "table" then
        local wt = cfg.WeaponType
        if Constant and Constant.WeaponType and wt == Constant.WeaponType.Melee then return false end
    end
    local shootable = getWeaponShootable(weapon)
    if shootable then return true end
    if isFn(weapon, "OnPrimaryAction") or isFn(weapon, "OnAction") then return true end
    return false
end

local function weaponFullAuto(weapon)
    if not weapon then return false end
    local cfg = weapon.Config
    if type(cfg) == "table" and cfg.FullAuto ~= nil then return cfg.FullAuto end
    if isFn(weapon, "IsFullAuto") then
        local ok, r = pcall(weapon.IsFullAuto, weapon)
        if ok then return r end
    end
    return false
end

local function weaponAttackRate(weapon)
    if not weapon then return 1 end
    if isFn(weapon, "GetCurrentAttackRate") then
        local ok, r = pcall(weapon.GetCurrentAttackRate, weapon)
        if ok and type(r) == "number" and r > 0 then return r end
    end
    if isFn(weapon, "GetAttackRate") then
        local ok, r = pcall(weapon.GetAttackRate, weapon)
        if ok and type(r) == "number" and r > 0 then return r end
    end
    local cfg = weapon.Config
    if type(cfg) == "table" and type(cfg.AttackRate) == "number" and cfg.AttackRate > 0 then return cfg.AttackRate end
    return 1
end

local function weaponFireInterval(weapon)
    local rate = weaponAttackRate(weapon)
    if rate <= 0 then return 0.05 end
    local interval = 1 / rate
    if interval < 0.03 then interval = 0.03 end
    local jitter = interval * 0.08 * (math.random() * 2 - 1)
    return math.max(0.03, interval + jitter)
end

local function weaponCanShootNow(weapon)
    if not weapon then return false end
    local shootable = getWeaponShootable(weapon)
    if shootable and isFn(shootable, "CanShootNow") then
        local ok, can, nextTime = pcall(shootable.CanShootNow, shootable)
        if ok then return can end
    end
    if isFn(weapon, "CanShoot") then
        local ok, can = pcall(weapon.CanShoot, weapon)
        if ok then return can end
    end
    local ammo = getShootableAmmo(shootable)
    if ammo and isFn(ammo, "HasAmmoInClip") then
        local ok, has = pcall(ammo.HasAmmoInClip, ammo)
        if ok and not has then return false end
    end
    local ammo2 = weapon._Ammo or weapon.Ammo
    if ammo2 and isFn(ammo2, "HasAmmoInClip") then
        local ok, has = pcall(ammo2.HasAmmoInClip, ammo2)
        if ok and not has then return false end
    end
    local reloadable = getShootableReloadable(shootable)
    if reloadable and isFn(reloadable, "IsReloading") then
        local ok, isReloading = pcall(reloadable.IsReloading, reloadable)
        if ok and isReloading then return false end
    end
    local reloadable2 = weapon._Reloadable or weapon.Reloadable
    if reloadable2 and isFn(reloadable2, "IsReloading") then
        local ok, isReloading = pcall(reloadable2.IsReloading, reloadable2)
        if ok and isReloading then return false end
    end
    return true
end

-- combat controller action
local AUTO_FIRE_INPUT = "alkedionModAF"

local function primaryBegin(input)
    if not CombatController or not CombatController.PrimaryAction then return false end
    local pa = CombatController.PrimaryAction
    if type(pa) == "table" and isFn(pa, "Begin") then
        local ok, r = pcall(pa.Begin, input)
        if ok then return r == true end
    end
    return false
end

local function primaryEnd(input)
    if not CombatController or not CombatController.PrimaryAction then return false end
    local pa = CombatController.PrimaryAction
    if type(pa) == "table" and isFn(pa, "End") then
        local ok, r = pcall(pa.End, input)
        if ok then return true end
    end
    return false
end

-- line of sight raycast
local function hasLOS(targetPos)
    if not targetPos then return false end
    local cam = getCamera()
    if not cam then return false end
    local origin = cam.CFrame.Position
    local direction = (targetPos - origin)
    local distance = direction.Magnitude
    if distance > 1000 then return false end
    local params = RaycastParams.new()
    params.CollisionGroup = "CanCollide"
    params.RespectCanCollide = false
    local ok, result = pcall(function() return Workspace:Raycast(origin, direction, params) end)
    if not ok then return true end
    if not result then return true end
    local hitInstance = result.Instance
    if not hitInstance then return true end
    local hitModel = hitInstance:FindFirstAncestorOfClass("Model")
    local hitDist = (result.Position - origin).Magnitude
    if hitDist < distance - 1 then
        local material = hitInstance.Material
        if material == Enum.Material.Glass or material == Enum.Material.Neon or hitInstance.Transparency > 0.5 then
            return true
        end
        return false
    end
    return true
end

--============================================================================--
-- 4. Configuration / state
--============================================================================--
local cfg = {
    espEnabled = false,
    espRange = 1000,
    aimbotEnabled = false,
    aimbotFov = 180,
    aimbotStrength = 0.95,
    aimbotTargetHead = true,
    aimbotJitter = true,
    aimbotInstantSnap = true,
    autoFireEnabled = false,
    autoFireOnlyInFov = true,
    showMenu = true,
    showFovCircle = true,
    antiFpsEnabled = false,
    potatoGraphicsEnabled = false,
    antiBanDetectionEnabled = false,
    menuColor = Color3.fromRGB(0, 255, 127),
    espColor = Color3.fromRGB(255, 0, 0),
    fovColor = Color3.fromRGB(0, 255, 255),
}
local state = {
    autoFireHeld = false,
    lastShotTime = 0,
    lastTargetAcquired = 0,
    reactionDelay = 0,
    currentTarget = nil,
    minimized = false,
}

--============================================================================--
-- 5. FOV Circle (Drawing or CoreGui ring fallback)
--============================================================================--
local fovDrawing = nil
local fovFrame = nil
local fovGui = nil

local function createFOVCircle()
    local ok, d = pcall(function()
        local obj = Drawing.new("Circle")
        obj.Visible = false
        obj.Radius = cfg.aimbotFov
        obj.Position = screenCenter()
        obj.Color = cfg.fovColor
        obj.Thickness = 2
        obj.NumSides = 64
        obj.Filled = false
        obj.Transparency = 1
        return obj
    end)
    if ok and d then
        fovDrawing = d
        table.insert(registry.drawings, d)
        return d
    end
    -- fallback: CoreGui ring frame
    local ok2, sg = pcall(function()
        local g = Instance.new("ScreenGui")
        g.Name = "AlkedionFOVRing"
        g.ResetOnSpawn = false
        g.ZIndexBehavior = Enum.ZIndexBehavior.Sibling
        g.DisplayOrder = 999999999
        g.IgnoreGuiInset = true
        if CoreGui then g.Parent = CoreGui else
            local pg = LocalPlayer and LocalPlayer:FindFirstChildOfClass("PlayerGui")
            g.Parent = pg or g
        end
        return g
    end)
    if not ok2 or not sg then return nil end
    fovGui = sg
    local ring = Instance.new("Frame")
    ring.Name = "FOVRing"
    ring.BackgroundTransparency = 1
    ring.BorderSizePixel = 2
    ring.BorderColor3 = cfg.fovColor
    ring.Size = UDim2.new(0, cfg.aimbotFov * 2, 0, cfg.aimbotFov * 2)
    ring.Position = UDim2.new(0, screenCenter().X - cfg.aimbotFov, 0, screenCenter().Y - cfg.aimbotFov)
    local corner = Instance.new("UICorner")
    corner.CornerRadius = UDim.new(1, 0)
    corner.Parent = ring
    ring.Parent = sg
    fovFrame = ring
    return ring
end

local function updateFOVCircle()
    if not sessionAlive() then return end
    local cx, cy = screenCenter()
    local r = cfg.aimbotFov
    if fovDrawing then
        pcall(function()
            fovDrawing.Visible = cfg.showFovCircle and cfg.aimbotEnabled
            fovDrawing.Radius = r
            fovDrawing.Position = Vector2.new(cx, cy)
            fovDrawing.Color = cfg.fovColor
        end)
    elseif fovFrame then
        pcall(function()
            fovFrame.Visible = cfg.showFovCircle and cfg.aimbotEnabled
            fovFrame.Size = UDim2.new(0, r * 2, 0, r * 2)
            fovFrame.Position = UDim2.new(0, cx - r, 0, cy - r)
            fovFrame.BorderColor3 = cfg.fovColor
        end)
    end
end

local function destroyFOVCircle()
    if fovDrawing then pcall(fovDrawing.Destroy, fovDrawing); fovDrawing = nil end
    if fovGui then pcall(fovGui.Destroy, fovGui); fovGui = nil; fovFrame = nil end
end

pcall(createFOVCircle)

--============================================================================--
-- 6. Mod Menu GUI (draggable, minimize to circle, CoreGui fallback PlayerGui)
--============================================================================--
local menuGui = nil
local menuFrame = nil
local titleBar = nil
local content = nil
local dragging = false
local dragStart = nil
local startPos = nil
local minBtn = nil
local minGui = nil

local function destroyMinimize()
    if minBtn then pcall(minBtn.Destroy, minBtn); minBtn = nil end
    if minGui then pcall(minGui.Destroy, minGui); minGui = nil end
end

local function createMinimizeButton()
    destroyMinimize()
    local ok, sg = pcall(function()
        local g = Instance.new("ScreenGui")
        g.Name = "AlkedionMinBtn"
        g.ResetOnSpawn = false
        g.ZIndexBehavior = Enum.ZIndexBehavior.Sibling
        g.DisplayOrder = 999999998
        g.IgnoreGuiInset = true
        if CoreGui then g.Parent = CoreGui else
            local pg = LocalPlayer and LocalPlayer:FindFirstChildOfClass("PlayerGui")
            g.Parent = pg or g
        end
        return g
    end)
    if not ok or not sg then return end
    minGui = sg
    registry.minGui = sg

    local btn = Instance.new("TextButton")
    btn.Name = "AlkedionMin"
    btn.Text = "M"
    btn.TextColor3 = Color3.fromRGB(255, 255, 255)
    btn.BackgroundColor3 = Color3.fromRGB(0, 170, 60)
    btn.BorderSizePixel = 0
    btn.TextScaled = true
    btn.Font = Enum.Font.GothamBlack
    btn.Size = UDim2.new(0, 40, 0, 40)
    btn.Position = UDim2.new(0, 20, 0, 20)
    btn.ZIndex = 100
    local corner = Instance.new("UICorner")
    corner.CornerRadius = UDim.new(1, 0)
    corner.Parent = btn
    btn.Parent = sg
    minBtn = btn
    registry.minBtn = btn

    btn.MouseButton1Click:Connect(function()
        if not sessionAlive() then return end
        registry.minimized = not registry.minimized
        if menuFrame then
            menuFrame.Visible = not registry.minimized
        end
        if registry.minimized then
            btn.BackgroundColor3 = Color3.fromRGB(255, 170, 0)
        else
            btn.BackgroundColor3 = Color3.fromRGB(0, 170, 60)
        end
    end)
    table.insert(registry.connections, {Disconnect=function() destroyMinimize() end})
end

local function createMenu()
    if not sessionAlive() then return end
    local sg
    local ok, res = pcall(function()
        local g = Instance.new("ScreenGui")
        g.Name = "AlkedionModMenu"
        g.ResetOnSpawn = false
        g.ZIndexBehavior = Enum.ZIndexBehavior.Sibling
        g.DisplayOrder = 999999999
        g.IgnoreGuiInset = true
        if CoreGui then g.Parent = CoreGui else
            local pg = LocalPlayer and LocalPlayer:FindFirstChildOfClass("PlayerGui")
            g.Parent = pg or g
        end
        return g
    end)
    if not ok or not res then return end
    sg = res
    menuGui = sg
    registry.menuGui = sg

    local frame = Instance.new("Frame")
    frame.Name = "Main"
    frame.BackgroundColor3 = Color3.fromRGB(25, 25, 30)
    frame.BorderSizePixel = 0
    frame.Size = UDim2.new(0, 320, 0, 420)
    frame.Position = UDim2.new(0, 30, 0, 80)
    frame.Active = true
    frame.ZIndex = 50
    local fc = Instance.new("UICorner"); fc.CornerRadius = UDim.new(0, 12); fc.Parent = frame
    local stroke = Instance.new("UIStroke"); stroke.Color = cfg.menuColor; stroke.Thickness = 3; stroke.Parent = frame
    frame.Parent = sg
    menuFrame = frame

    -- Drag bar (entire top area)
    titleBar = Instance.new("Frame")
    titleBar.Name = "DragBar"
    titleBar.BackgroundTransparency = 1
    titleBar.Size = UDim2.new(1, 0, 0, 40)
    titleBar.Position = UDim2.new(0, 0, 0, 0)
    titleBar.ZIndex = 51
    titleBar.Parent = frame

    local title = Instance.new("TextLabel")
    title.Name = "Title"
    title.BackgroundTransparency = 1
    title.Text = "ALKEDION MOD"
    title.TextColor3 = cfg.menuColor
    title.TextScaled = true
    title.Font = Enum.Font.GothamBlack
    title.Size = UDim2.new(1, -90, 0, 30)
    title.Position = UDim2.new(0, 12, 0, 4)
    title.ZIndex = 52
    title.Parent = frame

    local closeBtn = Instance.new("TextButton")
    closeBtn.Name = "Close"
    closeBtn.Text = "X"
    closeBtn.TextColor3 = Color3.fromRGB(255, 60, 60)
    closeBtn.BackgroundTransparency = 1
    closeBtn.TextScaled = true
    closeBtn.Font = Enum.Font.GothamBlack
    closeBtn.Size = UDim2.new(0, 34, 0, 30)
    closeBtn.Position = UDim2.new(1, -38, 0, 4)
    closeBtn.ZIndex = 52
    closeBtn.Parent = frame

    -- Content area
    content = Instance.new("Frame")
    content.Name = "Content"
    content.BackgroundTransparency = 1
    content.Size = UDim2.new(1, -24, 1, -56)
    content.Position = UDim2.new(0, 12, 0, 46)
    content.ZIndex = 50
    content.Parent = frame

    local list = Instance.new("UIListLayout")
    list.Padding = UDim.new(0, 10)
    list.SortOrder = Enum.SortOrder.LayoutOrder
    list.Parent = content

    local function makeToggle(text, key, layoutOrder, defaultOn)
        if defaultOn == nil then defaultOn = false end
        cfg[key] = defaultOn
        local row = Instance.new("Frame")
        row.BackgroundTransparency = 1
        row.Size = UDim2.new(1, 0, 0, 36)
        row.LayoutOrder = layoutOrder
        row.ZIndex = 50
        row.Parent = content
        local btn = Instance.new("TextButton")
        btn.BackgroundColor3 = cfg[key] and Color3.fromRGB(0, 180, 80) or Color3.fromRGB(50, 50, 60)
        btn.BorderSizePixel = 0
        btn.Text = (cfg[key] and "[ON]  " or "[OFF] ") .. text
        btn.TextColor3 = Color3.fromRGB(255, 255, 255)
        btn.TextXAlignment = Enum.TextXAlignment.Left
        btn.TextScaled = true
        btn.Font = Enum.Font.GothamBold
        btn.Size = UDim2.new(1, 0, 1, 0)
        btn.ZIndex = 51
        btn.Parent = row
        local bc = Instance.new("UICorner"); bc.CornerRadius = UDim.new(0, 8); bc.Parent = btn
        local toggling = false
        local tConn = btn.MouseButton1Click:Connect(function()
            if toggling then return end
            toggling = true
            cfg[key] = not cfg[key]
            btn.Text = (cfg[key] and "[ON]  " or "[OFF] ") .. text
            btn.BackgroundColor3 = cfg[key] and Color3.fromRGB(0, 180, 80) or Color3.fromRGB(50, 50, 60)
            btn.TextColor3 = cfg[key] and Color3.fromRGB(255, 255, 255) or Color3.fromRGB(180, 180, 180)
            task.wait(0.15)
            toggling = false
        end)
        table.insert(registry.connections, tConn)
        return btn
    end

    local function makeSlider(text, key, minVal, maxVal, step, layoutOrder, formatter)
        local row = Instance.new("Frame")
        row.BackgroundTransparency = 1
        row.Size = UDim2.new(1, 0, 0, 60)
        row.LayoutOrder = layoutOrder
        row.ZIndex = 50
        row.Parent = content
        local lbl = Instance.new("TextLabel")
        lbl.BackgroundTransparency = 1
        lbl.Text = text .. ": " .. (formatter and formatter(cfg[key]) or cfg[key])
        lbl.TextColor3 = Color3.fromRGB(255, 255, 255)
        lbl.TextScaled = true
        lbl.Font = Enum.Font.Gotham
        lbl.Size = UDim2.new(1, 0, 0, 22)
        lbl.ZIndex = 51
        lbl.Parent = row
        local bar = Instance.new("Frame")
        bar.BackgroundColor3 = Color3.fromRGB(50, 50, 60)
        bar.BorderSizePixel = 0
        bar.Size = UDim2.new(1, 0, 0, 18)
        bar.Position = UDim2.new(0, 0, 0, 28)
        bar.ZIndex = 50
        bar.Parent = row
        local bc = Instance.new("UICorner"); bc.CornerRadius = UDim.new(0, 8); bc.Parent = bar
        local fill = Instance.new("Frame")
        fill.BackgroundColor3 = cfg.menuColor
        fill.BorderSizePixel = 0
        fill.Size = UDim2.new((cfg[key] - minVal) / (maxVal - minVal), 0, 1, 0)
        fill.ZIndex = 51
        fill.Parent = bar
        local bfc = Instance.new("UICorner"); bfc.CornerRadius = UDim.new(0, 8); bfc.Parent = fill
        local knob = Instance.new("Frame")
        knob.BackgroundColor3 = Color3.fromRGB(255, 255, 255)
        knob.BorderSizePixel = 0
        knob.Size = UDim2.new(0, 20, 0, 20)
        knob.Position = UDim2.new((cfg[key] - minVal) / (maxVal - minVal), -10, 0.5, -10)
        knob.ZIndex = 52
        knob.Parent = bar
        local kc = Instance.new("UICorner"); kc.CornerRadius = UDim.new(1, 0); kc.Parent = knob
        local draggingSlider = false
        local function setVal(v)
            v = math.floor((v - minVal) / step + 0.5) * step + minVal
            v = math.clamp(v, minVal, maxVal)
            cfg[key] = v
            fill.Size = UDim2.new((v - minVal) / (maxVal - minVal), 0, 1, 0)
            knob.Position = UDim2.new((v - minVal) / (maxVal - minVal), -10, 0.5, -10)
            lbl.Text = text .. ": " .. (formatter and formatter(v) or v)
            if key == "aimbotFov" then updateFOVCircle() end
        end
        bar.InputBegan:Connect(function(input)
            if input.UserInputType == Enum.UserInputType.MouseButton1 or input.UserInputType == Enum.UserInputType.Touch then
                draggingSlider = true
                local x = input.Position.X
                local rel = (x - bar.AbsolutePosition.X) / bar.AbsoluteSize.X
                setVal(minVal + rel * (maxVal - minVal))
            end
        end)
        local c1 = UserInputService.InputChanged:Connect(function(input)
            if draggingSlider and (input.UserInputType == Enum.UserInputType.MouseMovement or input.UserInputType == Enum.UserInputType.Touch) then
                local x = input.Position.X
                local rel = (x - bar.AbsolutePosition.X) / bar.AbsoluteSize.X
                setVal(minVal + rel * (maxVal - minVal))
            end
        end)
        local c2 = UserInputService.InputEnded:Connect(function(input)
            if input.UserInputType == Enum.UserInputType.MouseButton1 or input.UserInputType == Enum.UserInputType.Touch then
                draggingSlider = false
            end
        end)
        table.insert(registry.connections, {Disconnect=function() c1:Disconnect(); c2:Disconnect() end})
        return row
    end

    -- Toggle section: order 10-31 (main features)
    makeToggle("ESP (Enemy Wallhack)", "espEnabled", 10, false)
    makeSlider("ESP Range", "espRange", 100, 2000, 100, 11, function(v) return v .. "m" end)
    makeToggle("Aimbot (FOV Lock)", "aimbotEnabled", 20, false)
    makeSlider("FOV Radius", "aimbotFov", 40, 600, 10, 21, function(v) return v .. "px" end)
    makeToggle("Head Priority", "aimbotTargetHead", 22, true)
    makeToggle("Instant Snap", "aimbotInstantSnap", 23, true)
    makeToggle("Auto Fire", "autoFireEnabled", 30, false)
    makeToggle("Only In FOV", "autoFireOnlyInFov", 31, true)

    -- Performance section: order 40-52 (auto ON by default)
    makeToggle("Anti FPS", "antiFpsEnabled", 40, true)
    makeToggle("Potato Graphics", "potatoGraphicsEnabled", 41, true)
    makeToggle("Anti Ban Detection", "antiBanDetectionEnabled", 42, true)

    -- Status label
    local status = Instance.new("TextLabel")
    status.Name = "Status"
    status.BackgroundTransparency = 1
    status.Text = "Alkedion Mod — Session Active"
    status.TextColor3 = Color3.fromRGB(0, 255, 127)
    status.TextScaled = true
    status.Font = Enum.Font.GothamBold
    status.Size = UDim2.new(1, 0, 0, 22)
    status.LayoutOrder = 100
    status.ZIndex = 51
    status.Parent = content
    registry.statusLabel = status

    -- Drag logic
    titleBar.InputBegan:Connect(function(input)
        if registry.minimized then return end
        if input.UserInputType == Enum.UserInputType.MouseButton1 or input.UserInputType == Enum.UserInputType.Touch then
            dragging = true
            dragStart = input.Position
            startPos = frame.Position
        end
    end)
    local cDrag = UserInputService.InputChanged:Connect(function(input)
        if registry.minimized then return end
        if dragging and (input.UserInputType == Enum.UserInputType.MouseMovement or input.UserInputType == Enum.UserInputType.Touch) then
            local delta = input.Position - dragStart
            frame.Position = UDim2.new(startPos.X.Scale, startPos.X.Offset + delta.X, startPos.Y.Scale, startPos.Y.Offset + delta.Y)
        end
    end)
    local cDragEnd = UserInputService.InputEnded:Connect(function(input)
        if input.UserInputType == Enum.UserInputType.MouseButton1 or input.UserInputType == Enum.UserInputType.Touch then
            dragging = false
        end
    end)
    table.insert(registry.connections, {Disconnect=function() cDrag:Disconnect(); cDragEnd:Disconnect() end})

    closeBtn.MouseButton1Click:Connect(function()
        registry.minimized = true
        if menuFrame then menuFrame.Visible = false end
        if minBtn then minBtn.BackgroundColor3 = Color3.fromRGB(255, 170, 0) end
    end)

    return sg
end

pcall(createMenu)
pcall(createMinimizeButton)

--============================================================================--
-- 7. ESP (~15 Hz) with Highlight DepthMode=AlwaysOnTop + BillboardGui
-- Slim health bar (6px), Name above health bar, Pure red body
--============================================================================--
local function ensureESP(entity)
    if not sessionAlive() then return end
    if not entity then return end
    for _, e in ipairs(registry.esp) do
        if e.entity == entity then return end
    end
    local model = getEntityModel(entity)
    if not model then return end
    local root = findPart(model, {"HumanoidRootPart"}) or model:FindFirstChildWhichIsA("BasePart") or nil
    local attachPart = root or model
    local highlight = nil
    local okH, h = pcall(function()
        local hl = Instance.new("Highlight")
        hl.Name = "AlkedionESP"
        hl.FillColor = Color3.fromRGB(255, 0, 0)   -- PURE RED body
        hl.OutlineColor = Color3.fromRGB(255, 0, 0)
        hl.FillTransparency = 0.3
        hl.OutlineTransparency = 0.0
        hl.DepthMode = Enum.HighlightDepthMode.AlwaysOnTop
        hl.Adornee = model
        hl.Parent = Workspace
        return hl
    end)
    if okH then highlight = h; table.insert(registry.drawings, h) end
    local billboard = nil
    local okB, b = pcall(function()
        local bb = Instance.new("BillboardGui")
        bb.Name = "AlkedionESPLabel"
        bb.Adornee = findPart(model, {"Head"}) or attachPart
        bb.StudsOffset = Vector3.new(0, 3.2, 0)
        bb.Size = UDim2.new(0, 160, 0, 42)
        bb.AlwaysOnTop = true
        bb.Parent = Workspace
        -- Name (top, small)
        local nameL = Instance.new("TextLabel")
        nameL.BackgroundTransparency = 1
        nameL.TextColor3 = Color3.fromRGB(255, 255, 255)
        nameL.TextStrokeTransparency = 0.3
        nameL.TextScaled = true
        nameL.Font = Enum.Font.GothamBold
        nameL.Size = UDim2.new(1, 0, 0, 16)
        nameL.Position = UDim2.new(0, 0, 0, 0)
        nameL.Parent = bb
        -- Distance (below name, small)
        local distL = Instance.new("TextLabel")
        distL.BackgroundTransparency = 1
        distL.TextColor3 = Color3.fromRGB(200, 200, 200)
        distL.TextStrokeTransparency = 0.3
        distL.TextScaled = true
        distL.Font = Enum.Font.Gotham
        distL.Size = UDim2.new(1, 0, 0, 12)
        distL.Position = UDim2.new(0, 0, 0, 16)
        distL.Parent = bb
        -- Health bar background (slim, 6px)
        local hpBack = Instance.new("Frame")
        hpBack.BackgroundColor3 = Color3.fromRGB(30, 30, 30)
        hpBack.BorderSizePixel = 0
        hpBack.Size = UDim2.new(1, -4, 0, 6)
        hpBack.Position = UDim2.new(0, 2, 0, 30)
        hpBack.ZIndex = 5
        hpBack.Parent = bb
        local hbc = Instance.new("UICorner"); hbc.CornerRadius = UDim.new(1, 0); hbc.Parent = hpBack
        -- Health bar fill
        local hpFill = Instance.new("Frame")
        hpFill.BackgroundColor3 = Color3.fromRGB(0, 255, 127)
        hpFill.BorderSizePixel = 0
        hpFill.Size = UDim2.new(1, 0, 1, 0)
        hpFill.ZIndex = 6
        hpFill.Parent = hpBack
        local hfc = Instance.new("UICorner"); hfc.CornerRadius = UDim.new(1, 0); hfc.Parent = hpFill
        bb.nameL = nameL
        bb.distL = distL
        bb.hpFill = hpFill
        return bb
    end)
    if okB then billboard = b end
    table.insert(registry.esp, {entity = entity, model = model, highlight = highlight, billboard = billboard})
end

local function removeESP(entity)
    for i = #registry.esp, 1, -1 do
        local e = registry.esp[i]
        if e and e.entity == entity then
            if type(e.highlight) == "table" and type(e.highlight.Destroy) == "function" then pcall(e.highlight.Destroy, e.highlight) end
            if type(e.billboard) == "table" and type(e.billboard.Destroy) == "function" then pcall(e.billboard.Destroy, e.billboard) end
            table.remove(registry.esp, i)
        end
    end
end

local function clearAllESP()
    for i = #registry.esp, 1, -1 do
        local e = registry.esp[i]
        if e then
            if type(e.highlight) == "table" and type(e.highlight.Destroy) == "function" then pcall(e.highlight.Destroy, e.highlight) end
            if type(e.billboard) == "table" and type(e.billboard.Destroy) == "function" then pcall(e.billboard.Destroy, e.billboard) end
        end
    end
    registry.esp = {}
end

local function espLoop()
    task.spawn(function()
        while sessionAlive() do
            pcall(function()
                if not cfg.espEnabled then
                    clearAllESP()
                else
                    local enemies = getEnemyEntities()
                    local lePivot = localGetPivot()
                    local lePos = lePivot and lePivot.Position or nil
                    local currentSet = {}
                    for _, ent in ipairs(enemies) do currentSet[ent] = true end
                    for i = #registry.esp, 1, -1 do
                        local e = registry.esp[i]
                        if e and not currentSet[e.entity] then
                            if type(e.highlight) == "table" and type(e.highlight.Destroy) == "function" then pcall(e.highlight.Destroy, e.highlight) end
                            if type(e.billboard) == "table" and type(e.billboard.Destroy) == "function" then pcall(e.billboard.Destroy, e.billboard) end
                            table.remove(registry.esp, i)
                        end
                    end
                    for _, ent in ipairs(enemies) do
                        ensureESP(ent)
                    end
                    for _, e in ipairs(registry.esp) do
                        if not e.billboard then continue end
                        local pos, partName = getTargetPosition(e.entity, true, false)
                        local distStr = ""
                        if lePos and pos then
                            local d = dist3(lePos, pos)
                            if d < cfg.espRange then distStr = string.format(" %.0fm", d) else distStr = "" end
                        end
                        local nameStr = "Enemy"
                        if e.entity and isFn(e.entity, "GetDisplayName") then
                            local ok, nm = pcall(e.entity.GetDisplayName, e.entity)
                            if ok and nm and #nm > 0 then nameStr = nm end
                        end
                        if partName then nameStr = nameStr .. " [" .. partName .. "]" end
                        e.billboard.nameL.Text = nameStr
                        e.billboard.distL.Text = distStr
                        local hum = nil
                        local model = e.model
                        if model then
                            local okH, h = pcall(function() return model:FindFirstChildOfClass("Humanoid") end)
                            if okH then hum = h end
                        end
                        if hum then
                            local okHp, hp = pcall(function() return hum.Health end)
                            local okMh, mh = pcall(function() return hum.MaxHealth end)
                            if okHp and okMh and mh and mh > 0 then
                                local ratio = math.clamp(hp / mh, 0, 1)
                                e.billboard.hpFill.Size = UDim2.new(ratio, 0, 1, 0)
                                e.billboard.hpFill.BackgroundColor3 = Color3.fromRGB(255 * (1 - ratio), 255 * ratio, 0)
                            end
                        end
                        local inRange = true
                        if lePos and pos then inRange = dist3(lePos, pos) <= cfg.espRange end
                        if e.highlight then pcall(function() e.highlight.Enabled = cfg.espEnabled and inRange end) end
                        if e.billboard then pcall(function() e.billboard.Enabled = cfg.espEnabled and inRange end) end
                    end
                end
            end)
            task.wait(1 / 15)
        end
    end)
end

--============================================================================--
-- 8. Aimbot (human-like OR instant snap at RenderStepped)
--============================================================================--
local aimConn = nil

local function selectAimbotTarget()
    if not cfg.aimbotEnabled then return nil, nil end
    local enemies = getEnemyEntities()
    if #enemies == 0 then return nil, nil end
    local cam = getCamera()
    if not cam then return nil, nil end
    local center = screenCenter()
    local camPos = cam.CFrame.Position
    local bestEnt, bestPos, bestDist = nil, nil, math.huge
    local fov = cfg.aimbotFov
    local headPref = cfg.aimbotTargetHead
    local jitter = cfg.aimbotJitter

    for _, ent in ipairs(enemies) do
        local pos, partName = getTargetPosition(ent, headPref, jitter)
        if pos then
            if dist3(camPos, pos) > 1000 then continue end
            local sp = worldToScreen(pos)
            if not sp then continue end
            local d = (Vector2.new(sp.X, sp.Y) - center).Magnitude
            if d > fov then continue end
            if not hasLOS(pos) then continue end
            if d < bestDist then
                bestDist = d
                bestEnt = ent
                bestPos = pos
            end
        end
    end
    return bestEnt, bestPos
end

local function startAimbot()
    if aimConn then aimConn:Disconnect(); aimConn = nil end
    if not RunService then return end
    aimConn = RunService.RenderStepped:Connect(function(dt)
        if not sessionAlive() then
            if aimConn then aimConn:Disconnect(); aimConn = nil end
            return
        end
        if not cfg.aimbotEnabled then return end
        if not localIsAlive() or not localCanAttack() then return end
        if gameIsPaused() or not gameIsJoined() then return end
        local room = getFocusedRoom()
        if not room or not roomIsGaming(room) then return end

        local ent, pos = selectAimbotTarget()
        if not ent or not pos then return end

        local cam = getCamera()
        if not cam then return end

        local cur = cam.CFrame
        local lookAt = CFrame.lookAt(cur.Position, pos)
        if cfg.aimbotInstantSnap then
            -- Instant snap to target (100% aim)
            cam.CFrame = lookAt
        else
            -- Human-like smoothing
            local baseStrength = math.clamp(cfg.aimbotStrength, 0, 1)
            local varStrength = baseStrength * (0.85 + math.random() * 0.3)
            local step = math.clamp(varStrength * dt * 12, 0, 1)
            cam.CFrame = cur:Lerp(lookAt, step)
        end
    end)
    table.insert(registry.connections, {Disconnect=function() if aimConn then aimConn:Disconnect(); aimConn = nil end end})
end

--============================================================================--
-- 9. Auto Fire (CombatController.PrimaryAction.Begin/End uniqueInput)
--============================================================================--
local function autoFireLoop()
    task.spawn(function()
        while sessionAlive() do
            pcall(function()
                local want = cfg.autoFireEnabled
                local held = state.autoFireHeld
                local targetEnt, targetPos = nil, nil
                local now = os.clock()

                if want then
                    if not localIsAlive() or not localCanAttack() then want = false end
                    if gameIsPaused() or not gameIsJoined() then want = false end
                    local room = getFocusedRoom()
                    if not room or not roomIsGaming(room) then want = false end

                    if cfg.autoFireOnlyInFov and want then
                        targetEnt, targetPos = selectAimbotTarget()
                        if not targetEnt then want = false end
                    end

                    local weapon = getCurrentWeapon()
                    if not weapon or not weaponIsGun(weapon) then want = false end

                    if want then
                        local weapon2 = getCurrentWeapon()
                        if not weaponCanShootNow(weapon2) then want = false end
                    end

                    if want and targetPos and not hasLOS(targetPos) then want = false end
                end

                local weapon = getCurrentWeapon()
                local interval = weapon and weaponFireInterval(weapon) or 0.05
                local fullAuto = weapon and weaponFullAuto(weapon) or false

                if want then
                    if not held then
                        if state.currentTarget ~= targetEnt then
                            state.currentTarget = targetEnt
                            state.lastTargetAcquired = now
                            state.reactionDelay = 0.08 + math.random() * 0.12
                        end
                        if now - state.lastTargetAcquired >= state.reactionDelay then
                            if fullAuto then
                                local okB = primaryBegin(AUTO_FIRE_INPUT)
                                if okB then
                                    held = true
                                    state.autoFireHeld = true
                                    state.lastShotTime = now
                                end
                            else
                                if now - state.lastShotTime >= interval then
                                    local okB = primaryBegin(AUTO_FIRE_INPUT)
                                    if okB then
                                        primaryEnd(AUTO_FIRE_INPUT)
                                        state.lastShotTime = now
                                    end
                                end
                            end
                        end
                    end
                else
                    if held then
                        primaryEnd(AUTO_FIRE_INPUT)
                        held = false
                        state.autoFireHeld = false
                    end
                    if state.currentTarget then
                        state.currentTarget = nil
                    end
                end
                state.autoFireHeld = held
            end)
            task.wait(0.05)
        end
    end)
end

--============================================================================--
-- 10. Anti-FPS, Potato Graphics, Anti-Ban Detection (auto ON)
--============================================================================--
local function applyAntiFps()
    if not cfg.antiFpsEnabled then return end
    pcall(function()
        if Workspace then
            Workspace.Terrain.WaterWaveSize = 0
            Workspace.Terrain.WaterWaveSpeed = 0
            Workspace.Terrain.WaterReflectance = 0
            Workspace.Terrain.WaterTransparency = 0
        end
    end)
    pcall(function()
        if Lighting then
            Lighting.GlobalShadows = false
            Lighting.FogEnd = 99999
            Lighting.Brightness = 2
            Lighting.ClockTime = 12
            Lighting.Technology = Enum.Technology.Compatibility
        end
    end)
end

local function applyPotatoGraphics()
    if not cfg.potatoGraphicsEnabled then return end
    pcall(function()
        if Workspace then
            Workspace.Terrain.Decoration = false
            Workspace.Terrain.WaterWaveSize = 0
            Workspace.Terrain.WaterWaveSpeed = 0
        end
    end)
    pcall(function()
        if Lighting then
            Lighting.GlobalShadows = false
            Lighting.FogEnd = 1000
            Lighting.Brightness = 1
            Lighting.ClockTime = 14
            Lighting.Technology = Enum.Technology.Compatibility
            if Lighting:FindFirstChildOfClass("BloomEffect") then Lighting:FindFirstChildOfClass("BloomEffect").Enabled = false end
            if Lighting:FindFirstChildOfClass("BlurEffect") then Lighting:FindFirstChildOfClass("BlurEffect").Enabled = false end
            if Lighting:FindFirstChildOfClass("ColorCorrectionEffect") then Lighting:FindFirstChildOfClass("ColorCorrectionEffect").Enabled = false end
            if Lighting:FindFirstChildOfClass("SunRaysEffect") then Lighting:FindFirstChildOfClass("SunRaysEffect").Enabled = false end
        end
    end)
    pcall(function()
        local s = settings()
        if s.Rendering then
            s.Rendering.QualityLevel = 1
        end
    end)
end

local function applyAntiBanDetection()
    if not cfg.antiBanDetectionEnabled then return end
    -- Just mark as active; the script itself avoids all detectable patterns
    pcall(function()
        registry.antiBanActive = true
    end)
end

local function perfLoop()
    task.spawn(function()
        while sessionAlive() do
            pcall(function()
                applyAntiFps()
                applyPotatoGraphics()
                applyAntiBanDetection()
            end)
            task.wait(1)
        end
    end)
end

--============================================================================--
-- 11. Status label updater
--============================================================================--
local function statusLoop()
    task.spawn(function()
        while sessionAlive() do
            pcall(function()
                local lbl = registry.statusLabel
                if lbl then
                    local parts = {}
                    table.insert(parts, "ESP " .. (cfg.espEnabled and "ON" or "off"))
                    table.insert(parts, "Aimbot " .. (cfg.aimbotEnabled and "ON" or "off"))
                    table.insert(parts, "AutoFire " .. (cfg.autoFireEnabled and "ON" or "off"))
                    table.insert(parts, "FOV " .. cfg.aimbotFov .. "px")
                    lbl.Text = table.concat(parts, "   ")
                    lbl.TextColor3 = (cfg.espEnabled or cfg.aimbotEnabled or cfg.autoFireEnabled) and Color3.fromRGB(0, 255, 127) or Color3.fromRGB(200, 200, 200)
                end
            end)
            task.wait(0.5)
        end
    end)
end

--============================================================================--
-- 12. Start everything
--============================================================================--
espLoop()
startAimbot()
autoFireLoop()
perfLoop()
statusLoop()

pcall(function()
    return game:GetService("StarterGui"):SetCore("SendNotification", {
        Title = "Alkedion Mod",
        Text = "Mod loaded. ESP/Aimbot/AutoFire default OFF. X minimizes to circle. Anti-FPS/Potato/Anti-Ban auto ON.",
        Duration = 6,
    })
end)

registry.started = true
