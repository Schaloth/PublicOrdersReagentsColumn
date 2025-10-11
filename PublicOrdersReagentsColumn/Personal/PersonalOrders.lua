-- PersonalOrders.lua
-- Extracted personal-order helpers split from PublicOrdersReagentsColumn.lua
-- This module owns: sender/faction detection, whisper-based faction resolution,
-- personal-tab reagent checks (Spark/Heraldry/Only-Acuity-Missing), and commission helpers.

local addonName, addon = ...
addon.personal = addon.personal or {}

local unpack = table.unpack or _G.unpack

local function PORC_ToNumber(value)
  if type(value) == "number" then return value end
  if type(value) == "string" then
    local n = tonumber(value)
    if n then return n end
  end
  return nil
end

local function PORC_ToNumberOrZero(value)
  local n = PORC_ToNumber(value)
  if n then return n end
  return 0
end

-- ==== Sender/Faction constants ====
local RACE_TO_FACTION = {
  -- Alliance
  Human = "Alliance", Dwarf = "Alliance", NightElf = "Alliance", Gnome = "Alliance",
  Draenei = "Alliance", Worgen = "Alliance", PandarenAlliance = "Alliance",
  VoidElf = "Alliance", LightforgedDraenei = "Alliance", DarkIronDwarf = "Alliance",
  KulTiran = "Alliance", Mechagnome = "Alliance", EarthenAlliance = "Alliance",
  -- Horde
  Orc = "Horde", Scourge = "Horde", Tauren = "Horde", Troll = "Horde",
  Goblin = "Horde", BloodElf = "Horde", Nightborne = "Horde", HighmountainTauren = "Horde",
  MagharOrc = "Horde", ZandalariTroll = "Horde", Vulpera = "Horde", PandarenHorde = "Horde",
  EarthenHorde = "Horde",
}

local AMBIGUOUS_RACES = { Pandaren = true, Dracthyr = true, Earthen = true }

-- Caches / known IDs
addon._porcKnownSparkIDs = addon._porcKnownSparkIDs or {
  [190453] = true, -- Spark of Ingenuity
  [204717] = true, -- Spark of Shadowflame
  [230906] = true, -- Splintered Spark of Dreams (örnek/temkinli)
  [211296] = true, -- Spark of Omens (örnek/temkinli)
  [231756] = true, -- Spark of Starlight (örnek/temkinli)
}
addon._porcSparkCache = addon._porcSparkCache or {}
addon._porcHeraldryCache = addon._porcHeraldryCache or {}

function addon.personal.GetOrderCustomerGUID(order)
  if not order then return nil end
  local keys = {
    "customerGuid","customerGUID","requesterGuid","requesterGUID",
    "playerGuid","playerGUID","creatorGuid","creatorGUID",
  }
  for _,k in ipairs(keys) do
    local v = order[k]
    if type(v) == "string" and v:find("^Player") then
      return v
    end
  end
  return nil
end

function addon.personal.GetFactionFromGUID(guid)
  if not guid then return nil end
  local ok, name, realm, classFile, _, raceFile = pcall(GetPlayerInfoByGUID, guid)
  if not ok then return nil end
  if not raceFile or raceFile == "" then return nil end
  return RACE_TO_FACTION[raceFile]
end

function addon.personal.GetSenderNameFromOrder(order)
  if not order then return nil end
  return order.customerName or order.playerName or order.name or order.customer or nil
end

function addon.personal.OppositeFaction(f)
  if f == "Alliance" then return "Horde"
  elseif f == "Horde" then return "Alliance"
  else return nil end
end

function addon.personal.GetFactionFromOrderFlags(order)
  if not order then return nil end
  local oppositeKeys = {"isAllianceOnly", "isHordeOnly"}
  for _,k in ipairs(oppositeKeys) do
    if order[k] == true then
      local me = UnitFactionGroup("player")
      return addon.personal.OppositeFaction(me)
    end
  end
  local sameKeys = {"isSameFaction"}
  for _,k in ipairs(sameKeys) do
    if order[k] == true then
      return UnitFactionGroup("player")
    end
  end
  return nil
end

function addon.personal.RequestFactionViaWhisper(guid)
  if not guid then return end
  if addon._porcFactionByGUID[guid] ~= nil then return end
  if addon._porcFactionPending[guid] then return end
  addon._porcFactionPending[guid] = true
  pcall(C_ChatInfo.RequestCanLocalWhisperTarget, guid)
end

