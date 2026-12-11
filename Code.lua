-- Combined Client Script: Source Movement + Death Lighting + Death Camera/Fade
if getgenv then
	local env = getgenv()
	if env.__CombinedSourceDeathCleanup then
		pcall(env.__CombinedSourceDeathCleanup)
	end
end

local Players = game:GetService("Players")
local RunService = game:GetService("RunService")
local UserInputService = game:GetService("UserInputService")
local Lighting = game:GetService("Lighting")
local TweenService = game:GetService("TweenService")
local SoundService = game:GetService("SoundService")

local player = Players.LocalPlayer
if not player then
	Players:GetPropertyChangedSignal("LocalPlayer"):Wait()
	player = Players.LocalPlayer
end

-- ============================================================================
-- CONFIGURATION
-- ============================================================================
local MOVEMENT_CONFIG = {
	-- Ground Speeds
	WalkSpeed = 16,
	SprintSpeed = 26,
	CrouchSpeed = 8,

	-- Acceleration & Friction
	GroundAccelerate = 10,
	AirAccelerate = 100,
	AirSpeedCap = 2.2,
	GroundFriction = 6,
	StopSpeed = 8,

	-- Jumping & Gravity
	JumpVelocity = 22,
	Gravity = 65,
	AutoBhop = true,
	BhopHoverHeight = 0.65,

	-- HL2 & Source Tech
	EnableABH = true,
	ABHMultiplier = 1.35,
	MaxVelocity = 1000,

	-- Slope / Ramp Launch (Trimping)
	MinSlopeBoostSpeed = 22,
	SlopeLaunchMult = 0.85,
	MaxSlopeLaunchY = 120,

	-- Crouch & Slope Surf
	StandHipHeight = 2,
	CrouchHipHeight = 0.8,
	SurfSlopeAngle = 42,
}

local DEATH_LIGHT_CONFIG = {
	FadeDuration = 2,
	LightBrightness = 0.75,
	LightRange = 10,
	LightColor = Color3.fromRGB(255, 255, 255),
}

local DEATH_CAM_CONFIG = {
	RespawnTime = 5,
	ApproachOffset = Vector3.new(0, 3.5, 9),
	MoveSmoothness = 2,
	LookSmoothness = 4,
	OrbitSmoothness = 8,
	OrbitTriggerDistance = 3.5,
	OrbitBreakDistance = 6,
	OrbitRadius = 8.5,
	OrbitHeight = 3.5,
	OrbitSpeed = 0.55,
	FadeDuration = 3,
	FlashDuration = 0.6,

	DeathSoundId = "rbxassetid://110573476377464",
	RespawnSoundId = "rbxassetid://116361357901849",
	DeathSoundVolume = 0.7,
	RespawnSoundVolume = 0.7,
}

local DISABLED_STATES = {
	[Enum.HumanoidStateType.Physics] = true,
	[Enum.HumanoidStateType.Ragdoll] = true,
	[Enum.HumanoidStateType.FallingDown] = true,
	[Enum.HumanoidStateType.GettingUp] = true,
	[Enum.HumanoidStateType.Seated] = true,
	[Enum.HumanoidStateType.Swimming] = true,
	[Enum.HumanoidStateType.Dead] = true,
}

-- ============================================================================
-- LIGHTING BASELINE & OVERLAY / SOUND SETUP
-- ============================================================================
local originalLighting = {
	Brightness = Lighting.Brightness,
	Ambient = Lighting.Ambient,
	OutdoorAmbient = Lighting.OutdoorAmbient,
	FogEnd = Lighting.FogEnd,
	FogStart = Lighting.FogStart,
	FogColor = Lighting.FogColor,
}

local atmosphere = Lighting:FindFirstChildOfClass("Atmosphere")
local originalAtmosphere = {}
if atmosphere then
	originalAtmosphere = {
		Density = atmosphere.Density,
		Color = atmosphere.Color,
		Decay = atmosphere.Decay,
		Haze = atmosphere.Haze,
	}
