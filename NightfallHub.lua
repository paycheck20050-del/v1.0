-- todo va en una funcion para poder recargar al cambiar de idioma
local function NightfallMain()

--==================================================
-- NIGHTFALL HUB v0.3 (Forsaken)
-- Survivors | Killers | ESP | Estamina
--==================================================

local Players = game:GetService("Players")
local RunService = game:GetService("RunService")
local Workspace = game:GetService("Workspace")
local HttpService = game:GetService("HttpService")

local LocalPlayer = Players.LocalPlayer

local Config = {
    SurvivorName = "Chance",

    -- Body Lock: velocidad de giro (30 a 50 = rapido, 100 = casi instantaneo)
    BodyLockSpeed = 40,

    -- Body Lock: prediccion en segundos (0.15 = apunta 150 ms adelante)
    PredictionTime = 0.15,

    -- Body Lock: maximo de studs que puede adelantarse la prediccion
    MaxLead = 12,

    -- Body Lock: alcance maximo en studs (Chance dispara hasta 100)
    MaxRange = 100,

    -- Body Lock: cuanto pesa la "intencion" del killer (MoveDirection)
    -- 0 = solo velocidad real | 1 = solo hacia donde empuja el control
    IntentWeight = 0.6,

    -- Body Lock: anticipacion de giros usando la aceleracion (0 = apagado)
    AccelFactor = 1,
    MaxAccel = 150,

    -- One Shot: segundos finales de la animacion en los que el cuerpo
    -- se pega al killer REAL al instante (sin prediccion)
    FinalSnapTime = 0.35,

    -- One Shot automatico
    -- IDs aprendidos o pegados a mano: ["rbxassetid://123"] = true
    OneShotAnimationIds = {
        ["rbxassetid://76649505662612"] = true,
    },
    OneShotKeywords = {"oneshot", "one shot", "one_shot"},
    OneShotExtraTime = 0.3,

    -- Aprendizaje automatico del One Shot de cada skin de Chance
    -- (activado por defecto; lo aprendido se guarda en NightfallHub/Data.json)
    LearnEnabled = true,
    -- nombres de animacion que delatan el disparo de la pistola
    LearnKeywords = {
        "oneshot", "one shot", "one_shot", "shoot", "flintlock",
        "revolver", "pistol",
    },
    -- duracion minima (s) de la animacion del One Shot. Coin Flip y Hat Fix
    -- duran menos y se ignoran, tanto al aprender como al activar.
    -- Se ajusta en la interfaz (Survivors > Chance).
    OneShotMinLength = 0.8,
    -- duracion maxima (s): las habilidades MAS LARGAS que el One Shot (medidas:
    -- 1.42 s y 1.77 s) se ignoran. El One Shot medido dura 0.83 s y 1.00 s.
    OneShotMaxLength = 1.1,
    -- segundos tras pulsar el boton One Shot en los que se aprende
    LearnArmTime = 3,

    -- ESP
    ESPKillerColor = Color3.fromRGB(255, 60, 60),
    ESPSurvivorColor = Color3.fromRGB(60, 255, 100),
    ESPUpdateRate = 0.3,
}


local AutoOneShotEnabled = false
local AutoLockActive = false
local AutoLockToken = 0
local LearnedOneShot = {}
local LearnArmedUntil = 0
local LearnHooked = setmetatable({}, {__mode = "k"})
local LastHookScan = 0
local AnimationWatcher = nil
local SeenTracks = {}
local ActiveShotTrack = nil

local NotifyFn = function() end
local LockConnection = nil

--==================================================
-- DETECCION DE CHANCE
--==================================================

local function matchesName(value)
    return type(value) == "string"
        and string.lower(value) == string.lower(Config.SurvivorName)
end
--

local function isChance(character)
    if not character then
        return false
    end

    if matchesName(character.Name) then
        return true
    end

    for _, value in pairs(character:GetAttributes()) do
        if matchesName(value) then
            return true
        end
    end

    for _, value in pairs(LocalPlayer:GetAttributes()) do
        if matchesName(value) then
            return true
        end
    end

    for _, child in ipairs(character:GetChildren()) do
        if child:IsA("StringValue") and matchesName(child.Value) then
            return true
        end
    end

    return false
end

--==================================================
-- DETECCION DEL KILLER
--==================================================

local function isInKillersFolder(object)
    local current = object.Parent

    while current and current ~= Workspace do
        if string.lower(current.Name) == "killers" then
            return true
        end

        current = current.Parent
    end

    return false
end
--