function addon.personal.RefreshVisibleSenderLabels()
  local function refreshPage(page)
    if not page or page.browseType ~= 1 then return end
    local rows = page.BrowseFrame and page.BrowseFrame.OrderList and page.BrowseFrame.OrderList.ScrollBox and page.BrowseFrame.OrderList.ScrollBox:GetView().frames
    if not rows then return end
    for _, row in ipairs(rows) do
      local commCell = row.cells and row.cells[3]
      local order    = commCell and commCell.rowData and commCell.rowData.option
      if order and commCell and commCell._porcSenderFS then
        local guid = addon.personal.GetOrderCustomerGUID(order)
        local cached = guid and addon._porcFactionByGUID[guid]
      if cached then
        local nameTxt = addon.personal.GetSenderNameFromOrder(order) or "Unknown"
        local qualityPrefix = "Nodata"
        if order.orderType == Enum.CraftingOrderType.Personal then
          qualityPrefix = addon.personal.GetPersonalOrderQualityPrefix(order) or "Nodata"
        end
        commCell._porcSenderFS:SetText(string.format("%s - %s (%s)", qualityPrefix, nameTxt, cached))
      end
      end
    end
  end
  refreshPage(ProfessionsFrame and ProfessionsFrame.OrdersPage)
  refreshPage(ProfessionsFrame and ProfessionsFrame.OrdersPageOffline)
end

function addon.personal.GetFactionSmart(order)
  local f = addon.personal.GetFactionFromOrderFlags(order)
  if f then return f end
  local guid = addon.personal.GetOrderCustomerGUID(order)
  local f2 = addon.personal.GetFactionFromGUID(guid)
  if f2 then return f2 end
  if guid and addon._porcFactionByGUID[guid] ~= nil then return addon._porcFactionByGUID[guid] end
  return nil
end

function addon.personal.CopyProvidedReagents(reagents)
  local out = {}
  if type(reagents) ~= "table" then return out end
  for _, r in ipairs(reagents) do
    local e = {}
    for k,v in pairs(r) do e[k]=v end
    table.insert(out, e)
  end
  return out
end

function addon.personal.RecordOrderMeta(order)
  if not order or not order.orderID then return end

  local previous = addon._porcOrderMetaByID[order.orderID]
  local version = (previous and previous._porcVersion or 0) + 1

  local meta = {
    sender      = addon.personal.GetSenderNameFromOrder(order),
    faction     = addon.personal.GetFactionSmart(order),
    guid        = addon.personal.GetOrderCustomerGUID(order),
    orderType   = order.orderType,
    spellID     = order.spellID,
    isRecraft   = order.isRecraft,
    orderID     = order.orderID,
    provided    = addon.personal.CopyProvidedReagents(order.reagents),
    required    = addon.personal.CopyProvidedReagents(order.requiredReagents),
    optional    = addon.personal.CopyProvidedReagents(order.optionalReagents),
    finishing   = addon.personal.CopyProvidedReagents(order.finishingReagents),
    modifiers   = addon.personal.CopyProvidedReagents(order.modifiers),
    salvaged    = addon.personal.CopyProvidedReagents(order.salvagedReagents),
    _porcVersion = version,
  }

  meta.hasAllRequiredAnyQuality = addon.personal.AllReagentsPresent_AnyQuality(meta)
  meta._porcQualityCache = nil

  addon._porcOrderMetaByID[order.orderID] = meta
end

local function PORC_ExtractEntryDetails(entry)
  if type(entry) ~= "table" then return nil end

  local itemID = entry.itemID
                 or (entry.item and entry.item.itemID)
                 or (entry.reagent and entry.reagent.itemID)
                 or entry.reagentID
  if not itemID then return nil end

  local qty = entry.quantity
              or (entry.item and entry.item.quantity)
              or (entry.reagent and entry.reagent.quantity)
              or entry.amount
              or entry.quantityRequired
              or 0
  qty = PORC_ToNumberOrZero(qty)
  if qty <= 0 then return nil end

  local slotIndex = entry.reagentSlot
                    or entry.reagentSlotIndex
                    or entry.slotIndex
                    or entry.slot
                    or entry.craftingReagentSlot
                    or entry.reagentSlotSchematicIndex
  if not slotIndex and entry.reagent then
    slotIndex = entry.reagent.reagentSlot
                or entry.reagent.reagentSlotIndex
                or entry.reagent.slotIndex
                or entry.reagent.slot
  end
  local slotNumber = PORC_ToNumber(slotIndex)

  local dataSlotIndex = entry.dataSlotIndex
                        or entry.dataSlot
                        or entry.dataSlotID
  if not dataSlotIndex and entry.reagent then
    dataSlotIndex = entry.reagent.dataSlotIndex
                    or entry.reagent.dataSlot
                    or entry.reagent.dataSlotID
  end
  local dataSlotNumber = PORC_ToNumber(dataSlotIndex)

  return slotNumber, itemID, qty, dataSlotNumber
end

