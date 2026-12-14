-- Asticot Mode : menu en jeu pour LOCKDOWN Protocol (code Lua injecte par AsticotLauncher)
--
-- Une fenetre a barre laterale, des pages a sous-onglets :
--   TOI          Camera : champ de vision (partout) ; 3e personne, camera libre et spectateur (suivre un autre
--                         joueur) au lobby ou quand on est mort
--                Style : couleur (dont une couleur perso), taille, opacite, position ; profils de reglages
--   SESSION      Session : etat de la partie, hote, carte, ton Steam ID, chrono et parties jouees, versions
--                Joueurs : tableau (Steam ID, nom, ping, hote), joueurs marques (alerte quand ils arrivent) et
--                          notes sur les joueurs (sur ce PC) ; noms au-dessus des tetes au lobby ou quand on est
--                          mort, jamais les roles
--                Journal : les derniers messages du menu
--   ASTICOT MODE Touches, mises a jour, retirer du jeu, desinstaller
--
-- Rien n'est installe dans le dossier Mods du jeu : le launcher donne ce fichier a son petit chargeur,
-- qui l'execute quand on clique sur JOUER et l'arrete quand on le retire (ou quand le jeu se ferme).
-- Le launcher reste cache pendant le jeu : tout se fait ici, au clavier ou a la souris.
-- Tout reste sur ce PC : rien n'est envoye aux autres joueurs (pas de triche en partie).
-- Reglages  : %LOCALAPPDATA%\AsticotMode\config.txt (modifiables dans le menu en jeu).

local VERSION = "1.4.0"
local TAG = "[AsticotMode] "

-- Donnes par le chargeur : HOST = dossiers + ejecter(), MODE = "menu" ou "nettoyage"
local HOST, MODE = ...
if type(HOST) ~= "table" or type(HOST.base) ~= "string" or type(HOST.runtime) ~= "string" then
    print(TAG .. "ce fichier se lance avec AsticotLauncher (bouton INJECTER)\n")
    return nil
end

-- wantMouse : lu par le chargeur, qui ne transmet le clic gauche que si le menu est ouvert
local M = { version = VERSION, dead = false, wantMouse = false }

