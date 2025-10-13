--[[
Changes:
* Added resilient order-meta caching so recraft logs reuse unchanged reagents and show complete reagent lists.
* Improved reagent display strings with reliable quality detection and deferred logging until item names load.
* Requested missing item data and retried logging once the client provides reagent names to avoid raw itemID output.

Tests:
* Manual: Submit a first-craft personal order with optional reagents and verify required/optional sections display item names with quality.
* Manual: Submit a recraft personal order that keeps the same optional reagents and confirm the chat log still lists those reagents.
* Manual: Trigger a personal order immediately after logging in and ensure the log waits until reagent names are available instead of showing item IDs.
]]
-- PersonalOrders.lua
-- Extracted personal-order helpers split from PublicOrdersReagentsColumn.lua
-- This module owns: sender/faction detection, whisper-based faction resolution,
-- personal-tab reagent checks (Spark/Heraldry/Only-Acuity-Missing), and commission helpers.

local addonName, addon = ...
addon.personal = addon.personal or {}

addon._porcOrderMetaByID   = addon._porcOrderMetaByID   or {}
addon._porcOrderMetaAlias = addon._porcOrderMetaAlias or {}
addon._porcPendingPersonalLogOrders = addon._porcPendingPersonalLogOrders or {}
addon._porcPendingPersonalLogItems  = addon._porcPendingPersonalLogItems  or {}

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
          commCell._porcSenderFS:SetText(string.format("From: %s (%s)", nameTxt, cached))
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

function addon.personal.GetItemNameSafe(itemID)
  local name
  if C_Item and C_Item.GetItemNameByID then
    local ok, n = pcall(C_Item.GetItemNameByID, itemID)
    if ok then name = n end
  end
  if (not name or name == "") and itemID and C_Item and C_Item.RequestLoadItemDataByID then
    pcall(C_Item.RequestLoadItemDataByID, itemID)
  end
  if (not name or name == "") and C_Item and C_Item.GetItemInfo then
    local ok, n = pcall(C_Item.GetItemInfo, itemID)
    if ok then name = n end
  end
  if (not name or name == "") and GetItemInfo then
    local ok, n = pcall(GetItemInfo, itemID)
    if ok then name = n end
  end
  if (not name or name == "") and C_Item and C_Item.GetItemInfoInstant then
    local ok, n = pcall(C_Item.GetItemInfoInstant, itemID)
    if ok then name = n end
  end
  if name and name ~= "" then return name end
  return nil
end

addon._porcLoggedPersonalOrders = addon._porcLoggedPersonalOrders or {}

local function deepCopyTable(src, memo)
  if type(src) ~= "table" then return src end
  memo = memo or {}
  if memo[src] then return memo[src] end
  local copy = {}
  memo[src] = copy
  for k, v in pairs(src) do
    copy[deepCopyTable(k, memo)] = deepCopyTable(v, memo)
  end
  return copy
end

local function ensureItemLoadWatcher()
  if addon._porcPersonalItemWatcher then return end
  local frame = CreateFrame("Frame")
  frame:RegisterEvent("ITEM_DATA_LOAD_RESULT")
  frame:SetScript("OnEvent", function(_, _, itemID, success)
    if success then
      addon.personal.OnItemDataLoaded(itemID)
    end
  end)
  addon._porcPersonalItemWatcher = frame
end

