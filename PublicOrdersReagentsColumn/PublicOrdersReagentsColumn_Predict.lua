local addonName, addon = ...
addon = addon or {}
addon.prediction = addon.prediction or {}

local EnumCraftingOrderType = Enum and Enum.CraftingOrderType
local EnumReagentState = Enum and Enum.CraftingOrderReagentsType

local PERSONAL_ORDER_TYPE = EnumCraftingOrderType and EnumCraftingOrderType.Personal or 1
local ALL_REAGENTS_STATE = EnumReagentState and EnumReagentState.All or 2

local eventFrame = CreateFrame("Frame")

local function tryGetReagentQuality(itemLink, itemID)
  if not C_TradeSkillUI or not C_TradeSkillUI.GetItemReagentQualityByItemInfo then
    return nil
  end

  if itemLink then
    local ok, quality = pcall(C_TradeSkillUI.GetItemReagentQualityByItemInfo, itemLink)
    if ok and type(quality) == "number" then
      return quality
    end
  end

  if itemID then
    local ok, quality = pcall(C_TradeSkillUI.GetItemReagentQualityByItemInfo, itemID)
    if ok and type(quality) == "number" then
      return quality
    end
  end

  return nil
end

local function buildCraftingReagents(order)
  local craftingReagents = {}
  if not order or type(order.reagents) ~= "table" then
    return craftingReagents
  end

  for _, reagentInfo in ipairs(order.reagents) do
    local reagent = reagentInfo and reagentInfo.reagent
    if reagent and reagent.itemID then
      local quantity = tonumber(reagent.quantity or reagentInfo.quantity) or 0
      local dataSlotIndex = reagentInfo.dataSlotIndex or reagent.dataSlotIndex or reagentInfo.slotIndex
      local quality = reagent.qualityID or reagent.quality or reagent.reagentQuality

      local entry = {
        itemID = reagent.itemID,
        quantity = quantity,
        dataSlotIndex = dataSlotIndex,
        reagentQuality = quality,
      }

      if reagentInfo.slotIndex or reagent.slotIndex then
        entry.slotIndex = reagentInfo.slotIndex or reagent.slotIndex
      end
      if reagentInfo.craftingReagentIndex or reagent.craftingReagentIndex then
        entry.craftingReagentIndex = reagentInfo.craftingReagentIndex or reagent.craftingReagentIndex
      end

      table.insert(craftingReagents, entry)
    end
  end

  return craftingReagents
end

local function formatReagentEntry(reagentInfo)
  local reagent = reagentInfo and reagentInfo.reagent
  if not reagent then
    return nil
  end

  local itemID = reagent.itemID or reagentInfo.itemID
  local itemLink = reagent.itemLink or reagentInfo.itemLink
  local name, link = GetItemInfo(itemID or itemLink)

  if not name and itemID and C_Item and C_Item.RequestLoadItemDataByID then
    C_Item.RequestLoadItemDataByID(itemID)
  end

  local displayName = name or link or itemLink or reagentInfo.itemName or reagent.itemName
  if not displayName and itemID then
    displayName = string.format("item:%s", itemID)
  end
  if not displayName then
    displayName = "Unknown item"
  end

  local quantity = tonumber(reagent.quantity or reagentInfo.quantity) or 0
  local quality = tryGetReagentQuality(link or itemLink, itemID)

  local qualityPrefix = ""
  if quality and quality > 0 then
    qualityPrefix = string.format("R%d ", quality)
  end

  return string.format("%d x %s%s", quantity, qualityPrefix, displayName)
end

local function collectReagentStrings(order)
  local required, optional = {}, {}
  if not order or type(order.reagents) ~= "table" then
    return required, optional
  end

  for _, reagentInfo in ipairs(order.reagents) do
    local text = formatReagentEntry(reagentInfo)
    if text then
      if reagentInfo.isBasicReagent then
        table.insert(required, text)
      else
        table.insert(optional, text)
      end
    end
  end

  return required, optional
end

local function printPrediction(order)
  if not order or not order.spellID or not order.orderID then
    return
  end
  if not C_TradeSkillUI or not C_TradeSkillUI.GetCraftingOperationInfoForOrder then
    return
  end

  local craftingReagents = buildCraftingReagents(order)
  local ok, info = pcall(C_TradeSkillUI.GetCraftingOperationInfoForOrder, order.spellID, craftingReagents, order.orderID)
  if not ok or not info then
    return
  end

  local totalSkill = (info.baseSkill or 0) + (info.bonusSkill or 0)
  local totalDifficulty = (info.baseDifficulty or 0) + (info.bonusDifficulty or 0)
  local predictedQuality = info.craftingQuality or "?"

  local itemID = order.itemID or order.outputItemID
  local itemName, itemLink = GetItemInfo(itemID or order.itemLink)
  if not itemName and itemID and C_Item and C_Item.RequestLoadItemDataByID then
    C_Item.RequestLoadItemDataByID(itemID)
  end

  local displayName = itemName or itemLink or order.itemLink
  if not displayName and itemID then
    displayName = string.format("item:%s", itemID)
  end
  if not displayName then
    displayName = "Unknown item"
  end

  local customerName = order.customerName or order.playerName or "Unknown customer"

  local required, optional = collectReagentStrings(order)

  print(string.format("%s: %s - Skill %s - Dif %s - Rank %s", displayName, customerName, totalSkill, totalDifficulty, predictedQuality))
  if #required > 0 then
    print("Reagents: " .. table.concat(required, ", "))
  else
    print("Reagents: none")
  end
  if #optional > 0 then
    print("Optional reagents: " .. table.concat(optional, ", "))
  end
end

local function isPersonalOrder(order)
  if not order then
    return false
  end
  if PERSONAL_ORDER_TYPE and order.orderType == PERSONAL_ORDER_TYPE then
    return true
  end
  if type(order.orderType) == "number" and order.orderType == 1 then
    return true
  end
  if type(order.orderType) == "string" then
    return string.lower(order.orderType) == "personal"
  end
  return false
end

local function hasAllReagents(order)
  if not order then
    return false
  end
  if EnumReagentState then
    return order.reagentState == EnumReagentState.All
  end
  if order.reagentState == nil then
    return false
  end
  if type(order.reagentState) == "number" then
    return order.reagentState == ALL_REAGENTS_STATE
  end
  if type(order.reagentState) == "string" then
    return string.lower(order.reagentState) == "all"
  end
  return false
end

local function handleOrders(event, orderType)
  if event == "CRAFTINGORDERS_UPDATE_ORDER_COUNT" then
    if EnumCraftingOrderType and orderType ~= EnumCraftingOrderType.Personal then
      return
    end
  end

  if not C_CraftingOrders or not C_CraftingOrders.GetCrafterOrders then
    return
  end

  local orders = C_CraftingOrders.GetCrafterOrders()
  if type(orders) ~= "table" then
    return
  end

  for _, order in ipairs(orders) do
    if isPersonalOrder(order) and hasAllReagents(order) then
      printPrediction(order)
    end
  end
end

eventFrame:SetScript("OnEvent", handleOrders)
eventFrame:RegisterEvent("CRAFTINGORDERS_SHOW_CRAFTER")
eventFrame:RegisterEvent("CRAFTINGORDERS_UPDATE_ORDER_COUNT")
