-- Alkedion PvP: compact ESP + draggable mod menu + FOV circle + Auto Aim + Auto Fire
-- Pure Luau, client-side, no HTTP, no input sinking, no remote/metatable hooks.
-- Re-run safe: cleans up the previous instance before starting again.

local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local RunService = game:GetService("RunService")
local Workspace = game:GetService("Workspace")
local CollectionService = game:GetService("CollectionService")
local UserInputService = game:GetService("UserInputService")

local LocalPlayer = Players.LocalPlayer
if not LocalPlayer then
	return
end

local SharedEnv = (typeof(getgenv) == "function" and getgenv()) or (typeof(_G) == "table" and _G) or {}
local STATE_KEY = "__Alkedion_PvP_ModMenu_v2"
local PREVIOUS_STATE_KEYS = {
	"__Alkedion_PvP_ModMenu_v2",
	"__Alkedion_PvP_ESP_AutoFire_v1",
}
for _, key in ipairs(PREVIOUS_STATE_KEYS) do
	local oldCleanup = SharedEnv[key]
	if typeof(oldCleanup) == "function" then
		pcall(oldCleanup)
	end
	if SharedEnv[key] == oldCleanup then
		SharedEnv[key] = nil
	end
end

local config = {
	espMaster = true,
	espAll = false,
	autoFire = true,
	autoAim = true,
	fovEnabled = true,
	fov = 180,
}
local FOV_MIN = 40
local FOV_MAX = 600
local BIND_NAME = "Alkedion_AutoAim_Camera_v2"

local destroyed = false
local connections = {}
local espEntries = {}
local warned = {}

local menuGui = nil
local fovGui = nil
local fovFrame = nil
local drawingCircle = nil

