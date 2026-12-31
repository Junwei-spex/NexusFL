-- Nexus

local Players = game:GetService("Players")
local RunService = game:GetService("RunService")
if not RunService:IsClient() then return end

local Lighting = game:GetService("Lighting")
local Stats = game:GetService("Stats")
local TweenService = game:GetService("TweenService")
local UserInputService = game:GetService("UserInputService")
local GuiService = game:GetService("GuiService")

local player = Players.LocalPlayer
if not player then return end

local playerGui = player:WaitForChild("PlayerGui")

-- CONFIG
local CONFIG = {
	BackgroundImage = "", -- Để trống sẽ dùng nền code mặc định
	LogoImage = "rbxthumb://type=Asset&id=92868899626432&w=150&h=150",
	ToggleKey = Enum.KeyCode.RightShift, -- Phím tắt mở/đóng trên PC

	StartHidden = true, -- true = lúc đầu chỉ hiện logo nổi
	StartTier = 0, -- 0 = TẮT, 1 = TRUNG BÌNH (MED), 2 = SIÊU GIẢM (ULTRA)
	StartAdaptive = false, -- true = bật sẵn Tự động (FPS + Auto-Detect 2 tầng)

	UpdateInterval = 0.5,
	MedFPSThreshold = 42, -- FPS dưới ngưỡng này -> tự bật MED
	UltraFPSThreshold = 26, -- FPS dưới ngưỡng này -> tự leo ULTRA
	RecoverFPSThreshold = 52, -- FPS ổn trên ngưỡng này mới tự hạ về TẮT

	LowSamplesNeeded = 4, -- ~2s FPS thấp mới tự bật theo FPS
	RecoverSamplesNeeded = 16, -- ~8s FPS ổn mới tự tắt
	MinAutoHold = 12, -- thời gian giữ tối thiểu (giây)
	MaxAutoHold = 120, -- giới hạn tăng dần khi tụt FPS lặp lại
	ManualOffCooldown = 60, -- tạm nghỉ Auto (giây) sau khi người dùng bấm TẮT thủ công

	-- Tự phát hiện chiêu/VFX nổ hàng loạt & khựng frame (chỉ chạy khi bật công tắc Tự động)
	AutoDetectEnabled = true,
	DetectWindowSec = 1.0, -- cửa sổ đếm VFX mới sinh
	MedSpawnThreshold = 35, -- >= 35 VFX/giây -> bật MED (hoặc leo ULTRA nếu đang MED)
	UltraSpikeMs = 55, -- 1 frame giật >= 55ms -> leo thẳng ULTRA
	DetectCooldownSec = 3, -- giãn cách giữa các lần auto-detect

	UseFallbackScanner = true,
	DisableTrails = true,
	DisableBeams = true,
	DisableLights = true,
	DisableHighlights = true,
	DisableExplosions = true,
	DisableDecals = true, -- ẩn toàn bộ Decal/Texture để giảm hình ảnh mạnh
	HideParticleBursts = true, -- chặn ParticleEmitter:Emit()
	KeepColorCorrection = true,
	AffectGlobalShadows = true,
	OptimizeAtmosphere = true,
	OptimizeWater = true,

	-- Tối ưu BasePart bằng weak table (0 connection/part)
	-- Tối ưu vật liệu/bóng theo lát quét; không tạo connection riêng cho từng part.
	OptimizeBaseParts = true,
	KeepCharacterParts = true, -- giữ nguyên nhân vật người chơi
	KeepNPCParts = true, -- giữ nguyên NPC/boss có Humanoid
	KeepCameraParts = true, -- giữ nguyên viewmodel trong CurrentCamera
	KeepSpecialMaterials = false, -- false = giảm cả Neon/ForceField

	-- Thiết lập riêng cho tầng 2 (SIÊU GIẢM / ULTRA) để triệt tiêu hiệu ứng chiêu còn sót
	-- Ẩn part không va chạm trong VFX và part mới spawn khi ULTRA.
	UltraHideNonCollideVFX = true,
	-- Chế độ mạnh: ẩn mọi part không va chạm ngoài nhân vật/NPC.
	UltraHideAllNonCollide = true, -- true = ẩn MỌI BasePart không va chạm ngoài nhân vật/NPC (cẩn thận mất lá cây/đồ trang trí)
	UltraHideVFXSpecialMesh = true, -- ẩn mesh của VFX trong lượt quét chia nhỏ
	UltraDisableVFXGuis = true, -- tắt BillboardGui/SurfaceGui trong VFXFolders
	UltraDisableAllWorldGuis = true, -- chế độ mạnh: tắt BillboardGui/SurfaceGui thế giới (có thể ẩn nhãn quest)
	DelayedRecheckSec = 0, -- tránh tạo hàng loạt task.delay khi skill spawn VFX dồn dập

	VFXFolders = { "_WorldOrigin", "Effects", "VFX", "FX", "Projectiles", "Particles", "Debris" },
	MaxAncestorCheckDepth = 10,
	ScanTimeBudgetMs = 3, -- ngân sách ms/frame khi quét hoặc khôi phục
}

-- CLEAN OLD GUI (an toàn cả với SignalBehavior = Deferred)
local hadOldHud = false
local old = playerGui:FindFirstChild("NEXUS_HUD")
if old then
	hadOldHud = true
	old:Destroy()
end

-- STATE (0 = OFF | 1 = MED | 2 = ULTRA)
local currentTier = 0
local manualTier = nil -- nil = không khóa thủ công; 1 hoặc 2 = khóa thủ công ở tier đó
local autoTier = 0
local adaptive = CONFIG.StartAdaptive
local destroyed = false

local lowSamples = 0
local goodSamples = 0
local autoHold = CONFIG.MinAutoHold
local autoEnabledAt = 0
local autoRestoredAt = -math.huge
local autoPausedUntil = 0
local lastDetectAt = -math.huge

-- Ring-ish queue O(1) cho timestamp VFX spawn
local detectTimestamps = {}
local detectHead = 1
local pendingAdded = {}
local pendingAddedHead = 1
local pendingAddedTail = 0
local pendingAddedSet = setmetatable({}, { __mode = "k" })
local pendingWorkerRunning = false

local HIDDEN_SEQ = NumberSequence.new(1)
local ZERO_SEQ = NumberSequence.new(0)
local SPECIAL_MATERIALS = {
	[Enum.Material.Neon] = true,
	[Enum.Material.Glass] = true,
	[Enum.Material.ForceField] = true,
}
local VFX_FOLDER_SET = {}
for _, folderName in ipairs(CONFIG.VFXFolders) do
	VFX_FOLDER_SET[folderName] = true
end

local scanToken = 0
local isScanning = false
local isRestoring = false
local reducedEffectCount = 0
local reducedPartCount = 0
local savedLighting = nil
local savedTerrain = nil
local lightingConns = {}
local saved = {} -- [obj] = { tier = number, props = { [prop] = { original, forced } }, conns = {} }
local savedParts = setmetatable({}, { __mode = "k" }) -- [obj] = { [prop] = original } (0 connection!)
local connections = {}
local activeTweens = {}
local uiTweens = {}
local headerTextCache = ""
local lastAdaptiveVisual = nil
local lastRingTier = nil
local updateUI = nil -- forward ref

