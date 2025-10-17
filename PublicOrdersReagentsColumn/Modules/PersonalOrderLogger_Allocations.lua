-- PublicOrdersReagentsColumn - PersonalOrderLogger_Allocations
-- v7: event-driven + short burst (sessiz), pre-load, system message trigger
-- Komutlar:
--   /porc.logpo on|off    -> logger açık/kapalı
--   /porc.logpo dbg       -> debug log toggle
--   /porc.logpo now       -> tek seferlik manuel tarama (gürültülü)

local enabled     = true
local debugOn     = false
local seen        = {}
local hooked      = false
local burstTicker = nil

-- Burst tarama ayarları (hafif ve kısa pencere)
local B_INTERVAL  = 0.20   -- saniye (ör. 0.20 = 200ms)
local B_MAX_TRIES = 3      -- deneme sayısı (2–3 makul)

-- -------------- Utils --------------
local function say(t) DEFAULT_CHAT_FRAME:AddMessage("|cff33aaff[PORC]|r "..t) end
local function dbg(t) if debugOn then say("|cffa0a0a0[dbg]|r "..t) end end
local function itemText(itemID)
  if not itemID then return "?" end
  local name, link = GetItemInfo(itemID)
  return link or name or ("item:"..itemID)
end

-- Blizzard UI modüllerini önceden yükle (C_AddOns ile güvenli)
local function ensureBlizzardUI()
  local function safeLoad(name)
    if not name then return end
    local loaded = false
    if C_AddOns and C_AddOns.IsAddOnLoaded then
      local ok, res = pcall(C_AddOns.IsAddOnLoaded, name)
      loaded = ok and res or false
    end
    if not loaded then
      if C_AddOns and C_AddOns.LoadAddOn then
        pcall(C_AddOns.LoadAddOn, name)
      elseif UIParentLoadAddOn then
        pcall(UIParentLoadAddOn, name)
      end
    end
  end
  safeLoad("Blizzard_Professions")
  safeLoad("Blizzard_ProfessionsCustomerOrders")
end

-- -------------- Allocations reader (iterator varyasyonlarına dayanıklı) --------------
local function readAllAllocations(tx)
  if not tx then return end
  local recipeID = tx.recipeID or (tx.GetRecipeID and tx:GetRecipeID())
  local isRecraft = tx.isRecraft or (tx.IsRecraft and tx:IsRecraft()) or false
  if not recipeID then return end

  local ok, schematic = pcall(C_TradeSkillUI.GetRecipeSchematic, recipeID, isRecraft)
  if not ok or not schematic or not schematic.reagentSlotSchematics then return end

  local function pickAlloc(v1, v2)
    local alloc = (type(v2) == "table" and v2) or v1
    return (type(alloc) == "table") and alloc or nil
  end

  local sum = { basic = {}, optional = {}, finishing = {} }

  for _, slot in ipairs(schematic.reagentSlotSchematics) do
    local allocations = tx.GetAllocations and tx:GetAllocations(slot.slotIndex)
    if allocations and (allocations.Enumerate or allocations.SelectFirst) then
      local rt = slot.reagentType

      if rt == Enum.CraftingReagentType.Basic then
        if allocations.Enumerate then
          for v1, v2 in allocations:Enumerate() do
            local a = pickAlloc(v1, v2)
            if a and a.reagent and a.reagent.itemID and a.quantity then
              local id = a.reagent.itemID
              sum.basic[id] = (sum.basic[id] or 0) + a.quantity
            end
          end
        end

      elseif rt == Enum.CraftingReagentType.Modifying then
        if allocations.SelectFirst then
          local v1, v2 = allocations:SelectFirst()
          local a = pickAlloc(v1, v2)
          if a and a.reagent and a.reagent.itemID and a.quantity then
            local id = a.reagent.itemID
            sum.optional[id] = (sum.optional[id] or 0) + a.quantity
          end
        end

      elseif rt == Enum.CraftingReagentType.Finishing then
        if allocations.SelectFirst then
          local v1, v2 = allocations:SelectFirst()
          local a = pickAlloc(v1, v2)
          if a and a.reagent and a.reagent.itemID and a.quantity then
            local id = a.reagent.itemID
            sum.finishing[id] = (sum.finishing[id] or 0) + a.quantity
          end
        end
      end
    end
  end

  local out = { basic = {}, optional = {}, finishing = {} }
  for id,q in pairs(sum.basic)     do table.insert(out.basic,     ("%dx %s"):format(q, itemText(id))) end
  for id,q in pairs(sum.optional)  do table.insert(out.optional,  ("%dx %s"):format(q, itemText(id))) end
  for id,q in pairs(sum.finishing) do table.insert(out.finishing, ("%dx %s"):format(q, itemText(id))) end
  table.sort(out.basic); table.sort(out.optional); table.sort(out.finishing)
  return out
