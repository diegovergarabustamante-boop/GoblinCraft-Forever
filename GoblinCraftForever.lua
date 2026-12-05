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

local function recipeListSignature(ids)
  if type(ids) ~= "table" or #ids == 0 then
    return nil
  end
  local copy = {}
  for i, recipeId in ipairs(ids) do
    if type(recipeId) ~= "number" then
      return nil
    end
    copy[i] = recipeId
  end
  table.sort(copy)
  return table.concat(copy, ",")
end

local function apiTrue(fn)
  if not fn then
    return false
  end
  local ok, value = pcall(fn)
  return ok and value and true or false
end

-- Owned skill-line ids from GetProfessions() (ForeverRecipeBook uses these as profession IDs).
local function ownedSkillLines()
  local owned = {}
  local names = {}
  if not (GetProfessions and GetProfessionInfo) then
    return owned, names
  end
  local indices = { GetProfessions() }
  for _, index in ipairs(indices) do
    if index then
      local name, _, _, _, _, _, skillLine = GetProfessionInfo(index)
      if skillLine then
        owned[skillLine] = true
        names[skillLine] = name
      end
    end
  end
  return owned, names
end

-- Resolve the single open trade-skill skill line. Forever exposes one UI at a time;
-- GetAllRecipeIDs() is ONLY valid for that skill line. Require an exact owned id —
-- no name fuzzy-match that could mis-attribute.
local function getOpenOwnedSkillLine()
  if not C_TradeSkillUI or not C_TradeSkillUI.GetBaseProfessionInfo then
    return nil, nil
  end
  if C_TradeSkillUI.IsTradeSkillReady and not apiTrue(C_TradeSkillUI.IsTradeSkillReady) then
    return nil, nil
  end
  if apiTrue(C_TradeSkillUI.IsDataSourceChanging) then
    return nil, nil
  end
  -- Never capture linked / guild / NPC crafting into this character.
  if apiTrue(C_TradeSkillUI.IsTradeSkillLinked)
    or apiTrue(C_TradeSkillUI.IsTradeSkillGuild)
    or apiTrue(C_TradeSkillUI.IsTradeSkillGuildMember)
    or apiTrue(C_TradeSkillUI.IsNPCCrafting) then
    return nil, nil
  end

  local ok, info = pcall(C_TradeSkillUI.GetBaseProfessionInfo)
  if not (ok and info) then
    return nil, nil
  end

  local owned, ownedNames = ownedSkillLines()
  local candidates = {
    info.professionID,
    info.skillLineID,
    info.parentProfessionID,
  }
  local openId = nil
  for _, candidate in ipairs(candidates) do
    if type(candidate) == "number" and owned[candidate] then
      openId = candidate
      break
    end
  end
  if not openId then
    return nil, nil
  end

  local openName = info.professionName or ownedNames[openId]
  return openId, openName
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

-- If 2+ professions share an identical non-empty recipe list, that is cross-profession
-- pollution. Keep the list only on openSkillLine (when it is one of the duplicates);
-- clear every other copy so those professions stay empty until their own window is opened.
local function scrubDuplicateRecipeLists(professions, openSkillLine)
  local groups = {}
  for index, prof in ipairs(professions) do
    local sig = recipeListSignature(prof.knownRecipeIds)
    if sig then
      groups[sig] = groups[sig] or {}
      table.insert(groups[sig], index)
    end
  end

  local cleared = 0
  for _, indices in pairs(groups) do
    if #indices >= 2 then
      local keepIndex = nil
      if openSkillLine then
        for _, index in ipairs(indices) do
          if professions[index].id == openSkillLine then
            keepIndex = index
            break
          end
        end
      end
      for _, index in ipairs(indices) do
        if index ~= keepIndex then
          professions[index].knownRecipeIds = {}
          cleared = cleared + 1
        end
      end
    end
  end
  return cleared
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
    return out, nil, nil, 0
  end

  local prevById = indexProfessionsById(previousProfessions)
  local openSkillLine, openName = getOpenOwnedSkillLine()
  local openRecipes = nil
  if openSkillLine then
    openRecipes = harvestOpenTradeSkillRecipes()
    if not openRecipes or #openRecipes == 0 then
      -- UI open but recipes not ready yet — do not wipe the open profession.
      openRecipes = nil
    end
  end

  local indices = { GetProfessions() }
  local seenSkillLines = {}
  for _, index in ipairs(indices) do
    if index then
      local name, _, skillLevel, maxSkillLevel, _, _, skillLine = GetProfessionInfo(index)
      if name and skillLine and not seenSkillLines[skillLine] then
        seenSkillLines[skillLine] = true
        local profInfo = professionFromSkillLine(skillLine)
        local displayName = name
        if profInfo and profInfo.professionName then
          displayName = profInfo.professionName
        end
        local skill = skillLevel or (profInfo and profInfo.skillLevel) or 0
        local maxSkill = maxSkillLevel or (profInfo and profInfo.maxSkillLevel) or 0

        local previous = prevById[skillLine]
        local known = (previous and previous.knownRecipeIds) or {}

        -- Strict: write GetAllRecipeIDs ONLY into the open owned skill line.
        if openSkillLine and openRecipes and skillLine == openSkillLine then
          known = openRecipes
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

  local cleared = scrubDuplicateRecipeLists(out, openSkillLine)
  return out, openSkillLine, openName, cleared