local function track(connection)
	table.insert(connections, connection)
	return connection
end

local function cancelTweens(list)
	for _, tween in ipairs(list) do
		tween:Cancel()
	end
	table.clear(list)
end

local function playUITween(key, tween)
	if uiTweens[key] then
		uiTweens[key]:Cancel()
	end
	uiTweens[key] = tween
	tween:Play()
end

local function getTimeBudget()
	local ms = tonumber(CONFIG.ScanTimeBudgetMs) or 6
	return math.clamp(ms, 1, 20) / 1000
end

local function refreshUI()
	if updateUI then
		updateUI()
	end
end

--==================================================
-- EFFECT MANAGEMENT (2-TIER: MED / ULTRA)
--==================================================

local function isHiddenSeq(ns)
	local kps = ns.Keypoints
	for _, kp in ipairs(kps) do
		if kp.Value < 1 or kp.Envelope ~= 0 then
			return false
		end
	end
	return #kps > 0
end

local function isZeroSeq(ns)
	local kps = ns.Keypoints
	for _, kp in ipairs(kps) do
		if kp.Value > 0 or kp.Envelope ~= 0 then
			return false
		end
	end
	return #kps > 0
end

local function isForcedValue(prop, value, forced)
	if typeof(value) == "NumberSequence" then
		if prop == "Transparency" then
			return isHiddenSeq(value)
		elseif prop == "Size" then
			return isZeroSeq(value)
		end
	end
	return value == forced
end

local function inManagedRoot(obj)
	return obj:IsDescendantOf(workspace) or obj:IsDescendantOf(Lighting)
end

local function hasNexusKeep(obj)
	local cur, d = obj, 0
	local maxD = CONFIG.MaxAncestorCheckDepth
	while cur and cur ~= workspace and cur ~= Lighting and cur ~= game and d < maxD do
		if cur:GetAttribute("NexusKeep") then
			return true
		end
		cur, d = cur.Parent, d + 1
	end
	return false
end

local function buildCharSet()
	local set = {}
	for _, plr in ipairs(Players:GetPlayers()) do
		local char = plr.Character
		if char then
			set[char] = true
		end
	end
	return set
end

local function isUnderVFXFolder(obj)
	local cur, d = obj.Parent, 0
	local maxD = CONFIG.MaxAncestorCheckDepth
	while cur and cur ~= workspace and cur ~= game and d < maxD do
		if cur.Parent == workspace and VFX_FOLDER_SET[cur.Name] then
			return true
		end
		cur, d = cur.Parent, d + 1
	end
	return false
end

local function isProtectedCharacterOrNPC(obj, charSet, camera, checkNPC)
	local cur, d = obj, 0
	local maxD = CONFIG.MaxAncestorCheckDepth
	while cur and cur ~= workspace and cur ~= Lighting and cur ~= game and d < maxD do
		if cur:GetAttribute("NexusKeep") then
			return true
		end
		if CONFIG.KeepCameraParts and camera and cur == camera then
			return true
		end
		if CONFIG.KeepCharacterParts then
			if charSet then
				if charSet[cur] then return true end
			elseif Players:GetPlayerFromCharacter(cur) ~= nil then
				return true
			end
		end
		if checkNPC and CONFIG.KeepNPCParts and cur:IsA("Model") and cur:FindFirstChildOfClass("Humanoid") ~= nil then
			return true
		end
		cur, d = cur.Parent, d + 1
	end
	return false
end

local function isVFXSpawnObj(obj)
	return obj:IsA("ParticleEmitter") or obj:IsA("Trail") or obj:IsA("Beam")
		or obj:IsA("Fire") or obj:IsA("Smoke") or obj:IsA("Sparkles")
		or obj:IsA("Explosion") or obj:IsA("Highlight")
end

local function getEffectForcedProps(obj, tier)
	if obj:IsA("ParticleEmitter") then
		if CONFIG.HideParticleBursts or tier >= 2 then
			return {
				Enabled = false,
				Rate = 0,
				Transparency = HIDDEN_SEQ,
				Size = ZERO_SEQ,
			}
		end
		return { Enabled = false, Rate = 0 }
	end
	if obj:IsA("Fire") or obj:IsA("Smoke") or obj:IsA("Sparkles") then
		return { Enabled = false }
	end
	if CONFIG.DisableExplosions and obj:IsA("Explosion") then
		return { Visible = false }
	end
	if CONFIG.DisableTrails and obj:IsA("Trail") then
		return { Enabled = false }
	end
	if CONFIG.DisableBeams and obj:IsA("Beam") then
		return { Enabled = false, Transparency = HIDDEN_SEQ }
	end
	if CONFIG.DisableLights and obj:IsA("Light") then
		return { Enabled = false }
	end
	if CONFIG.DisableHighlights and obj:IsA("Highlight") then
		return { Enabled = false }
	end
	if obj:IsA("PostEffect") then
		if CONFIG.KeepColorCorrection and obj:IsA("ColorCorrectionEffect") then
			return nil
		end
		return { Enabled = false }
	end
	if CONFIG.OptimizeAtmosphere then
		if obj:IsA("Atmosphere") then
			return { Density = 0, Glare = 0, Haze = 0 }
		end
		if obj:IsA("Clouds") then
			return { Enabled = false }
		end
	end
	return nil
end

local function disconnectEntry(entry)
	for _, conn in ipairs(entry.conns) do
		conn:Disconnect()
	end
	table.clear(entry.conns)
end

local function restoreEntry(obj, entry, shouldRestore)
	disconnectEntry(entry)
	if not shouldRestore then return end
	for prop, state in pairs(entry.props) do
		local ok, cur = pcall(function()
			return obj[prop]
		end)
		if ok and cur ~= state.original then
			pcall(function()
				obj[prop] = state.original
			end)
		end
	end
end

local function restorePartProps(obj, props)
	for prop, original in pairs(props) do
		local ok, cur = pcall(function()
			return obj[prop]
		end)
		if ok and cur ~= original then
			pcall(function()
				obj[prop] = original
			end)
		end
	end
end

local function forget(obj, shouldRestore)
	local entry = saved[obj]
	if not entry then return end
	saved[obj] = nil
	reducedEffectCount = math.max(0, reducedEffectCount - 1)
	restoreEntry(obj, entry, shouldRestore)
end

local function lockProp(target, store, prop, forcedVal, trackList)
	local ok, original = pcall(function()
		return target[prop]
	end)
	if not ok then return end
	store[prop] = original
	if original ~= forcedVal then
		pcall(function()
			target[prop] = forcedVal
		end)
	end
	table.insert(trackList, target:GetPropertyChangedSignal(prop):Connect(function()
		if currentTier <= 0 then return end
		local curOk, cur = pcall(function()
			return target[prop]
		end)
		if not curOk or cur == forcedVal then return end
		store[prop] = cur
		pcall(function()
			target[prop] = forcedVal
		end)
	end))
end

