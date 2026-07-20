--// Anime Expeditions - Auto Retry / Rejoin / Hop
--// Cosmic-friendly
--// Starts minimized

local ENV = getgenv()

if ENV.AnimeExpeditionGuard and ENV.AnimeExpeditionGuard.shutdown then
	pcall(function()
		ENV.AnimeExpeditionGuard.shutdown()
	end)
end

local Guard = {}
ENV.AnimeExpeditionGuard = Guard

Guard.running = true
Guard.enabled = true

local Players = game:GetService("Players")
local TeleportService = game:GetService("TeleportService")
local HttpService = game:GetService("HttpService")
local GuiService = game:GetService("GuiService")
local UserInputService = game:GetService("UserInputService")
local CoreGui = game:GetService("CoreGui")

local player = Players.LocalPlayer or Players.PlayerAdded:Wait()
local placeId = game.PlaceId
local currentJobId = game.JobId

local CONFIG = {
	-- Optional: raw link to THIS same script for queue_on_teleport
	-- Example:
	-- SELF_URL = "https://gist.github.com/wqdqd2dqw-ui/ae7263f464f14aefc2f456068fc8f78a/raw"
	SELF_URL = "https://gist.github.com/wqdqd2dqw-ui/ae7263f464f14aefc2f456068fc8f78a/raw",

	START_MINIMIZED = true,

	SCAN_INTERVAL = 0.5,
	PROMPT_COOLDOWN = 3,

	RETRY_ATTEMPTS = 2,
	RETRY_DELAY = 1.2,

	REJOIN_ATTEMPTS = 4,
	REJOIN_DELAY = 2,
	MAX_REJOIN_DELAY = 6,

	HOP_AFTER_REJOIN_FAILS = true,
	HOP_SCAN_PAGES = 15,
	HOP_RETRY_DELAY = 2,

	BLACKSCREEN_ENABLED = true,
	BLACK_GRACE = 10,
	BLACK_TIMEOUT = 8,
	BLACK_CHECK_INTERVAL = 0.5,
}

ENV.VisitedServers = ENV.VisitedServers or {}
ENV.VisitedServers[currentJobId] = true

local state = {
	recovering = false,
	hopping = false,
	lastPromptTick = 0,
	rejoinAttempts = 0,
	joinTime = tick(),
	blackStart = nil,
}

local function queueSelf()
	local q =
		queue_on_teleport
		or (syn and syn.queue_on_teleport)
		or (fluxus and fluxus.queue_on_teleport)

	if not q then
		return false
	end

	if CONFIG.SELF_URL ~= "" then
		pcall(function()
			q(('loadstring(game:HttpGet("%s"))()'):format(CONFIG.SELF_URL))
		end)
		return true
	end

	return false
end

local function findByName(root, name)
	if not root then
		return nil
	end

	for _, v in ipairs(root:GetDescendants()) do
		if v.Name == name then
			return v
		end
	end

	return nil
end

local function collectPromptText(root)
	if not root then
		return ""
	end

	local parts = {}

	for _, v in ipairs(root:GetDescendants()) do
		if v:IsA("TextLabel") or v:IsA("TextButton") then
			local t = tostring(v.Text or "")
			if t ~= "" then
				table.insert(parts, string.lower(t))
			end
		end
	end

	return table.concat(parts, "\n")
end

local ERROR_PATTERNS = {
	"error code:",
	"connection failed",
	"failed to connect",
	"failed to connect to the experience",
	"no response from server",
	"please try again",
	"disconnected",
	"lost connection",
	"timed out",
	"teleport failed",
	"unable to join",
	"network",
	"internet",
	"reconnect",
	"request rejected",
	"experience is unavailable",
}

