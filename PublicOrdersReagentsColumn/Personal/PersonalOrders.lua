--[[
Changes (2025-02-14):
- Separate required vs optional reagents when logging personal orders.
- Preserve optional reagents for recraft orders via cached metadata.
- Include reagent quality (if known) in logged reagent strings.
- Improve reagent name resolution fallbacks for itemID-only cases.

Manual tests to run:
- Accept a first-craft personal order containing optional reagents and verify chat log shows "Optional Reagents" line with correct qualities.
- Accept a recraft personal order without changing optional reagents and verify the chat log still lists the optional reagents.
- Verify reagents with unloaded item data resolve their names after item data loads (e.g., shift-click reagent links).
]]
-- PersonalOrders.lua
-- Extracted personal-order helpers split from PublicOrdersReagentsColumn.lua
-- This module owns: sender/faction detection, whisper-based faction resolution,
-- personal-tab reagent checks (Spark/Heraldry/Only-Acuity-Missing), and commission helpers.

local addonName, addon = ...
addon.personal = addon.personal or {}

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

local function deepCopyMatching(list, predicate)
  local out = {}
  if type(list) ~= "table" then return out end
  for _, r in ipairs(list) do
    if predicate == nil or predicate(r) then
      local copy = {}
      for k, v in pairs(r) do copy[k] = v end
      table.insert(out, copy)
    end
  end
  return out
end

function addon.personal.RecordOrderMeta(order)
  if not order or not order.orderID then return end
  addon._porcOrderMetaByID[order.orderID] = {
    sender    = addon.personal.GetSenderNameFromOrder(order),
    faction   = addon.personal.GetFactionSmart(order),
    guid      = addon.personal.GetOrderCustomerGUID(order),
    orderType = order.orderType,
    spellID   = order.spellID,
    isRecraft = order.isRecraft,
    provided  = addon.personal.CopyProvidedReagents(order.reagents),
    optionalFromRequired = addon.personal.CopyProvidedReagents(deepCopyMatching(order.reagents, function(r)
      local meta = addon.personal.BuildReagentMeta and addon.personal.BuildReagentMeta(r)
      if meta and addon.personal.ReagentIsRequired then
        return not addon.personal.ReagentIsRequired(meta)
      end
      return false
    end)),
    optional  = addon.personal.CopyProvidedReagents(order.optionalReagents),
    finishing = addon.personal.CopyProvidedReagents(order.finishingReagents),
    modifiers = addon.personal.CopyProvidedReagents(order.modifiers),
    salvaged  = addon.personal.CopyProvidedReagents(order.salvagedReagents),
  }
end

function addon.personal.GetItemNameSafe(itemID)
  local name
  if C_Item and C_Item.GetItemNameByID then
    local ok, n = pcall(C_Item.GetItemNameByID, itemID)
    if ok then name = n end
  end
  if name and name ~= "" then return name end
  if itemID and C_Item and C_Item.RequestLoadItemDataByID then
    pcall(C_Item.RequestLoadItemDataByID, itemID)
  end
  if itemID then
    local n2 = GetItemInfo and GetItemInfo(itemID)
    if n2 and n2 ~= "" then return n2 end
  end
  return nil
end

addon._porcLoggedPersonalOrders = addon._porcLoggedPersonalOrders or {}

local CRAFTING_REAGENT_TYPE = Enum and Enum.CraftingReagentType or {}
local CRAFTING_REAGENT_TYPE_BASIC = CRAFTING_REAGENT_TYPE.Basic
local CRAFTING_REAGENT_TYPE_OPTIONAL = CRAFTING_REAGENT_TYPE.Optional
local CRAFTING_REAGENT_TYPE_FINISHING = CRAFTING_REAGENT_TYPE.Finishing

local function coerceNumber(n)
  if type(n) == "number" then return n end
  if type(n) == "string" then
    local tn = tonumber(n)
    if tn then return tn end
  end
  return nil
end

local function extractQuantity(reagent)
  local quantity = reagent.quantity
                  or (reagent.item and reagent.item.quantity)
                  or (reagent.reagent and reagent.reagent.quantity)
                  or reagent.quantityRequired
                  or reagent.amount
  quantity = coerceNumber(quantity) or 0
  if quantity < 0 then quantity = 0 end
  return quantity
end

