local addonName, addon = ...

local PERSONAL_ORDER_TYPE = Enum and Enum.CraftingOrderType and Enum.CraftingOrderType.Personal
local ALL_REAGENTS_STATE = Enum and Enum.CraftingOrderReagentsType and Enum.CraftingOrderReagentsType.All

local printedOrderIDs = {}

local function resetPrintedOrders()
    if table and table.wipe then
        table.wipe(printedOrderIDs)
    else
        for k in pairs(printedOrderIDs) do
            printedOrderIDs[k] = nil
        end
    end
end

local function getReagentItemID(reagentInfo)
    if not reagentInfo then
        return nil
    end

    if type(reagentInfo.itemID) == "number" then
        return reagentInfo.itemID
    end
    if type(reagentInfo.reagentID) == "number" then
        return reagentInfo.reagentID
    end

    local reagent = reagentInfo.reagent
    if type(reagent) == "table" then
        return reagent.itemID or reagent.itemId or reagent.reagentID or reagent.reagentId
    end

    return nil
end

local function getReagentQuantity(reagentInfo)
    if not reagentInfo then
        return 0
    end

    if type(reagentInfo.quantity) == "number" then
        return reagentInfo.quantity
    end

    local reagent = reagentInfo.reagent
    if type(reagent) == "table" then
        return reagent.quantity or reagent.amount or reagent.requiredQuantity or reagent.q
    end

    return 0
end

local function copyCraftingReagent(source)
    local target = {}
    if type(source) ~= "table" then
        return target
    end

    for k, v in pairs(source) do
        target[k] = v
    end

    return target
end

local function buildCraftingReagents(order)
    local craftingReagents = {}

    if type(order) ~= "table" then
        return craftingReagents
    end

    if type(order.reagents) ~= "table" then
        return craftingReagents
    end

    for _, reagentInfo in ipairs(order.reagents) do
        local reagent = reagentInfo and reagentInfo.reagent
        if type(reagent) == "table" then
            local cloned = copyCraftingReagent(reagent)
            if (tonumber(cloned.quantity) or 0) <= 0 then
                cloned.quantity = getReagentQuantity(reagentInfo)
            end
            table.insert(craftingReagents, cloned)
        end
    end

    return craftingReagents
end

local function getItemLabel(itemID, itemLink)
    if itemLink and itemLink ~= "" then
        return itemLink
    end

    local name = GetItemInfo(itemID or 0)
    if name and name ~= "" then
        return name
    end

    if itemID then
        return string.format("item:%d", itemID)
    end

    return "Unknown item"
end

local function buildReagentStrings(order)
    local required, optional = {}, {}

    if type(order.reagents) ~= "table" then
        return required, optional
    end

    for _, reagentInfo in ipairs(order.reagents) do
        local reagent = reagentInfo and reagentInfo.reagent
        if type(reagent) == "table" then
            local itemID = getReagentItemID(reagentInfo)
            local quantity = getReagentQuantity(reagentInfo)

            local displayName = getItemLabel(itemID, reagent and reagent.itemLink)

            if itemID and C_TradeSkillUI and C_TradeSkillUI.GetItemReagentQualityByItemInfo then
                local quality = C_TradeSkillUI.GetItemReagentQualityByItemInfo(itemID) or (reagent and reagent.itemLink and C_TradeSkillUI.GetItemReagentQualityByItemInfo(reagent.itemLink))
                if type(quality) == "number" and quality > 0 then
                    displayName = string.format("R%d %s", quality, displayName)
                end
            end

            local entry = string.format("%d x %s", quantity or 0, displayName)

            if reagentInfo.isBasicReagent then
                table.insert(required, entry)
            else
                table.insert(optional, entry)
            end
        end
    end

    return required, optional
end

local function predictAndPrint(order)
    if not order or not order.orderID then
        return
    end

    if printedOrderIDs[order.orderID] then
        return
    end

    local craftingReagents = buildCraftingReagents(order)
    local opInfo
    if C_TradeSkillUI and C_TradeSkillUI.GetCraftingOperationInfoForOrder then
        local ok, info = pcall(C_TradeSkillUI.GetCraftingOperationInfoForOrder, order.spellID, craftingReagents, order.orderID)
        if ok then
            opInfo = info
        end
    end

    if type(opInfo) ~= "table" then
        return
    end

    local baseSkill = tonumber(opInfo.baseSkill) or 0
    local bonusSkill = tonumber(opInfo.bonusSkill) or 0
    local baseDifficulty = tonumber(opInfo.baseDifficulty) or 0
    local bonusDifficulty = tonumber(opInfo.bonusDifficulty) or 0
    local totalSkill = baseSkill + bonusSkill
    local totalDifficulty = baseDifficulty + bonusDifficulty
    local predictedQuality = opInfo.craftingQuality or "?"

    local itemLabel = getItemLabel(order.itemID, order.itemLink)
    local customerName = order.customerName or order.playerName or "Unknown"

    local required, optional = buildReagentStrings(order)

    print(string.format("%s: %s - Skill %d - Dif %d - Rank %s", itemLabel, customerName, totalSkill, totalDifficulty, tostring(predictedQuality)))
    if #required > 0 then
        print(string.format("Reagents: %s", table.concat(required, ", ")))
    else
        print("Reagents: None")
    end

    if #optional > 0 then
        print(string.format("Optional reagents: %s", table.concat(optional, ", ")))
    end

    printedOrderIDs[order.orderID] = true
end

local function processOrders()
    if not C_CraftingOrders or not C_CraftingOrders.GetCrafterOrders then
        return
    end

    local orders = C_CraftingOrders.GetCrafterOrders()
    if type(orders) ~= "table" then
        return
    end

    for _, order in ipairs(orders) do
        if order
            and order.orderType == PERSONAL_ORDER_TYPE
            and order.reagentState == ALL_REAGENTS_STATE
        then
            predictAndPrint(order)
        end
    end
end

local eventFrame = CreateFrame("Frame")

eventFrame:SetScript("OnEvent", function(_, event, ...)
    if event == "CRAFTINGORDERS_SHOW_CRAFTER" then
        resetPrintedOrders()
    elseif event == "CRAFTINGORDERS_UPDATE_ORDER_COUNT" then
        local orderType = ...
        if orderType ~= PERSONAL_ORDER_TYPE then
            return
        end
    end

    processOrders()
end)

eventFrame:RegisterEvent("CRAFTINGORDERS_UPDATE_ORDER_COUNT")
eventFrame:RegisterEvent("CRAFTINGORDERS_SHOW_CRAFTER")
