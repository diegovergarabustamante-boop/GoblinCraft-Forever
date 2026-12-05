--[[
  Goblin Craft Forever — local-only character craft export for Goblin Exchange.
  Forever (wowf / camelot) only. No network. No Retail/Midnight path.
]]

local ADDON_NAME = ...
local SCHEMA_VERSION = 1
local GAME_ID = "forever"

GoblinCraftForeverDB = GoblinCraftForeverDB or {}

local GCF = CreateFrame("Frame", "GoblinCraftForeverFrame")
local exportFrame

local CLASS_FILE_BY_ID = {
  [1] = "WARRIOR",
  [2] = "PALADIN",
  [3] = "HUNTER",
  [4] = "ROGUE",
  [5] = "PRIEST",
  [6] = "DEATHKNIGHT",
  [7] = "SHAMAN",
  [8] = "MAGE",
  [9] = "WARLOCK",
  [10] = "MONK",
  [11] = "DRUID",
  [12] = "DEMONHUNTER",
  [13] = "EVOKER",
}

------------------------------------------------------------
-- Minimal JSON encoder (numbers, booleans, strings, arrays, maps)
------------------------------------------------------------

local function jsonEscape(s)
  s = tostring(s)
  s = s:gsub("\\", "\\\\")
  s = s:gsub("\"", "\\\"")
  s = s:gsub("\n", "\\n")
  s = s:gsub("\r", "\\r")
  s = s:gsub("\t", "\\t")
  return s
end

local function isArray(t)
  if type(t) ~= "table" then
    return false
  end
  local n = 0
  for k in pairs(t) do
    if type(k) ~= "number" then
      return false
    end
    n = n + 1
  end
  for i = 1, n do
    if t[i] == nil then
      return false
    end
  end
  return true
end