local function detectErrorPrompt()
	local promptRoot =
		findByName(CoreGui, "RobloxPromptGui")
		or CoreGui:FindFirstChild("RobloxPromptGui")

	if not promptRoot then
		return false
	end

	local text = collectPromptText(promptRoot)
	if text == "" then
		return false
	end

	for _, pattern in ipairs(ERROR_PATTERNS) do
		if text:find(pattern, 1, true) then
			return true, pattern, promptRoot
		end
	end

	return false
end

local function findRetryButton(root)
	if not root then
		return nil
	end

	for _, v in ipairs(root:GetDescendants()) do
		if v:IsA("TextButton") then
			local t = string.lower(tostring(v.Text or ""))
			if t:find("retry", 1, true)
				or t:find("try again", 1, true)
				or t:find("reconnect", 1, true)
				or t:find("rejoin", 1, true) then
				return v
			end
		end
	end

	return nil
end

local function pressRetry(btn)
	if not btn then
		return false
	end

	local ok = false

	pcall(function()
		btn:Activate()
		ok = true
	end)

	pcall(function()
		if firesignal and btn.MouseButton1Click then
			firesignal(btn.MouseButton1Click)
			ok = true
		end
	end)

	return ok
end

local function getServerList(cursor)
	local url = "https://games.roblox.com/v1/games/" .. placeId .. "/servers/Public?sortOrder=Asc&limit=100"
	if cursor then
		url = url .. "&cursor=" .. cursor
	end

	local success, result = pcall(function()
		return HttpService:JSONDecode(game:HttpGet(url))
	end)

	if success and result then
		return result
	end

	return nil
end

local function getBigBlackOverlay()
	local pg = player and player:FindFirstChild("PlayerGui")
	if not pg then
		return nil
	end

	for _, v in ipairs(pg:GetDescendants()) do
		if v:IsA("GuiObject") then
			local visible = false
			pcall(function()
				visible = v.Visible
			end)

			if visible then
				local size = v.AbsoluteSize
				local isBig = size.X >= 700 and size.Y >= 400

				if isBig then
					local bg, tr
					pcall(function() bg = v.BackgroundColor3 end)
					pcall(function() tr = v.BackgroundTransparency end)

					local isBlack = bg and bg.R <= 0.08 and bg.G <= 0.08 and bg.B <= 0.08
					local isOpaque = tr ~= nil and tr <= 0.08

					if isBlack and isOpaque then
						return v
					end
				end
			end
		end
	end

	return nil
end

local function blackScreenBroken()
	local char = player and player.Character
	local hum = char and char:FindFirstChildOfClass("Humanoid")
	local root = char and char:FindFirstChild("HumanoidRootPart")
	local cam = workspace.CurrentCamera

	local noCharacter = (char == nil)
	local noHumanoid = (hum == nil)
	local noRoot = (root == nil)

	local noCameraSubject = true
	local cameraFixed = false

	if cam then
		noCameraSubject = (cam.CameraSubject == nil)
		cameraFixed = (cam.CameraType == Enum.CameraType.Fixed)
	end

	local overlay = getBigBlackOverlay()
	return overlay and (noCharacter or (noHumanoid and noRoot)) and noCameraSubject and cameraFixed
end

local function getGuiParent()
	local ok, res = pcall(function()
		if gethui then
			return gethui()
		end
		return CoreGui
	end)
	return ok and res or CoreGui
end

local guiParent = getGuiParent()

pcall(function()
	local old = guiParent:FindFirstChild("AnimeExpeditionGuardGui")
	if old then
		old:Destroy()
	end
end)

local gui = Instance.new("ScreenGui")
gui.Name = "AnimeExpeditionGuardGui"
gui.ResetOnSpawn = false
gui.IgnoreGuiInset = true
gui.ZIndexBehavior = Enum.ZIndexBehavior.Sibling
gui.Parent = guiParent

local frame = Instance.new("Frame")
frame.Size = UDim2.new(0, 260, 0, 128)
frame.Position = UDim2.new(1, -275, 0, 72)
frame.BackgroundColor3 = Color3.fromRGB(20, 20, 26)
frame.BorderSizePixel = 0
frame.Visible = not CONFIG.START_MINIMIZED
frame.Parent = gui