end

local playerGui = player:WaitForChild("PlayerGui")
local screenGui = playerGui:FindFirstChild("DeathFadeGui") :: ScreenGui?
if not screenGui then
	screenGui = Instance.new("ScreenGui")
	screenGui.Name = "DeathFadeGui"
	screenGui.ResetOnSpawn = false
	screenGui.IgnoreGuiInset = true
	screenGui.DisplayOrder = 100
	screenGui.Parent = playerGui
end

local overlayFrame = screenGui:FindFirstChild("OverlayFrame") :: Frame?
if not overlayFrame then
	overlayFrame = Instance.new("Frame")
	overlayFrame.Name = "OverlayFrame"
	overlayFrame.Size = UDim2.fromScale(1, 1)
	overlayFrame.BackgroundColor3 = Color3.new(0, 0, 0)
	overlayFrame.BackgroundTransparency = 1
	overlayFrame.BorderSizePixel = 0
	overlayFrame.Visible = false
	overlayFrame.Parent = screenGui
end

local function getOrCreateSound(name: string, soundId: string, volume: number): Sound
	local existing = SoundService:FindFirstChild(name)
	if existing and existing:IsA("Sound") then
		existing.SoundId = soundId
		existing.Volume = volume
		return existing
	end

	local sound = Instance.new("Sound")
	sound.Name = name
	sound.SoundId = soundId
	sound.Volume = volume
	sound.Parent = SoundService
	return sound
end

local deathSound = getOrCreateSound("DeathEffectSound", DEATH_CAM_CONFIG.DeathSoundId, DEATH_CAM_CONFIG.DeathSoundVolume)
local respawnSound = getOrCreateSound("RespawnEffectSound", DEATH_CAM_CONFIG.RespawnSoundId, DEATH_CAM_CONFIG.RespawnSoundVolume)

-- ============================================================================
-- RUNTIME STATE
-- ============================================================================
local activeConnections: { RBXScriptConnection } = {}
local activeLightingTweens: { Tween } = {}
local activeOverlayTween: Tween? = nil
local activeDelayThread: thread? = nil
local activeDeathConn: RBXScriptConnection? = nil
local deathSequenceToken = 0

local currentCharacter: Model? = nil
local currentHumanoid: Humanoid? = nil
local currentRootPart: BasePart? = nil
local currentVelocity = Vector3.zero
local isGrounded = false
local groundNormal = Vector3.yAxis
local isCrouching = false
local isSprinting = false
local jumpQueued = false
local wasDisabledLastFrame = false

local rayParams = RaycastParams.new()
rayParams.FilterType = Enum.RaycastFilterType.Exclude

local function getCamera(): Camera?
	local cam = workspace.CurrentCamera
	if not cam then
		workspace:GetPropertyChangedSignal("CurrentCamera"):Wait()
		cam = workspace.CurrentCamera
	end
	return cam
end

local function resetLighting()
	for _, tween in ipairs(activeLightingTweens) do
		pcall(function()
			tween:Cancel()
		end)
	end
	table.clear(activeLightingTweens)

	for prop, val in pairs(originalLighting) do
		Lighting[prop] = val
	end
	if atmosphere then
		for prop, val in pairs(originalAtmosphere) do
			atmosphere[prop] = val
		end
	end
end

local function stopDeathSequence()
	deathSequenceToken += 1

	if activeDelayThread then
		task.cancel(activeDelayThread)
		activeDelayThread = nil
	end
	if activeDeathConn then
		activeDeathConn:Disconnect()
		activeDeathConn = nil
	end
	if activeOverlayTween then
		activeOverlayTween:Cancel()
		activeOverlayTween = nil
	end
end

local function resetCameraToCharacter(character: Model?)
	local cam = getCamera()
	if not cam then
		return
	end

	cam.CameraType = Enum.CameraType.Custom
	if character then
		local humanoid = character:FindFirstChildOfClass("Humanoid") or character:WaitForChild("Humanoid", 5)
		if humanoid and humanoid:IsA("Humanoid") then
			cam.CameraSubject = humanoid
		end
	end