end

-- -------------- Order context --------------
local function isPersonalOrderForm(sf)
  local order = sf and sf.order
  if not order or type(order) ~= "table" then return false end
  if Enum and Enum.CraftingOrderType and order.orderType ~= nil then
    return order.orderType == Enum.CraftingOrderType.Personal
  end
  return order.customerName ~= nil
end

local function deriveOrderContext(sf, tx)
  if not isPersonalOrderForm(sf) then return end
  local order = sf.order
  local who = order.customerName or order.buyerName or "?"
  local itemLink = order.recraftItemHyperlink or order.outputItemHyperlink
  if not itemLink and tx and tx.GetOutputItemResultData then
    local data = tx:GetOutputItemResultData()
    if data and data.hyperlink then itemLink = data.hyperlink end
  end
  return who, (itemLink or "Item"), order.orderID
end

-- true -> yeni log bastı
local function printLog(sf, tx)
  if not enabled or not isPersonalOrderForm(sf) then return false end
  local groups = readAllAllocations(tx)
  if not groups then return false end
  local who, item, orderID = deriveOrderContext(sf, tx)
  if not who then return false end
  local key = orderID or (tx and tostring(tx)) or (sf and tostring(sf)) or "nokey"
  if key and seen[key] then return false end
  if key then seen[key] = true end

  say(("%s: %s"):format(item, who))
  say(#groups.basic>0 and ("Reagents: "..table.concat(groups.basic, ", ")) or "Reagents: (none)")
  if #groups.optional>0 then say("Optional Reagents: "..table.concat(groups.optional, ", ")) end
  if #groups.finishing>0 then say("Finishing Reagents: "..table.concat(groups.finishing, ", ")) end
  return true
end

-- -------------- Bilinen formlardan hızlı dene (quiet destekli) --------------
local function tryPrintActiveFromKnown(quiet)
  local printed = 0
  local pf = _G.ProfessionsFrame
  local cf = _G.ProfessionsCustomerOrdersFrame
  local cand = {
    pf and pf.CraftingPage and pf.CraftingPage.SchematicForm,
    cf and cf.CraftingPage and cf.CraftingPage.SchematicForm,
    cf and cf.Form and cf.Form.RecipeSchematicForm,
    cf and cf.OrderView and cf.OrderView.RecipeSchematicForm,
    cf and cf.SchematicForm,
    cf and cf.Form and cf.Form.SchematicForm,
  }
  for _, sf in ipairs(cand) do
    if sf and isPersonalOrderForm(sf) and sf.GetTransaction then
      local ok, tx = pcall(sf.GetTransaction, sf)
      if ok and tx then if printLog(sf, tx) then printed = printed + 1 end end
    end
  end
  if (not quiet) and debugOn then dbg(("known printed=%d"):format(printed)) end
  return printed > 0
end

-- -------------- Tek seferlik ağaç taraması (quiet destekli) --------------
local function findTxInTree(root, depth)
  depth = (depth or 0)
  if not root or depth > 5 then return nil, nil end

  local okHas = pcall(function() return root.GetTransaction end)
  if okHas and root.GetTransaction then
    local okTx, tx = pcall(root.GetTransaction, root)
    if okTx and tx then return root, tx end
  end

  local okKids, kids = pcall(function() return { root:GetChildren() } end)
  if okKids and kids then
    for _, child in ipairs(kids) do
      local f, tx = findTxInTree(child, depth + 1)
      if f and tx then return f, tx end
    end
  end
  return nil, nil
end

local function deepScanOnce(quiet)
  local hits = 0
  local function isOrderHolder(frame)
    local okOrd, order = pcall(function() return frame.order end)
    if not okOrd or type(order) ~= "table" then return false end
    if Enum and Enum.CraftingOrderType and order.orderType ~= nil then
      return order.orderType == Enum.CraftingOrderType.Personal
    end
    return order.customerName ~= nil
  end

  local f = EnumerateFrames()
  while f do
    if isOrderHolder(f) then
      if type(f.HookScript) == "function" and not f.__PORC_OrderOnShow then
        f:HookScript("OnShow", function(self)
          local sf, tx = findTxInTree(self, 0)
          if tx then printLog(self, tx) end
        end)
        f.__PORC_OrderOnShow = true
      end
      local sf, tx = findTxInTree(f, 0)
      if sf and tx then if printLog(f, tx) then hits = hits + 1 end end
    end
    f = EnumerateFrames(f)
  end
  if (not quiet) and debugOn then dbg(("deep hits=%d"):format(hits)) end
  return hits
end

-- /now => gürültülü tarama (özet sayıları yazar)
_G.PORC_DoFullScan = function()
  local p1 = tryPrintActiveFromKnown(false) and 1 or 0
  local p2 = deepScanOnce(false) or 0
  return p1 + p2
end

-- -------------- Kısa ömürlü burst tarama (sessiz) --------------
local function armBurstScan(label)
  if burstTicker then burstTicker:Cancel(); burstTicker=nil end
  local tries, maxTries = 0, B_MAX_TRIES
  burstTicker = C_Timer.NewTicker(B_INTERVAL, function()
    tries = tries + 1
    local hitKnown = tryPrintActiveFromKnown(true)          -- sessiz
    local hitDeep  = (deepScanOnce(true) or 0) > 0          -- sessiz
    if hitKnown or hitDeep or tries >= maxTries then
      if debugOn then
        dbg(("burst[%s] stop (tries=%d%s)"):format(label or "?", tries, (hitKnown or hitDeep) and ", printed" or ""))
      end
      burstTicker:Cancel(); burstTicker=nil
    end
  end)
  if debugOn then dbg(("burst[%s] start (max=%d, interval=%.2fs)"):format(label or "?", maxTries, B_INTERVAL)) end
end

-- -------------- Kök OnShow: bir kere burst --------------
local function hookRootShows()
  local cf = _G.ProfessionsCustomerOrdersFrame
  if cf and type(cf.HookScript) == "function" and not cf.__PORC_OnShow then
    cf:HookScript("OnShow", function()
      C_Timer.After(0.05, function() armBurstScan("root") end)
    end)
    cf.__PORC_OnShow = true
    if debugOn then dbg("hooked CO root OnShow") end
  end
end

-- -------------- mixin/instance hooks --------------
local function hookInstance(sf)
  if not sf or sf.__PORC_InstanceHooked then return false end
  local ok = false

  if type(sf.SetTransaction) == "function" then
    hooksecurefunc(sf, "SetTransaction", function(self, tx)
      C_Timer.After(0, function()
        if self.GetTransaction then tx = tx or self:GetTransaction() end
        if tx then printLog(self, tx) end
      end)
    end)
    ok = true
  end

  if type(sf.SetRecipeID) == "function" then
    hooksecurefunc(sf, "SetRecipeID", function(self)
      C_Timer.After(0, function()
        local tx = self.GetTransaction and self:GetTransaction()
        if tx then printLog(self, tx) end
      end)
    end)
    ok = true
  end

  if type(sf.HookScript) == "function" then
    sf:HookScript("OnShow", function(self)
      C_Timer.After(0, function()
        local tx = self.GetTransaction and self:GetTransaction()
        if tx then printLog(self, tx) end
      end)
    end)
  end

  if ok then sf.__PORC_InstanceHooked = true end
  return ok
end

local function hookKnownForms()
  local any = false
  local pf = _G.ProfessionsFrame
  local cf = _G.ProfessionsCustomerOrdersFrame
  local candidates = {
    pf and pf.CraftingPage and pf.CraftingPage.SchematicForm,
    cf and cf.CraftingPage and cf.CraftingPage.SchematicForm,
    cf and cf.Form and cf.Form.RecipeSchematicForm,
    cf and cf.OrderView and cf.OrderView.RecipeSchematicForm,
    cf and cf.SchematicForm,
    cf and cf.Form and cf.Form.SchematicForm,
  }
  for _, sf in ipairs(candidates) do if hookInstance(sf) then any = true end end
  return any
end

local function hookMixin()
  if hooked then return true end
  local mixin = _G.ProfessionsRecipeSchematicFormMixin
  if not mixin then return false end

  if type(mixin.SetTransaction) == "function" then
    hooksecurefunc(mixin, "SetTransaction", function(self, tx)
      C_Timer.After(0, function()
        if self.GetTransaction then tx = tx or self:GetTransaction() end
        if tx then printLog(self, tx) end
      end)
    end)
  end
  if type(mixin.SetRecipeID) == "function" then
    hooksecurefunc(mixin, "SetRecipeID", function(self)
      C_Timer.After(0, function()
        local tx = self.GetTransaction and self:GetTransaction()
        if tx then printLog(self, tx) end
      end)
    end)
  end

  hooked = true
  return true
end

local function tryHook()
  local ok1 = hookMixin()
  local ok2 = hookKnownForms()
  return ok1 or ok2
end

-- -------------- C_CraftingOrders akışı: claim/fulfill sonrası kısa burst --------------
local function hookAPIs()
  if C_CraftingOrders and not C_CraftingOrders.__PORC_Hooked then
    if type(C_CraftingOrders.ClaimCustomerOrder) == "function" then
      hooksecurefunc(C_CraftingOrders, "ClaimCustomerOrder", function(...)
        C_Timer.After(0.10, function() armBurstScan("claim") end)
      end)
    end
    if type(C_CraftingOrders.FulfillOrder) == "function" then
      hooksecurefunc(C_CraftingOrders, "FulfillOrder", function(...)
        C_Timer.After(0.10, function() armBurstScan("fulfill") end)
      end)
    end
    C_CraftingOrders.__PORC_Hooked = true
  end
end

-- -------------- Sistem mesajı: yeni personal order geldi --------------
local function sysmsgLooksLikePersonal(text)
  if type(text) ~= "string" then return false end
  -- İngilizce client: “You have received a new Personal Crafting Order.”
  return text:find("Personal Crafting Order", 1, true) ~= nil
end

local sysWatcher = CreateFrame("Frame")
sysWatcher:RegisterEvent("CHAT_MSG_SYSTEM")
sysWatcher:SetScript("OnEvent", function(_, _, msg)
  if not enabled then return end
  if sysmsgLooksLikePersonal(msg) then
    if debugOn then dbg("sysmsg: new personal order") end
    ensureBlizzardUI()
    tryHook()
    hookRootShows()
    hookAPIs()
    armBurstScan("sys")
  end
end)

-- -------------- Slash --------------
SLASH_PORCLOGPO1 = "/porc.logpo"
SlashCmdList["PORCLOGPO"] = function(txt)
  txt = (txt or ""):lower():gsub("^%s*(.-)%s*$","%1")
  if txt=="on" or txt=="1" then
    enabled = true; say("Personal Order (Transaction) logger: |cff00ff00ON|r")
    ensureBlizzardUI()
    tryHook(); hookRootShows(); hookAPIs()
    armBurstScan("on")   -- UI hiç açılmadan da ilk order penceresi için hazır
  elseif txt=="off" or txt=="0" then
    enabled = false; say("Personal Order (Transaction) logger: |cffff5050OFF|r")
    if burstTicker then burstTicker:Cancel(); burstTicker=nil end
  elseif txt=="dbg" then
    debugOn = not debugOn; say("Debug: "..(debugOn and "|cff00ff00ON|r" or "|cffff5050OFF|r"))
  elseif txt=="now" then
    say("Force scan…")
    C_Timer.After(0, function()
      ensureBlizzardUI()
      tryHook(); hookRootShows(); hookAPIs()
      _G.PORC_DoFullScan() -- gürültülü (özet sayıları gösterir)
    end)
  else
    say(("Kullanım: /porc.logpo on|off|dbg|now  (şu an: %s, dbg: %s)"):format(enabled and "ON" or "OFF", debugOn and "ON" or "OFF"))
  end
end

-- -------------- Driver --------------
local driver = CreateFrame("Frame")
driver:RegisterEvent("PLAYER_LOGIN")
driver:RegisterEvent("ADDON_LOADED")
driver:SetScript("OnEvent", function(_, evt, arg1)
  if evt == "PLAYER_LOGIN" then
    say("Personal Order (Transaction) logger: |cff00ff00ON|r")
    ensureBlizzardUI()
    tryHook(); hookRootShows(); hookAPIs()
    armBurstScan("login")  -- kullanıcı hızlıca order ekranını açarsa ilkini kaçırma
  elseif evt == "ADDON_LOADED" and (arg1=="Blizzard_Professions" or arg1=="Blizzard_ProfessionsCustomerOrders") then
    tryHook(); hookRootShows()
  end
end)