local frameCorner = Instance.new("UICorner")
frameCorner.CornerRadius = UDim.new(0, 12)
frameCorner.Parent = frame

local frameStroke = Instance.new("UIStroke")
frameStroke.Color = Color3.fromRGB(70, 70, 90)
frameStroke.Thickness = 1
frameStroke.Parent = frame

local title = Instance.new("TextLabel")
title.BackgroundTransparency = 1
title.Size = UDim2.new(1, -48, 0, 24)
title.Position = UDim2.new(0, 10, 0, 6)
title.Font = Enum.Font.GothamBold
title.TextSize = 14
title.TextXAlignment = Enum.TextXAlignment.Left
title.TextColor3 = Color3.fromRGB(245, 245, 245)
title.Text = "Anime Guard"
title.Parent = frame

local minimizeBtn = Instance.new("TextButton")
minimizeBtn.Size = UDim2.new(0, 22, 0, 22)
minimizeBtn.Position = UDim2.new(1, -28, 0, 6)
minimizeBtn.BackgroundColor3 = Color3.fromRGB(42, 42, 52)
minimizeBtn.Text = "—"
minimizeBtn.TextSize = 16
minimizeBtn.Font = Enum.Font.GothamBold
minimizeBtn.TextColor3 = Color3.fromRGB(255, 255, 255)
minimizeBtn.Parent = frame

local minCorner = Instance.new("UICorner")
minCorner.CornerRadius = UDim.new(0, 6)
minCorner.Parent = minimizeBtn

local statusDot = Instance.new("Frame")
statusDot.Size = UDim2.new(0, 8, 0, 8)
statusDot.Position = UDim2.new(0, 10, 0, 36)
statusDot.BackgroundColor3 = Color3.fromRGB(0, 200, 120)
statusDot.BorderSizePixel = 0
statusDot.Parent = frame

local dotCorner = Instance.new("UICorner")
dotCorner.CornerRadius = UDim.new(1, 0)
dotCorner.Parent = statusDot

local statusLabel = Instance.new("TextLabel")
statusLabel.BackgroundTransparency = 1
statusLabel.Size = UDim2.new(1, -24, 0, 18)
statusLabel.Position = UDim2.new(0, 24, 0, 31)
statusLabel.Font = Enum.Font.Gotham
statusLabel.TextSize = 12
statusLabel.TextXAlignment = Enum.TextXAlignment.Left
statusLabel.TextColor3 = Color3.fromRGB(225, 225, 225)
statusLabel.Text = "Loaded"
statusLabel.Parent = frame

local infoLabel = Instance.new("TextLabel")
infoLabel.BackgroundTransparency = 1
infoLabel.Size = UDim2.new(1, -20, 0, 36)
infoLabel.Position = UDim2.new(0, 10, 0, 50)
infoLabel.Font = Enum.Font.Gotham
infoLabel.TextSize = 11
infoLabel.TextWrapped = true
infoLabel.TextXAlignment = Enum.TextXAlignment.Left
infoLabel.TextYAlignment = Enum.TextYAlignment.Top
infoLabel.TextColor3 = Color3.fromRGB(165, 165, 175)
infoLabel.Text = "Monitoring active"
infoLabel.Parent = frame

local rejoinBtn = Instance.new("TextButton")
rejoinBtn.Size = UDim2.new(0, 70, 0, 28)
rejoinBtn.Position = UDim2.new(0, 10, 1, -38)
rejoinBtn.BackgroundColor3 = Color3.fromRGB(0, 170, 255)
rejoinBtn.Text = "Rejoin"
rejoinBtn.TextSize = 12
rejoinBtn.Font = Enum.Font.GothamBold
rejoinBtn.TextColor3 = Color3.fromRGB(255, 255, 255)
rejoinBtn.Parent = frame

