-- PersonalOrders.lua
-- Extracted personal-order helpers split from PublicOrdersReagentsColumn.lua
-- This module owns: sender/faction detection, whisper-based faction resolution,
-- personal-tab reagent checks (Spark/Heraldry/Only-Acuity-Missing), and commission helpers.

local addonName, addon = ...
addon.personal = addon.personal or {}

addon._porcLoggedPersonalOrders = addon._porcLoggedPersonalOrders or {}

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
  }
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

local function getOrderKey(order)
  if not order then return nil end
  return order.orderID or order.craftingOrderID or order.orderId or tostring(order)
end

local function ensureItemData(itemID)
  if not itemID then return end
  if C_Item and C_Item.RequestLoadItemDataByID then
    pcall(C_Item.RequestLoadItemDataByID, itemID)
  end
end

local function extractQuantity(reagent)
  local qty = reagent and (reagent.quantity
    or (reagent.reagent and reagent.reagent.quantity)
    or (reagent.item and reagent.item.quantity)
    or reagent.quantityRequired
    or reagent.amount
    or reagent.required)
  qty = tonumber(qty)
  if qty and qty > 0 then return qty end
  return nil
end

local function extractItemID(reagent)
  if not reagent then return nil end
  return reagent.itemID
    or (reagent.item and reagent.item.itemID)
    or (reagent.reagent and reagent.reagent.itemID)
    or reagent.reagentID
end

local function extractName(reagent, itemID)
  if not reagent then return nil end
  local name = reagent.itemName
    or (reagent.reagent and reagent.reagent.itemName)
    or (reagent.item and reagent.item.itemName)
    or (reagent.name)
  if name and name ~= "" then return name end
  if reagent.itemLink then
    local linkName = GetItemInfo(reagent.itemLink)
    if linkName and linkName ~= "" then return linkName end
  end
  if reagent.reagent and reagent.reagent.itemLink then
    local linkName = GetItemInfo(reagent.reagent.itemLink)
    if linkName and linkName ~= "" then return linkName end
  end
  if reagent.item and reagent.item.itemLink then
    local linkName = GetItemInfo(reagent.item.itemLink)
    if linkName and linkName ~= "" then return linkName end
  end
  if itemID then
    local fallback = addon.personal.GetItemNameSafe(itemID)
    if fallback and fallback ~= "" then return fallback end
  end
  return nil
end

local function formatReagentEntry(reagent)
  local itemID = extractItemID(reagent)
  local qty = extractQuantity(reagent)
  if itemID then ensureItemData(itemID) end
  local name = extractName(reagent, itemID)
  if not name or name == "" then
    if itemID then
      name = string.format("Item %d", itemID)
    else
      name = "Unknown"
    end
  end
  if qty and qty > 0 then
    return string.format("%dx %s", qty, name)
  end
  return name
end

local function formatReagentList(list)
  if type(list) ~= "table" then return nil end
  local entries = {}
  local usedIndexed = false
  for _, reagent in ipairs(list) do
    usedIndexed = true
    local text = formatReagentEntry(reagent)
    if text and text ~= "" then
      table.insert(entries, text)
    end
  end
  if not usedIndexed then
    for _, reagent in pairs(list) do
      local text = formatReagentEntry(reagent)
      if text and text ~= "" then
        table.insert(entries, text)
      end
    end
  end
  if #entries == 0 then return nil end
  return table.concat(entries, ", ")
end

local function collectOptionalReagents(order)
  local out = {}
  local function push(list)
    if type(list) ~= "table" then return end
    local usedIndexed = false
    for _, entry in ipairs(list) do
      usedIndexed = true
      table.insert(out, entry)
    end
    if not usedIndexed then
      for _, entry in pairs(list) do
        table.insert(out, entry)
      end
    end
  end
  if not order then return out end
  push(order.optionalReagents)
  push(order.finishingReagents)
  push(order.modifiers)
  push(order.salvagedReagents)
  return out
end

local function resolveOrderItemName(order)
  if not order then return nil end
  local name = order.itemName or order.craftingReagentName
  if name and name ~= "" then return name end
  if order.itemID then
    ensureItemData(order.itemID)
    local byID = addon.personal.GetItemNameSafe(order.itemID)
    if byID and byID ~= "" then return byID end
  end
  if order.spellID then
    local ok, recipeInfo = pcall(C_TradeSkillUI.GetRecipeInfo, order.spellID)
    if ok and recipeInfo and recipeInfo.name and recipeInfo.name ~= "" then
      return recipeInfo.name
    end
  end
  return nil
end

local function chatPrint(msg)
  if not msg or msg == "" then return end
  if DEFAULT_CHAT_FRAME and DEFAULT_CHAT_FRAME.AddMessage then
    DEFAULT_CHAT_FRAME:AddMessage(msg)
  else
    print(msg)
  end
end

function addon.personal.MaybeLogPersonalOrder(order)
  if not order then return end
  local key = getOrderKey(order)
  if key and addon._porcLoggedPersonalOrders[key] then return end

  local sender = addon.personal.GetSenderNameFromOrder(order) or "Unknown"
  local itemName = resolveOrderItemName(order) or "Unknown Item"

  local reagentsText = formatReagentList(order.reagents) or formatReagentList(order.requiredReagents)
  local optionalList = collectOptionalReagents(order)
  local optionalText = formatReagentList(optionalList)

  chatPrint(string.format("%s: %s", itemName, sender))
  if reagentsText then
    chatPrint(string.format("Reagents: %s", reagentsText))
  else
    chatPrint("Reagents: -")
  end
  if optionalText and optionalText ~= "" then
    chatPrint(string.format("Optional Reagents: %s", optionalText))
  else
    chatPrint("Optional Reagents: -")
  end

  if key then
    addon._porcLoggedPersonalOrders[key] = true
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