end

local function playRespawnWhiteFlash()
	if not overlayFrame then
		return
	end

	deathSound:Stop()
	respawnSound.TimePosition = 0
	respawnSound:Play()

	overlayFrame.BackgroundColor3 = Color3.new(1, 1, 1)
	overlayFrame.BackgroundTransparency = 0
	overlayFrame.Visible = true

	local flashTween = TweenService:Create(
		overlayFrame,
		TweenInfo.new(DEATH_CAM_CONFIG.FlashDuration, Enum.EasingStyle.Quad, Enum.EasingDirection.Out),
		{ BackgroundTransparency = 1 }
	)
	activeOverlayTween = flashTween
	flashTween.Completed:Once(function()
		if activeOverlayTween == flashTween then
			overlayFrame.Visible = false
			activeOverlayTween = nil
		end
	end)
	flashTween:Play()
end

local function getTorsoPart(character: Model): BasePart?
	return (
		character:FindFirstChild("Head")
			or character:FindFirstChild("HumanoidRootPart")
			or character:FindFirstChildWhichIsA("BasePart", true)
	) :: BasePart?
end

local function getClosestOrbitPoint(fromPos: Vector3, centerPos: Vector3): (Vector3, number)
	local flatOffset = Vector3.new(fromPos.X - centerPos.X, 0, fromPos.Z - centerPos.Z)
	local angle: number
	if flatOffset.Magnitude < 0.01 then
		local fallbackFlat = Vector3.new(DEATH_CAM_CONFIG.ApproachOffset.X, 0, DEATH_CAM_CONFIG.ApproachOffset.Z)
		if fallbackFlat.Magnitude < 0.01 then
			fallbackFlat = Vector3.new(0, 0, 1)
		end
		angle = math.atan2(fallbackFlat.Z, fallbackFlat.X)
	else
		angle = math.atan2(flatOffset.Z, flatOffset.X)
	end

	local ringPoint = centerPos
		+ Vector3.new(
			math.cos(angle) * DEATH_CAM_CONFIG.OrbitRadius,
			DEATH_CAM_CONFIG.OrbitHeight,
			math.sin(angle) * DEATH_CAM_CONFIG.OrbitRadius
		)
	return ringPoint, angle
end

local function startDeathLighting(character: Model)
	local tweenInfo = TweenInfo.new(DEATH_LIGHT_CONFIG.FadeDuration, Enum.EasingStyle.Quad, Enum.EasingDirection.Out)

	local lightingGoal = {
		Brightness = 0,
		Ambient = Color3.new(0, 0, 0),
		OutdoorAmbient = Color3.new(0, 0, 0),
	}

	if atmosphere then
		local atmoTween = TweenService:Create(atmosphere, tweenInfo, {
			Density = 0.85,
			Color = Color3.new(0, 0, 0),
			Decay = Color3.new(0, 0, 0),
			Haze = 10,
		})
		atmoTween:Play()
		table.insert(activeLightingTweens, atmoTween)
	else
		lightingGoal.FogColor = Color3.new(0, 0, 0)
		lightingGoal.FogStart = 0
		lightingGoal.FogEnd = 20
	end

	local lightTween = TweenService:Create(Lighting, tweenInfo, lightingGoal)
	lightTween:Play()
	table.insert(activeLightingTweens, lightTween)

	local torso = character:FindFirstChild("UpperTorso") or character:FindFirstChild("Torso")
	if torso and torso:IsA("BasePart") then
		local pointLight = Instance.new("PointLight")
		pointLight.Name = "DeathLight"
		pointLight.Color = DEATH_LIGHT_CONFIG.LightColor
		pointLight.Range = DEATH_LIGHT_CONFIG.LightRange
		pointLight.Brightness = 0
		pointLight.Shadows = true
		pointLight.Parent = torso

		local bodyLightTween = TweenService:Create(pointLight, tweenInfo, {
			Brightness = DEATH_LIGHT_CONFIG.LightBrightness,
		})
		bodyLightTween:Play()
		table.insert(activeLightingTweens, bodyLightTween)
	end