local function applyEnvironmentLock()
	if CONFIG.AffectGlobalShadows and not savedLighting then
		savedLighting = {}
		lockProp(Lighting, savedLighting, "GlobalShadows", false, lightingConns)
		lockProp(Lighting, savedLighting, "ShadowSoftness", 0, lightingConns)
		lockProp(Lighting, savedLighting, "EnvironmentDiffuseScale", 0, lightingConns)
		lockProp(Lighting, savedLighting, "EnvironmentSpecularScale", 0, lightingConns)
	end

	if CONFIG.OptimizeWater and not savedTerrain then
		local terrain = workspace.Terrain
		if terrain then
			savedTerrain = {}
			lockProp(terrain, savedTerrain, "WaterWaveSize", 0, lightingConns)
			lockProp(terrain, savedTerrain, "WaterWaveSpeed", 0, lightingConns)
			lockProp(terrain, savedTerrain, "WaterReflectance", 0, lightingConns)
			lockProp(terrain, savedTerrain, "WaterTransparency", 0, lightingConns)
		end
	end
end

local function restoreEnvironment()
	for _, conn in ipairs(lightingConns) do
		conn:Disconnect()
	end
	table.clear(lightingConns)

	if savedLighting then
		restorePartProps(Lighting, savedLighting)
		savedLighting = nil
	end
	if savedTerrain then
		local terrain = workspace.Terrain
		if terrain then
			restorePartProps(terrain, savedTerrain)
		end
		savedTerrain = nil
	end
end

-- Merge props mới nếu object đã có trong savedParts (quan trọng khi leo MED -> ULTRA)
local function applyPartProps(obj, propsToForce)
	local existing = savedParts[obj]
	local isNew = existing == nil
	local store = existing
	for prop, forcedVal in pairs(propsToForce) do
		if not store or store[prop] == nil then
			local ok, cur = pcall(function()
				return obj[prop]
			end)
			if ok and cur ~= forcedVal then
				store = store or {}
				store[prop] = cur
				pcall(function()
					obj[prop] = forcedVal
				end)
			end
		else
			-- Đã lưu original rồi nhưng game có thể vừa đổi lại property (vd: Transparency tween)
			local ok, cur = pcall(function()
				return obj[prop]
			end)
			if ok and cur ~= forcedVal then
				store[prop] = cur
				pcall(function()
					obj[prop] = forcedVal
				end)
			end
		end
	end
	if store and isNew then
		savedParts[obj] = store
		reducedPartCount += 1
	end
end

local function attachEffectProps(obj, entry, forcedMap, isEmitterOrTrail)
	for prop, forcedVal in pairs(forcedMap) do
		if not entry.props[prop] then
			local ok, original = pcall(function()
				return obj[prop]
			end)
			if ok then
				entry.props[prop] = { original = original, forced = forcedVal }
				if not isForcedValue(prop, original, forcedVal) then
					pcall(function()
						obj[prop] = forcedVal
					end)
				end
				-- Lưu ý: nếu script game đặt property về đúng giá trị forced (vd. Enabled = false)
				-- trong lúc đang LowFX, GetPropertyChangedSignal không phân biệt được để cập nhật original.
				table.insert(entry.conns, obj:GetPropertyChangedSignal(prop):Connect(function()
					if currentTier <= 0 or saved[obj] ~= entry then return end
					local curOk, cur = pcall(function()
						return obj[prop]
					end)
					if not curOk or isForcedValue(prop, cur, forcedVal) then return end
					entry.props[prop].original = cur
					pcall(function()
						obj[prop] = forcedVal
					end)
					if isEmitterOrTrail and prop == "Enabled" then
						pcall(function()
							obj:Clear()
						end)
					end
				end))
			end
		end
	end
end

local function reduceObj(obj, tier, charSet, camera, isDynamicSpawn)
	if tier <= 0 or not CONFIG.UseFallbackScanner or destroyed then return end

	-- 1. Các hiệu ứng chuẩn (ParticleEmitter, Trail, Beam, Fire, Smoke, Sparkles, Explosion, Light, Highlight, PostEffect, Atmosphere, Clouds)
	local forcedMap = getEffectForcedProps(obj, tier)
	if forcedMap then
		if not inManagedRoot(obj) or hasNexusKeep(obj) then return end
		local isEmitterOrTrail = obj:IsA("ParticleEmitter") or obj:IsA("Trail")
		local existing = saved[obj]
		if existing then
			if tier > existing.tier then
				existing.tier = tier
				attachEffectProps(obj, existing, forcedMap, isEmitterOrTrail)
				if isEmitterOrTrail then
					pcall(function()
						obj:Clear()
					end)
				end
			end
			return
		end

		local entry = { tier = tier, props = {}, conns = {} }
		saved[obj] = entry
		reducedEffectCount += 1

		attachEffectProps(obj, entry, forcedMap, isEmitterOrTrail)

		if isEmitterOrTrail then
			pcall(function()
				obj:Clear()
			end)
		end

		table.insert(entry.conns, obj.AncestryChanged:Connect(function()
			if saved[obj] == entry and not inManagedRoot(obj) then
				forget(obj, true)
			end
		end))

		table.insert(entry.conns, obj.Destroying:Connect(function()
			if saved[obj] == entry then
				forget(obj, false)
			end
		end))
		return
	end

	-- 2. BasePart (MED: giảm vật liệu/bóng | ULTRA: ẩn thêm part VFX/chiêu thức không va chạm)
	if obj:IsA("BasePart") then
		if obj:IsA("Terrain") or not obj:IsDescendantOf(workspace) then return end
		if obj.Name == "HumanoidRootPart" then return end

		local wantsHideVFX = false
		if tier >= 2 and CONFIG.UltraHideNonCollideVFX and not obj.CanCollide and obj.Transparency < 1 then
			if CONFIG.UltraHideAllNonCollide
				or isDynamicSpawn
				or isUnderVFXFolder(obj)
				or obj.Material == Enum.Material.Neon
				or obj.Material == Enum.Material.ForceField
			then
				wantsHideVFX = true
			end
		end

		local wantsOptimize = CONFIG.OptimizeBaseParts
			and obj.Transparency < 1
			and not (CONFIG.KeepSpecialMaterials and SPECIAL_MATERIALS[obj.Material])

		if not wantsHideVFX and not wantsOptimize then return end
		if isProtectedCharacterOrNPC(obj, charSet, camera, wantsHideVFX) then return end

		local props = {}
		if wantsOptimize then
			props.Material = Enum.Material.SmoothPlastic
			props.Reflectance = 0
			props.CastShadow = false
		end
		if wantsHideVFX then
			props.Transparency = 1
			props.CastShadow = false
		end
		applyPartProps(obj, props)
		return
	end

	-- 3. Tầng ULTRA: SpecialMesh trong VFXFolders / gắn trên part đã ẩn / mới spawn
	if tier >= 2 and CONFIG.UltraHideVFXSpecialMesh and obj:IsA("SpecialMesh") then
		local parent = obj.Parent
		if not parent or not obj:IsDescendantOf(workspace) then return end
		local shouldHideMesh = isDynamicSpawn or isUnderVFXFolder(obj) or (savedParts[parent] and savedParts[parent].Transparency ~= nil)
		if shouldHideMesh and not isProtectedCharacterOrNPC(obj, charSet, camera, true) then
			applyPartProps(obj, { Scale = Vector3.zero })
		end
		return
	end

	-- 4. Tầng ULTRA: BillboardGui / SurfaceGui (mặc định chỉ tắt trong VFXFolders để giữ tên NPC/quest)
	if tier >= 2 and (obj:IsA("BillboardGui") or obj:IsA("SurfaceGui")) then
		if not obj:IsDescendantOf(workspace) then return end
		local hideGui = CONFIG.UltraDisableAllWorldGuis or (CONFIG.UltraDisableVFXGuis and isUnderVFXFolder(obj))
		if hideGui and not isProtectedCharacterOrNPC(obj, charSet, camera, not CONFIG.UltraDisableAllWorldGuis) then
			applyPartProps(obj, { Enabled = false })
		end
		return
	end

	-- 5. Decal / Texture (tùy chọn DisableDecals hoặc trong VFXFolders ở ULTRA)
	if obj:IsA("Decal") or obj:IsA("Texture") then
		if not obj:IsDescendantOf(workspace) or obj.Transparency >= 1 then return end
		local hideDecal = CONFIG.DisableDecals or (tier >= 2 and CONFIG.UltraHideNonCollideVFX and isUnderVFXFolder(obj))
		if hideDecal and not isProtectedCharacterOrNPC(obj, charSet, camera, true) then
			applyPartProps(obj, { Transparency = 1 })
		end
	end
