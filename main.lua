-- You Stink! for ArcheAge Classic
--
-- Reminds you when your costume or underwear needs a wash (the synthesis bonus
-- stats' charge has run out) and when your powerstone pet's gear has expired.
--   * Expired: a pop-up plus a chat line, again on every login until it's fixed.
--   * Less than 1 hour left on a costume/underwear charge: one chat line.
--   * Gear icon next to the addon in the addon list: preview the pop-up.
local api = require("api")

local you_stink_addon = {
  name = "You Stink!",
  author = "Leviathan",
  version = "1.0.2",
  desc = "Tells you when your costume, underwear or powerstone pet gear has run out.",
}

local SETTINGS_ID = "you_stink"
-- Timing: costume/underwear charges last weeks, so they're read every 10 minutes
-- while every charge has over 2 hours left, then every 30 seconds. Pet gear (a
-- cheap buff lookup) is checked every minute while a pet is out. Equipping or
-- expiring something triggers a check right away.
local TICK_MS = 1000             -- the timer only counts up between checks
local SLOW_MS, FAST_MS = 600000, 30000
local PET_MS = 60000
local NEAR_SECONDS = 7200
local WARN_SECONDS = 3600   -- chat heads-up when this little charge is left
local MAX_ERRORS_SHOWN = 3
local PREVIEW_SHIFT = 60 * 86400 -- preview pretends everything is 60 days older

-- Slot ids: the game's constants, or the client's numbers as a fallback
local function slotId(key, esName, fallback)
  local id
  pcall(function() if EQUIP_SLOT ~= nil then id = EQUIP_SLOT[key] end end)
  if id == nil then pcall(function() id = _G[esName] end) end
  return id or fallback
end

local SLOTS = {
  { key = "COSPLAY", label = "Costume", id = slotId("COSPLAY", "ES_COSPLAY", 28) },
  { key = "UNDERSHIRT", label = "Undershirt", id = slotId("UNDERSHIRT", "ES_UNDERSHIRT", 14) },
  { key = "UNDERPANTS", label = "Underpants", id = slotId("UNDERPANTS", "ES_UNDERPANTS", 15) },
}

-- Pets that take powerstone gear. Only these are checked: other pets (e.g.
-- Capiel) don't take it, and a powerstone buff can linger for a moment after
-- swapping pets, which once taught the addon a wrong pet.
local POWERSTONE_PETS = {
  ["Pirate Parrot"] = true, ["Bloomfang"] = true, ["Kindled Spirit"] = true,
  ["Toy Hammer Molang"] = true, ["Popsicle Molang"] = true, ["Conker's Cube"] = true,
}

local DEFAULT_STINK_ICON = 40 -- the /stinks emote's icon number

local settings
local host, popup, picker
local errorsShown = 0
local untilSlots, untilPet = 0, 0 -- ms until the next check of each kind
local acc = 0
local buffNames = {}             -- buff id -> lower-case name (cached)
local warned, alerted = {}, {}  -- per slot: item already warned / alerted this login
local psMissing, psAlerted = 0, false
local psPet = nil -- the pet the missing-buff count is for
local preview = false
local fadeT = nil               -- pop-up fade-in progress (ms), nil when idle

local function info(text) api.Log:Info("[You Stink!] " .. tostring(text)) end

local function reportError(where, err)
  if errorsShown >= MAX_ERRORS_SHOWN then return end
  errorsShown = errorsShown + 1
  api.Log:Err("[You Stink!] " .. tostring(where) .. ": " .. tostring(err))
end

local function formatLeft(secs)
  secs = math.floor(secs)
  local d = math.floor(secs / 86400)
  local h = math.floor((secs % 86400) / 3600)
  local m = math.floor((secs % 3600) / 60)
  if d > 0 then return string.format("%dd %dh", d, h) end
  if h > 0 then return string.format("%dh %dm", h, m) end
  return string.format("%dm", math.max(m, 1))
end

-- Reading costume / underwear ---------------------------------------------------

-- Game time tables are {year, month, day, hour, minute, second}; all zeros means
-- expired. Months count as 30 days.
local function dateToSeconds(t)
  if type(t) ~= "table" then return nil end
  local n = function(k) return tonumber(t[k]) or 0 end
  return ((((n("year") * 12 + n("month")) * 30 + n("day")) * 24 + n("hour")) * 60 + n("minute")) * 60 + n("second")
end

-- Synthesis costumes and underwear: evolvingInfo.remainTime is the time left on
-- the bonus-stat charge (nil = not charged). Other timed items use lifeSpan.
-- Returns name, secondsLeft (nil = no timer), info; or nil if the slot is empty.
local function readSlot(slot)
  local ok, tip = pcall(function() return api.Equipment:GetEquippedItemTooltipInfo(slot.id) end)
  if not ok then
    reportError("read " .. slot.label, tip)
    return nil
  end
  if type(tip) ~= "table" then return nil end
  local name = tip.name or slot.label
  local left = nil
  local function consider(secs)
    if secs ~= nil and (left == nil or secs < left) then left = secs end
  end
  if tip.lifeSpan ~= nil and tip.lifeSpanDayOfWeek ~= true and tip.lifeSpanType ~= "period" then
    consider(tonumber(tip.lifeSpan))
  end
  if type(tip.evolvingInfo) == "table" then
    local rt = tip.evolvingInfo.remainTime
    if type(rt) == "table" then
      consider(dateToSeconds(rt))
    elseif tip.rndAttrUnitModifierChargeLifetime ~= nil then
      consider(0)
    end
  end
  if left ~= nil and preview then left = left - PREVIEW_SHIFT end
  return name, left, tip
end

-- Powerstone pets ------------------------------------------------------------------
-- Addons can't see a pet's gear, but while powerstone gear works you carry a buff
-- named after it (e.g. "Bloomfang Powerstone"). Pet out + buff gone = expired.

-- While zoning (e.g. through a portal) "playerpet" can point at you, so anything
-- that is really the player doesn't count as a pet.
local function summonedPetName()
  local okMe, me = pcall(function() return api.Unit:UnitName("player") end)
  local okMeId, meId = pcall(function() return api.Unit:GetUnitId("player") end)
  for _, u in ipairs({ "playerpet", "playerpet2", "playerpet1" }) do
    local ok, n = pcall(function() return api.Unit:UnitName(u) end)
    if ok and type(n) == "string" and n ~= "" and not (okMe and n == me) then
      local okId, id = pcall(function() return api.Unit:GetUnitId(u) end)
      if not (okId and okMeId and id ~= nil and id == meId) then return n end
    end
  end
  return nil
end

local function powerstoneBuff()
  local found = nil
  pcall(function()
    local n = tonumber(api.Unit:UnitBuffCount("player")) or 0
    for i = 1, n do
      local b = api.Unit:UnitBuff("player", i)
      if type(b) == "table" then
        local name = buffNames[b.buff_id]
        if name == nil then
          name = ""
          pcall(function()
            local tip = api.Ability:GetBuffTooltip(b.buff_id)
            if type(tip) == "table" and type(tip.name) == "string" then name = tip.name end
          end)
          if b.buff_id ~= nil then buffNames[b.buff_id] = name end
        end
        if string.find(string.lower(name), "powerstone", 1, true) then
          found = { name = name, path = b.path }
          return
        end
      end
    end
  end)
  return found
end

local function petKey(pet) return "ps_" .. string.gsub(pet, "[^%w]", "_") end

local function knownGear(pet)
  local k = petKey(pet)
  if settings[k .. "_name"] == nil then return nil end
  return { name = settings[k .. "_name"], path = settings[k .. "_path"] }
end

local function checkPowerstone()
  local pet = summonedPetName()
  if pet == nil or pet ~= psPet then psMissing = 0 end
  psPet = pet
  if pet == nil or not POWERSTONE_PETS[pet] then return nil end
  local buff = powerstoneBuff()
  if buff ~= nil then
    local k = petKey(pet)
    if settings[k .. "_name"] ~= buff.name or settings[k .. "_path"] ~= buff.path then
      settings[k .. "_name"], settings[k .. "_path"] = buff.name, buff.path
      api.SaveSettings()
    end
  end
  if preview then buff = nil end
  if buff ~= nil then
    psMissing, psAlerted = 0, false
    return nil
  end
  local known = knownGear(pet) or { name = pet }
  psMissing = psMissing + 1
  if (psMissing < 2 and not preview) or psAlerted then return nil end
  psAlerted = true
  return { pet = true, name = known.name, path = known.path, note = pet .. "'s gear ran out. Replace it!" }
end

-- UI helpers -------------------------------------------------------------------------

local GOLD = { 0.86, 0.69, 0.33 }
local DIM = { 0.74, 0.72, 0.68 }
local RED = { 0.95, 0.38, 0.30 }

local function setColor(label, c)
  pcall(function() label.style:SetColor(c[1], c[2], c[3], 1) end)
end

local function addLabel(parent, id, x, y, w, h)
  local label = parent:CreateChildWidget("label", id, 0, true)
  label:AddAnchor("TOPLEFT", parent, x, y)
  label:SetExtent(w, h or 18)
  label.style:SetShadow(true)
  label.style:SetAlign(ALIGN.LEFT)
  ApplyTextColor(label, FONT_COLOR.WHITE)
  return label
end

local function rect(w, r, g, b, a, layer, x1, y1, x2, y2, a1, a2)
  local d = w:CreateColorDrawable(r, g, b, a, layer or "artwork")
  d:AddAnchor(a1 or "TOPLEFT", w, x1, y1)
  d:AddAnchor(a2 or "BOTTOMRIGHT", w, x2, y2)
  return d
end

-- Dark panel with a soft gold glow fading in from the edges, a warm haze at the
-- top and a bright accent bar. Falls back to the plain quest background.
local function styleFrame(w)
  local ok = pcall(function()
    rect(w, 0.04, 0.035, 0.03, 0.93, "background", 0, 0, 0, 0)
    -- warm haze, strongest at the top
    for k = 0, 6 do
      local a = 0.09 * (1 - k / 7)
      rect(w, GOLD[1], GOLD[2], GOLD[3], a, "background", 0, 3 + k * 8, 0, 11 + k * 8, "TOPLEFT", "TOPRIGHT")
    end
    -- edge glow: nested 1px frames, fading toward the middle
    for i = 0, 4 do
      local a = 0.30 * ((1 - i / 5) ^ 2)
      rect(w, GOLD[1], GOLD[2], GOLD[3], a, "artwork", i, i, -i, i + 1, "TOPLEFT", "TOPRIGHT")
      rect(w, GOLD[1], GOLD[2], GOLD[3], a, "artwork", i, -i - 1, -i, -i, "BOTTOMLEFT", "BOTTOMRIGHT")
      rect(w, GOLD[1], GOLD[2], GOLD[3], a, "artwork", i, i + 1, i + 1, -i - 1, "TOPLEFT", "BOTTOMLEFT")
      rect(w, GOLD[1], GOLD[2], GOLD[3], a, "artwork", -i - 1, i + 1, -i, -i - 1, "TOPRIGHT", "BOTTOMRIGHT")
    end
    rect(w, GOLD[1], GOLD[2], GOLD[3], 0.95, "artwork", 0, 0, 0, 3, "TOPLEFT", "TOPRIGHT")
  end)
  if not ok then
    pcall(function()
      w.bg = w:CreateNinePartDrawable(TEXTURE_PATH.HUD, "background")
      w.bg:SetTextureInfo("bg_quest")
      w.bg:SetColor(0, 0, 0, 0.85)
      w.bg:AddAnchor("TOPLEFT", w, 0, 0)
      w.bg:AddAnchor("BOTTOMRIGHT", w, 0, 0)
    end)
  end
end

-- A gold line that fades out toward both ends
local function fadedDivider(w, y, width)
  pcall(function()
    local segs = 12
    local segW = (width - 32) / segs
    for s = 0, segs - 1 do
      local t = (s + 0.5) / segs
      local a = 0.55 * math.sin(math.pi * t)
      local x = 16 + s * segW
      rect(w, GOLD[1], GOLD[2], GOLD[3], a, "artwork", x, y, x + segW + 1, y + 1, "TOPLEFT", "TOPLEFT")
    end
  end)
end

local function addButton(parent, id, x, y, w, text, onClick)
  local ok, b = pcall(function()
    local button = parent:CreateChildWidget("button", id, 0, true)
    button:AddAnchor("TOPLEFT", parent, x, y)
    button:SetExtent(w, 26)
    api.Interface:ApplyButtonSkin(button, BUTTON_BASIC.DEFAULT)
    button:SetExtent(w, 26)
    button:SetText(text)
    button:Show(true)
    return button
  end)
  if not ok or b == nil then
    b = addLabel(parent, id, x, y + 4, w, 18)
    b:SetText("[ " .. text .. " ]")
  end
  b:SetHandler("OnClick", function()
    local okC, err = pcall(onClick)
    if not okC then reportError(id, err) end
  end)
  return b
end

local function enableShiftDrag(handle, w)
  handle:EnableDrag(true)
  handle:SetHandler("OnDragStart", function()
    if api.Input:IsShiftKeyDown() then
      w:StartMoving()
      api.Cursor:ClearCursor()
      api.Cursor:SetCursorImage(CURSOR_PATH.MOVE, 0, 0)
    end
  end)
  handle:SetHandler("OnDragStop", function()
    w:StopMovingOrSizing()
    api.Cursor:ClearCursor()
    local ok, x, y = pcall(function() return w:GetOffset() end)
    if ok and x ~= nil then
      settings.popupPosX, settings.popupPosY = x, y
      api.SaveSettings()
    end
  end)
end

local function itemIcon(parent, id, size)
  local icon = CreateItemIconButton(id, parent)
  F_SLOT.ApplySlotSkin(icon, icon.back, SLOT_STYLE.BUFF or SLOT_STYLE.DEFAULT)
  icon:SetExtent(size, size)
  return icon
end

-- "FFc90b0b" (the game's ARGB grade colour) -> {r, g, b}
local function hexColor(hex)
  if type(hex) ~= "string" or #hex < 8 then return nil end
  local r = tonumber(string.sub(hex, 3, 4), 16)
  local g = tonumber(string.sub(hex, 5, 6), 16)
  local b = tonumber(string.sub(hex, 7, 8), 16)
  if r == nil or g == nil or b == nil then return nil end
  return { r / 255, g / 255, b / 255 }
end

-- The pop-up -----------------------------------------------------------------------

local POPUP_W = 380
local HEAD_H = 86          -- header height (big icon + titles)
local ROW_H, MAX_ROWS = 48, 5

local function popupHeight(rows) return HEAD_H + 10 + rows * ROW_H + 46 end

local function emotePath(n)
  return string.format("Game\\ui\\icon\\emotion/icon_emotion_%03d.dds", n)
end

local function applyStinkIcon()
  if settings.stinkIconPath == nil then settings.stinkIconPath = emotePath(DEFAULT_STINK_ICON) end
  if popup ~= nil and popup.emote ~= nil then
    pcall(function() F_SLOT.SetIconBackGround(popup.emote, settings.stinkIconPath) end)
  end
end

-- Click the big icon to choose a different emote icon
local PICK_MAX, PICK_COLS, PICK_SIZE = 70, 10, 34

local function createPicker()
  local rows = math.ceil(PICK_MAX / PICK_COLS)
  local w = api.Interface:CreateEmptyWindow("youStinkPicker")
  local width = 32 + PICK_COLS * (PICK_SIZE + 4)
  local height = 42 + rows * (PICK_SIZE + 4) + 44
  w:SetExtent(width, height)
  styleFrame(w)
  local title = addLabel(w, "youStinkPickTitle", 16, 14, width - 32, 16)
  title:SetText("PICK AN ICON")
  setColor(title, GOLD)
  for n = 1, PICK_MAX do
    pcall(function()
      local col, row = (n - 1) % PICK_COLS, math.floor((n - 1) / PICK_COLS)
      local icon = itemIcon(w, "youStinkPick" .. n, PICK_SIZE)
      icon:AddAnchor("TOPLEFT", w, 16 + col * (PICK_SIZE + 4), 40 + row * (PICK_SIZE + 4))
      F_SLOT.SetIconBackGround(icon, emotePath(n))
      icon:Show(true)
      icon:SetHandler("OnClick", function()
        local ok, err = pcall(function()
          settings.stinkIconPath = emotePath(n)
          api.SaveSettings()
          applyStinkIcon()
          w:Show(false)
        end)
        if not ok then reportError("pick", err) end
      end)
    end)
  end
  addButton(w, "youStinkPickClose", width - 116, height - 38, 100, "Close", function() w:Show(false) end)
  w:AddAnchor("TOP", "UIParent", 0, 140)
  w:Show(false)
  return w
end

local function openPicker()
  if picker == nil then
    local ok, p = pcall(createPicker)
    if not ok then reportError("picker", p); return end
    picker = p
  end
  picker:Show(true)
end

local function createRow(w, i)
  local y = HEAD_H + 10 + (i - 1) * ROW_H
  local row = {}
  pcall(function()
    local shade = (i % 2 == 1) and 0.30 or 0.18
    row.bg = rect(w, 0, 0, 0, shade, "background", 12, y - 4, -12, y + ROW_H - 6, "TOPLEFT", "TOPRIGHT")
  end)
  pcall(function()
    row.icon = itemIcon(w, "youStinkIcon" .. i, 38)
    row.icon:AddAnchor("TOPLEFT", w, 20, y)
  end)
  row.name = addLabel(w, "youStinkName" .. i, 68, y + 2, POPUP_W - 84, 18)
  pcall(function() row.name.style:SetFontSize(FONT_SIZE.LARGE) end)
  row.note = addLabel(w, "youStinkNote" .. i, 68, y + 22, POPUP_W - 84, 16)
  setColor(row.note, DIM)
  return row
end

local function showRow(row, on)
  row.name:Show(on)
  row.note:Show(on)
  if row.icon ~= nil then row.icon:Show(on) end
  if row.bg ~= nil then pcall(function() row.bg:SetVisible(on) end) end
end

local function createPopup()
  local w = api.Interface:CreateEmptyWindow("youStinkPopup")
  w:SetExtent(POPUP_W, popupHeight(1))
  styleFrame(w)

  -- big /stinks icon on the left of the header (click it to pick another)
  pcall(function()
    w.emote = itemIcon(w, "youStinkEmote", 56)
    w.emote:AddAnchor("TOPLEFT", w, 16, 16)
    w.emote:Show(true)
    w.emote:SetHandler("OnClick", function()
      local ok, err = pcall(openPicker)
      if not ok then reportError("picker", err) end
    end)
  end)

  -- just "YOU STINK!", big, beside the icon
  w.text = addLabel(w, "youStinkText", 86, 28, POPUP_W - 102, 36)
  w.text:SetText("YOU STINK!")
  pcall(function() w.text.style:SetFontSize(FONT_SIZE.XLARGE or FONT_SIZE.LARGE) end)
  pcall(function() w.text.style:SetFontSize(30) end)
  setColor(w.text, RED)
  enableShiftDrag(w.text, w)

  fadedDivider(w, HEAD_H, POPUP_W)

  w.rows = {}
  for i = 1, MAX_ROWS do w.rows[i] = createRow(w, i) end

  w.ok = addButton(w, "youStinkOk", POPUP_W - 120, popupHeight(1) - 40, 100, "Got it", function()
    w:Show(false)
  end)

  pcall(function() w:RemoveAllAnchors() end)
  if settings.popupPosX ~= nil and settings.popupPosY ~= nil then
    w:AddAnchor("TOPLEFT", "UIParent", settings.popupPosX, settings.popupPosY)
  else
    w:AddAnchor("TOP", "UIParent", 0, 180)
  end
  w:Show(false)
  return w
end

local function showPopup(items)
  local anyPet, anyWear = false, false
  for _, it in ipairs(items) do if it.pet then anyPet = true else anyWear = true end end
  local text
  if #items == 1 then
    text = items[1].pet and "Pet gear expired" or (items[1].label .. " needs a wash")
  elseif anyPet and anyWear then
    text = "Costume and pet gear expired"
  elseif anyPet then
    text = "Pet gear expired"
  else
    text = "Your outfit needs a wash"
  end
  local parts = {}
  for _, n in ipairs(items) do parts[#parts + 1] = n.name end
  info(text .. ": " .. table.concat(parts, ", ") .. ".")
  if popup == nil then
    -- built the first time it's needed, so a clean outfit costs nothing
    local okP, p = pcall(createPopup)
    if not okP then reportError("popup", p); return end
    popup = p
    applyStinkIcon()
  end
  local shown = math.min(#items, MAX_ROWS)
  for i = 1, MAX_ROWS do
    local row, item = popup.rows[i], items[i]
    local on = i <= shown
    showRow(row, on)
    if on then
      row.name:SetText(item.name)
      setColor(row.name, hexColor(item.gradeColor) or GOLD)
      row.note:SetText(item.note)
      if row.icon ~= nil then
        row.icon:Show(item.path ~= nil)
        if item.path ~= nil then pcall(function() F_SLOT.SetIconBackGround(row.icon, item.path) end) end
      end
    end
  end
  local h = popupHeight(shown)
  pcall(function()
    popup:SetExtent(POPUP_W, h)
    popup.ok:RemoveAllAnchors()
    popup.ok:AddAnchor("TOPLEFT", popup, POPUP_W - 120, h - 40)
  end)
  pcall(function() popup:SetAlpha(0) end)
  fadeT = 0
  popup:Show(true)
end

-- The check ------------------------------------------------------------------------

local function check(doSlots, doPet)
  local expired = {}
  local nearest = nil
  for _, slot in ipairs(doSlots and SLOTS or {}) do
    local name, left, tip = readSlot(slot)
    if name == nil or left == nil then
      warned[slot.key], alerted[slot.key] = nil, nil
    else
      if nearest == nil or left < nearest then nearest = left end
      if left <= 0 then
        if alerted[slot.key] ~= name then
          alerted[slot.key] = name
          expired[#expired + 1] = { label = slot.label, name = name,
            note = slot.label .. " - bonus stats off. Wash it!",
            path = tip and tip.path or nil, gradeColor = tip and tip.gradeColor or nil }
        end
      else
        alerted[slot.key] = nil
        if left <= WARN_SECONDS and warned[slot.key] ~= name then
          warned[slot.key] = name
          info(slot.label .. " (" .. name .. ") needs a wash in " .. formatLeft(left) .. ".")
        end
      end
    end
  end
  if doSlots then
    untilSlots = (nearest ~= nil and nearest <= NEAR_SECONDS) and FAST_MS or SLOW_MS
  end
  if doPet then
    untilPet = PET_MS
    local okP, ps = pcall(checkPowerstone)
    if okP and ps ~= nil then expired[#expired + 1] = ps end
    if not okP then reportError("powerstone", ps) end
  end
  if #expired > 0 then showPopup(expired) end
end

local function safeCheck(doSlots, doPet)
  local ok, err = pcall(check, doSlots ~= false, doPet ~= false)
  if not ok then reportError("check", err) end
end

-- Gear icon in the addon list: preview the pop-up with your own items
local function togglePreview()
  preview = not preview
  warned, alerted = {}, {}
  psMissing, psAlerted = 0, false
  if preview then
    info("Preview on: pretending your costume, underwear and pet gear ran out. Click the gear again to stop.")
  else
    info("Preview off.")
    if popup ~= nil then popup:Show(false) end
  end
  safeCheck()
end

-- Load / unload ---------------------------------------------------------------------

local function OnLoad()
  settings = api.GetSettings(SETTINGS_ID)
  if settings.stinkIconPath == nil then settings.stinkIconPath = emotePath(DEFAULT_STINK_ICON) end
  -- forget gear wrongly saved under your own name by 1.0.0 (portal bug)
  pcall(function()
    local k = petKey(api.Unit:UnitName("player"))
    if settings[k .. "_name"] ~= nil then
      settings[k .. "_name"], settings[k .. "_path"] = nil, nil
      api.SaveSettings()
    end
  end)
  host = api.Interface:CreateEmptyWindow("youStinkHost")
  host:SetExtent(1, 1)
  host:AddAnchor("TOPLEFT", "UIParent", 0, 0)
  host:Show(true)

  host:SetHandler("OnEvent", function(_, event)
    -- something was equipped or ran out: check everything in about a second
    untilSlots, untilPet = 1000, 1000
  end)
  pcall(function() host:RegisterEvent("EXPIRED_ITEM") end)
  pcall(function() host:RegisterEvent("UNIT_EQUIPMENT_CHANGED") end)

  -- First check a few seconds after login so equipment info has loaded
  untilSlots, untilPet = 5000, 5000
  host:SetHandler("OnUpdate", function(_, dt)
    dt = dt or 0
    if fadeT ~= nil then
      fadeT = fadeT + dt
      local a = math.min(fadeT / 300, 1)
      if popup ~= nil then pcall(function() popup:SetAlpha(a) end) end
      if a >= 1 then fadeT = nil end
    end
    acc = acc + dt
    if acc < TICK_MS then return end
    untilSlots, untilPet = untilSlots - acc, untilPet - acc
    acc = 0
    local doSlots, doPet = untilSlots <= 0, untilPet <= 0
    if doSlots or doPet then safeCheck(doSlots, doPet) end
  end)
end

local function OnUnload()
  if settings ~= nil then api.SaveSettings() end
  for _, w in ipairs({ picker, popup, host }) do
    if w ~= nil then
      w:Show(false)
      pcall(function() api.Interface:Free(w) end)
    end
  end
  picker, popup, host = nil, nil, nil
end

you_stink_addon.OnLoad = OnLoad
you_stink_addon.OnUnload = OnUnload
you_stink_addon.OnSettingToggle = function()
  local ok, err = pcall(togglePreview)
  if not ok then reportError("preview", err) end
end

return you_stink_addon