local function detectReagentType(reagent)
  return reagent.reagentType
      or reagent.craftingReagentType
      or (reagent.item and (reagent.item.reagentType or reagent.item.craftingReagentType))
      or (reagent.reagent and (reagent.reagent.reagentType or reagent.reagent.craftingReagentType))
      or reagent.type
      or (reagent.slotInfo and reagent.slotInfo.slotType)
end

local function detectReagentQuality(reagent)
  local quality = reagent.quality
                or reagent.rank
                or reagent.qualityID
                or reagent.qualityTier
                or reagent.itemQuality
                or reagent.itemQualityID
                or (reagent.item and (reagent.item.quality or reagent.item.rank or reagent.item.itemQuality or reagent.item.itemQualityID))
                or (reagent.reagent and (reagent.reagent.quality or reagent.reagent.rank or reagent.reagent.itemQuality or reagent.reagent.itemQualityID))
                or (reagent.slotInfo and reagent.slotInfo.quality)
  return coerceNumber(quality)
end

local function detectReagentRequired(reagent)
  local required = reagent.required
                or reagent.isRequired
                or (reagent.reagent and (reagent.reagent.required or reagent.reagent.isRequired))
                or (reagent.slotInfo and reagent.slotInfo.required)
  if required ~= nil then
    return not not required
  end
  local optional = reagent.optional
                or reagent.isOptional
                or (reagent.reagent and (reagent.reagent.optional or reagent.reagent.isOptional))
                or (reagent.slotInfo and reagent.slotInfo.optional)
  if optional ~= nil then
    return not optional
  end
  return nil
end

function addon.personal.BuildReagentMeta(reagent)
  if type(reagent) ~= "table" then return nil end

  local itemID = reagent.itemID
                  or (reagent.item and reagent.item.itemID)
                  or (reagent.reagent and reagent.reagent.itemID)
                  or reagent.reagentID
                  or reagent.id
  local quantity = extractQuantity(reagent)
  local quality = detectReagentQuality(reagent)
  local slotType = detectReagentType(reagent)
  local required = detectReagentRequired(reagent)

  local name = reagent.itemName
               or (reagent.item and reagent.item.itemName)
               or (reagent.reagent and reagent.reagent.itemName)
               or reagent.name
               or reagent.text
  if (not name or name == "") and itemID then
    name = addon.personal.GetItemNameSafe(itemID)
  end

  return {
    itemID   = itemID,
    name     = name,
    quantity = quantity,
    quality  = quality,
    slotType = slotType,
    required = required,
    raw      = reagent,
  }
end

function addon.personal.ReagentIsRequired(meta)
  if not meta then return true end
  if meta.slotType == CRAFTING_REAGENT_TYPE_OPTIONAL or meta.slotType == CRAFTING_REAGENT_TYPE_FINISHING then
    return false
  end
  if meta.slotType ~= nil then
    if CRAFTING_REAGENT_TYPE_BASIC ~= nil then
      return meta.slotType == CRAFTING_REAGENT_TYPE_BASIC
    end
  end
  if meta.required ~= nil then
    return meta.required
  end
  return true
end

local function reagentKey(meta, includeQuality)
  local base = meta.itemID or meta.name or tostring(meta.raw)
  if includeQuality and meta.quality and meta.quality > 0 then
    return string.format("%s#Q%d", tostring(base), meta.quality)
  end
  return base
end

local function ensureAggregate(state)
  if state then return state end
  return { aggregate = {}, order = {} }
end

local function addReagentsToAggregate(list, opts, state)
  state = ensureAggregate(state)
  if type(list) ~= "table" then return state end

  for _, reagent in ipairs(list) do
    local meta = addon.personal.BuildReagentMeta(reagent)
    if meta and (meta.itemID or (meta.name and meta.name ~= "")) then
      local include = true
      if opts and type(opts.filter) == "function" then
        include = opts.filter(meta)
      end
      if include then
        local key = reagentKey(meta, not (opts and opts.includeQualityKey == false))
        local entry = state.aggregate[key]
        local skipQuantity = false
        if not entry then
          entry = {
            qty = 0,
            hasQuantity = false,
            name = meta.name,
            itemID = meta.itemID,
            quality = meta.quality,
          }
          state.aggregate[key] = entry
          table.insert(state.order, key)
        else
          if meta.name and meta.name ~= "" and (not entry.name or entry.name == "") then
            entry.name = meta.name
          end
          if entry.itemID == nil then entry.itemID = meta.itemID end
          if entry.quality == nil then entry.quality = meta.quality end
          if opts and opts.onlyIfMissing then
            skipQuantity = true
          end
        end
        if meta.quantity and meta.quantity > 0 and not skipQuantity then
          entry.qty = entry.qty + meta.quantity
          entry.hasQuantity = true
        end
      end
    end
  end

  return state
