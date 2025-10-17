-- PublicOrdersReagentsColumn - PersonalOrderLogger
-- Yeni bir Personal Order geldiğinde, order'ı sohbet penceresine loglar.
-- /porc.logpo on|off ile aç/kapat.

local ADDON_NAME = ... or "PublicOrdersReagentsColumn"
local Logger = CreateFrame("Frame", "PORC_PersonalOrderLogger")

-- Kullanıcı ayarı (oturum içi)
local enabled = true
local seen = {}          -- Bu oturumda loglanmış orderID'ler
local lastRequestType = nil -- Son RequestCrafterOrders çağrısındaki orderType'ı hatırlarız

-- Küçük yardımcılar
local function msg(text)
    DEFAULT_CHAT_FRAME:AddMessage("|cff33aaff[PORC]|r "..text)
end

local function itemNameOrLink(itemID)
    if not itemID then return "?" end
    local name, link = GetItemInfo(itemID)
    return link or name or ("item:"..itemID)
end

local function joinList(tbl)
    return table.concat(tbl, ", ")
end

-- Reagent'ları slot türüne göre (Basic / Optional / Finishing) ayır
local function classifyReagents(order)
    local out = { basic = {}, optional = {}, finishing = {} }

    -- Şema: slotIndex/dataSlotIndex -> reagentType eşlemesi (Modifying=Optional, Basic, Finishing)
    local slotTypeByDataIdx = {}
    local ok, schematic = pcall(C_TradeSkillUI.GetRecipeSchematic, order.spellID, order.isRecraft or false)
    if ok and schematic and schematic.reagentSlotSchematics then
        for _, slot in ipairs(schematic.reagentSlotSchematics) do
            -- Hem dataSlotIndex hem slotIndex olabilir; order.reagents'te dataSlotIndex var
            local dataIdx = slot.dataSlotIndex or slot.slotIndex
            if dataIdx then
                slotTypeByDataIdx[dataIdx] = slot.reagentType
            end
        end
    end

    -- itemID -> toplam adet (her kategori için ayrı toplanır)
    local sum = {
        basic = {}, optional = {}, finishing = {}
    }

    for _, info in ipairs(order.reagents or {}) do
        local cr = info.reagent or info -- bazı oyun sürümlerinde direkt CraftingReagentInfo olabilir
        if cr and cr.itemID and cr.quantity then
            -- Öncelik: şemadaki tip; yoksa isBasicReagent alanı
            local slotType = slotTypeByDataIdx[cr.dataSlotIndex]
            local key
            if slotType == Enum.CraftingReagentType.Basic or info.isBasicReagent == true then
                key = "basic"
            elseif slotType == Enum.CraftingReagentType.Finishing then
                key = "finishing"
            else
                -- Modifying (Optional) veya bilinmiyorsa Optional say
                key = "optional"
            end
            sum[key][cr.itemID] = (sum[key][cr.itemID] or 0) + cr.quantity
        end
    end

    -- Yazdırma listelerini hazırla
    for itemID, qty in pairs(sum.basic) do
        table.insert(out.basic, string.format("%dx %s", qty, itemNameOrLink(itemID)))
    end
    for itemID, qty in pairs(sum.optional) do
        table.insert(out.optional, string.format("%dx %s", qty, itemNameOrLink(itemID)))
    end
    for itemID, qty in pairs(sum.finishing) do
        table.insert(out.finishing, string.format("%dx %s", qty, itemNameOrLink(itemID)))
    end

    table.sort(out.basic)
    table.sort(out.optional)
    table.sort(out.finishing)

    return out
end

-- Tek bir order'ı chat formatında yaz
local function printOrder(order)
    if not order then return end
    local who = order.customerName or "?"
    local itemText =
        order.recraftItemHyperlink or order.outputItemHyperlink or itemNameOrLink(order.itemID) or "?"

    msg(string.format("%s: %s", itemText, who))

    local groups = classifyReagents(order)

    if #groups.basic > 0 then
        msg("Reagents: " .. joinList(groups.basic))
    else
        msg("Reagents: (none)")
    end

    if #groups.optional > 0 then
        msg("Optional Reagents: " .. joinList(groups.optional))
    end

    if #groups.finishing > 0 then
        msg("Finishing Reagents: " .. joinList(groups.finishing))
    end
end

-- Order listesini işle: yalnızca YENİ personal order'ları yaz
local function processOrders(orderList)
    if not enabled or not orderList then return end
    for _, order in ipairs(orderList) do
        if order.orderType == Enum.CraftingOrderType.Personal then
            local id = order.orderID
            if id and not seen[id] then
                seen[id] = true
                printOrder(order)
            end
        end
    end
end

-- Hook 1: Sorgu yapıldığında son istenen tip (orderType) bilgisini sakla
hooksecurefunc(C_CraftingOrders, "RequestCrafterOrders", function(request)
    if request and request.orderType then
        lastRequestType = request.orderType
    else
        lastRequestType = nil
    end
end)

-- Hook 2: Liste okunduğunda bir sonraki frame'de eldeki listeyi işle
-- Not: GetCrafterOrders herhangi bir order türü için çağrılabilir; en son istenen orderType'ı kontrol ederiz.
hooksecurefunc(C_CraftingOrders, "GetCrafterOrders", function()
    C_Timer.After(0, function()
        if lastRequestType == Enum.CraftingOrderType.Personal then
            local ok, orders = pcall(C_CraftingOrders.GetCrafterOrders)
            if ok and type(orders) == "table" then
                processOrders(orders)
            end
        end
    end)
end)

-- Slash komutu
SLASH_PORCLOGPO1 = "/porc.logpo"
SlashCmdList["PORCLOGPO"] = function(msgtxt)
    msgtxt = (msgtxt or ""):lower():trim()
    if msgtxt == "on" or msgtxt == "1" or msgtxt == "enable" then
        enabled = true
        msg("Personal Order logger: |cff00ff00ON|r")
    elseif msgtxt == "off" or msgtxt == "0" or msgtxt == "disable" then
        enabled = false
        msg("Personal Order logger: |cffff5050OFF|r")
    else
        msg(("Kullanım: /porc.logpo on|off  (şu an: %s)")
            :format(enabled and "|cff00ff00ON|r" or "|cffff5050OFF|r"))
    end
end

-- Yardımcı: string trim (eski sürümlerde yoksa)
if not string.trim then
    function string.trim(s) return (s:gsub("^%s*(.-)%s*$", "%1")) end
end