end

local function startDeathCameraSequence(character: Model)
	if activeDeathConn then
		return
	end

	deathSequenceToken += 1
	local myToken = deathSequenceToken

	local cam = getCamera()
	if not cam then
		return
	end

	respawnSound:Stop()
	deathSound.TimePosition = 0
	deathSound:Play()

	cam.CameraType = Enum.CameraType.Scriptable
	local currentPos = cam.CFrame.Position
	local currentLookAt = currentPos + cam.CFrame.LookVector * 10
	local torsoPart = getTorsoPart(character)
	local lastKnownTorsoPos = if torsoPart then torsoPart.Position else (currentPos + cam.CFrame.LookVector * 8)

	local isOrbiting = false
	local orbitAngle = 0

	local fadeStartDelay = math.max(0, DEATH_CAM_CONFIG.RespawnTime - DEATH_CAM_CONFIG.FadeDuration)
	activeDelayThread = task.delay(fadeStartDelay, function()
		if myToken ~= deathSequenceToken or not overlayFrame then
			return
		end

		overlayFrame.BackgroundColor3 = Color3.new(0, 0, 0)
		overlayFrame.BackgroundTransparency = 1
		overlayFrame.Visible = true

		local fadeTween = TweenService:Create(
			overlayFrame,
			TweenInfo.new(DEATH_CAM_CONFIG.FadeDuration, Enum.EasingStyle.Quad, Enum.EasingDirection.In),
			{ BackgroundTransparency = 0 }
		)
		activeOverlayTween = fadeTween
		fadeTween:Play()
	end)

	activeDeathConn = RunService.RenderStepped:Connect(function(dt: number)
		if myToken ~= deathSequenceToken then
			return
		end

		local currentCam = workspace.CurrentCamera
		if not currentCam then
			return
		end

		if currentCam.CameraType ~= Enum.CameraType.Scriptable then
			currentCam.CameraType = Enum.CameraType.Scriptable
		end

		if torsoPart and torsoPart.Parent then
			lastKnownTorsoPos = torsoPart.Position
		end

		local closestOrbitPoint, closestAngle = getClosestOrbitPoint(currentPos, lastKnownTorsoPos)
		local distanceToOrbitRing = (currentPos - closestOrbitPoint).Magnitude

		if isOrbiting then
			if distanceToOrbitRing > DEATH_CAM_CONFIG.OrbitBreakDistance then
				isOrbiting = false
			end
		else
			if distanceToOrbitRing <= DEATH_CAM_CONFIG.OrbitTriggerDistance then
				isOrbiting = true
				orbitAngle = closestAngle
			end
		end

		local desiredPos: Vector3
		local activeMoveSmoothness: number
		if isOrbiting then
			orbitAngle += DEATH_CAM_CONFIG.OrbitSpeed * dt
			desiredPos = lastKnownTorsoPos
				+ Vector3.new(
					math.cos(orbitAngle) * DEATH_CAM_CONFIG.OrbitRadius,
					DEATH_CAM_CONFIG.OrbitHeight,
					math.sin(orbitAngle) * DEATH_CAM_CONFIG.OrbitRadius
				)
			activeMoveSmoothness = DEATH_CAM_CONFIG.OrbitSmoothness
		else
			desiredPos = closestOrbitPoint
			activeMoveSmoothness = DEATH_CAM_CONFIG.MoveSmoothness
		end

		local desiredLookAt = lastKnownTorsoPos
		local moveAlpha = 1 - math.exp(-activeMoveSmoothness * dt)
		local lookAlpha = 1 - math.exp(-DEATH_CAM_CONFIG.LookSmoothness * dt)

		currentPos = currentPos:Lerp(desiredPos, moveAlpha)
		currentLookAt = currentLookAt:Lerp(desiredLookAt, lookAlpha)

		currentCam.CFrame = CFrame.lookAt(currentPos, currentLookAt)
	end)