end

local function restoreAll(async, token)
	if not async then
		isScanning = false
		isRestoring = false
		while true do
			local obj, entry = next(saved)
			if not obj then break end
			saved[obj] = nil
			restoreEntry(obj, entry, true)
		end
		while true do
			local obj, props = next(savedParts)
			if not obj then break end
			savedParts[obj] = nil
			restorePartProps(obj, props)
		end
		reducedEffectCount = 0
		reducedPartCount = 0
		restoreEnvironment()
		return
	end

	isScanning = false
	isRestoring = true
	refreshUI()
	local budget = getTimeBudget()

	task.spawn(function()
		local sliceStart = os.clock()
		while token == scanToken and currentTier == 0 and not destroyed do
			local obj, entry = next(saved)
			if not obj then break end
			saved[obj] = nil
			reducedEffectCount = math.max(0, reducedEffectCount - 1)
			restoreEntry(obj, entry, true)
			if os.clock() - sliceStart >= budget then
				task.wait()
				sliceStart = os.clock()
			end
		end

		while token == scanToken and currentTier == 0 and not destroyed do
			local obj, props = next(savedParts)
			if not obj then break end
			savedParts[obj] = nil
			reducedPartCount = math.max(0, reducedPartCount - 1)
			restorePartProps(obj, props)
			if os.clock() - sliceStart >= budget then
				task.wait()
				sliceStart = os.clock()
			end
		end

		if token == scanToken and currentTier == 0 and not destroyed then
			reducedEffectCount = 0
			reducedPartCount = 0
			restoreEnvironment()
			isRestoring = false
			refreshUI()
		end
	end)
end