---------------------------------------------------------------------------------------------------
-- Utilitaires
---------------------------------------------------------------------------------------------------
-- journal : UE4SS.log + les derniers messages, montres dans la page Journal du menu
local LOGBUF = { n = 0 }
local function log(s)
    s = tostring(s)
    print(TAG .. s .. "\n")
    LOGBUF[#LOGBUF + 1] = os.date("%H:%M:%S") .. "   " .. s
    if #LOGBUF > 120 then table.remove(LOGBUF, 1) end
    LOGBUF.n = LOGBUF.n + 1
end

local errSeen = {}
local function errOnce(key, err)
    if errSeen[key] then return end
    errSeen[key] = true
    log("erreur (" .. tostring(key) .. ") : " .. tostring(err))
end

local function valid(o)
    if type(o) ~= "userdata" then return false end
    local ok, r = pcall(function() return o:IsValid() end)
    return ok and r == true
end

local function same(a, b)
    if not (valid(a) and valid(b)) then return false end
    return a:GetAddress() == b:GetAddress()
end

local function clamp(v, lo, hi) if v < lo then return lo end if v > hi then return hi end return v end
local function round(v) return math.floor(v + 0.5) end

-- coupe un texte UTF-8 a n octets au plus sans casser une lettre accentuee
local function cut(s, n)
    if #s <= n then return s end
    local i = n - 1
    while i > 0 do
        local b = s:byte(i + 1)
        if b < 0x80 or b >= 0xC0 then break end
        i = i - 1
    end
    return s:sub(1, i) .. "…"
end

local BASE, RUNTIME = HOST.base, HOST.runtime
local CONFIG_PATH = BASE .. "\\config.txt"
local COMMANDS_PATH = RUNTIME .. "\\commandes.txt"
local INFOS_PATH = RUNTIME .. "\\infos.txt"

local function readFile(p)
    local f = io.open(p, "r")
    if not f then return nil end
    local t = f:read("*a")
    f:close()
    return t
end
local function writeFile(p, t)
    local f = io.open(p, "w")
    if not f then return false end
    f:write(t)
    f:close()
    return true
end
local function fileExists(p)
    local f = io.open(p, "r")
    if f then f:close() return true end
    return false
end

-- Infos du launcher : dossier Mods du jeu et touches deja prises par les autres mods
local INFO = { mods = nil, taken = {} }
local function loadInfos()
    local t = readFile(INFOS_PATH)
    if not t then return end
    for line in (t .. "\n"):gmatch("([^\r\n]*)\r?\n") do
        local k, v = line:match("^%s*([%w_]+)%s*=%s*(.-)%s*$")
        if k == "mods" and v ~= "" then
            INFO.mods = v
        elseif k == "prise" then
            local key, who = v:match("^(%S+)%s+(.+)$")
            if key then INFO.taken[key:upper()] = who end
        end
    end
end

-- Un autre mod UE4SS est-il actif ? (enabled.txt dans son dossier, ou "Nom : 1" dans mods.txt)
local function modActive(name)
    if not INFO.mods then return false end
    if fileExists(INFO.mods .. "\\" .. name .. "\\enabled.txt") then return true end
    local mods = readFile(INFO.mods .. "\\mods.txt") or ""
    for line in (mods .. "\n"):gmatch("([^\r\n]*)\r?\n") do
        local n, v = line:match("^%s*([^:;]-)%s*:%s*(%d)")
        if n == name and v == "1" then return true end
    end
    return false
end

---------------------------------------------------------------------------------------------------
-- Objets du jeu (trouves au besoin, gardes en cache)
---------------------------------------------------------------------------------------------------
local PATHS = {
    GS = "/Script/Engine.Default__GameplayStatics",
    KSL = "/Script/Engine.Default__KismetSystemLibrary",
    WLL = "/Script/UMG.Default__WidgetLayoutLibrary",
    FL = "/Game/Other/FunctionLibrary.Default__FunctionLibrary_C",
    Mec = "/Game/Character/Mec.Mec_C",
    CamActor = "/Script/Engine.CameraActor",
    SkM = "/Script/Engine.SkeletalMeshComponent",
    Scene = "/Script/Engine.SceneComponent",
    Prim = "/Script/Engine.PrimitiveComponent",
    TplBody = "/Game/Character/Mec.Mec_C:SkM Body_GEN_VARIABLE",
    TplHead = "/Game/Character/Mec.Mec_C:SkM Head_GEN_VARIABLE",
    TplOrient = "/Game/Character/Mec.Mec_C:Orientation_GEN_VARIABLE",
    UserWidget = "/Script/UMG.UserWidget",
    WidgetTree = "/Script/UMG.WidgetTree",
    CanvasPanel = "/Script/UMG.CanvasPanel",
    TextBlock = "/Script/UMG.TextBlock",
    Border = "/Script/UMG.Border",
    VerticalBox = "/Script/UMG.VerticalBox",
    HorizontalBox = "/Script/UMG.HorizontalBox",
    SizeBox = "/Script/UMG.SizeBox",
    Button = "/Script/UMG.Button",
    Image = "/Script/UMG.Image",
    Overlay = "/Script/UMG.Overlay",
    WBL = "/Script/UMG.Default__WidgetBlueprintLibrary",
    KRL = "/Script/Engine.Default__KismetRenderingLibrary",
    SU = "/Script/SteamCorePro.Default__SteamUtilities",
}
local objCache = {}
local function obj(key)
    local o = objCache[key]
    if valid(o) then return o end
    o = StaticFindObject(PATHS[key])
    if valid(o) then objCache[key] = o return o end
    return nil
end

local fnames = {}
local function FN(s)
    local f = fnames[s]
    if not f then f = FName(s) fnames[s] = f end
    return f
end

local function nameOf(o)
    local n = ""
    pcall(function() n = o:GetFName():ToString() end)
    return n
end

-- composants d'un acteur, par classe (tableau Lua) ; 2e valeur : d'ou ils viennent (pour les essais)
local function componentsOf(actor, classKey)
    local out, seen, src = {}, {}, nil
    local cls = obj(classKey)
    local function add(c, tag)
        if not valid(c) then return end
        local a = c:GetAddress()
        if seen[a] then return end
        local isA = true
        if cls then pcall(function() isA = c:IsA(cls) end) end
        if isA then
            seen[a] = true
            out[#out + 1] = c
            src = src or tag
        end
    end
    local function addArray(arr, tag)
        local n = 0
        pcall(function() n = #arr end)
        for i = 1, n do
            local ok, c = pcall(function() return arr[i] end)
            if ok then add(c, tag) end
        end
    end
    pcall(function() addArray(actor.BlueprintCreatedComponents, "bp") end)
    pcall(function() addArray(actor.InstanceComponents, "instance") end)
    pcall(function() add(actor.Mesh, "mesh") end)
    if #out == 0 and cls then
        pcall(function() addArray(actor:K2_GetComponentsByClass(cls), "classe") end)
    end
    return out, src
end

-- noms des champs (avec leur suffixe) dans les structures d'apparence du jeu
local APP_COLOR = "Color_2_BC286D734CE5B66D24EAAD8FC0A2F932"
local APP_CUSTOM = "Custom_5_D7B1DF8B4ADBED24778DC6B5C3BC0F6A"
local SK = {
    Body = "Body_9_7CCCDA5742FC3FF96CB1F29538AF21CE", Head = "Head_10_47E8AE4E42403C1D46C62FBCFA5D3559",
    Face = "Face_11_58F6737E461EB2AE611317BBBE221A20", PatchRound = "PatchRound_21_295D26764B5AD99AABD1619CB5FDD3DF",
    PatchSquare = "PatchSquare_23_A04787EB496462C53541E5912E58D466", Color = "Color_8_10233C2342639ABAB83BF39047D25F64",
    Tone = "Skin_27_B3C8B53C44F292766F254E84D75595B7",
}

local GAME_FOV = 103
local ID_TF = { Rotation = { X = 0, Y = 0, Z = 0, W = 1 }, Translation = { X = 0, Y = 0, Z = 0 }, Scale3D = { X = 1, Y = 1, Z = 1 } }
local UP = { X = 0, Y = 0, Z = 1 }
local NOCOL = { R = 0, G = 0, B = 0, A = 0 }

local function vadd(a, b, k) k = k or 1 return { X = a.X + b.X * k, Y = a.Y + b.Y * k, Z = a.Z + b.Z * k } end
local function vdist(a, b) return math.sqrt((a.X - b.X) ^ 2 + (a.Y - b.Y) ^ 2 + (a.Z - b.Z) ^ 2) end
local function fwdOf(pitch, yaw)
    local p, y = math.rad(pitch), math.rad(yaw)
    return { X = math.cos(p) * math.cos(y), Y = math.cos(p) * math.sin(y), Z = math.sin(p) }
end
local function rightOf(yaw)
    local y = math.rad(yaw)
    return { X = -math.sin(y), Y = math.cos(y), Z = 0 }
end

---------------------------------------------------------------------------------------------------
-- Touches
---------------------------------------------------------------------------------------------------
local KEY_CHOICES = { "TAB", "F1", "F2", "F3", "F4", "F5", "F6", "F7", "F8", "F9", "F10", "F11", "F12",
    "INS", "DEL", "HOME", "END", "PAGE_UP", "PAGE_DOWN",
    "NUM_ZERO", "NUM_ONE", "NUM_TWO", "NUM_THREE", "NUM_FOUR", "NUM_FIVE", "NUM_SIX", "NUM_SEVEN", "NUM_EIGHT", "NUM_NINE" }
local KEY_OK = {}
for _, k in ipairs(KEY_CHOICES) do if Key[k] ~= nil then KEY_OK[k] = true end end
local NAV = { UP_ARROW = true, DOWN_ARROW = true, LEFT_ARROW = true, RIGHT_ARROW = true, RETURN = true, BACKSPACE = true }
local KEY_FIELDS = { "touche_menu", "touche_3p", "touche_libre", "touche_esp", "touche_spec" }

local PRETTY = { TAB = "Tab", INS = "Inser", DEL = "Suppr", HOME = "Début", END = "Fin", PAGE_UP = "Page préc.", PAGE_DOWN = "Page suiv." }
for i, n in ipairs({ "ZERO", "ONE", "TWO", "THREE", "FOUR", "FIVE", "SIX", "SEVEN", "EIGHT", "NINE" }) do
    PRETTY["NUM_" .. n] = "Pavé " .. (i - 1)
end
local function pretty(k)
    if k == nil or k == "" then return "aucune" end
    return PRETTY[k] or k
end

---------------------------------------------------------------------------------------------------
-- Reglages (config.txt)
---------------------------------------------------------------------------------------------------
local DEFAULTS = {
    { "touche_menu", "TAB", "touche qui ouvre / ferme le menu" },
    { "touche_3p", "F3", "touche rapide : 3e personne (vide = aucune)" },
    { "touche_libre", "F4", "touche rapide : camera libre (vide = aucune)" },
    { "touche_esp", "F7", "touche rapide : noms des joueurs (vide = aucune)" },
    { "touche_spec", "", "touche rapide : spectateur (vide = aucune)" },
    { "fov_actif", "0", "1 = utiliser le champ de vision ci-dessous, 0 = celui du jeu (103)" },
    { "fov", "103", "champ de vision, de 60 a 150" },
    { "tp_vue", "dos", "3e personne : dos ou face" },
    { "tp_distance", "230", "3e personne : distance (cm)" },
    { "tp_hauteur", "25", "3e personne : hauteur (cm)" },
    { "tp_epaule", "35", "3e personne : decalage d'epaule (cm, negatif = a gauche)" },
    { "avatar", "auto", "apparence en 3e personne : auto, 1.6.1 ou ancien" },
    { "libre_vitesse", "700", "camera libre : vitesse (cm/s), Maj = x3" },
    { "libre_sensibilite", "0.12", "camera libre : sensibilite de la souris" },
    { "esp_distance", "150", "noms des joueurs : distance maximale (m)" },
    { "spec_distance", "300", "spectateur : distance derriere le joueur suivi (cm)" },
    { "spec_hauteur", "40", "spectateur : hauteur (cm)" },
    { "menu_pos", "centre", "position du menu : gauche, centre ou droite" },
    { "menu_x", "40", "ecart au bord de l'ecran (gauche ou droite) et en haut" },
    { "menu_y", "120", "" },
    { "theme", "rose", "couleur du menu : rose, rouge, menthe, or, lavande, ciel ou perso" },
    { "theme_r", "242", "couleur perso (theme = perso) : rouge, vert et bleu, de 0 a 255" },
    { "theme_g", "132", "" },
    { "theme_b", "165", "" },
    { "menu_taille", "100", "taille du menu, de 70 a 140 (%)" },
    { "menu_opacite", "97", "opacite du fond du menu, de 60 a 100 (%)" },
}
local NUMERIC = { fov = true, fov_actif = true, tp_distance = true, tp_hauteur = true, tp_epaule = true,
    libre_vitesse = true, libre_sensibilite = true, esp_distance = true, menu_x = true, menu_y = true,
    menu_taille = true, menu_opacite = true, spec_distance = true, spec_hauteur = true,
    theme_r = true, theme_g = true, theme_b = true }
local THEME_IDS = { rose = true, rouge = true, menthe = true, ["or"] = true, lavande = true, ciel = true, perso = true }

local cfg = {}
local cfgText = nil
local cfgDirty = false

local function setDefaults()
    for _, d in ipairs(DEFAULTS) do cfg[d[1]] = NUMERIC[d[1]] and tonumber(d[2]) or d[2] end
end

local function sanitize()
    cfg.fov = clamp(round(cfg.fov), 60, 150)
    cfg.fov_actif = (cfg.fov_actif == 1) and 1 or 0
    cfg.tp_vue = (cfg.tp_vue == "face") and "face" or "dos"
    cfg.tp_distance = clamp(round(cfg.tp_distance), 60, 800)
    cfg.tp_hauteur = clamp(round(cfg.tp_hauteur), -150, 300)
    cfg.tp_epaule = clamp(round(cfg.tp_epaule), -200, 200)
    if cfg.avatar ~= "1.6.1" and cfg.avatar ~= "ancien" then cfg.avatar = "auto" end
    cfg.libre_vitesse = clamp(round(cfg.libre_vitesse), 100, 5000)
    cfg.libre_sensibilite = clamp(cfg.libre_sensibilite, 0.01, 2)
    cfg.esp_distance = clamp(round(cfg.esp_distance), 10, 1000)
    cfg.spec_distance = clamp(round(cfg.spec_distance), 100, 1000)
    cfg.spec_hauteur = clamp(round(cfg.spec_hauteur), -100, 300)
    cfg.theme_r = clamp(round(cfg.theme_r), 0, 255)
    cfg.theme_g = clamp(round(cfg.theme_g), 0, 255)
    cfg.theme_b = clamp(round(cfg.theme_b), 0, 255)
    if cfg.menu_pos ~= "centre" and cfg.menu_pos ~= "droite" then cfg.menu_pos = "gauche" end
    cfg.menu_x = clamp(round(cfg.menu_x), 0, 3000)
    cfg.menu_y = clamp(round(cfg.menu_y), 0, 2000)
    cfg.theme = tostring(cfg.theme or ""):lower()
    if not THEME_IDS[cfg.theme] then cfg.theme = "rose" end
    cfg.menu_taille = clamp(round(cfg.menu_taille), 70, 140)
    cfg.menu_opacite = clamp(round(cfg.menu_opacite), 60, 100)
    for _, k in ipairs(KEY_FIELDS) do
        local v = tostring(cfg[k] or ""):upper():gsub("%s", "")
        if v ~= "" and not KEY_OK[v] then v = "" end
        cfg[k] = v
    end
    if cfg.touche_menu == "" then cfg.touche_menu = "TAB" end
    -- une touche rapide identique a celle du menu ne servirait a rien
    for _, k in ipairs({ "touche_3p", "touche_libre", "touche_esp", "touche_spec" }) do
        if cfg[k] == cfg.touche_menu then cfg[k] = "" end
    end
end

local function parseConfig(text)
    setDefaults()
    for line in (text .. "\n"):gmatch("([^\r\n]*)\r?\n") do
        local k, v = line:match("^%s*([%w_]+)%s*=%s*(.-)%s*$")
        if k and cfg[k] ~= nil then
            if NUMERIC[k] then
                local n = tonumber((v:gsub(",", ".")))
                if n then cfg[k] = n end
            else
                cfg[k] = v
            end
        end
    end
    sanitize()
end

local function configText()
    local out = { "# Asticot Mode " .. VERSION .. " - reglages",
        "# Modifiables dans le menu en jeu (ou ici). Pris en compte en jeu en 1 seconde.", "" }
    for _, d in ipairs(DEFAULTS) do
        if d[3] ~= "" then out[#out + 1] = "# " .. d[3] end
        local v = cfg[d[1]]
        if type(v) == "number" then
            if v == math.floor(v) then v = string.format("%d", math.floor(v)) else v = string.format("%.3f", v) end
        end
        out[#out + 1] = d[1] .. " = " .. tostring(v)
    end
    return table.concat(out, "\n") .. "\n"
end

setDefaults()
sanitize()

---------------------------------------------------------------------------------------------------
-- Etat
---------------------------------------------------------------------------------------------------
local S = {
    pc = nil, pawn = nil, addr = nil,
    allowed = true, inGame = false, alive = true, host = false,
    menu = false, page = 1, seg = 1, segs = {}, row = 1, armed = nil, cursorTaken = false,
    tp = false, libre = false, esp = false,
    hooked = false, skinEvent = nil, lookDirty = false,
    lpfov = false, sim = nil, dummy = nil, fovTouched = false,
    welcome = true, updAsk = nil, uninst = nil,
}
local V = {}   -- vue : camera, avatar, entree, pieces masquees
local U = {}   -- interface
local E = { targets = {}, scale = 1 }   -- noms des joueurs
-- fonctions de la 1.4 : spectateur, notes et alertes, chrono et parties, profils, couleur perso
-- (une table : le Lua d'UE4SS limite le nombre de variables locales d'un fichier)
local F = { prof = {}, lastSeen = {}, rounds = 0, t0 = os.time() }

local clock = 0
local onKey, refreshMenu, notify   -- definies plus bas

local BLOQUE = "Seulement au lobby ou quand tu es mort"

---------------------------------------------------------------------------------------------------
-- Pion local
---------------------------------------------------------------------------------------------------
local function findLocal()
    if not valid(S.pc) then
        S.pc = nil
        local any = FindFirstOf("PC_C")
        if not valid(any) then any = FindFirstOf("PlayerController") end
        if valid(any) then
            local ok, p = pcall(function() return obj("GS"):GetPlayerController(any, 0) end)
            if ok and valid(p) and p:IsLocalController() then S.pc = p end
        end
    end
    if not S.pc then return nil end
    local ok, pw = pcall(function() return S.pc:K2_GetPawn() end)
    local mec = obj("Mec")
    if ok and valid(pw) and mec and pw:IsA(mec) then return pw end
    return nil
end

-- Autorise seulement au lobby ou quand on est mort. Si l'etat ne peut pas etre lu : bloque.
local function gate()
    local p = S.pawn
    local ok1, ig = pcall(function() return p.InGame end)
    local ok2, al = pcall(function() return p.Alive end)
    local inGame = true
    if ok1 and type(ig) == "boolean" then inGame = ig else errOnce("etat partie", "InGame illisible : tout reste bloque") end
    local alive = true
    if ok2 and type(al) == "boolean" then alive = al end
    -- essais : simuler une partie au lobby (ne debloque jamais rien en vraie partie)
    if not inGame and S.fakeGate then inGame, alive = true, (S.fakeGate == "vivant") end
    return (not inGame) or (not alive), inGame, alive
end

---------------------------------------------------------------------------------------------------
-- Champ de vision
---------------------------------------------------------------------------------------------------
local function pawnFov()
    local f = GAME_FOV
    pcall(function() f = S.pawn.Camera.FieldOfView end)
    return f
end

local function applyFov(force)
    if not S.pawn then return end
    if not S.lpfov then
        local want = (cfg.fov_actif == 1) and cfg.fov or (force and (S.fovOrig or GAME_FOV) or nil)
        if want then
            pcall(function()
                local c = S.pawn.Camera
                if valid(c) and math.abs(c.FieldOfView - want) > 0.05 then
                    if S.fovOrig == nil then
                        -- valeur du jeu, gardee pour la remettre en ejectant le menu
                        local f = c.FieldOfView
                        S.fovOrig = (math.abs(f - cfg.fov) < 0.05) and GAME_FOV or f
                    end
                    c:SetFieldOfView(want)
                    S.fovTouched = true
                end
            end)
        end
    end
    if valid(V.cam) then pcall(function() V.cam.CameraComponent:SetFieldOfView(pawnFov()) end) end
end

local function setFov(n)
    if S.lpfov then notify("Le champ de vision est réglé par le mod LPFOV", 4) return end
    cfg.fov = clamp(round(n), 60, 150)
    cfg.fov_actif = 1
    cfgDirty = true
    applyFov(false)
end

local function toggleFov()
    if S.lpfov then notify("Le champ de vision est réglé par le mod LPFOV", 4) return end
    cfg.fov_actif = (cfg.fov_actif == 1) and 0 or 1
    cfgDirty = true
    applyFov(true)
end

local function restoreFov()
    if S.lpfov or not S.fovTouched or not valid(S.pawn) then return end
    pcall(function() S.pawn.Camera:SetFieldOfView(S.fovOrig or GAME_FOV) end)
    S.fovTouched = false
end

---------------------------------------------------------------------------------------------------
-- Pieces du joueur cachees pour lui seul (OwnerNoSee)
-- Vues depuis la camera d'Asticot, elles deviennent visibles : par exemple le vrai corps que garde le
-- mod LPCharacterSize (d'ou "2 bonhommes" en 3e personne). On les cache sur cet ecran seulement
-- (SetHiddenInGame n'est pas replique : les autres joueurs les voient toujours) tant que la camera
-- d'Asticot est active, avec ce qui y est accroche.
---------------------------------------------------------------------------------------------------
local function flag(c, field)
    local v = false
    pcall(function() v = c[field] == true end)
    return v
end

local function underHidden(c)
    local p = c
    for _ = 1, 8 do
        local ok, par = pcall(function() return p:GetAttachParent() end)
        if not ok or not valid(par) then return false end
        if V.parts[par:GetAddress()] then return true end
        p = par
    end
    return false
end

local function hideOwnerParts(hide)
    if hide then
        if not valid(S.pawn) or S.noFix then return end
        V.parts = V.parts or {}
        local hands
        pcall(function() hands = S.pawn["SkM Hands"] end)
        local comps = componentsOf(S.pawn, "Prim")
        local function candidate(c)
            return not V.parts[c:GetAddress()] and not same(c, V.body) and not same(c, V.head) and not same(c, hands)
                and not flag(c, "bHiddenInGame") and not flag(c, "bOnlyOwnerSee")
        end
        local function hideOne(c)
            if pcall(function() c:SetHiddenInGame(true, false) end) then V.parts[c:GetAddress()] = c end
        end
        for _, c in ipairs(comps) do
            if candidate(c) and flag(c, "bOwnerNoSee") then hideOne(c) end
        end
        for _, c in ipairs(comps) do
            if candidate(c) and underHidden(c) then hideOne(c) end
        end
    else
        for _, c in pairs(V.parts or {}) do
            if valid(c) then pcall(function() c:SetHiddenInGame(false, false) end) end
        end
        V.parts = nil
    end
end

-- l'avatar prend la taille du vrai corps (mod LPCharacterSize)
local function syncAvatarScale()
    if not valid(V.body) then return end
    local ref
    for _, c in pairs(V.parts or {}) do
        if valid(c) and nameOf(c) == "SkM Body" then ref = c break end
    end
    if not ref then return end
    pcall(function()
        local s = ref:K2_GetComponentScale()
        local cur = V.body:K2_GetComponentScale()
        if math.abs(s.X - cur.X) + math.abs(s.Y - cur.Y) + math.abs(s.Z - cur.Z) > 0.003 then
            V.body:SetWorldScale3D({ X = s.X, Y = s.Y, Z = s.Z })
        end
    end)
end

---------------------------------------------------------------------------------------------------
-- Camera separee (3e personne et camera libre)
---------------------------------------------------------------------------------------------------
local function viewIsOurs()
    if not valid(V.cam) then return false end
    local ok, vt = pcall(function() return S.pc:GetViewTarget() end)
    return ok and same(vt, V.cam)
end

local function copyPostProcess()
    if not valid(V.cam) then return end
    pcall(function()
        local comp = V.cam.CameraComponent
        comp.PostProcessSettings = S.pawn.Camera.PostProcessSettings
        comp.PostProcessBlendWeight = S.pawn.Camera.PostProcessBlendWeight
    end)
end

local function ensureCam()
    if valid(V.cam) then return true end
    local ok, err = pcall(function()
        local tf = { Rotation = { X = 0, Y = 0, Z = 0, W = 1 }, Translation = S.pawn.Camera:K2_GetComponentLocation(), Scale3D = { X = 1, Y = 1, Z = 1 } }
        local gs = obj("GS")
        -- proprietaire = le joueur : permet de la retrouver (et de la retirer) apres un rechargement des mods
        local a = gs:BeginDeferredActorSpawnFromClass(S.pawn, obj("CamActor"), tf, 1, S.pawn, 1)
        a:SetReplicates(false)
        gs:FinishSpawningActor(a, tf, 1)
        a.CameraComponent.bConstrainAspectRatio = false
        V.cam = a
        V.ignore = { a }
    end)
    if not ok then errOnce("camera", err) return false end
    copyPostProcess()
    applyFov(false)
    return true
end

local function startView()
    if not ensureCam() then return false end
    if not viewIsOurs() then
        local ok, err = pcall(function() S.pc:SetViewTargetWithBlend(V.cam, 0, 0, 0, false) end)
        if not ok then errOnce("vue", err) return false end
    end
    hideOwnerParts(true)
    return true
end

local function stopView()
    hideOwnerParts(false)
    if valid(V.cam) then
        if viewIsOurs() and valid(S.pawn) then pcall(function() S.pc:SetViewTargetWithBlend(S.pawn, 0, 0, 0, false) end) end
        pcall(function() V.cam:K2_DestroyActor() end)
    end
    V.cam = nil
end

---------------------------------------------------------------------------------------------------
-- Avatar (corps visible en 3e personne et en camera libre)
-- Le jeu retire le corps 3e personne du joueur local : on en fabrique un, pour cet ecran seulement.
---------------------------------------------------------------------------------------------------
local function ancienDetected()
    -- avec LPAncienSkin, l'hote montre l'ancien skin (Skin Set) a tout le monde
    return S.host and modActive("LPAncienSkin")
end

local function lookMode()
    if cfg.avatar == "1.6.1" or cfg.avatar == "ancien" then return cfg.avatar end
    if S.skinEvent then return S.skinEvent end
    return ancienDetected() and "ancien" or "1.6.1"
end

local function applyLook()
    if not (valid(V.body) and valid(V.head)) then return end
    local p = S.pawn
    if lookMode() == "ancien" then
        local ok, err = pcall(function()
            local s = p["Skin Set"]
            local helmet = {}
            local b = s[SK.Body]
            if valid(b) then b["Set Body"](b, V.body, s[SK.Color], s[SK.Tone], s[SK.PatchRound], s[SK.PatchSquare], helmet) end
            if helmet.R == nil then helmet = { R = 1, G = 1, B = 1, A = 1 } end
            local h = s[SK.Head]
            if valid(h) then h["Set Head"](h, V.head, s[SK.Color], s[SK.Tone], s[SK.Face], helmet, {}) end
        end)
        if not ok then errOnce("ancien skin", err) end
    else
        local ok, err = pcall(function()
            local fl = obj("FL")
            local a = p.Appearance
            fl["Update Custom"](fl, V.body, V.head, nil, nil, nil, a[APP_COLOR], a[APP_CUSTOM], p, {})
        end)
        if not ok then errOnce("apparence", err) end
    end
end

local function placeAvatar()
    if not valid(V.orient) then return end
    local y = 0
    pcall(function() y = S.pawn["Camera Root R"].Yaw end)
    V.orient:K2_SetWorldRotation({ Pitch = 0, Yaw = y, Roll = 0 }, false, {}, false)
end

local function destroyAvatar()
    local p = S.pawn
    if V.plugged and valid(p) then
        pcall(function() p["SkM Body"] = valid(V.oldBody) and V.oldBody or nil end)
        pcall(function() p.Orientation = valid(V.oldOrient) and V.oldOrient or nil end)
    end
    V.plugged = false
    for _, k in ipairs({ "head", "body", "orient" }) do
        local c = V[k]
        if valid(c) then pcall(function() c:K2_DestroyComponent(c) end) end
        V[k] = nil
    end
    V.oldBody, V.oldOrient = nil, nil
end

local function buildAvatar()
    if valid(V.body) then return true end
    local p = S.pawn
    local tb, th, to = obj("TplBody"), obj("TplHead"), obj("TplOrient")
    if not (tb and th) then errOnce("avatar", "modeles du corps introuvables") return false end
    local ok, err = pcall(function()
        local o = p:AddComponentByClass(obj("Scene"), true, ID_TF, false)
        V.orient = o
        o:K2_AttachToComponent(p.RootComponent, FN("None"), 0, 0, 0, false)
        if to then
            local rl = to.RelativeLocation
            o:K2_SetRelativeLocation({ X = rl.X, Y = rl.Y, Z = rl.Z }, false, {}, false)
        end
        local b = p:AddComponentByClass(obj("SkM"), true, ID_TF, false)
        V.body = b
        b:K2_AttachToComponent(o, FN("None"), 0, 0, 0, false)
        b:SetSkeletalMeshAsset(tb:GetSkeletalMeshAsset())
        b:SetAnimInstanceClass(tb.AnimClass)
        local h = p:AddComponentByClass(obj("SkM"), true, ID_TF, false)
        V.head = h
        h:K2_AttachToComponent(b, FN("chest"), 0, 0, 0, false)
        h:SetSkeletalMeshAsset(th:GetSkeletalMeshAsset())
        h:SetAnimInstanceClass(th.AnimClass)
        -- l'animation du corps lit "SkM Body" et "Orientation" sur le pion : on les branche sur l'avatar
        V.oldBody, V.oldOrient = p["SkM Body"], p.Orientation
        p["SkM Body"] = b
        p.Orientation = o
        V.plugged = true
    end)
    if not ok then
        errOnce("avatar", err)
        destroyAvatar()
        return false
    end
    placeAvatar()
    applyLook()
    return true
end

-- bras a la 1re personne : caches pendant la 3e personne / camera libre, puis remis comme avant
-- (SetHiddenInGame : sur cet ecran seulement, sans toucher a la visibilite que gere le jeu)
local function setHands(hidden)
    pcall(function()
        local h = S.pawn["SkM Hands"]
        if not valid(h) then return end
        if hidden then
            if V.handsWas == nil then V.handsWas = flag(h, "bHiddenInGame") end
            h:SetHiddenInGame(true, true)
        elseif V.handsWas ~= nil then
            h:SetHiddenInGame(V.handsWas, true)
        end
    end)
    V.handsHidden = hidden
    if not hidden then V.handsWas = nil end
end

local function updateAvatarNeed()
    local need = (S.tp or S.libre or S.spec) and S.alive
    if need then buildAvatar() else destroyAvatar() end
end

---------------------------------------------------------------------------------------------------
-- 3e personne
---------------------------------------------------------------------------------------------------
local function tpFrame()
    local c = S.pawn.Camera
    local loc = c:K2_GetComponentLocation()
    local rot = c:K2_GetComponentRotation()
    local yaw, pitch = rot.Yaw, rot.Pitch
    local face = cfg.tp_vue == "face"
    if face then yaw = yaw + 180; pitch = -pitch * 0.3 end
    local fwd = fwdOf(pitch, yaw)
    local side = face and 0 or cfg.tp_epaule
    local wanted = vadd(vadd(vadd(loc, fwd, -cfg.tp_distance), rightOf(yaw), side), UP, cfg.tp_hauteur)
    local hit = {}
    local blocked = obj("KSL"):LineTraceSingle(S.pawn, loc, wanted, 1, false, V.ignore or {}, 0, hit, true, NOCOL, NOCOL, 0)
    if blocked == true and hit.Location then wanted = vadd(hit.Location, fwd, 12) end
    V.cam:K2_SetActorLocationAndRotation(wanted, { Pitch = pitch, Yaw = yaw, Roll = 0 }, false, {}, false)
end

local function startTP()
    if not S.allowed then notify(BLOQUE, 3) return end
    if S.spec then F.specStop() end
    S.tp = true
    updateAvatarNeed()
    setHands(true)
    if not startView() then S.tp = false updateAvatarNeed() setHands(S.libre) return end
    log("3e personne : on")
end

local function stopTP()
    S.tp = false
    if not S.libre then
        destroyAvatar()
        setHands(false)
        stopView()
    end
    log("3e personne : off")
end

---------------------------------------------------------------------------------------------------
-- Camera libre
---------------------------------------------------------------------------------------------------
local fkeys = {}
local function keyDown(n)
    local k = fkeys[n]
    if not k then k = { KeyName = FN(n) } fkeys[n] = k end
    local ok, r = pcall(function() return S.pc:IsInputKeyDown(k) end)
    return ok and r == true
end
local function b2n(b) return b and 1 or 0 end

local function freeFrame(dt)
    local Fr = V.free
    -- l'entree du pion est coupee des qu'aucune touche de deplacement n'est tenue
    if V.inputPending then
        local idle = true
        pcall(function() local mi = S.pawn["Move Input"] idle = (math.abs(mi.X) + math.abs(mi.Y)) < 0.01 end)
        if idle then
            if pcall(function() S.pawn:DisableInput(S.pc) end) then V.inputOff = true end
            V.inputPending = false
        end
    end
    local a, b = {}, {}
    pcall(function() S.pc:GetInputMouseDelta(a, b) end)
    local dx, dy = tonumber(a.DeltaX) or 0, tonumber(a.DeltaY) or 0
    local f = b2n(keyDown("W") or keyDown("Z")) - b2n(keyDown("S"))
    local r = b2n(keyDown("D")) - b2n(keyDown("A") or keyDown("Q"))
    local u = b2n(keyDown("SpaceBar")) - b2n(keyDown("LeftControl"))
    local fast = keyDown("LeftShift")
    local sim = S.sim
    if sim then
        if sim.mouse then dx, dy = dx + sim.mouse[1], dy + sim.mouse[2]; sim.mouse = nil end
        if sim.untilT and clock < sim.untilT then f, r, u = sim.f, sim.r, sim.u end
    end
    Fr.yaw = Fr.yaw + dx * cfg.libre_sensibilite
    Fr.pitch = clamp(Fr.pitch + dy * cfg.libre_sensibilite, -89, 89)
    local speed = cfg.libre_vitesse * (fast and 3 or 1) * dt
    local fwd = fwdOf(Fr.pitch, Fr.yaw)
    Fr.pos = vadd(vadd(vadd(Fr.pos, fwd, f * speed), rightOf(Fr.yaw), r * speed), UP, u * speed)
    V.cam:K2_SetActorLocationAndRotation(Fr.pos, { Pitch = Fr.pitch, Yaw = Fr.yaw, Roll = 0 }, false, {}, false)
end

local function showHint(on)
    if valid(U.hintBox) then pcall(function() U.hintBox:SetVisibility(on and 3 or 1) end) end
end

local function startFree()
    if not S.allowed then notify(BLOQUE, 3) return end
    if S.spec then F.specStop() end
    local loc, rot
    pcall(function()
        local cm = S.pc.PlayerCameraManager
        loc = cm:GetCameraLocation()
        rot = cm:GetCameraRotation()
    end)
    if not loc then pcall(function() loc = S.pawn.Camera:K2_GetComponentLocation() rot = S.pawn.Camera:K2_GetComponentRotation() end) end
    if not loc then return end
    V.free = { pos = { X = loc.X, Y = loc.Y, Z = loc.Z }, yaw = rot.Yaw, pitch = rot.Pitch }
    S.libre = true
    updateAvatarNeed()
    setHands(true)
    if not startView() then S.libre = false V.free = nil updateAvatarNeed() setHands(S.tp) return end
    V.inputPending = true
    showHint(true)
    log("camera libre : on")
end

local function stopFree()
    S.libre = false
    if V.inputOff then pcall(function() S.pawn:EnableInput(S.pc) end) end
    V.inputOff, V.inputPending, V.free = false, false, nil
    showHint(false)
    if not S.tp then
        destroyAvatar()
        setHands(false)
        stopView()
    end
    log("camera libre : off")
end

---------------------------------------------------------------------------------------------------
-- Spectateur : suivre un autre joueur en 3e personne (au lobby ou quand on est mort, comme la
-- camera libre). Vue sur cet ecran seulement, jamais de role : juste le nom du joueur suivi.
---------------------------------------------------------------------------------------------------
-- joueurs a suivre : les autres, vivants en partie (tous au lobby), tries par nom
function F.specList()
    local out = {}
    for _, m in ipairs(FindAllOf("Mec_C") or {}) do
        if valid(m) and m:GetAddress() ~= S.addr then
            local alive = true
            pcall(function() alive = m.Alive ~= false end)
            if alive or not S.inGame then
                local nm
                pcall(function()
                    local ps = m.PlayerState
                    if valid(ps) then nm = ps:GetPlayerName():ToString() end
                end)
                if not nm then nm = same(m, S.dummy) and "Mannequin" or "?" end
                out[#out + 1] = { m = m, addr = m:GetAddress(), name = cut(nm, 24) }
            end
        end
    end
    table.sort(out, function(a, b)
        local x, y = a.name:lower(), b.name:lower()
        if x == y then return a.addr < b.addr end
        return x < y
    end)
    return out
end

-- le joueur d'adresse addr (decale de d), ou le premier de la liste s'il n'y est plus
function F.specPick(list, addr, d)
    if #list == 0 then return nil end
    for i, t in ipairs(list) do
        if t.addr == addr then return list[((i - 1 + (d or 0)) % #list) + 1] end
    end
    return list[1]
end

function F.specSet(t)
    local sp = V.spec
    if not (sp and t) then return end
    if sp.addr ~= t.addr then sp.yaw, sp.pitch = nil, nil end
    sp.addr, sp.m, sp.name = t.addr, t.m, t.name
    F.lastSpec = t.addr
end

function F.specStart()
    if not S.allowed then notify(BLOQUE, 3) return end
    local t = F.specPick(F.specList(), F.lastSpec)
    if not t then notify("Personne à suivre pour l'instant", 3) return end
    if S.libre then stopFree() end
    if S.tp then stopTP() end
    V.spec = {}
    F.specSet(t)
    S.spec = true
    updateAvatarNeed()
    setHands(true)
    if not startView() then
        S.spec, V.spec = false, nil
        updateAvatarNeed()
        setHands(false)
        return
    end
    showHint(true)
    log("spectateur : on (" .. t.name .. ")")
end

function F.specStop()
    if not S.spec then return end
    S.spec, V.spec = false, nil
    showHint(false)
    destroyAvatar()
    setHands(false)
    stopView()
    log("spectateur : off")
end

function F.toggleSpec() if S.spec then F.specStop() else F.specStart() end end

-- fleches gauche / droite (menu ferme) : joueur precedent / suivant
function F.specNext(d)
    if not (S.spec and V.spec) then return end
    local t = F.specPick(F.specList(), V.spec.addr, d)
    if not t then F.specStop() notify("Plus personne à suivre", 3) return end
    F.specSet(t)
end

-- 4 fois par seconde : le joueur suivi est mort ou parti -> le suivant
function F.specCheck()
    local sp = V.spec
    if not sp then return end
    if valid(sp.m) then
        local alive = true
        pcall(function() alive = sp.m.Alive ~= false end)
        if alive or not S.inGame then return end
    end
    local t = F.specPick(F.specList(), sp.addr, 1)
    if not t then F.specStop() notify("Plus personne à suivre", 3) return end
    F.specSet(t)
end

-- image par image : derriere le joueur suivi, dans la direction ou il regarde (lisse), sans traverser les murs
function F.specFrame(dt)
    local sp = V.spec
    local m = sp and sp.m
    if not valid(m) then return end
    -- point suivi : camera du joueur, sinon sa tete, sinon le haut de son corps. La camera d'un pion sans
    -- joueur (mannequin) n'est pas placee par le jeu et reste en (0, 0, 0) : on ne garde un point que s'il
    -- est pres du pion.
    local ok, a = pcall(function() local x = m:K2_GetActorLocation() return { X = x.X, Y = x.Y, Z = x.Z } end)
    if not (ok and a) then return end
    local function near(p) return p and math.abs(p.X - a.X) + math.abs(p.Y - a.Y) + math.abs(p.Z - a.Z) < 400 end
    local base
    pcall(function() local c = m.Camera:K2_GetComponentLocation() base = { X = c.X, Y = c.Y, Z = c.Z } end)
    if not near(base) then
        base = nil
        pcall(function() local h = m["SkM Head"]:K2_GetComponentLocation() base = { X = h.X, Y = h.Y, Z = h.Z } end)
    end
    if not near(base) then base = { X = a.X, Y = a.Y, Z = a.Z + 60 } end
    local yaw, pitch
    pcall(function() local r = m:GetBaseAimRotation() yaw, pitch = r.Yaw, r.Pitch end)
    if yaw == nil then pcall(function() local r = m:K2_GetActorRotation() yaw, pitch = r.Yaw, 0 end) end
    yaw, pitch = tonumber(yaw) or (sp.yaw or 0), tonumber(pitch) or 0
    if pitch > 180 then pitch = pitch - 360 end
    pitch = clamp(pitch, -50, 50) * 0.5
    local k = 1 - math.exp(-dt * 9)
    if sp.yaw then
        sp.yaw = sp.yaw + ((yaw - sp.yaw + 180) % 360 - 180) * k
        sp.pitch = sp.pitch + (pitch - sp.pitch) * k
    else
        sp.yaw, sp.pitch = yaw, pitch
    end
    local fwd = fwdOf(sp.pitch, sp.yaw)
    local wanted = vadd(vadd(base, fwd, -cfg.spec_distance), UP, cfg.spec_hauteur)
    local hit = {}
    local blocked = obj("KSL"):LineTraceSingle(S.pawn, base, wanted, 1, false, { V.cam, m }, 0, hit, true, NOCOL, NOCOL, 0)
    if blocked == true and hit.Location then wanted = vadd(hit.Location, fwd, 12) end
    -- regard vers un point devant le joueur suivi
    local look = vadd(base, fwd, 120)
    local dx, dy, dz = look.X - wanted.X, look.Y - wanted.Y, look.Z - wanted.Z
    local rot = { Pitch = math.deg(math.atan(dz, math.sqrt(dx * dx + dy * dy))), Yaw = math.deg(math.atan(dy, dx)), Roll = 0 }
    V.cam:K2_SetActorLocationAndRotation(wanted, rot, false, {}, false)
end

---------------------------------------------------------------------------------------------------
-- Noms des joueurs (spectateur)
---------------------------------------------------------------------------------------------------
local function hideLabels()
    for _, l in ipairs(U.labels or {}) do
        if l.shown then pcall(function() l.box:SetVisibility(1) end) l.shown = false end
    end
end

local function refreshTargets()
    local list = {}
    local all = FindAllOf("Mec_C") or {}
    for _, m in ipairs(all) do
        if valid(m) and m:GetAddress() ~= S.addr then
            local alive = true
            pcall(function() alive = m.Alive ~= false end)
            if alive or not S.inGame then
                local nm
                pcall(function()
                    local ps = m.PlayerState
                    if valid(ps) then nm = ps:GetPlayerName():ToString() end
                end)
                if not nm then nm = same(m, S.dummy) and "Mannequin" or "?" end
                nm = cut(nm, 24)
                local old
                for _, t in ipairs(E.targets) do if t.addr == m:GetAddress() then old = t break end end
                list[#list + 1] = { m = m, addr = m:GetAddress(), name = nm, d = old and old.name == nm and old.d or -1 }
            end
        end
    end
    E.targets = list
end

local function espFrame()
    local labels = U.labels
    if not labels then return end
    local vloc
    pcall(function() vloc = S.pc.PlayerCameraManager:GetCameraLocation() end)
    if not vloc then return end
    local scale = E.scale or 1
    for i, l in ipairs(labels) do
        local t = E.targets[i]
        local shown = false
        if t and valid(t.m) then
            local pos
            pcall(function()
                local hc = t.m["SkM Head"]
                if valid(hc) then local h = hc:K2_GetComponentLocation() pos = { X = h.X, Y = h.Y, Z = h.Z + 38 } end
            end)
            if not pos then
                local a = t.m:K2_GetActorLocation()
                pos = { X = a.X, Y = a.Y, Z = a.Z + 175 }
            end
            local d = vdist(pos, vloc) / 100
            if d <= cfg.esp_distance then
                local out = {}
                local ok, onScreen = pcall(function() return S.pc:ProjectWorldLocationToScreen(pos, out, false) end)
                if ok and onScreen and out.X then
                    local di = round(d)
                    if di ~= t.d or l.addr ~= t.addr then
                        t.d = di
                        l.addr = t.addr
                        l.text:SetText(FText(t.name .. "  " .. di .. " m"))
                    end
                    l.slot:SetPosition({ X = out.X / scale, Y = out.Y / scale })
                    shown = true
                end
            end
        end
        if shown ~= l.shown then
            l.box:SetVisibility(shown and 3 or 1)
            l.shown = shown
        end
    end
end

local function startEsp()
    if not S.allowed then notify(BLOQUE, 3) return end
    S.esp = true
    refreshTargets()
    log("noms des joueurs : on")
end

local function stopEsp()
    S.esp = false
    hideLabels()
    log("noms des joueurs : off")
end

---------------------------------------------------------------------------------------------------
-- Interface (UMG) : fenetre a barre laterale (pages, sous-onglets, cartes), au clavier et a la souris
---------------------------------------------------------------------------------------------------
local function col(r, g, b, a) return { R = (r / 255) ^ 2.2, G = (g / 255) ^ 2.2, B = (b / 255) ^ 2.2, A = a or 1 } end
local function slate(c) return { SpecifiedColor = c, ColorUseRule = 0 } end
local function alpha(c, a) return { R = c.R, G = c.G, B = c.B, A = a } end
local function pad(l, t, r, b) return { Left = l, Top = t, Right = r or l, Bottom = b or t } end

-- fond sombre et chaud, texte clair ; la couleur d'accent se choisit dans Style (rose ver par defaut)
local C = {
    win = col(20, 17, 16), side = col(25, 21, 19), card = col(28, 24, 22), cardHi = col(44, 38, 35),
    line = col(54, 47, 43), grid = col(40, 35, 32), text = col(240, 234, 230), muted = col(160, 150, 143),
    dim = col(112, 103, 97), gold = col(240, 200, 104), green = col(118, 208, 122), red = col(238, 92, 100),
    moss = col(110, 212, 188), orange = col(255, 176, 92),
    track = col(64, 56, 51), knob = col(246, 242, 238), journal = col(15, 13, 12), onAccent = col(26, 19, 17),
    none = { R = 0, G = 0, B = 0, A = 0 },
    hover = { R = 1, G = 1, B = 1, A = 0.045 }, press = { R = 1, G = 1, B = 1, A = 0.085 },
    arrow = { R = 1, G = 1, B = 1, A = 0.06 }, arrowHi = { R = 1, G = 1, B = 1, A = 0.14 },
    arrowPress = { R = 1, G = 1, B = 1, A = 0.22 },
    toast = col(28, 24, 22, 0.97), esp = col(16, 13, 12, 0.72),
}
local THEMES = {
    { id = "rose", name = "Rose ver", c = col(242, 132, 165) },
    { id = "rouge", name = "Rouge", c = col(230, 72, 78) },
    { id = "menthe", name = "Menthe", c = col(88, 210, 166) },
    { id = "or", name = "Or", c = col(238, 190, 80) },
    { id = "lavande", name = "Lavande", c = col(166, 138, 246) },
    { id = "ciel", name = "Ciel", c = col(92, 172, 246) },
    { id = "perso", name = "Perso" },   -- theme_r, theme_g, theme_b
}
-- pastilles : texte, fond translucide et contour de la meme couleur
local CHIP = {}
local function applyTheme()
    local a = THEMES[1].c
    for _, t in ipairs(THEMES) do if t.id == cfg.theme and t.c then a = t.c end end
    if cfg.theme == "perso" then a = col(cfg.theme_r, cfg.theme_g, cfg.theme_b) end
    C.accent = a
    C.navSel, C.selFill, C.selEdge = alpha(a, 0.15), alpha(a, 0.08), alpha(a, 0.5)
    for _, k in ipairs({ "red", "gold", "green", "moss", "orange", "muted", "accent" }) do
        CHIP[k] = { text = C[k], fill = alpha(C[k], 0.14), edge = alpha(C[k], 0.6) }
    end
end
applyTheme()

local MOUSE = HOST.souris == true   -- le chargeur 1.2+ transmet le clic gauche quand le menu est ouvert
-- lignes de la carte, lignes du tableau, lignes du journal, sous-onglets, largeur des curseurs
local ROWS, TROWS, JLINES, MAX_SEGS, SLIDER_W = 11, 13, 22, 4, 128
local PAGES = {
    { id = "camera", group = "TOI", name = "Caméra", icon = "ic-camera.png", segs = { "Vision", "3e personne", "Caméra libre", "Spectateur" } },
    { id = "style", group = "TOI", name = "Style", icon = "ic-style.png", segs = { "Fenêtre", "Couleur perso", "Profils" } },
    { id = "session", group = "SESSION", name = "Session", icon = "ic-session.png", segs = { "Partie", "Statistiques", "Asticot Mode" } },
    { id = "joueurs", group = "SESSION", name = "Joueurs", icon = "ic-joueurs.png", segs = { "Dans la partie", "Marqués", "Notes", "Noms" } },
    { id = "journal", group = "SESSION", name = "Journal", icon = "ic-journal.png" },
    { id = "touches", group = "ASTICOT MODE", name = "Touches", icon = "ic-touches.png" },
    { id = "maj", group = "ASTICOT MODE", name = "Mises à jour", icon = "ic-maj.png" },
}

local uiRetryAt = 0
local TEX = {}   -- images du launcher deja chargees

local function setRgba(lc, c) lc.R, lc.G, lc.B, lc.A = c.R, c.G, c.B, c.A end

-- valeurs gardees : on ne rappelle le jeu que si quelque chose change
local function cT(o, k, w, s) if o.c[k] ~= s then o.c[k] = s w:SetText(FText(s)) end end
local function cV(o, k, w, v) if o.c[k] ~= v then o.c[k] = v w:SetVisibility(v) end end
local function cC(o, k, w, c) if o.c[k] ~= c then o.c[k] = c w:SetColorAndOpacity(slate(c)) end end
local function cB(o, k, w, c) if o.c[k] ~= c then o.c[k] = c w:SetBrushColor(c) end end
-- icone : image teintee, ou son remplacant (petit point) quand le launcher n'a pas pose l'image
local function cI(o, k, I, c)
    if not I or o.c[k] == c then return end
    o.c[k] = c
    if I.img then I.img:SetColorAndOpacity(c) elseif I.dot then I.dot:SetBrushColor(c) end
end
-- Regle UE4SS 3.0.1 : les parametres d'un appel de fonction du jeu sont copies dans un tampon de 512 octets
-- sur la pile, sans controle de taille. Un parametre plus gros deborde et le jeu se ferme (c'etait le
-- plantage de la 1.2.0 : SetStyle et son FButtonStyle d'environ 1000 octets). Donc jamais SetStyle /
-- SetWidgetStyle : les styles sont ecrits directement dans le widget. SetBrush (FSlateBrush, ~210 octets) passe.
local function cEdge(o, k, w, c)
    if o.c[k] == c then return end
    o.c[k] = c
    pcall(function()
        local br = w.Background
        setRgba(br.OutlineSettings.Color.SpecifiedColor, c)
        w:SetBrush(br)   -- deja ecrit en place ; l'appel fait redessiner le cadre
    end)
end

local function uiReady()
    return valid(U.root) and U.root:IsInViewport()
end

-- position et taille : la fenetre grandit depuis le bord ou elle est collee
local function placeMenu()
    local s = U.menuSlot
    if not s then return end
    pcall(function()
        local px = 0
        if cfg.menu_pos == "centre" then
            s:SetHorizontalAlignment(2)
            s:SetPadding(pad(0, cfg.menu_y, 0, 0))
            px = 0.5
        elseif cfg.menu_pos == "droite" then
            s:SetHorizontalAlignment(3)
            s:SetPadding(pad(0, cfg.menu_y, cfg.menu_x, 0))
            px = 1
        else
            s:SetHorizontalAlignment(1)
            s:SetPadding(pad(cfg.menu_x, cfg.menu_y, 0, 0))
        end
        s:SetVerticalAlignment(1)
        if valid(U.window) then
            local k = cfg.menu_taille / 100
            U.window:SetRenderTransformPivot({ X = px, Y = 0 })
            U.window:SetRenderScale({ X = k, Y = k })
        end
    end)
end

-- Construction (une fois par carte de jeu, ou quand la couleur change) : les outils ne servent qu'ici,
-- d'ou le bloc do ... end (Lua limite a 200 le nombre de variables locales du fichier)
local buildUI
do
local WHITE = { R = 1, G = 1, B = 1, A = 1 }
local ZERO = { Left = 0, Top = 0, Right = 0, Bottom = 0 }
local FILL = { Value = 1, SizeRule = 1 }
local WIN_W, WIN_H, SIDE_W = 1000, 640, 226   -- unites de l'interface : 1 = 1 pixel en 1080p
local COLS = { 178, 0, 76, 124, 72 }   -- tableau : Steam ID, nom (le reste), ping, statut, marque
local MAX_LABELS = 24
-- noms uniques (meme apres un rechargement des mods) : jamais deux objets au meme nom
local UI_ID = string.format("AsticotModeUI_%d_%04d", os.time() % 1000000, math.random(0, 9999))
local uiCount, wCount = 0, 0

local function mk(key, outer)
    wCount = wCount + 1
    return StaticConstructObject(obj(key), outer, FName(key .. "_" .. wCount))
end

-- pinceau Slate modifie en place : boite arrondie (UE5) remplie de "fill", contour "edge" ; fill = nil : rien
local function brushTo(br, fill, radius, edge, width, corners)
    if not fill then br.DrawAs = 0 return end
    br.DrawAs = 4
    local tc = br.TintColor
    setRgba(tc.SpecifiedColor, fill)
    tc.ColorUseRule = 0
    local o = br.OutlineSettings
    if radius == "demi" then
        o.RoundingType = 1
    else
        o.RoundingType = 0
        local r = corners or { radius or 0, radius or 0, radius or 0, radius or 0 }
        local cr = o.CornerRadii
        cr.X, cr.Y, cr.Z, cr.W = r[1], r[2], r[3], r[4]
    end
    o.Width = width or 0
    local oc = o.Color
    setRgba(oc.SpecifiedColor, edge or C.none)
    oc.ColorUseRule = 0
end

local function brushIs(br, fill)
    local ok, same = pcall(function()
        if not fill then return br.DrawAs == 0 end
        return br.DrawAs == 4 and math.abs(br.TintColor.SpecifiedColor.A - fill.A) < 0.01
    end)
    return ok and same == true
end

local function mkText(tree, size, color, bold)
    local t = mk("TextBlock", tree)
    local f = t.Font
    f.Size = size
    if bold then f.TypefaceFontName = FN("Bold") end
    t:SetFont(f)
    t:SetColorAndOpacity(slate(color))
    return t
end

local function ellipsis(t) pcall(function() t:SetTextOverflowPolicy(1) end) end

-- cadre arrondi : sa couleur se change ensuite avec SetBrushColor.
-- Le dessin est ecrit directement dans le cadre, avant son affichage : le jeu le lit en creant le cadre a l'ecran.
local function mkBorder(tree, fill, radius, edge, width, padding, corners)
    local b = mk("Border", tree)
    local ok, err = pcall(function()
        brushTo(b.Background, WHITE, radius, edge, width, corners)
        if not brushIs(b.Background, WHITE) then error("dessin relu different") end
    end)
    if not ok then
        U.square = (U.square or 0) + 1
        errOnce("cadre arrondi", err)
    end
    b:SetBrushColor(fill)
    b:SetPadding(padding or ZERO)
    return b
end

-- bouton : un dessin par etat (nil = rien), jamais le focus clavier (les touches restent au jeu).
-- Le style est ecrit directement dans le bouton, avant son affichage (le jeu le lit en creant le bouton a
-- l'ecran). Jamais d'appel SetStyle : voir la regle des 512 octets plus haut.
local function mkButton(tree, normal, hovered, pressed, radius, edge, width)
    local btn = mk("Button", tree)
    local ok, err = pcall(function()
        local st = btn.WidgetStyle
        brushTo(st.Normal, normal, radius, edge, width)
        brushTo(st.Hovered, hovered, radius, edge, width)
        brushTo(st.Pressed, pressed, radius, edge, width)
        brushTo(st.Disabled, normal, radius, edge, width)
        local np, pp = st.NormalPadding, st.PressedPadding
        np.Left, np.Top, np.Right, np.Bottom = 0, 0, 0, 0
        pp.Left, pp.Top, pp.Right, pp.Bottom = 0, 0, 0, 0
        -- relu dans le bouton lui-meme : l'ecriture doit y etre arrivee
        local fresh = btn.WidgetStyle
        if not brushIs(fresh.Hovered, hovered) or not brushIs(fresh.Normal, normal) then error("style relu different") end
    end)
    if not ok then
        -- repli : bouton transparent (pas d'effet au survol, mais rien de laid)
        U.plainButtons = (U.plainButtons or 0) + 1
        errOnce("style des boutons", err)
        pcall(function() btn:SetBackgroundColor({ R = 1, G = 1, B = 1, A = 0 }) end)
    end
    pcall(function() btn.IsFocusable = false end)
    return btn
end

local function fillSlot(s, padding)
    s:SetPadding(padding or ZERO)
    s:SetHorizontalAlignment(0)
    s:SetVerticalAlignment(0)
    return s
end

local function centerSlot(s, padding)
    s:SetPadding(padding or ZERO)
    s:SetHorizontalAlignment(2)
    s:SetVerticalAlignment(2)
    return s
end

local function sized(tree, child, w, h)
    local s = mk("SizeBox", tree)
    if w then s:SetWidthOverride(w) end
    if h then s:SetHeightOverride(h) end
    if child then fillSlot(s:SetContent(child)) end
    return s
end

-- images dessinees par le launcher (runtime\ui) ; sans elles, le menu garde des couleurs unies
local function texture(name)
    local t = TEX[name]
    if valid(t) then return t end
    TEX[name] = nil
    local p = RUNTIME .. "\\ui\\" .. name
    if not fileExists(p) then return nil end
    local ok, r = pcall(function() return obj("KRL"):ImportFileAsTexture2D(S.pawn, p) end)
    if ok and valid(r) then TEX[name] = r return r end
    errOnce("image " .. name, ok and "image illisible" or r)
    return nil
end

local function mkImage(tree, tex)
    local img = mk("Image", tree)
    img:SetBrushFromTexture(tex, false)
    return img
end

-- icone blanche du launcher teintee par le jeu ; sans image : un petit point de la meme couleur
local function mkIcon(tree, name, size, color)
    local I = {}
    local tex = texture(name)
    if tex then
        I.img = mkImage(tree, tex)
        I.img:SetColorAndOpacity(color)
        I.box = sized(tree, I.img, size, size)
    else
        I.dot = mkBorder(tree, color, "demi")
        I.box = mk("SizeBox", tree)
        I.box:SetWidthOverride(size)
        I.box:SetHeightOverride(size)
        centerSlot(I.box:SetContent(sized(tree, I.dot, 6, 6)))
    end
    return I
end

-- trait fin (separateur)
local function rule(tree, w, h, color)
    local b = mkBorder(tree, color or C.grid, 0)
    return b, sized(tree, b, w, h)
end

-- pastille d'etat : point colore + texte
local function mkPill(tree, parent, first)
    local P = { c = {} }
    P.box = mkBorder(tree, C.card, "demi", C.line, 1, pad(9, 3, 11, 4))
    local hb = mk("HorizontalBox", tree)
    P.box:SetContent(hb)
    P.dot = mkBorder(tree, C.muted, "demi")
    hb:AddChildToHorizontalBox(sized(tree, P.dot, 7, 7)):SetVerticalAlignment(2)
    P.text = mkText(tree, 11, C.muted, true)
    local ts = hb:AddChildToHorizontalBox(P.text)
    ts:SetPadding(pad(6, 0, 0, 0))
    ts:SetVerticalAlignment(2)
    local s = parent:AddChildToHorizontalBox(P.box)
    s:SetPadding(pad(first and 0 or 8, 0, 0, 0))
    s:SetVerticalAlignment(2)
    return P
end

local function arrow(tree, glyph)
    local b = mkButton(tree, C.arrow, C.arrowHi, C.arrowPress, "demi")
    local t = mkText(tree, 15, C.text, true)
    t:SetText(FText(glyph))
    centerSlot(b:SetContent(t), pad(0, 0, 0, 2))
    return b, sized(tree, b, 24, 24)
end

local function mkChip(tree)
    local box = mkBorder(tree, CHIP.muted.fill, "demi", CHIP.muted.edge, 1, pad(10, 2, 10, 3))
    local t = mkText(tree, 11, C.muted, true)
    box:SetContent(t)
    box:SetHorizontalAlignment(2)
    return box, t
end

-- une page de la barre laterale : icone, nom, nombre (joueurs)
local function buildNav(tree, vb, page)
    local N = { c = {} }
    N.btn = mkButton(tree, nil, C.hover, C.press, 8)
    vb:AddChildToVerticalBox(N.btn):SetPadding(pad(0, 1, 0, 1))
    local ov = mk("Overlay", tree)
    fillSlot(N.btn:SetContent(ov))
    N.sel = mkBorder(tree, C.navSel, 8)
    fillSlot(ov:AddChildToOverlay(N.sel))
    N.ring = mkBorder(tree, C.none, 8, C.accent, 1.5)
    fillSlot(ov:AddChildToOverlay(N.ring))
    local hb = mk("HorizontalBox", tree)
    fillSlot(ov:AddChildToOverlay(hb), pad(10, 7, 10, 7))
    N.icon = mkIcon(tree, page.icon, 16, C.muted)
    hb:AddChildToHorizontalBox(N.icon.box):SetVerticalAlignment(2)
    N.label = mkText(tree, 14, C.muted, false)
    N.label:SetText(FText(page.name))
    local ls = hb:AddChildToHorizontalBox(N.label)
    ls:SetSize(FILL)
    ls:SetVerticalAlignment(2)
    ls:SetPadding(pad(11, 0, 4, 0))
    N.badge = mkText(tree, 11, C.dim, false)
    hb:AddChildToHorizontalBox(N.badge):SetVerticalAlignment(2)
    N.sel:SetVisibility(1)
    N.ring:SetVisibility(1)
    N.badge:SetVisibility(1)
    return N
end

local function buildSidebar(tree, hb)
    local side = mkBorder(tree, alpha(C.side, cfg.menu_opacite / 100), 0, nil, 0, pad(14, 16, 14, 14), { 13, 0, 0, 13 })
    U.side = side
    hb:AddChildToHorizontalBox(sized(tree, side, SIDE_W, nil)):SetVerticalAlignment(0)
    local vb = mk("VerticalBox", tree)
    side:SetContent(vb)
    -- le ver + Asticot Mode, et la version dessous (sur une ligne, elle debordait sur la page)
    local head = mk("HorizontalBox", tree)
    local worm = texture("ver.png")
    if worm then
        local s = head:AddChildToHorizontalBox(sized(tree, mkImage(tree, worm), 30, 23))
        s:SetVerticalAlignment(2)
        s:SetPadding(pad(0, 0, 8, 0))
    end
    local names = mk("VerticalBox", tree)
    local line1 = mk("HorizontalBox", tree)
    local n1 = mkText(tree, 19, C.text, true)
    n1:SetText(FText("Asticot"))
    line1:AddChildToHorizontalBox(n1):SetVerticalAlignment(2)
    U.brand = mkText(tree, 19, C.accent, true)
    U.brand:SetText(FText("Mode"))
    line1:AddChildToHorizontalBox(U.brand):SetPadding(pad(5, 0, 0, 0))
    names:AddChildToVerticalBox(line1)
    local ver = mkText(tree, 10, C.dim, false)
    ver:SetText(FText("version " .. VERSION))
    names:AddChildToVerticalBox(ver):SetPadding(pad(1, 0, 0, 0))
    head:AddChildToHorizontalBox(names):SetVerticalAlignment(2)
    vb:AddChildToVerticalBox(head):SetPadding(pad(4, 0, 2, 8))
    -- pages, par groupe
    U.nav = {}
    local group
    for i, p in ipairs(PAGES) do
        if p.group ~= group then
            group = p.group
            local gh = mk("HorizontalBox", tree)
            local gt = mkText(tree, 10, C.dim, true)
            gt:SetText(FText(group))
            gh:AddChildToHorizontalBox(gt):SetVerticalAlignment(2)
            -- a cote de TOI : ou tu en es (lobby, en partie, mort)
            if i == 1 then U.pillGame = mkPill(tree, gh, false) end
            vb:AddChildToVerticalBox(gh):SetPadding(pad(8, i == 1 and 8 or 14, 0, 5))
        end
        U.nav[i] = buildNav(tree, vb, p)
    end
    vb:AddChildToVerticalBox(mk("SizeBox", tree)):SetSize(FILL)
    local _, dl = rule(tree, nil, 1)
    vb:AddChildToVerticalBox(dl):SetPadding(pad(2, 8, 2, 10))
    -- en bas : aide clavier + retirer du jeu (la 2e ligne d'aide passe sous le bouton : toute la largeur)
    local bottom = mk("HorizontalBox", tree)
    U.help1 = mkText(tree, 11, C.muted, false)
    U.help2 = mkText(tree, 10, C.dim, false)
    local hvs = bottom:AddChildToHorizontalBox(U.help1)
    hvs:SetSize(FILL)
    hvs:SetVerticalAlignment(2)
    U.power = mkButton(tree, alpha(C.red, 0.06), alpha(C.red, 0.16), alpha(C.red, 0.26), 8, alpha(C.red, 0.6), 1)
    local pov = mk("Overlay", tree)
    fillSlot(U.power:SetContent(pov))
    U.powerRing = mkBorder(tree, C.none, 8, C.gold, 2)
    fillSlot(pov:AddChildToOverlay(U.powerRing))
    U.powerRing:SetVisibility(1)
    U.powerIcon = mkIcon(tree, "ic-power.png", 16, C.red)
    centerSlot(pov:AddChildToOverlay(U.powerIcon.box))
    local ps = bottom:AddChildToHorizontalBox(sized(tree, U.power, 32, 32))
    ps:SetVerticalAlignment(2)
    if not HOST.ejecter then U.power:SetVisibility(1) end
    vb:AddChildToVerticalBox(bottom):SetPadding(pad(4, 0, 0, 0))
    vb:AddChildToVerticalBox(U.help2):SetPadding(pad(4, 4, 0, 0))
end

-- une ligne de la carte : cadenas + texte a gauche ; curseur, choix, interrupteur, valeur ou pastille a droite
local function buildRow(tree, parent)
    local R = { c = {} }
    R.btn = mkButton(tree, nil, C.hover, C.press, 8)
    parent:AddChildToVerticalBox(R.btn)
    local ov = mk("Overlay", tree)
    fillSlot(R.btn:SetContent(ov))
    R.sel = mkBorder(tree, C.selFill, 8, C.selEdge, 1)
    fillSlot(ov:AddChildToOverlay(R.sel))
    local _, divBox = rule(tree, nil, 1)
    R.divBox = divBox
    local ds = ov:AddChildToOverlay(divBox)
    ds:SetHorizontalAlignment(0)
    ds:SetVerticalAlignment(3)
    ds:SetPadding(pad(12, 0, 12, 0))
    R.box = mk("SizeBox", tree)
    R.box:SetMinDesiredHeight(42)
    fillSlot(ov:AddChildToOverlay(R.box))
    local hb = mk("HorizontalBox", tree)
    fillSlot(R.box:SetContent(hb), pad(14, 0, 10, 0))

    R.lock = mkIcon(tree, "ic-cadenas.png", 13, C.dim)
    local lks = hb:AddChildToHorizontalBox(R.lock.box)
    lks:SetVerticalAlignment(2)
    lks:SetPadding(pad(0, 0, 9, 0))
    R.label = mkText(tree, 14, C.text, false)
    hb:AddChildToHorizontalBox(R.label):SetVerticalAlignment(2)
    R.head = mkText(tree, 11, C.accent, true)
    local hs = hb:AddChildToHorizontalBox(R.head)
    hs:SetVerticalAlignment(2)
    hs:SetPadding(pad(0, 8, 0, 0))
    -- le texte d'aide prend toute la place libre (toujours affiche, vide au besoin : il pousse le reste a droite)
    R.hint = mkText(tree, 11, C.muted, false)
    ellipsis(R.hint)
    local hs2 = hb:AddChildToHorizontalBox(R.hint)
    hs2:SetSize(FILL)
    hs2:SetVerticalAlignment(2)
    hs2:SetPadding(pad(10, 1, 8, 0))

    R.left, R.leftBox = arrow(tree, "‹")
    hb:AddChildToHorizontalBox(R.leftBox):SetVerticalAlignment(2)
    -- choix : la valeur entre les fleches
    R.cval = mkText(tree, 13, C.text, true)
    pcall(function() R.cval:SetJustification(1) end)
    R.cvalBox = mk("SizeBox", tree)
    R.cvalBox:SetMinDesiredWidth(118)
    centerSlot(R.cvalBox:SetContent(R.cval))
    local cvs = hb:AddChildToHorizontalBox(R.cvalBox)
    cvs:SetVerticalAlignment(2)
    cvs:SetPadding(pad(6, 0, 6, 0))
    -- reglage : un curseur entre les fleches, la valeur apres
    local sov = mk("Overlay", tree)
    R.sliderBox = sized(tree, sov, SLIDER_W, 18)
    local trk = mkBorder(tree, C.track, "demi")
    local tks = sov:AddChildToOverlay(sized(tree, trk, nil, 4))
    tks:SetHorizontalAlignment(0)
    tks:SetVerticalAlignment(2)
    R.fill = mkBorder(tree, C.accent, "demi")
    R.fillBox = sized(tree, R.fill, 4, 4)
    local fs = sov:AddChildToOverlay(R.fillBox)
    fs:SetHorizontalAlignment(1)
    fs:SetVerticalAlignment(2)
    local knob = mkBorder(tree, C.knob, "demi")
    R.knobSlot = sov:AddChildToOverlay(sized(tree, knob, 12, 12))
    R.knobSlot:SetHorizontalAlignment(1)
    R.knobSlot:SetVerticalAlignment(2)
    local sls = hb:AddChildToHorizontalBox(R.sliderBox)
    sls:SetVerticalAlignment(2)
    sls:SetPadding(pad(8, 0, 8, 0))
    R.right, R.rightBox = arrow(tree, "›")
    hb:AddChildToHorizontalBox(R.rightBox):SetVerticalAlignment(2)
    R.aval = mkText(tree, 13, C.text, true)
    pcall(function() R.aval:SetJustification(2) end)
    R.avalBox = mk("SizeBox", tree)
    R.avalBox:SetMinDesiredWidth(66)
    local avc = R.avalBox:SetContent(R.aval)
    avc:SetHorizontalAlignment(3)
    avc:SetVerticalAlignment(2)
    local avs = hb:AddChildToHorizontalBox(R.avalBox)
    avs:SetVerticalAlignment(2)
    avs:SetPadding(pad(8, 0, 2, 0))

    -- interrupteur
    R.track = mkBorder(tree, C.track, "demi", nil, 0, pad(3, 3, 3, 3))
    local kn = mkBorder(tree, C.knob, "demi")
    R.track:SetContent(sized(tree, kn, 14, 14))
    R.track:SetVerticalAlignment(2)
    R.track:SetHorizontalAlignment(1)
    R.switch = sized(tree, R.track, 38, 20)
    local ss = hb:AddChildToHorizontalBox(R.switch)
    ss:SetVerticalAlignment(2)
    ss:SetPadding(pad(10, 0, 2, 0))

    R.chip, R.chipText = mkChip(tree)
    local cs = hb:AddChildToHorizontalBox(R.chip)
    cs:SetVerticalAlignment(2)
    cs:SetPadding(pad(10, 0, 2, 0))

    for _, w in ipairs({ R.sel, R.head, R.lock.box, R.leftBox, R.cvalBox, R.sliderBox, R.rightBox, R.avalBox, R.switch, R.chip }) do
        w:SetVisibility(1)
    end
    R.btn:SetVisibility(1)
    return R
end

-- tableau des joueurs : en-tete + lignes (Steam ID, nom, ping, statut, case "marque")
local function cell(tree, hb, w, child, halign)
    local box = mk("SizeBox", tree)
    if w > 0 then box:SetWidthOverride(w) end
    local s = box:SetContent(child)
    s:SetHorizontalAlignment(halign or 1)
    s:SetVerticalAlignment(2)
    local hs = hb:AddChildToHorizontalBox(box)
    if w == 0 then hs:SetSize(FILL) end
    hs:SetVerticalAlignment(0)
    return box
end

local function buildTable(tree, parent)
    U.tableBox = mk("VerticalBox", tree)
    parent:AddChildToVerticalBox(U.tableBox)
    local hdr = mk("HorizontalBox", tree)
    for i, name in ipairs({ "Steam ID", "Nom", "Ping", "Statut", "Marqué" }) do
        local t = mkText(tree, 11, C.dim, true)
        t:SetText(FText(name))
        cell(tree, hdr, COLS[i], t, i == 5 and 2 or 1)
    end
    U.tableBox:AddChildToVerticalBox(sized(tree, hdr, nil, 30)):SetPadding(pad(12, 0, 12, 0))
    local _, hl = rule(tree, nil, 1, C.line)
    U.tableBox:AddChildToVerticalBox(hl):SetPadding(pad(6, 0, 6, 2))
    U.trows = {}
    for i = 1, TROWS do
        local T = { c = {} }
        T.btn = mkButton(tree, nil, C.hover, C.press, 6)
        U.tableBox:AddChildToVerticalBox(T.btn)
        local ov = mk("Overlay", tree)
        fillSlot(T.btn:SetContent(ov))
        T.sel = mkBorder(tree, C.selFill, 6, C.selEdge, 1)
        fillSlot(ov:AddChildToOverlay(T.sel))
        local _, db = rule(tree, nil, 1)
        local ds = ov:AddChildToOverlay(db)
        ds:SetHorizontalAlignment(0)
        ds:SetVerticalAlignment(3)
        ds:SetPadding(pad(6, 0, 6, 0))
        local hb = mk("HorizontalBox", tree)
        fillSlot(ov:AddChildToOverlay(sized(tree, hb, nil, 34)), pad(12, 0, 12, 0))
        T.steam = mkText(tree, 12, C.muted, false)
        cell(tree, hb, COLS[1], T.steam)
        T.name = mkText(tree, 13, C.text, false)
        ellipsis(T.name)
        cell(tree, hb, COLS[2], T.name)
        T.ping = mkText(tree, 12, C.muted, false)
        cell(tree, hb, COLS[3], T.ping)
        T.chip, T.chipText = mkChip(tree)
        cell(tree, hb, COLS[4], T.chip)
        T.mark = mkButton(tree, C.arrow, C.arrowHi, C.arrowPress, 5, C.line, 1)
        local mov = mk("Overlay", tree)
        fillSlot(T.mark:SetContent(mov))
        T.markFill = mkBorder(tree, C.accent, 5)
        fillSlot(mov:AddChildToOverlay(T.markFill))
        T.check = mkIcon(tree, "ic-check.png", 14, C.onAccent)
        centerSlot(mov:AddChildToOverlay(T.check.box))
        T.markBox = sized(tree, T.mark, 20, 20)
        cell(tree, hb, COLS[5], T.markBox, 2)
        T.sel:SetVisibility(1)
        T.chip:SetVisibility(1)
        T.markFill:SetVisibility(1)
        T.check.box:SetVisibility(1)
        T.btn:SetVisibility(1)
        U.trows[i] = T
    end
    U.tableBox:SetVisibility(1)
end

-- journal : les derniers messages du menu (aussi dans UE4SS.log)
local function buildJournal(tree, parent)
    U.jbox = mkBorder(tree, C.journal, 8, C.grid, 1, pad(14, 10, 14, 10))
    pcall(function() U.jbox:SetClipping(1) end)
    U.jtext = mkText(tree, 12, C.muted, false)
    U.jbox:SetContent(U.jtext)
    U.jbox:SetVerticalAlignment(1)
    U.jbox:SetHorizontalAlignment(0)
    local s = parent:AddChildToVerticalBox(U.jbox)
    s:SetSize(FILL)
    s:SetPadding(pad(4, 8, 4, 4))
    U.jbox:SetVisibility(1)
end

local function buildContent(tree, hb)
    local vb = mk("VerticalBox", tree)
    local cs = hb:AddChildToHorizontalBox(vb)
    cs:SetSize(FILL)
    cs:SetPadding(pad(26, 18, 20, 18))
    -- en-tete : groupe, titre de la page, sous-onglets ; a droite : mises a jour et fermer
    local top = mk("HorizontalBox", tree)
    local tv = mk("VerticalBox", tree)
    U.caption = mkText(tree, 11, C.dim, true)
    tv:AddChildToVerticalBox(U.caption)
    local trow = mk("HorizontalBox", tree)
    U.title = mkText(tree, 28, C.text, true)
    trow:AddChildToHorizontalBox(U.title):SetVerticalAlignment(2)
    U.segBox = mkBorder(tree, C.card, 10, C.grid, 1, pad(3, 3, 3, 3))
    local sh = mk("HorizontalBox", tree)
    U.segBox:SetContent(sh)
    U.segs = {}
    for i = 1, MAX_SEGS do
        local G = { c = {} }
        G.btn = mkButton(tree, nil, C.hover, C.press, 7)
        local gov = mk("Overlay", tree)
        fillSlot(G.btn:SetContent(gov))
        G.act = mkBorder(tree, C.cardHi, 7)
        fillSlot(gov:AddChildToOverlay(G.act))
        G.ring = mkBorder(tree, C.none, 7, C.accent, 1.5)
        fillSlot(gov:AddChildToOverlay(G.ring))
        local ghb = mk("HorizontalBox", tree)
        centerSlot(gov:AddChildToOverlay(ghb), pad(12, 5, 12, 6))
        G.txt = mkText(tree, 12, C.muted, false)
        ghb:AddChildToHorizontalBox(G.txt):SetVerticalAlignment(2)
        G.count = mkText(tree, 11, C.dim, false)
        local gcs = ghb:AddChildToHorizontalBox(G.count)
        gcs:SetVerticalAlignment(2)
        gcs:SetPadding(pad(7, 0, 0, 0))
        G.act:SetVisibility(1)
        G.ring:SetVisibility(1)
        G.count:SetVisibility(1)
        sh:AddChildToHorizontalBox(G.btn):SetPadding(pad(i > 1 and 2 or 0, 0, 0, 0))
        U.segs[i] = G
    end
    local sbs = trow:AddChildToHorizontalBox(U.segBox)
    sbs:SetVerticalAlignment(2)
    sbs:SetPadding(pad(18, 3, 0, 0))
    tv:AddChildToVerticalBox(trow)
    top:AddChildToHorizontalBox(tv):SetSize(FILL)
    local right = mk("HorizontalBox", tree)
    U.pillUpd = mkPill(tree, right, true)
    U.pillUpd.box:SetVisibility(1)
    U.closeBtn = mkButton(tree, C.arrow, C.arrowHi, C.arrowPress, 8)
    local x = mkText(tree, 18, C.text, false)
    x:SetText(FText("×"))
    centerSlot(U.closeBtn:SetContent(x), pad(0, 0, 0, 2))
    local xs = right:AddChildToHorizontalBox(sized(tree, U.closeBtn, 32, 32))
    xs:SetVerticalAlignment(2)
    xs:SetPadding(pad(10, 0, 0, 0))
    top:AddChildToHorizontalBox(right):SetVerticalAlignment(1)
    vb:AddChildToVerticalBox(top)
    -- la carte de la page : lignes, tableau ou journal
    local card = mkBorder(tree, C.card, 12, C.grid, 1, pad(6, 6, 6, 6))
    local cardSlot = vb:AddChildToVerticalBox(card)
    cardSlot:SetSize(FILL)
    cardSlot:SetPadding(pad(0, 16, 0, 0))
    local cv = mk("VerticalBox", tree)
    card:SetContent(cv)
    U.rowsBox = mk("VerticalBox", tree)
    cv:AddChildToVerticalBox(U.rowsBox)
    U.rows = {}
    for i = 1, ROWS do U.rows[i] = buildRow(tree, U.rowsBox) end
    buildTable(tree, cv)
    buildJournal(tree, cv)
end

local function buildMenu(tree, canvas)
    -- fond invisible sur tout l'ecran : menu ouvert, les clics restent au menu (pas de tir par erreur)
    local catcher = mkButton(tree, nil, nil, nil)
    local cs = canvas:AddChildToCanvas(catcher)
    cs:SetAnchors({ Minimum = { X = 0, Y = 0 }, Maximum = { X = 1, Y = 1 } })
    cs:SetOffsets(ZERO)
    catcher:SetVisibility(1)
    U.menu = catcher
    U.window = sized(tree, nil, WIN_W, WIN_H)
    U.win = mkBorder(tree, alpha(C.win, cfg.menu_opacite / 100), 14, C.line, 1, pad(1, 1, 1, 1))
    fillSlot(U.window:SetContent(U.win))
    U.menuSlot = catcher:SetContent(U.window)
    U.c.op = cfg.menu_opacite
    placeMenu()
    local hb = mk("HorizontalBox", tree)
    U.win:SetContent(hb)
    buildSidebar(tree, hb)
    local _, vl = rule(tree, 1, nil)
    hb:AddChildToHorizontalBox(vl):SetVerticalAlignment(0)
    buildContent(tree, hb)
end

-- etiquettes des joueurs et aide de la camera libre (sous le menu)
local function buildLabels(tree, canvas)
    U.labels = {}
    for i = 1, MAX_LABELS do
        local b = mkBorder(tree, C.esp, "demi", nil, 0, pad(9, 2, 9, 3))
        local t = mkText(tree, 13, C.moss, true)
        t:SetShadowOffset({ X = 1, Y = 1 })
        t:SetShadowColorAndOpacity({ R = 0, G = 0, B = 0, A = 0.6 })
        b:SetContent(t)
        local s = canvas:AddChildToCanvas(b)
        s:SetAutoSize(true)
        s:SetAlignment({ X = 0.5, Y = 1 })
        s:SetPosition({ X = -500, Y = -500 })
        b:SetVisibility(1)
        U.labels[i] = { text = t, box = b, slot = s, shown = false }
    end

    U.hintBox = mkBorder(tree, C.toast, "demi", C.line, 1, pad(16, 7, 16, 8))
    U.hint = mkText(tree, 13, C.text, false)
    U.hintBox:SetContent(U.hint)
    local hs = canvas:AddChildToCanvas(U.hintBox)
    hs:SetAutoSize(true)
    hs:SetAnchors({ Minimum = { X = 0.5, Y = 1 }, Maximum = { X = 0.5, Y = 1 } })
    hs:SetAlignment({ X = 0.5, Y = 1 })
    hs:SetPosition({ X = 0, Y = -150 })
    U.hintBox:SetVisibility((S.libre or S.spec) and 3 or 1)
    U.hintKey = nil
end

-- message en haut au centre (par-dessus le menu)
local function buildToast(tree, canvas)
    U.toast = mkBorder(tree, C.toast, "demi", alpha(C.accent, 0.8), 1.5, pad(12, 7, 20, 8))
    local th = mk("HorizontalBox", tree)
    U.toast:SetContent(th)
    local icon = texture("ver.png")
    if icon then
        local s = th:AddChildToHorizontalBox(sized(tree, mkImage(tree, icon), 32, 25))
        s:SetVerticalAlignment(2)
        s:SetPadding(pad(0, 0, 10, 0))
    end
    U.note = mkText(tree, 15, C.text, true)
    th:AddChildToHorizontalBox(U.note):SetVerticalAlignment(2)
    local ns = canvas:AddChildToCanvas(U.toast)
    ns:SetAutoSize(true)
    ns:SetAnchors({ Minimum = { X = 0.5, Y = 0 }, Maximum = { X = 0.5, Y = 0 } })
    ns:SetAlignment({ X = 0.5, Y = 0 })
    ns:SetPosition({ X = 0, Y = 64 })
    U.toast:SetVisibility(1)
end

buildUI = function()
    if clock < uiRetryAt then return false end
    if valid(U.root) then pcall(function() U.root:RemoveFromParent() end) end
    local noteText, noteUntil = U.noteText, U.noteUntil
    local t0 = os.clock()
    U = { c = {} }
    applyTheme()
    local gi = FindFirstOf("GameInstance")
    if not valid(gi) then return false end
    uiRetryAt = clock + 5
    uiCount = uiCount + 1
    local id = UI_ID .. "_" .. uiCount
    local w = StaticConstructObject(obj("UserWidget"), gi, FN(id))
    local tree = StaticConstructObject(obj("WidgetTree"), w, FN(id .. "Tree"))
    w.WidgetTree = tree
    local n0 = wCount
    local canvas = mk("CanvasPanel", tree)
    tree.RootWidget = canvas
    U.root, U.tree, U.canvas = w, tree, canvas

    local okL, errL = pcall(buildLabels, tree, canvas)
    if not okL then errOnce("etiquettes", errL) end
    local okM, errM = pcall(buildMenu, tree, canvas)
    if not okM then
        errOnce("menu", errM)
        if valid(U.menu) then pcall(function() U.menu:RemoveFromParent() end) end
        U.menu, U.rows = nil, nil
    end
    local okT, errT = pcall(buildToast, tree, canvas)
    if not okT then errOnce("message", errT) end

    pcall(function() canvas:SetVisibility(4) end)
    w:SetVisibility(4)
    w:AddToViewport(60)
    uiRetryAt = 0
    if S.menu and U.menu then
        pcall(function() U.menu:SetVisibility(MOUSE and 0 or 4) end)
    end
    -- un message encore a l'ecran (changement de couleur) reste affiche
    if noteText and noteUntil and clock < noteUntil and valid(U.note) then
        pcall(function()
            U.note:SetText(FText(noteText))
            U.toast:SetVisibility(3)
        end)
        U.noteText, U.noteUntil = noteText, noteUntil
    end
    local icons = 0
    for k in pairs(TEX) do if k:find("^ic%-") then icons = icons + 1 end end
    log(("interface prete : %d elements, menu %s, images %s, coins carres %d, boutons simples %d, souris %s, icones %d, couleur %s, %d ms"):format(
        wCount - n0, okM and "ok" or "ABSENT", (TEX["ver.png"] and "oui" or "non"), U.square or 0, U.plainButtons or 0,
        MOUSE and "oui" or "non (chargeur ancien)", icons, cfg.theme, round((os.clock() - t0) * 1000)))
    return true
end
end -- bloc de construction

notify = function(text, secs)
    log("message : " .. text)
    U.noteText = text
    U.noteUntil = clock + (secs or 3)
    if not valid(U.note) then return end
    pcall(function()
        U.note:SetText(FText(text))
        U.toast:SetVisibility(3)
    end)
end

local function noteTick()
    if U.noteUntil and clock >= U.noteUntil then
        U.noteUntil, U.noteText = nil, nil
        if valid(U.toast) then pcall(function() U.toast:SetVisibility(1) end) end
    end
end

---------------------------------------------------------------------------------------------------
-- Launcher (cache pendant le jeu) : son etat dans runtime\launcher.txt, nos demandes dans vers-launcher.txt
---------------------------------------------------------------------------------------------------
local LAUNCHER_PATH = RUNTIME .. "\\launcher.txt"
local REQUEST_PATH = RUNTIME .. "\\vers-launcher.txt"
local LS = {}

local function readLauncher()
    local st = {}
    local t = readFile(LAUNCHER_PATH)
    if t then
        for line in (t .. "\n"):gmatch("([^\r\n]*)\r?\n") do
            local k, v = line:match("^%s*([%w_]+)%s*=%s*(.-)%s*$")
            if k then st[k] = v end
        end
    end
    local beat = tonumber(st.battement or "")
    st.vivant = beat ~= nil and math.abs(os.time() - beat) <= 45
    LS = st
end

local function askLauncher(what)
    local f = io.open(REQUEST_PATH, "a")
    if not f then return false end
    f:write(what .. "\n")
    f:close()
    return true
end

-- texte, pastille et couleur de la ligne "Mises a jour"
local function updInfo()
    if not LS.vivant then return "launcher fermé", "VÉRIFIER", "muted" end
    if S.updAsk or LS.maj == "verification" then return "recherche…", "…", "gold" end
    local m = LS.maj
    if m == "a_jour" then return "à jour", "VÉRIFIER", "green" end
    if m == "recue" then return (LS.maj_texte and LS.maj_texte ~= "") and LS.maj_texte or "nouvelle version reçue", "VÉRIFIER", "gold" end
    if m == "hors_ligne" then return "hors ligne", "RÉESSAYER", "orange" end
    if m == "desactivees" then return "désactivées", "—", "muted" end
    if m == "rien" then return "rien en ligne pour l'instant", "VÉRIFIER", "muted" end
    return "…", "VÉRIFIER", "muted"
end

local function updWatch()
    local a = S.updAsk
    if not a then return end
    if LS.verifie ~= a.seen and LS.maj ~= "verification" then
        S.updAsk = nil
        notify("Mises à jour : " .. (updInfo()), 4)
    elseif clock > a.untilT then
        S.updAsk = nil
        notify("Le launcher n'a pas répondu", 3)
    end
end

local function uninstallPending()
    local u = S.uninst
    if u and clock - u.at < 3 then return u.want end
    return LS.desinstallation == "1"
end

---------------------------------------------------------------------------------------------------
-- Joueurs : Steam ID (lu par la bibliotheque Steam du jeu), joueurs marques (fichier sur ce PC)
---------------------------------------------------------------------------------------------------
local P = { path = BASE .. "\\joueurs-marques.txt", marks = nil, steam = {}, list = {}, at = -1 }

function P.loadMarks()
    if P.marks then return P.marks end
    P.marks = {}
    for line in ((readFile(P.path) or "") .. "\n"):gmatch("([^\r\n]*)\r?\n") do
        local id, nm = line:match("^%s*([^#%s][^=]-)%s*=%s*(.-)%s*$")
        if id then P.marks[id] = nm end
    end
    return P.marks
end

function P.saveMarks()
    local out = { "# Asticot Mode - joueurs marques (note perso, reste sur ce PC) : identifiant = nom" }
    local ids = {}
    for id in pairs(P.marks or {}) do ids[#ids + 1] = id end
    table.sort(ids)
    for _, id in ipairs(ids) do out[#out + 1] = id .. " = " .. P.marks[id] end
    writeFile(P.path, table.concat(out, "\n") .. "\n")
end

function P.markCount()
    local n = 0
    for _ in pairs(P.loadMarks()) do n = n + 1 end
    return n
end

-- marque / demarque (identifiant = Steam ID, ou "nom:..." si le Steam ID est illisible)
function P.toggle(key, name)
    local m = P.loadMarks()
    if m[key] then
        m[key] = nil
        notify(name .. " n'est plus marqué", 2)
    else
        m[key] = name
        notify(name .. " est marqué (note perso, sur ce PC)", 3)
    end
    P.saveMarks()
end

function P.steamOf(ps)
    local a = ps:GetAddress()
    local e = P.steam[a]
    if e and (e.id or clock < e.retry) then return e.id end
    local id
    pcall(function()
        local lib = obj("SU")
        local t = lib:BreakSteamID(lib:GetSteamIdFromPlayerState(ps))
        if type(t) ~= "string" then t = t:ToString() end
        id = t:match("^(%d%d%d%d%d%d%d%d%d%d%d%d%d%d%d%d%d)$")
    end)
    P.steam[a] = { id = id, retry = clock + 5 }
    return id
end

-- joueurs de la partie (une lecture par quart de seconde au plus)
function P.players()
    if P.at == clock then return P.list end
    P.at = clock
    local out = {}
    local ok, err = pcall(function()
        local gs = obj("GS"):GetGameState(S.pawn)
        local arr = gs.PlayerArray
        local mine = S.pawn.PlayerState
        local zeros = 0
        for i = 1, #arr do
            local ps = arr[i]
            if valid(ps) then
                local nm = "?"
                pcall(function() nm = ps:GetPlayerName():ToString() end)
                local ping = 0
                pcall(function() ping = round(ps:GetPingInMilliseconds()) end)
                local me = same(ps, mine)
                if not me and ping == 0 then zeros = zeros + 1 end
                local id = P.steamOf(ps)
                out[#out + 1] = { name = cut(nm, 32), ping = ping, me = me, steam = id, key = id or ("nom:" .. nm) }
            end
        end
        -- l'hote n'a pas de connexion : son ping est 0 vu des invites (plusieurs a 0 : "hote ?")
        for _, r in ipairs(out) do
            if r.me then r.host = S.host
            elseif not S.host and r.ping == 0 then r.host = (zeros == 1) and true or "?" end
        end
    end)
    if not ok then errOnce("joueurs", err) end
    P.list = out
    return out
end

function P.me()
    for _, r in ipairs(P.players()) do if r.me then return r end end
    return nil
end

function P.level()
    if P.levelOf == S.addr then return P.levelName end
    P.levelOf, P.levelName = S.addr, nil
    pcall(function()
        local n = obj("GS"):GetCurrentLevelName(S.pawn, true)
        if type(n) ~= "string" then n = n:ToString() end
        if n ~= "" then P.levelName = n end
    end)
    return P.levelName
end

---------------------------------------------------------------------------------------------------
-- Notes sur les joueurs, alerte des joueurs marques, chrono et parties jouees, profils, couleur perso
-- (tout reste dans des fichiers sur ce PC, rien n'est envoye)
---------------------------------------------------------------------------------------------------
F.TAGS = { "", "ami", "sympa", "bon joueur", "nouveau", "à surveiller", "à éviter" }
F.notesPath = BASE .. "\\joueurs-notes.txt"
F.statsPath = BASE .. "\\statistiques.txt"

-- une valeur du fichier de notes : sans "|" ni retour a la ligne
function F.clean(s)
    return (tostring(s or ""):gsub("[|\r\n]", " "):gsub("^%s+", ""):gsub("%s+$", ""))
end

-- joueurs-notes.txt : identifiant | nom | vu le | parties ensemble | note | texte libre
function F.loadNotes()
    if F.notes then return F.notes end
    F.notes = {}
    F.notesText = readFile(F.notesPath) or ""
    for line in (F.notesText .. "\n"):gmatch("([^\r\n]*)\r?\n") do
        if not line:match("^%s*#") and line:find("|", 1, true) then
            local f = {}
            for part in (line .. "|"):gmatch("([^|]*)|") do f[#f + 1] = part:match("^%s*(.-)%s*$") end
            if f[1] and f[1] ~= "" then
                F.notes[f[1]] = { nom = f[2] or "", vu = f[3] or "", parties = tonumber(f[4]) or 0, note = f[5] or "", texte = f[6] or "" }
            end
        end
    end
    return F.notes
end

function F.saveNotes()
    local N = F.loadNotes()
    local out = { "# Asticot Mode - notes sur les joueurs (sur ce PC, jamais envoye aux autres)",
        "# identifiant | nom | vu le | parties ensemble | note | texte libre (a ecrire ici, a la main)" }
    local ids = {}
    for id in pairs(N) do ids[#ids + 1] = id end
    table.sort(ids)
    for _, id in ipairs(ids) do
        local n = N[id]
        out[#out + 1] = table.concat({ id, F.clean(n.nom), F.clean(n.vu), tostring(n.parties), F.clean(n.note), F.clean(n.texte) }, " | ")
    end
    local t = table.concat(out, "\n") .. "\n"
    if writeFile(F.notesPath, t) then F.notesText, F.notesDirty = t, false end
end

-- fiche d'un joueur (creee si on donne son nom)
function F.rec(key, name)
    local N = F.loadNotes()
    key = F.clean(key)
    local n = N[key]
    if not n and name then
        n = { nom = F.clean(name), vu = "", parties = 0, note = "", texte = "" }
        N[key] = n
    end
    return n
end

function F.noteCount()
    local c = 0
    for _ in pairs(F.loadNotes()) do c = c + 1 end
    return c
end

function F.noteTag(key)
    local n = F.rec(key)
    return (n and n.note ~= "") and n.note or "aucune"
end

function F.cycleNote(key, name, s)
    local n = F.rec(key, name)
    local i = 1
    for k, t in ipairs(F.TAGS) do if t == n.note then i = k end end
    n.note = F.TAGS[((i - 1 + s) % #F.TAGS) + 1]
    F.saveNotes()
end

-- "2026-12-14" -> "aujourd'hui", "le 14/12" (ou "le 14/12/2025")
function F.dateFr(d)
    local y, m, j = tostring(d or ""):match("^(%d+)%-(%d+)%-(%d+)$")
    if not y then return nil end
    if d == os.date("%Y-%m-%d") then return "aujourd'hui" end
    return "le " .. j .. "/" .. m .. (y ~= os.date("%Y") and ("/" .. y) or "")
end

function F.noteHint(key, here)
    local n = F.rec(key)
    local t = {}
    if here then t[1] = "ici"
    elseif n and F.dateFr(n.vu) then t[1] = "vu " .. F.dateFr(n.vu) end
    if n and n.parties > 0 then t[#t + 1] = n.parties .. (n.parties > 1 and " parties ensemble" or " partie ensemble") end
    if n and n.texte ~= "" then t[#t + 1] = n.texte end
    return cut(table.concat(t, " · "), 90)
end

-- colonne Ping du tableau des joueurs marques absents
function F.seenShort(key)
    local n = F.rec(key)
    local d = n and F.dateFr(n.vu)
    if not d then return "" end
    if d == "aujourd'hui" then return "vu auj." end
    return "vu " .. d:gsub("^le ", "")
end

-- statistiques.txt : parties commencees et temps passe en partie
function F.loadStats()
    if F.stats then return F.stats end
    local t = readFile(F.statsPath) or ""
    F.stats = { parties = tonumber(t:match("parties%s*=%s*(%d+)")) or 0, temps = tonumber(t:match("temps_partie%s*=%s*(%d+)")) or 0 }
    return F.stats
end

function F.saveStats()
    local s = F.loadStats()
    writeFile(F.statsPath, "# Asticot Mode - parties jouees (sur ce PC)\nparties = " .. s.parties .. "\ntemps_partie = " .. s.temps .. "\n")
end

function F.chrono(sec)
    sec = math.max(0, math.floor(sec))
    local h, m, s = sec // 3600, (sec % 3600) // 60, sec % 60
    if h > 0 then return string.format("%d h %02d:%02d", h, m, s) end
    return string.format("%d:%02d", m, s)
end

function F.duree(sec)
    sec = math.max(0, math.floor(sec))
    if sec < 60 then return "moins d'une minute" end
    local h, m = sec // 3600, (sec % 3600) // 60
    if h > 0 then return string.format("%d h %02d", h, m) end
    return m .. " min"
end

-- lobby -> partie : une partie de plus ; partie -> lobby : son temps est ajoute
-- (rien n'est compte pendant une partie simulee, ni pour une partie deja commencee a l'injection)
function F.watchRound(inGame)
    if S.fakeGate then return end
    if F.lastIn == false and inGame then
        F.round = { t = os.time(), at = clock }
        F.rounds = F.rounds + 1
        local s = F.loadStats()
        s.parties = s.parties + 1
        F.saveStats()
        log("partie commencée (" .. F.rounds .. " cette session, " .. s.parties .. " au total)")
    elseif F.lastIn == true and not inGame then
        F.roundEnd()
    end
    F.lastIn = inGame
end

function F.roundEnd()
    if not F.round then return end
    local s = F.loadStats()
    local d = os.time() - F.round.t
    s.temps = s.temps + d
    F.round = nil
    F.saveStats()
    log("partie terminée (" .. F.duree(d) .. ")")
end

-- une fois par seconde : joueurs vus (date), parties ensemble, alerte quand un joueur marque arrive
function F.tick()
    if clock >= (F.reread or 0) then
        -- fichier de notes modifie a la main pendant le jeu : relu
        F.reread = clock + 5
        local t = readFile(F.notesPath)
        if t and t ~= F.notesText then F.notes = nil end
    end
    local marks = P.loadMarks()
    local today = os.date("%Y-%m-%d")
    local fresh = {}
    local count = F.round and not F.round.counted and clock >= F.round.at + 5
    for _, r in ipairs(P.players()) do
        if not r.me and r.name ~= "?" then
            local n = F.rec(r.key, r.name)
            local nm = F.clean(r.name)
            if n.vu ~= today or n.nom ~= nm then n.vu, n.nom, F.notesDirty = today, nm, true end
            if count then n.parties, F.notesDirty = n.parties + 1, true end
            local last = F.lastSeen[r.key]
            if marks[r.key] and (not last or clock - last > 60) then
                fresh[#fresh + 1] = r.name .. (n.note ~= "" and (" (" .. n.note .. ")") or "")
            end
            F.lastSeen[r.key] = clock
        end
    end
    if count then F.round.counted = true end
    if #fresh > 0 then
        notify((#fresh > 1 and "Joueurs marqués dans la partie : " or "Joueur marqué dans la partie : ") .. table.concat(fresh, ", "), 6)
    end
    if F.notesDirty and clock >= (F.saveAt or 0) then
        F.saveAt = clock + 10
        F.saveNotes()
    end
end

-- au retrait : temps de la partie en cours et notes enregistres
function F.flush()
    if F.round then
        local s = F.loadStats()
        s.temps = s.temps + (os.time() - F.round.t)
        F.round.t = os.time()
        F.saveStats()
    end
    if F.notesDirty then F.saveNotes() end
end

-- profils de reglages : profil-1.txt a profil-3.txt (tous les reglages sauf les touches)
function F.profPath(n) return BASE .. "\\profil-" .. n .. ".txt" end

function F.profInfo(n)
    if F.prof[n] == nil then
        local t = readFile(F.profPath(n))
        F.prof[n] = t and (t:match("# enregistre le ([^\r\n]+)") or "?") or false
    end
    return F.prof[n]
end

function F.profSave(n)
    local stamp = os.date("%d/%m à %H:%M")
    if writeFile(F.profPath(n), "# Asticot Mode - profil " .. n .. " (les touches ne sont pas changees au chargement)\n# enregistre le " .. stamp .. "\n" .. configText()) then
        F.prof[n] = stamp
        notify("Profil " .. n .. " enregistré", 3)
        log("profil " .. n .. " enregistre")
    else
        notify("Profil " .. n .. " : impossible d'écrire le fichier", 4)
    end
end

function F.colKey() return cfg.theme .. "/" .. cfg.theme_r .. "," .. cfg.theme_g .. "," .. cfg.theme_b end

function F.profLoad(n)
    local t = readFile(F.profPath(n))
    if not t then notify("Profil " .. n .. " vide : enregistre-le d'abord", 3) return end
    local keep = {}
    for _, k in ipairs(KEY_FIELDS) do keep[k] = cfg[k] end
    local wasFov, wasCol = cfg.fov_actif, F.colKey()
    parseConfig(t)
    for k, v in pairs(keep) do cfg[k] = v end
    sanitize()
    cfgDirty = true
    if F.colKey() ~= wasCol then S.rebuild = true end
    if S.pawn then
        applyFov(wasFov == 1 and cfg.fov_actif == 0)
        placeMenu()
        applyLook()
    end
    notify("Profil " .. n .. " chargé", 3)
    log("profil " .. n .. " charge")
end

-- couleur perso : la fenetre est refaite une demi-seconde apres le dernier reglage
function F.adjCol(key)
    return function(sign)
        cfg[key] = clamp(cfg[key] + 5 * sign, 0, 255)
        cfg.theme = "perso"
        cfgDirty = true
        F.rebuildAt = clock + 0.5
    end
end

-- couleur montree dans la ligne "Couleur" (la couleur perso avant que la fenetre soit refaite)
function F.accentNow()
    if cfg.theme ~= "perso" then return C.accent end
    local k = F.colKey()
    if F.pk ~= k then F.pk, F.pc = k, col(cfg.theme_r, cfg.theme_g, cfg.theme_b) end
    return F.pc
end

---------------------------------------------------------------------------------------------------
-- Contenu des pages
---------------------------------------------------------------------------------------------------
local function toggleTP() if S.tp then stopTP() else startTP() end end
local function toggleFree() if S.libre then stopFree() else startFree() end end
local function toggleEsp() if S.esp then stopEsp() else startEsp() end end

-- actions a confirmer (deux fois) et demandes au launcher
local ACT = {}
function ACT.armed(what) return S.armed ~= nil and S.armed.what == what and clock < S.armed.untilT end
function ACT.arm(what, msg)
    S.armed = { what = what, untilT = clock + 4 }
    notify(msg, 4)
end

function ACT.eject()
    if not HOST.ejecter then return end
    if ACT.armed("ejecter") then
        S.armed = nil
        log("retrait demande depuis le menu")
        HOST.ejecter()
    else
        ACT.arm("ejecter", "Encore une fois pour retirer Asticot Mode du jeu")
    end
end

function ACT.update()
    readLauncher()
    if not LS.vivant then notify("Le launcher est fermé : ouvre-le pour chercher une mise à jour", 4) return end
    if LS.maj == "desactivees" then notify("Les mises à jour ne sont pas réglées dans ce launcher", 4) return end
    if S.updAsk then return end
    if askLauncher("verifier") then
        S.updAsk = { untilT = clock + 25, seen = LS.verifie }
        notify("Recherche d'une mise à jour…", 3)
    end
end

function ACT.uninstall()
    readLauncher()
    if uninstallPending() then
        askLauncher("annuler-desinstallation")
        S.uninst = { want = false, at = clock }
        notify("Désinstallation annulée", 3)
        return
    end
    if not LS.vivant then notify("Le launcher est fermé : ouvre-le pour désinstaller", 4) return end
    if ACT.armed("desinstaller") then
        S.armed = nil
        askLauncher("desinstaller")
        S.uninst = { want = true, at = clock }
        notify("Asticot Mode sera désinstallé à la fermeture du jeu", 5)
    else
        ACT.arm("desinstaller", "Encore une fois : désinstaller à la fermeture du jeu")
    end
end

-- ITEMS(page, sous-onglet) : la liste des lignes (L.table : tableau des joueurs, L.journal : journal)
local ITEMS
do
local function adjust(key, step, lo, hi, after)
    return function(sign)
        cfg[key] = clamp(cfg[key] + step * sign, lo, hi)
        cfgDirty = true
        if after then after() end
    end
end
local function frac(key, lo, hi) return function() return (cfg[key] - lo) / (hi - lo) end end
local function num(key, unit) return function() return tostring(cfg[key]) .. (unit or "") end end

local AVATARS = { "auto", "1.6.1", "ancien" }
local function cycleAvatar(sign)
    local i = 1
    for k, v in ipairs(AVATARS) do if v == cfg.avatar then i = k end end
    cfg.avatar = AVATARS[((i - 1 + sign) % #AVATARS) + 1]
    cfgDirty = true
    applyLook()
end

local POSITIONS = { "gauche", "centre", "droite" }
local function cyclePos(sign)
    local i = 1
    for k, v in ipairs(POSITIONS) do if v == cfg.menu_pos then i = k end end
    cfg.menu_pos = POSITIONS[((i - 1 + sign) % #POSITIONS) + 1]
    cfgDirty = true
    placeMenu()
end

local function themeName()
    for _, t in ipairs(THEMES) do if t.id == cfg.theme then return t.name end end
    return cfg.theme
end
local function cycleTheme(sign)
    local i = 1
    for k, t in ipairs(THEMES) do if t.id == cfg.theme then i = k end end
    cfg.theme = THEMES[((i - 1 + sign) % #THEMES) + 1].id
    cfgDirty = true
    S.rebuild = true   -- les couleurs sont dans les styles des boutons : la fenetre est refaite
end

-- touche libre pour ce reglage ? (pas deja prise par un autre mod ni par un autre reglage d'Asticot)
local function keyFree(k, field)
    if k == "" then return true end
    if not KEY_OK[k] or INFO.taken[k] then return false end
    for _, f in ipairs(KEY_FIELDS) do
        if f ~= field and cfg[f] == k then return false end
    end
    return true
end

local function cycleKey(field, allowNone)
    return function(sign)
        local list = {}
        if allowNone then list[1] = "" end
        for _, k in ipairs(KEY_CHOICES) do list[#list + 1] = k end
        local cur = 1
        for i, k in ipairs(list) do if k == cfg[field] then cur = i end end
        for step = 1, #list do
            local i = ((cur - 1 + sign * step) % #list) + 1
            if keyFree(list[i], field) then
                cfg[field] = list[i]
                cfgDirty = true
                return
            end
        end
    end
end

local function keyValue(field) return function() return pretty(cfg[field]) end end
local function gatedHint() return S.allowed and "au lobby ou quand tu es mort" or "bloqué : partie en cours, tu es vivant" end
local function add(L, it) L[#L + 1] = it return it end

local function camera(L, seg)
    if seg == 1 then
        add(L, { kind = "section", label = "CHAMP DE VISION", hint = "partout, même en partie" })
        if S.lpfov then
            add(L, { kind = "info", label = "Champ de vision", hint = "réglé par le mod LPFOV", value = function() return tostring(round(pawnFov())) end })
        else
            add(L, { kind = "toggle", label = "Champ de vision perso", hint = "sinon celui du jeu (103)",
                on = function() return cfg.fov_actif == 1 end, enter = toggleFov })
            add(L, { kind = "adjust", label = "Champ de vision",
                value = function() return tostring(cfg.fov_actif == 1 and cfg.fov or GAME_FOV) end,
                frac = function() return ((cfg.fov_actif == 1 and cfg.fov or GAME_FOV) - 60) / 90 end,
                adj = function(s) setFov((cfg.fov_actif == 1 and cfg.fov or GAME_FOV) + 5 * s) end })
        end
    elseif seg == 2 then
        add(L, { kind = "section", label = "3E PERSONNE", hint = gatedHint })
        add(L, { kind = "toggle", label = "3e personne", key = "touche_3p", gated = true, on = function() return S.tp end, enter = toggleTP })
        add(L, { kind = "choice", label = "Vue", value = function() return cfg.tp_vue == "face" and "de face" or "de dos" end,
            adj = function() cfg.tp_vue = (cfg.tp_vue == "face") and "dos" or "face" cfgDirty = true end })
        add(L, { kind = "adjust", label = "Distance", value = num("tp_distance", " cm"), frac = frac("tp_distance", 60, 800), adj = adjust("tp_distance", 20, 60, 800) })
        add(L, { kind = "adjust", label = "Hauteur", value = num("tp_hauteur", " cm"), frac = frac("tp_hauteur", -150, 300), adj = adjust("tp_hauteur", 10, -150, 300) })
        add(L, { kind = "adjust", label = "Épaule", hint = "négatif = à gauche", value = num("tp_epaule", " cm"), frac = frac("tp_epaule", -200, 200), adj = adjust("tp_epaule", 10, -200, 200) })
        add(L, { kind = "choice", label = "Apparence de l'avatar", value = function()
                local m = cfg.avatar
                if m == "auto" then return "auto · " .. (lookMode() == "ancien" and "ancien" or "1.6.1") end
                return m == "ancien" and "ancien skin" or m
            end, adj = cycleAvatar })
    elseif seg == 3 then
        add(L, { kind = "section", label = "CAMÉRA LIBRE", hint = gatedHint })
        add(L, { kind = "toggle", label = "Caméra libre", key = "touche_libre", gated = true, on = function() return S.libre end, enter = toggleFree })
        add(L, { kind = "adjust", label = "Vitesse", hint = "Maj = x3", value = num("libre_vitesse", " cm/s"), frac = frac("libre_vitesse", 100, 5000), adj = adjust("libre_vitesse", 100, 100, 5000) })
        add(L, { kind = "adjust", label = "Sensibilité de la souris", value = function() return string.format("%.2f", cfg.libre_sensibilite) end,
            frac = frac("libre_sensibilite", 0.01, 2), adj = adjust("libre_sensibilite", 0.01, 0.01, 2) })
        add(L, { kind = "info", label = "Commandes", value = "ZQSD / WASD · Espace · Ctrl · Maj" })
    else
        add(L, { kind = "section", label = "SPECTATEUR", hint = gatedHint })
        add(L, { kind = "toggle", label = "Suivre un joueur", key = "touche_spec", gated = true, on = function() return S.spec end, enter = F.toggleSpec })
        add(L, { kind = "choice", label = "Joueur suivi", value = function() return (S.spec and V.spec and V.spec.name) or "—" end,
            adj = function(s) if S.spec then F.specNext(s) else notify("Active d'abord le spectateur", 2) end end })
        add(L, { kind = "adjust", label = "Distance", value = num("spec_distance", " cm"), frac = frac("spec_distance", 100, 1000), adj = adjust("spec_distance", 25, 100, 1000) })
        add(L, { kind = "adjust", label = "Hauteur", value = num("spec_hauteur", " cm"), frac = frac("spec_hauteur", -100, 300), adj = adjust("spec_hauteur", 10, -100, 300) })
        add(L, { kind = "info", label = "Changer de joueur", value = "← → quand le menu est fermé" })
        add(L, { kind = "info", label = "Ce que tu vois", value = "le joueur et son nom, jamais son rôle" })
    end
end

local function style(L, seg)
    if seg == 1 then
        add(L, { kind = "section", label = "FENÊTRE", hint = "enregistré tout seul" })
        add(L, { kind = "choice", label = "Couleur", value = themeName, color = F.accentNow, adj = cycleTheme })
        add(L, { kind = "adjust", label = "Taille", value = num("menu_taille", " %"), frac = frac("menu_taille", 70, 140), adj = adjust("menu_taille", 5, 70, 140, placeMenu) })
        add(L, { kind = "adjust", label = "Opacité du fond", value = num("menu_opacite", " %"), frac = frac("menu_opacite", 60, 100), adj = adjust("menu_opacite", 5, 60, 100) })
        add(L, { kind = "choice", label = "Position", value = function() return cfg.menu_pos end, adj = cyclePos })
        add(L, { kind = "adjust", label = "Écart du bord", hint = "à gauche ou à droite", value = num("menu_x"), frac = frac("menu_x", 0, 1200), adj = adjust("menu_x", 20, 0, 1200, placeMenu) })
        add(L, { kind = "adjust", label = "Écart du haut", value = num("menu_y"), frac = frac("menu_y", 0, 900), adj = adjust("menu_y", 20, 0, 900, placeMenu) })
    elseif seg == 2 then
        add(L, { kind = "section", label = "COULEUR PERSO", hint = "la fenêtre change une demi-seconde après" })
        add(L, { kind = "choice", label = "Couleur", value = themeName, color = F.accentNow, adj = cycleTheme })
        add(L, { kind = "adjust", label = "Rouge", value = num("theme_r"), frac = frac("theme_r", 0, 255), adj = F.adjCol("theme_r") })
        add(L, { kind = "adjust", label = "Vert", value = num("theme_g"), frac = frac("theme_g", 0, 255), adj = F.adjCol("theme_g") })
        add(L, { kind = "adjust", label = "Bleu", value = num("theme_b"), frac = frac("theme_b", 0, 255), adj = F.adjCol("theme_b") })
        add(L, { kind = "info", label = "Code de la couleur", value = function() return string.format("#%02X%02X%02X", cfg.theme_r, cfg.theme_g, cfg.theme_b) end })
    else
        add(L, { kind = "section", label = "PROFILS", hint = "tous les réglages sauf les touches" })
        for n = 1, 3 do
            add(L, { kind = "action", label = "Profil " .. n, enter = function() F.profLoad(n) end, info = function()
                local d = F.profInfo(n)
                if not d then return "vide", "VIDE", "muted" end
                return "enregistré le " .. d, "CHARGER", "accent"
            end })
            add(L, { kind = "action", label = "Enregistrer dans le profil " .. n, enter = function()
                if F.profInfo(n) and not ACT.armed("profil" .. n) then
                    ACT.arm("profil" .. n, "Encore une fois pour remplacer le profil " .. n)
                    return
                end
                S.armed = nil
                F.profSave(n)
            end, info = function()
                if ACT.armed("profil" .. n) then return "encore une fois pour confirmer", "CONFIRMER ?", "gold" end
                return "les réglages actuels", "ENREGISTRER", "moss"
            end })
        end
    end
end

local function session(L, seg)
    if seg == 1 then
        add(L, { kind = "section", label = "PARTIE" })
        add(L, { kind = "info", label = "État", chip = function()
            if not S.inGame then return "LOBBY", "green" end
            return S.alive and "EN PARTIE" or "MORT", S.alive and "gold" or "muted"
        end })
        add(L, { kind = "info", label = "Hôte", value = function()
            if S.host then return "toi" end
            for _, r in ipairs(P.players()) do if r.host == true then return r.name end end
            return "un autre joueur"
        end })
        add(L, { kind = "info", label = "Joueurs", value = function() return tostring(#P.players()) end })
        add(L, { kind = "info", label = "Carte", value = function() return P.level() or "—" end })
        add(L, { kind = "section", label = "TOI" })
        add(L, { kind = "info", label = "Nom", value = function() local me = P.me() return me and me.name or "?" end })
        add(L, { kind = "info", label = "Steam ID", value = function() local me = P.me() return me and me.steam or "indisponible (Steam fermé ?)" end })
    elseif seg == 2 then
        add(L, { kind = "section", label = "CHRONO" })
        add(L, { kind = "info", label = "Partie en cours", value = function()
            if F.round then return F.chrono(os.time() - F.round.t) end
            return S.inGame and "commencée avant Asticot Mode" or "au lobby"
        end })
        add(L, { kind = "info", label = "Asticot Mode lancé depuis", value = function() return F.chrono(os.time() - F.t0) end })
        add(L, { kind = "section", label = "PARTIES JOUÉES", hint = "comptées sur ce PC" })
        add(L, { kind = "info", label = "Cette session", value = function() return tostring(F.rounds) end })
        add(L, { kind = "info", label = "Au total", value = function() return tostring(F.loadStats().parties) end })
        add(L, { kind = "info", label = "Temps en partie", value = function()
            return F.duree(F.loadStats().temps + (F.round and (os.time() - F.round.t) or 0))
        end })
        add(L, { kind = "info", label = "Joueurs rencontrés", value = function() return tostring(F.noteCount()) end })
    else
        add(L, { kind = "section", label = "VERSIONS" })
        add(L, { kind = "info", label = "Menu", value = "v" .. VERSION })
        add(L, { kind = "info", label = "Chargeur", value = "v" .. tostring(HOST.chargeur or "?") })
        add(L, { kind = "info", label = "Launcher", value = function()
            if not LS.vivant then return "fermé" end
            return "v" .. tostring(LS.launcher or "?") .. " · caché, il se ferme avec le jeu"
        end })
        add(L, { kind = "info", label = "Mises à jour", value = function() return (updInfo()) end })
        add(L, { kind = "section", label = "AVEC LES AUTRES MODS" })
        add(L, { kind = "info", label = "LPFOV", value = function() return S.lpfov and "actif : il garde le champ de vision" or "absent" end })
        add(L, { kind = "info", label = "Souris dans le menu", value = MOUSE and "oui" or "non (chargeur ancien : relance le jeu)" })
        add(L, { kind = "info", label = "Touches prises", value = function()
            local t = {}
            for k in pairs(INFO.taken) do t[#t + 1] = pretty(k) end
            table.sort(t)
            return #t > 0 and table.concat(t, ", ") or "aucune"
        end })
    end
end

local function joueurs(L, seg)
    local list = P.players()
    local marks = P.loadMarks()
    L.counts = { #list, P.markCount() }
    if seg == 3 then
        -- notes : les joueurs presents, puis les marques absents (une note au choix ; texte libre dans le fichier)
        add(L, { kind = "section", label = "NOTES SUR LES JOUEURS", hint = "sur ce PC · texte libre dans joueurs-notes.txt" })
        local done, n = {}, 0
        local function addP(key, name, here)
            if done[key] or n >= ROWS - 1 then return end
            done[key], n = true, n + 1
            add(L, { kind = "choice", label = name, hint = function() return F.noteHint(key, here) end,
                value = function() return F.noteTag(key) end, adj = function(s) F.cycleNote(key, name, s) end })
        end
        for _, r in ipairs(list) do if not r.me then addP(r.key, r.name, true) end end
        local ids = {}
        for id in pairs(marks) do ids[#ids + 1] = id end
        table.sort(ids, function(a, b) return tostring(marks[a]):lower() < tostring(marks[b]):lower() end)
        for _, id in ipairs(ids) do
            local rec = F.rec(id)
            addP(id, (rec and rec.nom ~= "" and rec.nom) or marks[id], false)
        end
        if n == 0 then add(L, { kind = "info", label = "Personne pour l'instant", value = "les autres joueurs apparaîtront ici" }) end
        return
    end
    if seg == 4 then
        add(L, { kind = "section", label = "NOMS AU-DESSUS DES TÊTES", hint = gatedHint })
        add(L, { kind = "toggle", label = "Noms des joueurs", hint = "nom et distance, jamais les rôles", key = "touche_esp", gated = true,
            on = function() return S.esp end, enter = toggleEsp })
        add(L, { kind = "adjust", label = "Distance max", value = num("esp_distance", " m"), frac = frac("esp_distance", 25, 1000), adj = adjust("esp_distance", 25, 25, 1000) })
        return
    end
    L.table = true
    L.rows = {}
    if seg == 1 then
        for _, r in ipairs(list) do
            local chipT, chipK
            if r.me then chipT, chipK = S.host and "TOI · HÔTE" or "TOI", "accent"
            elseif r.host == true then chipT, chipK = "HÔTE", "gold"
            elseif r.host == "?" then chipT, chipK = "HÔTE ?", "muted" end
            local key, name = r.key, r.name
            L.rows[#L.rows + 1] = { key = key, name = name, steam = r.steam, ping = (r.me and S.host) and "—" or (r.ping .. " ms"),
                chipT = chipT, chipK = chipK, marked = marks[key] ~= nil, color = r.me and C.accent or (marks[key] and C.gold or nil),
                toggle = function() P.toggle(key, name) end }
        end
        if #L.rows == 0 then L.rows[1] = { name = "Personne pour l'instant" } end
    else
        local here = {}
        for _, r in ipairs(list) do here[r.key] = r end
        local ids = {}
        for id in pairs(marks) do ids[#ids + 1] = id end
        table.sort(ids, function(a, b) return tostring(marks[a]):lower() < tostring(marks[b]):lower() end)
        for _, id in ipairs(ids) do
            local r = here[id]
            local name = r and r.name or marks[id]
            L.rows[#L.rows + 1] = { key = id, name = name, steam = id:match("^%d+$") and id or nil,
                ping = r and ((r.me and S.host) and "—" or (r.ping .. " ms")) or "",
                chipT = r and "ICI" or "ABSENT", chipK = r and "green" or "muted", marked = true, color = C.gold,
                toggle = function() P.toggle(id, name) end }
        end
        if #L.rows == 0 then L.rows[1] = { name = "Aucun joueur marqué : coche la case Marqué dans la liste" } end
    end
end

local function touches(L)
    add(L, { kind = "section", label = "RACCOURCIS", hint = "touches déjà prises par d'autres mods sautées" })
    add(L, { kind = "choice", label = "Touche du menu", value = keyValue("touche_menu"), adj = cycleKey("touche_menu", false) })
    add(L, { kind = "choice", label = "3e personne", value = keyValue("touche_3p"), adj = cycleKey("touche_3p", true) })
    add(L, { kind = "choice", label = "Caméra libre", value = keyValue("touche_libre"), adj = cycleKey("touche_libre", true) })
    add(L, { kind = "choice", label = "Noms des joueurs", value = keyValue("touche_esp"), adj = cycleKey("touche_esp", true) })
    add(L, { kind = "choice", label = "Spectateur", hint = "← → pour changer de joueur", value = keyValue("touche_spec"), adj = cycleKey("touche_spec", true) })
end

local function maj(L)
    add(L, { kind = "action", label = "Mises à jour", info = updInfo, enter = ACT.update })
    if HOST.ejecter then
        add(L, { kind = "action", label = "Retirer du jeu", enter = ACT.eject, info = function()
            if ACT.armed("ejecter") then return "encore une fois pour confirmer", "CONFIRMER ?", "gold" end
            return HOST.retour and ("jusqu'à ce que tu appuies sur " .. pretty(cfg.touche_menu)) or "jusqu'au prochain lancement", "RETIRER", "red"
        end })
    end
    add(L, { kind = "action", label = "Désinstaller", enter = ACT.uninstall, info = function()
        if uninstallPending() then return "prévu à la fermeture du jeu", "ANNULER", "moss" end
        if ACT.armed("desinstaller") then return "encore une fois pour confirmer", "CONFIRMER ?", "gold" end
        return "à la fermeture du jeu", "DÉSINSTALLER", "red"
    end })
    add(L, { kind = "section", label = "ASTICOT MODE  ·  v" .. VERSION, hint = "tout reste sur ce PC, rien n'est envoyé aux autres joueurs" })
    add(L, { kind = "info", label = "Launcher", value = function() return LS.vivant and ("v" .. tostring(LS.launcher or "?") .. " · caché") or "fermé" end })
end

local function journal(L)
    L.journal = true
    add(L, { kind = "action", label = "Effacer le journal", info = function() return "les messages restent dans UE4SS.log", "EFFACER", "muted" end,
        enter = function()
            for i = #LOGBUF, 1, -1 do LOGBUF[i] = nil end
            LOGBUF.n = LOGBUF.n + 1
        end })
end

ITEMS = function(page, seg)
    local L = {}
    local id = PAGES[page].id
    if id == "camera" then camera(L, seg)
    elseif id == "style" then style(L, seg)
    elseif id == "session" then session(L, seg)
    elseif id == "joueurs" then joueurs(L, seg)
    elseif id == "journal" then journal(L)
    elseif id == "touches" then touches(L)
    else maj(L) end
    return L
end
end -- bloc des pages

local function val(x) if type(x) == "function" then return x() end return x end

local function selectable(L)
    local s = {}
    if L.table then
        -- trop de joueurs : la derniere ligne du tableau dit "… et N autres" (rien a choisir)
        local n = #L.rows
        for i = 1, (n > TROWS) and (TROWS - 1) or n do if L.rows[i].key then s[#s + 1] = i end end
        return s
    end
    for i, it in ipairs(L) do
        local k = it.kind
        if k == "toggle" or k == "adjust" or k == "choice" or k == "action" then s[#s + 1] = i end
    end
    return s
end

local function gamePill()
    local where = not S.inGame and "Lobby" or (S.alive and "En partie" or "Mort")
    return where .. "  ·  " .. (S.host and "hôte" or "invité"), S.allowed and C.green or C.red
end

local function renderRow(R, it, selected, selIndex, last)
    R.item, R.selIndex = it, selIndex
    local k = it.kind
    local blocked = it.gated and not S.allowed and not (it.on and it.on())
    cV(R, "btn", R.btn, selIndex and 0 or 3)
    cV(R, "sel", R.sel, selected and 3 or 1)
    cV(R, "div", R.divBox, (k ~= "section" and not last) and 3 or 1)
    local h = (k == "section") and 32 or 42
    if R.c.h ~= h then R.c.h = h R.box:SetMinDesiredHeight(h) end

    local chipT, chipK
    local hint = val(it.hint) or ""
    if k == "section" then
        cV(R, "label", R.label, 1)
        cT(R, "headT", R.head, it.label)
        cV(R, "head", R.head, 3)
    else
        cV(R, "head", R.head, 1)
        cT(R, "labelT", R.label, it.label)
        cC(R, "labelC", R.label, blocked and C.dim or ((k == "info") and C.muted or C.text))
        cV(R, "label", R.label, 3)
        if k == "action" then hint, chipT, chipK = it.info() end
        if k == "info" and it.chip then chipT, chipK = it.chip() end
        if k == "toggle" and hint == "" and it.key and cfg[it.key] ~= "" then hint = "touche " .. pretty(cfg[it.key]) end
        if blocked then chipT, chipK = "LOBBY / MORT", "red" end
    end
    cT(R, "hintT", R.hint, hint)
    cC(R, "hintC", R.hint, (k == "section") and C.dim or C.muted)
    cV(R, "lock", R.lock.box, blocked and 3 or 1)

    local isAdj, isChoice = (k == "adjust"), (k == "choice")
    cV(R, "lb", R.leftBox, (isAdj or isChoice) and 0 or 1)
    cV(R, "rb", R.rightBox, (isAdj or isChoice) and 0 or 1)
    cV(R, "cv", R.cvalBox, isChoice and 3 or 1)
    cV(R, "sl", R.sliderBox, isAdj and 3 or 1)
    local showA = isAdj or (k == "info" and not chipT)
    cV(R, "av", R.avalBox, showA and 3 or 1)
    if isChoice then
        cT(R, "cvT", R.cval, tostring(val(it.value) or ""))
        cC(R, "cvC", R.cval, it.color and it.color() or (selected and C.accent or C.text))
    end
    if showA then
        cT(R, "avT", R.aval, tostring(val(it.value) or ""))
        cC(R, "avC", R.aval, isAdj and (selected and C.accent or C.text) or C.muted)
    end
    if isAdj and it.frac then
        local f = math.floor(clamp(it.frac(), 0, 1) * 200 + 0.5) / 200
        if R.c.frac ~= f then
            R.c.frac = f
            R.fillBox:SetWidthOverride(math.max(4, f * SLIDER_W))
            R.knobSlot:SetPadding(pad(f * (SLIDER_W - 12), 0, 0, 0))
        end
    end
    local showSw = (k == "toggle") and not blocked
    if showSw then
        local on = it.on() == true
        cB(R, "trk", R.track, on and C.accent or C.track)
        if R.c.knob ~= on then
            R.c.knob = on
            R.track:SetHorizontalAlignment(on and 3 or 1)
        end
    end
    cV(R, "sw", R.switch, showSw and 3 or 1)
    if chipT then
        local ch = CHIP[chipK] or CHIP.muted
        cT(R, "chipT", R.chipText, chipT)
        cC(R, "chipC", R.chipText, ch.text)
        cB(R, "chipF", R.chip, ch.fill)
        cEdge(R, "chipE", R.chip, ch.edge)
    end
    cV(R, "chip", R.chip, chipT and 3 or 1)
end

local function renderTable(L, selIdx)
    local n = #L.rows
    for i = 1, TROWS do
        local T = U.trows[i]
        local r = L.rows[i]
        if i == TROWS and n > TROWS then r = { name = "… et " .. (n - TROWS + 1) .. " autres" } end
        if r then
            local keyed = r.key ~= nil
            T.row, T.index = keyed and r or nil, keyed and i or nil
            cV(T, "btn", T.btn, keyed and 0 or 3)
            cV(T, "sel", T.sel, (selIdx == i) and 3 or 1)
            cT(T, "st", T.steam, keyed and (r.steam or "—") or "")
            cT(T, "nm", T.name, r.name or "?")
            cC(T, "nc", T.name, r.color or (keyed and C.text or C.muted))
            cT(T, "pg", T.ping, r.ping or "")
            if r.chipT then
                local ch = CHIP[r.chipK] or CHIP.muted
                cT(T, "ct", T.chipText, r.chipT)
                cC(T, "cc", T.chipText, ch.text)
                cB(T, "cf", T.chip, ch.fill)
                cEdge(T, "ce", T.chip, ch.edge)
            end
            cV(T, "chip", T.chip, r.chipT and 3 or 1)
            cV(T, "mk", T.markBox, keyed and 0 or 1)
            cV(T, "mf", T.markFill, r.marked and 3 or 1)
            cV(T, "ck", T.check.box, r.marked and 3 or 1)
        else
            T.row, T.index = nil, nil
            cV(T, "btn", T.btn, 1)
        end
    end
end

refreshMenu = function()
    if not (S.menu and uiReady() and U.rows) then return end
    local page = PAGES[S.page]
    local L = ITEMS(S.page, S.seg)
    U.items = L
    local sel = selectable(L)
    if S.row > #sel then S.row = #sel end
    if S.row < 0 then S.row = 0 end
    local selIdx = sel[S.row]
    local selOf = {}
    for n, i in ipairs(sel) do selOf[i] = n end
    local ok, err = pcall(function()
        if U.c.op ~= cfg.menu_opacite then
            U.c.op = cfg.menu_opacite
            local a = cfg.menu_opacite / 100
            U.win:SetBrushColor(alpha(C.win, a))
            U.side:SetBrushColor(alpha(C.side, a))
        end
        -- barre laterale
        local np = #P.players()
        for i, N in ipairs(U.nav) do
            local active = (i == S.page)
            cV(N, "sel", N.sel, active and 3 or 1)
            cV(N, "ring", N.ring, (active and S.row == 0 and not PAGES[i].segs) and 3 or 1)
            cC(N, "lc", N.label, active and C.text or C.muted)
            cI(N, "ic", N.icon, active and C.accent or C.muted)
            if PAGES[i].id == "joueurs" then
                cT(N, "bt", N.badge, tostring(np))
                cV(N, "bv", N.badge, 3)
            end
        end
        local gt, gc = gamePill()
        local G = U.pillGame
        cT(G, "t", G.text, gt)
        cC(G, "c", G.text, gc)
        cB(G, "d", G.dot, gc)
        local Pu = U.pillUpd
        if LS.battement then
            local txt, _, ck = updInfo()
            local c = C[ck] or C.muted
            cT(Pu, "t", Pu.text, "Mises à jour  ·  " .. txt)
            cC(Pu, "c", Pu.text, c)
            cB(Pu, "d", Pu.dot, c)
            cV(Pu, "v", Pu.box, 3)
        else
            cV(Pu, "v", Pu.box, 1)   -- launcher 1.1 ou plus ancien : pas d'etat a montrer
        end
        cT(U, "h1", U.help1, pretty(cfg.touche_menu) .. " fermer" .. (MOUSE and "  ·  clic" or ""))
        cT(U, "h2", U.help2, "←→ pages  ·  ↑↓ lignes  ·  Entrée")
        cV(U, "pw", U.powerRing, ACT.armed("ejecter") and 3 or 1)
        -- en-tete de la page
        cT(U, "cap", U.caption, page.group)
        cT(U, "ttl", U.title, page.name)
        local segs = page.segs
        cV(U, "sb", U.segBox, segs and 4 or 1)
        if segs then
            for i, Sg in ipairs(U.segs) do
                local name = segs[i]
                if name then
                    local active = (i == S.seg)
                    cT(Sg, "t", Sg.txt, name)
                    cC(Sg, "c", Sg.txt, active and C.text or C.muted)
                    cV(Sg, "a", Sg.act, active and 3 or 1)
                    cV(Sg, "r", Sg.ring, (active and S.row == 0) and 3 or 1)
                    local n = L.counts and L.counts[i]
                    cT(Sg, "n", Sg.count, n and tostring(n) or "")
                    cV(Sg, "nv", Sg.count, n and 3 or 1)
                    cV(Sg, "v", Sg.btn, 0)
                else
                    cV(Sg, "v", Sg.btn, 1)
                end
            end
        end
    end)
    if not ok then errOnce("en-tete du menu", err) end
    -- corps : tableau, ou lignes (+ journal)
    cV(U, "tb", U.tableBox, L.table and 4 or 1)
    cV(U, "rb", U.rowsBox, L.table and 1 or 4)
    cV(U, "jb", U.jbox, L.journal and 3 or 1)
    if L.journal and U.c.jn ~= LOGBUF.n then
        U.c.jn = LOGBUF.n
        local t = {}
        for i = math.max(1, #LOGBUF - JLINES + 1), #LOGBUF do t[#t + 1] = cut(LOGBUF[i], 150) end
        local okJ, errJ = pcall(function() U.jtext:SetText(FText(#t > 0 and table.concat(t, "\n") or "(vide)")) end)
        if not okJ then errOnce("journal", errJ) end
    end
    if L.table then
        for _, R in ipairs(U.rows) do R.item, R.selIndex = nil, nil end
        local ok3, err3 = pcall(renderTable, L, selIdx)
        if not ok3 then errOnce("tableau des joueurs", err3) end
        return
    end
    for _, T in ipairs(U.trows) do T.row, T.index = nil, nil end
    local last = math.min(#L, ROWS)
    for i = 1, ROWS do
        local R = U.rows[i]
        local it = L[i]
        local ok2, err2 = pcall(function()
            if it then
                renderRow(R, it, i == selIdx, selOf[i], i == last)
            else
                R.item, R.selIndex = nil, nil
                cV(R, "btn", R.btn, 1)
            end
        end)
        if not ok2 then errOnce("ligne de menu", err2) end
    end
end

-- souris : visible tant que le menu est ouvert (sauf si le jeu l'affichait deja : on n'y touche pas)
local function cursor(on)
    if not MOUSE or not valid(S.pc) then return end
    local pc = S.pc
    if on then
        local shown = false
        pcall(function() shown = pc.bShowMouseCursor == true end)
        if shown then return end
        if not pcall(function() pc:SetShowMouseCursor(true) end) then pcall(function() pc.bShowMouseCursor = true end) end
        if not pcall(function() obj("WBL"):SetInputMode_GameAndUIEx(pc, nil, 0, false, false) end) then
            pcall(function() obj("WBL"):SetInputMode_GameAndUIEx(pc, U.menu, 0, false, false) end)
        end
        S.cursorTaken = true
    elseif S.cursorTaken then
        S.cursorTaken = false
        if not pcall(function() pc:SetShowMouseCursor(false) end) then pcall(function() pc.bShowMouseCursor = false end) end
        pcall(function() obj("WBL"):SetInputMode_GameOnly(pc, false) end)
    end
end

local function setMenu(open)
    if open and not (valid(U.menu) and U.rows) then
        notify("Le menu n'a pas pu s'afficher (détails dans UE4SS.log)", 4)
        return
    end
    S.menu = open
    M.wantMouse = open and MOUSE
    if not open then S.armed = nil end
    -- avec la souris, le fond plein ecran garde les clics ; sans elle, les clics passent au jeu
    if valid(U.menu) then pcall(function() U.menu:SetVisibility(open and (MOUSE and 0 or 4) or 1) end) end
    cursor(open)
    if open then
        readLauncher()
        refreshMenu()
    end
end

-- pages et sous-onglets a la suite : fleches gauche / droite quand la ligne 0 (la navigation) est choisie
local NAVLIST = {}
for i, p in ipairs(PAGES) do
    for s = 1, (p.segs and #p.segs or 1) do NAVLIST[#NAVLIST + 1] = { i, s } end
end

local function goPage(i, seg)
    i = ((i - 1) % #PAGES) + 1
    local p = PAGES[i]
    seg = seg or S.segs[i] or 1
    seg = p.segs and clamp(seg, 1, #p.segs) or 1
    if i ~= S.page or seg ~= S.seg then S.armed = nil end
    S.page, S.seg = i, seg
    S.segs[i] = seg
end

local function stepNav(d)
    local cur = 1
    for n, e in ipairs(NAVLIST) do if e[1] == S.page and e[2] == S.seg then cur = n end end
    local e = NAVLIST[((cur - 1 + d) % #NAVLIST) + 1]
    goPage(e[1], e[2])
end

-- how : touche (LEFT_ARROW, RIGHT_ARROW, RETURN) ou souris ("clic" sur la ligne, "gauche" / "droite" sur les fleches)
local function activate(it, how)
    if not it then return end
    if it.gated and not S.allowed and not (it.on and it.on()) then notify(BLOQUE, 3) return end
    local k = it.kind
    if k == "toggle" then
        it.enter()
    elseif k == "adjust" or k == "choice" then
        if how == "LEFT_ARROW" or how == "gauche" then it.adj(-1)
        elseif how == "RIGHT_ARROW" or how == "droite" or how == "RETURN" or (how == "clic" and k == "choice") then it.adj(1) end
    elseif k == "action" then
        if how == "RETURN" or how == "clic" then it.enter() end
    end
end

-- apres une touche ou un clic : la fenetre est refaite si la couleur a change, puis redessinee
local function afterInput()
    if M.dead or not S.menu then return end
    if S.rebuild then
        S.rebuild = false
        uiRetryAt = 0
        local ok, err = pcall(buildUI)
        if not ok then errOnce("interface", err) end
    end
    refreshMenu()
end

local function menuKey(k)
    local L = U.items or ITEMS(S.page, S.seg)
    local sel = selectable(L)
    if k == "BACKSPACE" then setMenu(false) return end
    if k == "UP_ARROW" then
        S.row = (S.row <= 0) and #sel or (S.row - 1)
    elseif k == "DOWN_ARROW" then
        S.row = (S.row >= #sel) and 0 or (S.row + 1)
    elseif S.row == 0 then
        if k == "LEFT_ARROW" then stepNav(-1)
        elseif k == "RIGHT_ARROW" then stepNav(1)
        elseif k == "RETURN" and #sel > 0 then S.row = 1 end
    elseif L.table then
        local r = L.rows[sel[S.row]]
        if r and r.toggle and k == "RETURN" then r.toggle() end
    else
        activate(L[sel[S.row]], k)
    end
    afterInput()
end

local function hovered(w)
    if not w then return false end
    local ok, h = pcall(function() return w:IsHovered() end)
    return ok and h == true
end

-- clic gauche (transmis par le chargeur) : on cherche ce qui est sous la souris, du plus petit au plus grand
local function onClick()
    if not (S.menu and U.rows) then return end
    if hovered(U.closeBtn) then setMenu(false) return end
    if HOST.ejecter and hovered(U.power) then ACT.eject() afterInput() return end
    for i, N in ipairs(U.nav) do
        if hovered(N.btn) then goPage(i) S.row = 0 afterInput() return end
    end
    for i, Sg in ipairs(U.segs) do
        if Sg.c.v == 0 and hovered(Sg.btn) then goPage(S.page, i) S.row = 0 afterInput() return end
    end
    for _, T in ipairs(U.trows) do
        if T.row then
            if hovered(T.mark) then S.row = T.index T.row.toggle() afterInput() return end
            if hovered(T.btn) then S.row = T.index afterInput() return end
        end
    end
    for _, R in ipairs(U.rows) do
        if R.item and R.c.lb == 0 then
            local how = hovered(R.left) and "gauche" or (hovered(R.right) and "droite") or nil
            if how then
                S.row = R.selIndex or S.row
                activate(R.item, how)
                afterInput()
                return
            end
        end
    end
    for _, R in ipairs(U.rows) do
        if R.item and R.selIndex and hovered(R.btn) then
            S.row = R.selIndex
            activate(R.item, "clic")
            afterInput()
            return
        end
    end
end

-- essais sans souris : clic ferme | power | page N | onglet N | ligne N | gauche N | droite N | marque N
-- (N = page dans la barre, sous-onglet, ligne affichee ou ligne du tableau)
local function clickTest(what, n)
    if what == "ferme" then setMenu(false) return end
    if what == "power" then ACT.eject() afterInput() return end
    if what == "page" and n then goPage(n) S.row = 0 afterInput() return end
    if what == "onglet" and n then goPage(S.page, n) S.row = 0 afterInput() return end
    if what == "marque" then
        local T = U.trows and n and U.trows[n]
        if not (T and T.row) then log("clic : ligne de tableau " .. tostring(n) .. " vide") return end
        S.row = T.index
        T.row.toggle()
        afterInput()
        return
    end
    local R = U.rows and n and U.rows[n]
    if not (R and R.item) then log("clic : ligne " .. tostring(n) .. " vide") return end
    if R.selIndex then S.row = R.selIndex end
    activate(R.item, (what == "gauche" or what == "droite") and what or "clic")
    afterInput()
end

local function logMouse()
    local shown = "?"
    pcall(function() shown = tostring(S.pc.bShowMouseCursor) end)
    local hov = {}
    if U.rows then
        if hovered(U.closeBtn) then hov[#hov + 1] = "fermer" end
        if hovered(U.power) then hov[#hov + 1] = "retirer" end
        for i, N in ipairs(U.nav) do if hovered(N.btn) then hov[#hov + 1] = "page" .. i end end
        for i, Sg in ipairs(U.segs) do if hovered(Sg.btn) then hov[#hov + 1] = "onglet" .. i end end
        for i, R in ipairs(U.rows) do
            if hovered(R.btn) then hov[#hov + 1] = "ligne" .. i end
            if hovered(R.left) then hov[#hov + 1] = "gauche" .. i end
            if hovered(R.right) then hov[#hov + 1] = "droite" .. i end
        end
        for i, T in ipairs(U.trows) do
            if hovered(T.btn) then hov[#hov + 1] = "joueur" .. i end
            if hovered(T.mark) then hov[#hov + 1] = "marque" .. i end
        end
    end
    log(("souris : prise en charge=%s curseur=%s pris_par_asticot=%s clic_transmis=%s survol=%s"):format(
        tostring(MOUSE), shown, tostring(S.cursorTaken == true), tostring(M.wantMouse == true), table.concat(hov, ",")))
end

local function logUI()
    local rows, trows = 0, 0
    for _, R in ipairs(U.rows or {}) do if R.item then rows = rows + 1 end end
    for _, T in ipairs(U.trows or {}) do if T.row then trows = trows + 1 end end
    local icons = 0
    for k in pairs(TEX) do if k:find("^ic%-") then icons = icons + 1 end end
    log(("interface : prete=%s menu=%s page=%s onglet=%d ligne=%d lignes=%d joueurs=%d ver=%s icones=%d couleur=%s taille=%d coins_carres=%d boutons_simples=%d launcher=%s maj=%s ouvert=%s"):format(
        tostring(uiReady()), tostring(valid(U.menu)), PAGES[S.page].id, S.seg, S.row, rows, trows,
        tostring(TEX["ver.png"] ~= nil), icons, cfg.theme, cfg.menu_taille, U.square or 0, U.plainButtons or 0,
        tostring(LS.vivant), tostring(LS.maj), tostring(S.menu == true)))
end

onKey = function(k)
    if M.dead or not S.pawn then return end
    if k == "LEFT_MOUSE_BUTTON" then onClick() return end
    if k == cfg.touche_menu then setMenu(not S.menu) return end
    if S.menu and NAV[k] then menuKey(k) return end
    -- spectateur, menu ferme : fleches gauche / droite = joueur precedent / suivant
    if S.spec and (k == "LEFT_ARROW" or k == "RIGHT_ARROW") then F.specNext(k == "LEFT_ARROW" and -1 or 1) return end
    local acted = true
    if k == cfg.touche_3p then toggleTP()
    elseif k == cfg.touche_libre then toggleFree()
    elseif k == cfg.touche_esp then toggleEsp()
    elseif k == cfg.touche_spec then F.toggleSpec()
    else acted = false end
    if acted and S.menu then refreshMenu() end
end

local function onKeySafe(name)
    local ok, err = pcall(onKey, name)
    if not ok then errOnce("touche " .. tostring(name), err) end
end
---------------------------------------------------------------------------------------------------
-- Arret general, changement d'etat, nouveau pion
---------------------------------------------------------------------------------------------------
local function stopAll(reason)
    local was = S.tp or S.libre or S.esp or S.spec
    if S.spec then F.specStop() end
    if S.libre then stopFree() end
    if S.tp then stopTP() end
    if S.esp then stopEsp() end
    if was and reason then notify(reason, 4) end
end

local function onGate(allowed, inGame, alive)
    local wasAlive = S.alive
    S.allowed, S.inGame, S.alive = allowed, inGame, alive
    if not allowed then
        stopAll("Partie en cours : 3e personne, caméra libre, spectateur et noms coupés")
    elseif wasAlive ~= alive then
        updateAvatarNeed()
        if S.tp or S.libre or S.spec then hideOwnerParts(true) end
    end
    if S.menu then refreshMenu() end
end

local function forgetPawn()
    -- menu ferme (la souris est rendue au jeu), puis on rend la vue si c'etait la notre et on remet
    -- l'ancien pion comme avant (s'il existe encore)
    if S.menu then pcall(setMenu, false) end
    if valid(V.cam) then stopView() end
    hideOwnerParts(false)
    if valid(S.pawn) then
        pcall(destroyAvatar)
        if V.handsHidden then pcall(setHands, false) end
        if V.inputOff then pcall(function() S.pawn:EnableInput(S.pc) end) end
    end
    V = {}
    S.tp, S.libre, S.esp, S.spec = false, false, false, false
    hideLabels()
    showHint(false)
    E.targets = {}
    if valid(S.dummy) then pcall(function() S.dummy:K2_DestroyActor() end) end
    S.dummy, S.dummyTP = nil, nil
    S.fovTouched, S.fovOrig = false, nil
end

local function onNewPawn(pw)
    forgetPawn()
    S.pawn, S.addr = pw, pw:GetAddress()
    S.fakeGate = nil
    S.host = false
    pcall(function() S.host = pw:HasAuthority() == true end)
    S.skinEvent, S.lookDirty = nil, false
    S.lpfov = modActive("LPFOV")
    S.allowed, S.inGame, S.alive = gate()
    applyFov(false)
    log(("joueur local trouve : %s, %s, %s"):format(S.inGame and "en partie" or "lobby", S.alive and "vivant" or "mort", S.host and "hote" or "invite"))
    if S.lpfov then log("LPFOV est actif : il garde la main sur le champ de vision") end
    if S.menu then refreshMenu() end
end

local function logState()
    local p = "?"
    pcall(function() local l = S.pawn:K2_GetActorLocation() p = ("(%.0f, %.0f, %.0f)"):format(l.X, l.Y, l.Z) end)
    local c = "-"
    if valid(V.cam) then pcall(function() local l = V.cam:K2_GetActorLocation() c = ("(%.0f, %.0f, %.0f)"):format(l.X, l.Y, l.Z) end) end
    local hv = "?"
    pcall(function() hv = tostring(S.pawn["SkM Hands"]:IsVisible()) end)
    local np = 0
    for _ in pairs(V.parts or {}) do np = np + 1 end
    log("position : pion " .. p .. ", camera asticot " .. c .. ", bras visibles " .. hv .. ", pieces cachees " .. np)
    log(("etat : pion=%s lobby=%s vivant=%s autorise=%s hote=%s menu=%s tp=%s libre=%s noms=%s fov=%.0f cibles=%d vue_asticot=%s avatar=%s entree_coupee=%s touche_menu=%s"):format(
        tostring(S.pawn ~= nil), tostring(not S.inGame), tostring(S.alive), tostring(S.allowed), tostring(S.host), tostring(S.menu),
        tostring(S.tp), tostring(S.libre), tostring(S.esp), pawnFov(), #E.targets, tostring(viewIsOurs()), tostring(valid(V.body)),
        tostring(V.inputOff == true), tostring(cfg.touche_menu)))
    log(("etat 1.4 : spectateur=%s suit=%s parties_session=%d partie_en_cours=%s"):format(
        tostring(S.spec == true), tostring(V.spec and V.spec.name or "-"), F.rounds, tostring(F.round ~= nil)))
end

-- essais : liste les pieces visibles du joueur local (pour verifier qu'il n'y a qu'un seul corps)
local function logBody()
    if not valid(S.pawn) then return end
    local out = {}
    for _, c in ipairs(componentsOf(S.pawn, "Prim")) do
        local vis, hid, ons, cls = "?", "?", "?", "?"
        pcall(function() vis = tostring(c.bVisible) end)
        pcall(function() hid = tostring(c.bHiddenInGame) end)
        pcall(function() ons = tostring(c.bOwnerNoSee) end)
        pcall(function() cls = c:GetClass():GetFName():ToString() end)
        if cls:find("Mesh") then
            out[#out + 1] = nameOf(c) .. "{" .. cls:gsub("Component", "") .. " visible=" .. vis .. " cache=" .. hid .. " ownerNoSee=" .. ons .. "}"
        end
    end
    log("corps : " .. table.concat(out, " "))
end

---------------------------------------------------------------------------------------------------
-- Restes d'une instance precedente (rechargement des mods avec Ctrl+R pendant que le menu tournait)
---------------------------------------------------------------------------------------------------
local function cleanupLeftovers()
    local n = 0
    pcall(function()
        for _, w in ipairs(FindAllOf("UserWidget") or {}) do
            -- un ecran deja retire attend juste le ramasse-miettes : seul un ecran encore affiche est un reste
            if valid(w) and nameOf(w):find("^AsticotModeUI") then
                local shown = true
                pcall(function() shown = w:IsInViewport() end)
                if shown then
                    pcall(function() w:RemoveFromParent() end)
                    n = n + 1
                end
            end
        end
    end)
    local pw = findLocal()
    if not pw then return n end
    local touched = false
    -- camera d'Asticot (son proprietaire est le joueur) : on rend la vue et on la retire
    pcall(function()
        local vt = S.pc:GetViewTarget()
        for _, a in ipairs(FindAllOf("CameraActor") or {}) do
            if valid(a) and same(a:GetOwner(), pw) then
                if same(vt, a) then pcall(function() S.pc:SetViewTargetWithBlend(pw, 0, 0, 0, false) end) end
                pcall(function() a:K2_DestroyActor() end)
                n, touched = n + 1, true
            end
        end
    end)
    -- avatar encore branche sur le pion (composants ajoutes : pas les noms du jeu)
    pcall(function()
        local b = pw["SkM Body"]
        if not valid(b) or nameOf(b) == "SkM Body" then return end
        local o = pw.Orientation
        for _, c in ipairs(componentsOf(pw, "SkM")) do
            if same(c:GetAttachParent(), b) then pcall(function() c:K2_DestroyComponent(c) end) end
        end
        pw["SkM Body"] = nil
        if valid(o) and nameOf(o) ~= "Orientation" then
            pw.Orientation = nil
            pcall(function() o:K2_DestroyComponent(o) end)
        end
        pcall(function() b:K2_DestroyComponent(b) end)
        n, touched = n + 1, true
    end)
    if touched then
        pcall(function()
            local h = pw["SkM Hands"]
            if valid(h) and pw.Alive ~= false then h:SetHiddenInGame(false, true) end
        end)
        pcall(function() pw:EnableInput(S.pc) end)
    end
    return n
end

---------------------------------------------------------------------------------------------------
-- Image par image (crochet sur le Tick du joueur local)
---------------------------------------------------------------------------------------------------
local function frame(dt)
    local allowed, inGame, alive = gate()
    if allowed ~= S.allowed or inGame ~= S.inGame or alive ~= S.alive then onGate(allowed, inGame, alive) end
    if S.tp or S.libre or S.spec then
        if not valid(V.cam) then stopAll() return end
        if S.lookDirty then S.lookDirty = false applyLook() end
        if valid(V.body) then placeAvatar() end
        if S.spec then F.specFrame(dt) elseif S.libre then freeFrame(dt) else tpFrame() end
    end
    if S.esp then espFrame() end
end

local function onMecTick(ctx, dtp)
    if M.dead or not S.addr or not (S.tp or S.libre or S.esp or S.spec) then return end
    local ok, m = pcall(function() return ctx:get() end)
    if not ok or not valid(m) or m:GetAddress() ~= S.addr then return end
    local dt = 1 / 60
    pcall(function() dt = dtp:get() end)
    if type(dt) ~= "number" or dt <= 0 or dt > 0.25 then dt = 1 / 60 end
    local ok2, err = pcall(frame, dt)
    if not ok2 then errOnce("image", err) end
end

local function onSkinEvent(ctx, mode)
    if M.dead then return end
    local ok, m = pcall(function() return ctx:get() end)
    if not ok or not valid(m) or m:GetAddress() ~= S.addr then return end
    S.skinEvent = mode
    S.lookDirty = true
end

-- crochets gardes pour pouvoir les retirer quand on ejecte le menu
local hookIds = {}
local function hookFn(path, fn)
    local ok, pre, post = pcall(RegisterHook, path, function(...)
        if M.dead then return end
        fn(...)
    end)
    if not ok then return false, pre end
    hookIds[#hookIds + 1] = { path = path, pre = pre, post = post }
    return true
end

local function ensureHooks()
    if S.hooked then return end
    local ok, err = hookFn("/Game/Character/Mec.Mec_C:ReceiveTick", onMecTick)
    if not ok then errOnce("crochet Tick", err) return end
    hookFn("/Game/Character/Mec.Mec_C:OnRep_Appearance", function(ctx) onSkinEvent(ctx, "1.6.1") end)
    hookFn("/Game/Character/Mec.Mec_C:OnRep_Skin Set", function(ctx) onSkinEvent(ctx, "ancien") end)
    S.hooked = true
end

---------------------------------------------------------------------------------------------------
-- Mannequin d'essai (commande "mannequin" : seul au lobby, jamais en ligne)
---------------------------------------------------------------------------------------------------
local function spawnDummy()
    if S.inGame then log("mannequin : seulement au lobby") return end
    local n = 0
    pcall(function() n = #obj("GS"):GetGameState(S.pawn).PlayerArray end)
    if n > 1 then log("mannequin : seulement quand tu es seul") return end
    if valid(S.dummy) then return end
    local ok, err = pcall(function()
        local loc = S.pawn:K2_GetActorLocation()
        local yaw = S.pawn["Camera Root R"].Yaw
        local f, r = fwdOf(0, yaw), rightOf(yaw)
        local target = { X = loc.X + f.X * 500 + r.X * 120, Y = loc.Y + f.Y * 500 + r.Y * 120, Z = loc.Z + 20 }
        local tf = { Rotation = { X = 0, Y = 0, Z = 0, W = 1 }, Translation = target, Scale3D = { X = 1, Y = 1, Z = 1 } }
        local gs = obj("GS")
        local d = gs:BeginDeferredActorSpawnFromClass(S.pawn, obj("Mec"), tf, 1, nil, 1)
        d:SetReplicates(false)
        gs:FinishSpawningActor(d, tf, 1)
        S.dummy = d
        S.dummyTP = { target = target, yaw = yaw + 180, at = clock + 1.5 }
    end)
    if not ok then errOnce("mannequin", err) else log("mannequin pose") end
end

local function dummyTick()
    if S.dummyTP and clock >= S.dummyTP.at then
        local t = S.dummyTP
        S.dummyTP = nil
        if valid(S.dummy) then pcall(function() S.dummy["All TP"](S.dummy, t.target, t.yaw) end) end
        if S.esp then refreshTargets() end
    end
end

---------------------------------------------------------------------------------------------------
-- Fichiers : reglages et commandes
---------------------------------------------------------------------------------------------------
local function pollConfig()
    local t = readFile(CONFIG_PATH)
    if t == nil or cfgDirty then
        writeFile(CONFIG_PATH, configText())
        cfgText = readFile(CONFIG_PATH)
        cfgDirty = false
        return
    end
    if t ~= cfgText then
        local wasFov, wasTheme = cfg.fov_actif, cfg.theme
        parseConfig(t)
        cfgText = t
        if cfg.theme ~= wasTheme then S.rebuild = true end
        if S.pawn then
            applyFov(wasFov == 1 and cfg.fov_actif == 0)
            placeMenu()
            if S.menu then refreshMenu() end
        end
        log("reglages charges (menu " .. pretty(cfg.touche_menu) .. ", fov " .. (cfg.fov_actif == 1 and cfg.fov or "jeu") .. ")")
    end
end

local cmdQueue, cmdWait = {}, 0

local function runCommand(line)
    local c, a = line:match("^(%S+)%s*(.-)%s*$")
    if not c then return end
    c = c:lower()
    local on = (a == "on" or a == "1" or a == "oui")
    if c == "attendre" then cmdWait = clock + (tonumber(a) or 1) return end
    log("commande : " .. line)
    if c == "touche" then onKey(a:upper())
    elseif c == "basculer" then
        if a == "menu" then setMenu(not S.menu)
        elseif a == "tp" then toggleTP()
        elseif a == "libre" then toggleFree()
        elseif a == "noms" then toggleEsp()
        elseif a == "spec" or a == "spectateur" then F.toggleSpec()
        else log("basculer : menu, tp, libre, noms ou spec") end
        if S.menu then refreshMenu() end
    elseif c == "menu" then setMenu(on)
    elseif c == "tp" then if on ~= S.tp then toggleTP() end
    elseif c == "libre" then if on ~= S.libre then toggleFree() end
    elseif c == "noms" or c == "esp" then if on ~= S.esp then toggleEsp() end
    elseif c == "spec" or c == "spectateur" then
        -- spec on | off | suivant | precedent
        if a == "suivant" or a == "precedent" then F.specNext(a == "suivant" and 1 or -1)
        elseif on ~= S.spec then F.toggleSpec() end
        log("spectateur : " .. (S.spec and ("suit " .. tostring(V.spec and V.spec.name)) or "off"))
    elseif c == "vue" then cfg.tp_vue = (a == "face") and "face" or "dos" cfgDirty = true
    elseif c == "fov" then if a == "off" then if cfg.fov_actif == 1 then toggleFov() end else setFov(tonumber(a) or GAME_FOV) end
    elseif c == "capture" then log("SHOT " .. a)
    elseif c == "etat" then logState()
    elseif c == "corps" then logBody()
    elseif c == "correctif" then
        -- essais : coupe le correctif des "2 bonhommes" pour comparer (off) puis le remet (on)
        S.noFix = not on
        if S.noFix then hideOwnerParts(false) elseif viewIsOurs() then hideOwnerParts(true) end
        log("correctif 2 bonhommes : " .. (on and "on" or "off"))
    elseif c == "recharger" then cfgText = nil
    elseif c == "mannequin" then spawnDummy()
    elseif c == "ejecter" then if HOST and HOST.ejecter then HOST.ejecter() end
    elseif c == "simuler" then
        -- simuler avance|recule|gauche|droite|monte <secondes>  /  simuler souris <dx> <dy>
        local what, x, y = a:match("^(%S+)%s*(%S*)%s*(%S*)")
        S.sim = S.sim or {}
        if what == "partie" or what == "mort" or what == "normal" then
            -- simuler partie | mort | normal : seulement au lobby, pour verifier le blocage
            S.fakeGate = (what == "partie") and "vivant" or (what == "mort") and "mort" or nil
            log("simulation : " .. what)
        elseif what == "souris" then S.sim.mouse = { tonumber(x) or 0, tonumber(y) or 0 }
        else
            local m = { avance = { 1, 0, 0 }, recule = { -1, 0, 0 }, gauche = { 0, -1, 0 }, droite = { 0, 1, 0 }, monte = { 0, 0, 1 } }
            local v = m[what or ""] or { 0, 0, 0 }
            S.sim.f, S.sim.r, S.sim.u = v[1], v[2], v[3]
            S.sim.untilT = clock + (tonumber(x) or 1)
        end
    elseif c == "page" or c == "onglet" then
        -- page <numero ou nom> [sous-onglet] ; "onglet reglages" (essais 1.2) = page des mises a jour
        local p, sg = a:match("^(%S+)%s*(%d*)")
        p = (p or ""):lower()
        local alias = { ["caméra"] = "camera", reglages = "maj", ["réglages"] = "maj" }
        local idx = tonumber(p)
        if not idx then
            for i, pg in ipairs(PAGES) do if pg.id == (alias[p] or p) then idx = i end end
        end
        goPage(idx or 1, tonumber(sg))
        S.row = 0
        if S.menu then refreshMenu() end
    elseif c == "sous-onglet" then
        goPage(S.page, tonumber(a) or 1)
        S.row = 0
        if S.menu then refreshMenu() end
    elseif c == "couleur" then
        if THEME_IDS[a:lower()] then cfg.theme = a:lower() cfgDirty = true S.rebuild = true afterInput() end
    elseif c == "ligne" then
        S.row = tonumber(a) or 1
        if S.menu then refreshMenu() end
    elseif c == "clic" then
        local what, n = a:match("^(%S+)%s*(%d*)")
        clickTest(what, tonumber(n))
    elseif c == "souris" then logMouse()
    elseif c == "interface" then readLauncher() logUI()
    elseif c == "fin" then log("FIN")
    else log("commande inconnue : " .. line) end
end

local function pollCommands()
    local t = readFile(COMMANDS_PATH)
    if t and t:match("%S") then
        writeFile(COMMANDS_PATH, "")
        for line in (t .. "\n"):gmatch("([^\r\n]*)\r?\n") do
            line = line:match("^%s*(.-)%s*$")
            if line ~= "" and not line:match("^#") then cmdQueue[#cmdQueue + 1] = line end
        end
    end
    if not S.pawn then return end
    while #cmdQueue > 0 and clock >= cmdWait and not M.dead do
        local line = table.remove(cmdQueue, 1)
        local ok, err = pcall(runCommand, line)
        if not ok then log("commande en erreur (" .. line .. ") : " .. tostring(err)) end
    end
end

---------------------------------------------------------------------------------------------------
-- Boucle lente (4 fois par seconde)
---------------------------------------------------------------------------------------------------
local loopN = 0
local function slowUpdate()
    clock = clock + 0.25
    loopN = loopN + 1
    local pw = findLocal()
    if pw then
        if pw:GetAddress() ~= S.addr then onNewPawn(pw) end
    elseif S.addr then
        forgetPawn()
        S.pawn, S.addr = nil, nil
    end
    if loopN % 4 == 1 then pollConfig() end
    if loopN % 4 == 2 then
        readLauncher()
        updWatch()
    end
    if S.pawn then
        ensureHooks()
        if not uiReady() then
            local ok, err = pcall(buildUI)
            if not ok then
                errOnce("interface", err)
                uiRetryAt = clock + 5
            end
            if S.menu then refreshMenu() end
        elseif S.rebuild then
            -- couleur changee dans config.txt : la fenetre est refaite
            S.rebuild = false
            uiRetryAt = 0
            local ok, err = pcall(buildUI)
            if not ok then errOnce("interface", err) end
            if S.menu then refreshMenu() end
        end
        if S.welcome and uiReady() then
            S.welcome = false
            readLauncher()
            -- "mis a jour" une seule fois par version (pas a chaque retour avec la touche du menu)
            local seenPath = BASE .. "\\derniere-annonce.txt"
            local seen = (readFile(seenPath) or ""):match("[%d%.]+")
            if LS.nouvelle == VERSION and seen ~= VERSION then
                pcall(writeFile, seenPath, VERSION .. "\n")
                notify("Asticot Mode mis à jour : v" .. VERSION .. " · " .. pretty(cfg.touche_menu) .. " ouvre le menu", 6)
            else
                notify("Asticot Mode " .. VERSION .. " est là · " .. pretty(cfg.touche_menu) .. " ouvre le menu", 5)
            end
        end
        local allowed, inGame, alive = gate()
        if allowed ~= S.allowed or inGame ~= S.inGame or alive ~= S.alive then onGate(allowed, inGame, alive) end
        F.watchRound(S.inGame)
        if S.spec then F.specCheck() end
        if loopN % 4 == 3 then
            local okF, errF = pcall(F.tick)
            if not okF then errOnce("notes des joueurs", errF) end
        end
        if F.rebuildAt and clock >= F.rebuildAt then
            -- couleur perso reglee : la fenetre est refaite une fois, apres le dernier reglage
            F.rebuildAt = nil
            S.rebuild = true
        end
        if loopN % 2 == 0 then
            applyFov(false)
            if S.esp then refreshTargets() end
            pcall(function() E.scale = obj("WLL"):GetViewportScale(S.pawn) end)
            if not E.scale or E.scale <= 0 then E.scale = 1 end
        end
        if (S.tp or S.libre or S.spec) and loopN % 4 == 0 then
            copyPostProcess()
            if valid(V.cam) and not viewIsOurs() then stopAll("La vue a été reprise par le jeu") end
            if V.handsHidden then setHands(true) end
            if viewIsOurs() then hideOwnerParts(true) syncAvatarScale() end
        end
        if S.libre and valid(U.hint) then
            local key = cfg.touche_libre ~= "" and cfg.touche_libre or cfg.touche_menu
            if U.hintKey ~= "libre" .. key then
                U.hintKey = "libre" .. key
                pcall(function() U.hint:SetText(FText("Caméra libre : souris + ZQSD / WASD · Espace monter · Ctrl descendre · Maj rapide · " .. pretty(key) .. " quitter")) end)
            end
        elseif S.spec and V.spec and valid(U.hint) then
            local key = cfg.touche_spec ~= "" and (" · " .. pretty(cfg.touche_spec) .. " quitter") or " · quitter dans le menu"
            local t = "Spectateur : " .. tostring(V.spec.name) .. " · ← → changer de joueur" .. key
            if U.hintKey ~= t then
                U.hintKey = t
                pcall(function() U.hint:SetText(FText(t)) end)
            end
        end
        if S.menu and loopN % 4 == 0 then
            -- le jeu a pu recacher la souris (reapparition, chargement...) : on la remontre
            if S.cursorTaken then cursor(true) end
            refreshMenu()
        end
        noteTick()
        dummyTick()
    end
    pollCommands()
end

---------------------------------------------------------------------------------------------------
-- Retrait (ejecter) : remet le jeu comme avant et arrete tout
---------------------------------------------------------------------------------------------------
function M.stop()
    if M.dead then return end
    pcall(stopAll)
    pcall(F.flush)
    pcall(function() if valid(V.cam) then stopView() end end)
    pcall(function() hideOwnerParts(false) end)
    pcall(function() if valid(S.dummy) then S.dummy:K2_DestroyActor() end end)
    pcall(restoreFov)
    pcall(cursor, false)
    M.wantMouse = false
    pcall(function() if valid(U.root) then U.root:RemoveFromParent() end end)
    U = {}
    S.menu = false
    if cfgDirty then pcall(function() writeFile(CONFIG_PATH, configText()) end) cfgDirty = false end
    for _, h in ipairs(hookIds) do pcall(UnregisterHook, h.path, h.pre, h.post) end
    hookIds = {}
    if _G.__AsticotOnKey == onKeySafe then _G.__AsticotOnKey = nil end
    M.dead = true
    log("Asticot Mode retire du jeu")
end

---------------------------------------------------------------------------------------------------
-- Demarrage
---------------------------------------------------------------------------------------------------
-- Les touches et la boucle appartiennent au chargeur (enregistrees une seule fois au demarrage du jeu) :
-- il appelle M.key(nom) et M.tick() dans le jeu tant que ce menu est injecte.

if MODE == "nettoyage" then
    local n = cleanupLeftovers()
    if n > 0 then log("restes d'une session precedente retires (" .. n .. ")") end
    M.dead = true
    return M
end

local cleaned = cleanupLeftovers()
if cleaned > 0 then log("restes d'une session precedente retires (" .. cleaned .. ")") end
loadInfos()
local t0 = readFile(CONFIG_PATH)
if t0 then parseConfig(t0) cfgText = t0 end
function M.tick()
    if M.dead then return end
    local ok, err = pcall(slowUpdate)
    if not ok then errOnce("boucle", err) end
end

function M.key(name)
    if M.dead then return end
    onKeySafe(name)
end

-- essais hors jeu : acces a l'interface et a l'etat (rien d'autre ne s'en sert)
function M.essai() return U, S, PAGES end

log("Asticot Mode " .. VERSION .. " injecte (menu sur " .. pretty(cfg.touche_menu) .. ")")
return M