local function encodeJson(value, indent, depth)
  indent = indent or 0
  depth = depth or 0
  local pad = string.rep("  ", depth)
  local padInner = string.rep("  ", depth + 1)
  local t = type(value)

  if value == nil then
    return "null"
  elseif t == "boolean" then
    return value and "true" or "false"
  elseif t == "number" then
    if value ~= value or value == math.huge or value == -math.huge then
      return "null"
    end
    return tostring(value)
  elseif t == "string" then
    return "\"" .. jsonEscape(value) .. "\""
  elseif t == "table" then
    if isArray(value) then
      if #value == 0 then
        return "[]"
      end
      local parts = { "[" }
      for i, v in ipairs(value) do
        local comma = (i < #value) and "," or ""
        table.insert(parts, padInner .. encodeJson(v, indent, depth + 1) .. comma)
      end
      table.insert(parts, pad .. "]")
      return table.concat(parts, "\n")
    else
      local keys = {}
      for k in pairs(value) do
        if type(k) == "string" then
          table.insert(keys, k)
        end
      end
      table.sort(keys)
      if #keys == 0 then
        return "{}"
      end
      local parts = { "{" }
      for i, k in ipairs(keys) do
        local comma = (i < #keys) and "," or ""
        table.insert(
          parts,
          padInner .. "\"" .. jsonEscape(k) .. "\": " .. encodeJson(value[k], indent, depth + 1) .. comma
        )
      end
      table.insert(parts, pad .. "}")
      return table.concat(parts, "\n")
    end
  end
  return "null"
end

------------------------------------------------------------
-- Collection helpers
------------------------------------------------------------

local function utcNowIso()
  return date("!%Y-%m-%dT%H:%M:%SZ")
end

local function ensureDB()
  GoblinCraftForeverDB = GoblinCraftForeverDB or {}
  GoblinCraftForeverDB.characters = GoblinCraftForeverDB.characters or {}
  GoblinCraftForeverDB.schemaVersion = SCHEMA_VERSION
  GoblinCraftForeverDB.game = GAME_ID
  return GoblinCraftForeverDB
end

local function characterKey(name)
  return name
end

local function collectBags()
  local stacks = {}
  local byId = {}

  local bagStart = 0
  local bagEnd = (NUM_BAG_SLOTS or 4)
  -- Include reagent bag when present (Mainline-style Forever).
  if Constants and Constants.InventoryConstants and Constants.InventoryConstants.NumReagentBagSlots then
    bagEnd = bagEnd + (Constants.InventoryConstants.NumReagentBagSlots or 0)
  elseif NUM_REAGENTBAG_SLOTS then
    bagEnd = bagEnd + NUM_REAGENTBAG_SLOTS
  end

  for bag = bagStart, bagEnd do
    local numSlots = C_Container and C_Container.GetContainerNumSlots and C_Container.GetContainerNumSlots(bag)
    if numSlots and numSlots > 0 then
      for slot = 1, numSlots do
        local info = C_Container.GetContainerItemInfo(bag, slot)
        if info and info.itemID and info.stackCount and info.stackCount > 0 then
          byId[info.itemID] = (byId[info.itemID] or 0) + info.stackCount
        end
      end
    end
  end

  local ids = {}
  for itemId in pairs(byId) do
    table.insert(ids, itemId)
  end
  table.sort(ids)
  for _, itemId in ipairs(ids) do
    table.insert(stacks, { itemId = itemId, count = byId[itemId] })
  end
  return stacks
end

local function professionFromSkillLine(skillLine)
  if not skillLine or not C_TradeSkillUI or not C_TradeSkillUI.GetProfessionInfoBySkillLineID then
    return nil
  end
  local ok, info = pcall(C_TradeSkillUI.GetProfessionInfoBySkillLineID, skillLine)
  if ok and info then
    return info
  end
  return nil
end

local function mergeRecipeIds(...)
  local seen = {}
  local out = {}
  for i = 1, select("#", ...) do
    local list = select(i, ...)
    if type(list) == "table" then
      for _, recipeId in ipairs(list) do
        if type(recipeId) == "number" and not seen[recipeId] then
          seen[recipeId] = true
          table.insert(out, recipeId)
        end
      end
    end
  end
  table.sort(out)
  return out
end

-- Forever exposes one trade-skill UI at a time. GetAllRecipeIDs() is only valid for
-- the currently open profession — never apply that list to every profession.
local function getOpenTradeSkillContext()
  if not C_TradeSkillUI then
    return nil
  end
  if C_TradeSkillUI.IsTradeSkillReady and not C_TradeSkillUI.IsTradeSkillReady() then
    return nil
  end

  local info = nil
  if C_TradeSkillUI.GetChildProfessionInfo then
    local ok, child = pcall(C_TradeSkillUI.GetChildProfessionInfo)
    if ok and child and (child.skillLineID or child.professionID or child.professionName) then
      info = child
    end
  end
  if not info and C_TradeSkillUI.GetBaseProfessionInfo then
    local ok, base = pcall(C_TradeSkillUI.GetBaseProfessionInfo)
    if ok and base then
      info = base
    end
  end
  if not info then
    return nil
  end

  return {
    skillLineID = info.skillLineID or info.professionID,
    professionID = info.professionID or info.skillLineID,
    name = info.professionName or info.name,
  }
end

local function harvestOpenTradeSkillRecipes()
  local recipes = {}
  if not (C_TradeSkillUI and C_TradeSkillUI.GetAllRecipeIDs and C_TradeSkillUI.GetRecipeInfo) then
    return recipes
  end

  local ok, allIds = pcall(C_TradeSkillUI.GetAllRecipeIDs)
  if not (ok and type(allIds) == "table") then
    return recipes
  end

  local seen = {}
  for _, recipeId in ipairs(allIds) do
    local info = C_TradeSkillUI.GetRecipeInfo(recipeId)
    local id = info and (info.recipeID or recipeId)
    if info and info.learned and type(id) == "number" and not seen[id] then
      seen[id] = true
      table.insert(recipes, id)
    end
  end
  table.sort(recipes)
  return recipes
end

local function openMatchesProfession(openCtx, skillLine, name)
  if not openCtx then
    return false
  end
  if skillLine and openCtx.skillLineID and skillLine == openCtx.skillLineID then
    return true
  end
  if skillLine and openCtx.professionID and skillLine == openCtx.professionID then
    return true
  end
  if name and openCtx.name and string.lower(name) == string.lower(openCtx.name) then
    return true
  end
  return false
end

local function indexProfessionsById(professions)
  local byId = {}
  if type(professions) ~= "table" then
    return byId
  end
  for _, prof in ipairs(professions) do
    if prof and prof.id then
      byId[prof.id] = prof
    end
  end
  return byId
end

local function collectProfessions(previousProfessions)
  local out = {}
  if not GetProfessions or not GetProfessionInfo then
    return out
  end

  local prevById = indexProfessionsById(previousProfessions)
  local openCtx = getOpenTradeSkillContext()
  local openRecipes = nil
  if openCtx then
    openRecipes = harvestOpenTradeSkillRecipes()
  end

  local indices = { GetProfessions() }
  for _, index in ipairs(indices) do
    if index then
      local name, _, skillLevel, maxSkillLevel, _, _, skillLine = GetProfessionInfo(index)
      if name and skillLine then
        local profInfo = professionFromSkillLine(skillLine)
        local displayName = name
        if profInfo and profInfo.professionName then
          displayName = profInfo.professionName
        end
        local skill = skillLevel or (profInfo and profInfo.skillLevel) or 0
        local maxSkill = maxSkillLevel or (profInfo and profInfo.maxSkillLevel) or 0

        local previous = prevById[skillLine]
        local known = (previous and previous.knownRecipeIds) or {}

        -- Only update the profession whose window is open. GetAllRecipeIDs is scoped to
        -- that UI — replace when we have a non-empty harvest (clears prior cross-profession
        -- pollution); keep previous IDs for every other profession and when UI is empty/loading.
        if openCtx and openRecipes and openMatchesProfession(openCtx, skillLine, displayName) then
          if #openRecipes > 0 then
            known = openRecipes
          end
        end

        table.insert(out, {
          id = skillLine,
          name = displayName,
          skillLevel = skill,
          maxSkill = maxSkill,
          knownRecipeIds = known,
        })
      end
    end
  end

  table.sort(out, function(a, b)
    return (a.name or "") < (b.name or "")
  end)
  return out
end

local function collectCharacter(previousCharacter)
  local name = UnitName("player")
  local _, classFile, classId = UnitClass("player")
  local factionGroup = UnitFactionGroup("player")
  local realm = GetNormalizedRealmName and GetNormalizedRealmName() or GetRealmName and GetRealmName() or nil

  classFile = classFile or (classId and CLASS_FILE_BY_ID[classId]) or "UNKNOWN"

  local previousProfessions = previousCharacter and previousCharacter.professions or nil
  local char = {
    name = name,
    class = classFile,
    classId = classId,
    faction = factionGroup,
    updatedAt = utcNowIso(),
    professions = collectProfessions(previousProfessions),
    bags = collectBags(),
  }
  if realm and realm ~= "" then
    char.realm = realm
  end
  return char
end

local function storeCurrentCharacter()
  local db = ensureDB()
  local key = characterKey(UnitName("player"))
  local previous = db.characters[key]
  local char = collectCharacter(previous)
  db.characters[key] = char
  db.lastCollectedAt = char.updatedAt
  db.lastCharacter = char.name
  return char
end

local function buildExportTable()
  local db = ensureDB()
  -- Refresh the logged-in character before export.
  storeCurrentCharacter()

  local names = {}
  for name in pairs(db.characters) do
    table.insert(names, name)
  end
  table.sort(names)

  local characters = {}
  for _, name in ipairs(names) do
    local c = db.characters[name]
    table.insert(characters, {
      name = c.name,
      realm = c.realm,
      class = c.class,
      classId = c.classId,
      faction = c.faction,
      updatedAt = c.updatedAt,
      professions = c.professions or {},
      bags = c.bags or {},
    })
  end

  return {
    schemaVersion = SCHEMA_VERSION,
    exportedAt = utcNowIso(),
    game = GAME_ID,
    characters = characters,
  }
end

function GoblinCraftForever_BuildExportJson()
  return encodeJson(buildExportTable())
end

------------------------------------------------------------
-- Export UI (copy frame)
------------------------------------------------------------

local function hideExportFrame()
  if exportFrame then
    exportFrame:Hide()
  end
end

local function showExportFrame(jsonText)
  if not exportFrame then
    exportFrame = CreateFrame("Frame", "GoblinCraftForeverExportFrame", UIParent, "BasicFrameTemplateWithInset")
    exportFrame:SetSize(560, 420)
    exportFrame:SetPoint("CENTER")
    exportFrame:SetFrameStrata("DIALOG")
    exportFrame:SetMovable(true)
    exportFrame:EnableMouse(true)
    exportFrame:RegisterForDrag("LeftButton")
    exportFrame:SetScript("OnDragStart", exportFrame.StartMoving)
    exportFrame:SetScript("OnDragStop", exportFrame.StopMovingOrSizing)
    exportFrame.TitleText:SetText("Goblin Craft Forever — Export")

    local help = exportFrame:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
    help:SetPoint("TOPLEFT", 16, -32)
    help:SetPoint("TOPRIGHT", -16, -32)
    help:SetJustifyH("LEFT")
    help:SetText("Select all → copy (Ctrl+C). Paste into Goblin Exchange Craft. Local only — no upload.")

    local scroll = CreateFrame("ScrollFrame", "GoblinCraftForeverExportScroll", exportFrame, "UIPanelScrollFrameTemplate")
    scroll:SetPoint("TOPLEFT", 12, -56)
    scroll:SetPoint("BOTTOMRIGHT", -34, 48)

    local edit = CreateFrame("EditBox", "GoblinCraftForeverExportEdit", scroll)
    edit:SetMultiLine(true)
    edit:SetFontObject(GameFontHighlightSmall)
    edit:SetWidth(500)
    edit:SetAutoFocus(false)
    edit:SetScript("OnEscapePressed", hideExportFrame)
    scroll:SetScrollChild(edit)
    exportFrame.edit = edit

    local copyBtn = CreateFrame("Button", nil, exportFrame, "UIPanelButtonTemplate")
    copyBtn:SetSize(120, 24)
    copyBtn:SetPoint("BOTTOMLEFT", 16, 14)
    copyBtn:SetText("Select all")
    copyBtn:SetScript("OnClick", function()
      exportFrame.edit:SetFocus()
      exportFrame.edit:HighlightText()
    end)

    local refreshBtn = CreateFrame("Button", nil, exportFrame, "UIPanelButtonTemplate")
    refreshBtn:SetSize(120, 24)
    refreshBtn:SetPoint("LEFT", copyBtn, "RIGHT", 8, 0)
    refreshBtn:SetText("Refresh")
    refreshBtn:SetScript("OnClick", function()
      local text = GoblinCraftForever_BuildExportJson()
      exportFrame.edit:SetText(text)
      exportFrame.edit:SetFocus()
      exportFrame.edit:HighlightText()
      print("|cff00ff96Goblin Craft Forever|r: export refreshed.")
    end)

    local closeBtn = CreateFrame("Button", nil, exportFrame, "UIPanelButtonTemplate")
    closeBtn:SetSize(80, 24)
    closeBtn:SetPoint("BOTTOMRIGHT", -16, 14)
    closeBtn:SetText("Close")
    closeBtn:SetScript("OnClick", hideExportFrame)
  end

  exportFrame.edit:SetText(jsonText or "")
  exportFrame:Show()
  exportFrame.edit:SetFocus()
  exportFrame.edit:HighlightText()
end

local function doExport(silent)
  local jsonText = GoblinCraftForever_BuildExportJson()
  local db = ensureDB()
  db.lastExportJson = jsonText
  db.lastExportAt = utcNowIso()
  if not silent then
    showExportFrame(jsonText)
    print("|cff00ff96Goblin Craft Forever|r: export ready — copy and paste into Goblin Exchange Craft.")
  end
  return jsonText
end

------------------------------------------------------------
-- Slash commands + events
------------------------------------------------------------

SLASH_GOBLINCRAFTFOREVER1 = "/gcf"
SLASH_GOBLINCRAFTFOREVER2 = "/goblincraft"
SlashCmdList.GOBLINCRAFTFOREVER = function(msg)
  msg = (msg or ""):lower():match("^%s*(.-)%s*$")
  if msg == "help" then
    print("|cff00ff96Goblin Craft Forever|r commands:")
    print("  /gcf          — collect + show copyable JSON export")
    print("  /gcf collect  — refresh this character into SavedVariables only")
    print("  /gcf export   — same as /gcf")
    print("  Tip: open EACH profession window once (recipes merge per profession).")
    print("  Then /gcf — export keeps previously scanned recipes.")
  elseif msg == "collect" then
    local char = storeCurrentCharacter()
    local recipeTotal = 0
    for _, prof in ipairs(char.professions or {}) do
      recipeTotal = recipeTotal + #(prof.knownRecipeIds or {})
    end
    print(string.format(
      "|cff00ff96Goblin Craft Forever|r: stored %s (%d professions, %d known recipes, %d bag stacks).",
      char.name,
      #(char.professions or {}),
      recipeTotal,
      #(char.bags or {})
    ))
  else
    doExport(false)
  end
end

GCF:RegisterEvent("ADDON_LOADED")
GCF:RegisterEvent("PLAYER_LOGIN")
GCF:RegisterEvent("PLAYER_ENTERING_WORLD")
GCF:RegisterEvent("BAG_UPDATE")
GCF:RegisterEvent("TRADE_SKILL_LIST_UPDATE")
GCF:RegisterEvent("TRADE_SKILL_DATA_SOURCE_CHANGED")

GCF:SetScript("OnEvent", function(_, event, arg1)
  if event == "ADDON_LOADED" and arg1 == ADDON_NAME then
    ensureDB()
  elseif event == "PLAYER_LOGIN" then
    storeCurrentCharacter()
    print("|cff00ff96Goblin Craft Forever|r loaded. Type |cffffffff/gcf|r to export JSON for Goblin Exchange.")
  elseif event == "PLAYER_ENTERING_WORLD" then
    storeCurrentCharacter()
  elseif event == "BAG_UPDATE" then
    -- Lightweight: refresh bags for the stored character without rebuilding UI.
    local db = ensureDB()
    local name = UnitName("player")
    local existing = db.characters[characterKey(name)]
    if existing then
      existing.bags = collectBags()
      existing.updatedAt = utcNowIso()
    end
  elseif event == "TRADE_SKILL_LIST_UPDATE" or event == "TRADE_SKILL_DATA_SOURCE_CHANGED" then
    -- Profession UI opened / recipes available — merge this open profession only.
    local db = ensureDB()
    local key = characterKey(UnitName("player"))
    local previous = db.characters[key]
    local openCtx = getOpenTradeSkillContext()
    local prevCount = 0
    if previous and openCtx then
      for _, prof in ipairs(previous.professions or {}) do
        if openMatchesProfession(openCtx, prof.id, prof.name) then
          prevCount = #(prof.knownRecipeIds or {})
          break
        end
      end
    end
    local char = storeCurrentCharacter()
    if openCtx and openCtx.name then
      local count = 0
      for _, prof in ipairs(char.professions or {}) do
        if openMatchesProfession(openCtx, prof.id, prof.name) then
          count = #(prof.knownRecipeIds or {})
          break
        end
      end
      if count > prevCount then
        print(string.format(
          "|cff00ff96Goblin Craft Forever|r: %s recipes updated (%d → %d known).",
          openCtx.name,
          prevCount,
          count
        ))
      end
    end
  end
end)
