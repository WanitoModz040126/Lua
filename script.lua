local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local RunService = game:GetService("RunService")
local Workspace = game:GetService("Workspace")
local CollectionService = game:GetService("CollectionService")

local LocalPlayer = Players.LocalPlayer
if not LocalPlayer then
	return
end

-- Cleanup / re-run guard -----------------------------------------------------
local SharedEnv = (typeof(getgenv) == "function" and getgenv()) or (typeof(_G) == "table" and _G) or {}
local STATE_KEY = "__Alkedion_PvP_ESP_AutoFire_v1"

local oldCleanup = SharedEnv[STATE_KEY]
if typeof(oldCleanup) == "function" then
	pcall(oldCleanup)
end

local destroyed = false
local connections = {}
local espEntries = {}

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

local function cleanupAll()
	if destroyed then
		return
	end
	destroyed = true
	for i = 1, #connections do
		pcall(function()
			connections[i]:Disconnect()
		end)
	end
	table.clear(connections)
	for player in pairs(espEntries) do
		destroyEntry(player)
	end
	table.clear(espEntries)
	if SharedEnv[STATE_KEY] == cleanupAll then
		SharedEnv[STATE_KEY] = nil
	end
end
SharedEnv[STATE_KEY] = cleanupAll

-- Small helpers --------------------------------------------------------------
local warned = {}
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

-- Team rules (match TargetSelector + RaycastExcludeCache/castRays) -----------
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

-- Fallback of ReplicatedStorage/Blaster/Utility/canPlayerDamageHumanoid.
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

-- Safe-zone logic (Shared/SafeZoneUtil + zoneShared/SafeZoneClient) ----------
local safeZoneUtil = nil
do
	local sharedFolder = findChild(ReplicatedStorage, "Shared")
	if sharedFolder then
		local zoneModuleInstance = findChild(sharedFolder, "SafeZoneUtil")
		if zoneModuleInstance then
			local ok, module = pcall(require, zoneModuleInstance)
			if ok and typeof(module) == "table" then
				safeZoneUtil = module
			end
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
	local pos = rootPart and rootPart.Position
	if not pos and character then
		local hrp = character:FindFirstChild("HumanoidRootPart")
		if hrp and hrp:IsA("BasePart") then
			pos = hrp.Position
		end
	end
	return isPointInSafeZone(pos)
end

-- ESP ------------------------------------------------------------------------
local coreGui = nil
do
	local ok, result = pcall(function()
		return game:GetService("CoreGui")
	end)
	if ok then
		coreGui = result
	end
end
local playerGui = nil
do
	local ok, result = pcall(function()
		return LocalPlayer:WaitForChild("PlayerGui", 5)
	end)
	if ok then
		playerGui = result
	end
end

local function getBillboardParent()
	if coreGui then
		return coreGui
	end
	return playerGui
end

local function getHighlightParent()
	if coreGui then
		return coreGui
	end
	local camera = Workspace.CurrentCamera
	if camera then
		return camera
	end
	return playerGui
end