local function addAlias(bucket, value)
  if value == nil then return end
  if value == "" then return end
  bucket[#bucket + 1] = value
end

local function buildOrderAliasKeys(order)
  local aliases = {}
  if type(order) ~= "table" then return aliases end
  addAlias(aliases, order.orderID)
  addAlias(aliases, order.orderId)
  addAlias(aliases, order.id)
  addAlias(aliases, order.originalOrderID)
  addAlias(aliases, order.previousOrderID)
  addAlias(aliases, order.recraftOrderID)
  addAlias(aliases, order.parentOrderID)
  addAlias(aliases, order.craftingOrderID)
  if order.recraftItemGUID then
    addAlias(aliases, "recraft:" .. tostring(order.recraftItemGUID))
  end
  if order.targetItemGUID then
    addAlias(aliases, "target:" .. tostring(order.targetItemGUID))
  end
  local customer = addon.personal.GetOrderCustomerGUID(order) or order.customerGUID or order.playerGuid
  if customer then
    if order.recraftItemGUID then
      addAlias(aliases, string.format("cust:%s:recraft:%s", customer, order.recraftItemGUID))
    end
    if order.professionItemID then
      addAlias(aliases, string.format("cust:%s:prof:%s", customer, order.professionItemID))
    end
    if order.outputItemID then
      addAlias(aliases, string.format("cust:%s:item:%s", customer, order.outputItemID))
    end
    if order.spellID then
      addAlias(aliases, string.format("cust:%s:spell:%s", customer, order.spellID))
    end
  end
  if order.professionItemID and order.spellID then
    addAlias(aliases, string.format("spell:%s:prof:%s", order.spellID, order.professionItemID))
  end
  if order.spellID and order.outputItemID then
    addAlias(aliases, string.format("spell:%s:item:%s", order.spellID, order.outputItemID))
  end
  return aliases
end

function addon.personal.GetOrderMetaKey(order)
  if type(order) ~= "table" then
    if order ~= nil then return order end
    return nil
  end
  local aliases = buildOrderAliasKeys(order)
  for _, alias in ipairs(aliases) do
    if alias ~= nil then return alias end
  end
  local senderName = addon.personal.GetSenderNameFromOrder(order) or "Unknown"
  local spellKey = order.spellID or order.recipeID or order.skillLineAbilityID or order.outputItemID or order.itemID or 0
  local timeKey = order.creationTime or order.expirationTime or order.expiration or order.timeRemaining or 0
  return string.format("anon:%s:%s:%s", tostring(senderName), tostring(spellKey), tostring(timeKey))
end

local function registerMetaAlias(alias, meta)
  if not alias or alias == "" or not meta then return end
  addon._porcOrderMetaByID[alias] = meta
  addon._porcOrderMetaAlias[alias] = true
end

function addon.personal.StoreOrderMeta(order, meta)
  if not order or not meta then return end
  local key = addon.personal.GetOrderMetaKey(order)
  if key then
    addon._porcOrderMetaByID[key] = meta
  end
  for _, alias in ipairs(buildOrderAliasKeys(order)) do
    registerMetaAlias(alias, meta)
  end
  if type(meta) == "table" then
    meta.metaKey = key
    meta.aliasKeys = buildOrderAliasKeys(order)
  end
end

function addon.personal.FetchOrderMeta(order)
  if not order then return nil end
  if type(order) ~= "table" then
    return addon._porcOrderMetaByID and addon._porcOrderMetaByID[order] or nil
  end
  local key = addon.personal.GetOrderMetaKey(order)
  if key and addon._porcOrderMetaByID[key] then
    return addon._porcOrderMetaByID[key]
  end
  for _, alias in ipairs(buildOrderAliasKeys(order)) do
    local meta = addon._porcOrderMetaByID and addon._porcOrderMetaByID[alias]
    if meta then return meta end
  end
  return nil
end

function addon.personal.QueuePersonalLogRetry(order, missingItems)
  if not order or not missingItems then return end
  local cacheKey = addon.personal.GetOrderMetaKey(order)
  if not cacheKey then return end
  local entry = addon._porcPendingPersonalLogOrders[cacheKey]
  if not entry then
    entry = { order = deepCopyTable(order), items = {} }
    addon._porcPendingPersonalLogOrders[cacheKey] = entry
  else
    entry.order = deepCopyTable(order)
  end
  for itemID in pairs(missingItems) do
    if itemID then
      entry.items[itemID] = true
      addon._porcPendingPersonalLogItems[itemID] = addon._porcPendingPersonalLogItems[itemID] or {}
      addon._porcPendingPersonalLogItems[itemID][cacheKey] = true
      if C_Item and C_Item.RequestLoadItemDataByID then
        pcall(C_Item.RequestLoadItemDataByID, itemID)
      end
      if Item and Item:CreateFromItemID then
        local itemObj = Item:CreateFromItemID(itemID)
        if itemObj and itemObj.ContinueOnItemLoad then
          itemObj:ContinueOnItemLoad(function()
            addon.personal.OnItemDataLoaded(itemID)
          end)
        end
      end
    end
  end
  ensureItemLoadWatcher()
end

function addon.personal.OnItemDataLoaded(itemID)
  if not itemID then return end
  local pending = addon._porcPendingPersonalLogItems[itemID]
  if not pending then return end
  addon._porcPendingPersonalLogItems[itemID] = nil
  for cacheKey in pairs(pending) do
    local entry = addon._porcPendingPersonalLogOrders[cacheKey]
    if entry then
      entry.items[itemID] = nil
      local stillWaiting = false
      for _ in pairs(entry.items) do
        stillWaiting = true
        break
      end
      if not stillWaiting then
        addon._porcPendingPersonalLogOrders[cacheKey] = nil
        addon.personal.MaybeLogPersonalOrder(entry.order)
      end
    end
  end
end

local OPTIONAL_SLOT_TYPE_IDS = {}
local OPTIONAL_SLOT_TYPE_NAMES = {}

local function registerOptionalType(value, name)
  if value ~= nil then OPTIONAL_SLOT_TYPE_IDS[value] = true end
  if name and name ~= "" then OPTIONAL_SLOT_TYPE_NAMES[string.lower(name)] = true end
end

registerOptionalType(Enum and Enum.CraftingReagentType and Enum.CraftingReagentType.Optional, "Optional")
registerOptionalType(Enum and Enum.CraftingReagentType and Enum.CraftingReagentType.Finishing, "Finishing")
registerOptionalType(Enum and Enum.CraftingReagentType and Enum.CraftingReagentType.Salvage, "Salvage")
registerOptionalType(Enum and Enum.TradeskillSlotDataType and Enum.TradeskillSlotDataType.OptionalReagent, "OptionalReagent")
registerOptionalType(Enum and Enum.TradeskillSlotDataType and Enum.TradeskillSlotDataType.FinishingReagent, "FinishingReagent")
registerOptionalType(Enum and Enum.TradeskillSlotDataType and Enum.TradeskillSlotDataType.Catalyst, "Catalyst")

local function isOptionalType(value)
  if value == nil then return false end
  if OPTIONAL_SLOT_TYPE_IDS[value] then return true end
  if type(value) == "string" then
    local lowered = string.lower(value)
    if OPTIONAL_SLOT_TYPE_NAMES[lowered] then return true end
  end
  return false
end

local function buildRecipeSlotLookup(order)
  local lookup = {}
  if not order or not order.spellID then return lookup end
  if not C_TradeSkillUI or not C_TradeSkillUI.GetRecipeSchematic then return lookup end
  local ok, schematic = pcall(C_TradeSkillUI.GetRecipeSchematic, order.spellID, order.isRecraft)
  if not ok then return lookup end
  local slots = (schematic and schematic.reagentSlotSchematics) or {}
  for _, slot in ipairs(slots) do
    local idx = slot.slotIndex
                or slot.dataSlotIndex
                or slot.reagentSlotIndex
                or (slot.reagentSlot and (slot.reagentSlot.slotIndex or slot.reagentSlot.dataSlotIndex))
                or slot.slotID
                or slot.slot
    if idx then
      local qualityByItemID = {}
      if slot.reagents then
        for _, choice in ipairs(slot.reagents) do
          local cid = (choice and choice.itemID)
                      or (choice and choice.item and choice.item.itemID)
                      or (choice and choice.reagent and choice.reagent.itemID)
                      or choice.reagentID
                      or choice.id
          local cq = (choice and choice.quality)
                    or (choice and choice.itemQuality)
                    or (choice and choice.rank)
                    or (choice and choice.tier)
          if type(cq) ~= "number" then cq = tonumber(cq) end
          if cid then
            qualityByItemID[cid] = cq
          end
        end
      end
      lookup[idx] = {
        required     = slot.required,
        reagentType  = slot.reagentType,
        slotType     = slot.slotType or (slot.slotInfo and slot.slotInfo.slotType),
        dataSlotType = slot.dataSlotType or (slot.slotInfo and slot.slotInfo.slotType),
        qualityByItemID = next(qualityByItemID) and qualityByItemID or nil,
      }
    end
  end
  return lookup
end

local function getSlotIndexFromReagent(reagent)
  if type(reagent) ~= "table" then return nil end
  return reagent.slotIndex
      or reagent.reagentSlotIndex
      or reagent.reagentSlotID
      or reagent.dataSlotIndex
      or (reagent.reagent and (reagent.reagent.slotIndex or reagent.reagent.dataSlotIndex))
      or (reagent.reagentSlot and (reagent.reagentSlot.slotIndex or reagent.reagentSlot.dataSlotIndex))
      or reagent.slot
      or reagent.slotID
      or reagent.index
end

local function getQualityFromReagent(reagent)
  local quality = reagent.quality
                  or reagent.itemQuality
                  or reagent.rank
                  or reagent.tier
                  or (reagent.item and (reagent.item.quality or reagent.item.itemQuality))
                  or (reagent.reagent and (reagent.reagent.quality or reagent.reagent.itemQuality))
  if type(quality) ~= "number" then quality = tonumber(quality) end
  if quality and quality <= 0 then quality = nil end
  return quality
end

local function determineOptional(slotData, reagent, override)
  if override ~= nil then return override end
  if slotData then
    if slotData.required == false then
      return true
    elseif slotData.required == true then
      return false
    end
    if isOptionalType(slotData.reagentType) or isOptionalType(slotData.slotType) or isOptionalType(slotData.dataSlotType) then
      return true
    end
  end
  if type(reagent) == "table" then
    if reagent.isOptional ~= nil then return reagent.isOptional end
    if isOptionalType(reagent.reagentType) or isOptionalType(reagent.slotType) or isOptionalType(reagent.dataSlotType) then
      return true
    end
  end
  return false
end

local function extractReagentIdentity(reagent, slotLookup, optionalOverride)
  if type(reagent) ~= "table" then return nil end

  local itemID = reagent.itemID
                  or (reagent.item and reagent.item.itemID)
                  or (reagent.reagent and reagent.reagent.itemID)
                  or reagent.reagentID
                  or reagent.id
  local quantity = reagent.quantity
                  or (reagent.item and reagent.item.quantity)
                  or (reagent.reagent and reagent.reagent.quantity)
                  or reagent.quantityRequired
                  or reagent.amount
  if type(quantity) ~= "number" then quantity = tonumber(quantity) end
  if quantity and quantity < 0 then quantity = 0 end

  local name = reagent.itemName
               or (reagent.item and reagent.item.itemName)
               or (reagent.reagent and reagent.reagent.itemName)
               or reagent.name
               or reagent.text
  if (not name or name == "") and itemID then
    name = addon.personal.GetItemNameSafe(itemID)
  end

  local slotIndex = getSlotIndexFromReagent(reagent)
  local slotData = slotIndex and slotLookup and slotLookup[slotIndex] or nil
  local quality = getQualityFromReagent(reagent)
  if (not quality or quality <= 0) and slotData and slotData.qualityByItemID and itemID then
    quality = slotData.qualityByItemID[itemID] or quality
  end
  local isOptional = determineOptional(slotData, reagent, optionalOverride)

  if not itemID and (not name or name == "") then
    return nil
  end

  return {
    itemID     = itemID,
    name       = name,
    quantity   = quantity,
    quality    = quality,
    slotIndex  = slotIndex,
    isOptional = isOptional,
  }
end

local function buildReagentDisplayStrings(entries)
  local aggregate, order = {}, {}
  if type(entries) ~= "table" then return order end

  for _, entry in ipairs(entries) do
    local keyItem = entry.itemID or entry.name or entry.slotIndex or tostring(entry)
    local qualKey = entry.quality or "-"
    local key = tostring(keyItem) .. "::" .. tostring(qualKey)
    if not aggregate[key] then
      aggregate[key] = {
        qty = 0,
        hasQuantity = false,
        name = entry.name,
        itemID = entry.itemID,
        quality = entry.quality,
      }
      table.insert(order, key)
    end
    local agg = aggregate[key]
    if entry.name and entry.name ~= "" and (not agg.name or agg.name == "") then
      agg.name = entry.name
    end
    if entry.itemID and not agg.itemID then
      agg.itemID = entry.itemID
    end
    if entry.quality and not agg.quality then
      agg.quality = entry.quality
    end
    local qty = tonumber(entry.quantity)
    if qty and qty > 0 then
      agg.qty = agg.qty + qty
      agg.hasQuantity = true
    end
  end

  local strings = {}
  local missingNames = {}
  for _, key in ipairs(order) do
    local data = aggregate[key]
    local displayName = data.name
    if (not displayName or displayName == "") and data.itemID then
      displayName = addon.personal.GetItemNameSafe(data.itemID)
    end
    if not displayName or displayName == "" then
      if data.itemID then
        displayName = string.format("item:%s", tostring(data.itemID))
        missingNames[data.itemID] = true
      else
        displayName = tostring(key)
      end
    end
    local qualitySuffix = ""
    if data.quality and data.quality > 0 then
      qualitySuffix = string.format(" (Q%d)", data.quality)
    end
    if data.hasQuantity and data.qty > 0 then
      table.insert(strings, string.format("%dx %s%s", data.qty, displayName, qualitySuffix))
    else
      table.insert(strings, string.format("%s%s", displayName, qualitySuffix))
    end
  end

  return strings, missingNames
end

local function copyReagentEntryList(list)
  local out = {}
  if type(list) ~= "table" then return out end
  for _, entry in ipairs(list) do
    if type(entry) == "table" then
      local copy = {}
      for k, v in pairs(entry) do copy[k] = v end
      table.insert(out, copy)
    end
  end
  return out
end

local function collectReagentEntries(order)
  local required, optional = {}, {}
  if not order then return required, optional end

  local slotLookup = buildRecipeSlotLookup(order)
  local seenBySlot = {}

  local function markSeen(slotIndex, entry)
    if not slotIndex then return end
    local key = tostring(slotIndex)
    seenBySlot[key] = seenBySlot[key] or {}
    local dedupe = entry.itemID or entry.name or key
    seenBySlot[key][dedupe] = true
  end

  local function alreadySeen(slotIndex, entry)
    if not slotIndex then return false end
    local key = tostring(slotIndex)
    local bucket = seenBySlot[key]
    if not bucket then return false end
    local dedupe = entry.itemID or entry.name or key
    return bucket[dedupe] == true
  end

  local function addList(list, optionalOverride)
    if type(list) ~= "table" then return end
    for _, reagent in ipairs(list) do
      local entry = extractReagentIdentity(reagent, slotLookup, optionalOverride)
      if entry and not alreadySeen(entry.slotIndex, entry) then
        if entry.isOptional then
          table.insert(optional, entry)
        else
          table.insert(required, entry)
        end
        markSeen(entry.slotIndex, entry)
      end
    end
  end

  addList(order.reagents, nil)
  addList(order.requiredReagents, false)
  addList(order.optionalReagents, true)
  addList(order.finishingReagents, true)
  addList(order.modifiers, true)
  addList(order.salvagedReagents, true)

  return required, optional
end

function addon.personal.RecordOrderMeta(order)
  if not order then return end
  local required, optional = collectReagentEntries(order)
  local previous = addon.personal.FetchOrderMeta(order)
  local provided = addon.personal.CopyProvidedReagents(order.reagents)
  if (not provided or #provided == 0) and previous and type(previous.provided) == "table" then
    provided = addon.personal.CopyProvidedReagents(previous.provided)
  end
  local storedRequired = copyReagentEntryList(required)
  if (#storedRequired == 0) and previous and type(previous.logRequired) == "table" then
    storedRequired = copyReagentEntryList(previous.logRequired)
  end
  local storedOptional = copyReagentEntryList(optional)
  if (#storedOptional == 0) and previous and type(previous.logOptional) == "table" then
    storedOptional = copyReagentEntryList(previous.logOptional)
  end
  local meta = {
    sender      = addon.personal.GetSenderNameFromOrder(order),
    faction     = addon.personal.GetFactionSmart(order),
    guid        = addon.personal.GetOrderCustomerGUID(order),
    orderType   = order.orderType,
    spellID     = order.spellID,
    isRecraft   = order.isRecraft,
    provided    = provided,
    logRequired = storedRequired,
    logOptional = storedOptional,
  }
  addon.personal.StoreOrderMeta(order, meta)
end

local function getOrderItemName(order)
  if not order then return nil end
  if order.spellID and C_TradeSkillUI and C_TradeSkillUI.GetRecipeInfo then
    local ok, info = pcall(C_TradeSkillUI.GetRecipeInfo, order.spellID)
    if ok and info and info.name and info.name ~= "" then
      return info.name
    end
  end

  local candidateIDs = {
    order.outputItemID,
    order.itemID,
    order.professionItemID,
  }
  for _, cid in ipairs(candidateIDs) do
    local name = addon.personal.GetItemNameSafe(cid)
    if name and name ~= "" then
      return name
    end
  end

  if type(order.itemLink) == "string" and order.itemLink ~= "" then
    return order.itemLink
  end
  if type(order.name) == "string" and order.name ~= "" then
    return order.name
  end

  return nil
end

function addon.personal.BuildPersonalOrderLogLines(order)
  if not order then return nil end

  local itemName = getOrderItemName(order) or "Unknown Item"
  local senderName = addon.personal.GetSenderNameFromOrder(order) or "Unknown"

  local lines = {}
  table.insert(lines, string.format("%s: %s", itemName, senderName))

  local requiredEntries, optionalEntries = collectReagentEntries(order)
  local meta = addon.personal.FetchOrderMeta(order)
  if meta then
      if (#requiredEntries == 0) and type(meta.logRequired) == "table" then
        requiredEntries = copyReagentEntryList(meta.logRequired)
      end
      if (#optionalEntries == 0) and type(meta.logOptional) == "table" then
        optionalEntries = copyReagentEntryList(meta.logOptional)
      end
  end

  local providedStrings, missingRequired = buildReagentDisplayStrings(requiredEntries)
  if #providedStrings > 0 then
    table.insert(lines, "Reagents: " .. table.concat(providedStrings, ", "))
  else
    table.insert(lines, "Reagents: (none provided)")
  end

  local optionalStrings, missingOptional = buildReagentDisplayStrings(optionalEntries)
  if #optionalStrings > 0 then
    table.insert(lines, "Optional Reagents: " .. table.concat(optionalStrings, ", "))
  end

  local missingItems = {}
  for itemID in pairs(missingRequired) do missingItems[itemID] = true end
  for itemID in pairs(missingOptional) do missingItems[itemID] = true end
  if next(missingItems) then
    addon.personal.QueuePersonalLogRetry(order, missingItems)
    return nil
  end

  return lines
end

function addon.personal.MaybeLogPersonalOrder(order)
  if not order then return end

  local cacheKey = addon.personal.GetOrderMetaKey(order)

  if cacheKey and addon._porcLoggedPersonalOrders[cacheKey] then return end

  local frame = DEFAULT_CHAT_FRAME
  if not frame or type(frame.AddMessage) ~= "function" then return end

  local lines = addon.personal.BuildPersonalOrderLogLines(order)
  if not lines or #lines == 0 then return end

  if cacheKey then
    addon._porcLoggedPersonalOrders[cacheKey] = true
  end

  for _, line in ipairs(lines) do
    if line and line ~= "" then
      frame:AddMessage(line)
    end
  end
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
  local metaObj = addon.personal.FetchOrderMeta(order)
  local obj   = metaObj or order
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
  local metaObj = addon.personal.FetchOrderMeta(order)
  local obj   = metaObj or order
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
  if not order then return false end
  local meta = addon.personal.FetchOrderMeta(order)
  if not meta then return false end
  local missing = addon.personal.ComputePersonalMissingHQ(meta)
  return type(missing) == "table" and #missing == 0
end

-- HQ bazlı: yalnızca X adet Acuity eksik mi? (varsayılan 20)
function addon.personal.IsOnlyAcuityMissing_HQ(order, acuityQty)
  if not order then return false end
  local desired = tonumber(acuityQty) or 20
  local meta = addon.personal.FetchOrderMeta(order)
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