end

-- ============================================================================
-- SOURCE MOVEMENT MATH & HELPERS
-- ============================================================================
local function applyRigHipHeightDefaults(humanoid: Humanoid)
	if humanoid.RigType == Enum.HumanoidRigType.R6 then
		MOVEMENT_CONFIG.StandHipHeight = 0
		MOVEMENT_CONFIG.CrouchHipHeight = -1.2
	else
		MOVEMENT_CONFIG.StandHipHeight = 2
		MOVEMENT_CONFIG.CrouchHipHeight = 0.8
	end
end

local function configureHumanoidForSourceMovement(humanoid: Humanoid)
	humanoid.WalkSpeed = 0
	humanoid.JumpPower = 0
	humanoid.AutoRotate = false
end

local function isMovementOverridden(character: Model, humanoid: Humanoid): boolean
	if humanoid.Health <= 0 then
		return true
	end
	if humanoid.PlatformStand then
		return true
	end
	if DISABLED_STATES[humanoid:GetState()] then
		return true
	end
	if character:GetAttribute("Ragdolled") or humanoid:GetAttribute("Ragdolled") then
		return true
	end
	return false
end

local function getBaseFootDistance(humanoid: Humanoid, rootPart: BasePart): number
	if humanoid.RigType == Enum.HumanoidRigType.R6 then
		return 3.1
	end
	return (rootPart.Size.Y * 0.5) + humanoid.HipHeight + 0.15
end

local function checkGroundAndHover(humanoid: Humanoid, rootPart: BasePart)
	local origin = rootPart.Position
	local baseDist = getBaseFootDistance(humanoid, rootPart)
	local hoverReach = baseDist + MOVEMENT_CONFIG.BhopHoverHeight

	local result = workspace:Spherecast(origin, 0.9, Vector3.new(0, -(hoverReach - 0.85), 0), rayParams)

	if result then
		local distanceToFoot = result.Distance + 0.85 - baseDist
		local slopeAngle = math.deg(math.acos(math.clamp(result.Normal:Dot(Vector3.yAxis), -1, 1)))
		local horizVel = Vector3.new(currentVelocity.X, 0, currentVelocity.Z)
		local movingUphill = horizVel:Dot(result.Normal) < -0.5
		local canTrimpSlope = (slopeAngle > MOVEMENT_CONFIG.SurfSlopeAngle)
			and movingUphill
			and (horizVel.Magnitude >= MOVEMENT_CONFIG.MinSlopeBoostSpeed)

		local inHoverWindow = (distanceToFoot <= MOVEMENT_CONFIG.BhopHoverHeight) and (currentVelocity.Y <= 4)
		local touchesGround = (distanceToFoot <= 0.08 or canTrimpSlope)
			and ((slopeAngle <= MOVEMENT_CONFIG.SurfSlopeAngle or movingUphill) and currentVelocity.Y <= 12)

		if touchesGround then
			return true, false, result.Normal
		elseif inHoverWindow then
			return false, true, result.Normal
		end
	end

	return false, false, Vector3.yAxis
end

local function applyFriction(vel: Vector3, dt: number): Vector3
	local speed = Vector3.new(vel.X, 0, vel.Z).Magnitude
	if speed < 0.01 then
		return Vector3.new(0, vel.Y, 0)
	end

	local control = (speed < MOVEMENT_CONFIG.StopSpeed) and MOVEMENT_CONFIG.StopSpeed or speed
	local drop = control * MOVEMENT_CONFIG.GroundFriction * dt

	local newSpeed = math.max(speed - drop, 0)
	if newSpeed ~= speed then
		newSpeed = newSpeed / speed
		return Vector3.new(vel.X * newSpeed, vel.Y, vel.Z * newSpeed)
	end

	return vel
end