local rejoinCorner = Instance.new("UICorner")
rejoinCorner.CornerRadius = UDim.new(0, 8)
rejoinCorner.Parent = rejoinBtn

local hopBtn = Instance.new("TextButton")
hopBtn.Size = UDim2.new(0, 55, 0, 28)
hopBtn.Position = UDim2.new(0, 86, 1, -38)
hopBtn.BackgroundColor3 = Color3.fromRGB(55, 55, 68)
hopBtn.Text = "Hop"
hopBtn.TextSize = 12
hopBtn.Font = Enum.Font.GothamBold
hopBtn.TextColor3 = Color3.fromRGB(255, 255, 255)
hopBtn.Parent = frame

local hopCorner = Instance.new("UICorner")
hopCorner.CornerRadius = UDim.new(0, 8)
hopCorner.Parent = hopBtn

local stateBtn = Instance.new("TextButton")
stateBtn.Size = UDim2.new(0, 100, 0, 28)
stateBtn.Position = UDim2.new(1, -110, 1, -38)
stateBtn.BackgroundColor3 = Color3.fromRGB(35, 135, 80)
stateBtn.Text = "Enabled"
stateBtn.TextSize = 12
stateBtn.Font = Enum.Font.GothamBold
stateBtn.TextColor3 = Color3.fromRGB(255, 255, 255)
stateBtn.Parent = frame

local stateCorner = Instance.new("UICorner")
stateCorner.CornerRadius = UDim.new(0, 8)
stateCorner.Parent = stateBtn

local miniIcon = Instance.new("TextButton")
miniIcon.Size = UDim2.new(0, 48, 0, 48)
miniIcon.Position = UDim2.new(1, -66, 0, 72)
miniIcon.BackgroundColor3 = Color3.fromRGB(20, 20, 26)
miniIcon.Text = "AE"
miniIcon.TextSize = 12
miniIcon.Font = Enum.Font.GothamBold
miniIcon.TextColor3 = Color3.fromRGB(255, 255, 255)
miniIcon.Visible = CONFIG.START_MINIMIZED
miniIcon.Parent = gui

local miniCorner = Instance.new("UICorner")
miniCorner.CornerRadius = UDim.new(1, 0)
miniCorner.Parent = miniIcon

local miniStroke = Instance.new("UIStroke")
miniStroke.Color = Color3.fromRGB(70, 70, 90)
miniStroke.Thickness = 1
miniStroke.Parent = miniIcon

local savedFramePosition = frame.Position

local function setStatus(titleText, infoText, color)
	statusLabel.Text = titleText or "Monitoring"
	infoLabel.Text = infoText or ""
	if color then
		statusDot.BackgroundColor3 = color
	end
end

local function minimizeWindow()
	savedFramePosition = frame.Position
	frame.Visible = false
	miniIcon.Visible = true
end

local function restoreWindow()
	frame.Visible = true
	frame.Position = savedFramePosition
	miniIcon.Visible = false
end

local function setEnabled(v)
	Guard.enabled = v
	if v then
		stateBtn.Text = "Enabled"
		stateBtn.BackgroundColor3 = Color3.fromRGB(35, 135, 80)
		setStatus("Monitoring", "Monitoring active", Color3.fromRGB(0, 200, 120))
	else
		stateBtn.Text = "Paused"
		stateBtn.BackgroundColor3 = Color3.fromRGB(150, 90, 30)
		setStatus("Paused", "Auto actions disabled", Color3.fromRGB(255, 170, 0))
	end
end

minimizeBtn.MouseButton1Click:Connect(minimizeWindow)
miniIcon.MouseButton1Click:Connect(restoreWindow)

stateBtn.MouseButton1Click:Connect(function()
	setEnabled(not Guard.enabled)
end)