end

local function collectCharacter(previousCharacter)
  local name = UnitName("player")
  local _, classFile, classId = UnitClass("player")
  local factionGroup = UnitFactionGroup("player")
  local realm = GetNormalizedRealmName and GetNormalizedRealmName() or GetRealmName and GetRealmName() or nil

  classFile = classFile or (classId and CLASS_FILE_BY_ID[classId]) or "UNKNOWN"

  local previousProfessions = previousCharacter and previousCharacter.professions or nil
  local professions, openSkillLine, openName, clearedDupes = collectProfessions(previousProfessions)
  local char = {
    name = name,
    class = classFile,
    classId = classId,
    faction = factionGroup,
    updatedAt = utcNowIso(),
    professions = professions,
    bags = collectBags(),
  }
  if realm and realm ~= "" then
    char.realm = realm
  end
  return char, openSkillLine, openName, clearedDupes
end

local function storeCurrentCharacter()
  local db = ensureDB()
  local key = characterKey(UnitName("player"))
  local previous = db.characters[key]
  local char, openSkillLine, openName, clearedDupes = collectCharacter(previous)
  db.characters[key] = char
  db.lastCollectedAt = char.updatedAt
  db.lastCharacter = char.name
  return char, openSkillLine, openName, clearedDupes or 0
end

local function wipeKnownRecipes(character)
  if not character or type(character.professions) ~= "table" then
    return 0
  end
  local n = 0
  for _, prof in ipairs(character.professions) do
    if prof.knownRecipeIds and #prof.knownRecipeIds > 0 then
      n = n + 1
    end
    prof.knownRecipeIds = {}
  end
  character.updatedAt = utcNowIso()
  return n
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
    print("  /gcf              — collect + show copyable JSON export")
    print("  /gcf collect      — refresh this character into SavedVariables only")
    print("  /gcf export       — same as /gcf")
    print("  /gcf wiperecipes  — clear known recipes for this character (re-open each profession)")
    print("  Tip: open EACH profession window once. Recipes save only for that open skill.")
  elseif msg == "wiperecipes" or msg == "wipe recipes" or msg == "resetrecipes" then
    local db = ensureDB()
    local key = characterKey(UnitName("player"))
    local existing = db.characters[key]
    if not existing then
      existing = select(1, storeCurrentCharacter())
    end
    local cleared = wipeKnownRecipes(existing)
    db.characters[key] = existing
    print(string.format(
      "|cff00ff96Goblin Craft Forever|r: cleared recipes on %d profession(s) for %s. Open each profession once, then /gcf.",
      cleared,
      existing.name or key
    ))
  elseif msg == "collect" then
    local char, openSkillLine, openName, clearedDupes = storeCurrentCharacter()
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
    if clearedDupes and clearedDupes > 0 then
      print(string.format(
        "|cff00ff96Goblin Craft Forever|r: cleared %d duplicated recipe list(s) — re-open those professions.",
        clearedDupes
      ))
    end
    if openSkillLine then
      print(string.format(
        "|cff00ff96Goblin Craft Forever|r: open trade skill bound to %s (id %d).",
        openName or "?",
        openSkillLine
      ))
    end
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
GCF:RegisterEvent("TRADE_SKILL_SHOW")

GCF:SetScript("OnEvent", function(_, event, arg1)
  if event == "ADDON_LOADED" and arg1 == ADDON_NAME then
    ensureDB()
  elseif event == "PLAYER_LOGIN" then
    local _, _, _, clearedDupes = storeCurrentCharacter()
    print("|cff00ff96Goblin Craft Forever|r loaded. Type |cffffffff/gcf|r to export JSON for Goblin Exchange.")
    if clearedDupes and clearedDupes > 0 then
      print(string.format(
        "|cff00ff96Goblin Craft Forever|r: cleared %d duplicated recipe list(s). Re-open each profession once.",
        clearedDupes
      ))
    end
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
  elseif event == "TRADE_SKILL_SHOW"
    or event == "TRADE_SKILL_LIST_UPDATE"
    or event == "TRADE_SKILL_DATA_SOURCE_CHANGED" then
    -- Profession UI opened / recipes available — write ONLY the open owned skill line.
    local db = ensureDB()
    local key = characterKey(UnitName("player"))
    local previous = db.characters[key]
    local openBefore = select(1, getOpenOwnedSkillLine())
    local prevCount = 0
    if previous and openBefore then
      for _, prof in ipairs(previous.professions or {}) do
        if prof.id == openBefore then
          prevCount = #(prof.knownRecipeIds or {})
          break
        end
      end
    end
    local char, openSkillLine, openName, clearedDupes = storeCurrentCharacter()
    if clearedDupes and clearedDupes > 0 then
      print(string.format(
        "|cff00ff96Goblin Craft Forever|r: cleared %d duplicated recipe list(s).",
        clearedDupes
      ))
    end
    if openSkillLine then
      local count = 0
      for _, prof in ipairs(char.professions or {}) do
        if prof.id == openSkillLine then
          count = #(prof.knownRecipeIds or {})
          break
        end
      end
      if count ~= prevCount then
        print(string.format(
          "|cff00ff96Goblin Craft Forever|r: %s (id %d) recipes %d → %d.",
          openName or "?",
          openSkillLine,
          prevCount,
          count
        ))
      end
    end
  end
end)