local COLORS = {
	enemyFill = Color3.fromRGB(255, 60, 60),
	enemyOutline = Color3.fromRGB(255, 255, 255),
	safezoneFill = Color3.fromRGB(255, 196, 60),
	safezoneOutline = Color3.fromRGB(255, 235, 160),
	healthHigh = Color3.fromRGB(80, 255, 120),
	healthMid = Color3.fromRGB(255, 210, 70),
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
		highlight.FillTransparency = 0.55
		highlight.OutlineColor = COLORS.enemyOutline
		highlight.OutlineTransparency = 0
		highlight.DepthMode = Enum.HighlightDepthMode.AlwaysOnTop
		highlight.Enabled = true
		highlight.Parent = highlightParent

		billboard = Instance.new("BillboardGui")
		billboard.Name = "AlkEnemyPlate"
		billboard.Size = UDim2.fromOffset(220, 52)
		billboard.StudsOffset = Vector3.new(0, 3.0, 0)
		billboard.AlwaysOnTop = true
		billboard.MaxDistance = 1000
		billboard.LightInfluence = 0
		billboard.ResetOnSpawn = false
		billboard.Adornee = head
		billboard.Parent = billboardParent

		local nameLabel = Instance.new("TextLabel")
		nameLabel.Name = "Name"
		nameLabel.BackgroundTransparency = 1
		nameLabel.Position = UDim2.fromOffset(0, 0)
		nameLabel.Size = UDim2.new(1, 0, 0, 17)
		nameLabel.Font = Enum.Font.GothamBold
		nameLabel.TextScaled = true
		nameLabel.TextColor3 = COLORS.white
		nameLabel.TextStrokeColor3 = COLORS.black
		nameLabel.TextStrokeTransparency = 0.35
		nameLabel.Text = ""
		nameLabel.Parent = billboard

		local infoLabel = Instance.new("TextLabel")
		infoLabel.Name = "Info"
		infoLabel.BackgroundTransparency = 1
		infoLabel.Position = UDim2.fromOffset(0, 17)
		infoLabel.Size = UDim2.new(1, 0, 0, 15)
		infoLabel.Font = Enum.Font.GothamMedium
		infoLabel.TextScaled = true
		infoLabel.TextColor3 = COLORS.white
		infoLabel.TextStrokeColor3 = COLORS.black
		infoLabel.TextStrokeTransparency = 0.35
		infoLabel.Text = ""
		infoLabel.Parent = billboard

		local healthBack = Instance.new("Frame")
		healthBack.Name = "HealthBack"
		healthBack.Position = UDim2.fromOffset(0, 36)
		healthBack.Size = UDim2.new(1, 0, 0, 8)
		healthBack.BackgroundColor3 = COLORS.black
		healthBack.BackgroundTransparency = 0.3
		healthBack.BorderSizePixel = 0
		healthBack.Parent = billboard

		local healthFill = Instance.new("Frame")
		healthFill.Name = "HealthFill"
		healthFill.Position = UDim2.fromOffset(0, 0)
		healthFill.Size = UDim2.new(1, 0, 1, 0)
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

local function getPlayerDistanceText(rootPart)
	local camera = Workspace.CurrentCamera
	if camera and rootPart then
		local dist = (camera.CFrame.Position - rootPart.Position).Magnitude
		return string.format("%dm", math.floor(dist + 0.5))
	end
	return "?m"
end

local function updateESP()
	local camera = Workspace.CurrentCamera
	if not camera then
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
				and player:GetAttribute("SpectatingMatchId") == nil
				and not isSameTeam(LocalPlayer, player)
			if valid then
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
					if not coreGui and entry.highlight.Parent ~= camera then
						pcall(function()
							entry.highlight.Parent = camera
						end)
					end

					local safe = isPlayerInSafeZone(player, character, rootPart)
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
					if displayName ~= player.Name then
						entry.nameLabel.Text = displayName .. " (@" .. player.Name .. ")"
					else
						entry.nameLabel.Text = player.Name
					end
					local safeTag = safe and " [SAFE]" or ""
					entry.infoLabel.Text = string.format("HP %d/%d | %s%s", math.floor(health + 0.5), math.floor(maxHealth + 0.5), getPlayerDistanceText(rootPart), safeTag)
					entry.infoLabel.TextColor3 = safe and COLORS.safezoneOutline or COLORS.white
					entry.healthFill.Size = UDim2.new(math.clamp(ratio, 0, 1), 0, 1, 0)
					if ratio > 0.5 then
						entry.healthFill.BackgroundColor3 = COLORS.healthHigh
					elseif ratio > 0.25 then
						entry.healthFill.BackgroundColor3 = COLORS.healthMid
					else
						entry.healthFill.BackgroundColor3 = COLORS.healthLow
					end
					entry.highlight.FillColor = safe and COLORS.safezoneFill or COLORS.enemyFill
					entry.highlight.OutlineColor = safe and COLORS.safezoneOutline or COLORS.enemyOutline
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

local function clearAllESP()
	for player in pairs(espEntries) do
		destroyEntry(player)
	end
end

-- Show ESP on the first frame, then refresh at ~10 Hz on RenderStepped.
local initialOk, initialErr = pcall(updateESP)
if not initialOk then
	warnOnce("esp_error", "[AlkESP] ESP update error: " .. tostring(initialErr))
end
local espAccumulator = 0
addConnection(RunService.RenderStepped:Connect(function(deltaTime)
	espAccumulator = espAccumulator + deltaTime
	if espAccumulator < 0.1 then
		return
	end
	espAccumulator = 0
	local ok, err = pcall(updateESP)
	if not ok then
		warnOnce("esp_error", "[AlkESP] ESP update error: " .. tostring(err))
	end
end))

addConnection(Players.PlayerRemoving:Connect(function(player)
	destroyEntry(player)
end))
addConnection(LocalPlayer.CharacterRemoving:Connect(clearAllESP))
addConnection(LocalPlayer.CharacterAdded:Connect(clearAllESP))

-- Auto Fire ------------------------------------------------------------------
-- Resolve game modules/remotes without blocking ESP startup.
local function setupAutoFire()
	local blasterFolder = waitChild(ReplicatedStorage, "Blaster", 8)
	if destroyed then
		return
	end
	if not blasterFolder then
		warn("[AlkESP] ReplicatedStorage.Blaster missing; Auto Fire disabled (ESP active).")
		return
	end

	local constants = {}
	local constantsModule = findChild(blasterFolder, "Constants")
	if constantsModule then
		local ok, result = pcall(require, constantsModule)
		if ok and typeof(result) == "table" then
			constants = result
		end
	end

	local AMMO_ATTR = constants.AMMO_ATTRIBUTE or "_ammo"
	local RELOADING_ATTR = constants.RELOADING_ATTRIBUTE or "_reloading"
	local AMMO_TYPE_ATTR = constants.AMMO_TYPE_ATTRIBUTE or "ammoType"
	local FIRE_MODE_ATTR = constants.FIRE_MODE_ATTRIBUTE or "fireMode"
	local MAGAZINE_ATTR = constants.MAGAZINE_SIZE_ATTRIBUTE or "magazineSize"
	local RANGE_ATTR = constants.RANGE_ATTRIBUTE or "range"
	local RATE_ATTR = constants.RATE_OF_FIRE_ATTRIBUTE or "rateOfFire"
	local RELOAD_TIME_ATTR = constants.RELOAD_TIME_ATTRIBUTE or "reloadTime"
	local RAYS_ATTR = constants.RAYS_PER_SHOT_ATTRIBUTE or "raysPerShot"
	local RAY_RADIUS_ATTR = constants.RAY_RADIUS_ATTRIBUTE or "rayRadius"
	local SPREAD_ATTR = constants.SPREAD_ATTRIBUTE or "spread"
	local RAY_EXCLUDE_TAG = constants.RAY_EXCLUDE_TAG or "RayExclude"
	local RESERVE_FOLDER_NAME = constants.RESERVE_FOLDER_NAME or "BlasterAmmo"
	local RESERVE_9MM = constants.RESERVE_9MM_VALUE_NAME or "NineMM"
	local RESERVE_556 = constants.RESERVE_556_VALUE_NAME or "FiveFiveSix"
	local SHOT_FIRE_RATE_TOLERANCE = constants.SHOT_FIRE_RATE_TOLERANCE
	if typeof(SHOT_FIRE_RATE_TOLERANCE) ~= "number" then
		SHOT_FIRE_RATE_TOLERANCE = 0.65
	end

	local remotesFolder = waitChild(blasterFolder, "Remotes", 5)
	if destroyed then
		return
	end
	local shootRemote = findChild(remotesFolder, "Shoot")
	if not shootRemote then
		-- One short wait in case remotes are still streaming in.
		shootRemote = waitChild(remotesFolder, "Shoot", 5)
	end
	if destroyed then
		return
	end
	if not shootRemote then
		warn("[AlkESP] ReplicatedStorage.Blaster.Remotes.Shoot missing; Auto Fire disabled (ESP active).")
		return
	end
	local reloadRemote = findChild(remotesFolder, "Reload")
	if not reloadRemote then
		reloadRemote = waitChild(remotesFolder, "Reload", 2)
	end
	if destroyed then
		return
	end

	local utilityFolder = findChild(blasterFolder, "Utility")
	local castRaysFn = nil
	local getRayDirectionsFn = nil
	local canDamageFn = nil
	if utilityFolder then
		local castModule = findChild(utilityFolder, "castRays")
		if castModule then
			local ok, result = pcall(require, castModule)
			if ok and typeof(result) == "function" then
				castRaysFn = result
			end
		end
		local dirsModule = findChild(utilityFolder, "getRayDirections")
		if dirsModule then
			local ok, result = pcall(require, dirsModule)
			if ok and typeof(result) == "function" then
				getRayDirectionsFn = result
			end
		end
		local damageModule = findChild(utilityFolder, "canPlayerDamageHumanoid")
		if damageModule then
			local ok, result = pcall(require, damageModule)
			if ok and typeof(result) == "function" then
				canDamageFn = result
			end
		end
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

	local function getMuzzlePosition(tool)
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

	local function getAimPoint(character, humanoid)
		local upperTorso = character:FindFirstChild("UpperTorso")
		if upperTorso and upperTorso:IsA("BasePart") then
			return upperTorso.Position
		end
		local torso = character:FindFirstChild("Torso")
		if torso and torso:IsA("BasePart") then
			return torso.Position
		end
		local root = humanoid.RootPart or character:FindFirstChild("HumanoidRootPart")
		if root and root:IsA("BasePart") then
			return root.Position + Vector3.new(0, 0.8, 0)
		end
		local head = character:FindFirstChild("Head")
		if head and head:IsA("BasePart") then
			return head.Position
		end
		return nil
	end

	-- Mirror RaycastExcludeCache.buildExcludeList(player, false):
	-- RayExclude-tagged instances, all player Tools, dead characters, teammates, self.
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

	local function findAutoTarget(originPosition, range)
		local exclude = buildExcludeList()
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

		local bestTarget = nil
		local bestDistance = math.huge
		for _, player in ipairs(Players:GetPlayers()) do
			if player ~= LocalPlayer and not isSameTeam(LocalPlayer, player) then
				local character = player.Character
				local humanoid = character and character:FindFirstChildOfClass("Humanoid")
				local rootPart = character and character:FindFirstChild("HumanoidRootPart")
				if character and humanoid and humanoid.Health > 0 and rootPart and rootPart:IsA("BasePart") then
					if canDamagePlayer(player) and not isPlayerInSafeZone(player, character, rootPart) then
						local aimPoint = getAimPoint(character, humanoid)
						if aimPoint then
							local offset = aimPoint - originPosition
							local distance = offset.Magnitude
							if distance > 0.01 and distance <= range and distance < bestDistance then
								local hit = Workspace:Raycast(originPosition, offset, params)
								local clear = false
								if not hit then
									clear = true
								elseif hit.Instance and (hit.Instance == character or hit.Instance:IsDescendantOf(character)) then
									clear = true
								end
								if clear then
									bestDistance = distance
									bestTarget = {
										player = player,
										character = character,
										humanoid = humanoid,
										rootPart = rootPart,
										aimPoint = aimPoint,
										distance = distance,
									}
								end
							end
						end
					end
				end
			end
		end
		return bestTarget
	end

	-- Mirror BlasterController.getSecondsPerShot + Constants tolerance floor.
	local function getFireInterval(tool)
		local rate = getNumericAttribute(tool, RATE_ATTR)
		local base = (rate == nil or rate <= 0) and 0.15 or (60 / rate)
		local tolerance = math.clamp(SHOT_FIRE_RATE_TOLERANCE, 0.1, 2)
		-- Use the full base interval; tolerance only acts as a lower-bound guard.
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
			if index == 1 or spreadRadians <= 0 then
				directions[index] = originCFrame.LookVector
			else
				local roll = random:NextNumber() * math.pi * 2
				local pitch = random:NextNumber() * spreadRadians
				directions[index] = (originCFrame * CFrame.Angles(0, 0, roll) * CFrame.Angles(pitch, 0, 0)).LookVector
			end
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
		local valueName = (normalized == "Rifle") and RESERVE_556 or RESERVE_9MM
		local valueObject = reserveFolder:FindFirstChild(valueName)
		if valueObject and valueObject:IsA("IntValue") then
			return valueObject.Value
		end
		return 0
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

	local function fireAtTarget(tool, target, originPosition, range, exclude, timestamp)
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

		local originCFrame = CFrame.lookAt(originPosition, target.aimPoint)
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
			return false
		end
		if not target.humanoid.Parent or target.humanoid.Health <= 0 then
			return false
		end

		local ok, err = pcall(function()
			shootRemote:FireServer(timestamp, tool, originCFrame, hitTable)
		end)
		if not ok then
			warnOnce("shoot_remote_error", "[AlkESP] Shoot remote call failed: " .. tostring(err))
		end
		return true
	end

	local function onHeartbeat()
		if destroyed then
			return
		end
		local now = os.clock()
		if now < nextFireAt then
			return
		end

		local character = LocalPlayer.Character
		if not character or not character.Parent then
			return
		end
		local humanoid = character:FindFirstChildOfClass("Humanoid")
		if not humanoid or humanoid.Health <= 0 then
			return
		end
		if LocalPlayer:GetAttribute("SpectatingMatchId") ~= nil then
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
				warn("[AlkESP] No equipped blaster tool found; Auto Fire idle until a blaster is equipped.")
			end
			return
		end

		if getBoolAttribute(tool, RELOADING_ATTR) then
			return
		end

		local ammo = getNumericAttribute(tool, AMMO_ATTR)
		if ammo == nil or ammo <= 0 then
			tryReload(tool, now)
			return
		end

		local range = getNumericAttribute(tool, RANGE_ATTR)
		if range == nil or range <= 0 then
			range = 1000
		end
		local originPosition = getMuzzlePosition(tool)
		if not originPosition then
			return
		end
		local target = findAutoTarget(originPosition, range)
		if not target then
			return
		end

		local timestamp = Workspace:GetServerTimeNow()
		local exclude = buildExcludeList()
		local fired = fireAtTarget(tool, target, originPosition, range, exclude, timestamp)
		if not fired then
			-- No ray tagged the target (e.g. spread); retry shortly without spending cooldown.
			nextFireAt = os.clock() + 0.03
			return
		end
		local interval = getFireInterval(tool) + rng:NextNumber(0.01, 0.03)
		nextFireAt = os.clock() + interval
	end

	if destroyed then
		return
	end
	addConnection(RunService.Heartbeat:Connect(function()
		local ok, err = pcall(onHeartbeat)
		if not ok then
			warnOnce("autofire_error", "[AlkESP] Auto Fire update error: " .. tostring(err))
		end
	end))
end

task.spawn(function()
	local ok, err = pcall(setupAutoFire)
	if not ok then
		warnOnce("autofire_setup_error", "[AlkESP] Auto Fire setup error: " .. tostring(err))
	end
end)