local function PORC_AddAllocation(allocations, slotIndex, itemID, quantity, dataSlotIndex)
  if not slotIndex or not itemID then return end
  quantity = PORC_ToNumberOrZero(quantity)
  if quantity <= 0 then return end

  allocations[slotIndex] = allocations[slotIndex] or {}
  local entry = { itemID = itemID, quantity = quantity }
  if dataSlotIndex then entry.dataSlotIndex = dataSlotIndex end
  table.insert(allocations[slotIndex], entry)
end

local function PORC_BuildAllocations(meta, schematic)
  if not meta then return nil end

  local allocations = {}
  local leftovers = {}

  local function rememberLeftover(itemID, quantity)
    if not itemID then return end
    quantity = PORC_ToNumberOrZero(quantity)
    if quantity <= 0 then return end
    leftovers[itemID] = (leftovers[itemID] or 0) + quantity
  end

  if type(meta.provided) == "table" then
    for _, entry in ipairs(meta.provided) do
      local slotIndex, itemID, quantity, dataSlotIndex = PORC_ExtractEntryDetails(entry)
      if itemID and quantity and quantity > 0 then
        if slotIndex then
          PORC_AddAllocation(allocations, slotIndex, itemID, quantity, dataSlotIndex)
        else
          rememberLeftover(itemID, quantity)
        end
      end
    end
  end

  local function useHints(list)
    if type(list) ~= "table" then return end
    for _, entry in ipairs(list) do
      local slotIndex, itemID, quantity, dataSlotIndex = PORC_ExtractEntryDetails(entry)
      local available = itemID and leftovers[itemID]
      if available and available > 0 and slotIndex then
        local allocateQty = math.min(available, quantity or available)
        PORC_AddAllocation(allocations, slotIndex, itemID, allocateQty, dataSlotIndex)
        leftovers[itemID] = math.max(0, available - allocateQty)
      end
    end
  end

  useHints(meta.required)
  useHints(meta.optional)
  useHints(meta.finishing)
  useHints(meta.modifiers)
  useHints(meta.salvaged)

  if schematic and next(leftovers) then
    local slots = schematic.reagentSlotSchematics or {}
    for _, slotInfo in ipairs(slots) do
      local slotIndex = slotInfo and (slotInfo.reagentSlotSchematicIndex
                      or slotInfo.slotIndex
                      or slotInfo.reagentSlot
                      or slotInfo.slot
                      or slotInfo.dataSlotIndex
                      or slotInfo.dataSlotID)
      slotIndex = PORC_ToNumber(slotIndex)
      if slotIndex then
        for _, reagentInfo in ipairs(slotInfo.reagents or {}) do
          local itemID = reagentInfo.itemID or reagentInfo.reagentID
          local available = itemID and leftovers[itemID]
          if available and available > 0 then
            local dataSlotIndex = reagentInfo.dataSlotIndex or reagentInfo.dataSlotID or reagentInfo.slotIndex
            dataSlotIndex = PORC_ToNumber(dataSlotIndex)
            PORC_AddAllocation(allocations, slotIndex, itemID, available, dataSlotIndex)
            leftovers[itemID] = 0
            break
          end
        end
      end
    end
  end

  local hasAny = false
  for _, list in pairs(allocations) do
    if type(list) == "table" and #list > 0 then
      hasAny = true
      break
    end
  end

  if not hasAny then return nil end
  return allocations
end

local function PORC_FlattenAllocations(allocations)
  if type(allocations) ~= "table" then return nil end
  local flat = {}
  for slotIndex, list in pairs(allocations) do
    if type(slotIndex) == "number" and type(list) == "table" then
      for _, entry in ipairs(list) do
        if type(entry) == "table" and entry.itemID and entry.quantity then
          local info = {
            itemID = entry.itemID,
            quantity = entry.quantity,
            slotIndex = slotIndex,
            reagentSlotIndex = slotIndex,
            reagentSlotSchematicIndex = slotIndex,
          }
          if entry.dataSlotIndex then
            info.dataSlotIndex = entry.dataSlotIndex
          end
          table.insert(flat, info)
        end
      end
    end
  end
  if #flat == 0 then return nil end
  return flat
end