local function makeDraggable(handle, target)
	local dragging = false
	local dragInput, dragStart, startPos

	local function updateDrag(input)
		local delta = input.Position - dragStart
		target.Position = UDim2.new(
			startPos.X.Scale,
			startPos.X.Offset + delta.X,
			startPos.Y.Scale,
			startPos.Y.Offset + delta.Y
		)
	end

	handle.InputBegan:Connect(function(input)
		if input.UserInputType == Enum.UserInputType.MouseButton1 then
			dragging = true
			dragStart = input.Position
			startPos = target.Position

			input.Changed:Connect(function()
				if input.UserInputState == Enum.UserInputState.End then
					dragging = false
				end
			end)
		end
	end)

	handle.InputChanged:Connect(function(input)
		if input.UserInputType == Enum.UserInputType.MouseMovement then
			dragInput = input
		end
	end)

	UserInputService.InputChanged:Connect(function(input)
		if dragging and input == dragInput then
			updateDrag(input)
		end
	end)
end

makeDraggable(title, frame)
makeDraggable(miniIcon, miniIcon)

local function serverHop(reason)
	if state.hopping then
		return
	end

	state.hopping = true
	state.recovering = true
	setStatus("Hopping...", reason or "Searching server...", Color3.fromRGB(255, 170, 0))

	task.spawn(function()
		while Guard.running and Guard.enabled and state.hopping do
			local cursor = nil

			for _ = 1, CONFIG.HOP_SCAN_PAGES do
				local data = getServerList(cursor)
				if not data or not data.data then
					break
				end

				for _, server in ipairs(data.data) do
					if server.id ~= currentJobId
						and server.playing < server.maxPlayers
						and not ENV.VisitedServers[server.id] then

						ENV.VisitedServers[server.id] = true
						queueSelf()

						local ok = pcall(function()
							TeleportService:TeleportToPlaceInstance(placeId, server.id, player)
						end)

						if ok then
							setStatus("Hop sent", "Switching server...", Color3.fromRGB(0, 200, 120))
							return
						end
					end
				end

				cursor = data.nextPageCursor
				if not cursor then
					break
				end
			end

			setStatus("Hop retry...", "Retrying server search...", Color3.fromRGB(255, 170, 0))
			task.wait(CONFIG.HOP_RETRY_DELAY)
		end
	end)
end

local function attemptRetryFlow(reason)
	local detected, _, promptRoot = detectErrorPrompt()
	if not detected or not promptRoot then
		return false
	end

	local retryBtn = findRetryButton(promptRoot)
	if not retryBtn then
		return false
	end

	for i = 1, CONFIG.RETRY_ATTEMPTS do
		setStatus("Pressing Retry", ("Try %d | %s"):format(i, tostring(reason)), Color3.fromRGB(255, 170, 0))
		pressRetry(retryBtn)
		task.wait(CONFIG.RETRY_DELAY)

		local stillDetected = detectErrorPrompt()
		if not stillDetected then
			setStatus("Recovered", "Retry worked", Color3.fromRGB(0, 200, 120))
			return true
		end
	end

	return false
end

local function tryRecovery(reason)
	if state.recovering or state.hopping then
		return
	end

	state.recovering = true
	state.rejoinAttempts = 0

	task.spawn(function()
		setStatus("Recovering...", tostring(reason or "Unknown error"), Color3.fromRGB(255, 170, 0))

		-- 1) Retry
		if attemptRetryFlow(reason) then
			state.recovering = false
			return
		end

		-- 2) Rejoin
		for i = 1, CONFIG.REJOIN_ATTEMPTS do
			if not Guard.running or not Guard.enabled then
				break
			end

			state.rejoinAttempts = i
			setStatus("Rejoining...", ("Attempt %d | %s"):format(i, tostring(reason)), Color3.fromRGB(255, 170, 0))
			queueSelf()

			local ok = pcall(function()
				TeleportService:Teleport(placeId, player)
			end)

			if ok then
				setStatus("Teleport sent", ("Attempt %d"):format(i), Color3.fromRGB(0, 200, 120))
				return
			end

			task.wait(math.min(CONFIG.REJOIN_DELAY + (i - 1), CONFIG.MAX_REJOIN_DELAY))
		end

		state.recovering = false

		-- 3) Hop
		if Guard.enabled and CONFIG.HOP_AFTER_REJOIN_FAILS then
			serverHop("Rejoin failed too many times")
		end
	end)
