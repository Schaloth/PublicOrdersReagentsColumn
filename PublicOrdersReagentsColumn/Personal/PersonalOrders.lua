-- PersonalOrders.lua
-- Extracted personal-order helpers split from PublicOrdersReagentsColumn.lua
-- This module owns: sender/faction detection, whisper-based faction resolution,
-- personal-tab reagent checks (Spark/Heraldry/Only-Acuity-Missing), and commission helpers.

local addonName, addon = ...
addon.personal = addon.personal or {}

local unpackSafe = (table and table.unpack) or unpack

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
addon._porcOrderQualityCacheByID = addon._porcOrderQualityCacheByID or {}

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
        local faction = cached or addon.personal.GetFactionSmart(order) or "?"
        local nameTxt = addon.personal.GetSenderNameFromOrder(order) or "Unknown"
        local prefix = addon.personal.GetSenderQualityPrefix(order)
        commCell._porcSenderFS:SetText(string.format("%s - %s (%s)", prefix or "Nodata", nameTxt, faction))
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

local function buildReagentSignatureSegment(parts, list)
  if type(list) ~= "table" then return end
  for _, entry in ipairs(list) do
    local itemID = (entry and entry.itemID)
                or (entry and entry.reagent and entry.reagent.itemID)
                or (entry and entry.reagentID)
    local qty = (entry and entry.quantity)
              or (entry and entry.item and entry.item.quantity)
              or (entry and entry.reagent and entry.reagent.quantity)
              or entry.quantityRequired
              or entry.amount
              or 0
    if itemID or qty ~= 0 then
      table.insert(parts, string.format("%s:%s", tostring(itemID or "?"), tostring(qty or "0")))
    end
  end
end

function addon.personal.BuildReagentSignature(order)
  if not order then return nil end
  local parts = {}
  buildReagentSignatureSegment(parts, order.reagents)
  buildReagentSignatureSegment(parts, order.optionalReagents)
  buildReagentSignatureSegment(parts, order.finishingReagents)
  buildReagentSignatureSegment(parts, order.modifiers)
  buildReagentSignatureSegment(parts, order.salvagedReagents)
  if #parts == 0 then return nil end
  table.sort(parts)
  return table.concat(parts, ";")
end

function addon.personal.RecordOrderMeta(order)
  if not order or not order.orderID then return end
  local meta = {
    sender    = addon.personal.GetSenderNameFromOrder(order),
    faction   = addon.personal.GetFactionSmart(order),
    guid      = addon.personal.GetOrderCustomerGUID(order),
    orderType = order.orderType,
    spellID   = order.spellID,
    isRecraft = order.isRecraft,
    provided  = addon.personal.CopyProvidedReagents(order.reagents),
    optional  = addon.personal.CopyProvidedReagents(order.optionalReagents),
    finishing = addon.personal.CopyProvidedReagents(order.finishingReagents),
    modifiers = addon.personal.CopyProvidedReagents(order.modifiers),
    salvaged  = addon.personal.CopyProvidedReagents(order.salvagedReagents),
    outputItemGUID   = order.outputItemGUID,
    recraftItemGUID  = order.recraftItemGUID or order.outputItemGUID,
  }
  meta.reagentSignature = addon.personal.BuildReagentSignature(order)
  meta.recordedAt = (GetTime and GetTime()) or nil
  addon._porcOrderMetaByID[order.orderID] = meta
  addon._porcOrderQualityCacheByID[order.orderID] = nil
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

local function getSlotDataSlotIndex(slot)
  if not slot then return nil end
  return slot.dataSlotIndex
      or (slot.slotInfo and slot.slotInfo.dataSlotIndex)
      or slot.slotIndex
      or slot.slot
      or slot.orderIndex
      or slot.reagentSlotIndex
      or nil
end

local function getSlotReagentType(slot)
  if not slot then return nil end
  local rType = slot.reagentType
             or (slot.slotInfo and slot.slotInfo.reagentType)
             or slot.type
             or slot.reagentTypeEnum
             or slot.dataSlotType
  return rType