local function PORC_TryCraftingOperationInfo(meta, order, allocationsBySlot, allocationList)
  if not meta or not meta.spellID then return nil end

  local recipeID = meta.spellID
  local isRecraft = meta.isRecraft
  local orderID = order and order.orderID or meta.orderID

  local attempts = {}

  local function enqueue(func, ...)
    if type(func) == "function" then
      table.insert(attempts, { func, { ... } })
    end
  end

  if C_TradeSkillUI and C_TradeSkillUI.GetCraftingOperationInfo then
    if allocationsBySlot then
      enqueue(C_TradeSkillUI.GetCraftingOperationInfo, recipeID, allocationsBySlot, orderID)
      enqueue(C_TradeSkillUI.GetCraftingOperationInfo, recipeID, isRecraft, allocationsBySlot, orderID)
      enqueue(C_TradeSkillUI.GetCraftingOperationInfo, recipeID, allocationsBySlot)
      enqueue(C_TradeSkillUI.GetCraftingOperationInfo, recipeID, isRecraft, allocationsBySlot)
    end
    if allocationList then
      enqueue(C_TradeSkillUI.GetCraftingOperationInfo, recipeID, allocationList, orderID)
      enqueue(C_TradeSkillUI.GetCraftingOperationInfo, recipeID, isRecraft, allocationList, orderID)
      enqueue(C_TradeSkillUI.GetCraftingOperationInfo, recipeID, allocationList)
      enqueue(C_TradeSkillUI.GetCraftingOperationInfo, recipeID, isRecraft, allocationList)
    end
    if allocationsBySlot and allocationList then
      enqueue(C_TradeSkillUI.GetCraftingOperationInfo, recipeID, allocationsBySlot, allocationList, orderID)
      enqueue(C_TradeSkillUI.GetCraftingOperationInfo, recipeID, isRecraft, allocationsBySlot, allocationList, orderID)
    end
  end

  if Professions and Professions.GetCraftingOperationInfo then
    if allocationsBySlot then
      enqueue(Professions.GetCraftingOperationInfo, recipeID, allocationsBySlot, isRecraft, orderID)
    end
    if allocationList then
      enqueue(Professions.GetCraftingOperationInfo, recipeID, allocationList, isRecraft, orderID)
    end
  end

  for _, attempt in ipairs(attempts) do
    local func, params = attempt[1], attempt[2]
    local ok, result = pcall(func, unpack(params))
    if ok and type(result) == "table" then
      return result
    end
  end

  if C_TradeSkillUI and C_TradeSkillUI.GetCraftingOperationInfoForOrder and orderID then
    local ok, result = pcall(C_TradeSkillUI.GetCraftingOperationInfoForOrder, orderID)
    if ok and type(result) == "table" then
      return result
    end
  end

  return nil
end

local function PORC_ExtractSkillAndDifficulty(operationInfo)
  if type(operationInfo) ~= "table" then return nil end

  local skill
  local difficulty

  local skillKeys = {
    "guaranteedSkill", "skill", "craftingSkill", "expectedSkill",
    "currentSkill", "totalSkill", "displayedSkill",
  }
  for _, key in ipairs(skillKeys) do
    local value = operationInfo[key]
    local num = PORC_ToNumber(value)
    if num then
      skill = num
      break
    end
  end

  if not skill then
    local base = PORC_ToNumber(operationInfo.baseSkill) or 0
    local bonus = PORC_ToNumber(operationInfo.bonusSkill) or 0
    local extra = PORC_ToNumber(operationInfo.extraSkill) or 0
    local additive = PORC_ToNumber(operationInfo.additiveSkill) or 0
    local total = base + bonus + extra + additive
    if total > 0 then
      skill = total
    end
  end

  local function findThreshold(tbl)
    if type(tbl) ~= "table" then return nil end
    for i = #tbl, 1, -1 do
      local value = tbl[i]
      local direct = PORC_ToNumber(value)
      if direct then
        return direct
      end
      if type(value) == "table" then
        local nested = PORC_ToNumber(value.threshold)
                      or PORC_ToNumber(value.skill)
                      or PORC_ToNumber(value.value)
                      or PORC_ToNumber(value.requiredSkill)
        if nested then
          return nested
        end
      end
    end
    return nil
  end

  local thresholdKeys = {
    "guaranteedSkillThresholds", "qualityThresholds", "thresholds",
    "qualitySkillThresholds", "skillThresholds", "qualityValues",
  }
  for _, key in ipairs(thresholdKeys) do
    difficulty = findThreshold(operationInfo[key])
    if difficulty then break end
  end

  if not difficulty then
    local directKeys = {
      "recipeDifficulty", "difficulty", "highestQualityDifficulty",
      "upperSkillThreshold", "upperSkillTreshold", "maxQualityRequiredSkill",
    }
    for _, key in ipairs(directKeys) do
      local num = PORC_ToNumber(operationInfo[key])
      if num then
        difficulty = num
        break
      end
    end
  end

  if not skill and not difficulty then return nil end
  return skill, difficulty
end

