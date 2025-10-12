local addonName, addon = ...
addon = addon or {}

addon._porcPredictedOrderIDs = addon._porcPredictedOrderIDs or {}

local printedOrders = addon._porcPredictedOrderIDs

local function buildCraftingReagents(order)
    local craftingReagents = {}
    if not order or type(order.reagents) ~= "table" then
        return craftingReagents
    end

    for _, reagentInfo in ipairs(order.reagents) do
        if type(reagentInfo) == "table" then
            local reagent = reagentInfo.reagent or {}
            local entry = {
                itemID = reagentInfo.itemID or reagent.itemID,
                quantity = reagentInfo.quantity or reagent.requiredQuantity or reagent.quantity or reagentInfo.maxQuantity or reagentInfo.providedQuantity or 0,
                dataSlotIndex = reagentInfo.dataSlotIndex or reagentInfo.slotIndex or reagentInfo.reagentIndex or reagentInfo.slot or reagentInfo.slotID or reagent.dataSlotIndex or reagent.slotIndex or reagent.reagentSlot,
            }

            if reagentInfo.itemQuality or reagent.qualityID then
                entry.itemQuality = reagentInfo.itemQuality or reagent.qualityID
            end

            if reagent.itemLink then
                entry.itemLink = reagent.itemLink
            elseif reagent.hyperlink then
                entry.itemLink = reagent.hyperlink
            end

            if entry.itemID and entry.dataSlotIndex then
                table.insert(craftingReagents, entry)
            end
        end
    end

    return craftingReagents
end

local function formatItemName(itemID, itemLink)
    local name = nil
    if itemLink then
        name = GetItemInfo(itemLink)
    end
    if not name and itemID then
        name = GetItemInfo(itemID)
    end
    if name and name ~= "" then
        return name
    end
    if itemLink and itemLink ~= "" then
        return itemLink
    end
    if itemID then
        return string.format("item:%d", itemID)
    end
    return "Unknown item"
end

local function buildReagentLists(order)
    local required, optional = {}, {}
    if not order or type(order.reagents) ~= "table" then
        return required, optional
    end

    for _, reagentInfo in ipairs(order.reagents) do
        if type(reagentInfo) == "table" then
            local reagent = reagentInfo.reagent or {}
            local itemID = reagentInfo.itemID or reagent.itemID
            local link = reagent.itemLink or reagent.hyperlink
            local quantity = reagentInfo.quantity or reagent.requiredQuantity or reagent.quantity or reagentInfo.maxQuantity or 0
            local qualityPrefix = ""
            if (itemID or link) and C_TradeSkillUI and C_TradeSkillUI.GetItemReagentQualityByItemInfo then
                local ok, quality = pcall(C_TradeSkillUI.GetItemReagentQualityByItemInfo, link or itemID)
                if ok and quality and quality > 0 then
                    qualityPrefix = string.format("R%d ", quality)
                end
            end

            local name = formatItemName(itemID, link)
            local display = string.format("%d x %s%s", quantity or 0, qualityPrefix, name)

            if reagentInfo.isBasicReagent then
                table.insert(required, display)
            else
                table.insert(optional, display)
            end
        end
    end

    return required, optional
end

local function predictOrder(order)
    if not order or printedOrders[order.orderID] then
        return
    end

    local craftingReagents = buildCraftingReagents(order)
    local info
    if C_TradeSkillUI and C_TradeSkillUI.GetCraftingOperationInfoForOrder then
        local ok, response = pcall(C_TradeSkillUI.GetCraftingOperationInfoForOrder, order.spellID, craftingReagents, order.orderID)
        if ok then
            info = response
        end
    end

    if not info then
        return
    end

    local totalSkill = (info.baseSkill or 0) + (info.bonusSkill or 0)
    local totalDifficulty = (info.baseDifficulty or 0) + (info.bonusDifficulty or 0)
    local predictedQuality = info.craftingQuality or "?"

    local itemID = order.itemID or order.outputItemID
    local itemLink = order.itemLink or order.outputItemLink
    local itemName = formatItemName(itemID, itemLink)

    local customerName = order.customerName or order.playerName or order.name or "Unknown"

    local required, optional = buildReagentLists(order)
    local requiredLine = "None"
    if #required > 0 then
        requiredLine = table.concat(required, ", ")
    end

    print(string.format("%s: %s - Skill %d - Dif %d - Rank %s", itemName, customerName, totalSkill, totalDifficulty, tostring(predictedQuality)))
    print(string.format("Reagents: %s", requiredLine))
    if #optional > 0 then
        print(string.format("Optional reagents: %s", table.concat(optional, ", ")))
    end

    printedOrders[order.orderID] = true
end

local function handleOrders()
    if not C_CraftingOrders or not C_CraftingOrders.GetCrafterOrders then
        return
    end

    local orders = C_CraftingOrders.GetCrafterOrders()
    if type(orders) ~= "table" then
        return
    end

    for _, order in ipairs(orders) do
        if type(order) == "table" and order.orderType == Enum.CraftingOrderType.Personal and order.reagentState == Enum.CraftingOrderReagentsType.All then
            predictOrder(order)
        end
    end
end

local function onEvent(_, event, ...)
    if event == "CRAFTINGORDERS_UPDATE_ORDER_COUNT" then
        local orderType = ...
        if orderType ~= Enum.CraftingOrderType.Personal then
            return
        end
    end

    handleOrders()
end

local function createListener()
    local frame = CreateFrame("Frame")
    frame:RegisterEvent("CRAFTINGORDERS_UPDATE_ORDER_COUNT")
    frame:RegisterEvent("CRAFTINGORDERS_SHOW_CRAFTER")
    frame:SetScript("OnEvent", onEvent)
end

if C_CraftingOrders then
    createListener()
elseif EventUtil and EventUtil.ContinueOnAddOnLoaded then
    EventUtil.ContinueOnAddOnLoaded("Blizzard_CraftingOrders", createListener)
else
    local loader = CreateFrame("Frame")
    loader:RegisterEvent("ADDON_LOADED")
    loader:SetScript("OnEvent", function(self, _, addonLoaded)
        if addonLoaded == "Blizzard_CraftingOrders" then
            self:UnregisterEvent("ADDON_LOADED")
            createListener()
        end
    end)
end

return addon
