-- PersonalExpectedQuality.lua (rev11)
-- Doğru rank tespiti (slot.reagents tablosundan), allowed filtrelemesi, crest/missive opt diff,
-- "Items: Required/Optional" özeti.

local addonName, addon = ...
addon.personal = addon.personal or {}
addon._porcLoggedExpectedQuality = addon._porcLoggedExpectedQuality or {}

local DBG = false
local function dprint(...) if DBG then print("|cff66ccff[PORC-EQ]|r", ...) end end

local function N(x) return tonumber(x) or 0 end
local function B(x) return not not x end
local function SLOWlower(s) if type(s) == "string" then return string.lower(s) end return "" end

local function GetSender(order, meta)
    if addon.personal.GetSenderNameFromOrder then
        local ok, name = pcall(addon.personal.GetSenderNameFromOrder, order)
        if ok and name and name ~= "" then return name end
    end
    if order and order.customerName and order.customerName ~= "" then return order.customerName end
    if meta and meta.sender and meta.sender ~= "" then return meta.sender end
    return "?"
end

local function SafeForOrder(recipeID, reagentsTbl, orderID)
    local reag = (type(reagentsTbl) == "table") and reagentsTbl or {}
    return pcall(C_TradeSkillUI.GetCraftingOperationInfoForOrder, recipeID, reag, tonumber(orderID), false)
end

local function ExtractThresholdsFromOp(op)
    if not op then return nil end
    for _, k in ipairs({
        "qualityThresholds","qualitySkillThresholds","qualitySkillTresholds",
        "upperSkillThresholds","upperSkillTresholds","thresholds",
    }) do
        local t = op[k]
        if type(t) == "table" and #t > 0 then
            local a = {}
            for i=1,#t do a[i]=N(t[i]) end
            table.sort(a)
            local clean = {}
            for i=1,#a do if a[i] > 0 then clean[#clean+1]=a[i] end end
            if #clean>0 then return clean end
        end
    end
    return nil
end

local function MaxQFromSchematic(s)
    if not s then return nil end
    if type(s.maxQuality)=="number" and s.maxQuality>1 then return s.maxQuality end
    if type(s.qualityItemIDs)=="table" and #s.qualityItemIDs>1 then return #s.qualityItemIDs end
    if type(s.resultItemIDs)=="table" and #s.resultItemIDs>1 then return #s.resultItemIDs end
    if s.hasCraftingQuality or s.hasQuality then return 5 end
    return nil
end

local function FallbackMaxQFromItem(resultItemID)
    if not resultItemID then return nil end
    local _,_,_,_,_,classID = GetItemInfoInstant(resultItemID)
    if classID==2 or classID==4 then return 5 end
    return 3
end

local function DetectMaxQ(op, schem)
    local thr = ExtractThresholdsFromOp(op)
    if thr and #thr >= 1 then return (#thr+1), thr, "opThresholds" end
    local mq = MaxQFromSchematic(schem)
    if mq and mq>1 then return mq,nil,"schematic" end
    local alt = FallbackMaxQFromItem(op and (op.resultItemID or op.itemID or op.outputItemID))
    if alt and alt>1 then return alt,nil,"itemClass" end
    if op and (op.isQualityCraft or op.craftingQuality or op.quality) then return 3,nil,"qCraftFlag" end
    return 1,nil,"none"
end

local function BuildSyntheticThresholds(D_used, maxQ)
    local D,Q = N(D_used), N(maxQ)
    if D<=0 or Q<=1 then return nil end
    if Q==3 then return {D*0.5, D*1.0} end
    if Q==5 then return {D*0.2, D*0.5, D*0.8, D*1.0} end
    local out={}
    for i=1,Q-1 do out[i]=D*(i/(Q-1)) end
    return out
end

local function RankFromThresholds(skill, thrAbs)
    if not thrAbs or #thrAbs==0 then return 1 end
    local q=1
    for i=1,#thrAbs do
        if N(skill)>=N(thrAbs[i]) then q=i+1 else break end
    end
    return q
end