function addon.personal.GetPersonalOrderQualityPrefix(order)
  if not order or not order.orderID then return "Nodata" end

  local meta = addon._porcOrderMetaByID and addon._porcOrderMetaByID[order.orderID]
  if not meta then return "Nodata" end
  if not meta.hasAllRequiredAnyQuality then return "Nodata" end

  local cache = meta._porcQualityCache
  if cache and cache.version == meta._porcVersion and cache.prefix then
    return cache.prefix, cache.skill, cache.difficulty
  end

  local prefix, skill, difficulty = "Nodata", nil, nil

  local schematic
  if C_TradeSkillUI and C_TradeSkillUI.GetRecipeSchematic then
    schematic = C_TradeSkillUI.GetRecipeSchematic(meta.spellID, meta.isRecraft)
  end

  local allocationsBySlot = schematic and PORC_BuildAllocations(meta, schematic) or nil
  local allocationList = allocationsBySlot and PORC_FlattenAllocations(allocationsBySlot) or nil
  local operationInfo = PORC_TryCraftingOperationInfo(meta, order, allocationsBySlot, allocationList)

  if not operationInfo and not allocationsBySlot and C_TradeSkillUI and C_TradeSkillUI.GetRecipeSchematic then
    schematic = schematic or C_TradeSkillUI.GetRecipeSchematic(meta.spellID, meta.isRecraft)
    allocationsBySlot = schematic and PORC_BuildAllocations(meta, schematic) or nil
    allocationList = allocationsBySlot and PORC_FlattenAllocations(allocationsBySlot) or nil
    operationInfo = PORC_TryCraftingOperationInfo(meta, order, allocationsBySlot, allocationList)
  end

  local computedSkill, computedDifficulty = PORC_ExtractSkillAndDifficulty(operationInfo)
  if computedSkill and computedDifficulty then
    skill = computedSkill
    difficulty = computedDifficulty
    if skill >= difficulty then
      prefix = "Max"
    else
      prefix = "Low"
    end
  end

  meta._porcQualityCache = {
    prefix     = prefix,
    skill      = skill,
    difficulty = difficulty,
    version    = meta._porcVersion,
  }

  return prefix, skill, difficulty
end

function addon.personal.GetItemNameSafe(itemID)
  local name
  if C_Item and C_Item.GetItemNameByID then
    local ok, n = pcall(C_Item.GetItemNameByID, itemID)
    if ok then name = n end
  end
  if name and name ~= "" then return name end
  return nil
end

-- Bütün olası listelerden (meta.provided, order.reagents, optional/finishing/modifiers/salvaged)
-- itemID -> toplam miktar haritası döndürür.
function addon.personal.BuildProvidedByItem(obj)
  local byItem = {}

  local function add(pid, qty)
    qty = tonumber(qty) or 0
    if pid and qty > 0 then
      byItem[pid] = (byItem[pid] or 0) + qty
    end
  end

  local function takeList(list)
    if not list then return end
    for _, p in ipairs(list) do
      -- p farklı şekillerde gelebilir
      local pid = (p and p.itemID)
                 or (p and p.item and p.item.itemID)
                 or (p and p.reagent and p.reagent.itemID)
                 or (p and p.reagentID)
      local qty = (p and p.quantity)
                 or (p and p.item and p.item.quantity)
                 or (p and p.reagent and p.reagent.quantity)
                 or p.quantityRequired
                 or p.amount
                 or 0
      add(pid, qty)
    end
  end

  if obj then
    -- Meta’dan gelen “provided”
    if obj.provided then takeList(obj.provided) end
    -- Order üzerindeki muhtemel alanlar
    if obj.reagents           then takeList(obj.reagents) end
    if obj.requiredReagents   then takeList(obj.requiredReagents) end
    if obj.optionalReagents   then takeList(obj.optionalReagents) end
    if obj.finishingReagents  then takeList(obj.finishingReagents) end
    if obj.modifiers          then takeList(obj.modifiers) end
    if obj.salvagedReagents   then takeList(obj.salvagedReagents) end
  end

  return byItem
end

function addon.personal.IsSparkItemID(itemID)
  if not itemID then return false end
  if addon._porcKnownSparkIDs[itemID] then return true end
  local cached = addon._porcSparkCache[itemID]
  if cached ~= nil then return cached end

  local name = addon.personal.GetItemNameSafe(itemID)
  if not name or name == "" then
    if C_Item and C_Item.RequestLoadItemDataByID then C_Item.RequestLoadItemDataByID(itemID) end
    addon._porcSparkCache[itemID] = false
    return false
  end

  local nLower = string.lower(name)
  local isSpark = false
  if nLower:find("spark", 1, true) then isSpark = true end

  addon._porcSparkCache[itemID] = isSpark
  return isSpark
end