end

function addon.personal.BuildCraftingReagentTables(meta)
  if not meta or not meta.spellID then return nil end
  if not C_TradeSkillUI or not C_TradeSkillUI.GetRecipeSchematic then return nil end

  local schematic = C_TradeSkillUI.GetRecipeSchematic(meta.spellID, meta.isRecraft)
  local slots = (schematic and schematic.reagentSlotSchematics) or {}
  if #slots == 0 then return nil end

  local providedByItem = addon.personal.BuildProvidedByItem(meta)
  local craftingReagents, optionalReagents, finishingReagents = {}, {}, {}

  local function push(target, itemID, dataSlotIndex, quantity)
    if not itemID or not dataSlotIndex then return end
    local qty = tonumber(quantity) or 0
    if qty <= 0 then return end
    table.insert(target, {
      itemID = itemID,
      dataSlotIndex = dataSlotIndex,
      quantity = qty,
    })
  end

  for _, slot in ipairs(slots) do
    local dataSlotIndex = getSlotDataSlotIndex(slot)
    if dataSlotIndex then
      local reagentType = getSlotReagentType(slot)
      local target = craftingReagents
      if Enum and Enum.CraftingReagentType then
        if reagentType == Enum.CraftingReagentType.Optional then
          target = optionalReagents
        elseif reagentType == Enum.CraftingReagentType.Finishing then
          target = finishingReagents
        end
      else
        if reagentType == "Optional" then target = optionalReagents end
        if reagentType == "Finishing" then target = finishingReagents end
      end

      local requiredQty = tonumber(slot.quantityRequired) or 0
      local remaining = requiredQty
      local slotRequired = slot.required == true

      if slot.reagents then
        for _, choice in ipairs(slot.reagents) do
          local itemID = choice and choice.itemID
          local have = itemID and providedByItem[itemID] or 0
          if have > 0 then
            local qty = have
            local choiceQty = tonumber(choice.quantityRequired) or tonumber(choice.quantity) or tonumber(choice.amount)
            if choiceQty and choiceQty > 0 then
              qty = math.min(qty, choiceQty)
            end
            if slotRequired and remaining > 0 then
              qty = math.min(qty, remaining)
            end
            push(target, itemID, dataSlotIndex, qty)
            providedByItem[itemID] = have - qty
            if slotRequired then
              remaining = remaining - qty
              if remaining <= 0 then break end
            end
          end
        end
      end
    end
  end

  return craftingReagents, optionalReagents, finishingReagents
end

local function applyPercentModifier(value, percent)
  local base = tonumber(value) or 0
  local pct = tonumber(percent) or 0
  if pct == 0 or base == 0 then
    return base
  end
  if pct > -1 and pct < 1 then
    return base * (1 + pct)
  end
  return base * (1 + pct / 100)
end

local function combineWithBonus(base, bonus, percent)
  local total = (tonumber(base) or 0) + (tonumber(bonus) or 0)
  return applyPercentModifier(total, percent)
end

local function normalizeList(list)
  if type(list) ~= "table" then return nil end
  return next(list) and list or nil
end