local function SummarizeOrderFields(order, meta)
    local keys = {}
    local function present(k)
        if type(order[k])=="table" and next(order[k]) then table.insert(keys, k.."#"..tostring(#order[k])) end
    end
    present("reagentItems"); present("reagents"); present("customerReagents"); present("customerProvidedReagents")
    local metaCount=0
    if meta and type(meta.provided)=="table" then
        metaCount = #meta.provided
        if metaCount>0 then table.insert(keys, "meta.provided#"..tostring(metaCount)) end
    end
    if #keys==0 then table.insert(keys,"-") end
    local ordProv=0
    local function addCount(t) if type(t)=="table" then ordProv = ordProv + #t end end
    addCount(order.reagentItems); addCount(order.reagents); addCount(order.customerReagents); addCount(order.customerProvidedReagents)
    ordProv = ordProv + metaCount
    return table.concat(keys,","), ordProv
end

local function ChoiceItemID(choice)
    if type(choice) ~= "table" then return nil end
    if choice.itemID then return choice.itemID end
    if type(choice.reagent) == "table" then
        local r = choice.reagent
        if r.itemID then return r.itemID end
        if type(r.item) == "table" and r.item.itemID then return r.item.itemID end
    end
    if type(choice.item) == "table" then
        if choice.item.itemID then return choice.item.itemID end
        if type(choice.item.item) == "table" and choice.item.item.itemID then
            return choice.item.item.itemID
        end
    end
    return nil
end

-- Rank belirleme: slot.reagents içindeki seçimlerden kalite/indise göre
local function GetRankForChoice(slot, itemID)
    if not slot or not itemID or type(slot.reagents)~="table" then return nil end
    for idx,choice in ipairs(slot.reagents) do
        if ChoiceItemID(choice) == itemID then
            local rq = choice.reagentQuality or choice.quality
            if rq and rq>=1 and rq<=3 then return rq end
            if #slot.reagents==3 then return idx end -- tipik kalite slotu
            return nil
        end
    end
    return nil
end

-- Items pretty label (rank parametresinden; item rarity DEĞİL!)
local function MakeLabel(itemID, rank)
    local name = GetItemInfo(itemID)
    local prefix = (rank and rank>=1 and rank<=3) and ("R"..rank.." ") or ""
    return prefix .. (name or ("item:"..tostring(itemID)))
end

-- Optional diff kuralları:
-- - Rank'lı optional (missive/embellishment/sigil vb.) -> R1=+25, R2=+15, R3=+5
-- - Crest: isim "Crest" içeriyorsa ve varyant Weathered/Gilded/Runed -> +100/+20/+10
local function OptionalDifficultyForMatched(itemID, rank)
    local name = GetItemInfo(itemID) or ""
    local lname = SLOWlower(name)
    if rank and (rank==1 or rank==2 or rank==3) then
        if string.find(lname, "missive") or string.find(lname, "sigil") then
            return (rank==1 and 25) or (rank==2 and 15) or 5
        end
        -- "embellishment" ismi çoğu itemde geçmiyor; slot bazlı rank'lı optionallar için aynı kuralı uygulayalım
        return (rank==1 and 25) or (rank==2 and 15) or 5
    end
    if string.find(lname, "crest") then
        if string.find(lname, "weathered") then return 100 end
        if string.find(lname, "gilded")   then return 20 end
        if string.find(lname, "runed")    then return 10 end
        return 0
    end
    -- "augmentation matrix" crest değildir; diff ekleme.
    return 0
end

-- order+meta -> slotlara paylaştır; yalnız allowed eşleşirse say.
-- Sekmeler: Reagents (temel) | Optional (missive/embellishment/crest/matrix)
-- Finishing SEKME HARİÇ (müşteri seçemez) => tamamen IGNORE edilir.
-- Rank: önce slot.choice.reagentQuality/quality, yoksa order entry quality fallback.
-- Dönüş: out, schematic, pretty({reagents=..., optional=...}), optExtra
local function BuildReagents(order, meta, slotStatsOut)
    -- ---------- helpers ----------
    local function qnum(x) return tonumber(x) or 0 end

    local function RequestName(itemID)
        if not itemID then return nil end
        local name = GetItemInfo(itemID)
        if not name and C_Item and C_Item.RequestLoadItemDataByID then
            pcall(C_Item.RequestLoadItemDataByID, itemID)
            name = GetItemInfo(itemID)
        end
        return name
    end

    local function MakeLabel(itemID, rank)
        local name = RequestName(itemID)
        local prefix = (rank and rank >= 1 and rank <= 3) and ("R"..rank.." ") or ""
        return prefix .. (name or ("item:"..tostring(itemID)))
    end

    local function GetRankFromSlot(slot, itemID)
        if not slot or not itemID or type(slot.reagents) ~= "table" then return nil end
        for _, choice in ipairs(slot.reagents) do
            if ChoiceItemID(choice) == itemID then
                local rq = choice.reagentQuality or choice.quality
                if not rq then
                    local r = choice.reagent
                    if type(r) == "table" then rq = r.reagentQuality or r.quality end
                end
                if rq and rq >= 1 and rq <= 3 then return rq end
                return nil
            end
        end
        return nil
    end

    local function FlagsFromNameLower(nl)
        return {
            missive = nl:find("missive") ~= nil or nl:find("sigil") ~= nil,
            embell  = nl:find("lining")  ~= nil or nl:find("wrap") ~= nil or nl:find("herald") ~= nil or nl:find("weapon wrap") ~= nil,
            crest   = nl:find("crest")   ~= nil and nl:find("matrix") == nil,
            matrix  = nl:find("matrix")  ~= nil,
        }
    end

    local function OptionalDifficulty(itemID, rank, flags)
        if flags.matrix then return 0 end
        if flags.crest then
            local ln = (RequestName(itemID) or ""):lower()
            if ln:find("weathered") then return 100 end
            if ln:find("gilded")   then return 20  end
            if ln:find("runed")    then return 10  end
            return 0
        end
        if flags.missive or flags.embell then
            if     rank == 1 then return 25
            elseif rank == 2 then return 15
            elseif rank == 3 then return 5
            else return 25 end
        end
        return 0
    end

    local CRT = Enum and Enum.CraftingReagentType or nil
    local function SlotClass(slot)
        local v = slot and (slot.dataSlotType or slot.reagentType or slot.slotType)
        if type(v) == "string" then v = tonumber(v) or v end
        if CRT and type(v) == "number" then
            if v == CRT.ModifyingOptional or v == CRT.Optional then return "optional"
            elseif v == CRT.Finishing then return "ignore"
            else return "reagents" end
        end
        -- minimal fallback
        local tstr = tostring(v or ""):lower()
        if tstr:find("finish") then return "ignore" end
        if tstr:find("optional") or tstr:find("modify") then return "optional" end
        return "reagents"
    end

    -- ---------- ham order verisini topla (quality HINT dahil!) ----------
    -- pool'ü map yerine "entry listesi" olarak tutuyoruz ki quality'yı saklayabilelim
    local slotted, pool = {}, {}

    local function pushSlotted(itemID, qty, slotIndex, qualityHint)
        if itemID and slotIndex and qnum(qty) > 0 then
            slotted[#slotted+1] = {
                itemID = itemID, quantity = qty, dataSlotIndex = slotIndex,
                qualityHint = tonumber(qualityHint)
            }
        end
    end
    local function addPool(itemID, qty, qualityHint)
        if not itemID or qnum(qty) <= 0 then return end
        table.insert(pool, { itemID = itemID, quantity = qnum(qty), qualityHint = tonumber(qualityHint) })
    end

    local function extractQual(r, rr)
        -- order entry içinde olabilecek muhtemel quality alanları
        return rr and (rr.reagentQuality or rr.quality) or r and (r.reagentQuality or r.quality)
    end

    if type(order) == "table" and type(order.reagentItems) == "table" then
        for _, r in ipairs(order.reagentItems) do
            local rr = r.reagent or r
            local itemID = r.itemID or (r.item and r.item.itemID) or (rr and (rr.itemID or (rr.item and rr.item.itemID)))
            local qty = r.quantity or r.amount or rr and (rr.quantity or rr.amount) or 1
            local slotIndex = r.slotIndex or rr and rr.slotIndex or r.dataSlotIndex or rr and rr.dataSlotIndex
            local qh = extractQual(r, rr)
            if slotIndex then pushSlotted(itemID, qty, slotIndex, qh) else addPool(itemID, qty, qh) end
        end
    end
    for _, key in ipairs({ "reagents", "customerReagents", "customerProvidedReagents" }) do
        local t = order[key]
        if type(t) == "table" then
            for _, r in ipairs(t) do
                local rr = r.reagent or r
                local itemID = rr and (rr.itemID or (rr.item and rr.item.itemID)) or r.itemID or (r.item and r.item.itemID)
                local qty = rr and (rr.quantity or rr.amount) or r.quantity or r.amount or 1
                local slotIndex = r.slotIndex or rr and rr.slotIndex or r.dataSlotIndex or rr and rr.dataSlotIndex
                local qh = extractQual(r, rr)
                if slotIndex then pushSlotted(itemID, qty, slotIndex, qh) else addPool(itemID, qty, qh) end
            end
        end
    end
    if meta and type(meta.provided) == "table" then
        for _, r in ipairs(meta.provided) do
            local rr = r.reagent
            local itemID = r.itemID or (rr and rr.itemID)
            local qty = r.quantity or (rr and rr.quantity) or r.quantityRequired or 1
            local qh = extractQual(r, rr)
            addPool(itemID, qty, qh)
        end
    end

    -- ---------- schematic ----------
    local recipeID = order.spellID or order.recipeID or (meta and meta.spellID)
    local isRecraft = (order and order.isRecraft) or (meta and meta.isRecraft) or false
    local schematic = recipeID and (C_TradeSkillUI.GetRecipeSchematic(recipeID, isRecraft)
        or C_TradeSkillUI.GetRecipeSchematic(recipeID, not isRecraft)
        or C_TradeSkillUI.GetRecipeSchematic(recipeID, false))

    local out = {}
    for _, s in ipairs(slotted) do out[#out+1] = s end

    -- ---------- slot dolaş ----------
    local used = { reagents = {}, optional = {} }
    local optExtra = 0

    local reagFilled, reagNeed, optFilled, optNeed, totalSlots = 0, 0, 0, 0, 0
    if schematic and schematic.reagentSlotSchematics then
        totalSlots = #schematic.reagentSlotSchematics
        for _, slot in ipairs(schematic.reagentSlotSchematics) do
            local qreq = qnum(slot.quantityRequired)
            local hasChoices = (type(slot.reagents) == "table" and #slot.reagents > 0)
            if hasChoices then
                local cat = SlotClass(slot)  -- "reagents" | "optional" | "ignore"
                if cat ~= "ignore" then
                    local need = (cat == "optional") and math.max(qreq, 1) or qreq
                    local remain = need

                    -- allowed set
                    local allowed = {}
                    for _, choice in ipairs(slot.reagents) do
                        local cid = ChoiceItemID(choice)
                        if cid then allowed[cid] = true end
                    end

                    -- (isteğe bağlı debug)
                    if DBG then
                        local dbgAllowed = {}
                        for _, choice in ipairs(slot.reagents) do
                            local cid = ChoiceItemID(choice)
                            local rr = GetRankFromSlot(slot, cid)
                            table.insert(dbgAllowed, MakeLabel(cid, rr))
                        end
                        dprint(string.format("slot[%s] cat=%s qReq=%d allowed={%s}",
                            tostring(slot.dataSlotIndex or "?"), cat, qreq, table.concat(dbgAllowed, "; ")))
                    end

                    -- 1) slotted (yalnız allowed ise)
                    for i = #out, 1, -1 do
                        local s = out[i]
                        if s.dataSlotIndex == slot.dataSlotIndex and allowed[s.itemID] then
                            local take = math.min(remain, qnum(s.quantity))
                            if take > 0 then
                                remain = remain - take
                                -- rank: slot'tan yoksa order entry qualityHint fallback
                                local rnk = GetRankFromSlot(slot, s.itemID) or s.qualityHint
                                local label = MakeLabel(s.itemID, rnk)
                                used[cat][label] = qnum(used[cat][label]) + take
                                if cat == "optional" then
                                    local ln = (RequestName(s.itemID) or ""):lower()
                                    optExtra = optExtra + OptionalDifficulty(s.itemID, rnk, FlagsFromNameLower(ln))
                                end
                                if DBG then dprint(string.format("  -> use(slot) %s x%d (rank=%s) cat=%s", label, take, tostring(rnk), cat)) end
                            end
                        end
                    end

                    -- 2) pool (yalnız allowed)
                    if remain > 0 then
                        for _, p in ipairs(pool) do
                            if remain <= 0 then break end
                            if qnum(p.quantity) > 0 and allowed[p.itemID] then
                                local use = math.min(remain, p.quantity)
                                p.quantity = p.quantity - use
                                remain = remain - use
                                local rnk = GetRankFromSlot(slot, p.itemID) or p.qualityHint
                                local label = MakeLabel(p.itemID, rnk)
                                used[cat][label] = qnum(used[cat][label]) + use
                                if cat == "optional" then
                                    local ln = (RequestName(p.itemID) or ""):lower()
                                    optExtra = optExtra + OptionalDifficulty(p.itemID, rnk, FlagsFromNameLower(ln))
                                end
                                if DBG then dprint(string.format("  -> use(pool) %s x%d (rank=%s) cat=%s", label, use, tostring(rnk), cat)) end
                            end
                        end
                    end

                    if cat == "optional" then
                        optNeed = optNeed + 1; if remain <= 0 then optFilled = optFilled + 1 end
                    else
                        reagNeed = reagNeed + 1; if remain <= 0 then reagFilled = reagFilled + 1 end
                    end
                end
            end
        end
    end

    if slotStatsOut then
        slotStatsOut.reqFilled = reagFilled; slotStatsOut.reqNeed = reagNeed
        slotStatsOut.optFilled = optFilled;  slotStatsOut.optNeed  = optNeed
        slotStatsOut.totalSlots = totalSlots
    end

    local function mapToList(map)
        local list = {}
        for label, cnt in pairs(map) do table.insert(list, string.format("%dx %s", qnum(cnt), label)) end
        table.sort(list)
        return (#list > 0) and table.concat(list, ", ") or "-"
    end
    local pretty = {
        reagents = mapToList(used.reagents),
        optional = mapToList(used.optional),
    }

    return out, schematic, pretty, optExtra
end

local function GetD_schem(recipeID, schematic)
    if schematic and N(schematic.recipeDifficulty) > 0 then return N(schematic.recipeDifficulty) end
    if recipeID and C_TradeSkillUI.GetRecipeInfo then
        local ok, info = pcall(C_TradeSkillUI.GetRecipeInfo, recipeID)
        if ok and info and N(info.difficulty) > 0 then return N(info.difficulty) end
    end
    return 0
end

local function ThrStr(thr)
    if type(thr)~="table" or #thr==0 then return "nil" end
    local parts={}
    for i=1,math.min(#thr,5) do parts[#parts+1]=tostring(math.floor(thr[i])) end
    if #thr>5 then parts[#parts+1]="..." end
    return table.concat(parts,"/")
end

local function EmitLog(sender, rank, path, op, maxQ, maxQsrc, thrAbs, argReagCnt, ordProvCnt, order, schematic, slotStats, errs, D_used, orderKeys, itemsPretty, optExtra)
    local function ThrStr(thr)
        if type(thr) ~= "table" or #thr == 0 then return "nil" end
        local parts = {}
        for i = 1, math.min(#thr, 5) do parts[#parts+1] = tostring(math.floor(thr[i])) end
        if #thr > 5 then parts[#parts+1] = "..." end
        return table.concat(parts, "/")
    end
    local b = N(op and op.baseSkill)
    local bonus = N(op and op.bonusSkill)
    local S = b + bonus
    local D_op = N(op and op.baseDifficulty)
    local D_s = GetD_schem(order.spellID or order.recipeID, schematic)
    local qCraft = (op and (op.isQualityCraft or op.craftingQuality or op.quality)) and true or false
    local recraft = (order and (order.isRecraft or (order.orderState == Enum.CraftingOrderState.Recraft))) and true or false
    local resultID = op and (op.resultItemID or op.itemID or op.outputItemID)
    local className = "?"
    if resultID then
        local _, _, _, _, _, classID = GetItemInfoInstant(resultID)
        if classID == 2 then className = "Weapon"
        elseif classID == 4 then className = "Armor"
        elseif classID then className = "class:" .. tostring(classID) end
    end
    local ss = slotStats and string.format(
        " | tabs: reagents %d/%d, optional %d/%d | total:%d",
        N(slotStats.reqFilled), N(slotStats.reqNeed),
        N(slotStats.optFilled), N(slotStats.optNeed),
        N(slotStats.totalSlots)
    ) or ""
    local errStr = (errs and #errs > 0) and (" | errs:" .. table.concat(errs, ";")) or ""
    local usedStr = D_used and (" | D_used=" .. tostring(math.floor(D_used))) or ""
    local keysStr = orderKeys and (" | keys=" .. orderKeys) or ""
    local optStr  = (optExtra and optExtra > 0) and (" | optExtra=" .. tostring(optExtra)) or ""

    -- Ana satır
    print(string.format(
        "%s - Rank %d | path=%s | S=%d (b%d+%d) | D_op=%d | D_schem=%d | maxQ=%d(src=%s) | thr=[%s] | qCraft=%s | recraft=%s | argReagents=%d | ordProv=%d | result=%s | class=%s%s%s%s%s",
        tostring(sender), N(rank), tostring(path), S, b, bonus, D_op, D_s, N(maxQ), tostring(maxQsrc),
        ThrStr(thrAbs), qCraft and "true" or "false", recraft and "true" or "false", N(argReagCnt), N(ordProvCnt),
        tostring(resultID or "nil"), className, ss, usedStr, optStr, errStr, keysStr
    ))

    -- Items: Reagents | Optional (Finishing yok)
    local hasItems = itemsPretty and (
        (itemsPretty.reagents and itemsPretty.reagents ~= "-") or
        (itemsPretty.optional and itemsPretty.optional ~= "-")
    )
    if hasItems then
        print(string.format(
            "Items: Reagents: %s | Optional: %s",
            itemsPretty.reagents or "-", itemsPretty.optional or "-"
        ))
    end
end

function addon.personal.LogExpectedQualityForOrder(order)
    if not order or not order.orderID then return end
    local orderID = order.orderID
    if addon._porcLoggedExpectedQuality[orderID] then return end

    local recipeID = order.spellID or order.recipeID
    local meta = addon._porcOrderMetaByID and addon._porcOrderMetaByID[orderID]
    if not meta and addon.personal.RecordOrderMeta then
        pcall(addon.personal.RecordOrderMeta, order)
        meta = addon._porcOrderMetaByID and addon._porcOrderMetaByID[orderID]
    end
    local sender = GetSender(order, meta)
    local errs = {}

    local orderKeys, ordProvCnt = SummarizeOrderFields(order, meta)

    -- Reagent'ları (slot eşleşmesi + pretty list + optional diff) önce çıkar
    local slotStats, argsReagents, schematic2, itemsPretty, optExtra2 = {}, nil, nil, nil, 0
    argsReagents, schematic2, itemsPretty, optExtra2 = BuildReagents(order, meta, slotStats)

    local opBest, pathBest, thrBest, maxQBest, srcBest, argReagBest, slotStatsBest, DusedBest, optExtraBest = nil,nil,nil,nil,nil,0,nil,nil,0

    -- 1) ForOrder({})
    local ok1, op1 = SafeForOrder(recipeID, {}, orderID)
    if not ok1 then table.insert(errs, "ForOrder({}):"..tostring(op1)) end
    if ok1 and op1 and N(op1.baseDifficulty)>0 then
        local isRecraft = B(order.isRecraft or (meta and meta.isRecraft))
        local schem = recipeID and (C_TradeSkillUI.GetRecipeSchematic(recipeID, isRecraft)
            or C_TradeSkillUI.GetRecipeSchematic(recipeID, not isRecraft)
            or C_TradeSkillUI.GetRecipeSchematic(recipeID, false))
        local maxQ1, thr1, src1 = DetectMaxQ(op1, schem)
        local D_s1 = GetD_schem(recipeID, schem)
        local D_used1 = math.max(N(op1.baseDifficulty), D_s1)
        -- optExtra'yı yalnız ForOrder({})/OpInfo(plain) gibi bağlam eksik yollarda ekliyoruz:
        local thrAbs1 = thr1 or BuildSyntheticThresholds(D_used1 + optExtra2, maxQ1)
        opBest, pathBest, thrBest, maxQBest, srcBest, argReagBest, slotStatsBest, DusedBest, optExtraBest =
            op1, "ForOrder({})", thrAbs1, maxQ1, src1, 0, nil, (D_used1 + optExtra2), optExtra2
    else
        dprint("ForOrder({}) invalid", orderID)
    end

    -- 2) ForOrder(reagents) (sunucu opsiyonelleri dahil eder; optExtra eklemiyoruz)
    if argsReagents and #argsReagents>0 then
        local ok2, op2 = SafeForOrder(recipeID, argsReagents, orderID)
        if not ok2 then table.insert(errs, "ForOrder(reagents):"..tostring(op2)) end
        if ok2 and op2 and N(op2.baseDifficulty)>0 then
            local maxQ2, thr2, src2 = DetectMaxQ(op2, schematic2)
            local D_s2 = GetD_schem(recipeID, schematic2)
            local D_used2 = math.max(N(op2.baseDifficulty), D_s2)
            local thrAbs2 = thr2 or BuildSyntheticThresholds(D_used2, maxQ2)
            local prefer2 = false
            if src2=="opThresholds" and srcBest~="opThresholds" then prefer2=true
            elseif (op2.resultItemID or op2.itemID or op2.outputItemID) and not (opBest and (opBest.resultItemID or opBest.itemID or opBest.outputItemID)) then prefer2=true
            elseif not opBest or (D_used2 > (DusedBest or 0)) then prefer2=true end
            if prefer2 then
                opBest, pathBest, thrBest, maxQBest, srcBest, argReagBest, slotStatsBest, DusedBest, optExtraBest =
                    op2, "ForOrder(reagents)", thrAbs2, maxQ2, src2, #argsReagents, slotStats, D_used2, 0
            end
        else
            dprint("ForOrder(reagents) invalid", orderID)
        end
    else
        dprint("No reagents from order/meta", orderID)
    end

    -- 3) OpInfo(plain) (son çare; optExtra ekleriz)
    if not opBest then
        local ok3, op3 = pcall(C_TradeSkillUI.GetCraftingOperationInfo, recipeID, argsReagents or {}, nil, false)
        if not ok3 then table.insert(errs, "OpInfo:"..tostring(op3)) end
        if ok3 and op3 and N(op3.baseDifficulty)>0 then
            local isRecraft = B(order.isRecraft or (meta and meta.isRecraft))
            local schem = recipeID and (C_TradeSkillUI.GetRecipeSchematic(recipeID, isRecraft)
                or C_TradeSkillUI.GetRecipeSchematic(recipeID, not isRecraft)
                or C_TradeSkillUI.GetRecipeSchematic(recipeID, false))
            local maxQ3, thr3, src3 = DetectMaxQ(op3, schem)
            local D_s3 = GetD_schem(recipeID, schem)
            local D_used3 = math.max(N(op3.baseDifficulty), D_s3)
            local thrAbs3 = thr3 or BuildSyntheticThresholds(D_used3 + optExtra2, maxQ3)
            opBest, pathBest, thrBest, maxQBest, srcBest, argReagBest, slotStatsBest, DusedBest, optExtraBest =
                op3, "OpInfo(plain)", thrAbs3, maxQ3, src3, N(argsReagents and #argsReagents or 0), slotStats, (D_used3 + optExtra2), optExtra2
        else
            dprint("OpInfo(plain) invalid", orderID)
        end
    end

    if opBest and thrBest then
        local S = N(opBest.baseSkill) + N(opBest.bonusSkill)
        local rank = RankFromThresholds(S, thrBest)
        local isRecraft = B(order.isRecraft or (meta and meta.isRecraft))
        local schematicUsed = C_TradeSkillUI.GetRecipeSchematic(recipeID, isRecraft)
            or C_TradeSkillUI.GetRecipeSchematic(recipeID, not isRecraft)
            or C_TradeSkillUI.GetRecipeSchematic(recipeID, false)
        EmitLog(
            GetSender(order, meta), rank, pathBest, opBest, maxQBest, srcBest, thrBest,
            argReagBest or 0, select(2, SummarizeOrderFields(order, meta)), order, schematicUsed, slotStatsBest,
            errs, DusedBest, select(1, SummarizeOrderFields(order, meta)), itemsPretty, optExtraBest
        )
    else
        print(string.format("%s - Rank ? | path=none | reason=no opInfo | recipeID=%s",
            tostring(GetSender(order, meta)), tostring(recipeID)))
    end

    addon._porcLoggedExpectedQuality[orderID] = true
end

SLASH_PORC_EQ1 = "/porc.eq"
SlashCmdList["PORC_EQ"] = function()
    local orders = C_CraftingOrders and C_CraftingOrders.GetCrafterOrders and C_CraftingOrders.GetCrafterOrders()
    if not orders or #orders==0 then
        print("|cffff6666[PORC]|r No orders visible."); return
    end
    local n=0
    for _,o in ipairs(orders) do
        if o.orderType == Enum.CraftingOrderType.Personal then
            addon.personal.LogExpectedQualityForOrder(o); n=n+1
        end
    end
    print(string.format("|cff66ccff[PORC-EQ]|r Checked %d personal orders.", n))
end

SLASH_PORC_EQDBG1 = "/porc.eqdbg"
SlashCmdList["PORC_EQDBG"] = function()
    DBG = not DBG
    print("|cff66ccff[PORC-EQ]|r debug = "..tostring(DBG))
end