local function accelerate(vel: Vector3, wishDir: Vector3, wishSpeed: number, accel: number, dt: number): Vector3
	local currentSpeed = vel:Dot(wishDir)
	local addSpeed = wishSpeed - currentSpeed

	if addSpeed <= 0 then
		return vel
	end

	local accelSpeed = accel * wishSpeed * dt
	if accelSpeed > addSpeed then
		accelSpeed = addSpeed
	end

	return vel + (wishDir * accelSpeed)
end

local function airAccelerate(vel: Vector3, wishDir: Vector3, wishSpeed: number, accel: number, dt: number): Vector3
	local cappedWishSpeed = math.min(wishSpeed, MOVEMENT_CONFIG.AirSpeedCap)
	local currentSpeed = vel:Dot(wishDir)
	local addSpeed = cappedWishSpeed - currentSpeed

	if addSpeed <= 0 then
		return vel
	end

	local accelSpeed = accel * wishSpeed * dt
	if accelSpeed > addSpeed then
		accelSpeed = addSpeed
	end

	return vel + (wishDir * accelSpeed)
end

local function clipVelocity(vel: Vector3, normal: Vector3): Vector3
	local backoff = vel:Dot(normal)
	if backoff < 0 then
		return vel - (normal * backoff)
	end
	return vel
end

local function getWishDirection(cam: Camera): (Vector3, number, number)
	local forwardInput = 0
	local rightInput = 0

	if UserInputService:IsKeyDown(Enum.KeyCode.W) then
		forwardInput += 1
	end
	if UserInputService:IsKeyDown(Enum.KeyCode.S) then
		forwardInput -= 1
	end
	if UserInputService:IsKeyDown(Enum.KeyCode.D) then
		rightInput += 1
	end
	if UserInputService:IsKeyDown(Enum.KeyCode.A) then
		rightInput -= 1
	end

	local camLook = cam.CFrame.LookVector
	local flatForward = Vector3.new(camLook.X, 0, camLook.Z)
	if flatForward.Magnitude > 0.001 then
		flatForward = flatForward.Unit
	else
		flatForward = Vector3.new(0, 0, -1)
	end

	local flatRight = flatForward:Cross(Vector3.yAxis).Unit
	local wishDir = (flatForward * forwardInput) + (flatRight * rightInput)

	if wishDir.Magnitude > 0.001 then
		wishDir = wishDir.Unit
	end

	return wishDir, forwardInput, rightInput
end

local function executeJump(horizVel: Vector3, normal: Vector3, flatLook: Vector3, maxSpeed: number)
	local horizSpeed = horizVel.Magnitude
	local launchY = MOVEMENT_CONFIG.JumpVelocity

	if normal.Y < 0.995 and horizSpeed >= MOVEMENT_CONFIG.MinSlopeBoostSpeed then
		local uphillAlignment = -horizVel.Unit:Dot(Vector3.new(normal.X, 0, normal.Z))
		if uphillAlignment > 0.1 then
			local slopeSteepness = math.sqrt(math.max(0, 1 - (normal.Y * normal.Y)))
			local slopeUpwardVel = horizSpeed * uphillAlignment * (slopeSteepness / math.max(normal.Y, 0.35))

			launchY = math.clamp(
				MOVEMENT_CONFIG.JumpVelocity + (slopeUpwardVel * MOVEMENT_CONFIG.SlopeLaunchMult),
				MOVEMENT_CONFIG.JumpVelocity,
				MOVEMENT_CONFIG.MaxSlopeLaunchY
			)
		end
	end

	currentVelocity = Vector3.new(horizVel.X, launchY, horizVel.Z)

	if MOVEMENT_CONFIG.EnableABH then
		local forwardSpeed = horizVel:Dot(flatLook)
		if forwardSpeed < -maxSpeed * 0.85 then
			local excessSpeed = math.abs(forwardSpeed) - maxSpeed
			local abhBoost = math.max(excessSpeed, 4) * (MOVEMENT_CONFIG.ABHMultiplier - 1)
			currentVelocity -= flatLook * abhBoost
		end
	end
