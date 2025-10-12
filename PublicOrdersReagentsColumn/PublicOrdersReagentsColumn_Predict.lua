local addonName, addon = ...
addon = addon or {}

local PERSONAL_ORDER_TYPE = Enum.CraftingOrderType and Enum.CraftingOrderType.Personal
local ALL_REAGENTS_STATE = Enum.CraftingOrderReagentsType and Enum.CraftingOrderReagentsType.All

local printedReagentStateByOrderID = {}

local function safeGetItemDisplay(itemID, fallbackLink)
    if not itemID then
        if fallbackLink and fallbackLink ~= "" then
            return fallbackLink
        end
        return PROFESSIONS_ORDER_FULFILL_HEADER_CRAFT or PROFESSIONS_ORDER_CRAFTING_NAME or "Unknown"
    end

    local name = GetItemInfo(itemID)
    if name and name ~= "" then
        return name
    end

    local link = select(2, GetItemInfo(itemID)) or fallbackLink
    if link and link ~= "" then
        return link
    end

    if C_Item and C_Item.GetItemNameByID then
        local ok, itemName = pcall(C_Item.GetItemNameByID, itemID)
        if ok and itemName and itemName ~= "" then
            return itemName
        end
    end

    return string.format("item:%s", tostring(itemID))
end

local function extractNumber(...)
    for i = 1, select("#", ...) do
        local value = select(i, ...)
        if type(value) == "number" then
            return value
        end
    end
    for i = 1, select("#", ...) do
        local value = select(i, ...)
        local asNumber = tonumber(value)
        if asNumber then
            return asNumber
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
        local reagent = reagentInfo and (reagentInfo.reagent or reagentInfo.item or reagentInfo)
        if type(reagent) == "table" then
            local itemID = reagent.itemID or reagentInfo.itemID or reagentInfo.reagentID
            local quantity = extractNumber(
                reagent.quantity,
                reagent.amount,
                reagent.count,
                reagentInfo.quantity,
                reagentInfo.quantityRequired,
                reagentInfo.amount,
                reagentInfo.reagent and reagentInfo.reagent.quantity
            ) or 0
            local dataSlotIndex = extractNumber(
                reagent.dataSlotIndex,
                reagent.dataSlot,
                reagent.slot,
                reagentInfo.dataSlotIndex,
                reagentInfo.slot,
                reagentInfo.reagent and reagentInfo.reagent.dataSlotIndex
            )

            if itemID and quantity > 0 then
                table.insert(craftingReagents, {
                    itemID = itemID,
                    quantity = quantity,
                    dataSlotIndex = dataSlotIndex,
                })
            end
        end
    end

    return craftingReagents
end

local function getReagentQualityText(itemID, fallbackLink)
    if not itemID then
        return nil
    end
    local ok, qualityRank = pcall(C_TradeSkillUI.GetItemReagentQualityByItemInfo, fallbackLink or itemID)
    if ok and type(qualityRank) == "number" and qualityRank > 0 then
        return qualityRank
    end
    return nil
end

local function buildReagentLists(order)
    local required, optional = {}, {}
    if not order or type(order.reagents) ~= "table" then
        return required, optional
    end

    for _, reagentInfo in ipairs(order.reagents) do
        local reagent = reagentInfo and (reagentInfo.reagent or reagentInfo.item or reagentInfo)
        if type(reagent) == "table" then
            local itemID = reagent.itemID or reagentInfo.itemID or reagentInfo.reagentID
            local quantity = extractNumber(
                reagent.quantity,
                reagent.amount,
                reagent.count,
                reagentInfo.quantity,
                reagentInfo.quantityRequired,
                reagentInfo.amount,
                reagentInfo.reagent and reagentInfo.reagent.quantity
            ) or 0
            if itemID and quantity > 0 then
                local itemName, itemLink = GetItemInfo(itemID)
                local displayName = itemName or itemLink or safeGetItemDisplay(itemID, reagentInfo.itemLink)
                local qualityRank = getReagentQualityText(itemID, itemLink or reagentInfo.itemLink)
                if qualityRank and qualityRank > 0 then
                    displayName = string.format("R%d %s", qualityRank, displayName)
                end

                local entry = string.format("%d x %s", quantity, displayName)
                if reagentInfo.isBasicReagent == false then
                    table.insert(optional, entry)
                else
                    table.insert(required, entry)
                end
            end
        end
    end

    return required, optional
end

local function getCustomerName(order)
    if not order then
        return UNKNOWN or "Unknown"
    end
    return order.customerName or order.playerName or order.name or order.customer or UNKNOWN or "Unknown"
end

local function tryPrintOrder(order)
    if not order or order.orderType ~= PERSONAL_ORDER_TYPE then
        return
    end

    if not ALL_REAGENTS_STATE or order.reagentState ~= ALL_REAGENTS_STATE then
        return
    end

    if not (C_TradeSkillUI and C_TradeSkillUI.GetCraftingOperationInfoForOrder) then
        return
    end

    local craftingReagents = buildCraftingReagents(order)
    if not craftingReagents or #craftingReagents == 0 then
        return
    end
    local info = C_TradeSkillUI.GetCraftingOperationInfoForOrder(order.spellID, craftingReagents, order.orderID)
    if not info then
        return
    end

    local totalSkill = (info.baseSkill or 0) + (info.bonusSkill or 0)
    local totalDifficulty = (info.baseDifficulty or 0) + (info.bonusDifficulty or 0)
    local predictedQuality = info.craftingQuality or "?"

    local itemDisplay = safeGetItemDisplay(order.itemID, order.itemLink)
    local customerName = getCustomerName(order)

    local requiredReagents, optionalReagents = buildReagentLists(order)

    local requiredText = (#requiredReagents > 0) and table.concat(requiredReagents, ", ") or "None"
    print(string.format("%s: %s - Skill %s - Dif %s - Rank %s", itemDisplay, customerName, totalSkill, totalDifficulty, predictedQuality))
    print(string.format("Reagents: %s", requiredText))
    if #optionalReagents > 0 then
        print(string.format("Optional reagents: %s", table.concat(optionalReagents, ", ")))
    end
end

local function processOrders()
    local orders = C_CraftingOrders and C_CraftingOrders.GetCrafterOrders and C_CraftingOrders.GetCrafterOrders()
    if type(orders) ~= "table" then
        return
    end

    for _, order in ipairs(orders) do
        local orderID = order and order.orderID
        if orderID then
            local state = order.reagentState
            local previousState = printedReagentStateByOrderID[orderID]
            if state == ALL_REAGENTS_STATE and previousState ~= ALL_REAGENTS_STATE then
                tryPrintOrder(order)
            end
            printedReagentStateByOrderID[orderID] = state
        end
    end
end

local function onEvent(_, event, ...)
    if event == "CRAFTINGORDERS_UPDATE_ORDER_COUNT" then
        local orderType = ...
        if orderType ~= PERSONAL_ORDER_TYPE then
            return
        end
    end
    processOrders()
end

local frame = CreateFrame("Frame")
frame:RegisterEvent("CRAFTINGORDERS_UPDATE_ORDER_COUNT")
frame:RegisterEvent("CRAFTINGORDERS_SHOW_CRAFTER")
frame:SetScript("OnEvent", onEvent)