end

local function finalizeAggregate(state)
  local strings = {}
  if not state or not state.order then return strings end

  for _, key in ipairs(state.order) do
    local entry = state.aggregate[key]
    local displayName = entry and entry.name
    if (not displayName or displayName == "") and entry and entry.itemID and type(entry.itemID) == "number" then
      displayName = addon.personal.GetItemNameSafe(entry.itemID)
    end
    if not displayName or displayName == "" then
      displayName = tostring(entry.itemID or key)
    end

    local suffix = ""
    if entry and entry.quality and entry.quality > 0 then
      suffix = string.format(" (Q%d)", entry.quality)
    end

    if entry and entry.hasQuantity and entry.qty > 0 then
      table.insert(strings, string.format("%dx %s%s", entry.qty, displayName, suffix))
    else
      table.insert(strings, string.format("%s%s", displayName, suffix))
    end
  end

  return strings
end

local function buildReagentStringList(list, opts)
  local state = addReagentsToAggregate(list, opts)
  return finalizeAggregate(state)
end

local function buildReagentStringListInto(state, list, opts)
  state = addReagentsToAggregate(list, opts, state)
  return state
end

local function collectOptionalReagents(order)
  local optionalState = ensureAggregate()
  if not order then return finalizeAggregate(optionalState) end

  local optionalFilter = function(meta)
    return not addon.personal.ReagentIsRequired(meta)
  end

  optionalState = buildReagentStringListInto(optionalState, order.reagents, { filter = optionalFilter })
  optionalState = buildReagentStringListInto(optionalState, order.optionalReagents, {})
  optionalState = buildReagentStringListInto(optionalState, order.finishingReagents, {})
  optionalState = buildReagentStringListInto(optionalState, order.modifiers, {})
  optionalState = buildReagentStringListInto(optionalState, order.salvagedReagents, {})

  if order.orderID then
    local meta = addon._porcOrderMetaByID and addon._porcOrderMetaByID[order.orderID]
    if meta then
      local missingOpts = { onlyIfMissing = true }
      optionalState = buildReagentStringListInto(optionalState, meta.optionalFromRequired, missingOpts)
      optionalState = buildReagentStringListInto(optionalState, meta.optional, missingOpts)
      optionalState = buildReagentStringListInto(optionalState, meta.finishing, missingOpts)
      optionalState = buildReagentStringListInto(optionalState, meta.modifiers, missingOpts)
      optionalState = buildReagentStringListInto(optionalState, meta.salvaged, missingOpts)
    end
  end

  return finalizeAggregate(optionalState)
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

  local providedState = ensureAggregate()
  providedState = buildReagentStringListInto(providedState, order.reagents, { filter = addon.personal.ReagentIsRequired })
  providedState = buildReagentStringListInto(providedState, order.requiredReagents, {})
  local providedStrings = finalizeAggregate(providedState)
  if #providedStrings > 0 then
    table.insert(lines, "Reagents: " .. table.concat(providedStrings, ", "))
  else
    table.insert(lines, "Reagents: (none provided)")
  end

  local optionalStrings = collectOptionalReagents(order)
  if #optionalStrings > 0 then
    table.insert(lines, "Optional Reagents: " .. table.concat(optionalStrings, ", "))
  end

  return lines
end

function addon.personal.MaybeLogPersonalOrder(order)
  if not order then return end

  local cacheKey = order.orderID or order.orderId or order.id
  if not cacheKey then
    local senderName = addon.personal.GetSenderNameFromOrder(order) or "Unknown"
    local spellKey = order.spellID or order.recipeID or order.skillLineAbilityID or order.outputItemID or order.itemID or 0
    local timeKey = order.creationTime or order.expirationTime or order.expiration or order.timeRemaining or 0
    cacheKey = string.format("anon:%s:%s:%s", tostring(senderName), tostring(spellKey), tostring(timeKey))
  end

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