end

-- ============================================================================
-- INPUT & CHARACTER LIFECYCLE
-- ============================================================================
table.insert(
	activeConnections,
	UserInputService.InputBegan:Connect(function(input: InputObject, gameProcessed: boolean)
		if gameProcessed then
			return
		end

		if input.KeyCode == Enum.KeyCode.Space then
			jumpQueued = true
		elseif input.KeyCode == Enum.KeyCode.LeftControl then
			isSprinting = true
		elseif input.KeyCode == Enum.KeyCode.C or input.KeyCode == Enum.KeyCode.LeftShift then
			isCrouching = true
		end
	end)
)

table.insert(
	activeConnections,
	UserInputService.InputEnded:Connect(function(input: InputObject)
		if input.KeyCode == Enum.KeyCode.Space then
			jumpQueued = false
		elseif input.KeyCode == Enum.KeyCode.LeftControl then
			isSprinting = false
		elseif input.KeyCode == Enum.KeyCode.C or input.KeyCode == Enum.KeyCode.LeftShift then
			isCrouching = false
		end
	end)
)

local function handleCharacterAdded(character: Model, isRespawn: boolean)
	stopDeathSequence()
	resetLighting()
	resetCameraToCharacter(character)

	if isRespawn then
		playRespawnWhiteFlash()
	else
		overlayFrame.BackgroundTransparency = 1
		overlayFrame.Visible = false
	end

	currentCharacter = character
	rayParams.FilterDescendantsInstances = { character }

	local humanoid = character:WaitForChild("Humanoid") :: Humanoid
	local rootPart = character:WaitForChild("HumanoidRootPart") :: BasePart
	currentHumanoid = humanoid
	currentRootPart = rootPart

	applyRigHipHeightDefaults(humanoid)
	configureHumanoidForSourceMovement(humanoid)

	currentVelocity = rootPart.AssemblyLinearVelocity
	isGrounded = false
	groundNormal = Vector3.yAxis
	jumpQueued = false
	wasDisabledLastFrame = false

	local deathTriggered = false
	local function onCharacterDied()
		if deathTriggered then
			return
		end
		deathTriggered = true
		startDeathLighting(character)
		startDeathCameraSequence(character)
	end

	humanoid.Died:Once(onCharacterDied)
	humanoid.HealthChanged:Connect(function(health: number)
		if health <= 0 then
			onCharacterDied()
		end
	end)

	if humanoid.Health <= 0 then
		onCharacterDied()
	end
end