function addon.personal.IsHeraldryItemID(itemID)
  if not itemID then return false end
  local cached = addon._porcHeraldryCache[itemID]
  if cached ~= nil then return cached end

  local name = addon.personal.GetItemNameSafe(itemID)
  if not name or name == "" then
    if C_Item and C_Item.RequestLoadItemDataByID then C_Item.RequestLoadItemDataByID(itemID) end
    addon._porcHeraldryCache[itemID] = false
    return false
  end

  local nLower = string.lower(name)
  local isHeraldry = false
  if nLower:find("heraldry", 1, true) then isHeraldry = true end

  addon._porcHeraldryCache[itemID] = isHeraldry
  return isHeraldry
end

function addon.personal.IsNeverMissingItemID(itemID)
  return addon.personal.IsSparkItemID(itemID) or addon.personal.IsHeraldryItemID(itemID)
end

function addon.personal.ComputePersonalMissingHQ(meta)
  -- Returns a list of {itemID, qty, name} for missing REQUIRED reagents at highest quality.
  local wrong = {}
  if not meta or not meta.spellID then return wrong end

  local schematic = C_TradeSkillUI.GetRecipeSchematic(meta.spellID, meta.isRecraft)
  local slots = (schematic and schematic.reagentSlotSchematics) or {}

  -- Sağlananları itemID->toplam adet olarak hazırla (yalnız required slotları alttaki döngüde değerlendiriyoruz)
  local provided = {}
  if meta.provided then
    for _, p in ipairs(meta.provided) do
      local pid = (p and p.itemID) or (p and p.reagent and p.reagent.itemID)
      local qty = p and (p.quantity or (p.reagent and p.reagent.quantity) or p.quantityRequired) or 0
      if pid then
        provided[pid] = (provided[pid] or 0) + (tonumber(qty) or 0)
      end
    end
  end

  for _, data in ipairs(slots) do
    if data.required and data.reagents and #data.reagents > 0 then
      -- En yüksek kalite seçeneği
      local bestIndex, bestQ = nil, -1
      for bi, choice in ipairs(data.reagents) do
        local q = choice.quality or -1
        if q > bestQ then bestQ, bestIndex = q, bi end
      end
      if not bestIndex then bestIndex = #data.reagents end
      local bestChoice = data.reagents[bestIndex]
      local bestID = bestChoice and bestChoice.itemID

      -- Spark/Heraldry slotlarını asla "eksik" sayma
      if bestID and not addon.personal.IsNeverMissingItemID(bestID) then
        local need = tonumber(data.quantityRequired) or 0
        local have = bestID and (provided[bestID] or 0) or 0
        local miss = math.max(0, need - have)
        if miss > 0 then
          table.insert(wrong, { itemID = bestID, qty = miss, name = addon.personal.GetItemNameSafe(bestID) })
        end
      end
    end
  end

  return wrong
end

function addon.personal.OrderHasSpark(order)
  if not order then return false end

  -- Sağlananlardan oku (meta varsa onu baz al)
  local obj   = (addon._porcOrderMetaByID and order and addon._porcOrderMetaByID[order.orderID]) or order
  local byItem = addon.personal.BuildProvidedByItem(obj)

  -- 1) SAĞLANANLARDA Spark var mı? (bilinen ID'ler + isim fallback)
  for pid in pairs(byItem) do
    if addon.personal.IsSparkItemID(pid) then
      return true
    end
    local nm = addon.personal.GetItemNameSafe(pid)
    if nm and nm ~= "" and string.find(string.lower(nm), "spark", 1, true) then
      return true
    end
  end

  -- 2) SAĞLANANLARDA yoksa: Tarif şemasında Spark slotu var mı?
  -- Recraft'ta Spark çoğunlukla sağlanmaz; yine de şema Spark içeriyorsa "Spark'lı tarif" sayalım.
  if obj and obj.spellID then
    local schematic = C_TradeSkillUI.GetRecipeSchematic(obj.spellID, obj.isRecraft)
    local slots = (schematic and schematic.reagentSlotSchematics) or {}
    for _, data in ipairs(slots) do
      if data.reagents then
        for _, choice in ipairs(data.reagents) do
          if addon.personal.IsSparkItemID(choice.itemID) then
            return true
          end
          local nm = addon.personal.GetItemNameSafe(choice.itemID)
          if nm and string.find(string.lower(nm), "spark", 1, true) then
            return true
          end
        end
      end
    end
  end

  return false
end

