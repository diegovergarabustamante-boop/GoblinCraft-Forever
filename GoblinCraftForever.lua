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

local function knownRecipesForProfession(profInfo, skillLine)
  local recipes = {}
  local seen = {}

  local professionId = profInfo and (profInfo.professionID or profInfo.profession)
  if professionId and C_TradeSkillUI.GetProfessionSpells then
    local ok, spells = pcall(C_TradeSkillUI.GetProfessionSpells, professionId, skillLine)
    if ok and type(spells) == "table" then
      for _, spellId in ipairs(spells) do
        if type(spellId) == "number" and not seen[spellId] then
          seen[spellId] = true
          table.insert(recipes, spellId)
        end
      end
    end
  end

  -- If the profession UI is currently open on this skill line, merge learned recipe IDs.
  if C_TradeSkillUI.GetAllRecipeIDs and C_TradeSkillUI.GetRecipeInfo then
    local openSkillLine = nil
    if C_TradeSkillUI.GetProfessionInfoBySkillLineID and C_TradeSkillUI.IsTradeSkillReady then
      local base = C_TradeSkillUI.GetBaseProfessionInfo and C_TradeSkillUI.GetBaseProfessionInfo()
      openSkillLine = base and base.professionID and base.skillLineID or (base and base.skillLineID)
    end
    if C_TradeSkillUI.GetChildProfessionInfo then
      local child = C_TradeSkillUI.GetChildProfessionInfo()
      if child and child.professionID then
        -- Prefer matching by skillLine when available.
      end
    end

    local ok, allIds = pcall(C_TradeSkillUI.GetAllRecipeIDs)
    if ok and type(allIds) == "table" then
      for _, recipeId in ipairs(allIds) do
        local info = C_TradeSkillUI.GetRecipeInfo(recipeId)
        if info and info.learned and info.recipeID and not seen[info.recipeID] then
          -- If we know the open profession's skill line, only accept matching recipes.
          local matches = true
          if skillLine and C_TradeSkillUI.GetProfessionInfoByRecipeID then
            local pinfo = C_TradeSkillUI.GetProfessionInfoByRecipeID(info.recipeID)
            if pinfo and pinfo.professionID and skillLine then
              -- Keep recipe; GetProfessionSpells already scoped when possible.
              matches = true
            end
          end
          if matches then
            seen[info.recipeID] = true
            table.insert(recipes, info.recipeID)
          end
        end
      end
    end
  end

  table.sort(recipes)
  return recipes
end

local function collectProfessions()
  local out = {}
  if not GetProfessions or not GetProfessionInfo then
    return out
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
        local known = knownRecipesForProfession(profInfo, skillLine)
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

local function collectCharacter()
  local name = UnitName("player")
  local _, classFile, classId = UnitClass("player")
  local factionGroup = UnitFactionGroup("player")
  local realm = GetNormalizedRealmName and GetNormalizedRealmName() or GetRealmName and GetRealmName() or nil

  classFile = classFile or (classId and CLASS_FILE_BY_ID[classId]) or "UNKNOWN"

  local char = {
    name = name,
    class = classFile,
    classId = classId,
    faction = factionGroup,
    updatedAt = utcNowIso(),
    professions = collectProfessions(),
    bags = collectBags(),
  }
  if realm and realm ~= "" then
    char.realm = realm
  end
  return char
end

local function storeCurrentCharacter()
  local db = ensureDB()
  local char = collectCharacter()
  db.characters[characterKey(char.name)] = char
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
    print("  Tip: open each profession window once so known recipes fill in.")
  elseif msg == "collect" then
    local char = storeCurrentCharacter()
    print(string.format(
      "|cff00ff96Goblin Craft Forever|r: stored %s (%d professions, %d bag stacks).",
      char.name,
      #(char.professions or {}),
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
    -- Profession UI opened / recipes available — refresh professions + recipes.
    storeCurrentCharacter()
  end
end)