table.insert(
	activeConnections,
	RunService.RenderStepped:Connect(function(dt: number)
		dt = math.min(dt, 0.05)

		local character = currentCharacter
		local humanoid = currentHumanoid
		local rootPart = currentRootPart
		if not character or not character.Parent or not humanoid or not rootPart or not rootPart.Parent then
			return
		end

		if isMovementOverridden(character, humanoid) then
			wasDisabledLastFrame = true
			jumpQueued = false
			currentVelocity = rootPart.AssemblyLinearVelocity
			return
		end

		if wasDisabledLastFrame then
			wasDisabledLastFrame = false
			configureHumanoidForSourceMovement(humanoid)
			currentVelocity = rootPart.AssemblyLinearVelocity
		end

		local actualVel = rootPart.AssemblyLinearVelocity
		if (actualVel - currentVelocity).Magnitude > 25 then
			currentVelocity = actualVel
		end

		local cam = workspace.CurrentCamera
		if not cam or cam.CameraType == Enum.CameraType.Scriptable then
			return
		end

		local camLook = cam.CFrame.LookVector
		local flatLook = Vector3.new(camLook.X, 0, camLook.Z)
		if flatLook.Magnitude > 0.001 then
			rootPart.CFrame = CFrame.lookAt(rootPart.Position, rootPart.Position + flatLook)
		end

		local targetHipHeight = isCrouching and MOVEMENT_CONFIG.CrouchHipHeight or MOVEMENT_CONFIG.StandHipHeight
		humanoid.HipHeight = humanoid.HipHeight + (targetHipHeight - humanoid.HipHeight) * math.min(dt * 18, 1)

		local inHoverWindow = false
		isGrounded, inHoverWindow, groundNormal = checkGroundAndHover(humanoid, rootPart)

		local wishDir = getWishDirection(cam)
		local maxSpeed = MOVEMENT_CONFIG.WalkSpeed
		if isCrouching then
			maxSpeed = MOVEMENT_CONFIG.CrouchSpeed
		elseif isSprinting then
			maxSpeed = MOVEMENT_CONFIG.SprintSpeed
		end

		local wantsToJump = (MOVEMENT_CONFIG.AutoBhop and UserInputService:IsKeyDown(Enum.KeyCode.Space)) or jumpQueued
		local horizVel = Vector3.new(currentVelocity.X, 0, currentVelocity.Z)

		if wantsToJump and (isGrounded or inHoverWindow) then
			local launchNormal = inHoverWindow and Vector3.yAxis or groundNormal
			isGrounded = false
			jumpQueued = false
			executeJump(horizVel, launchNormal, flatLook, maxSpeed)
		elseif isGrounded then
			jumpQueued = false
		end

		if isGrounded then
			currentVelocity = applyFriction(currentVelocity, dt)

			local groundHorizVel = Vector3.new(currentVelocity.X, 0, currentVelocity.Z)
			groundHorizVel = accelerate(groundHorizVel, wishDir, maxSpeed, MOVEMENT_CONFIG.GroundAccelerate, dt)

			if groundNormal.Y < 0.999 then
				currentVelocity = clipVelocity(Vector3.new(groundHorizVel.X, 0, groundHorizVel.Z), groundNormal)
			else
				currentVelocity = Vector3.new(groundHorizVel.X, 0, groundHorizVel.Z)
			end
		else
			local airHorizVel = Vector3.new(currentVelocity.X, 0, currentVelocity.Z)
			airHorizVel = airAccelerate(airHorizVel, wishDir, maxSpeed, MOVEMENT_CONFIG.AirAccelerate, dt)

			local gravityDelta = (workspace.Gravity - MOVEMENT_CONFIG.Gravity) * dt
			local newY = currentVelocity.Y + gravityDelta - (workspace.Gravity * dt)

			currentVelocity = Vector3.new(airHorizVel.X, newY, airHorizVel.Z)

			if not inHoverWindow and groundNormal ~= Vector3.yAxis then
				currentVelocity = clipVelocity(currentVelocity, groundNormal)
			end
		end

		if currentVelocity.Magnitude > MOVEMENT_CONFIG.MaxVelocity then
			currentVelocity = currentVelocity.Unit * MOVEMENT_CONFIG.MaxVelocity
		end

		rootPart.AssemblyLinearVelocity = currentVelocity
	end)
)

local hasSpawnedOnce = false
if player.Character then
	handleCharacterAdded(player.Character, false)
	hasSpawnedOnce = true
end

table.insert(
	activeConnections,
	player.CharacterAdded:Connect(function(character: Model)
		local isRespawn = hasSpawnedOnce
		hasSpawnedOnce = true
		handleCharacterAdded(character, isRespawn)
	end)
)

local function cleanup()
	stopDeathSequence()
	resetLighting()
	resetCameraToCharacter(player.Character)

	for _, conn in ipairs(activeConnections) do
		pcall(function()
			conn:Disconnect()
		end)
	end
	table.clear(activeConnections)

	if currentHumanoid and currentHumanoid.Parent then
		pcall(function()
			currentHumanoid.AutoRotate = true
			currentHumanoid.WalkSpeed = 16
			currentHumanoid.JumpPower = 50
		end)
	end
end

if getgenv then
	getgenv().__CombinedSourceDeathCleanup = cleanup
end