function addon.personal.OrderHasHeraldry(order)
  if not order then return false end

  -- Sağlananlardan oku (meta varsa onu baz al)
  local obj   = (addon._porcOrderMetaByID and order and addon._porcOrderMetaByID[order.orderID]) or order
  local byItem = addon.personal.BuildProvidedByItem(obj)

  -- 1) SAĞLANANLARDA Heraldry var mı? (ID-eşlemesi varsa kullan; yoksa isim fallback)
  for pid in pairs(byItem) do
    if addon.personal.IsHeraldryItemID(pid) then
      return true
    end
    local nm = addon.personal.GetItemNameSafe(pid)
    if nm and nm ~= "" and string.find(string.lower(nm), "heraldry", 1, true) then
      return true
    end
  end

  -- 2) SAĞLANANLARDA yoksa: Tarif şemasında Heraldry slotu var mı?
  if obj and obj.spellID then
    local schematic = C_TradeSkillUI.GetRecipeSchematic(obj.spellID, obj.isRecraft)
    local slots = (schematic and schematic.reagentSlotSchematics) or {}
    for _, data in ipairs(slots) do
      if data.reagents then
        for _, choice in ipairs(data.reagents) do
          if addon.personal.IsHeraldryItemID(choice.itemID) then
            return true
          end
          local nm = addon.personal.GetItemNameSafe(choice.itemID)
          if nm and string.find(string.lower(nm), "heraldry", 1, true) then
            return true
          end
        end
      end
    end
  end

  return false
end

function addon.personal.AllReagentsPresent_AnyQuality(obj)
  -- Order veya meta alır. Optional/finishing'i YOK SAYAR (slotlar üzerinden).
  if not obj or not obj.spellID then return false end

  local schematic = C_TradeSkillUI.GetRecipeSchematic(obj.spellID, obj.isRecraft)
  local slots = (schematic and schematic.reagentSlotSchematics) or {}
  if #slots == 0 then return false end

  -- Tüm sağlananlar (her yerden)
  local byItem = addon.personal.BuildProvidedByItem(obj)

  local requiredSlots, satisfiedSlots = 0, 0
  for _, data in ipairs(slots) do
    if data.required and data.reagents and #data.reagents > 0 then
      requiredSlots = requiredSlots + 1
      local need, have = tonumber(data.quantityRequired) or 0, 0

      -- Bu slotta izinli TÜM itemID'lerin toplamını say
      for _, choice in ipairs(data.reagents) do
        have = have + (byItem[choice.itemID] or 0)
      end

      -- Spark/Heraldry slotlarını asla eksik sayma (recraft’ta garip dağılımlar olabiliyor)
      local reprID = data.reagents[1].itemID
      if addon.personal.IsNeverMissingItemID(reprID) then
        have = need
      end

      if have >= need then
        satisfiedSlots = satisfiedSlots + 1
      end
    end
  end

  return (requiredSlots > 0) and (satisfiedSlots >= requiredSlots)
end