local function getKillerCandidates()
    local list = {}

    local playersFolder = Workspace:FindFirstChild("Players")
    local killersFolder = playersFolder
        and playersFolder:FindFirstChild("Killers")

    if killersFolder then
        for _, model in ipairs(killersFolder:GetChildren()) do
            list[#list + 1] = model
        end

        return list
    end

    for _, player in ipairs(Players:GetPlayers()) do
        local character = player.Character

        if player ~= LocalPlayer
            and character
            and isInKillersFolder(character) then
            list[#list + 1] = character
        end
    end

    return list
end
--

local function getNearestKillerRoot(myRoot, maxRange)
    local nearestRoot = nil
    local nearestDistance = math.huge

    for _, character in ipairs(getKillerCandidates()) do
        local root = character:FindFirstChild("HumanoidRootPart")
        local humanoid = character:FindFirstChildOfClass("Humanoid")

        if root and (not humanoid or humanoid.Health > 0) then
            local distance = (root.Position - myRoot.Position).Magnitude

            if distance < nearestDistance
                and distance <= (maxRange or math.huge) then
                nearestDistance = distance
                nearestRoot = root
            end
        end
    end

    return nearestRoot
end

--==================================================
-- BODY LOCK
--==================================================

local TargetTracker = setmetatable({}, {__mode = "k"})
local LastLockTime = os.clock()

local function flatVector(vector)
    return Vector3.new(vector.X, 0, vector.Z)
end
--

local function getPredictedPosition(targetRoot, myRoot)
    local now = os.clock()
    local position = targetRoot.Position
    local info = TargetTracker[targetRoot]

    if not info then
        TargetTracker[targetRoot] = {
            Position = position,
            Time = now,
            PosVelocity = Vector3.zero,
            Velocity = Vector3.zero,
            Accel = Vector3.zero,
        }

        return position
    end

    local delta = now - info.Time

    if delta >= 0.02 then
        -- velocidad calculada por posicion (respaldo)
        local moved = position - info.Position
        local posVelocity = Vector3.zero

        if delta <= 0.5 and moved.Magnitude < 30 then
            posVelocity = flatVector(moved / delta)
        end

        info.PosVelocity = info.PosVelocity:Lerp(posVelocity, 0.5)

        -- velocidad real de la fisica
        local actual = flatVector(targetRoot.AssemblyLinearVelocity)

        if actual.Magnitude < 2 then
            actual = info.PosVelocity
        end

        -- intencion: hacia donde empuja el control el killer
        local velocity = actual
        local humanoid = targetRoot.Parent
            and targetRoot.Parent:FindFirstChildOfClass("Humanoid")

        if humanoid then
            local move = flatVector(humanoid.MoveDirection)

            if move.Magnitude > 0.1 then
                local speed = math.max(humanoid.WalkSpeed, actual.Magnitude)
                local intended = move.Unit * speed

                velocity = actual:Lerp(intended, Config.IntentWeight)
            end
        end

        -- aceleracion: detecta giros y arranques antes de que se noten
        local accel = (velocity - info.Velocity) / delta

        if accel.Magnitude > Config.MaxAccel then
            accel = accel.Unit * Config.MaxAccel
        end

        info.Accel = info.Accel:Lerp(accel, 0.35)
        info.Velocity = velocity
        info.Position = position
        info.Time = now
    end

    local velocity = info.Velocity
    local accel = info.Accel * Config.AccelFactor

    if velocity.Magnitude < 2 and accel.Magnitude < 20 then
        return position
    end

    local t = Config.PredictionTime
    local offset = velocity * t + accel * (0.5 * t * t)

    local distance = (position - myRoot.Position).Magnitude
    local maxOffset = math.min(Config.MaxLead, distance * 0.5)

    if offset.Magnitude > maxOffset then
        offset = offset.Unit * maxOffset
    end

    return position + offset
end
--

-- true cuando faltan pocos segundos para que termine la animacion
-- de disparo (o ya termino): ahi se apunta al killer real, al instante
local function isFinalSnap()
    local track = ActiveShotTrack

    if not track or not AutoLockActive then
        return false
    end

    local ok, remaining = pcall(function()
        if not track.IsPlaying then
            return 0
        end

        if track.Length <= 0 then
            return math.huge
        end

        return (track.Length - track.TimePosition)
            / math.max(track.Speed, 0.01)
    end)

    return ok and remaining <= Config.FinalSnapTime
end
--

local function lockStep()
    local now = os.clock()
    local dt = math.clamp(now - LastLockTime, 0, 0.1)
    LastLockTime = now

    local character = LocalPlayer.Character
    local root = character
        and character:FindFirstChild("HumanoidRootPart")
    local humanoid = character
        and character:FindFirstChildOfClass("Humanoid")

    if not root or not humanoid or humanoid.Health <= 0 then
        return
    end

    if not isChance(character) then
        humanoid.AutoRotate = true
        return
    end

    local killerRoot = getNearestKillerRoot(root, Config.MaxRange)

    if not killerRoot then
        humanoid.AutoRotate = true
        return
    end

    local snap = isFinalSnap()
    local predicted = getPredictedPosition(killerRoot, root)

    if snap then
        predicted = killerRoot.Position
    end

    local flatTarget = Vector3.new(
        predicted.X,
        root.Position.Y,
        predicted.Z
    )

    if (flatTarget - root.Position).Magnitude < 0.5 then
        return
    end

    humanoid.AutoRotate = false

    local goal = CFrame.lookAt(root.Position, flatTarget)
    local alpha = snap and 1 or (1 - math.exp(-Config.BodyLockSpeed * dt))

    root.CFrame = root.CFrame:Lerp(goal, alpha)
end
--

local function stopBodyLock()
    pcall(function()
        RunService:UnbindFromRenderStep("BodyLockChance")
    end)

    if LockConnection then
        LockConnection:Disconnect()
        LockConnection = nil
    end

    local character = LocalPlayer.Character
    local humanoid = character
        and character:FindFirstChildOfClass("Humanoid")

    if humanoid then
        humanoid.AutoRotate = true
    end
end
--

local function startBodyLock()
    if LockConnection then
        return
    end

    pcall(function()
        RunService:UnbindFromRenderStep("BodyLockChance")
    end)

    pcall(function()
        RunService:BindToRenderStep(
            "BodyLockChance",
            Enum.RenderPriority.Last.Value + 1,
            lockStep
        )
    end)

    LockConnection = RunService.Stepped:Connect(lockStep)
end
--

local function refreshBodyLock()
    if AutoLockActive then
        startBodyLock()
    else
        stopBodyLock()
    end
end
--

--==================================================
-- PERFECT SHOT (ONE SHOT)
--==================================================

-- objetos cuya animacion no es la pistola (nombres sin espacios)
Config.IgnoredItems = {
    "medkit", "cola", "bloxiade", "ghostburger", "slateskin", "potion",
    "epicsauce", "witch", "fruit", "candy", "cookie", "elixir", "drink",
    "glock", "assaultrifle", "broadsword", "gravitygun", "flashlight",
    "spraybottle", "greenkey",
}

-- true si tienes uno de esos objetos en la mano
Config.ItemSeen = setmetatable({}, {__mode = "k"})

function Config.HoldingItem(model)
    local character = model or game:GetService("Players").LocalPlayer.Character
    if not character then return false end

    for _, child in ipairs(character:GetChildren()) do
        if child:IsA("Tool") then
            local name = string.gsub(string.lower(child.Name), "[%s_]", "")

            for _, word in ipairs(Config.IgnoredItems) do
                if string.find(name, word, 1, true) then
                    Config.ItemSeen[character] = os.clock()
                    return true
                end
            end
        end
    end

    -- el objeto se gasta antes de que acabe la animacion
    local last = Config.ItemSeen[character]
    return last ~= nil and os.clock() - last < 1
end

local function isOneShotTrack(track)
    if Config.HoldingItem() then
        return false
    end

    local animation = track.Animation

    if not animation then
        return false
    end

    -- el One Shot dura entre un minimo y un maximo: lo que se salga de ese
    -- rango (Coin Flip, Hat Fix...) no es el One Shot, ni siquiera si su ID
    -- quedo guardado por error
    if track.Length > 0
        and (track.Length < Config.OneShotMinLength
            or track.Length > Config.OneShotMaxLength) then
        return false
    end

    if Config.OneShotAnimationIds[animation.AnimationId] then
        return true
    end

    local text = string.lower(animation.Name .. " " .. track.Name)

    for _, keyword in ipairs(Config.OneShotKeywords) do
        if string.find(text, keyword, 1, true) then
            return true
        end
    end

    return false
end
--

local function endAutoLock(token)
    if AutoLockToken == token then
        AutoLockActive = false
        ActiveShotTrack = nil
        refreshBodyLock()
    end
end
--

--==================================================
-- APRENDIZAJE AUTOMATICO (skins de Chance)
--==================================================

local DataFolder = "NightfallHub"
local DataFile = DataFolder .. "/Data.json"

local function saveLearned()
    pcall(function()
        if makefolder and isfolder and not isfolder(DataFolder) then
            makefolder(DataFolder)
        end

        writefile(DataFile, HttpService:JSONEncode({OneShot = LearnedOneShot}))
    end)
end
--

local function loadLearned()
    pcall(function()
        if isfile and isfile(DataFile) then
            local data = HttpService:JSONDecode(readfile(DataFile))

            for id in pairs(data.OneShot or {}) do
                LearnedOneShot[id] = true
                Config.OneShotAnimationIds[id] = true
            end
        end
    end)
end
--

local function armLearning()
    LearnArmedUntil = os.clock() + Config.LearnArmTime
end
--

-- engancha el boton One Shot de la interfaz: al pulsarlo se arma el aprendizaje
local function hookOneShotButtons()
    local playerGui = LocalPlayer:FindFirstChildOfClass("PlayerGui")

    if not playerGui then
        return
    end

    for _, d in ipairs(playerGui:GetDescendants()) do
        if d:IsA("GuiObject") and not LearnHooked[d] then
            local name = string.gsub(string.lower(d.Name), "[^%w]", "")
            local matched = string.find(name, "oneshot", 1, true) ~= nil

            if not matched and (d:IsA("TextLabel") or d:IsA("TextButton")) then
                local text = string.gsub(string.lower(d.Text), "[^%w]", "")
                matched = string.find(text, "oneshot", 1, true) ~= nil
            end

            if matched then
                local target = d

                if not d:IsA("GuiButton") then
                    target = d:FindFirstChildWhichIsA("GuiButton", true)
                        or d:FindFirstAncestorWhichIsA("GuiButton")
                        or d
                end

                LearnHooked[d] = true

                if not LearnHooked[target] then
                    LearnHooked[target] = true

                    pcall(function()
                        target.InputBegan:Connect(function(input)
                            if input.UserInputType == Enum.UserInputType.Touch
                                or input.UserInputType == Enum.UserInputType.MouseButton1 then
                                armLearning()
                            end
                        end)
                    end)
                end
            end
        end
    end
end
--

-- aprende la animacion del disparo: o llega justo despues de pulsar One Shot,
-- o su nombre delata la pistola. Se guarda para las proximas partidas.
local function tryLearn(track)
    local priority = track.Priority

    -- nunca aprender de un objeto
    if Config.HoldingItem() then
        return
    end

    if priority == Enum.AnimationPriority.Core
        or priority == Enum.AnimationPriority.Idle
        or priority == Enum.AnimationPriority.Movement then
        return
    end

    local animation = track.Animation

    if not animation or animation.AnimationId == "" then
        return
    end

    local id = animation.AnimationId

    if Config.OneShotAnimationIds[id] then
        return
    end

    -- sin largo conocido no se aprende, y lo que dura menos o mas que un
    -- One Shot (Coin Flip, Hat Fix...) nunca se aprende
    if track.Length <= 0
        or track.Length < Config.OneShotMinLength
        or track.Length > Config.OneShotMaxLength then
        return
    end

    local armed = os.clock() <= LearnArmedUntil
    local text = string.lower(animation.Name .. " " .. track.Name)
    local named = false

    for _, keyword in ipairs(Config.LearnKeywords) do
        if string.find(text, keyword, 1, true) then
            named = true
            break
        end
    end

    if not (armed or named) then
        return
    end

    LearnArmedUntil = 0
    LearnedOneShot[id] = true
    Config.OneShotAnimationIds[id] = true
    saveLearned()

    NotifyFn("One Shot learned: " .. animation.Name)
end
--

-- herramientas del One Shot (una sola variable para no pasar el limite de
-- 200 variables locales de Lua)
local OneShotTools = {
    Running = false,
    Defaults = table.clone(Config.OneShotAnimationIds),
}

-- MEDIR: usa tus habilidades de Chance una por una; cada animacion sale en
-- una notificacion y en la consola con lo que dura
function OneShotTools.measure(seconds)
    if OneShotTools.Running then
        return
    end

    OneShotTools.Running = true
    NotifyFn("Measuring for " .. seconds .. " s: use your abilities one by one.")
    print("===== CHANCE ANIMATION MEASUREMENT =====")

    task.spawn(function()
        local seen = {}
        local finish = os.clock() + seconds

        while os.clock() < finish do
            local character = LocalPlayer.Character
            local humanoid = character
                and character:FindFirstChildOfClass("Humanoid")
            local animator = humanoid
                and humanoid:FindFirstChildOfClass("Animator")
            local current = {}

            if animator then
                for _, track in ipairs(animator:GetPlayingAnimationTracks()) do
                    current[track] = true

                    local priority = track.Priority

                    if not seen[track]
                        and priority ~= Enum.AnimationPriority.Core
                        and priority ~= Enum.AnimationPriority.Idle
                        and priority ~= Enum.AnimationPriority.Movement then
                        task.spawn(function()
                            local waited = 0

                            while track.Length <= 0 and waited < 0.4 do
                                waited += task.wait()
                            end

                            local animation = track.Animation
                            local name = animation and animation.Name
                                or track.Name

                            print(string.format(
                                "%s | %.2f s | %s | %s | loop: %s | counts as One Shot: %s",
                                name, track.Length,
                                animation and animation.AnimationId or "?",
                                tostring(track.Priority),
                                tostring(track.Looped),
                                tostring(isOneShotTrack(track))
                            ))

                            NotifyFn(string.format("%s: %.2f s", name, track.Length))
                        end)
                    end
                end
            end

            seen = current
            task.wait()
        end

        print("===== END OF MEASUREMENT =====")
        NotifyFn("Measurement finished. Check the console.")
        OneShotTools.Running = false
    end)
end
--

-- borra los One Shot aprendidos (por si se aprendio uno equivocado)
function OneShotTools.clear()
    for id in pairs(LearnedOneShot) do
        if not OneShotTools.Defaults[id] then
            Config.OneShotAnimationIds[id] = nil
        end

        LearnedOneShot[id] = nil
    end

    saveLearned()
    NotifyFn("Learned One Shots cleared.")
end
--

-- auto-reparacion: si un ID guardado como One Shot suena con un largo que no
-- encaja (otra habilidad aprendida por error), se borra solo. Asi quien ya
-- tenga datos malos guardados se arregla sin tocar nada.
function OneShotTools.heal(track)
    local animation = track.Animation
    local id = animation and animation.AnimationId

    if not id or not LearnedOneShot[id] or OneShotTools.Defaults[id] then
        return
    end

    local length = track.Length

    if length > 0
        and (length < Config.OneShotMinLength or length > Config.OneShotMaxLength) then
        LearnedOneShot[id] = nil
        Config.OneShotAnimationIds[id] = nil
        saveLearned()

        print("[Chance] One Shot saved by mistake, deleted: " .. id
            .. string.format(" (%.2f s)", length))
    end
end
--

-- decide con el largo ya conocido
local function handleTrack(track)
    pcall(OneShotTools.heal, track)

    if Config.LearnEnabled and isChance(LocalPlayer.Character) then
        pcall(tryLearn, track)
    end

    if not AutoOneShotEnabled then
        return
    end

    if not isOneShotTrack(track) then
        return
    end

    if not isChance(LocalPlayer.Character) then
        return
    end

    AutoLockToken += 1
    local token = AutoLockToken

    AutoLockActive = true
    ActiveShotTrack = track
    refreshBodyLock()

    track.Stopped:Connect(function()
        task.delay(Config.OneShotExtraTime, endAutoLock, token)
    end)

    local maxTime = (track.Length > 0 and track.Length or 2) + 1
    task.delay(maxTime, endAutoLock, token)
end
--

-- el largo de una animacion puede valer 0 los primeros frames: se espera un
-- poco antes de decidir (antes pasaba el filtro y se colaban Coin Flip/Hat Fix)
local function onAnimationStarted(track)
    if track.Length > 0 then
        handleTrack(track)

        return
    end

    task.spawn(function()
        local waited = 0

        while track.Length <= 0 and waited < 0.4 and track.IsPlaying do
            waited += task.wait()
        end

        handleTrack(track)
    end)
end
--

local function pollAnimations()
    local character = LocalPlayer.Character
    local humanoid = character
        and character:FindFirstChildOfClass("Humanoid")
    local animator = humanoid
        and humanoid:FindFirstChildOfClass("Animator")

    if not animator then
        return
    end

    if Config.LearnEnabled and os.clock() - LastHookScan > 3 then
        LastHookScan = os.clock()

        if isChance(character) then
            pcall(hookOneShotButtons)
        end
    end

    local current = {}

    for _, track in ipairs(animator:GetPlayingAnimationTracks()) do
        current[track] = true

        if not SeenTracks[track] then
            onAnimationStarted(track)
        end
    end

    SeenTracks = current
end
--

local function updateAnimationWatcher()
    local needed = AutoOneShotEnabled or Config.LearnEnabled

    if needed and not AnimationWatcher then
        AnimationWatcher = RunService.Heartbeat:Connect(pollAnimations)
    elseif not needed and AnimationWatcher then
        AnimationWatcher:Disconnect()
        AnimationWatcher = nil
    end
end
--

local function setAutoOneShot(value)
    AutoOneShotEnabled = value

    if not value then
        AutoLockToken += 1
        AutoLockActive = false
        ActiveShotTrack = nil
        refreshBodyLock()
    end

    updateAnimationWatcher()
end
--

local function setLearn(value)
    Config.LearnEnabled = value
    updateAnimationWatcher()
end
--

-- carga lo aprendido y arranca el vigilante (el aprendizaje va activado)
loadLearned()
updateAnimationWatcher()

--==================================================
-- ESP (KILLERS ROJO / SURVIVORS VERDE)
--==================================================

local ESPEnabled = false
local ESPRunning = false
local ESPObjects = {}

local ESPSettings = {
    ShowKillers = true,
    ShowSurvivors = true,

    ShowRole = true,
    ShowName = true,
    ShowDistance = true,

    Highlight = true,
    TextSize = 12,

    KillerColor = Config.ESPKillerColor,
    SurvivorColor = Config.ESPSurvivorColor,
}

local RoleKeys = {
    "Character", "CharacterName", "Role",
    "Class", "Survivor", "Killer", "Skin",
}

local function readRoleValue(object)
    for _, key in ipairs(RoleKeys) do
        local value = object:GetAttribute(key)

        if type(value) == "string" and value ~= "" then
            return value
        end
    end

    for _, key in ipairs(RoleKeys) do
        local child = object:FindFirstChild(key)

        if child and child:IsA("StringValue") and child.Value ~= "" then
            return child.Value
        end
    end

    return nil
end
--

local function getESPInfo(model)
    local player = Players:GetPlayerFromCharacter(model)
    local playerName = player and player.DisplayName or model.Name
    local role = readRoleValue(model)

    if not role and player then
        role = readRoleValue(player)
    end

    if not role
        and player
        and model.Name ~= player.Name
        and model.Name ~= player.DisplayName then
        role = model.Name
    end

    return playerName, role
end
--

local function removeESP(model)
    local data = ESPObjects[model]

    if data then
        pcall(function() data.Highlight:Destroy() end)
        pcall(function() data.Billboard:Destroy() end)
        ESPObjects[model] = nil
    end
end
--

local function clearESP()
    for model in pairs(ESPObjects) do
        removeESP(model)
    end
end
--

local function ensureESP(model, isKiller)
    if model == LocalPlayer.Character then
        return nil
    end

    local root = model:FindFirstChild("HumanoidRootPart")

    if not root then
        return nil
    end

    local data = ESPObjects[model]

    if data and data.Root == root and data.IsKiller == isKiller then
        return data
    end

    if data then
        removeESP(model)
    end

    local color = isKiller
        and ESPSettings.KillerColor
        or ESPSettings.SurvivorColor

    local highlight = Instance.new("Highlight")
    highlight.Name = "ESPHighlight"
    highlight.FillColor = color
    highlight.FillTransparency = 0.75
    highlight.OutlineColor = color
    highlight.OutlineTransparency = 0
    highlight.DepthMode = Enum.HighlightDepthMode.AlwaysOnTop
    highlight.Adornee = model
    highlight.Archivable = false -- Clone() no copia el ESP a las alucinaciones
    highlight.Parent = model

    local billboard = Instance.new("BillboardGui")
    billboard.Name = "ESPLabel"
    billboard.Adornee = root
    billboard.AlwaysOnTop = true
    billboard.Size = UDim2.fromOffset(220, 60)
    billboard.StudsOffset = Vector3.new(0, 3.5, 0)
    billboard.MaxDistance = math.huge
    billboard.Archivable = false -- Clone() no copia el ESP a las alucinaciones
    billboard.Parent = root

    local label = Instance.new("TextLabel")
    label.BackgroundTransparency = 1
    label.Size = UDim2.fromScale(1, 1)
    label.Font = Enum.Font.GothamBold
    label.TextSize = ESPSettings.TextSize
    label.TextColor3 = color
    label.TextStrokeTransparency = 0.4
    label.Text = ""
    label.Archivable = false
    label.Parent = billboard

    data = {
        Highlight = highlight,
        Billboard = billboard,
        Label = label,
        Root = root,
        IsKiller = isKiller,
        LastText = "",
        Color = color,
    }

    ESPObjects[model] = data

    return data
end
--

local function applyESPStyle(data)
    local color = data.IsKiller
        and ESPSettings.KillerColor
        or ESPSettings.SurvivorColor

    if data.Color ~= color then
        data.Color = color
        data.Highlight.FillColor = color
        data.Highlight.OutlineColor = color
        data.Label.TextColor3 = color
    end

    if data.Highlight.Enabled ~= ESPSettings.Highlight then
        data.Highlight.Enabled = ESPSettings.Highlight
    end

    if data.Label.TextSize ~= ESPSettings.TextSize then
        data.Label.TextSize = ESPSettings.TextSize
    end
end
--

local function updateESPLabel(model, data, myRoot)
    local playerName, role = getESPInfo(model)

    role = role or (data.IsKiller and "Killer" or "Survivor")

    local text = ""

    if ESPSettings.ShowName and ESPSettings.ShowRole then
        text = playerName .. " (" .. role .. ")"
    elseif ESPSettings.ShowName then
        text = playerName
    elseif ESPSettings.ShowRole then
        text = role
    end

    if ESPSettings.ShowDistance and myRoot then
        local distance = math.floor(
            (data.Root.Position - myRoot.Position).Magnitude
        )

        if text ~= "" then
            text = text .. "\n"
        end

        text = text .. "[" .. distance .. "m]"
    end

    if text ~= data.LastText then
        data.LastText = text
        data.Label.Text = text
    end

    local visible = text ~= ""

    if data.Billboard.Enabled ~= visible then
        data.Billboard.Enabled = visible
    end
end
--

local function scanESP()
    local playersFolder = Workspace:FindFirstChild("Players")

    if not playersFolder then
        clearESP()
        return
    end

    local killers = playersFolder:FindFirstChild("Killers")
    local survivors = playersFolder:FindFirstChild("Survivors")

    local character = LocalPlayer.Character
    local myRoot = character
        and character:FindFirstChild("HumanoidRootPart")

    local alive = {}

    local function handle(folder, isKiller)
        if not folder then
            return
        end

        local models = folder:GetChildren()

        -- Las alucinaciones de Noli son copias falsas del killer que NO
        -- pertenecen a ningun jugador. Solo se muestran los killers reales.
        -- (Si ninguno pasa el filtro, se muestran todos para no quedar ciegos.)
        if isKiller then
            local real = {}

            for _, candidate in ipairs(models) do
                if candidate:IsA("Model")
                    and Players:GetPlayerFromCharacter(candidate) then
                    real[#real + 1] = candidate
                end
            end

            if #real > 0 then
                models = real
            end
        end

        for _, model in ipairs(models) do
            if model:IsA("Model") then
                local data = ensureESP(model, isKiller)

                if data then
                    alive[model] = true
                    applyESPStyle(data)
                    updateESPLabel(model, data, myRoot)
                end
            end
        end
    end

    if ESPSettings.ShowKillers then
        handle(killers, true)
    end

    if ESPSettings.ShowSurvivors then
        handle(survivors, false)
    end

    for model in pairs(ESPObjects) do
        if not alive[model] or not model.Parent then
            removeESP(model)
        end
    end
end
--

local function setESP(value)
    ESPEnabled = value

    if not value then
        clearESP()
        return
    end

    if ESPRunning then
        return
    end

    ESPRunning = true

    task.spawn(function()
        while ESPEnabled do
            pcall(scanESP)
            task.wait(Config.ESPUpdateRate)
        end

        ESPRunning = false
        clearESP()
    end)
end

--==================================================
-- ESP GENERADORES
--==================================================

local GenESPEnabled = false
local GenESPRunning = false
local GenObjects = {}

local GenSettings = {
    -- rojo al inicio, amarillo desde la mitad, verde al 100%
    LowColor = Color3.fromRGB(255, 60, 60),
    MidColor = Color3.fromRGB(255, 220, 60),
    DoneColor = Color3.fromRGB(80, 255, 120),
    ShowDistance = true,
    ShowProgress = true,
    Highlight = true,
    TextSize = 12,
    ScanRate = 1,
}

local function getGeneratorRoot(model)
    return model.PrimaryPart
        or model:FindFirstChildWhichIsA("BasePart", true)
end

-- Si el progreso en tu juego va de 0 a 1, cambia GEN_MAX a 1
local GEN_MAX = 100

local function getGeneratorProgress(model)
    local value = model:GetAttribute("Progress")

    if type(value) ~= "number" then
        value = nil

        for _, d in ipairs(model:GetDescendants()) do
            if d.Name == "Progress"
                and (d:IsA("NumberValue") or d:IsA("IntValue")) then
                value = d.Value
                break
            elseif d.Name == "BarUI" and d:IsA("SurfaceGui") then
                -- barra del juego: el ancho (Scale) de "Bar" es el progreso
                local bar = d:FindFirstChild("Bar", true)

                if bar and bar:IsA("GuiObject") then
                    return math.clamp(
                        math.floor(bar.Size.X.Scale * 100 + 0.5),
                        0,
                        100
                    )
                end
            elseif d:IsA("TextLabel")
                and not (d.Parent and d.Parent.Name == "GenESPLabel") then
                -- si el juego muestra el porcentaje en un texto, se lee de ahi
                local number = string.match(d.Text, "(%d+)%s*%%")

                if number then
                    return math.clamp(tonumber(number), 0, 100)
                end
            end
        end
    end

    if type(value) ~= "number" then
        return nil
    end

    return math.clamp(math.floor(value / GEN_MAX * 100), 0, 100)
end
--

local function isGeneratorModel(object)
    if not object:IsA("Model")
        or string.lower(object.Name) ~= "generator" then
        return false
    end

    -- ignora submodelos dentro de otro Generator o de un FakeGenerator
    local parent = object.Parent

    while parent and parent ~= Workspace do
        if parent:IsA("Model")
            and (string.lower(parent.Name) == "generator"
                or string.lower(parent.Name) == "fakegenerator"
                or parent:GetAttribute("GeneratorType") == "Fake") then
            return false
        end

        parent = parent.Parent
    end

    return true
end
--

local function findGenerators()
    local list = {}
    local map = Workspace:FindFirstChild("Map")
    local ingame = map and map:FindFirstChild("Ingame")

    -- sin carpeta Ingame = lobby, no se muestra nada
    if not ingame then
        return list
    end

    for _, object in ipairs(ingame:GetDescendants()) do
        if isGeneratorModel(object) then
            list[#list + 1] = object
        end
    end

    return list
end
--

local function removeGenESP(model)
    local data = GenObjects[model]

    if data then
        pcall(function() data.Highlight:Destroy() end)
        pcall(function() data.Billboard:Destroy() end)
        GenObjects[model] = nil
    end
end
--

local function clearGenESP()
    for model in pairs(GenObjects) do
        removeGenESP(model)
    end
end
--

local function ensureGenESP(model)
    local root = getGeneratorRoot(model)

    if not root then
        return nil
    end

    local data = GenObjects[model]

    if data and data.Root == root then
        return data
    end

    if data then
        removeGenESP(model)
    end

    local highlight = Instance.new("Highlight")
    highlight.Name = "GenESPHighlight"
    highlight.FillColor = GenSettings.LowColor
    highlight.FillTransparency = 0.75
    highlight.OutlineColor = GenSettings.LowColor
    highlight.OutlineTransparency = 0
    highlight.DepthMode = Enum.HighlightDepthMode.AlwaysOnTop
    highlight.Adornee = model
    highlight.Parent = model

    local billboard = Instance.new("BillboardGui")
    billboard.Name = "GenESPLabel"
    billboard.Adornee = root
    billboard.AlwaysOnTop = true
    billboard.Size = UDim2.fromOffset(200, 50)
    billboard.StudsOffset = Vector3.new(0, 3, 0)
    billboard.MaxDistance = math.huge
    billboard.Parent = root

    local label = Instance.new("TextLabel")
    label.BackgroundTransparency = 1
    label.Size = UDim2.fromScale(1, 1)
    label.Font = Enum.Font.GothamBold
    label.TextSize = GenSettings.TextSize
    label.TextColor3 = GenSettings.LowColor
    label.TextStrokeTransparency = 0.4
    label.Text = ""
    label.Parent = billboard

    data = {
        Highlight = highlight,
        Label = label,
        Billboard = billboard,
        Root = root,
    }

    GenObjects[model] = data

    return data
end
--

local function updateGenESP(model, data, myRoot)
    local progress = getGeneratorProgress(model)
    local color = GenSettings.LowColor

    if progress then
        if progress >= 50 then
            color = GenSettings.MidColor:Lerp(
                GenSettings.DoneColor,
                (progress - 50) / 50
            )
        else
            color = GenSettings.LowColor:Lerp(
                GenSettings.MidColor,
                progress / 50
            )
        end
    end

    data.Highlight.FillColor = color
    data.Highlight.OutlineColor = color
    data.Highlight.Enabled = GenSettings.Highlight
    data.Label.TextColor3 = color
    data.Label.TextSize = GenSettings.TextSize

    local text = "Generator"

    if GenSettings.ShowProgress and progress then
        text = text .. " " .. progress .. "%"
    end

    if GenSettings.ShowDistance and myRoot then
        local distance = math.floor(
            (data.Root.Position - myRoot.Position).Magnitude
        )

        text = text .. "\n[" .. distance .. "m]"
    end

    data.Label.Text = text
end
--

local function scanGenESP()
    local character = LocalPlayer.Character
    local myRoot = character
        and character:FindFirstChild("HumanoidRootPart")

    local alive = {}

    for _, model in ipairs(findGenerators()) do
        local progress = getGeneratorProgress(model)
        GenSettings.Pending = GenSettings.Pending
            or setmetatable({}, {__mode = "k"})

        if progress and progress >= 100 then
            -- completado: avisar una vez y dejar de marcarlo
            if GenSettings.Pending[model] then
                GenSettings.Pending[model] = nil
                if GenSettings.Notify then
                    pcall(GenSettings.Notify)
                end
            end
        else
            if progress then
                GenSettings.Pending[model] = true
            end

            local data = ensureGenESP(model)

            if data then
                alive[model] = true
                updateGenESP(model, data, myRoot)
            end
        end
    end

    for model in pairs(GenObjects) do
        if not alive[model] or not model.Parent then
            removeGenESP(model)
        end
    end
end
--

local function setGenESP(value)
    GenESPEnabled = value

    if not value then
        clearGenESP()
        return
    end

    if GenESPRunning then
        return
    end

    GenESPRunning = true

    task.spawn(function()
        while GenESPEnabled do
            pcall(scanGenESP)
            task.wait(GenSettings.ScanRate)
        end

        GenESPRunning = false
        clearGenESP()
    end)
end
--

--==================================================
-- ESP ITEMS (BOTIQUINES / BLOXY COLAS)
--==================================================

local ItemESPRunning = false
local ItemObjects = {}

local ItemSettings = {
    Medkit = false,
    Cola = false,

    ShowDistance = true,
    Highlight = true,
    TextSize = 12,
    ScanRate = 1.5,

    MedkitColor = Color3.fromRGB(255, 90, 120),
    ColaColor = Color3.fromRGB(80, 200, 255),
}

local ItemLabels = {
    Medkit = "Medkit",
    Cola = "Bloxy Cola",
}

local function normalizeName(name)
    return (string.lower(name):gsub("[%s_%-]", ""))
end
--

-- devuelve "Medkit", "Cola" o nil
local function getItemKind(object)
    -- solo items reales (Tool/Model), no las Parts marcador de ItemLocations
    if not (object:IsA("Tool") or object:IsA("Model")) then
        return nil
    end

    local name = normalizeName(object.Name)

    if name == "medkit" then
        return "Medkit"
    end

    if name == "bloxycola" then
        return "Cola"
    end

    return nil
end
--

local function hasItemAncestor(object, stopAt)
    local parent = object.Parent

    while parent and parent ~= stopAt do
        if getItemKind(parent) then
            return true
        end

        parent = parent.Parent
    end

    return false
end
--

local function isInItemLocations(object, stopAt)
    local parent = object.Parent

    while parent and parent ~= stopAt do
        if string.lower(parent.Name) == "itemlocations" then
            return true
        end

        parent = parent.Parent
    end

    return false
end
--

local function findItems()
    local list = {}
    local map = Workspace:FindFirstChild("Map")
    local ingame = map and map:FindFirstChild("Ingame")

    -- sin carpeta Ingame = lobby, no se muestra nada
    if not ingame then
        return list
    end

    for _, object in ipairs(ingame:GetDescendants()) do
        local kind = getItemKind(object)

        if kind
            and not hasItemAncestor(object, ingame)
            and not isInItemLocations(object, ingame) then
            list[#list + 1] = {Object = object, Kind = kind}
        end
    end

    return list
end
--

local function getItemRoot(object)
    if object:IsA("BasePart") then
        return object
    end

    local itemRoot = object:FindFirstChild("ItemRoot")

    if itemRoot and itemRoot:IsA("BasePart") then
        return itemRoot
    end

    if object:IsA("Tool") then
        return object:FindFirstChild("Handle")
            or object:FindFirstChildWhichIsA("BasePart", true)
    end

    return object.PrimaryPart
        or object:FindFirstChildWhichIsA("BasePart", true)
end
--

local function removeItemESP(object)
    local data = ItemObjects[object]

    if data then
        pcall(function() data.Highlight:Destroy() end)
        pcall(function() data.Billboard:Destroy() end)
        ItemObjects[object] = nil
    end
end
--

local function clearItemESP()
    for object in pairs(ItemObjects) do
        removeItemESP(object)
    end
end
--

local function ensureItemESP(object, kind)
    local root = getItemRoot(object)

    if not root then
        return nil
    end

    local data = ItemObjects[object]

    if data and data.Root == root and data.Kind == kind then
        return data
    end

    if data then
        removeItemESP(object)
    end

    local color = kind == "Medkit"
        and ItemSettings.MedkitColor
        or ItemSettings.ColaColor

    local highlight = Instance.new("Highlight")
    highlight.Name = "ItemESPHighlight"
    highlight.FillColor = color
    highlight.FillTransparency = 0.6
    highlight.OutlineColor = color
    highlight.OutlineTransparency = 0
    highlight.DepthMode = Enum.HighlightDepthMode.AlwaysOnTop
    highlight.Adornee = object:IsA("Tool") and root or object
    highlight.Parent = root

    local billboard = Instance.new("BillboardGui")
    billboard.Name = "ItemESPLabel"
    billboard.Adornee = root
    billboard.AlwaysOnTop = true
    billboard.Size = UDim2.fromOffset(180, 44)
    billboard.StudsOffset = Vector3.new(0, 2, 0)
    billboard.MaxDistance = math.huge
    billboard.Parent = root

    local label = Instance.new("TextLabel")
    label.BackgroundTransparency = 1
    label.Size = UDim2.fromScale(1, 1)
    label.Font = Enum.Font.GothamBold
    label.TextSize = ItemSettings.TextSize
    label.TextColor3 = color
    label.TextStrokeTransparency = 0.4
    label.Text = ""
    label.Parent = billboard

    data = {
        Highlight = highlight,
        Label = label,
        Billboard = billboard,
        Root = root,
        Kind = kind,
    }

    ItemObjects[object] = data

    return data
end
--

local function updateItemESP(data, myRoot)
    local color = data.Kind == "Medkit"
        and ItemSettings.MedkitColor
        or ItemSettings.ColaColor

    data.Highlight.FillColor = color
    data.Highlight.OutlineColor = color
    data.Highlight.Enabled = ItemSettings.Highlight
    data.Label.TextColor3 = color
    data.Label.TextSize = ItemSettings.TextSize

    local text = ItemLabels[data.Kind]

    if ItemSettings.ShowDistance and myRoot then
        local distance = math.floor(
            (data.Root.Position - myRoot.Position).Magnitude
        )

        text = text .. "\n[" .. distance .. "m]"
    end

    data.Label.Text = text
end
--

local function scanItemESP()
    local character = LocalPlayer.Character
    local myRoot = character
        and character:FindFirstChild("HumanoidRootPart")

    local alive = {}

    for _, item in ipairs(findItems()) do
        if ItemSettings[item.Kind] then
            local data = ensureItemESP(item.Object, item.Kind)

            if data then
                alive[item.Object] = true
                updateItemESP(data, myRoot)
            end
        end
    end

    for object in pairs(ItemObjects) do
        if not alive[object] or not object.Parent then
            removeItemESP(object)
        end
    end
end
--

local function refreshItemESP()
    if ItemESPRunning then
        return
    end

    if not (ItemSettings.Medkit or ItemSettings.Cola) then
        clearItemESP()
        return
    end

    ItemESPRunning = true

    task.spawn(function()
        while ItemSettings.Medkit or ItemSettings.Cola do
            pcall(scanItemESP)
            task.wait(ItemSettings.ScanRate)
        end

        ItemESPRunning = false
        clearItemESP()
    end)
end
--

--==================================================
-- ESP PLANTAS DE AZURE + REGALOS (V3)
--==================================================

local EventESPRunning = false
local EventObjects = {}
local EventHolder = nil
local EventCache = {}
local EventForceScan = false
local EventScanning = false
local EventPending = 0
local EventLastPending = 0
local EventListener = nil
local EventRemoveListener = nil
local EventQueue = {}
local EventLastIngame = nil

-- SOLO plantas de Azure: Seeker Bulb y Stigmatize
local BasePlantKeywords = {}  -- sin plantas de Azure: la lista vacia nunca coincide
local BaseGiftKeywords = {"gift", "present", "regalo"}

-- nombres que NO son plantas de Azure (ej: LightBulb)
local PlantExclude = {"light", "lamp", "neon", "ceiling", "street"}

-- palabras fuertes: se usan para el radio automatico
local RangeKeywords = {
    "range", "radius", "aura", "zone", "area",
    "detect", "hitbox", "trigger", "reach", "distance",
}

local EventSettings = {
    Plants = false,
    Gifts = false,

    -- radio de respaldo si no se encuentra el real
    PlantRadius = 25,
    AutoRadius = true,
    RingThickness = 0.6,

    ShowDistance = true,
    Highlight = true,
    TextSize = 12,

    -- escaneo pesado cada X segundos (mas alto = menos lag)
    ScanRate = 30,
    -- minimo entre escaneos disparados por objetos nuevos
    MinRescan = 8,
    -- refresco liviano de textos y circulos
    UpdateRate = 0.15,
    -- filtro estricto: la planta debe tener prompt/hitbox/atributos
    StrictPlants = false,
    -- objetos revisados antes de ceder el hilo (evita tirones)
    ScanChunk = 250,

    -- partes a menos de X studs se consideran la misma planta
    ClusterDistance = 8,
    -- modelo mas ancho que esto = contenedor de varias plantas
    ContainerSize = 25,

    PlantColor = Color3.fromRGB(180, 80, 255),
    GiftColor = Color3.fromRGB(255, 215, 60),

    PlantKeywords = table.clone(BasePlantKeywords),
    GiftKeywords = table.clone(BaseGiftKeywords),
}

local EventLabels = {
    Plant = "Azure Plant",
    Gift = "Gift",
}

local function eventNameMatches(name, keywords)
    name = string.lower(name)

    for _, keyword in ipairs(keywords) do
        if string.find(name, keyword, 1, true) then
            return true
        end
    end

    return false
end
--

-- "any" = ignora los toggles
local function nameKind(name, any)
    if (any or EventSettings.Plants)
        and eventNameMatches(name, EventSettings.PlantKeywords)
        and not eventNameMatches(name, PlantExclude) then
        return "Plant"
    end

    if (any or EventSettings.Gifts)
        and eventNameMatches(name, EventSettings.GiftKeywords) then
        return "Gift"
    end

    return nil
end
--

local function getEventKind(object, any)
    if not (object:IsA("Model")
        or object:IsA("BasePart")
        or object:IsA("Tool")) then
        return nil
    end

    return nameKind(object.Name, any)
end
--

-- descarta jugadores / personajes
local function isIgnoredEventObject(object)
    local model = object:IsA("Model")
        and object
        or object:FindFirstAncestorWhichIsA("Model")

    while model do
        if model:FindFirstChildOfClass("Humanoid") then
            return true
        end

        model = model:FindFirstAncestorWhichIsA("Model")
    end

    return false
end
--

local function hasMatchingAncestor(object, kind, any)
    local parent = object.Parent

    while parent and parent ~= Workspace do
        if getEventKind(parent, any) == kind then
            return true
        end

        parent = parent.Parent
    end

    return false
end
--

-- solo se aceptan los objetos "de mas arriba"; luego se expanden
local function classifyEventObject(object, any)
    local kind = getEventKind(object, any)

    if not kind or isIgnoredEventObject(object) then
        return nil
    end

    if hasMatchingAncestor(object, kind, any) then
        return nil
    end

    return kind
end
--

-- regalos de partida: muchos se recogen con ProximityPrompt
-- revisa el texto del prompt y el nombre de sus padres cercanos
local function promptMatches(prompt, keywords)
    local text = prompt.ActionText .. " " .. prompt.ObjectText
        .. " " .. prompt.Name

    local parent = prompt.Parent

    for _ = 1, 4 do
        if not parent or parent == Workspace then
            break
        end

        text = text .. " " .. parent.Name
        parent = parent.Parent
    end

    return eventNameMatches(text, keywords)
end
--

local function getPromptTarget(prompt)
    local part = prompt.Parent

    if part and part:IsA("Attachment") then
        part = part.Parent
    end

    local model = prompt:FindFirstAncestorWhichIsA("Model")

    if model
        and not model:FindFirstChildOfClass("Humanoid")
        and #model:GetDescendants() <= 80 then
        return model
    end

    if part and part:IsA("BasePart") then
        return part
    end

    return nil
end
--

local function getEventRoot(object)
    if object:IsA("BasePart") then
        return object
    end

    if object:IsA("Tool") then
        return object:FindFirstChild("Handle")
            or object:FindFirstChildWhichIsA("BasePart", true)
    end

    return object.PrimaryPart
        or object:FindFirstChildWhichIsA("BasePart", true)
end
--

-- agrupa partes cercanas entre si (una planta = un grupo)
local function clusterParts(parts, distance)
    local clusters = {}

    for _, part in ipairs(parts) do
        local pos = part.Position
        local joined = nil
        local i = 1

        while i <= #clusters do
            local near = false

            for _, other in ipairs(clusters[i]) do
                if (other.Position - pos).Magnitude <= distance then
                    near = true
                    break
                end
            end

            if near then
                if joined then
                    for _, p in ipairs(clusters[i]) do
                        joined[#joined + 1] = p
                    end

                    table.remove(clusters, i)
                else
                    joined = clusters[i]
                    joined[#joined + 1] = part
                    i += 1
                end
            else
                i += 1
            end
        end

        if not joined then
            clusters[#clusters + 1] = {part}
        end
    end

    return clusters
end
--

local function clusterCenterPart(cluster)
    local sum = Vector3.zero

    for _, p in ipairs(cluster) do
        sum += p.Position
    end

    local center = sum / #cluster
    local best, bestDistance = cluster[1], math.huge

    for _, p in ipairs(cluster) do
        local d = (p.Position - center).Magnitude

        if d < bestDistance then
            best = p
            bestDistance = d
        end
    end

    return best
end
--

-- un objeto que coincide puede ser UNA planta o un contenedor de varias:
-- aqui se separan (asi salen las 3 plantas y no solo 1)
local function expandEventObject(object, kind, any, depth)
    depth = depth or 0

    if not object:IsA("Model") or depth > 3 then
        return {object}
    end

    local descendants = object:GetDescendants()

    if #descendants > 2000 then
        return {object}
    end

    local subModels = {}
    local parts = {}

    for _, d in ipairs(descendants) do
        if getEventKind(d, any) == kind then
            if d:IsA("Model") then
                subModels[#subModels + 1] = d
            elseif d:IsA("BasePart") then
                parts[#parts + 1] = d
            end
        end
    end

    -- 1) sub-modelos que coinciden: cada uno es una planta
    if #subModels > 0 then
        local result = {}

        for _, model in ipairs(subModels) do
            local nested = false

            for _, other in ipairs(subModels) do
                if other ~= model and model:IsDescendantOf(other) then
                    nested = true
                    break
                end
            end

            if not nested then
                for _, entry in ipairs(
                    expandEventObject(model, kind, any, depth + 1)
                ) do
                    result[#result + 1] = entry
                end
            end
        end

        if #result > 1 then
            return result
        end
    end

    -- 2) partes con nombre que estan separadas entre si
    if #parts > 1 then
        local clusters = clusterParts(parts, EventSettings.ClusterDistance)

        if #clusters > 1 then
            local result = {}

            for _, cluster in ipairs(clusters) do
                result[#result + 1] = clusterCenterPart(cluster)
            end

            return result
        end
    end

    -- 3) contenedor muy grande sin hijos con nombre: separa por cercania
    local ok, _, size = pcall(function()
        return object:GetBoundingBox()
    end)

    if ok and size
        and math.max(size.X, size.Z) > EventSettings.ContainerSize then
        local all = {}

        for _, d in ipairs(descendants) do
            if d:IsA("BasePart") then
                all[#all + 1] = d

                if #all >= 300 then
                    break
                end
            end
        end

        local clusters = clusterParts(all, EventSettings.ClusterDistance)

        if #clusters > 1 then
            local result = {}

            for _, cluster in ipairs(clusters) do
                result[#result + 1] = clusterCenterPart(cluster)
            end

            return result
        end
    end

    return {object}
end
--

local function readRadiusFrom(inst)
    for name, value in pairs(inst:GetAttributes()) do
        if type(value) == "number"
            and value >= 3
            and value <= 300
            and eventNameMatches(name, RangeKeywords) then
            return value, "attribute " .. inst.Name .. "." .. name
        end
    end

    return nil
end
--

-- radio real: atributo, valor o parte llamada range/radius/aura/zone...
local function getRealRadius(object, root)
    local chain = {object}

    if root and root ~= object then
        chain[#chain + 1] = root
    end

    local parent = object.Parent

    for _ = 1, 2 do
        if parent and parent ~= Workspace then
            chain[#chain + 1] = parent
            parent = parent.Parent
        end
    end

    for _, inst in ipairs(chain) do
        local r, source = readRadiusFrom(inst)

        if r then
            return r, source
        end
    end

    local checked = 0

    for _, d in ipairs(object:GetDescendants()) do
        checked += 1

        if checked > 300 then
            break
        end

        if (d:IsA("NumberValue") or d:IsA("IntValue"))
            and d.Value >= 3
            and d.Value <= 300
            and eventNameMatches(d.Name, RangeKeywords) then
            return d.Value, "value " .. d.Name
        end

        local r, source = readRadiusFrom(d)

        if r then
            return r, source
        end

        if d:IsA("BasePart")
            and eventNameMatches(d.Name, RangeKeywords) then
            return math.max(d.Size.X, d.Size.Z) / 2, "part " .. d.Name
        end
    end

    return nil
end
--

-- una planta real tiene logica: atributos, prompt, hitbox o sensor
local ComponentNames = {"hitbox", "sensor", "root", "range"}

local function hasPlantComponents(object)
    if next(object:GetAttributes()) ~= nil then
        return true
    end

    local checked = 0

    for _, d in ipairs(object:GetDescendants()) do
        checked += 1

        if checked > 200 then
            break
        end

        local className = d.ClassName

        if className == "ProximityPrompt"
            or className == "TouchTransmitter" then
            return true
        end

        if d:IsA("BasePart")
            and eventNameMatches(d.Name, ComponentNames) then
            return true
        end
    end

    return false
end
--

-- escaneo en trozos: cede el hilo cada ScanChunk objetos para no dar lag
-- any = true ignora los toggles
local function scanEventObjects(any, target)
    local list = {}
    local seen = {}
    local playersFolder = Workspace:FindFirstChild("Players")
    local camera = Workspace.CurrentCamera
    local count = 0

    local function add(object, kind)
        if not seen[object] then
            seen[object] = true
            list[#list + 1] = {Object = object, Kind = kind}
        end
    end

    local function addExpanded(object, kind)
        for _, entry in ipairs(expandEventObject(object, kind, any)) do
            add(entry, kind)
        end
    end

    local function consider(object)
        local className = object.ClassName

        if className == "ProximityPrompt" then
            if (any or EventSettings.Gifts)
                and promptMatches(object, EventSettings.GiftKeywords) then
                local target = getPromptTarget(object)

                if target then
                    add(target, "Gift")
                end
            end

            return
        end

        -- carpeta con nombre de planta/regalo: sus hijos cuentan
        if className == "Folder" then
            local folderKind = nameKind(object.Name, any)

            if folderKind then
                for _, child in ipairs(object:GetChildren()) do
                    if (child:IsA("Model")
                        or child:IsA("BasePart")
                        or child:IsA("Tool"))
                        and not isIgnoredEventObject(child) then
                        addExpanded(child, folderKind)
                    end
                end
            end

            return
        end

        local kind = classifyEventObject(object, any)

        if kind then
            addExpanded(object, kind)
        end
    end

    -- SOLO partida: Workspace.Map.Ingame (o el objeto nuevo indicado)
    local mapFolder = Workspace:FindFirstChild("Map")
    local ingame = mapFolder and mapFolder:FindFirstChild("Ingame")
    local base = target or ingame

    if base then
        pcall(consider, base)

        for _, object in ipairs(base:GetDescendants()) do
            count += 1

            if count % EventSettings.ScanChunk == 0 then
                task.wait()
            end

            if object.Parent then
                pcall(consider, object)
            end
        end
    end

    -- quita duplicados anidados (ej. prompt dentro de un modelo ya detectado)
    local final = {}

    for _, a in ipairs(list) do
        local nested = false

        for _, b in ipairs(list) do
            if a ~= b
                and a.Kind == b.Kind
                and a.Object:IsDescendantOf(b.Object) then
                nested = true
                break
            end
        end

        if not nested then
            final[#final + 1] = a
        end
    end

    -- quita duplicados en la misma posicion
    local unique = {}

    for _, item in ipairs(final) do
        local root = getEventRoot(item.Object)
        local duplicate = false

        if root then
            for _, other in ipairs(unique) do
                if other.Kind == item.Kind
                    and (other.Root.Position - root.Position).Magnitude < 2 then
                    duplicate = true
                    break
                end
            end

            if not duplicate
                and item.Kind == "Plant"
                and EventSettings.StrictPlants
                and not any
                and not hasPlantComponents(item.Object) then
                duplicate = true
            end

            if not duplicate then
                item.Root = root
                unique[#unique + 1] = item
            end
        end
    end

    return unique
end

local function getEventHolder()
    if EventHolder and EventHolder.Parent then
        return EventHolder
    end

    local folder = Instance.new("Folder")
    folder.Name = "BodyLockEventESP"

    local parented = pcall(function()
        folder.Parent = (gethui and gethui()) or game:GetService("CoreGui")
    end)

    if not parented or not folder.Parent then
        folder.Parent = LocalPlayer:WaitForChild("PlayerGui")
    end

    EventHolder = folder

    return folder
end
--

local function getGroundY(object, root)
    if object:IsA("Model") then
        local ok, cf, size = pcall(function()
            return object:GetBoundingBox()
        end)

        if ok and cf then
            return cf.Position.Y - size.Y / 2
        end
    end

    return root.Position.Y - root.Size.Y / 2
end
--

local function removeEventESP(object)
    local data = EventObjects[object]

    if data then
        pcall(function() data.Highlight:Destroy() end)
        pcall(function() data.Billboard:Destroy() end)

        if data.Ring then
            pcall(function() data.Ring:Destroy() end)
        end

        EventObjects[object] = nil
    end
end
--

local function clearEventESP()
    for object in pairs(EventObjects) do
        removeEventESP(object)
    end
end
--

local function getRingRadius(data)
    if EventSettings.AutoRadius and data.RealRadius then
        return data.RealRadius
    end

    return EventSettings.PlantRadius
end
--

local function ensureEventESP(object, kind)
    local root = getEventRoot(object)

    if not root then
        return nil
    end

    local data = EventObjects[object]

    if data and data.Root == root and data.Kind == kind then
        return data
    end

    if data then
        removeEventESP(object)
    end

    local holder = getEventHolder()

    local color = kind == "Plant"
        and EventSettings.PlantColor
        or EventSettings.GiftColor

    local highlight = Instance.new("Highlight")
    highlight.Name = "EventESPHighlight"
    highlight.FillColor = color
    highlight.FillTransparency = 0.6
    highlight.OutlineColor = color
    highlight.OutlineTransparency = 0
    highlight.DepthMode = Enum.HighlightDepthMode.AlwaysOnTop
    highlight.Adornee = object:IsA("Tool") and root or object
    highlight.Parent = holder

    local billboard = Instance.new("BillboardGui")
    billboard.Name = "EventESPLabel"
    billboard.Adornee = root
    billboard.AlwaysOnTop = true
    billboard.Size = UDim2.fromOffset(180, 44)
    billboard.StudsOffset = Vector3.new(0, 2.5, 0)
    billboard.MaxDistance = math.huge
    billboard.Parent = holder

    local label = Instance.new("TextLabel")
    label.BackgroundTransparency = 1
    label.Size = UDim2.fromScale(1, 1)
    label.Font = Enum.Font.GothamBold
    label.TextSize = EventSettings.TextSize
    label.TextColor3 = color
    label.TextStrokeTransparency = 0.4
    label.Text = ""
    label.Parent = billboard

    local ring = nil
    local realRadius, radiusSource = nil, nil

    if kind == "Plant" then
        realRadius, radiusSource = getRealRadius(object, root)

        ring = Instance.new("CylinderHandleAdornment")
        ring.Name = "AzureRange"
        ring.Adornee = root
        ring.AlwaysOnTop = true
        ring.ZIndex = 1
        ring.Height = 0.15
        ring.Color3 = color
        ring.Transparency = 0.2
        ring.InnerRadius = 0
        ring.Radius = realRadius or EventSettings.PlantRadius
        ring.Parent = holder
    end

    data = {
        Highlight = highlight,
        Billboard = billboard,
        Label = label,
        Ring = ring,
        Root = root,
        Kind = kind,
        Name = object.Name,
        RealRadius = realRadius,
        RadiusSource = radiusSource,
    }

    EventObjects[object] = data

    return data
end
--

local function updateEventESP(object, data, myRoot)
    local color = data.Kind == "Plant"
        and EventSettings.PlantColor
        or EventSettings.GiftColor

    data.Highlight.FillColor = color
    data.Highlight.OutlineColor = color
    data.Highlight.Enabled = EventSettings.Highlight
    data.Label.TextColor3 = color
    data.Label.TextSize = EventSettings.TextSize

    local text = EventLabels[data.Kind]

    if data.Kind == "Plant" then
        local radius = getRingRadius(data)
        local mode = (data.RealRadius and EventSettings.AutoRadius)
            and " (auto " or " (manual "

        text = data.Name .. mode
            .. tostring(math.floor(radius * 10 + 0.5) / 10) .. ")"
    end

    if EventSettings.ShowDistance and myRoot then
        local distance = math.floor(
            (data.Root.Position - myRoot.Position).Magnitude
        )

        text = text .. "\n[" .. distance .. "m]"
    end

    data.Label.Text = text

    local ring = data.Ring

    if ring then
        ring.Color3 = color

        local radius = getRingRadius(data)

        if ring.Radius ~= radius then
            ring.InnerRadius = 0
            ring.Radius = radius
        end

        local inner = math.max(radius - EventSettings.RingThickness, 0)

        if ring.InnerRadius ~= inner then
            ring.InnerRadius = inner
        end

        local root = data.Root
        local ground = Vector3.new(
            root.Position.X,
            getGroundY(object, root) + 0.1,
            root.Position.Z
        )

        ring.CFrame = root.CFrame:ToObjectSpace(CFrame.new(ground))
            * CFrame.Angles(math.rad(90), 0, 0)
    end
end
--

-- refresco liviano: usa el resultado guardado del ultimo escaneo
local function applyEventESP()
    local character = LocalPlayer.Character
    local myRoot = character
        and character:FindFirstChild("HumanoidRootPart")

    local alive = {}

    for _, item in ipairs(EventCache) do
        local object = item.Object
        local enabled = item.Kind == "Plant"
            and EventSettings.Plants
            or item.Kind == "Gift" and EventSettings.Gifts

        if enabled and object.Parent then
            local data = ensureEventESP(object, item.Kind)

            if data then
                alive[object] = true
                updateEventESP(object, data, myRoot)
            end
        end
    end

    for object in pairs(EventObjects) do
        if not alive[object] or not object.Parent then
            removeEventESP(object)
        end
    end
end
--

-- agrega al cache solo lo nuevo (sin repetir)
local function mergeEventResults(list)
    for _, item in ipairs(list) do
        local duplicate = false

        for _, other in ipairs(EventCache) do
            if other.Kind == item.Kind then
                if other.Object == item.Object
                    or item.Object:IsDescendantOf(other.Object)
                    or (other.Root and item.Root
                        and other.Root.Parent
                        and (other.Root.Position - item.Root.Position).Magnitude < 2) then
                    duplicate = true
                    break
                end
            end
        end

        if not duplicate then
            EventCache[#EventCache + 1] = item
        end
    end
end
--

-- procesa solo los objetos nuevos que aparecieron (sin escanear todo)
local function processEventQueue()
    if #EventQueue == 0 or os.clock() - EventLastPending < 0.3 then
        return
    end

    local queue = EventQueue
    EventQueue = {}

    local seen = {}

    for _, object in ipairs(queue) do
        if object.Parent and not seen[object] then
            seen[object] = true

            local ok, list = pcall(scanEventObjects, false, object)

            if ok and list then
                mergeEventResults(list)
            end
        end
    end
end
--

-- eventos: aparece = se evalua al instante | desaparece = se borra al instante
local function startEventListener()
    if EventListener then
        return
    end

    EventListener = Workspace.DescendantAdded:Connect(function(object)
        local interesting = false

        if object.ClassName == "ProximityPrompt" then
            interesting = EventSettings.Gifts
        else
            interesting = nameKind(object.Name, false) ~= nil
        end

        if interesting
            and EventLastIngame
            and object:IsDescendantOf(EventLastIngame) then
            EventQueue[#EventQueue + 1] = object
            EventLastPending = os.clock()
        end
    end)

    EventRemoveListener = Workspace.DescendantRemoving:Connect(function(object)
        for i = #EventCache, 1, -1 do
            local cached = EventCache[i].Object

            if cached == object or cached:IsDescendantOf(object) then
                table.remove(EventCache, i)
            end
        end

        for tracked in pairs(EventObjects) do
            if tracked == object or tracked:IsDescendantOf(object) then
                removeEventESP(tracked)
            end
        end
    end)
end
--

local function stopEventListener()
    if EventListener then
        EventListener:Disconnect()
        EventListener = nil
    end

    if EventRemoveListener then
        EventRemoveListener:Disconnect()
        EventRemoveListener = nil
    end

    EventQueue = {}
end
--

-- escaneo completo (inicio de ronda y respaldo): en su propio hilo
local function runEventScan()
    if EventScanning then
        return
    end

    EventScanning = true

    task.spawn(function()
        local ok, list = pcall(scanEventObjects, false)

        if ok and list
            and (EventSettings.Plants or EventSettings.Gifts) then
            EventCache = list
        end

        EventScanning = false
    end)
end
--

local function refreshEventESP()
    -- al cambiar un toggle se fuerza un escaneo nuevo
    EventForceScan = true

    if EventESPRunning then
        return
    end

    if not (EventSettings.Plants or EventSettings.Gifts) then
        clearEventESP()
        EventCache = {}
        return
    end

    EventESPRunning = true

    task.spawn(function()
        local lastScan = -math.huge

        startEventListener()

        while EventSettings.Plants or EventSettings.Gifts do
            local map = Workspace:FindFirstChild("Map")
            local ingame = map and map:FindFirstChild("Ingame")

            -- cambio lobby <-> partida
            if ingame ~= EventLastIngame then
                EventLastIngame = ingame
                EventForceScan = true
                EventQueue = {}

                if not ingame then
                    EventCache = {}
                    clearEventESP()
                end
            end

            -- en el lobby no se hace nada
            if ingame then
                local now = os.clock()

                if not EventScanning
                    and (EventForceScan
                        or now - lastScan >= EventSettings.ScanRate) then
                    EventForceScan = false
                    lastScan = now
                    runEventScan()
                end

                pcall(processEventQueue)
                pcall(applyEventESP)
            end

            task.wait(EventSettings.UpdateRate)
        end

        stopEventListener()
        EventESPRunning = false
        EventCache = {}
        clearEventESP()
    end)
end
--

-- palabras extra separadas por coma (ej: "vine, thorn")
local function setExtraKeywords(kind, text)
    local base = kind == "Plant" and BasePlantKeywords or BaseGiftKeywords
    local list = table.clone(base)

    for word in string.gmatch(string.lower(text or ""), "[^,]+") do
        word = string.match(word, "^%s*(.-)%s*$")

        if word ~= "" then
            list[#list + 1] = word
        end
    end

    if kind == "Plant" then
        EventSettings.PlantKeywords = list
    else
        EventSettings.GiftKeywords = list
    end

    EventForceScan = true
end
--

-- MEDIR: parate donde empieza el efecto y mide hasta la planta mas cercana
local function measurePlantRange()
    local character = LocalPlayer.Character
    local myRoot = character
        and character:FindFirstChild("HumanoidRootPart")

    if not myRoot then
        return nil
    end

    local best, bestDistance = nil, nil

    for _, item in ipairs(EventCache) do
        if item.Kind == "Plant" and item.Object.Parent then
            local root = getEventRoot(item.Object)

            if root then
                local distance = (flatVector(root.Position)
                    - flatVector(myRoot.Position)).Magnitude

                if not bestDistance or distance < bestDistance then
                    best = item
                    bestDistance = distance
                end
            end
        end
    end

    if not best then
        NotifyFn("No Azure plants detected.")
        return nil
    end

    bestDistance = math.floor(bestDistance * 10 + 0.5) / 10

    NotifyFn("Measured radius: " .. bestDistance .. " studs.")

    return bestDistance
end


--==================================================
-- ESTAMINA (MODULO SPRINTING DEL JUEGO)
--==================================================

local StaminaConn = nil
local SprintModule = nil
local SprintOriginals = nil

local StaminaSettings = {
    Custom = false,
    Infinite = false,

    Max = 100,
    Loss = 10,
    Gain = 20,
    Speed = 28,
}

local function getSprintModule()
    if SprintModule then
        return SprintModule
    end

    local ok, result = pcall(function()
        local module = game:GetService("ReplicatedStorage")
            .Systems.Character.Game.Sprinting

        return require(module)
    end)

    if ok and type(result) == "table" then
        SprintModule = result

        -- valores originales del juego, para poder restaurarlos
        SprintOriginals = {
            MaxStamina = result.MaxStamina,
            StaminaLoss = result.StaminaLoss,
            StaminaGain = result.StaminaGain,
            SprintSpeed = result.SprintSpeed,
            StaminaLossDisabled = result.StaminaLossDisabled,
        }

        return result
    end

    return nil
end
--

local function restoreSprintValues(keys)
    if not SprintModule or not SprintOriginals then
        return
    end

    for _, key in ipairs(keys) do
        SprintModule[key] = SprintOriginals[key]
    end
end
--

local function fireStaminaChanged(module)
    pcall(function()
        module.StaminaChanged:Fire()
    end)
end
--

local function staminaStep()
    local module = getSprintModule()

    if not module then
        return
    end

    if StaminaSettings.Custom then
        module.MaxStamina = StaminaSettings.Max
        module.StaminaLoss = StaminaSettings.Loss
        module.StaminaGain = StaminaSettings.Gain
        module.SprintSpeed = StaminaSettings.Speed
    end

    if StaminaSettings.Infinite then
        module.StaminaLossDisabled = true

        local max = module.MaxStamina

        if type(max) == "number" and module.Stamina ~= max then
            module.Stamina = max
            fireStaminaChanged(module)
        end
    end
end
--

local function refreshStamina()
    local needed = StaminaSettings.Custom or StaminaSettings.Infinite

    if needed and not StaminaConn then
        StaminaConn = RunService.Heartbeat:Connect(function()
            pcall(staminaStep)
        end)
    elseif not needed and StaminaConn then
        StaminaConn:Disconnect()
        StaminaConn = nil
    end
end
--

local function setCustomStamina(value)
    if value and not getSprintModule() then
        NotifyFn("Stamina module not found.")
    end

    StaminaSettings.Custom = value

    if not value then
        restoreSprintValues({
            "MaxStamina", "StaminaLoss", "StaminaGain", "SprintSpeed",
        })
    end

    refreshStamina()
end
--

local function setInfiniteStamina(value)
    if value and not getSprintModule() then
        NotifyFn("Stamina module not found.")
    end

    StaminaSettings.Infinite = value

    if not value then
        restoreSprintValues({"StaminaLossDisabled"})
    end

    refreshStamina()
end
--

local function fillStamina()
    local module = getSprintModule()

    if module and type(module.MaxStamina) == "number" then
        module.Stamina = module.MaxStamina
        fireStaminaChanged(module)
    end
end

--==================================================
-- OBSIDIAN UI
--==================================================

local repo = "https://raw.githubusercontent.com/deividcomsono/Obsidian/refs/heads/main/"

local success, Library = pcall(function()
    return loadstring(game:HttpGet(repo .. "Library.lua"))()
end)

if not success or not Library then
    warn("NIGHTFALL HUB: Could not load Obsidian.")
    return
end
--

--==================================================
-- NOTIFICACIONES PERSONALIZADAS
--==================================================

local TweenService = game:GetService("TweenService")

local NotifySettings = {
    Custom = true,
    Time = 4,
    Width = 320,
    Height = 72,
    BorderColor = Color3.fromRGB(0, 100, 255),
}

local NotifyHolder = nil
local NotifyOrder = 0

local function getNotifyHolder()
    if NotifyHolder and NotifyHolder.Parent then
        return NotifyHolder
    end

    local gui = Instance.new("ScreenGui")
    gui.Name = "BodyLockNotifications"
    gui.ResetOnSpawn = false
    gui.IgnoreGuiInset = true
    gui.DisplayOrder = 999
    gui.ZIndexBehavior = Enum.ZIndexBehavior.Sibling

    local parented = pcall(function()
        gui.Parent = (gethui and gethui()) or game:GetService("CoreGui")
    end)

    if not parented or not gui.Parent then
        gui.Parent = LocalPlayer:WaitForChild("PlayerGui")
    end

    local holder = Instance.new("Frame")
    holder.Name = "Holder"
    holder.BackgroundTransparency = 1
    holder.AnchorPoint = Vector2.new(1, 0)
    holder.Position = UDim2.new(1, -16, 0, 72)
    holder.Size = UDim2.fromOffset(NotifySettings.Width, 600)
    holder.Parent = gui

    local layout = Instance.new("UIListLayout")
    layout.Padding = UDim.new(0, 8)
    layout.SortOrder = Enum.SortOrder.LayoutOrder
    layout.HorizontalAlignment = Enum.HorizontalAlignment.Right
    layout.Parent = holder

    NotifyHolder = holder

    return holder
end
--

local function showCustomNotification(title, text)
    local holder = getNotifyHolder()
    local width = NotifySettings.Width
    local height = NotifySettings.Height

    NotifyOrder += 1

    local wrapper = Instance.new("Frame")
    wrapper.BackgroundTransparency = 1
    wrapper.Size = UDim2.fromOffset(width, height)
    wrapper.LayoutOrder = NotifyOrder
    wrapper.Parent = holder

    -- tarjeta negra con borde azul (empieza fuera de pantalla)
    local card = Instance.new("Frame")
    card.Size = UDim2.fromScale(1, 1)
    card.Position = UDim2.fromOffset(width + 40, 0)
    card.BackgroundColor3 = Color3.fromRGB(5, 5, 5)
    card.BorderSizePixel = 0
    card.Parent = wrapper

    local corner = Instance.new("UICorner")
    corner.CornerRadius = UDim.new(0, 20)
    corner.Parent = card

    local stroke = Instance.new("UIStroke")
    stroke.Thickness = 3
    stroke.Color = NotifySettings.BorderColor
    stroke.ApplyStrokeMode = Enum.ApplyStrokeMode.Border
    stroke.Parent = card

    -- circulo blanco con la campana
    local circleSize = math.floor(height * 0.66)

    local circle = Instance.new("Frame")
    circle.AnchorPoint = Vector2.new(0, 0.5)
    circle.Position = UDim2.new(0, 16, 0.5, 0)
    circle.Size = UDim2.fromOffset(circleSize, circleSize)
    circle.BackgroundColor3 = Color3.fromRGB(245, 245, 245)
    circle.BorderSizePixel = 0
    circle.Parent = card

    local circleCorner = Instance.new("UICorner")
    circleCorner.CornerRadius = UDim.new(1, 0)
    circleCorner.Parent = circle

    local iconOk, icon = pcall(function()
        return Library:GetIcon("bell")
    end)

    if iconOk and type(icon) == "table" and icon.Url then
        local image = Instance.new("ImageLabel")
        image.AnchorPoint = Vector2.new(0.5, 0.5)
        image.Position = UDim2.fromScale(0.5, 0.5)
        image.Size = UDim2.fromScale(0.58, 0.58)
        image.BackgroundTransparency = 1
        image.Image = icon.Url
        image.ImageRectOffset = icon.ImageRectOffset
        image.ImageRectSize = icon.ImageRectSize
        image.ImageColor3 = Color3.fromRGB(0, 0, 0)
        image.Parent = circle
    else
        local bell = Instance.new("TextLabel")
        bell.BackgroundTransparency = 1
        bell.Size = UDim2.fromScale(1, 1)
        bell.Font = Enum.Font.GothamBold
        bell.TextSize = 24
        bell.TextColor3 = Color3.fromRGB(0, 0, 0)
        bell.Text = "!"
        bell.Parent = circle
    end

    -- textos
    local textLeft = 16 + circleSize + 14

    local titleLabel = Instance.new("TextLabel")
    titleLabel.BackgroundTransparency = 1
    titleLabel.Position = UDim2.new(0, textLeft, 0, 10)
    titleLabel.Size = UDim2.new(1, -(textLeft + 14), 0, 20)
    titleLabel.Font = Enum.Font.GothamBold
    titleLabel.TextSize = 16
    titleLabel.TextColor3 = Color3.fromRGB(255, 255, 255)
    titleLabel.TextXAlignment = Enum.TextXAlignment.Left
    titleLabel.TextTruncate = Enum.TextTruncate.AtEnd
    titleLabel.Text = title
    titleLabel.Parent = card

    local bodyLabel = Instance.new("TextLabel")
    bodyLabel.BackgroundTransparency = 1
    bodyLabel.Position = UDim2.new(0, textLeft, 0, 32)
    bodyLabel.Size = UDim2.new(1, -(textLeft + 14), 1, -40)
    bodyLabel.Font = Enum.Font.Gotham
    bodyLabel.TextSize = 14
    bodyLabel.TextColor3 = Color3.fromRGB(200, 200, 200)
    bodyLabel.TextXAlignment = Enum.TextXAlignment.Left
    bodyLabel.TextYAlignment = Enum.TextYAlignment.Top
    bodyLabel.TextWrapped = true
    bodyLabel.Text = text
    bodyLabel.Parent = card

    -- entra desde la derecha, espera y sale
    TweenService:Create(
        card,
        TweenInfo.new(0.35, Enum.EasingStyle.Quint, Enum.EasingDirection.Out),
        {Position = UDim2.fromOffset(0, 0)}
    ):Play()

    task.delay(NotifySettings.Time, function()
        local out = TweenService:Create(
            card,
            TweenInfo.new(0.3, Enum.EasingStyle.Quint, Enum.EasingDirection.In),
            {Position = UDim2.fromOffset(width + 40, 0)}
        )

        out:Play()
        out.Completed:Wait()
        wrapper:Destroy()
    end)
end
--

NotifyFn = function(text, title)
    title = title or "NIGHTFALL HUB"
    text = tostring(text)

    if NotifySettings.Custom then
        local ok = pcall(showCustomNotification, title, text)

        if ok then
            return
        end
    end

    Library:Notify({
        Title = title,
        Description = text,
        Time = 4,
    })
end
--

-- datos del script (cambia aqui la version y el Discord)
local ScriptInfo = {
    Name = "NIGHTFALL HUB",
    Version = "0.3",
    Discord = "https://discord.gg/PMenzWWF6r",

    -- Bug fixes (en ingles). Se agregan SOLO cuando un bug ya esta arreglado.
    -- Ejemplo: "Fixed the camera drifting away from the character"
    BugFixes = {
        "Fixed Shedletsky Aimlock",
    },
}

-- fondo y color por defecto
Library.HubBackground = "rbxassetid://119080564480079"
Library.HubAccent = Color3.fromRGB(0, 110, 255)
Library.Scheme.AccentColor = Library.HubAccent
Library.Scheme.BackgroundImage = Library.HubBackground

local Window = Library:CreateWindow({
    BackgroundImage = Library.HubBackground,
    Title = ScriptInfo.Name,
    Footer = "v" .. ScriptInfo.Version .. " | Forsaken",
    ToggleKeybind = Enum.KeyCode.RightControl,
    Center = true,
    AutoShow = true,
    NotifySide = "Right",
})

--==================================================
-- PESTANA HOME
--==================================================

do
    local HomeTab = Window:AddTab("Home", "home")

    local AboutBox = HomeTab:AddLeftGroupbox(ScriptInfo.Name, "moon")

    AboutBox:AddLabel("Welcome to " .. ScriptInfo.Name .. ".", true)
    AboutBox:AddLabel("Version " .. ScriptInfo.Version .. " | Forsaken", true)
    AboutBox:AddLabel("Survivors, Killers, ESP and Stamina in a single menu.", true)

    local DiscordBox = HomeTab:AddRightGroupbox("Discord", "message-circle")

    DiscordBox:AddLabel(
        "Join our Discord for news, events and support.",
        true
    )
    DiscordBox:AddLabel(ScriptInfo.Discord, true)

    DiscordBox:AddButton({
        Text = "Copy Invite",

        Func = function()
            if setclipboard then
                pcall(setclipboard, ScriptInfo.Discord)
                NotifyFn("Discord invite copied.")
            else
                NotifyFn("Your executor can't copy. Copy the link manually.")
            end
        end,
    })
end

--==================================================
-- PESTANA UPDATES
--==================================================

do
    local UpdatesTab = Window:AddTab("Updates", "refresh-cw")

    local NewBox = UpdatesTab:AddLeftGroupbox("Version " .. ScriptInfo.Version, "sparkles")

    -- verde = agregado, rojo = quitado
    local GREEN = Color3.fromRGB(80, 255, 120)
    local RED = Color3.fromRGB(255, 80, 80)

    -- el color se aplica con RichText (la libreria no lo pisa al refrescar
    -- el tema) y ademas con TextColor3 como respaldo
    local function addLine(box, text, color)
        local label = box:AddLabel(text, true)
        local hex = string.format("#%02X%02X%02X",
            math.floor(color.R * 255 + 0.5),
            math.floor(color.G * 255 + 0.5),
            math.floor(color.B * 255 + 0.5))
        local rich = '<font color="' .. hex .. '">' .. text .. '</font>'

        local function paint()
            pcall(function()
                local textLabel = label.TextLabel
                textLabel.RichText = true
                textLabel.TextColor3 = color

                if label.SetText then
                    label:SetText(rich)
                else
                    textLabel.Text = rich
                end
            end)
        end

        paint()

        -- por si el tema se aplica despues de crear el menu
        task.delay(1.5, paint)
    end

    for _, line in ipairs({
        "ESP [Hallucinations] Noli",
        "ESP [Minions]",
        "ESP [Traps]",
        "ESP [Traps] John Doe",
        "ESP Colors",
        "Generator completed notification",
        "Session Panel",
        "Performance Mode (Coming soon)",
        "New background and colors",
        "Auto tab (Auto Raging Pace)",
        "Aimlock tab",
        "Chance item filter",
    }) do
        addLine(NewBox, "+ " .. line, GREEN)
    end

    local RemovedBox = UpdatesTab:AddRightGroupbox("Removed", "trash-2")

    for _, line in ipairs({
        "Auto Fried Chicken",
        "Auto Void Rush",
        "Auto Wall Grab",
    }) do
        addLine(RemovedBox, "- " .. line, RED)
    end

    local NextBox = UpdatesTab:AddRightGroupbox("Coming in v0.4", "clock")

    NextBox:AddLabel("Language switch: English, Spanish and more.", true)

    local FixBox = UpdatesTab:AddRightGroupbox("Bug Fixes", "wrench")

    if #ScriptInfo.BugFixes == 0 then
        FixBox:AddLabel("No bug fixes yet. Fixed bugs will be listed here.", true)
    else
        for _, fix in ipairs(ScriptInfo.BugFixes) do
            FixBox:AddLabel("- " .. fix, true)
        end
    end
end

--==================================================
-- PESTANA SURVIVORS (secciones plegables)
--==================================================

do
    local SurvivorsTab = Window:AddTab("Survivors", "users")

    -- cada survivor es un groupbox plegable de Obsidian (flecha en el titulo).
    -- se intenta dejarlo cerrado al iniciar con varios metodos posibles.
    local function createFoldBox(name, icon)
        local box = SurvivorsTab:AddLeftGroupbox(name, icon)

        return box, function()
            for _, method in ipairs({"SetCollapsed", "Collapse", "Fold", "Close"}) do
                if type(box[method]) == "function" then
                    local ok = pcall(function()
                        if method == "SetCollapsed" then
                            box[method](box, true)
                        else
                            box[method](box)
                        end
                    end)

                    if ok then
                        return
                    end
                end
            end
        end
    end
    --

    -- CHANCE
    local MainGroup, finishChance = createFoldBox("Chance", "user")


MainGroup:AddToggle("AutoOneShot", {
    Text = "Perfect Shot",
    Tooltip = "When you use One Shot, your body aims at the killer for the whole animation. You shoot, the script aims.",
    Default = false,

    Callback = function(Value)
        setAutoOneShot(Value)
    end,
})

MainGroup:AddToggle("LearnOneShot", {
    Text = "Skin Scanner",
    Tooltip = "Automatically learns the One Shot animation of each Chance skin when you use it. It is saved, so no need to paste IDs. Enabled by default.",
    Default = Config.LearnEnabled,

    Callback = function(Value)
        setLearn(Value)
    end,
})

MainGroup:AddSlider("OneShotMinLength", {
    Text = "One Shot Time [Min]",
    Tooltip = "Shorter animations (Coin Flip, Hat Fix) are ignored.",
    Default = Config.OneShotMinLength,
    Min = 0.2,
    Max = 3,
    Rounding = 2,

    Callback = function(Value)
        Config.OneShotMinLength = Value
    end,
})

MainGroup:AddSlider("OneShotMaxLength", {
    Text = "One Shot Time [Max]",
    Tooltip = "Longer animations (Hat Fix, Coin Flip) are ignored.",
    Default = Config.OneShotMaxLength,
    Min = 0.5,
    Max = 3,
    Rounding = 2,

    Callback = function(Value)
        Config.OneShotMaxLength = Value
    end,
})

pcall(function()
    Library:OnUnload(function()
        Config.LearnEnabled = false
        setAutoOneShot(false)
    end)
end)

MainGroup:AddSlider("BodyLockSpeed", {
    Text = "Aim Speed",
    Default = Config.BodyLockSpeed,
    Min = 10,
    Max = 100,
    Rounding = 0,

    Callback = function(Value)
        Config.BodyLockSpeed = Value
    end,
})

MainGroup:AddSlider("PredictionTime", {
    Text = "One Shot Lead (ms)",
    Default = math.floor(Config.PredictionTime * 1000),
    Min = 0,
    Max = 300,
    Rounding = 0,

    Callback = function(Value)
        Config.PredictionTime = Value / 1000
    end,
})

MainGroup:AddSlider("MaxRange", {
    Text = "One Shot Range",
    Default = Config.MaxRange,
    Min = 20,
    Max = 300,
    Rounding = 0,

    Callback = function(Value)
        Config.MaxRange = Value
    end,
})

MainGroup:AddSlider("FinalSnap", {
    Text = "Final Snap",
    Default = Config.FinalSnapTime,
    Min = 0.05,
    Max = 1.5,
    Rounding = 2,

    Callback = function(Value)
        Config.FinalSnapTime = Value
    end,
})

MainGroup:AddSlider("AccelFactor", {
    Text = "Turn Anticipation",
    Default = Config.AccelFactor,
    Min = 0,
    Max = 2,
    Rounding = 1,

    Callback = function(Value)
        Config.AccelFactor = Value
    end,
})

    finishChance()

    -- SHEDLETSKY
    local ShedGroup, finishShed = createFoldBox("Shedletsky", "sword")

    -- Slash Aimlock + Auto Slash (adaptado de NightfallHub_Shedletsky.lua)
    do
        local shedOk, shedErr = pcall(function()
        local Players = game:GetService("Players")
        local RunService = game:GetService("RunService")
        local UserInputService = game:GetService("UserInputService")
        local GuiService = game:GetService("GuiService")
        local Workspace = game:GetService("Workspace")

        local LocalPlayer = Players.LocalPlayer

        local ShedConfig = {
            MaxDistance = 40,
            AimHeight = 0.5,
            LockTime = 1.2,
            Distance = 10,
            PressGuard = 3,
            Debug = false,
        }

        local ShedState = {
            AimEnabled = false,
            AutoEnabled = false,
            Locked = false,
        }

        local BIND_NAME = "NightfallShedletskyLock"

        local function notify(text)
            NotifyFn(text, "SHEDLETSKY")
        end

        local function dbg(...)
            if ShedConfig.Debug then
                print("[NIGHTFALL SHEDLETSKY]", ...)
            end
        end

        --==================================================
        -- ESTADO Y KILLERS
        --==================================================

        -- en partida = estas vivo, dentro de los survivors y hay un killer en el mapa
        local function inRound()
            local character = LocalPlayer.Character
            local humanoid = character and character:FindFirstChildOfClass("Humanoid")
            if not humanoid or humanoid.Health <= 0 then return false end

            local playersFolder = Workspace:FindFirstChild("Players")
            local survivors = playersFolder and playersFolder:FindFirstChild("Survivors")
            local killers = playersFolder and playersFolder:FindFirstChild("Killers")
            if not survivors or not killers then return false end

            if not character:IsDescendantOf(survivors) then return false end

            return #killers:GetChildren() > 0
        end

        local function killersFolder()
            local playersFolder = Workspace:FindFirstChild("Players")
            return playersFolder and playersFolder:FindFirstChild("Killers")
        end

        -- el killer vivo mas cercano dentro de maxDistance, y su distancia
        local function nearestKiller(root, maxDistance)
            local folder = killersFolder()
            if not folder then return nil end

            local best, bestDistance = nil, maxDistance

            for _, killer in ipairs(folder:GetChildren()) do
                local killerRoot = killer:FindFirstChild("HumanoidRootPart")
                local humanoid = killer:FindFirstChildOfClass("Humanoid")

                if killerRoot and humanoid and humanoid.Health > 0 then
                    local distance = (killerRoot.Position - root.Position).Magnitude
                    if distance < bestDistance then
                        best, bestDistance = killer, distance
                    end
                end
            end

            return best, bestDistance
        end

        local function validTarget(model, root)
            if not model or not model.Parent then return false end

            local humanoid = model:FindFirstChildOfClass("Humanoid")
            local killerRoot = model:FindFirstChild("HumanoidRootPart")
            if not humanoid or humanoid.Health <= 0 or not killerRoot then return false end

            return (killerRoot.Position - root.Position).Magnitude <= ShedConfig.MaxDistance
        end

        --==================================================
        -- FIJAR: cuerpo + camara a la vez (cada frame, despues del script de camara del juego)
        --==================================================

        local currentTarget = nil
        local lockUntil = 0
        local setLocked

        local function step()
            -- se suelta solo cuando pasa el tiempo
            if os.clock() >= lockUntil then
                setLocked(false)
                return
            end

            local camera = Workspace.CurrentCamera
            local character = LocalPlayer.Character
            local humanoid = character and character:FindFirstChildOfClass("Humanoid")
            local root = character and character:FindFirstChild("HumanoidRootPart")

            if not camera or not humanoid or not root or humanoid.Health <= 0 then return end

            -- mantiene el mismo killer mientras siga siendo valido
            if not validTarget(currentTarget, root) then
                currentTarget = nearestKiller(root, ShedConfig.MaxDistance)
            end

            local targetRoot = currentTarget and currentTarget:FindFirstChild("HumanoidRootPart")
            if not targetRoot then
                humanoid.AutoRotate = true
                return
            end

            local targetPos = targetRoot.Position + Vector3.new(0, ShedConfig.AimHeight, 0)

            -- CUERPO: gira hacia el killer (solo horizontal)
            humanoid.AutoRotate = false
            local flat = Vector3.new(targetPos.X, root.Position.Y, targetPos.Z)
            if (flat - root.Position).Magnitude > 0.1 then
                root.CFrame = CFrame.lookAt(root.Position, flat)
            end

            -- CAMARA: se queda detras de tu personaje, mirando al killer
            local focus = camera.Focus.Position
            local distance = math.clamp((camera.CFrame.Position - focus).Magnitude, 4, 25)
            local toTarget = targetPos - focus

            if toTarget.Magnitude > 0.1 then
                local direction = toTarget.Unit
                local cameraPos = focus - direction * distance
                camera.CFrame = CFrame.lookAt(cameraPos, cameraPos + direction)
            end
        end

        setLocked = function(value)
            if ShedState.Locked == value then return end

            ShedState.Locked = value
            currentTarget = nil

            pcall(function() RunService:UnbindFromRenderStep(BIND_NAME) end)

            if value then
                RunService:BindToRenderStep(BIND_NAME, Enum.RenderPriority.Camera.Value + 1, step)
            else
                -- devuelve el giro normal del personaje
                local character = LocalPlayer.Character
                local humanoid = character and character:FindFirstChildOfClass("Humanoid")
                if humanoid then
                    humanoid.AutoRotate = true
                end
                dbg("lock finished")
            end
        end

        local lastTrigger = 0

        -- activa el lock (lo usan tanto el uso manual del Slash como el Auto Slash)
        local function triggerLock(reason, minGap)
            local now = os.clock()
            if now - lastTrigger < (minGap or 1) then return end
            lastTrigger = now

            lockUntil = now + ShedConfig.LockTime
            dbg("lock activated:", reason)

            if not ShedState.Locked then
                setLocked(true)
            end
        end

        --==================================================
        -- BOTON DE SLASH
        --==================================================

        local slashRaw, slashContainer = nil, nil
        local cooldownLabels = {}
        local lastFind, lastBuild = 0, 0
        local lastValue, lastChange = nil, 0

        -- palabras de OTRAS habilidades: para no subir hasta el panel de todas las habilidades
        local OTHER_ABILITIES = {"chicken", "punch", "block", "charge", "sprint", "tripmine", "clone"}

        local function matchesOther(item)
            local text = ""
            if item:IsA("TextLabel") or item:IsA("TextButton") then
                text = string.lower(item.Text)
            end
            local name = string.lower(item.Name)

            for _, word in ipairs(OTHER_ABILITIES) do
                if string.find(name, word, 1, true) or string.find(text, word, 1, true) then
                    return true
                end
            end
            return false
        end

        local function mentionsOther(object)
            if matchesOther(object) then return true end

            for _, d in ipairs(object:GetDescendants()) do
                if matchesOther(d) then
                    return true
                end
            end
            return false
        end

        -- busca el objeto "Slash" y sube a su contenedor (el boton completo)
        local function findSlashButton()
            local playerGui = LocalPlayer:FindFirstChildOfClass("PlayerGui")
            if not playerGui then return nil end

            local found, bestScore = nil, 0

            for _, d in ipairs(playerGui:GetDescendants()) do
                if d:IsA("GuiObject") then
                    local name = string.lower(d.Name)
                    local text = ""
                    if d:IsA("TextLabel") or d:IsA("TextButton") then
                        text = string.lower(d.Text)
                    end

                    local score = 0
                    if name == "slash" then
                        score = d:IsA("GuiButton") and 4 or 3
                    elseif text == "slash" then
                        score = 2
                    end

                    if score > bestScore then
                        found, bestScore = d, score
                    end
                end
            end

            if not found then return nil end

            local container = found
            while container.Parent and container.Parent:IsA("GuiObject") do
                if mentionsOther(container.Parent) then break end
                -- no subir a marcos grandes: si no, tocar cualquier parte cuenta como Slash
                local size = container.Parent.AbsoluteSize
                if size.X > 180 or size.Y > 180 then break end
                container = container.Parent
            end

            return found, container
        end

        -- el objeto que realmente se puede pulsar
        local function pressTarget()
            if not slashRaw then return nil end
            if slashRaw:IsA("GuiButton") then return slashRaw end

            local inside = slashRaw:FindFirstChildWhichIsA("GuiButton", true)
            if inside then return inside end

            if slashContainer then
                if slashContainer:IsA("GuiButton") then return slashContainer end
                local near = slashContainer:FindFirstChildWhichIsA("GuiButton", true)
                if near then return near end
            end

            return slashRaw
        end

        -- textos dentro del boton (ahi sale el numero del cooldown)
        local function buildCooldownLabels()
            cooldownLabels = {}
            lastBuild = os.clock()

            if not slashContainer then return end

            local function add(item)
                if (item:IsA("TextLabel") or item:IsA("TextButton")) and string.lower(item.Text) ~= "slash" then
                    cooldownLabels[#cooldownLabels + 1] = item
                end
            end

            add(slashContainer)
            for _, d in ipairs(slashContainer:GetDescendants()) do
                add(d)
            end

            dbg("texts inside Slash:", #cooldownLabels)
        end

        -- segundos de cooldown si hay uno visible (solo cuenta un numero, con "s" opcional)
        local function cooldownLeft()
            local now = os.clock()
            local value = nil

            for _, label in ipairs(cooldownLabels) do
                if label.Parent and label.Visible and label.TextTransparency < 1 then
                    local text = string.lower((string.gsub(label.Text, "%s", "")))
                    local n = tonumber(string.match(text, "^(%d+%.?%d*)s?$") or "")
                    if n and n > 0 and n <= 120 then
                        value = n
                        break
                    end
                end
            end

            if not value then
                lastValue = nil
                return nil
            end

            if value ~= lastValue then
                lastValue = value
                lastChange = now
            end

            -- un numero que no baja en 3 s no es un cooldown
            if now - lastChange > 3 then
                return nil
            end

            return value
        end

        local lastCooling = nil

        local function refreshSlash()
            lastFind = os.clock()

            local raw, container = findSlashButton()
            if raw and container ~= slashContainer then
                slashRaw, slashContainer = raw, container
                lastValue = nil
                lastCooling = nil
                buildCooldownLabels()
                dbg("Slash:", raw:GetFullName(), "| container:", container:GetFullName())
            end
        end

        -- tocaste o clicaste el boton de Slash (Roblox dice que objetos hay bajo el dedo)
        local function touchedSlash(position)
            if not slashContainer or not slashContainer.Parent then return false end

            local playerGui = LocalPlayer:FindFirstChildOfClass("PlayerGui")
            if not playerGui then return false end

            local inset = GuiService:GetGuiInset().Y

            -- la posicion del input puede venir con o sin el margen superior de Roblox
            for _, y in ipairs({position.Y, position.Y - inset}) do
                for _, object in ipairs(playerGui:GetGuiObjectsAtPosition(position.X, y)) do
                    if object == slashContainer or object:IsDescendantOf(slashContainer) then
                        return true
                    end
                end
            end

            return false
        end

        --==================================================
        -- PULSAR EL BOTON (senales de UI locales)
        --==================================================

        local function fireSignal(button, name)
            local fired = 0
            pcall(function()
                local signal = button[name]
                if getconnections then
                    for _, connection in ipairs(getconnections(signal)) do
                        pcall(connection.Fire, connection)
                        fired += 1
                    end
                elseif firesignal then
                    firesignal(signal)
                    fired += 1
                end
            end)
            return fired
        end

        local function pressButton(button)
            if fireSignal(button, "Activated") > 0 then return end
            if fireSignal(button, "MouseButton1Click") > 0 then return end
            if fireSignal(button, "MouseButton1Down") > 0 then
                fireSignal(button, "MouseButton1Up")
                return
            end

            -- respaldo: toque/clic simulado
            pcall(function()
                local vim = game:GetService("VirtualInputManager")
                local inset = GuiService:GetGuiInset()
                local pos = button.AbsolutePosition + button.AbsoluteSize / 2
                local x, y = pos.X, pos.Y + inset.Y

                if UserInputService.TouchEnabled then
                    vim:SendTouchEvent(1, 0, x, y)
                    vim:SendTouchEvent(1, 2, x, y)
                else
                    vim:SendMouseButtonEvent(x, y, 0, true, game, 0)
                    vim:SendMouseButtonEvent(x, y, 0, false, game, 0)
                end
            end)
        end

        --==================================================
        -- VIGILANCIA (una sola para las dos funciones)
        --==================================================

        local pollConn, inputConn = nil, nil

        -- ultima tecla de HABILIDAD (no de movimiento) que pulsaste; el respaldo
        -- por cooldown solo vale si justo antes pulsaste una tecla de habilidad
        local lastKeyPress = 0
        local MOVE_KEYS = {
            [Enum.KeyCode.W] = true, [Enum.KeyCode.A] = true,
            [Enum.KeyCode.S] = true, [Enum.KeyCode.D] = true,
            [Enum.KeyCode.Up] = true, [Enum.KeyCode.Down] = true,
            [Enum.KeyCode.Left] = true, [Enum.KeyCode.Right] = true,
            [Enum.KeyCode.Space] = true, [Enum.KeyCode.LeftShift] = true,
            [Enum.KeyCode.RightShift] = true, [Enum.KeyCode.LeftControl] = true,
            [Enum.KeyCode.Thumbstick1] = true, [Enum.KeyCode.Thumbstick2] = true,
        }
        local lastPress = 0
        local wasPlaying, roundStart = false, 0
        local warnedMissing = false

        local function poll()
            local now = os.clock()

            -- cuando empieza una partida nueva, se reinicia el aviso
            local playing = inRound()
            if playing and not wasPlaying then
                roundStart = now
                warnedMissing = false
            end
            wasPlaying = playing

            if (not slashRaw or not slashRaw.Parent) and now - lastFind > 1.5 then
                slashRaw, slashContainer = nil, nil
                refreshSlash()
            end

            -- el aviso solo sale si ya estas en partida, vivo, y llevas unos segundos sin que aparezca el boton
            if playing and not slashRaw and not warnedMissing and now - roundStart > 6 then
                warnedMissing = true
                notify("Slash button not found. Are you playing Shedletsky?")
            end

            if not slashRaw then return end

            if #cooldownLabels == 0 and now - lastBuild > 3 then
                buildCooldownLabels()
            end

            local left = cooldownLeft()
            local cooling = left ~= nil

            -- SLASH AIMLOCK: el cooldown acaba de aparecer = usaste el Slash (por ejemplo con teclado)
            if lastCooling == nil then
                lastCooling = cooling
            else
                if ShedState.AimEnabled and playing and cooling and not lastCooling and left >= 3
                and (now - lastKeyPress) <= 0.6 then
                    triggerLock("cooldown", 3)
                end
                lastCooling = cooling
            end

            -- AUTO SLASH: killer dentro de la distancia, Slash listo, en partida
            if ShedState.AutoEnabled and playing and not cooling and now - lastPress >= ShedConfig.PressGuard then
                local character = LocalPlayer.Character
                local root = character and character:FindFirstChild("HumanoidRootPart")

                if root then
                    local killer, distance = nearestKiller(root, ShedConfig.Distance)
                    local target = killer and pressTarget()

                    if target then
                        lastPress = now
                        dbg("AUTO SLASH ->", killer.Name, string.format("a %.1f studs", distance))

                        -- primero se fija al killer (aimlock automatico) y luego se pulsa el Slash
                        triggerLock("auto slash", 0)
                        task.spawn(function()
                            pcall(pressButton, target)
                        end)
                    end
                end
            end
        end

        local function onInput(input)
            if not ShedState.AimEnabled then return end

            local kind = input.UserInputType

            -- teclado / control: solo se anota la tecla (para el respaldo por cooldown)
            if kind == Enum.UserInputType.Keyboard or string.find(tostring(kind), "Gamepad", 1, true) then
                if not MOVE_KEYS[input.KeyCode] then
                    lastKeyPress = os.clock()
                end
                return
            end

            if kind ~= Enum.UserInputType.Touch and kind ~= Enum.UserInputType.MouseButton1 then return end

            local position = Vector2.new(input.Position.X, input.Position.Y)

            if ShedConfig.Debug then
                -- muestra que botones de habilidad hay bajo tu dedo (para ver si es el Slash)
                local playerGui = LocalPlayer:FindFirstChildOfClass("PlayerGui")
                if playerGui then
                    for _, object in ipairs(playerGui:GetGuiObjectsAtPosition(position.X, position.Y)) do
                        local path = object:GetFullName()
                        if string.find(string.lower(path), "ability", 1, true) then
                            dbg("touch on:", path)
                        end
                    end
                end
            end

            if touchedSlash(position) and not cooldownLeft() and inRound() then
                triggerLock("button", 1)
            end
        end

        -- la vigilancia corre mientras alguna de las dos funciones este activa
        local function refreshConnections()
            local wanted = ShedState.AimEnabled or ShedState.AutoEnabled

            if wanted and not pollConn then
                warnedMissing = false
                wasPlaying = false
                lastCooling = nil
                slashRaw, slashContainer = nil, nil
                refreshSlash()

                pollConn = RunService.Heartbeat:Connect(function()
                    pcall(poll)
                end)
                inputConn = UserInputService.InputBegan:Connect(function(input)
                    pcall(onInput, input)
                end)
            elseif not wanted and pollConn then
                pollConn:Disconnect()
                pollConn = nil

                if inputConn then
                    inputConn:Disconnect()
                    inputConn = nil
                end

                setLocked(false)
            end
        end

        --==================================================
        -- UI (todo dentro de una sola caja plegable)
        --==================================================

        ShedGroup:AddToggle("SlashAimlock", {
            Text = "Slash Aimlock",
            Tooltip = "Locks your body and camera on the nearest killer when YOU use Slash.",
            Default = false,
            Callback = function(Value)
                ShedState.AimEnabled = Value
                refreshConnections()
            end,
        })

        ShedGroup:AddSlider("SlashLockDistance", {
            Text = "Max distance",
            Default = ShedConfig.MaxDistance,
            Min = 10,
            Max = 100,
            Rounding = 0,
            Suffix = " studs",
            Callback = function(Value)
                ShedConfig.MaxDistance = Value
            end,
        })

        ShedGroup:AddSlider("SlashLockTime", {
            Text = "Lock time",
            Default = ShedConfig.LockTime,
            Min = 0.5,
            Max = 3,
            Rounding = 1,
            Suffix = " s",
            Callback = function(Value)
                ShedConfig.LockTime = Value
            end,
        })

        ShedGroup:AddToggle("AutoSlash", {
            Text = "Auto Slash",
            Tooltip = "Presses Slash automatically when a killer gets within the distance below. It also turns the aimlock on by itself.",
            Default = false,
            Callback = function(Value)
                ShedState.AutoEnabled = Value
                refreshConnections()
            end,
        })

        ShedGroup:AddSlider("AutoSlashDistance", {
            Text = "Distance",
            Default = ShedConfig.Distance,
            Min = 3,
            Max = 30,
            Rounding = 1,
            Suffix = " studs",
            Callback = function(Value)
                ShedConfig.Distance = Value
            end,
        })

        ShedGroup:AddToggle("ShedletskyDebug", {
            Text = "Debug",
            Tooltip = "Prints what the script detects and does to the console.",
            Default = false,
            Callback = function(Value)
                ShedConfig.Debug = Value
            end,
        })

        pcall(function()
            Library:OnUnload(function()
                ShedState.AimEnabled = false
                ShedState.AutoEnabled = false
                refreshConnections()
            end)
        end)
        end)

        if not shedOk then
            warn("SHEDLETSKY: " .. tostring(shedErr))
        end
    end

    finishShed()

end

--==================================================
-- PESTANA KILLERS (independiente del Body Lock de Chance)
-- Bloque propio: no comparte variables, funciones ni
-- estado con el resto del script.
--==================================================
local killersOk, killersErr = pcall(function()
local Players = game:GetService("Players")
local RunService = game:GetService("RunService")
local Workspace = game:GetService("Workspace")
local UserInputService = game:GetService("UserInputService")

local LocalPlayer = Players.LocalPlayer

local Settings = {
    Master = false,
    UseButton = true,
    ButtonSize = 60,
    ButtonColorOff = Color3.fromRGB(0, 100, 255),
    ButtonColorOn = Color3.fromRGB(80, 255, 120),
    CamDistance = 0,
    LockPosition = false,
    HoldToMove = 0.45,

    BodyLock = true,
    CamLock = true,
    OnlyIfKiller = true,

    MaxRange = 60,
    TargetMode = "Distance",
    AimPart = "Torso",
    OnScreenOnly = false,
    WallCheck = false,

    BodySpeed = 40,
    CamSpeed = 60,
    Prediction = 0.12,
    MaxLead = 10,

    -- compensacion de ping: suma al adelanto un % del ping actual
    PingComp = true,
    PingPercent = 50,
}

local CurrentTarget = nil
local LastTime = os.clock()
local ButtonOn = false
local CamLockDist = nil
local CamScripted = false
local FloatGui = nil
local FloatButton = nil
local FloatDragConn = nil
local FloatPosition = UDim2.new(1, -90, 0.5, -32)
local MIN_CAM_DIST = 6

local function notify(text)
    Library:Notify({Title = "KILLER LOCK", Description = text, Time = 3})
end

--==================================================
-- DETECCION
--==================================================

local function isInFolder(object, folderName)
    local current = object.Parent

    while current and current ~= Workspace do
        if string.lower(current.Name) == folderName then
            return true
        end

        current = current.Parent
    end

    return false
end
--

local function amIKiller()
    local character = LocalPlayer.Character

    return character ~= nil and isInFolder(character, "killers")
end
--

local function getSurvivors()
    local list = {}
    local playersFolder = Workspace:FindFirstChild("Players")
    local survivors = playersFolder
        and playersFolder:FindFirstChild("Survivors")

    if survivors then
        for _, model in ipairs(survivors:GetChildren()) do
            if model:IsA("Model") then
                list[#list + 1] = model
            end
        end
    end

    return list
end
--

local function getAimPart(model)
    if Settings.AimPart == "Head" then
        return model:FindFirstChild("Head")
            or model:FindFirstChild("HumanoidRootPart")
    end

    return model:FindFirstChild("HumanoidRootPart")
end
--

local RayParams = RaycastParams.new()
RayParams.FilterType = Enum.RaycastFilterType.Exclude

-- arma la lista de cosas que los rayos deben ignorar (sin nils)
local function buildIgnoreList(camera)
    local ignore = {}

    if camera then
        ignore[#ignore + 1] = camera
    end

    if LocalPlayer.Character then
        ignore[#ignore + 1] = LocalPlayer.Character
    end

    local playersFolder = Workspace:FindFirstChild("Players")

    if playersFolder then
        ignore[#ignore + 1] = playersFolder
    end

    return ignore
end
--

local function isBlocked(camera, part)
    RayParams.FilterDescendantsInstances = buildIgnoreList(camera)

    local origin = camera.CFrame.Position

    return Workspace:Raycast(origin, part.Position - origin, RayParams) ~= nil
end
--

--==================================================
-- OBJETIVO
--==================================================

local function pickTarget(myRoot, camera)
    local best = nil
    local bestScore = math.huge
    local viewport = camera.ViewportSize
    local center = Vector2.new(viewport.X / 2, viewport.Y / 2)

    for _, model in ipairs(getSurvivors()) do
        local part = getAimPart(model)
        local humanoid = model:FindFirstChildOfClass("Humanoid")

        if part and model ~= LocalPlayer.Character
            and (not humanoid or humanoid.Health > 0) then
            local distance = (part.Position - myRoot.Position).Magnitude

            if distance <= Settings.MaxRange then
                local point, onScreen = camera:WorldToViewportPoint(part.Position)
                local valid = true

                if Settings.OnScreenOnly and not onScreen then
                    valid = false
                end

                if valid and Settings.WallCheck and isBlocked(camera, part) then
                    valid = false
                end

                if valid then
                    local score = distance

                    if Settings.TargetMode == "Crosshair" then
                        if not onScreen then
                            score = math.huge
                        else
                            score = (Vector2.new(point.X, point.Y) - center).Magnitude
                        end
                    end

                    if score < bestScore then
                        bestScore = score
                        best = part
                    end
                end
            end
        end
    end

    return best
end
--

local Stats = game:GetService("Stats")
local PingSeconds = 0
local PingTime = 0
local Tracker = setmetatable({}, {__mode = "k"})

-- ping suavizado (se mide cada 0.5 s)
local function updatePing()
    local now = os.clock()

    if now - PingTime < 0.5 then
        return
    end

    PingTime = now

    local ok, value = pcall(function()
        return Stats.Network.ServerStatsItem["Data Ping"]:GetValue()
    end)

    if ok and type(value) == "number" then
        local seconds = value / 1000

        if PingSeconds == 0 then
            PingSeconds = seconds
        else
            PingSeconds = PingSeconds + (seconds - PingSeconds) * 0.3
        end
    end
end
--

local function predictPosition(part, myRoot)
    updatePing()

    local root = part.Parent
        and part.Parent:FindFirstChild("HumanoidRootPart")
        or part

    local now = os.clock()
    local info = Tracker[root]

    if not info then
        info = {Position = root.Position, Time = now, Velocity = Vector3.zero}
        Tracker[root] = info
    else
        local delta = now - info.Time

        if delta >= 0.02 then
            local moved = root.Position - info.Position
            local derived = Vector3.zero

            if delta <= 0.5 and moved.Magnitude < 30 then
                derived = Vector3.new(moved.X, 0, moved.Z) / delta
            end

            info.Velocity = info.Velocity:Lerp(derived, 0.5)
            info.Position = root.Position
            info.Time = now
        end
    end

    -- velocidad real; si el juego no la replica, usa la calculada
    local velocity = Vector3.new(
        root.AssemblyLinearVelocity.X, 0, root.AssemblyLinearVelocity.Z
    )

    if velocity.Magnitude < 2 then
        velocity = info.Velocity
    end

    -- intencion: hacia donde empuja el control
    local humanoid = part.Parent
        and part.Parent:FindFirstChildOfClass("Humanoid")

    if humanoid and humanoid.MoveDirection.Magnitude > 0.1 then
        local move = Vector3.new(
            humanoid.MoveDirection.X, 0, humanoid.MoveDirection.Z
        )

        velocity = velocity:Lerp(
            move.Unit * math.max(humanoid.WalkSpeed, velocity.Magnitude),
            0.5
        )
    end

    -- adelanto = base + parte del ping
    local lead = Settings.Prediction

    if Settings.PingComp then
        lead = lead + PingSeconds * (Settings.PingPercent / 100)
    end

    lead = math.min(lead, 0.6)

    local offset = velocity * lead
    local maxOffset = math.min(
        Settings.MaxLead,
        (part.Position - myRoot.Position).Magnitude * 0.5
    )

    if offset.Magnitude > maxOffset then
        offset = offset.Unit * maxOffset
    end

    return part.Position + offset
end
--

-- el objetivo se mantiene hasta que muera, salga del rango o lo sueltes
local function isTargetValid(part, myRoot)
    if not part or not part.Parent or not part:IsDescendantOf(Workspace) then
        return false
    end

    local model = part:FindFirstAncestorOfClass("Model")

    if not model or not isInFolder(model, "survivors") then
        return false
    end

    local humanoid = model:FindFirstChildOfClass("Humanoid")

    if humanoid and humanoid.Health <= 0 then
        return false
    end

    return (part.Position - myRoot.Position).Magnitude
        <= Settings.MaxRange * 1.2
end

--==================================================
-- CAMLOCK (pivote fijo + camara Scriptable)
--==================================================

local CamRayParams = RaycastParams.new()
CamRayParams.FilterType = Enum.RaycastFilterType.Exclude

local function releaseCamera()
    if CamScripted then
        CamScripted = false

        local camera = Workspace.CurrentCamera

        if camera then
            camera.CameraType = Enum.CameraType.Custom
        end
    end
end
--

local function applyCamLock(camera, root, aimPos, dt)
    -- pivote FIJO en tu personaje (ya no usa camera.Focus)
    local pivot = root.Position + Vector3.new(0, 2, 0)

    if not CamLockDist then
        local d = (camera.CFrame.Position - pivot).Magnitude

        -- si estabas en primera persona usa una distancia normal
        CamLockDist = d < MIN_CAM_DIST and 12 or math.clamp(d, MIN_CAM_DIST, 40)
    end

    local dist = Settings.CamDistance > 0
        and math.max(Settings.CamDistance, MIN_CAM_DIST)
        or CamLockDist

    local dir = aimPos - pivot
    local horizontal = Vector3.new(dir.X, 0, dir.Z)

    if horizontal.Magnitude < 0.1 then
        return
    end

    -- limita la inclinacion para que no se meta al piso
    local maxY = horizontal.Magnitude * math.tan(math.rad(35))
    dir = Vector3.new(dir.X, math.clamp(dir.Y, -maxY, maxY), dir.Z)

    if not CamScripted then
        CamScripted = true
        camera.CameraType = Enum.CameraType.Scriptable
    end

    local goal = CFrame.lookAt(Vector3.zero, dir)
    local alpha = Settings.CamSpeed >= 100
        and 1
        or (1 - math.exp(-Settings.CamSpeed * dt))

    local rotation = camera.CFrame.Rotation:Lerp(goal, alpha)
    local look = rotation.LookVector
    local useDist = dist

    -- pared detras: acerca la camara, pero nunca menos de MIN_CAM_DIST
    CamRayParams.FilterDescendantsInstances = buildIgnoreList(nil)

    local hit = Workspace:Raycast(pivot, -look * dist, CamRayParams)

    if hit then
        useDist = math.max((hit.Position - pivot).Magnitude - 0.3, MIN_CAM_DIST)
    end

    camera.CFrame = CFrame.new(pivot - look * useDist) * rotation
end
--

local function lockStep()
    local now = os.clock()
    local dt = math.clamp(now - LastTime, 0, 0.1)
    LastTime = now

    local camera = Workspace.CurrentCamera
    local character = LocalPlayer.Character
    local root = character and character:FindFirstChild("HumanoidRootPart")
    local humanoid = character and character:FindFirstChildOfClass("Humanoid")

    if not camera or not root or not humanoid or humanoid.Health <= 0 then
        releaseCamera()
        return
    end

    if Settings.OnlyIfKiller and not amIKiller() then
        humanoid.AutoRotate = true
        releaseCamera()
        return
    end

    local part = CurrentTarget

    if not isTargetValid(part, root) then
        part = pickTarget(root, camera)
        CurrentTarget = part
    end

    if not part then
        humanoid.AutoRotate = true
        releaseCamera()
        CamLockDist = nil
        return
    end

    local aimPos = predictPosition(part, root)

    if Settings.CamLock then
        applyCamLock(camera, root, aimPos, dt)
    else
        releaseCamera()
    end

    if Settings.BodyLock then
        local flat = Vector3.new(aimPos.X, root.Position.Y, aimPos.Z)

        if (flat - root.Position).Magnitude >= 0.5 then
            humanoid.AutoRotate = false

            local goal = CFrame.lookAt(root.Position, flat)
            local alpha = Settings.BodySpeed >= 100
                and 1
                or (1 - math.exp(-Settings.BodySpeed * dt))

            root.CFrame = root.CFrame:Lerp(goal, alpha)
        end
    else
        humanoid.AutoRotate = true
    end
end
--

local Running = false

local function refresh()
    local needed = Settings.Master
        and (Settings.BodyLock or Settings.CamLock)
        and (not Settings.UseButton or ButtonOn)

    if needed and not Running then
        Running = true
        CamLockDist = nil

        pcall(function()
            RunService:UnbindFromRenderStep("KillerLockTest")
        end)

        RunService:BindToRenderStep(
            "KillerLockTest",
            Enum.RenderPriority.Camera.Value + 1,
            lockStep
        )
    elseif not needed and Running then
        Running = false

        pcall(function()
            RunService:UnbindFromRenderStep("KillerLockTest")
        end)

        local character = LocalPlayer.Character
        local humanoid = character
            and character:FindFirstChildOfClass("Humanoid")

        if humanoid then
            humanoid.AutoRotate = true
        end

        releaseCamera()
        CurrentTarget = nil
        CamLockDist = nil
    end
end
--

--==================================================
-- BOTON FLOTANTE
--==================================================

local function updateButtonLook()
    if not FloatButton then
        return
    end

    local size = Settings.ButtonSize

    FloatButton.Size = UDim2.fromOffset(size, size)
    FloatButton.TextSize = math.clamp(math.floor(size * 0.22), 12, 40)

    local stroke = FloatButton:FindFirstChildOfClass("UIStroke")
    local label = FloatButton:FindFirstChild("State")

    if stroke then
        stroke.Thickness = math.clamp(math.floor(size / 20), 2, 8)
    end

    if label then
        label.TextSize = math.clamp(math.floor(size * 0.2), 12, 34)
        label.Size = UDim2.new(1.6, 0, 0, math.clamp(math.floor(size * 0.28), 16, 44))
    end

    if ButtonOn then
        -- relleno oscuro y texto con el color elegido (antes siempre verde)
        FloatButton.BackgroundColor3 = Settings.ButtonColorOn:Lerp(Color3.new(0, 0, 0), 0.65)

        if stroke then
            stroke.Color = Settings.ButtonColorOn
        end

        if label then
            label.Text = "Aimlock On"
            label.TextColor3 = Settings.ButtonColorOn
        end
    else
        FloatButton.BackgroundColor3 = Color3.fromRGB(10, 10, 10)

        if stroke then
            stroke.Color = Settings.ButtonColorOff
        end

        if label then
            label.Text = "Aimlock Off"
            label.TextColor3 = Color3.fromRGB(255, 90, 90)
        end
    end
end
--

local function setButtonOn(value)
    ButtonOn = value
    CurrentTarget = nil
    CamLockDist = nil
    updateButtonLook()
    refresh()
end
--

local function destroyButton()
    if FloatDragConn then
        FloatDragConn:Disconnect()
        FloatDragConn = nil
    end

    if FloatGui then
        FloatGui:Destroy()
        FloatGui = nil
        FloatButton = nil
    end
end
--

local function createButton()
    if FloatGui then
        return
    end

    local gui = Instance.new("ScreenGui")
    gui.Name = "KillerLockButton"
    gui.ResetOnSpawn = false
    gui.IgnoreGuiInset = true
    gui.DisplayOrder = 998

    local parented = pcall(function()
        gui.Parent = (gethui and gethui()) or game:GetService("CoreGui")
    end)

    if not parented or not gui.Parent then
        gui.Parent = LocalPlayer:WaitForChild("PlayerGui")
    end

    local button = Instance.new("TextButton")
    button.Name = "LockButton"
    button.Size = UDim2.fromOffset(Settings.ButtonSize, Settings.ButtonSize)
    button.Position = FloatPosition
    button.AutoButtonColor = false
    button.BorderSizePixel = 0
    button.Font = Enum.Font.GothamBold
    button.TextColor3 = Color3.fromRGB(255, 255, 255)
    button.Text = "LOCK"
    button.Parent = gui

    local corner = Instance.new("UICorner")
    corner.CornerRadius = UDim.new(1, 0)
    corner.Parent = button

    local stroke = Instance.new("UIStroke")
    stroke.Thickness = 5
    stroke.ApplyStrokeMode = Enum.ApplyStrokeMode.Border
    stroke.Parent = button

    local state = Instance.new("TextLabel")
    state.Name = "State"
    state.AnchorPoint = Vector2.new(0.5, 0)
    state.Position = UDim2.new(0.5, 0, 1, 2)
    state.BackgroundTransparency = 1
    state.Font = Enum.Font.GothamBold
    state.TextStrokeTransparency = 0
    state.TextStrokeColor3 = Color3.fromRGB(0, 0, 0)
    state.ZIndex = 3
    state.Parent = button

    FloatGui = gui
    FloatButton = button
    updateButtonLook()

    -- toque corto = activar/desactivar
    -- mantener presionado y arrastrar = mover
    local activeInput = nil
    local dragging = false
    local cancelled = false
    local holdId = 0
    local dragStart = nil
    local startPos = nil

    button.InputBegan:Connect(function(input)
        if activeInput then
            return
        end

        if input.UserInputType ~= Enum.UserInputType.Touch
            and input.UserInputType ~= Enum.UserInputType.MouseButton1 then
            return
        end

        activeInput = input
        dragging = false
        cancelled = false
        dragStart = input.Position
        startPos = button.Position
        holdId += 1

        local id = holdId

        task.delay(Settings.HoldToMove, function()
            if activeInput == input and holdId == id
                and not cancelled and not Settings.LockPosition then
                dragging = true
                dragStart = input.Position
                startPos = button.Position
                button.BackgroundTransparency = 0.45
            end
        end)

        input.Changed:Connect(function()
            if input.UserInputState ~= Enum.UserInputState.End then
                return
            end

            if activeInput ~= input then
                return
            end

            local wasDragging = dragging

            activeInput = nil
            dragging = false
            holdId += 1
            button.BackgroundTransparency = 0

            if wasDragging then
                FloatPosition = button.Position
            elseif not cancelled then
                setButtonOn(not ButtonOn)
            end
        end)
    end)

    FloatDragConn = UserInputService.InputChanged:Connect(function(input)
        if not activeInput then
            return
        end

        local isSameTouch = input == activeInput
        local isMouse = activeInput.UserInputType == Enum.UserInputType.MouseButton1
            and input.UserInputType == Enum.UserInputType.MouseMovement

        if not (isSameTouch or isMouse) then
            return
        end

        local delta = input.Position - dragStart

        if dragging then
            button.Position = UDim2.new(
                startPos.X.Scale,
                startPos.X.Offset + delta.X,
                startPos.Y.Scale,
                startPos.Y.Offset + delta.Y
            )
        elseif delta.Magnitude > 20 then
            cancelled = true
        end
    end)
end
--

local function setMaster(value)
    Settings.Master = value

    if value and Settings.UseButton then
        createButton()
    else
        destroyButton()
        ButtonOn = false
    end

    CurrentTarget = nil
    refresh()
end
--

--==================================================
-- UI: PESTANA "Aimlock"
--==================================================

-- PESTANA "Auto": opciones automaticas
;(function()
    Library.HubAutoTab = Window:AddTab("Auto", "bot")
end)()

local Tab = Window:AddTab("Aimlock", "crosshair")
local Main = Tab:AddLeftGroupbox("Lock")
local Target = Tab:AddRightGroupbox("Targeting")

Main:AddToggle("KL_Master", {
    Text = "Killer Aimlock",
    Tooltip = "Turning it on shows the floating button. Turning the button off does NOT turn this switch off.",
    Default = false,
    Callback = function(Value)
        setMaster(Value)
    end,
})

Main:AddToggle("KL_UseButton", {
    Text = "Aimlock Button",
    Tooltip = "Off: the lock runs whenever Killer Lock is on.",
    Default = true,
    Callback = function(Value)
        Settings.UseButton = Value
        setMaster(Settings.Master)
    end,
})

Main:AddToggle("KL_BodyLock", {
    Text = "Aimlock [Body]",
    Tooltip = "Turns your body toward the survivor.",
    Default = true,
    Callback = function(Value)
        Settings.BodyLock = Value
        refresh()
    end,
})

Main:AddToggle("KL_CamLock", {
    Text = "Aimlock [Camera]",
    Tooltip = "Aims your camera at the survivor.",
    Default = true,
    Callback = function(Value)
        Settings.CamLock = Value
        refresh()
    end,
})

Main:AddSlider("KL_ButtonSize", {
    Text = "Button Size",
    Default = Settings.ButtonSize,
    Min = 40,
    Max = 300,
    Rounding = 0,
    Callback = function(Value)
        Settings.ButtonSize = Value
        updateButtonLook()
    end,
})

pcall(function()
    Main:AddLabel("Button Color [Off]"):AddColorPicker("KL_ButtonColorOff", {
        Default = Settings.ButtonColorOff,
        Title = "Button Color [Off]",

        Callback = function(Value)
            Settings.ButtonColorOff = Value
            updateButtonLook()
        end,
    })
end)

pcall(function()
    Main:AddLabel("Button Color [On]"):AddColorPicker("KL_ButtonColorOn", {
        Default = Settings.ButtonColorOn,
        Title = "Button Color [On]",

        Callback = function(Value)
            Settings.ButtonColorOn = Value
            updateButtonLook()
        end,
    })
end)

Main:AddToggle("KL_OnlyIfKiller", {
    Text = "Killer Only",
    Default = true,
    Callback = function(Value)
        Settings.OnlyIfKiller = Value
    end,
})

Main:AddSlider("KL_BodySpeed", {
    Text = "Body Speed",
    Default = Settings.BodySpeed,
    Min = 10,
    Max = 100,
    Rounding = 0,
    Callback = function(Value)
        Settings.BodySpeed = Value
    end,
})

Main:AddSlider("KL_CamSpeed", {
    Text = "Camera Speed",
    Default = Settings.CamSpeed,
    Min = 5,
    Max = 100,
    Rounding = 0,
    Callback = function(Value)
        Settings.CamSpeed = Value
    end,
})

Main:AddSlider("KL_CamDistance", {
    Text = "Camera Distance",
    Default = 0,
    Min = 0,
    Max = 80,
    Rounding = 0,
    Callback = function(Value)
        Settings.CamDistance = Value
    end,
})

Main:AddSlider("KL_Prediction", {
    Text = "Base Prediction (ms)",
    Default = math.floor(Settings.Prediction * 1000),
    Min = 0,
    Max = 300,
    Rounding = 0,
    Callback = function(Value)
        Settings.Prediction = Value / 1000
    end,
})

Main:AddToggle("KL_PingComp", {
    Text = "Ping Fix",
    Tooltip = "Adds a percentage of your current ping to the lead.",
    Default = true,
    Callback = function(Value)
        Settings.PingComp = Value
    end,
})

Main:AddSlider("KL_PingPercent", {
    Text = "Ping Fix [%]",
    Default = Settings.PingPercent,
    Min = 0,
    Max = 200,
    Rounding = 0,
    Callback = function(Value)
        Settings.PingPercent = Value
    end,
})

Target:AddSlider("KL_MaxRange", {
    Text = "Max Range (studs)",
    Default = Settings.MaxRange,
    Min = 10,
    Max = 300,
    Rounding = 0,
    Callback = function(Value)
        Settings.MaxRange = Value
    end,
})

Target:AddDropdown("KL_TargetMode", {
    Text = "Target Mode",
    Values = {"Distance", "Crosshair"},
    Default = 1,
    Callback = function(Value)
        Settings.TargetMode = Value
    end,
})

Target:AddDropdown("KL_AimPart", {
    Text = "Aimlock Part",
    Values = {"Torso", "Head"},
    Default = 1,
    Callback = function(Value)
        Settings.AimPart = Value
    end,
})

Target:AddToggle("KL_OnScreenOnly", {
    Text = "On-Screen Only",
    Default = false,
    Callback = function(Value)
        Settings.OnScreenOnly = Value
    end,
})

Target:AddToggle("KL_WallCheck", {
    Text = "Wall Check",
    Default = false,
    Callback = function(Value)
        Settings.WallCheck = Value
    end,
})

-- limpieza propia al descargar el script (no depende del Body Lock)
pcall(function()
    Library:OnUnload(function()
        destroyButton()
        Settings.Master = false
        ButtonOn = false
        refresh()
    end)
end)

end)

if not killersOk then
    warn("[KILLERS] Error loading tab:", killersErr)
end

--==================================================
-- PESTANA ESP
--==================================================

-- AUTO RAGING PACE (Slasher)
-- Se activa cuando un survivor usa su habilidad (no por distancia).
-- Las animaciones de Forsaken se llaman todas "Animation": se detectan
-- por ID y, para skins nuevas, por duracion.
;(function()
    local Players = game:GetService("Players")
    local RunService = game:GetService("RunService")
    local tab = Library.HubAutoTab
    local box = tab:AddLeftGroupbox("Auto Raging Pace")
    local status = box:AddLabel("Status: off", true)

    local enabled = false
    local connection = nil
    local button, lastPress = nil, 0
    local meleeRange, farRange = 40, 200
    local extraIds = {} -- IDs aprendidos por el Skin Scanner (interno)
    local durationMatch = true -- fijo: tambien detecta skins nuevas por duracion
    local trackState = setmetatable({}, {__mode = "k"})
    local lastText, holdUntil = "", 0

    local function idSet(list)
        local set = {}

        for _, number in ipairs(list) do
            set["rbxassetid://" .. number] = true
        end

        return set
    end

    -- habilidades que activan Raging Pace (IDs sacados de tus capturas).
    --   far = se activa desde lejos (Far range) | ranges = duraciones en segundos
    --   que sirven para detectar skins nuevas aunque su ID sea otro.
    local Triggers = {
        shedletsky = {
            name = "Shedletsky Slash", enabled = true, far = false,
            ids = idSet({"116618003477002", "129350172653792"}),
            ranges = {{0.95, 1.25}},
        },
        guest1337 = {
            name = "Guest 1337 Charge/Punch/Parry", enabled = true, far = false,
            ids = idSet({"72722244508749", "87259391926321"}),
            ranges = {{0.85, 1.0}, {1.4, 1.55}},
        },
        twotime = {
            name = "Two Time Backstab", enabled = true, far = false,
            ids = idSet({"100725497418533"}),
            ranges = {{1.1, 1.25}},
        },
        janedoe = {
            name = "Jane Doe Crystal/Hatchet", enabled = true, far = false,
            ids = idSet({"111918351126361", "106527725058030", "139929602101552"}),
            ranges = {{0.9, 1.05}, {1.5, 1.6}, {4.6, 4.75}},
        },
        chance = {
            name = "Chance One Shot", enabled = true, far = true,
            ids = idSet({"76649505662612", "133491532453922", "90499469533503"}),
            -- el One Shot dura entre estos segundos (Coin Flip y Hat Fix duran menos)
            ranges = {{0.8, 1.1}},
        },
        dusekkar = {
            name = "Dusekkar Plasma Ray", enabled = true, far = true,
            ids = idSet({"77894750279891"}),
            ranges = {{1.9, 2.05}},
        },
        veeronica = {
            name = "Veeronica Skateboard", enabled = true, far = false,
            ids = idSet({"97256863558942", "126661781025394"}),
            ranges = {{0.85, 0.95}, {0.45, 0.55}},
        },
    }

    local Order = {
        "shedletsky", "guest1337", "twotime", "janedoe",
        "chance", "dusekkar", "veeronica",
    }

    -- mensaje de estado; "hold" = segundos que no lo pisa otro mensaje
    local function say(text, hold)
        if not hold and os.clock() < holdUntil then
            return
        end

        if hold then
            holdUntil = os.clock() + hold
        end

        if text == lastText then
            return
        end

        lastText = text
        pcall(function() status:SetText("Status: " .. text) end)
    end

    local function findButton(word)
        local playerGui = LocalPlayer:FindFirstChildOfClass("PlayerGui")
        for _, object in ipairs(playerGui and playerGui:GetDescendants() or {}) do
            if object:IsA("GuiObject") and not object:FindFirstAncestor("TouchGui") then
                local name = string.gsub(string.lower(object.Name), "%s", "")
                local text = (object:IsA("TextLabel") or object:IsA("TextButton"))
                    and string.gsub(string.lower(object.Text), "%s", "") or ""
                if name == word or text == word then
                    local found = object:IsA("GuiButton") and object
                        or object:FindFirstAncestorWhichIsA("GuiButton")
                        or object:FindFirstChildWhichIsA("GuiButton", true)
                    if found then return found end
                end
            end
        end
    end

    local function fireSignal(target, name)
        local fired = 0
        pcall(function()
            local signal = target[name]
            if getconnections then
                for _, connection in ipairs(getconnections(signal)) do
                    pcall(connection.Fire, connection)
                    fired += 1
                end
            elseif firesignal then
                firesignal(signal)
                fired += 1
            end
        end)
        return fired
    end

    local function press(target)
        if fireSignal(target, "Activated") > 0 then return end
        if fireSignal(target, "MouseButton1Click") > 0 then return end
        if fireSignal(target, "MouseButton1Down") > 0 then
            fireSignal(target, "MouseButton1Up")
            return
        end
        pcall(function()
            local vim = game:GetService("VirtualInputManager")
            local inset = game:GetService("GuiService"):GetGuiInset()
            local pos = target.AbsolutePosition + target.AbsoluteSize / 2
            vim:SendTouchEvent(8, 0, pos.X, pos.Y + inset.Y)
            vim:SendTouchEvent(8, 2, pos.X, pos.Y + inset.Y)
        end)
    end

    -- numero visible dentro del boton = todavia en cooldown
    local function onCooldown()
        for _, object in ipairs(button:GetDescendants()) do
            if object:IsA("TextLabel") and object.Visible and object.TextTransparency < 1
                and tonumber(object.Text) then
                return true
            end
        end
        return false
    end

    --==================================================
    -- DETECCION DE LA HABILIDAD DEL SURVIVOR
    --==================================================

    local function normalize(text)
        return (string.lower(tostring(text)):gsub("[^%w]", ""))
    end

    -- a que survivor pertenece el modelo (por nombre o atributos del personaje)
    local function survivorDef(model)
        local key = normalize(model.Name)

        for _, attribute in ipairs({"Character", "CharacterName", "Role", "Class"}) do
            local value = model:GetAttribute(attribute)
            if type(value) == "string" then
                key = key .. " " .. normalize(value)
            end
        end

        for _, id in ipairs(Order) do
            if string.find(key, id, 1, true) then
                return Triggers[id], id
            end
        end

        return nil
    end

    local function isActionTrack(track)
        local priority = track.Priority

        return not track.Looped
            and priority ~= Enum.AnimationPriority.Core
            and priority ~= Enum.AnimationPriority.Idle
            and priority ~= Enum.AnimationPriority.Movement
    end

    -- true si la animacion es una habilidad de ese survivor
    local function matches(def, track)
        local animation = track.Animation
        local id = animation and animation.AnimationId

        if id and (def.ids[id] or extraIds[id]) then
            return true
        end

        -- skins nuevas: otro ID pero la misma duracion
        if durationMatch and track.Length > 0 then
            for _, range in ipairs(def.ranges) do
                if track.Length >= range[1] and track.Length <= range[2] then
                    return true
                end
            end
        end

        return false
    end

    local function trigger(def, distance)
        if os.clock() - lastPress < 2 then
            return
        end

        if not button or not button.Parent then
            button = findButton("ragingpace")
        end

        if not button then
            return say("Raging Pace button not found", 3)
        end

        if onCooldown() then
            return say("on cooldown (" .. def.name .. ")", 2)
        end

        lastPress = os.clock()
        say(string.format("used: %s at %d studs", def.name, math.floor(distance)), 4)
        press(button)
    end

    local function slasherRoot()
        local character = LocalPlayer.Character
        local folder = character and character.Parent
        local root = character and character:FindFirstChild("HumanoidRootPart")

        if root and folder and folder.Name == "Killers"
            and string.find(character.Name, "Slasher", 1, true) then
            return root
        end

        return nil
    end

    local function step()
        local root = slasherRoot()

        if not root then
            return say("you are not Slasher in a match")
        end

        local folder = workspace:FindFirstChild("Players")
        local survivors = folder and folder:FindFirstChild("Survivors")

        if not survivors then
            return say("no survivors found")
        end

        say("waiting for a survivor ability")

        local now = os.clock()
        local seen = {}

        for _, model in ipairs(survivors:GetChildren()) do
            local def = survivorDef(model)
            local part = model:FindFirstChild("HumanoidRootPart")
            local humanoid = model:FindFirstChildOfClass("Humanoid")
            local animator = humanoid and humanoid:FindFirstChildOfClass("Animator")

            if def and def.enabled and part and animator and humanoid.Health > 0 then
                local distance = (part.Position - root.Position).Magnitude
                local limit = def.far and farRange or meleeRange

                for _, track in ipairs(animator:GetPlayingAnimationTracks()) do
                    if isActionTrack(track) then
                        seen[track] = true

                        local position = track.TimePosition
                        local st = trackState[track]

                        -- animacion nueva, o la misma repetida (el tiempo vuelve a 0)
                        if not st or position < st.position - 0.1 then
                            st = {started = now - position, position = position, decided = false}
                            trackState[track] = st
                        end

                        st.position = position

                        if Config.HoldingItem(model) then
                            st.decided = true
                        end

                        -- el largo puede tardar unos frames en cargar: se decide
                        -- en cuanto coincide o a los 0.5 s
                        if not st.decided then
                            if matches(def, track) then
                                st.decided = true

                                if distance <= limit then
                                    trigger(def, distance)
                                else
                                    say(string.format("%s too far (%d studs)",
                                        def.name, math.floor(distance)), 2)
                                end
                            elseif now - st.started > 0.5 then
                                st.decided = true
                            end
                        end
                    end
                end
            end
        end

        for track in pairs(trackState) do
            if not seen[track] then
                trackState[track] = nil
            end
        end
    end

    --==================================================
    -- SKIN SCANNER (interno, siempre activo, sin opciones)
    -- Escanea las animaciones de todos los survivors: si una animacion
    -- de accion dura lo mismo que una habilidad conocida (punch, parry,
    -- charge, slash...) y se repite, aprende su ID para siempre.
    --==================================================

    local DataFile = "NightfallRagingPace.json"
    local HttpService = game:GetService("HttpService")
    local learnSeen = setmetatable({}, {__mode = "k"})
    local learnCount = {}

    local function saveLearned()
        pcall(function()
            local list = {}

            for id in pairs(extraIds) do
                list[#list + 1] = id
            end

            writefile(DataFile, HttpService:JSONEncode(list))
        end)
    end

    pcall(function()
        if isfile and isfile(DataFile) then
            for _, id in ipairs(HttpService:JSONDecode(readfile(DataFile))) do
                extraIds[id] = true
            end
        end
    end)

    local function scanSkins()
        local folder = workspace:FindFirstChild("Players")
        local survivors = folder and folder:FindFirstChild("Survivors")
        local learned = false

        for _, model in ipairs(survivors and survivors:GetChildren() or {}) do
            local def = survivorDef(model)
            local humanoid = model:FindFirstChildOfClass("Humanoid")
            local animator = humanoid and humanoid:FindFirstChildOfClass("Animator")

            if def and animator and Config.HoldingItem(model) then
                for _, track in ipairs(animator:GetPlayingAnimationTracks()) do
                    local animation = track.Animation
                    local id = animation and animation.AnimationId

                    if id and isActionTrack(track) then
                        -- no contar esta reproduccion
                        learnSeen[track] = track.TimePosition

                        if extraIds[id] then
                            extraIds[id] = nil
                            learnCount[id] = nil
                            learned = true -- guardar el cambio
                        end
                    end
                end
            elseif def and animator then
                for _, track in ipairs(animator:GetPlayingAnimationTracks()) do
                    local animation = track.Animation
                    local id = animation and animation.AnimationId

                    if id and id ~= "" and isActionTrack(track)
                        and track.Length > 0
                        and not def.ids[id] and not extraIds[id] then
                        local position = track.TimePosition
                        local last = learnSeen[track]

                        -- cuenta cada vez que la animacion empieza de nuevo
                        if not last or position < last - 0.1 then
                            for _, range in ipairs(def.ranges) do
                                if track.Length >= range[1]
                                    and track.Length <= range[2] then
                                    learnCount[id] = (learnCount[id] or 0) + 1
                                    break
                                end
                            end
                        end

                        learnSeen[track] = position

                        -- la ve dos veces: es una habilidad, no casualidad
                        if (learnCount[id] or 0) >= 2 then
                            extraIds[id] = true
                            learned = true
                        end
                    end
                end
            end
        end

        if learned then
            saveLearned()
        end
    end

    task.spawn(function()
        while not Library.Unloaded do
            pcall(scanSkins)
            task.wait(0.25)
        end
    end)

    --==================================================
    -- INTERFAZ
    --==================================================

    box:AddToggle("RP_AutoRagingPace", {
        Text = "Auto Raging Pace",
        Tooltip = "Uses Raging Pace when a survivor uses an ability.",
        Default = false,
        Callback = function(Value)
            enabled = Value

            if connection then
                connection:Disconnect()
                connection = nil
            end

            for track in pairs(trackState) do
                trackState[track] = nil
            end

            if not Value then
                return say("off", 0.01)
            end

            connection = RunService.Heartbeat:Connect(function()
                pcall(step)
            end)
        end,
    })

    box:AddSlider("RP_MeleeRange", {
        Text = "Ability range",
        Tooltip = "Melee abilities only trigger within this distance.",
        Default = meleeRange,
        Min = 10,
        Max = 100,
        Rounding = 0,
        Suffix = " studs",
        Callback = function(Value)
            meleeRange = Value
        end,
    })

    box:AddSlider("RP_FarRange", {
        Text = "Far range",
        Tooltip = "Far abilities (One Shot, Plasma Ray) trigger up to this distance.",
        Default = farRange,
        Min = 50,
        Max = 300,
        Rounding = 0,
        Suffix = " studs",
        Callback = function(Value)
            farRange = Value
        end,
    })

    pcall(function()
        Library:OnUnload(function()
            if connection then
                connection:Disconnect()
            end
        end)
    end)
end)()


local ESPTab = Window:AddTab("ESP", "eye")
local ESPMain = ESPTab:AddLeftGroupbox("ESP")
local ESPInfo = ESPTab:AddRightGroupbox("Info")
local ESPStyle = ESPTab:AddLeftGroupbox("Style")

ESPMain:AddToggle("ESPEnabled", {
    Text = "ESP",
    Tooltip = "Works separately from Body Lock and Aimlock.",
    Default = false,

    Callback = function(Value)
        setESP(Value)
    end,
})

ESPMain:AddToggle("ESPKillers", {
    Text = "ESP [Killers]",
    Default = true,

    Callback = function(Value)
        ESPSettings.ShowKillers = Value
    end,
})

ESPMain:AddToggle("ESPSurvivors", {
    Text = "ESP [Survivors]",
    Default = true,

    Callback = function(Value)
        ESPSettings.ShowSurvivors = Value
    end,
})

ESPMain:AddToggle("ESPGenerators", {
    Text = "ESP [Generators]",
    Tooltip = "Highlights unfinished generators and notifies on completion.",
    Default = false,

    Callback = function(Value)
        -- Library se carga despues de scanGenESP, por eso se conecta aqui
        GenSettings.Notify = function()
            Library:Notify({Title = "GENERATOR",
                Description = "A generator was completed!", Time = 4})
        end
        setGenESP(Value)
    end,
})

ESPMain:AddToggle("ESPMedkits", {
    Text = "ESP [Medkits]",
    Default = false,

    Callback = function(Value)
        ItemSettings.Medkit = Value
        refreshItemESP()
    end,
})

ESPMain:AddToggle("ESPColas", {
    Text = "ESP [Bloxy Colas]",
    Default = false,

    Callback = function(Value)
        ItemSettings.Cola = Value
        refreshItemESP()
    end,
})

ESPMain:AddToggle("ESPGifts", {
    Text = "ESP [Gifts]",
    Tooltip = "Gifts in the match (by name or by ProximityPrompt).",
    Default = false,

    Callback = function(Value)
        EventSettings.Gifts = Value
        refreshEventESP()
    end,
})

--==================================================
-- ESP Hallucinations (Noli), Traps (Taph / Builderman),
-- Traps (John Doe) y Minions
-- Optimizado: ya no se recorre el mapa entero cada 0.5 s.
--  * el mapa se indexa UNA vez y despues se escuchan solo los
--    objetos nuevos (DescendantAdded)
--  * el nombre se evalua una sola vez por nombre (cache)
--  * el bucle solo toca los pocos objetos marcados
--  * no se reescribe ninguna propiedad si no cambio
--  * el cable de la trampa se calcula una vez, no cada ciclo
--==================================================

;(function()
    local function makeESP(cfg)
        local enabled = false
        local generation = 0
        local color = cfg.Color
        local tracked = {}      -- objetos encontrados por nombre
        local objects = {}      -- objeto -> sus adornos
        local connection
        local nameCache = {}

        local function nameMatches(name)
            local result = nameCache[name]

            if result == nil then
                local lower = string.lower(name)
                result = false

                if not string.find(lower, "effectrange", 1, true) then
                    if cfg.Exact and cfg.Exact[lower] then
                        result = true
                    elseif cfg.Words then
                        for _, word in ipairs(cfg.Words) do
                            if string.find(lower, word, 1, true) then
                                result = true
                                break
                            end
                        end
                    end
                end

                nameCache[name] = result
            end

            return result
        end

        local function validType(object)
            if cfg.ModelsOnly then
                return object:IsA("Model")
            end

            return object:IsA("Model") or object:IsA("BasePart")
        end

        local function inScope(object)
            if cfg.ScanWorkspace and object.Parent == Workspace then
                return true
            end

            local map = Workspace:FindFirstChild("Map")
            local ingame = map and map:FindFirstChild("Ingame")

            return ingame ~= nil and object:IsDescendantOf(ingame)
        end

        local function consider(object)
            if tracked[object] or not nameMatches(object.Name)
                or not validType(object) or not inScope(object) then
                return
            end

            -- evita marcar tambien las piezas de adentro
            local parent = object.Parent

            while parent and parent ~= Workspace do
                if tracked[parent]
                    or (validType(parent) and nameMatches(parent.Name)) then
                    return
                end

                parent = parent.Parent
            end

            tracked[object] = true
        end

        local function index()
            if cfg.ScanWorkspace then
                for _, object in ipairs(Workspace:GetChildren()) do
                    consider(object)
                end
            end

            local map = Workspace:FindFirstChild("Map")
            local ingame = map and map:FindFirstChild("Ingame")

            if ingame then
                for _, object in ipairs(ingame:GetDescendants()) do
                    consider(object)
                end
            end
        end

        local function remove(object)
            local data = objects[object]

            if data then
                pcall(function() data.Highlight:Destroy() end)
                pcall(function() data.Billboard:Destroy() end)

                if data.Wire then
                    pcall(function() data.Wire:Destroy() end)
                end

                objects[object] = nil
            end
        end

        local function clear()
            for object in pairs(objects) do
                remove(object)
            end

            table.clear(tracked)
        end

        local function stop()
            if connection then
                connection:Disconnect()
                connection = nil
            end

            clear()
        end

        -- los dos ganchos del cable (solo se llama al crear la trampa)
        local function wireEnds(object)
            local parts = {}

            if object:IsA("BasePart") then
                parts[1] = object
            end

            for _, part in ipairs(object:GetDescendants()) do
                if part:IsA("BasePart") then
                    parts[#parts + 1] = part
                end
            end

            local first, second, span = nil, nil, 0

            for i = 1, #parts do
                for j = i + 1, #parts do
                    local length = (parts[i].Position
                        - parts[j].Position).Magnitude

                    if length > span then
                        first, second, span =
                            parts[i].Position, parts[j].Position, length
                    end
                end
            end

            -- si hay una pieza visible y larga, ese es el cable: se usa su eje
            local best = 0
            local wireA, wireB

            for _, part in ipairs(parts) do
                local size = part.Size
                local long = math.max(size.X, size.Y, size.Z)

                if part.Transparency < 1 and long > best
                    and long >= span * 0.7 then
                    local half = Vector3.new(
                        size.X == long and long / 2 or 0,
                        (size.X ~= long and size.Y == long) and long / 2 or 0,
                        (size.X ~= long and size.Y ~= long) and long / 2 or 0)

                    best = long
                    wireA = part.CFrame:PointToWorldSpace(half)
                    wireB = part.CFrame:PointToWorldSpace(-half)
                end
            end

            if wireA then
                return wireA, wireB, best
            end

            if not first then
                return nil
            end

            -- sin pieza de cable: se une gancho con gancho, a la misma altura
            local height = (first.Y + second.Y) / 2
            first = Vector3.new(first.X, height, first.Z)
            second = Vector3.new(second.X, height, second.Z)

            return first, second, (first - second).Magnitude
        end

        local function build(object)
            local root = object:IsA("BasePart") and object
                or object:FindFirstChild("HumanoidRootPart")
                or object.PrimaryPart
                or object:FindFirstChildWhichIsA("BasePart", true)

            if not root then
                return nil
            end

            remove(object)

            local highlight = Instance.new("Highlight")
            highlight.Name = cfg.Name
            highlight.FillTransparency = 0.75
            highlight.DepthMode = Enum.HighlightDepthMode.AlwaysOnTop
            highlight.Adornee = object
            highlight.Archivable = false
            highlight.Parent = object

            local billboard = Instance.new("BillboardGui")
            billboard.Name = cfg.Name .. "Label"
            billboard.Adornee = root
            billboard.AlwaysOnTop = true
            billboard.Size = UDim2.fromOffset(220, 60)
            billboard.StudsOffset = Vector3.new(0, 3.5, 0)
            billboard.Archivable = false
            billboard.Parent = root

            local label = Instance.new("TextLabel")
            label.BackgroundTransparency = 1
            label.Size = UDim2.fromScale(1, 1)
            label.Font = Enum.Font.GothamBold
            label.TextStrokeTransparency = 0.4
            label.Archivable = false
            label.Parent = billboard

            local data = {
                Highlight = highlight,
                Billboard = billboard,
                Label = label,
                Root = root,
                IsWire = cfg.WireWord ~= nil
                    and string.find(string.lower(object.Name),
                        cfg.WireWord, 1, true) ~= nil,
                WireTicks = 0,
                LastText = "",
            }

            objects[object] = data

            return data
        end

        local function updateWire(object, data)
            local position = data.Root.Position

            -- las primeras veces por si las piezas aun se estan cargando,
            -- despues solo si la trampa se movio
            if data.Wire and data.Wire.Parent and data.WireTicks >= 4
                and data.WirePos
                and (position - data.WirePos).Magnitude < 0.5 then
                return
            end

            data.WireTicks = data.WireTicks + 1

            local first, second, length = wireEnds(object)

            if not first then
                return
            end

            if not (data.Wire and data.Wire.Parent) then
                local wire = Instance.new("BoxHandleAdornment")
                wire.Adornee = Workspace.Terrain
                wire.AlwaysOnTop = true
                wire.ZIndex = 1
                wire.Color3 = color
                wire.Archivable = false
                wire.Parent = data.Root
                data.Wire = wire
            end

            data.Wire.CFrame = CFrame.lookAt((first + second) / 2, second)
            data.Wire.Size = Vector3.new(0.2, 0.2, length)
            data.WirePos = position
        end

        local function update(object, title, myRoot)
            local data = objects[object]

            if not (data and data.Highlight.Parent
                and data.Billboard.Parent and data.Root.Parent) then
                data = build(object)

                if not data then
                    return false
                end
            end

            local text = cfg.Label(object, title)

            if ESPSettings.ShowDistance and myRoot then
                text = text .. "\n[" .. math.floor(
                    (data.Root.Position - myRoot.Position).Magnitude) .. "m]"
            end

            if text ~= data.LastText then
                data.LastText = text
                data.Label.Text = text
            end

            if data.Color ~= color then
                data.Color = color
                data.Highlight.FillColor = color
                data.Highlight.OutlineColor = color
                data.Label.TextColor3 = color

                -- borde blanco si el color es oscuro, para poder leerlo
                data.Label.TextStrokeColor3 =
                    (color.R + color.G + color.B < 0.9)
                    and Color3.new(1, 1, 1) or Color3.new(0, 0, 0)

                if data.Wire then
                    data.Wire.Color3 = color
                end
            end

            if data.Highlight.Enabled ~= ESPSettings.Highlight then
                data.Highlight.Enabled = ESPSettings.Highlight
            end

            if data.Label.TextSize ~= ESPSettings.TextSize then
                data.Label.TextSize = ESPSettings.TextSize
            end

            if data.IsWire then
                updateWire(object, data)
            end

            return true
        end

        local function tick()
            local character = LocalPlayer.Character
            local myRoot = character
                and character:FindFirstChild("HumanoidRootPart")
            local live = {}

            for object in pairs(tracked) do
                if object.Parent then
                    live[object] = false
                else
                    tracked[object] = nil
                end
            end

            if cfg.Extra then
                for object, title in pairs(cfg.Extra()) do
                    live[object] = title
                end
            end

            for object, title in pairs(live) do
                update(object, title or nil, myRoot)
            end

            for object in pairs(objects) do
                if live[object] == nil or not object.Parent then
                    remove(object)
                end
            end
        end

        ESPMain:AddToggle(cfg.Id, {
            Text = cfg.Text,
            Tooltip = cfg.Tooltip,
            Default = false,

            Callback = function(Value)
                enabled = Value
                generation = generation + 1
                stop()

                if not Value then
                    return
                end

                local mine = generation

                if cfg.Words or cfg.Exact then
                    index()
                    connection = Workspace.DescendantAdded:Connect(consider)
                end

                task.spawn(function()
                    while enabled and generation == mine do
                        pcall(tick)
                        task.wait(0.4)
                    end
                end)
            end,
        })

        pcall(function()
            Library:OnUnload(function()
                enabled = false
                generation = generation + 1
                stop()
            end)
        end)

        return function(Value)
            color = Value
        end
    end

    -- Noli: copias falsas del killer + generadores/items falsos
    ESPSettings.SetHallucinationColor = makeESP({
        Id = "ESPHallucinations",
        Text = "ESP [Hallucinations] Noli",
        Tooltip = "Noli: fake clones, generators and items.",
        Name = "ESPHallucination",
        Color = Color3.fromRGB(180, 80, 255),
        Words = {"fake", "hallucin", "mirage"},
        ModelsOnly = true,

        -- copias de Noli: modelos en Killers que no son de ningun jugador
        -- (solo si tambien hay un killer real)
        Extra = function()
            local result = {}
            local playersFolder = Workspace:FindFirstChild("Players")
            local killers = playersFolder
                and playersFolder:FindFirstChild("Killers")

            if not killers then
                return result
            end

            local fakes = {}
            local hasReal = false

            for _, model in ipairs(killers:GetChildren()) do
                if model:IsA("Model") then
                    if Players:GetPlayerFromCharacter(model) then
                        hasReal = true
                    else
                        fakes[#fakes + 1] = model
                    end
                end
            end

            if hasReal then
                for _, model in ipairs(fakes) do
                    result[model] = "Fake Noli"
                end
            end

            return result
        end,

        Label = function(object, title)
            if title == "Fake Noli" then
                return "[Hallucinations]"
            end

            if object.Name == "FakeGenerator" then
                return "Fake [Generator]"
            end

            return object.Name
        end,
    })

    local function minionLabel(object)
        local lower = string.lower(object.Name)

        if string.find(lower, "pizzadeliveryrig", 1, true)
            or string.find(lower, "mafia", 1, true) then
            return "Minion [Coolkidd]"
        elseif string.find(lower, "zombie", 1, true) then
            return "Minion [1x1x1x1]"
        elseif lower == "shadow" then
            return "Trap [John Doe]"
        elseif string.find(lower, "sentry", 1, true) then
            return "Builderman Sentry"
        elseif string.find(lower, "dispenser", 1, true) then
            return "Builderman Dispenser"
        elseif string.find(lower, "tripwire", 1, true) then
            return "TaphTripwire"
        end

        return object.Name
    end

    makeESP({
        Id = "ESPMinions",
        Text = "ESP [Minions]",
        Tooltip = "c00lkidd and 1x1x1x1 minions.",
        Name = "ESPMinion",
        Color = Color3.fromRGB(255, 90, 180),
        Words = {"pizzadeliveryrig", "mafia", "zombie"},
        ScanWorkspace = true,
        Label = minionLabel,
    })

    -- Taph (tripwire, tripmine) y Builderman (sentry, dispenser)
    ESPSettings.SetTrapColor = makeESP({
        Id = "ESPTraps",
        Text = "ESP [Traps]",
        Tooltip = "Taph traps, sentry and dispenser.",
        Name = "ESPTrap",
        Color = Color3.fromRGB(255, 160, 40),
        Words = {"tripwire", "tripmine", "sentry", "dispenser"},
        WireWord = "tripwire",
        ScanWorkspace = true,
        Label = minionLabel,
    })

    -- John Doe: las huellas se llaman exactamente "shadow"
    ESPSettings.SetJohnColor = makeESP({
        Id = "ESPTrapsJohnDoe",
        Text = "ESP [Traps] John Doe",
        Tooltip = "John Doe footprint traps.",
        Name = "ESPJohnDoe",
        Color = Color3.fromRGB(0, 0, 0),
        Exact = {shadow = true},
        ScanWorkspace = true,
        Label = minionLabel,
    })
end)()

ESPMain:AddSlider("EventScanRate", {
    Text = "Scan Rate (s)",
    Tooltip = "Backup scan. New gifts are detected instantly by event.",
    Default = EventSettings.ScanRate,
    Min = 2,
    Max = 30,
    Rounding = 0,

    Callback = function(Value)
        EventSettings.ScanRate = Value
    end,
})

ESPInfo:AddToggle("ESPShowRole", {
    Text = "Role",
    Tooltip = "Player character (Chance, Slasher, etc.).",
    Default = true,

    Callback = function(Value)
        ESPSettings.ShowRole = Value
    end,
})

ESPInfo:AddToggle("ESPShowName", {
    Text = "Username",
    Default = true,

    Callback = function(Value)
        ESPSettings.ShowName = Value
    end,
})

ESPInfo:AddToggle("ESPShowDistance", {
    Text = "Distance",
    Default = true,

    Callback = function(Value)
        ESPSettings.ShowDistance = Value
        GenSettings.ShowDistance = Value
        ItemSettings.ShowDistance = Value
        EventSettings.ShowDistance = Value
    end,
})

ESPStyle:AddToggle("ESPHighlight", {
    Text = "Body Highlight",
    Tooltip = "Outline and fill through walls.",
    Default = true,

    Callback = function(Value)
        ESPSettings.Highlight = Value
        GenSettings.Highlight = Value
        ItemSettings.Highlight = Value
        EventSettings.Highlight = Value
    end,
})

ESPStyle:AddSlider("ESPTextSize", {
    Text = "Text Size",
    Default = ESPSettings.TextSize,
    Min = 8,
    Max = 24,
    Rounding = 0,

    Callback = function(Value)
        ESPSettings.TextSize = Value
        GenSettings.TextSize = Value
        ItemSettings.TextSize = Value
        EventSettings.TextSize = Value
    end,
})

pcall(function()
    ESPStyle:AddLabel("Color Killer"):AddColorPicker("ESPKillerColor", {
        Default = ESPSettings.KillerColor,
        Title = "Color Killer",

        Callback = function(Value)
            ESPSettings.KillerColor = Value
        end,
    })
end)

pcall(function()
    ESPStyle:AddLabel("Color Survivor"):AddColorPicker("ESPSurvivorColor", {
        Default = ESPSettings.SurvivorColor,
        Title = "Color Survivor",

        Callback = function(Value)
            ESPSettings.SurvivorColor = Value
        end,
    })
end)

pcall(function()
    ESPStyle:AddLabel("Generator 0%"):AddColorPicker("ESPGenLowColor", {
        Default = GenSettings.LowColor,
        Title = "Generator at start",

        Callback = function(Value)
            GenSettings.LowColor = Value
        end,
    })
end)

pcall(function()
    ESPStyle:AddLabel("Generator 50%"):AddColorPicker("ESPGenMidColor", {
        Default = GenSettings.MidColor,
        Title = "Generator at half",

        Callback = function(Value)
            GenSettings.MidColor = Value
        end,
    })
end)

pcall(function()
    ESPStyle:AddLabel("Generator 100%"):AddColorPicker("ESPGenDoneColor", {
        Default = GenSettings.DoneColor,
        Title = "Generator complete",

        Callback = function(Value)
            GenSettings.DoneColor = Value
        end,
    })
end)

pcall(function()
    ESPStyle:AddLabel("Medkit Color"):AddColorPicker("ESPMedkitColor", {
        Default = ItemSettings.MedkitColor,
        Title = "Medkit Color",

        Callback = function(Value)
            ItemSettings.MedkitColor = Value
        end,
    })
end)

pcall(function()
    ESPStyle:AddLabel("Color Bloxy Cola"):AddColorPicker("ESPColaColor", {
        Default = ItemSettings.ColaColor,
        Title = "Color Bloxy Cola",

        Callback = function(Value)
            ItemSettings.ColaColor = Value
        end,
    })
end)

pcall(function()
    ESPStyle:AddLabel("Gift Color"):AddColorPicker("ESPGiftColor", {
        Default = EventSettings.GiftColor,
        Title = "Gift Color",

        Callback = function(Value)
            EventSettings.GiftColor = Value
        end,
    })
end)

for _, item in ipairs({
    {"Hallucination Color", "ESPHallucinationColor",
        Color3.fromRGB(180, 80, 255), "SetHallucinationColor"},
    {"Color Traps [Taph]", "ESPTrapColor",
        Color3.fromRGB(255, 160, 40), "SetTrapColor"},
    {"Color Traps [John Doe]", "ESPJohnDoeColor",
        Color3.fromRGB(0, 0, 0), "SetJohnColor"},
}) do
    pcall(function()
        ESPStyle:AddLabel(item[1]):AddColorPicker(item[2], {
            Default = item[3],
            Title = item[1],

            Callback = function(Value)
                ESPSettings[item[4]](Value)
            end,
        })
    end)
end

--==================================================
-- PESTANA ESTAMINA
--==================================================

-- toma los valores originales del juego como punto de partida
if getSprintModule() and SprintOriginals then
    local o = SprintOriginals

    if type(o.MaxStamina) == "number" then
        StaminaSettings.Max = o.MaxStamina
    end

    if type(o.StaminaLoss) == "number" then
        StaminaSettings.Loss = o.StaminaLoss
    end

    if type(o.StaminaGain) == "number" then
        StaminaSettings.Gain = o.StaminaGain
    end

    if type(o.SprintSpeed) == "number" then
        StaminaSettings.Speed = o.SprintSpeed
    end
end

local StaminaTab = Window:AddTab("Stamina", "zap")
local StaminaGroup = StaminaTab:AddLeftGroupbox("Stamina")
local StaminaInfo = StaminaTab:AddRightGroupbox("Info")

StaminaGroup:AddToggle("StaminaInfinite", {
    Text = "Stamina [Infinite]",
    Tooltip = "Your stamina never drops, whatever the max is.",
    Default = false,

    Callback = function(Value)
        setInfiniteStamina(Value)
    end,
})

StaminaGroup:AddToggle("StaminaCustom", {
    Text = "Stamina [Custom]",
    Tooltip = "Applies the values below in real time. Turning it off restores the originals.",
    Default = false,

    Callback = function(Value)
        setCustomStamina(Value)
    end,
})

StaminaGroup:AddInput("StaminaMax", {
    Text = "Max Stamina",
    Default = tostring(StaminaSettings.Max),
    Numeric = true,
    Finished = true,
    Placeholder = "e.g. 999",

    Callback = function(Value)
        local number = tonumber(Value)

        if number and number > 0 then
            StaminaSettings.Max = number
        end
    end,
})

StaminaGroup:AddSlider("StaminaLoss", {
    Text = "Drain Rate",
    Default = math.clamp(StaminaSettings.Loss, 0, 100),
    Min = 0,
    Max = 100,
    Rounding = 1,

    Callback = function(Value)
        StaminaSettings.Loss = Value
    end,
})

StaminaGroup:AddSlider("StaminaGain", {
    Text = "Regen Rate",
    Default = math.clamp(StaminaSettings.Gain, 0, 1000),
    Min = 0,
    Max = 1000,
    Rounding = 1,

    Callback = function(Value)
        StaminaSettings.Gain = Value
    end,
})

StaminaGroup:AddSlider("StaminaSpeed", {
    Text = "Run Speed",
    Default = math.clamp(StaminaSettings.Speed, 8, 300),
    Min = 8,
    Max = 300,
    Rounding = 1,

    Callback = function(Value)
        StaminaSettings.Speed = Value
    end,
})

StaminaInfo:AddLabel(
    "Stamina [Infinite]: stamina always stays at the max.",
    true
)

StaminaInfo:AddLabel(
    "Custom values: the max has no limit, type any number you want (e.g. 999).",
    true
)

StaminaInfo:AddLabel(
    "If something doesn't change, the game may have reset the module: turn the toggle off and on.",
    true
)

--==================================================
-- PESTANA FARM (adaptado de MiniFarm.lua)
--==================================================

do
    local farmOk, farmErr = pcall(function()
    local Players = game:GetService("Players")
    local Workspace = game:GetService("Workspace")

    local LocalPlayer = Players.LocalPlayer

    local FarmSettings = {
        FarmEnabled = false,
        FarmSettle = 0.1,    -- espera tras teletransportarte
        FarmWait = 0.25,     -- espera tras interactuar
        FarmTries = 2,       -- intentos por regalo
        FarmRescan = 3,      -- segundos de espera si no hay regalos
        FarmHeight = 2,      -- studs por encima del regalo
    }

    local GiftKeywords = {"gift", "present", "regalo"}

    -- si el objeto se llama asi NO es un regalo
    local GiftIgnore = {"wall", "pared", "spawn", "location", "marker", "point"}

    local farmToken = 0

    --==================================================
    -- UTILIDADES
    --==================================================

    -- solo se farmea si estas VIVO, como SURVIVOR y dentro de una partida.
    -- al morir Forsaken te manda al lobby: ya no estas en Survivors y el farm se pausa.
    local function canFarm()
        local character = LocalPlayer.Character
        local humanoid = character and character:FindFirstChildOfClass("Humanoid")

        if not humanoid or humanoid.Health <= 0 then
            return false
        end

        local playersFolder = Workspace:FindFirstChild("Players")
        local survivors = playersFolder and playersFolder:FindFirstChild("Survivors")

        if not survivors or not character:IsDescendantOf(survivors) then
            return false
        end

        local map = Workspace:FindFirstChild("Map")

        return map ~= nil and map:FindFirstChild("Ingame") ~= nil
    end

    local function getMyRoot()
        local character = LocalPlayer.Character
        return character and character:FindFirstChild("HumanoidRootPart")
    end

    local function nameMatches(text, keywords)
        text = string.lower(text)

        for _, keyword in ipairs(keywords) do
            if string.find(text, keyword, 1, true) then
                return true
            end
        end

        return false
    end

    local function isInsideCharacter(object)
        local model = object:FindFirstAncestorWhichIsA("Model")

        while model do
            if model:FindFirstChildOfClass("Humanoid") then
                return true
            end

            model = model:FindFirstAncestorWhichIsA("Model")
        end

        return false
    end

    local function getRootPart(object)
        if object:IsA("BasePart") then
            return object
        end

        if object:IsA("Model") then
            return object.PrimaryPart
                or object:FindFirstChildWhichIsA("BasePart", true)
        end

        return object:FindFirstChildWhichIsA("BasePart", true)
    end

    -- texto del prompt + nombre de sus padres cercanos
    local function promptText(prompt)
        local text = prompt.ActionText .. " " .. prompt.ObjectText
            .. " " .. prompt.Name

        local parent = prompt.Parent

        for _ = 1, 4 do
            if not parent or parent == Workspace then
                break
            end

            text = text .. " " .. parent.Name
            parent = parent.Parent
        end

        return text
    end

    local function hasGiftAncestor(object, stopAt)
        local parent = object.Parent

        while parent and parent ~= stopAt do
            if nameMatches(parent.Name, GiftKeywords) then
                return true
            end

            parent = parent.Parent
        end

        return false
    end

    -- un regalo real se puede recoger: prompt activo o ClickDetector
    local function hasInteraction(object)
        for _, d in ipairs(object:GetDescendants()) do
            if (d:IsA("ProximityPrompt") and d.Enabled)
                or d:IsA("ClickDetector") then
                return true
            end
        end

        return false
    end

    --==================================================
    -- BUSCAR REGALOS (solo partida: Workspace.Map.Ingame)
    --==================================================

    local function findGifts()
        local items = {}
        local map = Workspace:FindFirstChild("Map")
        local ingame = map and map:FindFirstChild("Ingame")

        -- sin carpeta Ingame = lobby, no hay regalos de partida
        if not ingame then
            return items
        end

        local function add(object, root, prompt)
            if not root then
                return
            end

            if nameMatches(object.Name, GiftIgnore)
                or nameMatches(root.Name, GiftIgnore)
                or (object.Parent and nameMatches(object.Parent.Name, GiftIgnore)) then
                return
            end

            for _, other in ipairs(items) do
                if (other.Root.Position - root.Position).Magnitude < 2 then
                    return
                end
            end

            items[#items + 1] = {Object = object, Root = root, Prompt = prompt}
        end

        local count = 0

        for _, object in ipairs(ingame:GetDescendants()) do
            count += 1

            if count % 250 == 0 then
                task.wait()
            end

            if object.Parent then
                if object:IsA("ProximityPrompt") then
                    if object.Enabled
                        and nameMatches(promptText(object), GiftKeywords)
                        and not isInsideCharacter(object) then
                        local part = object.Parent

                        if part and part:IsA("Attachment") then
                            part = part.Parent
                        end

                        local root = nil

                        if part and part:IsA("BasePart") then
                            root = part
                        else
                            local model = object:FindFirstAncestorWhichIsA("Model")
                            root = model and getRootPart(model)
                        end

                        add(object, root, object)
                    end
                elseif (object:IsA("Model") or object:IsA("BasePart"))
                    and nameMatches(object.Name, GiftKeywords)
                    and not hasGiftAncestor(object, ingame)
                    and not isInsideCharacter(object)
                    and hasInteraction(object) then
                    add(
                        object,
                        getRootPart(object),
                        object:FindFirstChildWhichIsA("ProximityPrompt", true)
                    )
                end
            end
        end

        return items
    end

    --==================================================
    -- FARM REGALOS
    --==================================================

    local function interactGift(item, root)
        local prompt = item.Prompt

        if prompt then
            pcall(function()
                prompt.HoldDuration = 0
                prompt.RequiresLineOfSight = false
                prompt.MaxActivationDistance = math.max(prompt.MaxActivationDistance, 20)
            end)

            if fireproximityprompt then
                pcall(fireproximityprompt, prompt)
            else
                pcall(function()
                    prompt:InputHoldBegin()
                    task.wait()
                    prompt:InputHoldEnd()
                end)
            end
        end

        local click = item.Object:FindFirstChildWhichIsA("ClickDetector", true)

        if click and fireclickdetector then
            pcall(fireclickdetector, click)
        end

        if firetouchinterest then
            pcall(function()
                firetouchinterest(root, item.Root, 0)
                firetouchinterest(root, item.Root, 1)
            end)
        end
    end

    local function giftGone(item)
        if not item.Object.Parent or not item.Root.Parent then
            return true
        end

        local prompt = item.Prompt

        if prompt and (not prompt.Parent or not prompt.Enabled) then
            return true
        end

        return false
    end

    local function collectGift(item, token)
        for _ = 1, FarmSettings.FarmTries do
            if not (FarmSettings.FarmEnabled and farmToken == token and canFarm()) then
                return false
            end

            if giftGone(item) then
                return true
            end

            local root = getMyRoot()

            if not root then
                return false
            end

            root.AssemblyLinearVelocity = Vector3.zero
            root.CFrame = item.Root.CFrame * CFrame.new(0, FarmSettings.FarmHeight, 0)

            task.wait(FarmSettings.FarmSettle)
            interactGift(item, root)
            task.wait(FarmSettings.FarmWait)

            if giftGone(item) then
                return true
            end
        end

        return false
    end

    local function farmLoop(token)
        while FarmSettings.FarmEnabled and farmToken == token do
            if not canFarm() then
                -- lobby o muerto: no se teletransporta; se reanuda solo en la siguiente partida
                task.wait(1)
                continue
            end

            local ok, items = pcall(findGifts)
            local root = getMyRoot()

            if not ok or #items == 0 or not root then
                task.wait(FarmSettings.FarmRescan)
            else
                local start = root.Position

                table.sort(items, function(a, b)
                    return (a.Root.Position - start).Magnitude
                        < (b.Root.Position - start).Magnitude
                end)

                for _, item in ipairs(items) do
                    if not (FarmSettings.FarmEnabled and farmToken == token and canFarm()) then
                        break
                    end

                    pcall(collectGift, item, token)
                end
            end

            task.wait()
        end
    end

    local function setFarm(value)
        FarmSettings.FarmEnabled = value
        farmToken += 1

        if value then
            task.spawn(farmLoop, farmToken)
        end
    end

    --==================================================
    -- UI
    --==================================================

    local FarmTab = Window:AddTab("Farm", "gift")
    local FarmGroup = FarmTab:AddLeftGroupbox("Farm")
    local FarmTune = FarmTab:AddRightGroupbox("Farm Settings")

    FarmGroup:AddToggle("FarmGifts", {
        Text = "Farm Regalos",
        Tooltip = "BAN RISK. Teleports you to every gift in the match and interacts instantly. You stay where the last gift was.",
        Default = false,
        Callback = function(Value)
            setFarm(Value)
        end,
    })

    FarmTune:AddSlider("FarmSettle", {
        Text = "Teleport wait",
        Tooltip = "Wait after teleporting to the gift.",
        Default = FarmSettings.FarmSettle,
        Min = 0,
        Max = 1,
        Rounding = 2,
        Suffix = " s",
        Callback = function(Value)
            FarmSettings.FarmSettle = Value
        end,
    })

    FarmTune:AddSlider("FarmWait", {
        Text = "Interact wait",
        Tooltip = "Wait after interacting with the gift.",
        Default = FarmSettings.FarmWait,
        Min = 0,
        Max = 1,
        Rounding = 2,
        Suffix = " s",
        Callback = function(Value)
            FarmSettings.FarmWait = Value
        end,
    })

    FarmTune:AddSlider("FarmTries", {
        Text = "Tries per gift",
        Tooltip = "Attempts per gift before moving to the next one.",
        Default = FarmSettings.FarmTries,
        Min = 1,
        Max = 5,
        Rounding = 0,
        Callback = function(Value)
            FarmSettings.FarmTries = Value
        end,
    })

    FarmTune:AddSlider("FarmRescan", {
        Text = "Rescan time",
        Tooltip = "Seconds to wait before searching again when there are no gifts.",
        Default = FarmSettings.FarmRescan,
        Min = 1,
        Max = 10,
        Rounding = 0,
        Suffix = " s",
        Callback = function(Value)
            FarmSettings.FarmRescan = Value
        end,
    })

    FarmTune:AddSlider("FarmHeight", {
        Text = "Height",
        Tooltip = "Studs above the gift when you teleport.",
        Default = FarmSettings.FarmHeight,
        Min = 0,
        Max = 10,
        Rounding = 0,
        Suffix = " studs",
        Callback = function(Value)
            FarmSettings.FarmHeight = Value
        end,
    })

    pcall(function()
        Library:OnUnload(function()
            setFarm(false)
        end)
    end)
    end)

    if not farmOk then
        warn("FARM: " .. tostring(farmErr))
    end
end

--==================================================
-- PESTANA AJUSTES
--==================================================

local SettingsTab = Window:AddTab("Settings", "settings")
;(function()
    local box = SettingsTab:AddRightGroupbox("Extras", "sparkles")
    local gui, running = nil, false
    local stats, seen = {}, setmetatable({}, {__mode = "k"})

    local order = {
        {key = "exp", title = "EXP", color = Color3.fromRGB(98, 200, 255),
            card = Color3.fromRGB(13, 33, 71), prefix = ""},
        {key = "money", title = "Money", color = Color3.fromRGB(111, 227, 154),
            card = Color3.fromRGB(12, 42, 44), prefix = "$"},
        {key = "malice", title = "Malice", color = Color3.fromRGB(255, 122, 147),
            card = Color3.fromRGB(44, 18, 48), prefix = ""},
    }

    -- nombres posibles de cada dato dentro de PlayerData
    local names = {money = "money", killerchance = "malice",
        malice = "malice", exp = "exp", xp = "exp", experience = "exp"}

    local function make(class, props, parent)
        local object = Instance.new(class)
        for key, value in pairs(props) do object[key] = value end
        object.Parent = parent
        return object
    end

    local function round(object, radius)
        make("UICorner", {CornerRadius = UDim.new(0, radius)}, object)
    end

    local function text(parent, props)
        props.BackgroundTransparency = 1
        props.Font = props.Font or Enum.Font.GothamBold
        return make("TextLabel", props, parent)
    end

    -- solo suma lo que sube (gastar dinero o perder malicia no resta)
    local function read()
        local data = LocalPlayer:FindFirstChild("PlayerData")
        if not data then return end

        local function track(object, id, name, raw)
            local key = names[string.lower(name)]

            -- la EXP se guarda con el nombre del personaje:
            -- PlayerData.Purchased.Survivors.Chance = 11366
            local folder = object.Parent
            if id == "Value" and folder
                and (folder.Name == "Survivors" or folder.Name == "Killers")
                and folder.Parent and folder.Parent.Name == "Purchased" then
                key = "exp"
            end

            local now = key and tonumber(raw)
            if not now then return end

            local stat = stats[key]
            stat.found = true

            seen[object] = seen[object] or {}
            local before = seen[object][id]
            if before then
                local gain = now - before
                if gain > 0 then
                    stat.total += gain
                    stat.last = gain
                end
            end
            seen[object][id] = now
        end

        for _, object in ipairs(data:GetDescendants()) do
            if object:IsA("ValueBase") then
                track(object, "Value", object.Name, object.Value)
            end
            for name, raw in pairs(object:GetAttributes()) do
                track(object, name, name, raw)
            end
        end
    end

    -- hay partida mientras exista el mapa en Ingame
    local function inMatch()
        local map = workspace:FindFirstChild("Map")
        local ingame = map and map:FindFirstChild("Ingame")
        return ingame ~= nil and ingame:FindFirstChild("Map") ~= nil
    end

    local function resetTotals()
        for _, stat in pairs(stats) do
            stat.total, stat.last = 0, 0
        end
    end

    local function format(number, prefix)
        return prefix .. tostring(math.floor(number * 100 + 0.5) / 100)
    end

    local function destroy()
        running = false
        if gui then gui:Destroy() gui = nil end
    end

    local function create()
        destroy()
        table.clear(seen)
        for _, item in ipairs(order) do
            stats[item.key] = {total = 0, last = 0, found = false}
        end

        gui = Instance.new("ScreenGui")
        gui.Name = "NightfallSession"
        gui.ResetOnSpawn = false
        gui.DisplayOrder = 997
        local ok = pcall(function()
            gui.Parent = gethui and gethui() or game:GetService("CoreGui")
        end)
        if not ok then gui.Parent = LocalPlayer:WaitForChild("PlayerGui") end

        local main = make("Frame", {
            Size = UDim2.fromOffset(186, 70),
            Position = UDim2.new(0, 12, 0.3, 0),
            BackgroundColor3 = Color3.fromRGB(7, 13, 34),
            BorderSizePixel = 0,
            Active = true,
        }, gui)
        round(main, 10)
        make("UIStroke", {Color = Color3.fromRGB(0, 110, 255), Thickness = 1.5}, main)

        -- el titulo no tiene fondo propio, asi las esquinas quedan redondas
        local header = make("Frame", {
            Size = UDim2.new(1, 0, 0, 22),
            BackgroundTransparency = 1,
            Active = true,
        }, main)

        text(header, {Text = "NIGHTFALL", TextSize = 11,
            TextColor3 = Color3.fromRGB(234, 244, 255),
            Position = UDim2.fromOffset(8, 0), Size = UDim2.new(1, -34, 1, 0),
            TextXAlignment = Enum.TextXAlignment.Left})

        local mini = make("TextButton", {Text = "-", TextSize = 18,
            Font = Enum.Font.GothamBold, BackgroundTransparency = 1,
            TextColor3 = Color3.fromRGB(143, 180, 240),
            Position = UDim2.new(1, -28, 0, 0),
            Size = UDim2.fromOffset(28, 22)}, header)

        local body = make("Frame", {
            Position = UDim2.fromOffset(0, 22),
            Size = UDim2.new(1, 0, 0, 48),
            BackgroundTransparency = 1,
        }, main)

        local small = false
        mini.Activated:Connect(function()
            small = not small
            body.Visible = not small
            main.Size = UDim2.fromOffset(186, small and 22 or 70)
            mini.Text = small and "+" or "-"
        end)

        local labels = {}
        for index, item in ipairs(order) do
            local card = make("Frame", {
                Position = UDim2.fromOffset(6 + (index - 1) * 60, 0),
                Size = UDim2.fromOffset(54, 42),
                BackgroundColor3 = item.card,
                BorderSizePixel = 0,
            }, body)
            round(card, 7)

            text(card, {Text = item.title, TextSize = 10, TextColor3 = item.color,
                Position = UDim2.fromOffset(0, 2), Size = UDim2.new(1, 0, 0, 12)})

            labels[item.key] = {
                total = text(card, {TextSize = 14, TextColor3 = item.color,
                    Position = UDim2.fromOffset(0, 14),
                    Size = UDim2.new(1, 0, 0, 15)}),
                last = text(card, {TextSize = 9, Font = Enum.Font.Gotham,
                    TextColor3 = Color3.fromRGB(157, 179, 221),
                    Position = UDim2.fromOffset(0, 29),
                    Size = UDim2.new(1, 0, 0, 11)}),
            }
        end

        -- arrastrar desde el titulo
        local dragging, startInput, startPos = nil, nil, nil
        header.InputBegan:Connect(function(input)
            if input.UserInputType == Enum.UserInputType.Touch
                or input.UserInputType == Enum.UserInputType.MouseButton1 then
                dragging, startInput, startPos = input, input.Position, main.Position
                input.Changed:Connect(function()
                    if input.UserInputState == Enum.UserInputState.End then
                        dragging = nil
                    end
                end)
            end
        end)
        header.InputChanged:Connect(function(input)
            if dragging and (input == dragging
                or input.UserInputType == Enum.UserInputType.MouseMovement) then
                local delta = input.Position - startInput
                main.Position = UDim2.new(startPos.X.Scale, startPos.X.Offset + delta.X,
                    startPos.Y.Scale, startPos.Y.Offset + delta.Y)
            end
        end)

        running = true
        local current = gui
        local playing, resetAt = inMatch(), nil

        task.spawn(function()
            while running and gui == current do
                pcall(read)

                -- reinicia al empezar una partida y poco despues de volver al lobby
                local now = inMatch()
                if now ~= playing then
                    playing = now
                    if now then
                        resetTotals()
                        resetAt = nil
                    else
                        resetAt = os.clock() + 8
                    end
                end
                if resetAt and os.clock() >= resetAt then
                    resetTotals()
                    resetAt = nil
                end

                for _, item in ipairs(order) do
                    local stat, label = stats[item.key], labels[item.key]
                    label.total.Text = stat.found
                        and format(stat.total, item.prefix) or "?"
                    label.last.Text = stat.last > 0
                        and ("+" .. format(stat.last, item.prefix)) or "-"
                end
                task.wait(1)
            end
        end)
    end

    box:AddToggle("SessionPanel", {
        Text = "Session Panel",
        Tooltip = "EXP, money and malice earned in the current match.",
        Default = false,
        Callback = function(Value)
            if Value then create() else destroy() end
        end,
    })

    box:AddToggle("PerformanceMode", {
        Text = "Performance Mode (Coming soon)",
        Default = false,
        Disabled = true,
        DisabledTooltip = "Coming soon",
    })

    pcall(function() Library:OnUnload(destroy) end)
end)()

local NotifyGroup = SettingsTab:AddLeftGroupbox("Notifications")

NotifyGroup:AddToggle("NotifyCustom", {
    Text = "Notifications [Custom]",
    Tooltip = "Off uses the menu's normal notifications.",
    Default = true,

    Callback = function(Value)
        NotifySettings.Custom = Value
    end,
})

NotifyGroup:AddSlider("NotifyTime", {
    Text = "Duration (s)",
    Default = NotifySettings.Time,
    Min = 1,
    Max = 10,
    Rounding = 0,

    Callback = function(Value)
        NotifySettings.Time = Value
    end,
})

pcall(function()
    NotifyGroup:AddLabel("Border Color"):AddColorPicker("NotifyBorderColor", {
        Default = NotifySettings.BorderColor,
        Title = "Border Color",

        Callback = function(Value)
            NotifySettings.BorderColor = Value
        end,
    })
end)

NotifyGroup:AddButton({
    Text = "Test Notification",

    Func = function()
        NotifyFn("This is what a notification looks like.")
    end,
})

--==================================================
-- UI SETTINGS DE OBSIDIAN (menu, tema, configs)
--==================================================

local MenuGroup = SettingsTab:AddRightGroupbox("Menu", "wrench")

pcall(function()
    MenuGroup:AddToggle("KeybindMenuOpen", {
        Default = Library.KeybindFrame and Library.KeybindFrame.Visible or false,
        Text = "Open Keybind Menu",

        Callback = function(Value)
            if Library.KeybindFrame then
                Library.KeybindFrame.Visible = Value
            end
        end,
    })
end)

pcall(function()
    MenuGroup:AddToggle("ShowCustomCursor", {
        Text = "Custom Cursor",
        Default = true,

        Callback = function(Value)
            Library.ShowCustomCursor = Value
        end,
    })
end)

pcall(function()
    MenuGroup:AddDropdown("NotificationSide", {
        Values = {"Left", "Right"},
        Default = "Right",
        Text = "Notification Side",

        Callback = function(Value)
            Library:SetNotifySide(Value)
        end,
    })
end)

pcall(function()
    MenuGroup:AddDropdown("DPIDropdown", {
        Values = {"50%", "75%", "100%", "125%", "150%", "175%", "200%"},
        Default = "100%",
        Text = "Menu Size (DPI)",

        Callback = function(Value)
            Value = Value:gsub("%%", "")
            Library:SetDPIScale(tonumber(Value))
        end,
    })
end)

MenuGroup:AddDivider()

pcall(function()
    MenuGroup:AddLabel("Menu Keybind"):AddKeyPicker("MenuKeybind", {
        Default = "RightControl",
        NoUI = true,
        Text = "Menu Keybind",
    })

    Library.ToggleKeybind = Library.Options.MenuKeybind
end)

-- IDIOMA: se guarda y el script se cierra y vuelve a cargar
;(function()
    local current = "English"
    pcall(function()
        if isfile and isfile("NightfallHub/language.txt") then
            current = readfile("NightfallHub/language.txt")
        elseif getgenv and getgenv().NightfallLanguage then
            current = getgenv().NightfallLanguage
        end
    end)
    Library.HubLanguage = current == "Español" and "Español" or "English"

    local reloading = false

    MenuGroup:AddDropdown("HubLanguage", {
        Text = "Language / Idioma",
        Values = {"English", "Español"},
        Default = Library.HubLanguage,
        Callback = function(value)
            if reloading or not value or value == Library.HubLanguage then return end
            reloading = true

            pcall(function()
                if getgenv then getgenv().NightfallLanguage = value end
                if writefile then
                    if makefolder and isfolder and not isfolder("NightfallHub") then
                        makefolder("NightfallHub")
                    end
                    writefile("NightfallHub/language.txt", value)
                end
            end)

            task.spawn(function()
                -- apagar todo antes de cerrar para que no quede nada corriendo
                for _, toggle in pairs(Library.Toggles) do
                    if toggle.Value then
                        pcall(function() toggle:SetValue(false) end)
                    end
                end
                task.wait(0.5)
                Library:Unload()
                task.wait(1)
                NightfallMain()
            end)
        end,
    })
end)()

MenuGroup:AddButton("Unload Script", function()
    Library:Unload()
end)

local addonsOk, addonsErr = pcall(function()
    local ThemeManager = loadstring(game:HttpGet(repo .. "addons/ThemeManager.lua"))()
    local SaveManager = loadstring(game:HttpGet(repo .. "addons/SaveManager.lua"))()

    ThemeManager:SetLibrary(Library)
    SaveManager:SetLibrary(Library)

    SaveManager:IgnoreThemeSettings()
    SaveManager:SetIgnoreIndexes({"MenuKeybind", "HubLanguage"})

    ThemeManager:SetFolder("NightfallHub")
    SaveManager:SetFolder("NightfallHub/Forsaken")

    ThemeManager:SetDefaultTheme({
        FontColor = Color3.new(1, 1, 1),
        MainColor = Color3.fromRGB(14, 22, 44),
        AccentColor = Library.HubAccent,
        BackgroundColor = Color3.fromRGB(6, 10, 24),
        OutlineColor = Color3.fromRGB(30, 58, 110),
    })
    ThemeManager.BuiltInThemes["Default"][2].BackgroundImage = Library.HubBackground
    Library.Scheme.BackgroundImage = Library.HubBackground

    SaveManager:BuildConfigSection(SettingsTab)
    ThemeManager:ApplyToTab(SettingsTab)

    -- si el usuario no guardo un tema propio, pone el fondo del hub
    local _, hasSavedTheme = ThemeManager:GetDefaultTheme()
    if not hasSavedTheme and Library.Options.BackgroundImage then
        Library.Options.BackgroundImage:SetValue(Library.HubBackground)
    end

    SaveManager:LoadAutoloadConfig()
end)

if not addonsOk then
    warn("[NIGHTFALL HUB] Themes/configs unavailable:", addonsErr)
end

print(ScriptInfo.Name .. " v" .. ScriptInfo.Version .. " loaded.")

NotifyFn("v" .. ScriptInfo.Version .. " loaded successfully.")


--==================================================
-- TRADUCCION AL ESPANOL (cambia los textos del menu)
--==================================================

;(function()
    if Library.HubLanguage ~= "Español" or not Library.ScreenGui then return end

    local ES = {
        ["Home"] = "Inicio",
        ["Updates"] = "Novedades",
        ["Survivors"] = "Supervivientes",
        ["Auto"] = "Automático",
        ["Stamina"] = "Resistencia",
        ["Farm"] = "Farm",
        ["Settings"] = "Configuración",
        ["Copy Invite"] = "Copiar Invitación",
        ["Perfect Shot"] = "Disparo Perfecto",
        ["Skin Scanner"] = "Detector de Skins",
        ["One Shot Time [Min]"] = "Duración del Disparo [Mín.]",
        ["One Shot Time [Max]"] = "Duración del Disparo [Máx.]",
        ["Aim Speed"] = "Velocidad de Apuntado",
        ["One Shot Lead (ms)"] = "Anticipación de Disparo (ms)",
        ["One Shot Range"] = "Alcance de Disparo",
        ["Final Snap"] = "Ajuste Final",
        ["Turn Anticipation"] = "Anticipación de Giro",
        ["Slash Aimlock"] = "Aimlock Slash",
        ["Max distance"] = "Distancia máxima",
        ["Lock time"] = "Tiempo de fijado",
        ["Auto Slash"] = "Corte Automático",
        ["Distance"] = "Distancia",
        ["Debug"] = "Depuración",
        ["Lock"] = "Fijado",
        ["Targeting"] = "Objetivos",
        ["Killer Aimlock"] = "Aimlock de Asesinos",
        ["Aimlock Button"] = "Botón de Aimlock",
        ["Aimlock [Body]"] = "Aimlock [Cuerpo]",
        ["Aimlock [Camera]"] = "Aimlock [Cámara]",
        ["Button Size"] = "Tamaño del Botón",
        ["Button Color [Off]"] = "Color del Botón [Apagado]",
        ["Button Color [On]"] = "Color del Botón [Encendido]",
        ["Killer Only"] = "Solo si eres Asesino",
        ["Body Speed"] = "Velocidad del Cuerpo",
        ["Camera Speed"] = "Velocidad de Cámara",
        ["Camera Distance"] = "Distancia de Cámara",
        ["Base Prediction (ms)"] = "Predicción Base (ms)",
        ["Ping Fix"] = "Corrección de Ping",
        ["Ping Fix [%]"] = "Corrección de Ping [%]",
        ["Max Range (studs)"] = "Alcance Máximo (studs)",
        ["Target Mode"] = "Modo de Objetivo",
        ["Aimlock Part"] = "Parte a Apuntar",
        ["On-Screen Only"] = "Solo en Pantalla",
        ["Wall Check"] = "Detección de Paredes",
        ["Auto Raging Pace"] = "Raging Pace Automático",
        ["Ability range"] = "Alcance de Habilidad",
        ["Far range"] = "Alcance Lejano",
        ["Info"] = "Información",
        ["Style"] = "Estilo",
        ["ESP [Killers]"] = "ESP [Asesinos]",
        ["ESP [Survivors]"] = "ESP [Supervivientes]",
        ["ESP [Generators]"] = "ESP [Generadores]",
        ["ESP [Medkits]"] = "ESP [Botiquines]",
        ["ESP [Bloxy Colas]"] = "ESP [Bebidas Bloxy]",
        ["ESP [Gifts]"] = "ESP [Regalos]",
        ["ESP [Hallucinations] Noli"] = "ESP [Alucinaciones] Noli",
        ["ESP [Minions]"] = "ESP [Esbirros]",
        ["ESP [Traps]"] = "ESP [Trampas]",
        ["ESP [Traps] John Doe"] = "ESP [Trampas] John Doe",
        ["Scan Rate (s)"] = "Frecuencia de Escaneo (s)",
        ["Role"] = "Rol",
        ["Username"] = "Usuario",
        ["Body Highlight"] = "Resaltado del Personaje",
        ["Text Size"] = "Tamaño del Texto",
        ["Color Killer"] = "Color Asesino",
        ["Color Survivor"] = "Color Superviviente",
        ["Generator at start"] = "Generador al inicio",
        ["Generator at half"] = "Generador a la mitad",
        ["Generator complete"] = "Generador completo",
        ["Medkit Color"] = "Color Botiquín",
        ["Color Bloxy Cola"] = "Color Bebida Bloxy",
        ["Gift Color"] = "Color Regalo",
        ["Border Color"] = "Color del Borde",
        ["Hallucination Color"] = "Color de Alucinaciones",
        ["Color Traps [Taph]"] = "Color Trampas [Taph]",
        ["Color Traps [John Doe]"] = "Color Trampas [John Doe]",
        ["Stamina [Infinite]"] = "Resistencia [Infinita]",
        ["Stamina [Custom]"] = "Resistencia [Personalizada]",
        ["Max Stamina"] = "Resistencia Máxima",
        ["Drain Rate"] = "Gasto",
        ["Regen Rate"] = "Recuperación",
        ["Run Speed"] = "Velocidad al Correr",
        ["Farm Settings"] = "Ajustes de Farm",
        ["Farm Regalos"] = "Farmear Regalos",
        ["Teleport wait"] = "Espera al teletransportar",
        ["Interact wait"] = "Espera al interactuar",
        ["Tries per gift"] = "Intentos por regalo",
        ["Rescan time"] = "Tiempo de reescaneo",
        ["Height"] = "Altura",
        ["Extras"] = "Extras",
        ["Session Panel"] = "Panel de Sesión",
        ["Performance Mode (Coming soon)"] = "Modo de Rendimiento (Próximamente)",
        ["Notifications"] = "Notificaciones",
        ["Notifications [Custom]"] = "Notificaciones [Personalizadas]",
        ["Duration (s)"] = "Duración (s)",
        ["Test Notification"] = "Probar Notificación",
        ["Menu"] = "Menú",
        ["Open Keybind Menu"] = "Abrir Menú de Atajos",
        ["Custom Cursor"] = "Cursor Personalizado",
        ["Notification Side"] = "Lado de Notificaciones",
        ["Menu Size (DPI)"] = "Tamaño del Menú (DPI)",
        ["Menu Keybind"] = "Tecla del Menú",
        ["Unload Script"] = "Cerrar Script",
        ["Coming soon"] = "Próximamente",
        ["Removed"] = "Quitado",
        ["Coming in v0.4"] = "Próximo en v0.4",
        ["Bug Fixes"] = "Errores Arreglados",
        ["Themes"] = "Temas",
        ["Configuration"] = "Configuración guardada",
        ["A generator was completed!"] = "¡Se completó un generador!",
        ["GENERATOR"] = "GENERADOR",
        ["Survivors, Killers, ESP and Stamina in a single menu."] = "Supervivientes, Asesinos, ESP y Resistencia en un solo menú.",
        ["Language switch: English, Spanish and more."] = "Cambio de idioma: inglés, español y más.",
        ["- Fixed Shedletsky Aimlock"] = "- Arreglado el Aimlock de Shedletsky",
        ["No bug fixes yet. Fixed bugs will be listed here."] = "Todavía no hay errores arreglados. Aquí saldrán.",
    }

    local function translate(text)
        if ES[text] then return ES[text] end
        local welcome = string.match(text, "^Welcome to (.+)%.$")
        if welcome then return "Bienvenido a " .. welcome .. "." end
        local version = string.match(text, "^Version (.+)$")
        if version then return "Versión " .. version end
        return nil
    end

    local function hook(object)
        if not (object:IsA("TextLabel") or object:IsA("TextButton")) then return end

        local function apply()
            local new = translate(object.Text)
            if new and new ~= object.Text then object.Text = new end
        end

        apply()
        object:GetPropertyChangedSignal("Text"):Connect(apply)
    end

    for _, object in ipairs(Library.ScreenGui:GetDescendants()) do
        hook(object)
    end
    Library.ScreenGui.DescendantAdded:Connect(hook)
end)()

end

NightfallMain()