local function tryGetOperationInfo(meta, craftingReagents, optionalReagents, finishingReagents)
  if not meta or not meta.spellID then return nil end
  if not C_TradeSkillUI or not C_TradeSkillUI.GetCraftingOperationInfo then return nil end

  local craftList    = normalizeList(craftingReagents)
  local optionalList = normalizeList(optionalReagents)
  local finishList   = normalizeList(finishingReagents)
  local recraftGUID  = meta.recraftItemGUID or meta.outputItemGUID

  local attempts = {
    { meta.spellID, craftList, optionalList, finishList, nil, recraftGUID, n = 6 },
    { meta.spellID, craftList, optionalList, finishList, nil, n = 5 },
    { meta.spellID, craftList, optionalList, finishList, n = 4 },
    { meta.spellID, craftList, optionalList, n = 3 },
  }

  for _, args in ipairs(attempts) do
    local ok, info = pcall(C_TradeSkillUI.GetCraftingOperationInfo, unpackSafe(args, 1, args.n or #args))
    if ok and info then
      return info
    end
  end

  return nil
end

local function extractSkillAndDifficulty(operationInfo)
  if not operationInfo then return nil end

  local percentSkill = operationInfo.percentSkillMod or operationInfo.skillMultiplier or operationInfo.operationSkillLineSkillMod
  local percentDifficulty = operationInfo.percentDifficultyMod or operationInfo.difficultyMultiplier or operationInfo.operationSkillLineDifficultyMod

  local baseSkill = operationInfo.baseSkill
                  or operationInfo.operationSkillLineSkillLevel
                  or operationInfo.baseOperationSkillLineSkill
                  or operationInfo.baseSkillLevel
                  or 0
  local bonusSkill = operationInfo.bonusSkill
                   or operationInfo.operationSkillLineSkillBonus
                   or operationInfo.bonusOperationSkillLineSkill
                   or 0
  local totalSkill = combineWithBonus(baseSkill, bonusSkill, percentSkill)
  if (not totalSkill or totalSkill <= 0) and operationInfo.skill then
    totalSkill = applyPercentModifier(operationInfo.skill, percentSkill)
  end

  local baseDifficulty = operationInfo.baseDifficulty
                       or operationInfo.difficulty
                       or operationInfo.baseCraftingDifficulty
                       or operationInfo.craftingDifficulty
                       or 0
  local bonusDifficulty = operationInfo.bonusDifficulty
                        or operationInfo.craftingDifficultyBonus
                        or 0
  local totalDifficulty = combineWithBonus(baseDifficulty, bonusDifficulty, percentDifficulty)
  if (not totalDifficulty or totalDifficulty <= 0) then
    local alt = operationInfo.craftingDifficulty or operationInfo.recipeDifficulty or operationInfo.operationSkillLineDifficulty
    if alt then
      totalDifficulty = applyPercentModifier(alt, percentDifficulty)
    end
  end

  if totalSkill and totalSkill <= 0 then totalSkill = nil end
  if totalDifficulty and totalDifficulty <= 0 then totalDifficulty = nil end

  if not totalSkill and not totalDifficulty then return nil end

  return {
    skill = totalSkill,
    difficulty = totalDifficulty,
  }
end

function addon.personal.ComputeOrderSkillDifficulty(meta)
  if not meta or not meta.spellID then return nil end
  local craftingReagents, optionalReagents, finishingReagents = addon.personal.BuildCraftingReagentTables(meta)
  local operationInfo = tryGetOperationInfo(meta, craftingReagents, optionalReagents, finishingReagents)
  return extractSkillAndDifficulty(operationInfo)
end

function addon.personal.GetSenderQualityPrefix(order)
  if not order or not order.orderID then return "Nodata" end
  local cache = addon._porcOrderQualityCacheByID[order.orderID]
  local meta = addon._porcOrderMetaByID and addon._porcOrderMetaByID[order.orderID]
  if cache and cache.signature == (meta and meta.reagentSignature) and cache.computed then
    return cache.prefix or "Nodata"
  end

  local prefix = "Nodata"
  local signature = meta and meta.reagentSignature
  if meta and addon.personal.AllReagentsPresent_AnyQuality(meta) then
    local results = addon.personal.ComputeOrderSkillDifficulty(meta)
    if results and results.skill and results.difficulty then
      if results.skill >= results.difficulty then
        prefix = "Max"
      else
        prefix = "Low"
      end
      cache = {
        prefix = prefix,
        signature = signature,
        skill = results.skill,
        difficulty = results.difficulty,
        computed = true,
      }
    end
  end

  if cache then
    addon._porcOrderQualityCacheByID[order.orderID] = cache
  else
    addon._porcOrderQualityCacheByID[order.orderID] = {
      prefix = prefix,
      signature = signature,
      computed = false,
    }
  end

  return (cache and cache.prefix) or prefix or "Nodata"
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