end

rejoinBtn.MouseButton1Click:Connect(function()
	tryRecovery("Manual rejoin")
end)

hopBtn.MouseButton1Click:Connect(function()
	serverHop("Manual hop")
end)

pcall(function()
	GuiService.ErrorMessageChanged:Connect(function(message)
		if not Guard.enabled then
			return
		end

		if typeof(message) ~= "string" or message == "" then
			return
		end

		local m = string.lower(message)

		for _, pattern in ipairs(ERROR_PATTERNS) do
			if m:find(pattern, 1, true) then
				tryRecovery("Gui error: " .. pattern)
				return
			end
		end

		if m:find("connection", 1, true)
			or m:find("disconnect", 1, true)
			or m:find("failed", 1, true)
			or m:find("internet", 1, true)
			or m:find("network", 1, true) then
			tryRecovery("Generic gui error")
		end
	end)
end)

pcall(function()
	TeleportService.TeleportInitFailed:Connect(function(_, result, message)
		if not Guard.enabled then
			return
		end

		setStatus("Teleport failed", tostring(result) .. " | " .. tostring(message), Color3.fromRGB(255, 80, 80))
		tryRecovery("Teleport failed")
	end)
end)

task.spawn(function()
	while Guard.running do
		task.wait(CONFIG.SCAN_INTERVAL)

		if not Guard.enabled then
			continue
		end

		if state.recovering or state.hopping then
			continue
		end

		local detected, pattern = detectErrorPrompt()
		if detected then
			local now = tick()
			if now - state.lastPromptTick >= CONFIG.PROMPT_COOLDOWN then
				state.lastPromptTick = now
				tryRecovery("Prompt: " .. tostring(pattern))
			end
		end
	end
end)

task.spawn(function()
	while Guard.running do
		task.wait(CONFIG.BLACK_CHECK_INTERVAL)

		if not Guard.enabled then
			continue
		end

		if not CONFIG.BLACKSCREEN_ENABLED then
			continue
		end

		if state.recovering or state.hopping then
			continue
		end

		local timeInServer = tick() - state.joinTime

		if blackScreenBroken() then
			if timeInServer < CONFIG.BLACK_GRACE then
				-- ignore startup
			else
				if not state.blackStart then
					state.blackStart = tick()
				else
					local duration = tick() - state.blackStart
					setStatus("Black screen?", ("%.1fs stuck"):format(duration), Color3.fromRGB(255, 170, 0))

					if duration >= CONFIG.BLACK_TIMEOUT then
						serverHop("Black screen stuck")
					end
				end
			end
		else
			state.blackStart = nil
		end
	end
end)

task.spawn(function()
	while Guard.running do
		task.wait(1)

		if not Guard.enabled then
			continue
		end

		if state.recovering or state.hopping then
			continue
		end

		local healthy = false
		pcall(function()
			local char = player.Character
			local hum = char and char:FindFirstChildOfClass("Humanoid")
			local root = char and char:FindFirstChild("HumanoidRootPart")
			local cam = workspace.CurrentCamera

			healthy =
				game:IsLoaded()
				and player ~= nil
				and player.Parent ~= nil
				and player:FindFirstChild("PlayerGui") ~= nil
				and char ~= nil
				and hum ~= nil
				and root ~= nil
				and cam ~= nil
		end)

		if healthy then
			setStatus("Monitoring", "Healthy state", Color3.fromRGB(0, 200, 120))
		end
	end
end)

function Guard.shutdown()
	Guard.running = false
	Guard.enabled = false
	pcall(function()
		gui:Destroy()
	end)
	ENV.AnimeExpeditionGuard = nil
end