local function addConnection(conn)
	if destroyed then
		pcall(function()
			conn:Disconnect()
		end)
		return conn
	end
	connections[#connections + 1] = conn
	return conn
end

local function warnOnce(key, message)
	if warned[key] then
		return
	end
	warned[key] = true
	warn(message)
end

local function findChild(parent, name)
	if not parent then
		return nil
	end
	local ok, child = pcall(function()
		return parent:FindFirstChild(name)
	end)
	if ok then
		return child
	end
	return nil
end

local function waitChild(parent, name, timeout)
	if not parent then
		return nil
	end
	local ok, child = pcall(function()
		return parent:WaitForChild(name, timeout or 5)
	end)
	if ok then
		return child
	end
	return nil
end

local function getNumericAttribute(instance, name)
	local ok, value = pcall(function()
		return instance:GetAttribute(name)
	end)
	if ok and typeof(value) == "number" then
		return value
	end
	return nil
end

local function getBoolAttribute(instance, name)
	local ok, value = pcall(function()
		return instance:GetAttribute(name)
	end)
	return ok and value == true
end

local function destroyEntry(player)
	local entry = espEntries[player]
	if entry then
		if entry.highlight then
			pcall(function()
				entry.highlight:Destroy()
			end)
		end
		if entry.billboard then
			pcall(function()
				entry.billboard:Destroy()
			end)
		end
		espEntries[player] = nil
	end
end

local function clearAllESP()
	for player in pairs(espEntries) do
		destroyEntry(player)
	end
end

-- Team rules: mirrors TargetSelector / RaycastExcludeCache / castRays. ----------
local function getTeamSide(player)
	local side = player:GetAttribute("StageTeamSide")
	if typeof(side) == "number" then
		return side
	end
	return nil
end

local function isSameTeam(a, b)
	if a == b then
		return true
	end
	local sideA = getTeamSide(a)
	local sideB = getTeamSide(b)
	if sideA == nil or sideB == nil then
		if a.Neutral or b.Neutral or a.Team == nil then
			return false
		end
		return a.Team == b.Team
	end
	return sideA == sideB
end

-- Exact fallback of Blaster.Utility.canPlayerDamageHumanoid. -------------------
local function fallbackCanDamage(selfPlayer, humanoid)
	if not humanoid or humanoid.Health <= 0 then
		return false
	end
	local otherPlayer = Players:GetPlayerFromCharacter(humanoid.Parent)
	if not otherPlayer then
		return true
	end
	if selfPlayer:GetAttribute("SpectatingMatchId") ~= nil or otherPlayer:GetAttribute("SpectatingMatchId") ~= nil then
		return false
	end
	if selfPlayer:GetAttribute("TRAINING") == true or otherPlayer:GetAttribute("TRAINING") == true then
		return false
	end
	if selfPlayer:GetAttribute("StageVoting") == true or otherPlayer:GetAttribute("StageVoting") == true then
		return false
	end
	if selfPlayer:GetAttribute("StagePreRoundFreeze") == true or otherPlayer:GetAttribute("StagePreRoundFreeze") == true then
		return false
	end
	local sideA = getTeamSide(selfPlayer)
	local sideB = getTeamSide(otherPlayer)
	if sideA == nil or sideB == nil then
		if sideA == nil and sideB == nil and selfPlayer:GetAttribute("StageInMatch") ~= true and otherPlayer:GetAttribute("StageInMatch") ~= true then
			return (selfPlayer.Neutral or otherPlayer.Neutral) and true or selfPlayer.Team ~= otherPlayer.Team
		end
		return false
	end
	return sideA ~= sideB
end

-- Safe-zone support: Shared.SafeZoneUtil + fallback geometry. ------------------
local safeZoneUtil = nil
do
	local sharedFolder = findChild(ReplicatedStorage, "Shared")
	local zoneModule = sharedFolder and findChild(sharedFolder, "SafeZoneUtil")
	if zoneModule then
		local ok, module = pcall(require, zoneModule)
		if ok and typeof(module) == "table" then
			safeZoneUtil = module
		end
	end
end

local fallbackZoneCache = {
	at = -math.huge,
	parts = {},
}

local function collectZoneParts()
	local parts = {}
	local zones = Workspace:FindFirstChild("Zones")
	if zones then
		for _, descendant in ipairs(zones:GetDescendants()) do
			if descendant:IsA("BasePart") then
				parts[#parts + 1] = descendant
			end
		end
	end
	local pvpMaps = Workspace:FindFirstChild("PVPMaps")
	if pvpMaps then
		for _, descendant in ipairs(pvpMaps:GetDescendants()) do
			if descendant:IsA("BasePart") and descendant.Name == "Zone" and descendant.Parent and descendant.Parent.Name == "WaitingRoom" then
				parts[#parts + 1] = descendant
			end
		end
	end
	local arena = Workspace:FindFirstChild("Arena")
	if arena then
		for _, descendant in ipairs(arena:GetDescendants()) do
			if descendant:IsA("BasePart") and descendant.Parent and descendant.Parent.Name == "Zone" then
				parts[#parts + 1] = descendant
			end
		end
	end
	return parts
end

local function getFallbackZoneParts()
	local now = os.clock()
	if now - fallbackZoneCache.at > 1 then
		fallbackZoneCache.parts = collectZoneParts()
		fallbackZoneCache.at = now
	end
	return fallbackZoneCache.parts
end

local function isPointInSafeZone(position)
	if typeof(position) ~= "Vector3" then
		return false
	end
	if safeZoneUtil and typeof(safeZoneUtil.isPointInSafeZone) == "function" and typeof(safeZoneUtil.getZoneParts) == "function" then
		local ok, inside = pcall(function()
			return safeZoneUtil.isPointInSafeZone(position, safeZoneUtil.getZoneParts()) == true
		end)
		if ok then
			return inside
		end
	end
	for _, part in ipairs(getFallbackZoneParts()) do
		if part and part.Parent then
			local ok, inside = pcall(function()
				local localPoint = part.CFrame:PointToObjectSpace(position)
				local half = part.Size * 0.5
				return math.abs(localPoint.X) <= half.X and math.abs(localPoint.Y) <= half.Y and math.abs(localPoint.Z) <= half.Z
			end)
			if ok and inside then
				return true
			end
		end
	end
	return false
end

local function isPlayerInSafeZone(player, character, rootPart)
	if player:GetAttribute("InSafeZone") == true then
		return true
	end
	local position = rootPart and rootPart.Position
	if not position and character then
		local hrp = character:FindFirstChild("HumanoidRootPart")
		if hrp and hrp:IsA("BasePart") then
			position = hrp.Position
		end
	end
	return isPointInSafeZone(position)
end

-- Constants / module / remote upvalues (filled asynchronously). ----------------
local AMMO_ATTR = "_ammo"
local RELOADING_ATTR = "_reloading"
local AMMO_TYPE_ATTR = "ammoType"
local FIRE_MODE_ATTR = "fireMode"
local MAGAZINE_ATTR = "magazineSize"
local RANGE_ATTR = "range"
local RATE_ATTR = "rateOfFire"
local RELOAD_TIME_ATTR = "reloadTime"
local RAYS_ATTR = "raysPerShot"
local RAY_RADIUS_ATTR = "rayRadius"
local SPREAD_ATTR = "spread"
local RAY_EXCLUDE_TAG = "RayExclude"
local RESERVE_FOLDER_NAME = "BlasterAmmo"
local RESERVE_9MM_NAME = "NineMM"
local RESERVE_556_NAME = "FiveFiveSix"
local SHOT_FIRE_RATE_TOLERANCE = 0.65

local shootRemote = nil
local reloadRemote = nil
local castRaysFn = nil
local getRayDirectionsFn = nil
local canDamageFn = nil

-- CoreGui / PlayerGui parents. ------------------------------------------------
local CoreGui = nil
do
	local ok, result = pcall(function()
		return game:GetService("CoreGui")
	end)
	if ok then
		CoreGui = result
	end
end
local PlayerGui = LocalPlayer:FindFirstChildOfClass("PlayerGui") or LocalPlayer:WaitForChild("PlayerGui", 5)
local GuiParent = CoreGui or PlayerGui

local function getBillboardParent()
	return CoreGui or PlayerGui
end

local function getHighlightParent()
	if CoreGui then
		return CoreGui
	end
	local camera = Workspace.CurrentCamera
	return camera or PlayerGui
end

-- Compact ESP. -----------------------------------------------------------------
local COLORS = {
	enemyFill = Color3.fromRGB(255, 70, 70),
	enemyOutline = Color3.fromRGB(255, 80, 80),
	teamFill = Color3.fromRGB(70, 170, 255),
	teamOutline = Color3.fromRGB(80, 180, 255),
	safeOutline = Color3.fromRGB(255, 190, 60),
	healthHigh = Color3.fromRGB(70, 235, 120),
	healthMid = Color3.fromRGB(255, 205, 70),
	healthLow = Color3.fromRGB(255, 80, 80),
	white = Color3.fromRGB(255, 255, 255),
	black = Color3.fromRGB(0, 0, 0),
}

local function createEntry(player, character, head, rootPart)
	local billboardParent = getBillboardParent()
	local highlightParent = getHighlightParent()
	if not billboardParent or not highlightParent then
		return nil
	end
	local highlight = nil
	local billboard = nil
	local ok = pcall(function()
		highlight = Instance.new("Highlight")
		highlight.Name = "AlkEnemyHighlight"
		highlight.Adornee = character
		highlight.FillColor = COLORS.enemyFill
		highlight.FillTransparency = 1
		highlight.OutlineColor = COLORS.enemyOutline
		highlight.OutlineTransparency = 0
		highlight.DepthMode = Enum.HighlightDepthMode.AlwaysOnTop
		highlight.Enabled = true
		highlight.Parent = highlightParent

		billboard = Instance.new("BillboardGui")
		billboard.Name = "AlkEnemyPlate"
		billboard.Size = UDim2.fromOffset(160, 44)
		billboard.StudsOffset = Vector3.new(0, 2.5, 0)
		billboard.AlwaysOnTop = true
		billboard.LightInfluence = 0
		billboard.MaxDistance = 1000
		billboard.ResetOnSpawn = false
		billboard.Adornee = head
		billboard.Parent = billboardParent

		local nameLabel = Instance.new("TextLabel")
		nameLabel.Name = "Name"
		nameLabel.BackgroundTransparency = 1
		nameLabel.Position = UDim2.fromOffset(0, 0)
		nameLabel.Size = UDim2.fromOffset(160, 16)
		nameLabel.Font = Enum.Font.GothamBold
		nameLabel.TextSize = 12
		nameLabel.TextScaled = true
		nameLabel.TextColor3 = COLORS.white
		nameLabel.TextStrokeColor3 = COLORS.black
		nameLabel.TextStrokeTransparency = 0.35
		nameLabel.Text = ""
		nameLabel.Parent = billboard

		local infoLabel = Instance.new("TextLabel")
		infoLabel.Name = "Info"
		infoLabel.BackgroundTransparency = 1
		infoLabel.Position = UDim2.fromOffset(0, 16)
		infoLabel.Size = UDim2.fromOffset(160, 14)
		infoLabel.Font = Enum.Font.GothamMedium
		infoLabel.TextSize = 11
		infoLabel.TextScaled = true
		infoLabel.TextColor3 = COLORS.white
		infoLabel.TextStrokeColor3 = COLORS.black
		infoLabel.TextStrokeTransparency = 0.35
		infoLabel.Text = ""
		infoLabel.Parent = billboard

		local healthBack = Instance.new("Frame")
		healthBack.Name = "HealthBack"
		healthBack.Position = UDim2.fromOffset(20, 34)
		healthBack.Size = UDim2.fromOffset(120, 6)
		healthBack.BackgroundColor3 = COLORS.black
		healthBack.BackgroundTransparency = 0.25
		healthBack.BorderSizePixel = 0
		healthBack.ClipsDescendants = true
		healthBack.Parent = billboard

		local healthFill = Instance.new("Frame")
		healthFill.Name = "HealthFill"
		healthFill.Position = UDim2.fromOffset(0, 0)
		healthFill.Size = UDim2.fromOffset(120, 6)
		healthFill.BackgroundColor3 = COLORS.healthHigh
		healthFill.BorderSizePixel = 0
		healthFill.Parent = healthBack

		espEntries[player] = {
			character = character,
			head = head,
			rootPart = rootPart,
			highlight = highlight,
			billboard = billboard,
			nameLabel = nameLabel,
			infoLabel = infoLabel,
			healthFill = healthFill,
		}
	end)
	if not ok then
		if highlight then
			pcall(function()
				highlight:Destroy()
			end)
		end
		if billboard then
			pcall(function()
				billboard:Destroy()
			end)
		end
		espEntries[player] = nil
		return nil
	end
	return espEntries[player]
end

local function getDistanceText(rootPart)
	local camera = Workspace.CurrentCamera
	if camera and rootPart then
		local dist = (camera.CFrame.Position - rootPart.Position).Magnitude
		return string.format("%dm", math.floor(dist + 0.5))
	end
	return "?m"
end

local function updateESP()
	if not config.espMaster then
		clearAllESP()
		return
	end
	local active = {}
	for _, player in ipairs(Players:GetPlayers()) do
		if player ~= LocalPlayer then
			local character = player.Character
			local humanoid = character and character:FindFirstChildOfClass("Humanoid")
			local head = character and character:FindFirstChild("Head")
			local rootPart = character and character:FindFirstChild("HumanoidRootPart")
			local valid = character ~= nil
				and humanoid ~= nil
				and humanoid.Health > 0
				and head ~= nil
				and head:IsA("BasePart")
				and rootPart ~= nil
				and rootPart:IsA("BasePart")
			local show = valid and (config.espAll or not isSameTeam(LocalPlayer, player))
			if show then
				active[player] = true
				local entry = espEntries[player]
				if entry and (entry.character ~= character or not entry.highlight or not entry.highlight.Parent or not entry.billboard or not entry.billboard.Parent) then
					destroyEntry(player)
					entry = nil
				end
				if not entry then
					entry = createEntry(player, character, head, rootPart)
				end
				if entry then
					entry.highlight.Adornee = character
					entry.billboard.Adornee = head
					entry.head = head
					entry.rootPart = rootPart

					local maxHealth = humanoid.MaxHealth
					if typeof(maxHealth) ~= "number" or maxHealth <= 0 then
						maxHealth = 100
					end
					local health = math.clamp(humanoid.Health, 0, maxHealth)
					local ratio = health / maxHealth
					local displayName = player.DisplayName
					if typeof(displayName) ~= "string" or displayName == "" then
						displayName = player.Name
					end
					local teammate = isSameTeam(LocalPlayer, player)
					local safe = isPlayerInSafeZone(player, character, rootPart)
					entry.nameLabel.Text = displayName
					local safeTag = safe and " SAFE" or ""
					entry.infoLabel.Text = string.format("%s | HP %d%s", getDistanceText(rootPart), math.floor(health + 0.5), safeTag)
					entry.infoLabel.TextColor3 = safe and COLORS.safeOutline or COLORS.white
					entry.healthFill.Size = UDim2.fromOffset(math.floor(120 * ratio + 0.5), 6)
					if ratio > 0.5 then
						entry.healthFill.BackgroundColor3 = COLORS.healthHigh
					elseif ratio > 0.25 then
						entry.healthFill.BackgroundColor3 = COLORS.healthMid
					else
						entry.healthFill.BackgroundColor3 = COLORS.healthLow
					end
					entry.highlight.FillTransparency = 1
					entry.highlight.DepthMode = Enum.HighlightDepthMode.AlwaysOnTop
					if teammate then
						entry.highlight.FillColor = COLORS.teamFill
						entry.highlight.OutlineColor = safe and COLORS.safeOutline or COLORS.teamOutline
					else
						entry.highlight.FillColor = COLORS.enemyFill
						entry.highlight.OutlineColor = safe and COLORS.safeOutline or COLORS.enemyOutline
					end
				end
			else
				destroyEntry(player)
			end
		end
	end
	for player in pairs(espEntries) do
		if not active[player] then
			destroyEntry(player)
		end
	end
end

local espInitialOk, espInitialErr = pcall(updateESP)
if not espInitialOk then
	warnOnce("esp_init_error", "[AlkPvP] ESP initial update error: " .. tostring(espInitialErr))
end

local espAccumulator = 0
addConnection(RunService.RenderStepped:Connect(function(deltaTime)
	if destroyed then
		return
	end
	espAccumulator = espAccumulator + deltaTime
	if espAccumulator < (1 / 15) then
		return
	end
	espAccumulator = 0
	local ok, err = pcall(updateESP)
	if not ok then
		warnOnce("esp_error", "[AlkPvP] ESP update error: " .. tostring(err))
	end
end))

addConnection(Players.PlayerRemoving:Connect(function(player)
	destroyEntry(player)
end))
addConnection(LocalPlayer.CharacterRemoving:Connect(clearAllESP))
addConnection(LocalPlayer.CharacterAdded:Connect(clearAllESP))

-- FOV circle: Drawing if available, CoreGui/PlayerGui ring fallback. ----------
local function initFovCircle()
	local drawingLib = nil
	pcall(function()
		if typeof(Drawing) == "table" or typeof(Drawing) == "userdata" then
			if typeof(Drawing.new) == "function" then
				drawingLib = Drawing
			end
		end
	end)
	if drawingLib then
		local ok, circle = pcall(function()
			return drawingLib.new("Circle")
		end)
		if ok and circle then
			local propsOk = pcall(function()
				circle.Visible = config.fovEnabled
				circle.Position = Vector2.new(400, 300)
				circle.Radius = config.fov
				circle.Color = Color3.fromRGB(0, 255, 170)
				circle.Thickness = 2
				circle.Transparency = 0.15
				circle.NumSides = 64
			end)
			if propsOk then
				drawingCircle = circle
				return
			end
			pcall(function()
				circle:Remove()
			end)
		end
	end
	if not GuiParent then
		return
	end
	fovGui = Instance.new("ScreenGui")
	fovGui.Name = "AlkFovCircleGui"
	fovGui.ResetOnSpawn = false
	fovGui.IgnoreGuiInset = true
	fovGui.DisplayOrder = 998
	fovGui.Parent = GuiParent

	fovFrame = Instance.new("Frame")
	fovFrame.Name = "FovRing"
	fovFrame.BackgroundTransparency = 1
	fovFrame.BorderSizePixel = 0
	fovFrame.Active = false
	fovFrame.Parent = fovGui

	local corner = Instance.new("UICorner")
	corner.CornerRadius = UDim.new(1, 0)
	corner.Parent = fovFrame

	local stroke = Instance.new("UIStroke")
	stroke.Thickness = 2
	stroke.Color = Color3.fromRGB(0, 255, 170)
	stroke.Transparency = 0.15
	stroke.Parent = fovFrame
end

local function updateFovCircle()
	local camera = Workspace.CurrentCamera
	local viewport = (camera and camera.ViewportSize) or Vector2.new(1280, 720)
	if viewport.X < 1 or viewport.Y < 1 then
		viewport = Vector2.new(1280, 720)
	end
	local center = viewport * 0.5
	local radius = config.fov
	if drawingCircle then
		pcall(function()
			drawingCircle.Visible = config.fovEnabled
			drawingCircle.Position = center
			drawingCircle.Radius = radius
		end)
	elseif fovFrame then
		fovFrame.Visible = config.fovEnabled
		fovFrame.Size = UDim2.fromOffset(radius * 2, radius * 2)
		fovFrame.Position = UDim2.fromOffset(center.X - radius, center.Y - radius)
	end
end

initFovCircle()
updateFovCircle()

-- Draggable mod menu. ----------------------------------------------------------
local toggleRefreshers = {}

local function createMenu()
	if not GuiParent then
		return
	end
	menuGui = Instance.new("ScreenGui")
	menuGui.Name = "AlkModMenuGui"
	menuGui.ResetOnSpawn = false
	menuGui.IgnoreGuiInset = true
	menuGui.DisplayOrder = 1000
	menuGui.ZIndexBehavior = Enum.ZIndexBehavior.Sibling
	menuGui.Parent = GuiParent

	local mainFrame = Instance.new("Frame")
	mainFrame.Name = "MainFrame"
	mainFrame.Size = UDim2.fromOffset(258, 236)
	mainFrame.Position = UDim2.fromOffset(16, 16)
	mainFrame.BackgroundColor3 = Color3.fromRGB(18, 20, 27)
	mainFrame.BackgroundTransparency = 0.08
	mainFrame.BorderSizePixel = 0
	mainFrame.Active = true
	mainFrame.Parent = menuGui

	local mainCorner = Instance.new("UICorner")
	mainCorner.CornerRadius = UDim.new(0, 8)
	mainCorner.Parent = mainFrame

	local mainStroke = Instance.new("UIStroke")
	mainStroke.Thickness = 1
	mainStroke.Color = Color3.fromRGB(70, 80, 100)
	mainStroke.Transparency = 0.25
	mainStroke.Parent = mainFrame

	local titleBar = Instance.new("Frame")
	titleBar.Name = "TitleBar"
	titleBar.Size = UDim2.new(1, 0, 0, 30)
	titleBar.BackgroundColor3 = Color3.fromRGB(28, 32, 43)
	titleBar.BorderSizePixel = 0
	titleBar.Active = true
	titleBar.Parent = mainFrame

	local titleCorner = Instance.new("UICorner")
	titleCorner.CornerRadius = UDim.new(0, 8)
	titleCorner.Parent = titleBar

	local titleLabel = Instance.new("TextLabel")
	titleLabel.BackgroundTransparency = 1
	titleLabel.Position = UDim2.fromOffset(10, 0)
	titleLabel.Size = UDim2.new(1, -20, 1, 0)
	titleLabel.Font = Enum.Font.GothamBold
	titleLabel.TextSize = 13
	titleLabel.TextColor3 = Color3.fromRGB(235, 240, 255)
	titleLabel.TextXAlignment = Enum.TextXAlignment.Left
	titleLabel.Text = "Alk PvP Menu  |  drag"
	titleLabel.Parent = titleBar

	local function makeToggle(labelText, key, y, onChange)
		local row = Instance.new("TextButton")
		row.Name = "Toggle_" .. key
		row.AutoButtonColor = false
		row.BackgroundTransparency = 1
		row.Position = UDim2.fromOffset(10, y)
		row.Size = UDim2.new(1, -20, 0, 24)
		row.Text = ""
		row.Active = true
		row.Parent = mainFrame

		local label = Instance.new("TextLabel")
		label.BackgroundTransparency = 1
		label.Position = UDim2.fromOffset(2, 0)
		label.Size = UDim2.new(1, -50, 1, 0)
		label.Font = Enum.Font.GothamMedium
		label.TextSize = 13
		label.TextColor3 = Color3.fromRGB(225, 230, 245)
		label.TextXAlignment = Enum.TextXAlignment.Left
		label.Text = labelText
		label.Parent = row

		local switch = Instance.new("Frame")
		switch.Name = "Switch"
		switch.Position = UDim2.new(1, -38, 0, 2)
		switch.Size = UDim2.fromOffset(38, 20)
		switch.BackgroundColor3 = Color3.fromRGB(58, 63, 78)
		switch.BorderSizePixel = 0
		switch.Active = false
		switch.Parent = row

		local switchCorner = Instance.new("UICorner")
		switchCorner.CornerRadius = UDim.new(1, 0)
		switchCorner.Parent = switch

		local thumb = Instance.new("Frame")
		thumb.Name = "Thumb"
		thumb.Size = UDim2.fromOffset(16, 16)
		thumb.Position = UDim2.fromOffset(2, 2)
		thumb.BackgroundColor3 = Color3.fromRGB(245, 247, 255)
		thumb.BorderSizePixel = 0
		thumb.Active = false
		thumb.Parent = switch

		local thumbCorner = Instance.new("UICorner")
		thumbCorner.CornerRadius = UDim.new(1, 0)
		thumbCorner.Parent = thumb

		local function refresh()
			if config[key] then
				switch.BackgroundColor3 = Color3.fromRGB(50, 205, 130)
				thumb.Position = UDim2.fromOffset(20, 2)
			else
				switch.BackgroundColor3 = Color3.fromRGB(58, 63, 78)
				thumb.Position = UDim2.fromOffset(2, 2)
			end
		end
		refresh()
		toggleRefreshers[key] = refresh

		addConnection(row.MouseButton1Click:Connect(function()
			config[key] = not config[key]
			refresh()
			if onChange then
				onChange(config[key])
			end
		end))
	end

	makeToggle("ESP Master", "espMaster", 36, function(enabled)
		if not enabled then
			clearAllESP()
		else
			pcall(updateESP)
		end
	end)
	makeToggle("ESP All Players", "espAll", 62, function()
		pcall(updateESP)
	end)
	makeToggle("Auto Fire", "autoFire", 88)
	makeToggle("Auto Aim / Silent Aim", "autoAim", 114)
	makeToggle("FOV Circle", "fovEnabled", 140, function()
		updateFovCircle()
	end)

	local fovTitle = Instance.new("TextLabel")
	fovTitle.BackgroundTransparency = 1
	fovTitle.Position = UDim2.fromOffset(12, 172)
	fovTitle.Size = UDim2.fromOffset(110, 18)
	fovTitle.Font = Enum.Font.GothamMedium
	fovTitle.TextSize = 12
	fovTitle.TextColor3 = Color3.fromRGB(225, 230, 245)
	fovTitle.TextXAlignment = Enum.TextXAlignment.Left
	fovTitle.Text = "FOV Range"
	fovTitle.Parent = mainFrame

	local fovValue = Instance.new("TextLabel")
	fovValue.Name = "FovValue"
	fovValue.BackgroundTransparency = 1
	fovValue.Position = UDim2.fromOffset(146, 172)
	fovValue.Size = UDim2.fromOffset(100, 18)
	fovValue.Font = Enum.Font.GothamBold
	fovValue.TextSize = 12
	fovValue.TextColor3 = Color3.fromRGB(90, 235, 175)
	fovValue.TextXAlignment = Enum.TextXAlignment.Right
	fovValue.Text = tostring(config.fov) .. " px"
	fovValue.Parent = mainFrame

	local sliderBar = Instance.new("TextButton")
	sliderBar.Name = "FovSlider"
	sliderBar.AutoButtonColor = false
	sliderBar.Position = UDim2.fromOffset(12, 198)
	sliderBar.Size = UDim2.new(1, -24, 0, 12)
	sliderBar.BackgroundColor3 = Color3.fromRGB(48, 53, 67)
	sliderBar.BorderSizePixel = 0
	sliderBar.Text = ""
	sliderBar.Active = true
	sliderBar.Parent = mainFrame

	local sliderCorner = Instance.new("UICorner")
	sliderCorner.CornerRadius = UDim.new(1, 0)
	sliderCorner.Parent = sliderBar

	local sliderFill = Instance.new("Frame")
	sliderFill.Name = "Fill"
	sliderFill.Size = UDim2.new(0, 0, 1, 0)
	sliderFill.BackgroundColor3 = Color3.fromRGB(50, 205, 130)
	sliderFill.BorderSizePixel = 0
	sliderFill.Active = false
	sliderFill.Parent = sliderBar

	local fillCorner = Instance.new("UICorner")
	fillCorner.CornerRadius = UDim.new(1, 0)
	fillCorner.Parent = sliderFill

	local sliderThumb = Instance.new("Frame")
	sliderThumb.Name = "Thumb"
	sliderThumb.Size = UDim2.fromOffset(10, 18)
	sliderThumb.BackgroundColor3 = Color3.fromRGB(245, 247, 255)
	sliderThumb.BorderSizePixel = 0
	sliderThumb.Active = false
	sliderThumb.Parent = sliderBar

	local thumbCorner2 = Instance.new("UICorner")
	thumbCorner2.CornerRadius = UDim.new(0, 3)
	thumbCorner2.Parent = sliderThumb

	local function updateSliderVisual()
		local alpha = math.clamp((config.fov - FOV_MIN) / (FOV_MAX - FOV_MIN), 0, 1)
		sliderFill.Size = UDim2.new(alpha, 0, 1, 0)
		sliderThumb.Position = UDim2.new(alpha, -5, 0.5, -9)
		fovValue.Text = string.format("%d px", math.floor(config.fov + 0.5))
	end

	local function setFovFromX(x)
		local positionX = sliderBar.AbsolutePosition.X
		local width = math.max(sliderBar.AbsoluteSize.X, 1)
		local alpha = math.clamp((x - positionX) / width, 0, 1)
		config.fov = math.floor(FOV_MIN + alpha * (FOV_MAX - FOV_MIN) + 0.5)
		updateSliderVisual()
		updateFovCircle()
	end

	updateSliderVisual()

	local sliderDragging = false
	addConnection(sliderBar.InputBegan:Connect(function(input)
		if input.UserInputType == Enum.UserInputType.MouseButton1 or input.UserInputType == Enum.UserInputType.Touch then
			sliderDragging = true
			setFovFromX(input.Position.X)
		end
	end))
	addConnection(UserInputService.InputChanged:Connect(function(input)
		if not sliderDragging then
			return
		end
		if input.UserInputType == Enum.UserInputType.MouseMovement or input.UserInputType == Enum.UserInputType.Touch then
			setFovFromX(input.Position.X)
		end
	end))
	addConnection(UserInputService.InputEnded:Connect(function(input)
		if input.UserInputType == Enum.UserInputType.MouseButton1 or input.UserInputType == Enum.UserInputType.Touch then
			sliderDragging = false
		end
	end))

	local dragging = false
	local dragOffset = Vector2.new(0, 0)
	addConnection(titleBar.InputBegan:Connect(function(input)
		if input.UserInputType == Enum.UserInputType.MouseButton1 or input.UserInputType == Enum.UserInputType.Touch then
			dragging = true
			dragOffset = Vector2.new(input.Position.X - mainFrame.AbsolutePosition.X, input.Position.Y - mainFrame.AbsolutePosition.Y)
		end
	end))
	addConnection(UserInputService.InputChanged:Connect(function(input)
		if not dragging then
			return
		end
		if input.UserInputType == Enum.UserInputType.MouseMovement or input.UserInputType == Enum.UserInputType.Touch then
			local camera = Workspace.CurrentCamera
			local viewport = (camera and camera.ViewportSize) or Vector2.new(1280, 720)
			local x = input.Position.X - dragOffset.X
			local y = input.Position.Y - dragOffset.Y
			local maxX = math.max(0, viewport.X - mainFrame.AbsoluteSize.X)
			local maxY = math.max(0, viewport.Y - mainFrame.AbsoluteSize.Y)
			mainFrame.Position = UDim2.fromOffset(math.clamp(x, 0, maxX), math.clamp(y, 0, maxY))
		end
	end))
	addConnection(UserInputService.InputEnded:Connect(function(input)
		if input.UserInputType == Enum.UserInputType.MouseButton1 or input.UserInputType == Enum.UserInputType.Touch then
			dragging = false
		end
	end))
end

createMenu()

-- Combat helpers. --------------------------------------------------------------
local function getLocalAliveCharacter()
	local character = LocalPlayer.Character
	if not character or not character.Parent then
		return nil
	end
	local humanoid = character:FindFirstChildOfClass("Humanoid")
	if not humanoid or humanoid.Health <= 0 then
		return nil
	end
	if LocalPlayer:GetAttribute("SpectatingMatchId") ~= nil then
		return nil
	end
	return character, humanoid
end

local function isRolling(character, humanoid)
	if character:GetAttribute("Roll") == true then
		return true
	end
	if humanoid:GetAttribute("MovementRolling") == true then
		return true
	end
	return false
end

local function getEquippedBlaster(character)
	for _, child in ipairs(character:GetChildren()) do
		if child:IsA("Tool") and child:GetAttribute("Mele") ~= true and child:GetAttribute("Knife") ~= true then
			local rangeValue = child:GetAttribute(RANGE_ATTR)
			local ammoValue = child:GetAttribute(AMMO_ATTR)
			if typeof(rangeValue) == "number" or typeof(ammoValue) == "number" then
				return child
			end
		end
	end
	return nil
end

local function getWeaponRange(tool)
	if tool then
		local range = getNumericAttribute(tool, RANGE_ATTR)
		if range and range > 0 then
			return range
		end
	end
	return 1000
end

local function getMuzzlePosition(tool)
	if not tool then
		return nil
	end
	local blaster = tool:FindFirstChild("Blaster")
	local body = blaster and blaster:FindFirstChild("Body")
	local muzzle = body and body:FindFirstChild("MuzzleAttachment")
	if not muzzle and blaster then
		muzzle = blaster:FindFirstChild("MuzzleAttachment", true)
	end
	if not muzzle then
		muzzle = tool:FindFirstChild("MuzzleAttachment", true)
	end
	if muzzle and muzzle:IsA("Attachment") then
		return muzzle.WorldPosition
	end
	local handle = tool:FindFirstChild("Handle")
	if handle and handle:IsA("BasePart") then
		return handle.Position
	end
	local ok, pivot = pcall(function()
		return tool:GetPivot().Position
	end)
	if ok then
		return pivot
	end
	return nil
end

local function getAimPart(character)
	local head = character:FindFirstChild("Head")
	if head and head:IsA("BasePart") then
		return head
	end
	local upperTorso = character:FindFirstChild("UpperTorso")
	if upperTorso and upperTorso:IsA("BasePart") then
		return upperTorso
	end
	local torso = character:FindFirstChild("Torso")
	if torso and torso:IsA("BasePart") then
		return torso
	end
	local root = character:FindFirstChild("HumanoidRootPart")
	if root and root:IsA("BasePart") then
		return root
	end
	return nil
end

local function canDamagePlayer(player)
	local character = player.Character
	local humanoid = character and character:FindFirstChildOfClass("Humanoid")
	if not humanoid or humanoid.Health <= 0 then
		return false
	end
	if canDamageFn then
		local ok, result = pcall(canDamageFn, LocalPlayer, humanoid)
		if ok then
			return result == true
		end
	end
	return fallbackCanDamage(LocalPlayer, humanoid)
end

local function getShotCollisionGroup()
	local side = getTeamSide(LocalPlayer)
	if side ~= nil then
		if side == 1 then
			return "Blue"
		elseif side == 2 then
			return "Red"
		end
	elseif LocalPlayer.Team and not LocalPlayer.Neutral then
		return LocalPlayer.Team.Name
	end
	return nil
end

local function buildExcludeList()
	local exclude = {}
	for _, instance in ipairs(CollectionService:GetTagged(RAY_EXCLUDE_TAG)) do
		exclude[#exclude + 1] = instance
	end
	local localCharacter = LocalPlayer.Character
	if localCharacter then
		exclude[#exclude + 1] = localCharacter
	end
	for _, player in ipairs(Players:GetPlayers()) do
		local character = player.Character
		if character then
			for _, descendant in ipairs(character:GetDescendants()) do
				if descendant:IsA("Tool") then
					exclude[#exclude + 1] = descendant
				end
			end
			if player ~= LocalPlayer then
				local humanoid = character:FindFirstChildOfClass("Humanoid")
				if (not humanoid or humanoid.Health <= 0) or isSameTeam(LocalPlayer, player) then
					exclude[#exclude + 1] = character
				end
			end
		end
	end
	return exclude
end

local function getBestCombatTarget(camera, range, originPos)
	if not camera or not originPos then
		return nil
	end
	local viewport = camera.ViewportSize
	if viewport.X < 1 or viewport.Y < 1 then
		viewport = Vector2.new(1280, 720)
	end
	local center = viewport * 0.5
	local exclude = buildExcludeList()

	local losParams = RaycastParams.new()
	losParams.FilterType = Enum.RaycastFilterType.Exclude
	losParams.IgnoreWater = true
	losParams.FilterDescendantsInstances = exclude
	local collisionGroup = getShotCollisionGroup()
	if collisionGroup then
		pcall(function()
			losParams.CollisionGroup = collisionGroup
		end)
	end

	local bestTarget = nil
	local bestScore = math.huge
	for _, player in ipairs(Players:GetPlayers()) do
		if player ~= LocalPlayer and not isSameTeam(LocalPlayer, player) then
			local character = player.Character
			local humanoid = character and character:FindFirstChildOfClass("Humanoid")
			if character and humanoid and humanoid.Health > 0 then
				local rootPart = character:FindFirstChild("HumanoidRootPart")
				if canDamagePlayer(player) and not isPlayerInSafeZone(player, character, rootPart) then
					local aimPart = getAimPart(character)
					if aimPart then
						local aimPosition = aimPart.Position
						local offset = aimPosition - originPos
						local distance = offset.Magnitude
						if distance > 0.05 and distance <= range then
							local inFov = true
							local screenDistance = 0
							if config.fovEnabled then
								local screenPos = camera:WorldToViewportPoint(aimPosition)
								if screenPos.Z <= 0 then
									inFov = false
								else
									screenDistance = (Vector2.new(screenPos.X, screenPos.Y) - center).Magnitude
									if screenDistance > config.fov then
										inFov = false
									end
								end
							end
							if inFov then
								local okRay, hit = pcall(function()
									return Workspace:Raycast(originPos, offset, losParams)
								end)
								local clear = false
								if okRay then
									if hit == nil then
										clear = true
									elseif hit.Instance == character or (hit.Instance and hit.Instance:IsDescendantOf(character)) then
										clear = true
									end
								end
								if clear then
									local score = config.fovEnabled and screenDistance or distance
									if score < bestScore then
										bestScore = score
										bestTarget = {
											player = player,
											character = character,
											humanoid = humanoid,
											rootPart = rootPart,
											aimPart = aimPart,
											aimPosition = aimPosition,
											distance = distance,
											screenDistance = screenDistance,
										}
									end
								end
							end
						end
					end
				end
			end
		end
	end
	return bestTarget
end

-- Auto Aim: camera aim adjustment after the default camera updates. ------------
pcall(function()
	RunService:UnbindFromRenderStep(BIND_NAME)
end)
RunService:BindToRenderStep(BIND_NAME, Enum.RenderPriority.Camera.Value + 1, function()
	if destroyed then
		return
	end
	updateFovCircle()
	if not config.autoAim then
		return
	end
	local camera = Workspace.CurrentCamera
	if not camera then
		return
	end
	local character, humanoid = getLocalAliveCharacter()
	if not character or not humanoid then
		return
	end
	local rootPart = character:FindFirstChild("HumanoidRootPart")
	if isRolling(character, humanoid) or isPlayerInSafeZone(LocalPlayer, character, rootPart) then
		return
	end
	local tool = getEquippedBlaster(character)
	local range = getWeaponRange(tool)
	local originPos = tool and getMuzzlePosition(tool) or camera.CFrame.Position
	if not originPos then
		originPos = camera.CFrame.Position
	end
	local target = getBestCombatTarget(camera, range, originPos)
	if target then
		pcall(function()
			camera.CFrame = CFrame.lookAt(camera.CFrame.Position, target.aimPosition)
		end)
	end
end)

-- Auto Fire: exact Blaster.Remotes.Shoot path with head-directed origin. -------
local function getReserveForBlaster(tool)
	local reserveFolder = LocalPlayer:FindFirstChild(RESERVE_FOLDER_NAME)
	if not reserveFolder then
		return 0
	end
	local ammoType = tool:GetAttribute(AMMO_TYPE_ATTR)
	local fireMode = tool:GetAttribute(FIRE_MODE_ATTR)
	local normalized = ammoType
	if ammoType ~= "Pistol" and ammoType ~= "Rifle" then
		normalized = (fireMode == "Auto") and "Rifle" or "Pistol"
	end
	local valueName = (normalized == "Rifle") and RESERVE_556_NAME or RESERVE_9MM_NAME
	local valueObject = reserveFolder:FindFirstChild(valueName)
	if valueObject and valueObject:IsA("IntValue") then
		return valueObject.Value
	end
	return 0
end

local function getFireInterval(tool)
	local rate = getNumericAttribute(tool, RATE_ATTR)
	local base = (rate == nil or rate <= 0) and 0.15 or (60 / rate)
	local tolerance = math.clamp(SHOT_FIRE_RATE_TOLERANCE, 0.1, 1)
	return math.max(base, base * tolerance)
end

local function buildRayDirections(originCFrame, rayCount, spreadRadians, timestamp)
	if getRayDirectionsFn then
		local ok, result = pcall(getRayDirectionsFn, originCFrame, rayCount, spreadRadians, timestamp)
		if ok and typeof(result) == "table" and #result > 0 then
			return result
		end
	end
	local directions = {}
	local random = Random.new(timestamp * 100000)
	for index = 1, rayCount do
		local roll = random:NextNumber() * math.pi * 2
		local pitch = random:NextNumber() * spreadRadians
		local direction = (originCFrame * CFrame.Angles(0, 0, roll) * CFrame.Angles(pitch, 0, 0)).LookVector
		directions[index] = direction
	end
	return directions
end

local function fallbackCastRays(originPosition, scaledDirections, rayRadius, exclude)
	local results = {}
	local params = RaycastParams.new()
	params.FilterType = Enum.RaycastFilterType.Exclude
	params.IgnoreWater = true
	params.FilterDescendantsInstances = exclude
	local collisionGroup = getShotCollisionGroup()
	if collisionGroup then
		pcall(function()
			params.CollisionGroup = collisionGroup
		end)
	end
	for index, direction in ipairs(scaledDirections) do
		local result = {
			position = originPosition + direction,
			normal = direction.Unit,
			isHeadshot = false,
		}
		local hit = nil
		local ok = pcall(function()
			if rayRadius > 0 then
				hit = Workspace:Spherecast(originPosition, rayRadius, direction, params)
			else
				hit = Workspace:Raycast(originPosition, direction, params)
			end
		end)
		if ok and hit then
			result.position = hit.Position
			result.normal = hit.Normal
			result.instance = hit.Instance
			local model = hit.Instance and hit.Instance:FindFirstAncestorOfClass("Model")
			local humanoid = model and model:FindFirstChildOfClass("Humanoid")
			if humanoid and fallbackCanDamage(LocalPlayer, humanoid) then
				result.taggedHumanoid = humanoid
				local partName = hit.Instance.Name
				result.isHeadshot = partName == "Head" or partName == "HeadCollision"
			end
		end
		results[index] = result
	end
	return results
end

local function computeRayResults(originCFrame, scaledDirections, rayRadius, exclude)
	if castRaysFn then
		local ok, result = pcall(castRaysFn, LocalPlayer, originCFrame.Position, scaledDirections, rayRadius)
		if ok and typeof(result) == "table" then
			return result
		end
	end
	return fallbackCastRays(originCFrame.Position, scaledDirections, rayRadius, exclude)
end

local function fireAtTarget(tool, target, originPosition, range, timestamp, exclude)
	local spread = getNumericAttribute(tool, SPREAD_ATTR) or 0
	if spread < 0 then
		spread = 0
	end
	local raysPerShot = getNumericAttribute(tool, RAYS_ATTR) or 1
	raysPerShot = math.max(1, math.floor(raysPerShot))
	local rayRadius = getNumericAttribute(tool, RAY_RADIUS_ATTR) or 0
	if rayRadius < 0 then
		rayRadius = 0
	end

	local originCFrame = CFrame.lookAt(originPosition, target.aimPosition)
	local directions = buildRayDirections(originCFrame, raysPerShot, math.rad(spread), timestamp)
	local scaledDirections = {}
	for index = 1, #directions do
		scaledDirections[index] = directions[index] * range
	end

	local rayResults = computeRayResults(originCFrame, scaledDirections, rayRadius, exclude)
	local hitTable = {}
	local hitCount = 0
	for index, result in ipairs(rayResults) do
		if result and result.taggedHumanoid then
			local humanoid = result.taggedHumanoid
			if humanoid.Parent and humanoid.Health > 0 then
				hitTable[tostring(index)] = { humanoid, result.isHeadshot == true }
				hitCount = hitCount + 1
			end
		end
	end

	if hitCount == 0 then
		local params = RaycastParams.new()
		params.FilterType = Enum.RaycastFilterType.Exclude
		params.IgnoreWater = true
		params.FilterDescendantsInstances = exclude
		local collisionGroup = getShotCollisionGroup()
		if collisionGroup then
			pcall(function()
				params.CollisionGroup = collisionGroup
			end)
		end
		local rayOffset = target.aimPosition - originPosition
		local okRay, hit = pcall(function()
			return Workspace:Raycast(originPosition, rayOffset, params)
		end)
		if okRay and (hit == nil or hit.Instance == target.character or (hit.Instance and hit.Instance:IsDescendantOf(target.character))) then
			hitTable["1"] = { target.humanoid, true }
			hitCount = 1
		end
	end

	if hitCount == 0 then
		return false
	end
	local ok, err = pcall(function()
		shootRemote:FireServer(timestamp, tool, originCFrame, hitTable)
	end)
	if not ok then
		warnOnce("shoot_remote_error", "[AlkPvP] Shoot remote call failed: " .. tostring(err))
		return false
	end
	return true
end

local rng = Random.new()
local nextFireAt = 0
local nextReloadAttemptAt = 0
local warnedNoTool = false

local function tryReload(tool, now)
	if not reloadRemote or now < nextReloadAttemptAt then
		return
	end
	if getBoolAttribute(tool, RELOADING_ATTR) then
		return
	end
	local ammo = getNumericAttribute(tool, AMMO_ATTR)
	local magazine = getNumericAttribute(tool, MAGAZINE_ATTR)
	if ammo == nil or magazine == nil or ammo >= magazine then
		return
	end
	if getReserveForBlaster(tool) == 0 then
		return
	end
	nextReloadAttemptAt = now + 0.75
	pcall(function()
		reloadRemote:FireServer(tool)
	end)
	local reloadTime = getNumericAttribute(tool, RELOAD_TIME_ATTR)
	if reloadTime == nil or reloadTime <= 0 then
		reloadTime = 1.5
	end
	nextFireAt = now + reloadTime + rng:NextNumber(0.01, 0.03)
end

addConnection(RunService.Heartbeat:Connect(function()
	local ok, err = pcall(function()
		if destroyed or not config.autoFire then
			return
		end
		local now = os.clock()
		if now < nextFireAt then
			return
		end
		local character, humanoid = getLocalAliveCharacter()
		if not character or not humanoid then
			return
		end
		if isRolling(character, humanoid) then
			return
		end
		local rootPart = character:FindFirstChild("HumanoidRootPart")
		if isPlayerInSafeZone(LocalPlayer, character, rootPart) then
			return
		end

		local tool = getEquippedBlaster(character)
		if not tool then
			if not warnedNoTool then
				warnedNoTool = true
				warn("[AlkPvP] No equipped blaster found; Auto Fire is idle until a blaster is equipped.")
			end
			return
		end
		warnedNoTool = false

		if getBoolAttribute(tool, RELOADING_ATTR) then
			return
		end
		local ammo = getNumericAttribute(tool, AMMO_ATTR)
		if ammo ~= nil and ammo <= 0 then
			tryReload(tool, now)
			return
		end
		if not shootRemote then
			return
		end

		local camera = Workspace.CurrentCamera
		if not camera then
			return
		end
		local range = getWeaponRange(tool)
		local originPosition = getMuzzlePosition(tool)
		if not originPosition then
			return
		end
		local target = getBestCombatTarget(camera, range, originPosition)
		if not target then
			return
		end

		local timestamp = Workspace:GetServerTimeNow()
		local exclude = buildExcludeList()
		local fired = fireAtTarget(tool, target, originPosition, range, timestamp, exclude)
		if not fired then
			nextFireAt = now + 0.03
			return
		end
		local interval = getFireInterval(tool) + rng:NextNumber(0.01, 0.03)
		nextFireAt = now + interval
	end)
	if not ok then
		warnOnce("heartbeat_error", "[AlkPvP] Combat loop error: " .. tostring(err))
	end
end))

-- Resolve game constants, utility modules, and remotes asynchronously. ---------
task.spawn(function()
	local ok, err = pcall(function()
		local blasterFolder = waitChild(ReplicatedStorage, "Blaster", 8)
		if destroyed then
			return
		end
		if not blasterFolder then
			warnOnce("no_blaster", "[AlkPvP] ReplicatedStorage.Blaster missing; Auto Fire disabled (ESP/Menu active).")
			return
		end

		local constantsModule = findChild(blasterFolder, "Constants")
		if constantsModule then
			local constantsOk, constants = pcall(require, constantsModule)
			if constantsOk and typeof(constants) == "table" then
				AMMO_ATTR = (typeof(constants.AMMO_ATTRIBUTE) == "string" and constants.AMMO_ATTRIBUTE) or AMMO_ATTR
				RELOADING_ATTR = (typeof(constants.RELOADING_ATTRIBUTE) == "string" and constants.RELOADING_ATTRIBUTE) or RELOADING_ATTR
				AMMO_TYPE_ATTR = (typeof(constants.AMMO_TYPE_ATTRIBUTE) == "string" and constants.AMMO_TYPE_ATTRIBUTE) or AMMO_TYPE_ATTR
				FIRE_MODE_ATTR = (typeof(constants.FIRE_MODE_ATTRIBUTE) == "string" and constants.FIRE_MODE_ATTRIBUTE) or FIRE_MODE_ATTR
				MAGAZINE_ATTR = (typeof(constants.MAGAZINE_SIZE_ATTRIBUTE) == "string" and constants.MAGAZINE_SIZE_ATTRIBUTE) or MAGAZINE_ATTR
				RANGE_ATTR = (typeof(constants.RANGE_ATTRIBUTE) == "string" and constants.RANGE_ATTRIBUTE) or RANGE_ATTR
				RATE_ATTR = (typeof(constants.RATE_OF_FIRE_ATTRIBUTE) == "string" and constants.RATE_OF_FIRE_ATTRIBUTE) or RATE_ATTR
				RELOAD_TIME_ATTR = (typeof(constants.RELOAD_TIME_ATTRIBUTE) == "string" and constants.RELOAD_TIME_ATTRIBUTE) or RELOAD_TIME_ATTR
				RAYS_ATTR = (typeof(constants.RAYS_PER_SHOT_ATTRIBUTE) == "string" and constants.RAYS_PER_SHOT_ATTRIBUTE) or RAYS_ATTR
				RAY_RADIUS_ATTR = (typeof(constants.RAY_RADIUS_ATTRIBUTE) == "string" and constants.RAY_RADIUS_ATTRIBUTE) or RAY_RADIUS_ATTR
				SPREAD_ATTR = (typeof(constants.SPREAD_ATTRIBUTE) == "string" and constants.SPREAD_ATTRIBUTE) or SPREAD_ATTR
				RAY_EXCLUDE_TAG = (typeof(constants.RAY_EXCLUDE_TAG) == "string" and constants.RAY_EXCLUDE_TAG) or RAY_EXCLUDE_TAG
				RESERVE_FOLDER_NAME = (typeof(constants.RESERVE_FOLDER_NAME) == "string" and constants.RESERVE_FOLDER_NAME) or RESERVE_FOLDER_NAME
				RESERVE_9MM_NAME = (typeof(constants.RESERVE_9MM_VALUE_NAME) == "string" and constants.RESERVE_9MM_VALUE_NAME) or RESERVE_9MM_NAME
				RESERVE_556_NAME = (typeof(constants.RESERVE_556_VALUE_NAME) == "string" and constants.RESERVE_556_VALUE_NAME) or RESERVE_556_NAME
				if typeof(constants.SHOT_FIRE_RATE_TOLERANCE) == "number" then
					SHOT_FIRE_RATE_TOLERANCE = constants.SHOT_FIRE_RATE_TOLERANCE
				end
			end
		end

		local remotesFolder = waitChild(blasterFolder, "Remotes", 5)
		if destroyed then
			return
		end
		local shoot = findChild(remotesFolder, "Shoot")
		if not shoot then
			shoot = waitChild(remotesFolder, "Shoot", 5)
		end
		if destroyed then
			return
		end
		if not shoot then
			warnOnce("no_shoot", "[AlkPvP] Blaster.Remotes.Shoot missing; Auto Fire disabled (ESP/Menu active).")
			return
		end
		shootRemote = shoot

		local reload = findChild(remotesFolder, "Reload")
		if not reload then
			reload = waitChild(remotesFolder, "Reload", 2)
		end
		if not destroyed then
			reloadRemote = reload
		end

		local utilityFolder = findChild(blasterFolder, "Utility")
		if utilityFolder then
			local castModule = findChild(utilityFolder, "castRays")
			if castModule then
				local castOk, result = pcall(require, castModule)
				if castOk and typeof(result) == "function" then
					castRaysFn = result
				end
			end
			local directionsModule = findChild(utilityFolder, "getRayDirections")
			if directionsModule then
				local dirOk, result = pcall(require, directionsModule)
				if dirOk and typeof(result) == "function" then
					getRayDirectionsFn = result
				end
			end
			local damageModule = findChild(utilityFolder, "canPlayerDamageHumanoid")
			if damageModule then
				local damageOk, result = pcall(require, damageModule)
				if damageOk and typeof(result) == "function" then
					canDamageFn = result
				end
			end
		end
	end)
	if not ok then
		warnOnce("setup_error", "[AlkPvP] Combat setup error: " .. tostring(err))
	end
end)

-- Re-run cleanup. --------------------------------------------------------------
local function cleanupAll()
	if destroyed then
		return
	end
	destroyed = true
	pcall(function()
		RunService:UnbindFromRenderStep(BIND_NAME)
	end)
	for i = 1, #connections do
		pcall(function()
			connections[i]:Disconnect()
		end)
	end
	table.clear(connections)
	clearAllESP()
	if drawingCircle then
		pcall(function()
			drawingCircle:Remove()
		end)
		drawingCircle = nil
	end
	if fovGui then
		pcall(function()
			fovGui:Destroy()
		end)
		fovGui = nil
	end
	if menuGui then
		pcall(function()
			menuGui:Destroy()
		end)
		menuGui = nil
	end
	if SharedEnv[STATE_KEY] == cleanupAll then
		SharedEnv[STATE_KEY] = nil
	end
end

SharedEnv[STATE_KEY] = cleanupAll