function addon.personal.IsOnlyAcuityMissing_AnyQuality(metaOrOrder, acuityQty)
  -- Order veya meta alır. Yalnızca ZORUNLU slotlara bakar.
  -- True: Eksik olan tek şey Acuity ailesi ise (toplam eksik == acuityQty ise daha da sıkı).
  local obj = metaOrOrder
  local desired = tonumber(acuityQty) or 20
  if not obj or not obj.spellID then return false end

  local schematic = C_TradeSkillUI.GetRecipeSchematic(obj.spellID, obj.isRecraft)
  local slots = (schematic and schematic.reagentSlotSchematics) or {}

  local byItem = addon.personal.BuildProvidedByItem(obj)

  local totalMissing, anyMissing = 0, false

  for _, data in ipairs(slots) do
    if data.required and data.reagents and #data.reagents > 0 then
      local need, have = tonumber(data.quantityRequired) or 0, 0

      for _, choice in ipairs(data.reagents) do
        have = have + (byItem[choice.itemID] or 0)
      end

      -- Spark/Heraldry slotlarını eksik sayma
      local reprID = data.reagents[1].itemID
      if addon.personal.IsNeverMissingItemID(reprID) then
        have = need
      end

      if have < need then
        anyMissing = true

        -- Bu slot Acuity family mi? (choice'ların herhangi birinin adında "acuity" geçmesi yeterli)
        local slotLooksLikeAcuity = false
        for _, choice in ipairs(data.reagents) do
          local nm = addon.personal.GetItemNameSafe(choice.itemID) or ""
          if string.find(string.lower(nm), "acuity", 1, true) then
            slotLooksLikeAcuity = true
            break
          end
        end

        if not slotLooksLikeAcuity then
          return false -- Acuity dışı bir şey eksik ⇒ hemen false
        end

        totalMissing = totalMissing + (need - have)
      end
    end
  end

  if not anyMissing then return false end
  if desired and desired > 0 then
    return totalMissing == desired
  else
    return true
  end
end

function addon.personal.GetCommissionCopper(order)
  local c = 0
  if order and order.tipMoney then c = order.tipMoney
  elseif order and order.tipAmount then c = order.tipAmount
  end
  local gi = math.floor(c / 10000); c = c % 10000
  local si = math.floor(c / 100);   c = c % 100
  local ci = tonumber(c) or 0
  return gi*10000 + si*100 + ci
end

-- Whisper-based faction resolver
local whisperEventFrame = CreateFrame("Frame")
whisperEventFrame:RegisterEvent("CAN_LOCAL_WHISPER_TARGET_RESPONSE")
whisperEventFrame:SetScript("OnEvent", function(_, event, whisperTarget, status)
  if event ~= "CAN_LOCAL_WHISPER_TARGET_RESPONSE" then return end
  addon._porcFactionPending[whisperTarget] = nil
  if status == Enum.ChatWhisperTargetStatus.WrongFaction then
    local myF = UnitFactionGroup("player")
    addon._porcFactionByGUID[whisperTarget] = addon.personal.OppositeFaction(myF)
  elseif status == Enum.ChatWhisperTargetStatus.CanWhisper then
    -- Aynı guild/community vb. durumlarda çapraz whisper mümkün → belirsiz ırk ise 'gc' de
    local ok, _, _, _, raceFile = pcall(GetPlayerInfoByGUID, whisperTarget)
    if ok and AMBIGUOUS_RACES[raceFile] then
      addon._porcFactionByGUID[whisperTarget] = "gc"
    else
      addon._porcFactionByGUID[whisperTarget] = UnitFactionGroup("player")
    end
  else
    -- Offline/bilinmiyor
  end
  addon.personal.RefreshVisibleSenderLabels()
end)

-- === Personal tab highlight deciders (moved from main file) ===

-- HQ (en yüksek kalite) bazlı: tüm ZORUNLU reagentlar mevcut mu?
function addon.personal.AllRequiredPresent_HQ(order)
  if not order or not order.orderID then return false end
  local meta = addon._porcOrderMetaByID and addon._porcOrderMetaByID[order.orderID]
  if not meta then return false end
  local missing = addon.personal.ComputePersonalMissingHQ(meta)
  return type(missing) == "table" and #missing == 0
end

-- HQ bazlı: yalnızca X adet Acuity eksik mi? (varsayılan 20)
function addon.personal.IsOnlyAcuityMissing_HQ(order, acuityQty)
  if not order or not order.orderID then return false end
  local desired = tonumber(acuityQty) or 20
  local meta = addon._porcOrderMetaByID and addon._porcOrderMetaByID[order.orderID]
  if not meta then return false end
  local missing = addon.personal.ComputePersonalMissingHQ(meta)
  if not missing or #missing ~= 1 then return false end
  local m = missing[1]
  local name = addon.personal.GetItemNameSafe(m.itemID) or ""
  local isAcuity = string.find(string.lower(name), "acuity", 1, true) ~= nil
  return isAcuity and ((tonumber(m.qty) or 0) == desired)
end

-- Kişisel sipariş için YEŞİL highlight kararı
function addon.personal.ShouldGreenHighlight(order, commissionCopper)
  local commission = tonumber(commissionCopper) or addon.personal.GetCommissionCopper(order) or 0
  local hasSpark    = addon.personal.OrderHasSpark(order)
  local hasHeraldry = addon.personal.OrderHasHeraldry(order)

  -- Alt kontroller
  local allRequiredHQ   = addon.personal.AllRequiredPresent_HQ(order)
  local onlyAcuityHQ20  = addon.personal.IsOnlyAcuityMissing_HQ(order, 20)

  local allRequiredANY  = addon.personal.AllReagentsPresent_AnyQuality(order)
  local onlyAcuityANY20 = addon.personal.IsOnlyAcuityMissing_AnyQuality(order, 20)

  -- Spark (HQ şartı)
  if hasSpark then
    -- 1) Tüm ZORUNLU reagentlar HQ mevcut + >= 2000g
    if allRequiredHQ and commission >= 2000 * 10000 then
      return true
    end
    -- 2) Yalnızca 20x Acuity (HQ) eksik + >= 3500g
    if onlyAcuityHQ20 and commission >= 3500 * 10000 then
      return true
    end
  end

  -- Heraldry (ANY quality)
  if hasHeraldry then
    -- 1) Tüm ZORUNLU reagentlar (kalite önemsiz) mevcut + >= 2000g
    if allRequiredANY and commission >= 2000 * 10000 then
      return true
    end
    -- 2) Yalnızca 20x Acuity (kalite önemsiz) eksik + >= 3500g
    if onlyAcuityANY20 and commission >= 3500 * 10000 then
      return true
    end
  end

  -- Ne Spark ne Heraldry (ANY quality)
  if (not hasSpark) and (not hasHeraldry)
     and allRequiredANY and commission >= 1000 * 10000 then
    return true
  end

  return false
end