local function scanContainer(container, token, tier, charSet, camera, budget)
	if not container then return end
	-- Duyệt theo từng node thay vì GetDescendants() tạo một bảng rất lớn cùng lúc.
	local stack = container:GetChildren()
	local sliceStart = os.clock()
	while #stack > 0 do
		if token ~= scanToken or currentTier ~= tier or destroyed then return end
		local obj = table.remove(stack)
		local children = obj:GetChildren()
		for _, child in ipairs(children) do
			stack[#stack + 1] = child
		end
		reduceObj(obj, tier, charSet, camera, false)
		if os.clock() - sliceStart >= budget then
			refreshUI()
			task.wait()
			sliceStart = os.clock()
			camera = workspace.CurrentCamera
		end
	end
end

local function applyTier(tier)
	tier = math.clamp(tier, 0, 2)
	if tier == currentTier then return end
	currentTier = tier
	scanToken += 1
	local token = scanToken

	if not CONFIG.UseFallbackScanner then
		refreshUI()
		return
	end

	if tier == 0 then
		restoreAll(true, token)
		return
	end

	isRestoring = false
	isScanning = true
	applyEnvironmentLock()
	refreshUI()

	task.spawn(function()
		local budget = getTimeBudget()
		local charSet = buildCharSet()
		local camera = workspace.CurrentCamera

		-- Quét mỗi nhánh đúng một lần; Workspace bao gồm Terrain và các thư mục VFX.
		scanContainer(Lighting, token, tier, charSet, camera, budget)
		if token ~= scanToken or currentTier ~= tier or destroyed then return end
		scanContainer(workspace, token, tier, charSet, camera, budget)

		if token == scanToken and currentTier == tier and not destroyed then
			isScanning = false
			refreshUI()
		end
	end)
end

local function resetSamples()
	lowSamples = 0
	goodSamples = 0
end

local function triggerAutoDetect(forceTier)
	if not adaptive or not CONFIG.AutoDetectEnabled or destroyed then return end
	local now = os.clock()
	if now < autoPausedUntil then return end
	if (now - lastDetectAt) < CONFIG.DetectCooldownSec then return end

	local targetTier = math.max(forceTier or 1, currentTier)
	if manualTier and targetTier <= manualTier then return end

	lastDetectAt = now
	if autoTier == 0 and now - autoRestoredAt < 30 then
		autoHold = math.min(autoHold * 2, CONFIG.MaxAutoHold)
	elseif autoTier == 0 then
		autoHold = CONFIG.MinAutoHold
	end
	autoTier = targetTier
	autoEnabledAt = now
	resetSamples()
	applyTier(targetTier)
end

local function onAdded(obj, isWorkspace)
	if destroyed then return end
	if currentTier > 0 and CONFIG.UseFallbackScanner and not pendingAddedSet[obj] then
		pendingAddedSet[obj] = true
		pendingAddedTail += 1
		pendingAdded[pendingAddedTail] = { obj, isWorkspace }
		if not pendingWorkerRunning then
			pendingWorkerRunning = true
			task.spawn(function()
				local sliceStart = os.clock()
				while not destroyed and pendingAddedHead <= pendingAddedTail do
					local item = pendingAdded[pendingAddedHead]
					pendingAdded[pendingAddedHead] = nil
					pendingAddedHead += 1
					local addedObj, addedToWorkspace = item[1], item[2]
					pendingAddedSet[addedObj] = nil
					if addedObj.Parent and currentTier > 0 then
						reduceObj(addedObj, currentTier, nil, workspace.CurrentCamera, addedToWorkspace)
					end
					if os.clock() - sliceStart >= getTimeBudget() then
						task.wait()
						sliceStart = os.clock()
					end
				end
				table.clear(pendingAdded)
				pendingAddedHead = 1
				pendingAddedTail = 0
				pendingWorkerRunning = false
			end)
		end
	end

	-- Đếm VFX spawn burst theo cửa sổ thời gian (O(1) head pointer)
	if isWorkspace and adaptive and CONFIG.AutoDetectEnabled and isVFXSpawnObj(obj) then
		local now = os.clock()
		local cutoff = now - CONFIG.DetectWindowSec
		table.insert(detectTimestamps, now)
		while detectHead <= #detectTimestamps and detectTimestamps[detectHead] < cutoff do
			detectTimestamps[detectHead] = nil
			detectHead += 1
		end
		local activeCount = #detectTimestamps - detectHead + 1
		if activeCount == 0 then
			table.clear(detectTimestamps)
			detectHead = 1
		elseif detectHead > 64 then
			local newBuf = {}
			for i = detectHead, #detectTimestamps do
				table.insert(newBuf, detectTimestamps[i])
			end
			detectTimestamps = newBuf
			detectHead = 1
		end
		if activeCount >= CONFIG.MedSpawnThreshold then
			triggerAutoDetect(currentTier >= 1 and 2 or 1)
		end
	end
end

track(workspace.DescendantAdded:Connect(function(obj)
	onAdded(obj, true)
end))
track(Lighting.DescendantAdded:Connect(function(obj)
	onAdded(obj, false)
end))

--==================================================
-- GUI
--==================================================

local WIDTH, HEIGHT = 400, 340
local GREEN = Color3.fromRGB(53, 242, 154)
local FPS_GOOD = Color3.fromRGB(75, 230, 160)
local FPS_WARN = Color3.fromRGB(255, 200, 90)
local FPS_BAD = Color3.fromRGB(255, 100, 100)
local PURPLE = Color3.fromRGB(155, 123, 255)
local TEXT = Color3.fromRGB(226, 238, 238)
local MUTED = Color3.fromRGB(140, 162, 166)
local SURFACE = Color3.fromRGB(16, 24, 26)
local ULTRA_RED = Color3.fromRGB(225, 78, 66)
local ULTRA_DIM = Color3.fromRGB(72, 28, 26)
local MED_DIM = Color3.fromRGB(22, 56, 46)
local DARK_TEXT = Color3.fromRGB(3, 24, 15)

local function new(className, props, parent)
	local obj = Instance.new(className)
	for key, value in pairs(props) do
		obj[key] = value
	end
	obj.Parent = parent
	return obj
end

local function round(parent, radius)
	new("UICorner", { CornerRadius = UDim.new(0, radius) }, parent)
end

local function label(parent, props)
	props.BackgroundTransparency = 1
	props.TextColor3 = props.TextColor3 or TEXT
	props.Font = props.Font or Enum.Font.GothamMedium
	return new("TextLabel", props, parent)
end

local gui = new("ScreenGui", {
	Name = "NEXUS_HUD",
	ResetOnSpawn = false,
	DisplayOrder = 20,
	IgnoreGuiInset = true,
	ZIndexBehavior = Enum.ZIndexBehavior.Sibling,
}, playerGui)

local main = new("Frame", {
	Name = "Main",
	Active = true,
	AnchorPoint = Vector2.new(0.5, 0),
	Position = UDim2.new(0.5, 0, 0, 64),
	Size = UDim2.fromOffset(WIDTH, HEIGHT),
	BackgroundColor3 = Color3.fromRGB(4, 8, 9),
	BorderSizePixel = 0,
}, gui)
round(main, 16)

local stroke = new("UIStroke", { Color = Color3.new(1, 1, 1), Thickness = 1.5, Transparency = 0.25 }, main)
new("UIGradient", { Color = ColorSequence.new(GREEN, PURPLE), Rotation = 35 }, stroke)

if CONFIG.BackgroundImage ~= "" then
	local art = new("ImageLabel", {
		Size = UDim2.fromScale(1, 1),
		BackgroundTransparency = 1,
		Image = CONFIG.BackgroundImage,
		ScaleType = Enum.ScaleType.Crop,
	}, main)
	round(art, 16)
end

local shade = new("Frame", {
	Size = UDim2.fromScale(1, 1),
	BackgroundColor3 = Color3.new(0, 0, 0),
	BorderSizePixel = 0,
}, main)
round(shade, 16)
new("UIGradient", {
	Rotation = 90,
	Transparency = NumberSequence.new({
		NumberSequenceKeypoint.new(0, 0.2),
		NumberSequenceKeypoint.new(0.2, 0.9),
		NumberSequenceKeypoint.new(0.56, 0.95),
		NumberSequenceKeypoint.new(0.68, 0.18),
		NumberSequenceKeypoint.new(1, 0.04),
	}),
}, shade)

-- BẢNG NHÀ PHÁT TRIỂN
local creditsCard = new("Frame", {
	Position = UDim2.fromOffset(12, 60),
	Size = UDim2.fromOffset(376, 144),
	BackgroundColor3 = SURFACE,
	BackgroundTransparency = 0.42,
	BorderSizePixel = 0,
}, main)
round(creditsCard, 12)
local creditsStroke = new("UIStroke", { Color = Color3.new(1, 1, 1), Thickness = 1, Transparency = 0.55 }, creditsCard)
new("UIGradient", { Color = ColorSequence.new(GREEN, PURPLE), Rotation = 15 }, creditsStroke)

label(creditsCard, {
	Position = UDim2.fromOffset(14, 8),
	Size = UDim2.new(1, -28, 0, 16),
	Text = "NHÀ PHÁT TRIỂN",
	Font = Enum.Font.GothamBold,
	TextSize = 11,
	TextColor3 = MUTED,
	TextXAlignment = Enum.TextXAlignment.Left,
})

local function createCreditRow(index, role, name, accent, nameColor)
	local row = new("Frame", {
		Position = UDim2.fromOffset(10, 28 + (index - 1) * 27),
		Size = UDim2.new(1, -20, 0, 23),
		BackgroundColor3 = Color3.fromRGB(8, 14, 16),
		BackgroundTransparency = 0.45,
		BorderSizePixel = 0,
	}, creditsCard)
	round(row, 7)

	local dot = new("Frame", {
		AnchorPoint = Vector2.new(0, 0.5),
		Position = UDim2.new(0, 9, 0.5, 0),
		Size = UDim2.fromOffset(7, 7),
		BackgroundColor3 = accent,
		BorderSizePixel = 0,
	}, row)
	round(dot, 4)

	label(row, {
		Position = UDim2.fromOffset(24, 0),
		Size = UDim2.new(0.62, -24, 1, 0),
		Text = name,
		Font = Enum.Font.GothamBold,
		TextSize = 12,
		TextColor3 = nameColor or TEXT,
		TextXAlignment = Enum.TextXAlignment.Left,
	})

	label(row, {
		AnchorPoint = Vector2.new(1, 0),
		Position = UDim2.new(1, -10, 0, 0),
		Size = UDim2.new(0.38, -10, 1, 0),
		Text = role,
		Font = Enum.Font.Code,
		TextSize = 11,
		TextColor3 = accent,
		TextXAlignment = Enum.TextXAlignment.Right,
	})
end

createCreditRow(1, "ADMIN", "Dboyzi", GREEN, GREEN)
createCreditRow(2, "AI DEV", "ChatGPT 6 Astra", PURPLE, TEXT)
createCreditRow(3, "AI DEV", "Gemini Helium", FPS_GOOD, TEXT)
createCreditRow(4, "AI DEV", "Gemini Carbon", Color3.fromRGB(110, 195, 255), TEXT)

-- THANH KÉO (không phủ lên nút X)
local dragBar = new("Frame", {
	Size = UDim2.new(1, -56, 0, 52),
	BackgroundTransparency = 1,
	Active = true,
}, main)

local logo = new("ImageLabel", {
	Position = UDim2.fromOffset(12, 10),
	Size = UDim2.fromOffset(36, 36),
	BackgroundColor3 = SURFACE,
	Image = CONFIG.LogoImage,
}, dragBar)
round(logo, 10)

label(dragBar, {
	Position = UDim2.fromOffset(58, 10),
	Size = UDim2.fromOffset(260, 20),
	Text = "Nexus",
	Font = Enum.Font.GothamBold,
	TextSize = 18,
	TextXAlignment = Enum.TextXAlignment.Left,
})

local header = label(dragBar, {
	Position = UDim2.fromOffset(58, 30),
	Size = UDim2.fromOffset(274, 16),
	Text = "",
	Font = Enum.Font.Code,
	TextSize = 12,
	TextColor3 = MUTED,
	TextXAlignment = Enum.TextXAlignment.Left,
})

local hideButton = new("TextButton", {
	AnchorPoint = Vector2.new(1, 0),
	Position = UDim2.new(1, -12, 0, 12),
	Size = UDim2.fromOffset(32, 32),
	BackgroundColor3 = SURFACE,
	BackgroundTransparency = 0.25,
	AutoButtonColor = false,
	Text = "X",
	TextColor3 = TEXT,
	Font = Enum.Font.GothamBold,
	TextSize = 16,
}, main)
round(hideButton, 10)

-- THÔNG SỐ
local metrics = {}

local function createMetric(index, name, title, color)
	local box = new("Frame", {
		Position = UDim2.fromOffset(12 + (index - 1) * 96, 214),
		Size = UDim2.fromOffset(88, 42),
		BackgroundColor3 = SURFACE,
		BackgroundTransparency = 0.3,
		BorderSizePixel = 0,
	}, main)
	round(box, 10)

	metrics[name] = label(box, {
		Position = UDim2.fromOffset(0, 2),
		Size = UDim2.new(1, 0, 0, 24),
		Text = "--",
		Font = Enum.Font.Code,
		TextSize = 20,
		TextColor3 = color,
	})
	label(box, {
		Position = UDim2.fromOffset(0, 25),
		Size = UDim2.new(1, 0, 0, 14),
		Text = title,
		TextSize = 11,
		TextColor3 = MUTED,
	})
end

createMetric(1, "FPS", "FPS", GREEN)
createMetric(2, "MEM", "RAM client", TEXT)
createMetric(3, "PING", "Ping ms", TEXT)
createMetric(4, "FRAME", "Khung ms", PURPLE)

-- 2 NÚT TẦNG (bấm lại nút đang bật để tắt): GIẢM TRUNG BÌNH / SIÊU GIẢM
local function createTierButton(x, text)
	local btn = new("TextButton", {
		Position = UDim2.fromOffset(x, 262),
		Size = UDim2.fromOffset(184, 38),
		BorderSizePixel = 0,
		AutoButtonColor = false,
		Font = Enum.Font.GothamBold,
		TextSize = 13,
		Text = text,
		BackgroundColor3 = SURFACE,
		TextColor3 = TEXT,
	}, main)
	round(btn, 10)
	return btn
end

local btnMed = createTierButton(12, "GIẢM TRUNG BÌNH")
local btnUltra = createTierButton(204, "SIÊU GIẢM")

-- CÔNG TẮC TỰ ĐỘNG (FPS + AUTO-DETECT 2 TẦNG)
label(main, {
	Position = UDim2.fromOffset(14, 309),
	Size = UDim2.fromOffset(310, 22),
	Text = "Tự động 2 tầng (FPS + nổ VFX)",
	TextSize = 13,
	TextXAlignment = Enum.TextXAlignment.Left,
})

local adaptiveButton = new("TextButton", {
	Position = UDim2.fromOffset(344, 309),
	Size = UDim2.fromOffset(44, 22),
	BackgroundColor3 = SURFACE,
	Text = "",
	AutoButtonColor = false,
}, main)
round(adaptiveButton, 11)

local knob = new("Frame", {
	Position = UDim2.fromOffset(3, 3),
	Size = UDim2.fromOffset(16, 16),
	BackgroundColor3 = TEXT,
	BorderSizePixel = 0,
}, adaptiveButton)
round(knob, 8)

-- LOGO NỔI
local openButton = new("ImageButton", {
	AnchorPoint = Vector2.new(0.5, 0),
	Position = UDim2.new(0.5, 0, 0, 64),
	Size = UDim2.fromOffset(56, 56),
	BackgroundColor3 = SURFACE,
	AutoButtonColor = false,
	Image = CONFIG.LogoImage,
}, gui)
round(openButton, 28)

local ring = new("UIStroke", { Color = Color3.new(1, 1, 1), Thickness = 2.5 }, openButton)
local ringGradient = new("UIGradient", {}, ring)
local ringTween = TweenService:Create(
	ringGradient,
	TweenInfo.new(4, Enum.EasingStyle.Linear, Enum.EasingDirection.InOut, -1),
	{ Rotation = 360 }
)

local statusDot = new("Frame", {
	Position = UDim2.new(1, -14, 1, -14),
	Size = UDim2.fromOffset(12, 12),
	BackgroundColor3 = GREEN,
	BorderSizePixel = 0,
	Visible = false,
}, openButton)
round(statusDot, 6)

--==================================================
-- MỞ / ĐÓNG / KÉO
--==================================================

local scale = new("UIScale", {}, main)
local fitScale = 1
local panelPos = main.Position
local isOpen = not CONFIG.StartHidden
local animating = false
local drag

main.Visible = isOpen
openButton.Visible = not isOpen
if openButton.Visible then
	ringTween:Play()
end

local OPEN_INFO = TweenInfo.new(0.32, Enum.EasingStyle.Back, Enum.EasingDirection.Out)
local CLOSE_INFO = TweenInfo.new(0.2, Enum.EasingStyle.Quad, Enum.EasingDirection.In)

local function isPointer(input)
	return input.UserInputType == Enum.UserInputType.MouseButton1
		or input.UserInputType == Enum.UserInputType.Touch
end

local function isSamePointerEnd(startInput, endInput)
	if endInput == startInput then
		return true
	end
	return startInput.UserInputType == Enum.UserInputType.MouseButton1
		and endInput.UserInputType == Enum.UserInputType.MouseButton1
end

local function getSafeInsets()
	if not gui.IgnoreGuiInset then
		return 0, 0
	end
	local ok, topLeft, bottomRight = pcall(function()
		return GuiService:GetGuiInset()
	end)
	if ok and typeof(topLeft) == "Vector2" then
		local top = math.max(0, topLeft.Y)
		local bottom = (typeof(bottomRight) == "Vector2") and math.max(0, bottomRight.Y) or 0
		return top, bottom
	end
	return 58, 0
end

local function clampPosition(x, y, width, height)
	local view = gui.AbsoluteSize
	if view.X <= 0 or view.Y <= 0 then
		return UDim2.new(0.5, x, 0, y)
	end
	local topInset, bottomInset = getSafeInsets()
	local minY = topInset + 6
	local maxY = math.max(minY, view.Y - bottomInset - height - 6)
	local limitX = math.max(0, (view.X - width) / 2 - 6)
	return UDim2.new(
		0.5, math.clamp(x, -limitX, limitX),
		0, math.clamp(y, minY, maxY)
	)
end

local function panelSize()
	return Vector2.new(WIDTH, HEIGHT) * fitScale
end

local function logoSize()
	return Vector2.new(56, 56)
end

local function clampTo(position, size)
	return clampPosition(position.X.Offset, position.Y.Offset, size.X, size.Y)
end

local function setOpen(open)
	if destroyed or animating or open == isOpen then return end
	animating, isOpen, drag = true, open, nil
	cancelTweens(activeTweens)

	local info = open and OPEN_INFO or CLOSE_INFO
	if open then
		ringTween:Pause()
		panelPos = clampTo(panelPos, panelSize())
		main.Position = openButton.Position
		scale.Scale = fitScale * 0.15
		main.Visible = true
		openButton.Visible = false
	else
		panelPos = main.Position
	end

	local posTween = TweenService:Create(main, info, { Position = open and panelPos or openButton.Position })
	local scaleTween = TweenService:Create(scale, info, { Scale = open and fitScale or fitScale * 0.15 })
	table.insert(activeTweens, posTween)
	table.insert(activeTweens, scaleTween)

	scaleTween.Completed:Once(function()
		if destroyed then return end
		table.clear(activeTweens)
		scale.Scale = fitScale
		main.Visible = open
		openButton.Visible = not open
		if openButton.Visible then
			ringTween:Play()
		end
		animating = false
	end)

	posTween:Play()
	scaleTween:Play()
end

local function makeDraggable(handle, target, getSize, onTap)
	track(handle.InputBegan:Connect(function(input)
		if isPointer(input) and not animating then
			drag = {
				input = input,
				start = input.Position,
				origin = target.Position,
				target = target,
				getSize = getSize,
				onTap = onTap,
				moved = false,
			}
		end
	end))
end

makeDraggable(dragBar, main, panelSize)
makeDraggable(openButton, openButton, logoSize, function()
	setOpen(true)
end)

track(UserInputService.InputChanged:Connect(function(input)
	if not drag then return end
	local isMouse = drag.input.UserInputType == Enum.UserInputType.MouseButton1
		and input.UserInputType == Enum.UserInputType.MouseMovement
	if not (isMouse or input == drag.input) then return end

	local delta = input.Position - drag.start
	drag.moved = drag.moved or delta.Magnitude > 8
	if drag.moved then
		local size = drag.getSize()
		drag.target.Position = clampPosition(
			drag.origin.X.Offset + delta.X,
			drag.origin.Y.Offset + delta.Y,
			size.X,
			size.Y
		)
	end
end))

track(UserInputService.InputEnded:Connect(function(input)
	if not drag or not isSamePointerEnd(drag.input, input) then return end

	local finished = drag
	drag = nil
	if not finished.moved and finished.onTap then
		finished.onTap()
	end
end))

track(UserInputService.WindowFocusReleased:Connect(function()
	drag = nil
end))

track(hideButton.Activated:Connect(function()
	setOpen(false)
end))

track(UserInputService.InputBegan:Connect(function(input, processed)
	if not processed and CONFIG.ToggleKey and input.KeyCode == CONFIG.ToggleKey then
		setOpen(not isOpen)
	end
end))

local function pressable(button, key)
	local press = new("UIScale", {}, button)
	local activeInput = nil

	local function to(value)
		playUITween(key, TweenService:Create(press, TweenInfo.new(0.08), { Scale = value }))
	end

	local function release()
		if activeInput ~= nil then
			activeInput = nil
			to(1)
		end
	end

	track(button.InputBegan:Connect(function(input)
		if isPointer(input) then
			activeInput = input
			to(0.95)
		end
	end))
	track(button.InputEnded:Connect(function(input)
		if activeInput and isSamePointerEnd(activeInput, input) then
			release()
		end
	end))
	track(UserInputService.InputEnded:Connect(function(input)
		if activeInput and isSamePointerEnd(activeInput, input) then
			release()
		end
	end))
	track(button.MouseLeave:Connect(function()
		if activeInput and activeInput.UserInputType == Enum.UserInputType.MouseButton1 then
			release()
		end
	end))
	track(UserInputService.WindowFocusReleased:Connect(release))
end

pressable(btnMed, "press_med")
pressable(btnUltra, "press_ultra")
pressable(adaptiveButton, "press_adapt")
pressable(hideButton, "press_hide")

-- TỰ CO GIÃN THEO MÀN HÌNH
local function fit()
	local view = gui.AbsoluteSize
	if view.X <= 0 or view.Y <= 0 then return end
	local topInset, bottomInset = getSafeInsets()
	local usableH = math.max(120, view.Y - topInset - bottomInset - 16)
	fitScale = math.clamp(math.min((view.X - 24) / WIDTH, usableH / HEIGHT), 0.5, 1)
	panelPos = clampTo(panelPos, panelSize())
	openButton.Position = clampTo(openButton.Position, logoSize())
	if not animating then
		scale.Scale = fitScale
		if isOpen then
			main.Position = clampTo(main.Position, panelSize())
		end
	end
end

track(gui:GetPropertyChangedSignal("AbsoluteSize"):Connect(fit))
fit()

--==================================================
-- TRẠNG THÁI NÚT & TỰ ĐỘNG
--==================================================

local function formatCount(n)
	if n >= 1000 then
		return string.format("%.1fk", n / 1000)
	end
	return tostring(n)
end

updateUI = function()
	local tierName = currentTier == 2 and "ULTRA" or (currentTier == 1 and "MED" or "OFF")
	local text, color
	if currentTier > 0 and isScanning then
		text, color = string.format("Quét %s... (%s FX · %s part)", tierName, formatCount(reducedEffectCount), formatCount(reducedPartCount)), currentTier == 2 and FPS_BAD or GREEN
	elseif currentTier == 0 and isRestoring then
		text, color = "Đang khôi phục...", MUTED
	elseif currentTier > 0 then
		local prefix = (autoTier > 0 and (not manualTier or autoTier > manualTier)) and "Auto " or ""
		text, color = string.format("%s%s (%s FX · %s part)", prefix, tierName, formatCount(reducedEffectCount), formatCount(reducedPartCount)), currentTier == 2 and FPS_BAD or GREEN
	elseif adaptive and os.clock() < autoPausedUntil then
		text, color = "Bình thường (Tạm nghỉ)", MUTED
	elseif adaptive then
		text, color = "Bình thường · Tự động", MUTED
	else
		text, color = "Hiệu ứng bình thường", MUTED
	end

	if text ~= headerTextCache then
		headerTextCache = text
		header.Text = text
	end
	header.TextColor3 = color

	-- Nút 2 tầng (bấm lại nút đang bật để tắt)
	btnMed.Text = currentTier == 1 and "TRUNG BÌNH · BẬT" or "GIẢM TRUNG BÌNH"
	btnMed.BackgroundColor3 = currentTier == 1 and GREEN or MED_DIM
	btnMed.TextColor3 = currentTier == 1 and DARK_TEXT or GREEN

	btnUltra.Text = currentTier == 2 and "SIÊU GIẢM · BẬT" or "SIÊU GIẢM"
	btnUltra.BackgroundColor3 = currentTier == 2 and ULTRA_RED or ULTRA_DIM
	btnUltra.TextColor3 = currentTier == 2 and Color3.new(1, 1, 1) or FPS_BAD

	-- Logo nổi
	statusDot.Visible = currentTier > 0 or isScanning or isRestoring
	statusDot.BackgroundColor3 = currentTier == 2 and FPS_BAD or (isRestoring and FPS_WARN or GREEN)
	if lastRingTier ~= currentTier then
		lastRingTier = currentTier
		ringGradient.Color = ColorSequence.new(
			currentTier == 2 and FPS_BAD or GREEN,
			currentTier == 0 and PURPLE or TEXT
		)
	end

	-- Công tắc Tự động (chỉ chạy tween khi trạng thái thay đổi)
	if lastAdaptiveVisual ~= adaptive then
		lastAdaptiveVisual = adaptive
		local info = TweenInfo.new(0.18)
		playUITween("knob", TweenService:Create(knob, info, { Position = UDim2.fromOffset(adaptive and 25 or 3, 3) }))
		playUITween("adaptiveBg", TweenService:Create(adaptiveButton, info, {
			BackgroundColor3 = adaptive and PURPLE or SURFACE,
		}))
	end
end

local function toggleTier(targetTier)
	if currentTier == targetTier then
		manualTier = nil
		autoTier = 0
		if adaptive then
			autoPausedUntil = os.clock() + CONFIG.ManualOffCooldown
		end
		resetSamples()
		applyTier(0)
	else
		manualTier = targetTier
		autoTier = 0
		autoPausedUntil = 0
		resetSamples()
		applyTier(targetTier)
	end
	refreshUI()
end

track(btnMed.Activated:Connect(function()
	toggleTier(1)
end))

track(btnUltra.Activated:Connect(function()
	toggleTier(2)
end))

track(adaptiveButton.Activated:Connect(function()
	adaptive = not adaptive
	autoPausedUntil = 0
	autoHold = CONFIG.MinAutoHold
	autoRestoredAt = -math.huge
	table.clear(detectTimestamps)
	detectHead = 1
	resetSamples()
	if not adaptive and autoTier > 0 then
		autoTier = 0
		if not manualTier then
			applyTier(0)
		end
	end
	refreshUI()
end))

local function updateAdaptive(fps)
	if not adaptive then return end

	local now = os.clock()
	if currentTier == 0 and now < autoPausedUntil then
		resetSamples()
		return
	end

	-- Nếu đang giữ thủ công ULTRA thì không tự làm gì
	if manualTier == 2 then return end

	lowSamples = fps < CONFIG.MedFPSThreshold and lowSamples + 1 or 0
	goodSamples = fps >= CONFIG.RecoverFPSThreshold and goodSamples + 1 or 0

	if fps <= CONFIG.UltraFPSThreshold and lowSamples >= math.max(2, math.floor(CONFIG.LowSamplesNeeded / 2)) then
		triggerAutoDetect(2)
	elseif currentTier == 0 and not manualTier and fps <= CONFIG.MedFPSThreshold and lowSamples >= CONFIG.LowSamplesNeeded then
		triggerAutoDetect(1)
	elseif autoTier > 0
		and not manualTier
		and goodSamples >= CONFIG.RecoverSamplesNeeded
		and (now - autoEnabledAt) >= autoHold
	then
		autoTier = 0
		autoRestoredAt = now
		resetSamples()
		applyTier(0)
		refreshUI()
	end
end

--==================================================
-- PERFORMANCE MONITOR
--==================================================

local function readNumber(getter)
	local ok, result = pcall(getter)
	if ok and typeof(result) == "number" then
		return string.format("%.0f", result)
	end
	return "N/A"
end

local function readPing()
	local ok, pingSec = pcall(function()
		return player:GetNetworkPing()
	end)
	if ok and typeof(pingSec) == "number" and pingSec > 0 then
		return string.format("%.0f", pingSec * 1000)
	end
	local fallbackOk, pingMs = pcall(function()
		local network = Stats:FindFirstChild("Network")
		local serverStats = network and network:FindFirstChild("ServerStatsItem")
		local pingItem = serverStats and serverStats:FindFirstChild("Data Ping")
		return pingItem and pingItem:GetValue()
	end)
	if fallbackOk and typeof(pingMs) == "number" and pingMs >= 0 then
		return string.format("%.0f", pingMs)
	end
	if ok and typeof(pingSec) == "number" and pingSec >= 0 then
		return string.format("%.0f", pingSec * 1000)
	end
	return "N/A"
end

local elapsed = 0
local frameCount = 0

local function updateHUD()
	if elapsed <= 0 or frameCount <= 0 then return end
	local fps = frameCount / elapsed

	metrics.FPS.Text = string.format("%.0f", fps)
	metrics.FRAME.Text = fps > 0 and string.format("%.1f", 1000 / fps) or "N/A"

	if fps >= 55 then
		metrics.FPS.TextColor3 = FPS_GOOD
	elseif fps >= 30 then
		metrics.FPS.TextColor3 = FPS_WARN
	else
		metrics.FPS.TextColor3 = FPS_BAD
	end

	metrics.MEM.Text = readNumber(function()
		return Stats:GetTotalMemoryUsageMb()
	end)

	metrics.PING.Text = readPing()

	updateAdaptive(fps)
	refreshUI()
end

track(RunService.PreRender:Connect(function(dt)
	if destroyed or dt <= 0 then return end

	-- Bắt frame giật đột ngột (bỏ qua dt >= 0.5s do alt-tab/mở menu tạm dừng)
	local ms = dt * 1000
	if adaptive and CONFIG.AutoDetectEnabled and ms >= CONFIG.UltraSpikeMs and ms < 500 then
		triggerAutoDetect(2)
	end

	elapsed += dt
	frameCount += 1

	if elapsed >= CONFIG.UpdateInterval then
		updateHUD()
		elapsed = 0
		frameCount = 0
	end
end))

--==================================================
-- CLEANUP
--==================================================

local function cleanup()
	if destroyed then return end
	destroyed = true
	drag = nil

	ringTween:Cancel()
	cancelTweens(activeTweens)
	for _, tween in pairs(uiTweens) do
		tween:Cancel()
	end
	table.clear(uiTweens)

	currentTier = 0
	scanToken += 1
	restoreAll(false)

	for _, connection in ipairs(connections) do
		connection:Disconnect()
	end
	table.clear(connections)
end

track(gui.Destroying:Connect(cleanup))
if typeof(script) == "Instance" then
	track(script.Destroying:Connect(function()
		cleanup()
		pcall(function()
			gui:Destroy()
		end)
	end))
end

local function init()
	if destroyed then return end
	if CONFIG.StartTier > 0 then
		manualTier = CONFIG.StartTier
		applyTier(CONFIG.StartTier)
	end
	refreshUI()
end

if hadOldHud then
	task.defer(init)
else
	init()
end

print("[NEXUS] Adaptive Engine v3.7 Stable (Raw) initialized.")
