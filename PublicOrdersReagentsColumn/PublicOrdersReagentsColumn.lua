-- PublicOrdersReagentsColumn.lua — v474.4.0 (Personal extended highlights)
--
-- New personal tab highlights:
--   Spark crafts:
--     • Spark + All reagents at MAX quality + commission >= 2000g  → Green
--     • Spark + ONLY 20x Acuity missing (others MAX quality) + commission >= 3500g → Green
--   Heraldry crafts:
--     • Heraldry + All reagents present (quality DOESN'T matter) + commission >= 2000g → Green
--     • Heraldry + ONLY 20x Acuity missing (others present; quality DOESN'T matter) + commission >= 3500g → Green
--   Neither Spark nor Heraldry:
--     • All reagents present (quality DOESN'T matter) + commission >= 1000g → Green
--
-- Also kept: Spark/Heraldry never missing in personal HQ-missing logic; decline details; gc handling.

local addonName, addon = ...

local rewardIconsPrimary, rewardIconsDuplicate = {}, {}
local reagentIconsPrimary, reagentIconsDuplicate = {}, {}
local textFieldsPrimary, textFieldsDuplicate = {}, {}
local errorTexturesPrimary, errorTexturesDuplicate = {}, {}
local priorityTexturesPrimary, priorityTexturesDuplicate = {}, {}
local patronTexturesPrimary, patronTexturesDuplicate = {}, {}
local personalTexturesPrimary, personalTexturesDuplicate = {}, {}

addon = addon or {}
addon._porcFactionByGUID   = addon._porcFactionByGUID   or {}
addon._porcFactionPending  = addon._porcFactionPending  or {}
addon._porcOrderMetaByID   = addon._porcOrderMetaByID   or {}

-- === Per-Tab Config Helpers ===
local function PORC_TabKey(self)
  local t = self.orderType
  if t == Enum.CraftingOrderType.Public then return "public"
  elseif t == Enum.CraftingOrderType.Guild then return "guild"
  elseif t == Enum.CraftingOrderType.Personal then return "personal"
  elseif t == Enum.CraftingOrderType.Npc or t == Enum.CraftingOrderType.Patron then return "patron"
  else return "other" end
end

local function PORC_GetTabConfig(self)
  addon.db = addon.db or { global = {} }
  addon.db.global = addon.db.global or {}
  addon.db.global.perTab = addon.db.global.perTab or {}

  local key = PORC_TabKey(self)
  local cfg = addon.db.global.perTab[key]
  if not cfg then
    cfg = {}
    addon.db.global.perTab[key] = cfg
  end

  if cfg.increasedPadding == nil then
    cfg.increasedPadding = addon.db.global.increasedPadding or 0
  end
  if cfg.showMissingCost == nil then
    cfg.showMissingCost = true
  end

  return cfg
end
-- === /Per-Tab Config Helpers ===

-- Rank-3 (en yüksek kalite) fiyatı döndürür; yoksa nil.
local function PORC_GetHighestQualityPrice(reagentData)
  if not addon.PORC_HasAuctionator or not addon.PORC_HasAuctionator() then return nil end
  if not reagentData then return nil end

  local function getPrice(itemID)
    if addon.PORC_GetPriceByItemID then
      return addon.PORC_GetPriceByItemID(itemID)
    end
    if not itemID then return nil end
    local ok, price = pcall(Auctionator.API.v1.GetAuctionPriceByItemID, "NoMatsNoMake", itemID)
    if ok and type(price) == "number" then
      return price
    end
    return nil
  end

  if reagentData._porcBestItemID then
    local bestPrice = getPrice(reagentData._porcBestItemID)
    if bestPrice then return bestPrice end
  end

  if not reagentData.reagents or #reagentData.reagents == 0 then return nil end

  local bestIndex, bestQ = nil, -1
  for i, choice in ipairs(reagentData.reagents) do
    local q = choice.quality or -1
    if q > bestQ then bestQ, bestIndex = q, i end
  end
  if not bestIndex or not reagentData.reagents[bestIndex] then return nil end -- guard: boş liste

  local choice = reagentData.reagents[bestIndex]
  if not choice or not choice.itemID then return nil end

  return getPrice(choice.itemID)
end

-- Patron vurgusu için sabitler
local ACUITY_ITEM_ID = 210814 -- Artisan's Acuity
local GLIMMER_IDS = {
  [228725] = true, [228733] = true, [228729] = true, [228737] = true,
  [228735] = true, [228731] = true, [228727] = true, [228739] = true,
}
local FLICKER_IDS = {
  [228724] = true, [228734] = true, [228738] = true, [228732] = true,
  [228726] = true, [228730] = true, [228728] = true, [228736] = true,
}
local PATRON_MIN_ACUITY = 1
local PATRON_ACUITY_UNIT_BUDGET = 150 * 10000 -- 150g (copper)

-- =====================================================================
-- Personal Orders helpers are now split into Personal/PersonalOrders.lua
-- We bind local aliases here to minimize changes below.
-- =====================================================================
local PORC_GetOrderCustomerGUID           = addon.personal.GetOrderCustomerGUID
local PORC_GetFactionFromGUID             = addon.personal.GetFactionFromGUID
local PORC_GetSenderNameFromOrder         = addon.personal.GetSenderNameFromOrder
local PORC_OppositeFaction                = addon.personal.OppositeFaction
local PORC_GetFactionFromOrderFlags       = addon.personal.GetFactionFromOrderFlags
local PORC_RequestFactionViaWhisper       = addon.personal.RequestFactionViaWhisper
local PORC_RefreshVisibleSenderLabels     = addon.personal.RefreshVisibleSenderLabels
local PORC_GetFactionSmart                = addon.personal.GetFactionSmart
local PORC_CopyProvidedReagents           = addon.personal.CopyProvidedReagents
local PORC_RecordOrderMeta                = addon.personal.RecordOrderMeta
local PORC_GetItemNameSafe                = addon.personal.GetItemNameSafe
local PORC_IsSparkItemID                  = addon.personal.IsSparkItemID
local PORC_IsHeraldryItemID               = addon.personal.IsHeraldryItemID
local PORC_IsNeverMissingItemID           = addon.personal.IsNeverMissingItemID
local PORC_ComputePersonalMissingHQ       = addon.personal.ComputePersonalMissingHQ
local PORC_OrderHasSpark                  = addon.personal.OrderHasSpark
local PORC_OrderHasHeraldry               = addon.personal.OrderHasHeraldry
local PORC_AllReagentsPresent_AnyQuality  = addon.personal.AllReagentsPresent_AnyQuality
local PORC_IsOnlyAcuityMissing_AnyQuality = addon.personal.IsOnlyAcuityMissing_AnyQuality
local PORC_GetCommissionCopper            = addon.personal.GetCommissionCopper
local PORC_AllRequiredPresent_HQ          = addon.personal.AllRequiredPresent_HQ
local PORC_IsOnlyAcuityMissing_HQ         = addon.personal.IsOnlyAcuityMissing_HQ
local PORC_ShouldGreenHighlight           = addon.personal.ShouldGreenHighlight
local PORC_GetPersonalOrderQualityPrefix  = addon.personal.GetPersonalOrderQualityPrefix

-- === Render ===
local function showGeneric(self, orders, browseType, offset, isSorted)
  local rewardIcons = rewardIconsPrimary
  local reagentIcons = reagentIconsPrimary
  local textFields = textFieldsPrimary
  local errorTextures = errorTexturesPrimary
  local priorityTextures = priorityTexturesPrimary
  local patronTextures = patronTexturesPrimary
  local personalTextures = personalTexturesPrimary
  if self == ProfessionsFrame.OrdersPageOffline then
    rewardIcons = rewardIconsDuplicate
    reagentIcons = reagentIconsDuplicate
    textFields = textFieldsDuplicate
    errorTextures = errorTexturesDuplicate
    priorityTextures = priorityTexturesDuplicate
    patronTextures = patronTexturesDuplicate
    personalTextures = personalTexturesDuplicate
  end

  for _, r in pairs(reagentIcons) do for _, s in pairs(r) do s:Hide() end end
  for _, r in pairs(rewardIcons) do for _, s in pairs(r) do s:Hide() end end

  if self.orderType == Enum.CraftingOrderType.Public then
    for t in pairs(textFields) do t:Show() end
  end

  for t in pairs(errorTextures) do t:Hide() end
  for t in pairs(priorityTextures) do t:Hide() end
  for t in pairs(patronTextures)  do t:Hide()  end
  for t in pairs(personalTextures) do t:Hide() end

  if browseType ~= 1 then return end

  local rows = self.BrowseFrame.OrderList.ScrollBox:GetView().frames

  for _, row in ipairs(rows) do
    local skillLineAbilityID = row.rowData.option.skillLineAbilityID
    local recipeInfo = C_TradeSkillUI.GetRecipeInfoForSkillLineAbility(skillLineAbilityID)
    local errorTexture = row.ErrorTexture or row:CreateTexture(nil, "OVERLAY")
    row.ErrorTexture = errorTexture
    errorTexture:SetPoint("TOPLEFT", row, "TOPLEFT")
    errorTexture:SetPoint("BOTTOMRIGHT", row, "BOTTOMRIGHT")
    errorTextures[errorTexture] = true
    errorTexture:Hide()
    errorTexture:SetBlendMode("ADD")
    errorTexture:SetColorTexture(1, 0, 0, 0.15)
    if not recipeInfo.learned then errorTexture:Show() end
  end

  -- Public tab: reagent fiyat/ikon yok, eski etiketleri gizle
  if self.orderType == Enum.CraftingOrderType.Public then
    for _, row in ipairs(rows) do
      local c = row.cells and row.cells[4]
      if c and c._porcMissingCostFS then c._porcMissingCostFS:Hide() end
    end
    return
  end

  -- Sütun genişlikleri
  local columns = self.tableBuilder:GetColumns()
  local commissionColumn, reagentColumn = columns[3], columns[4]
  commissionColumn.fixedWidth = 100
  reagentColumn.fixedWidth   = 130
  self.tableBuilder:Arrange()

  local cfg = PORC_GetTabConfig(self)
  local padding = cfg.increasedPadding or 0

  for rowID, row in ipairs(rows) do
    if padding then
      row:SetHeight(row:GetHeight() + padding)
      if rowID > 1 then
        local a,b,c,d,e = row:GetPoint()
        row:SetPoint(a,b,c,d,e - (padding * (rowID-1)))
      end
    end

    if not rewardIcons[rowID] then rewardIcons[rowID] = {} end
    if not reagentIcons[rowID] then reagentIcons[rowID] = {} end

    -- Rewards
    local cell = row.cells[3]
    if not cell.RewardIcon then return end
    local rewards = cell.rowData.option.npcOrderRewards
    local acuityValue = 0
    for idx, reward in ipairs(rewards) do
      local quantity = reward.count
      local itemLink = reward.itemLink
      local rewardItemID = itemLink and tonumber(string.match(itemLink, "item:(%d+)"))
      if     rewardItemID == ACUITY_ITEM_ID then acuityValue = acuityValue + (quantity or 0)
      elseif GLIMMER_IDS[rewardItemID]     then acuityValue = acuityValue + 10 * (quantity or 1)
      elseif FLICKER_IDS[rewardItemID]     then acuityValue = acuityValue +  5 * (quantity or 1) end

      local button = rewardIcons[rowID][idx]
      if not button then
        button = CreateFrame("ItemButton", nil, cell, "ProfessionsCrafterOrderRewardTemplate")
        rewardIcons[rowID][idx] = button
        button:ClearNormalTexture(); button:ClearPushedTexture(); button:ClearHighlightTexture()
      end
      button:SetSize(19+padding, 19+padding)
      button:SetParent(cell)
      if idx == 1 then
        button:SetPoint("TOPRIGHT", cell, "TOPRIGHT", -35, 0)
        cell.RewardIcon:Hide()
      else
        button:SetPoint("TOPRIGHT", rewardIcons[rowID][idx-1], "TOPLEFT")
      end
      button:SetReward(reward)
      button:SetScript("OnClick", function()
        if IsModifiedClick("CHATLINK") and itemLink then
          local item = Item:CreateFromItemLink(itemLink)
          item:ContinueOnItemLoad(function()
            item = Item:CreateFromItemID(item:GetItemID())
            item:ContinueOnItemLoad(function() ChatEdit_InsertLink(item:GetItemLink()) end)
          end)
        end
      end)
    end
    row._porcAcuityEq = acuityValue

    -- Sender/Faction etiketi — Personal tab
    do
      if self.orderType == Enum.CraftingOrderType.Personal then
        local commCell = row.cells[3]
        local order    = commCell and commCell.rowData and commCell.rowData.option
        if order then
          PORC_RecordOrderMeta(order) -- decline sırasında kullanmak için meta önbelleğe al
          local senderName = PORC_GetSenderNameFromOrder(order)
          local faction    = PORC_GetFactionSmart(order)
          if not commCell._porcSenderFS then
            commCell._porcSenderFS = commCell:CreateFontString(nil, "OVERLAY", "GameFontHighlightLarge")
            commCell._porcSenderFS:SetJustifyH("RIGHT")
          end
          local fs = commCell._porcSenderFS
          fs:ClearAllPoints()
          if commCell.TipMoneyDisplayFrame then
            fs:SetPoint("TOPRIGHT", commCell.TipMoneyDisplayFrame, "BOTTOMRIGHT", 0, -2)
          else
            fs:SetPoint("TOPRIGHT", commCell, "BOTTOMRIGHT", 0, -2)
          end
          local fnt, fsize, fflags = GameFontHighlightLarge:GetFont()
          fs:SetFont(fnt, math.floor((fsize or 14) * 1.5 + 0.5), fflags)
          local facTxt  = faction or "?"
          local nameTxt = senderName or "Unknown"
          local qualityPrefix = "Nodata"
          if order.orderType == Enum.CraftingOrderType.Personal then
            local prefix = PORC_GetPersonalOrderQualityPrefix(order)
            if type(prefix) == "string" and prefix ~= "" then
              qualityPrefix = prefix
            end
          end
          fs:SetText(string.format("%s - %s (%s)", qualityPrefix, nameTxt, facTxt))
          fs:Show()
          if not faction then
            local guid = PORC_GetOrderCustomerGUID(order)
            PORC_RequestFactionViaWhisper(guid)
          end
        end
      else
        local commCell = row.cells[3]
        if commCell and commCell._porcSenderFS then commCell._porcSenderFS:Hide() end
      end
    end

    -- Reagents / missing cost
    cell = row.cells[4]
    local orderOpt = cell.rowData.option
    PORC_RecordOrderMeta(orderOpt) -- güvence
    local textField = cell.Text
    textField:Hide(); textFields[textField] = true
    if cell._porcMissingCostFS then cell._porcMissingCostFS:Hide() end

    -- Personal için: tüm reagentlar gönderilmiş olsa bile en yüksek kalite eksiği "missing" olarak say
    local shouldShowMissingBlock = (self.orderType == Enum.CraftingOrderType.Personal) or (orderOpt.reagentState ~= Enum.CraftingOrderReagentsType.All)
    if shouldShowMissingBlock then
      local recipeSchematic = C_TradeSkillUI.GetRecipeSchematic(orderOpt.spellID, orderOpt.isRecraft)
      local reagents = recipeSchematic and recipeSchematic.reagentSlotSchematics or {}

      -- sadece gerekli slotlar ve KİŞİSELDE: yüksek kalite eksiğini hesapla
      for i = #reagents, 1, -1 do
        local reagentData = reagents[i]
        if not reagentData.required or not reagentData.reagents or #reagentData.reagents == 0 then
          table.remove(reagents, i)
        else
          if self.orderType == Enum.CraftingOrderType.Personal then
            -- En yüksek kalite entry'yi bul
            local bestIndex, bestQ = nil, -1
            for bi, choice in ipairs(reagentData.reagents) do
              local q = choice.quality or -1
              if q > bestQ then bestQ, bestIndex = q, bi end
            end
            if not bestIndex then bestIndex = #reagentData.reagents end
            local bestChoice = reagentData.reagents[bestIndex]
            local bestItemID = bestChoice and bestChoice.itemID

            -- SPARK/HERALDRY slotlarını asla eksik sayma
            if PORC_IsNeverMissingItemID(bestItemID) then
              table.remove(reagents, i)
            else
              -- Bu itemID için sağlanan miktarı topla
              local providedBest = 0
              if orderOpt.reagents and bestItemID then
                for _, provided in ipairs(orderOpt.reagents) do
                  local pid = provided and provided.reagent and provided.reagent.itemID
                  if pid == bestItemID then
                    local pqty = provided.quantity or (provided.reagent and provided.reagent.quantity) or provided.quantityRequired or 0
                    if type(pqty) ~= "number" then pqty = tonumber(pqty) or 0 end
                    providedBest = providedBest + pqty
                  end
                end
              end

              local reqQty = tonumber(reagentData.quantityRequired) or 0
              local missingQty = math.max(0, reqQty - providedBest)

              if missingQty <= 0 then
                table.remove(reagents, i) -- en yüksek kalite tam sağlanmış → bu slotu gösterme
              else
                reagentData._porcMissingOverrideQty = missingQty
                reagentData._porcBestItemID = bestItemID
              end
            end
          else
            -- Diğer tablar: eski mantık (herhangi bir kalite sağlanmışsa kaldır)
            local found = false
            for _, choice in pairs(reagentData.reagents) do
              for _, provided in ipairs(orderOpt.reagents or {}) do
                if provided.reagent and (provided.reagent.itemID == choice.itemID) then found = true; break end
              end
              if found then break end
            end
            if found then table.remove(reagents, i) end
          end
        end
      end

      local missingMatsTotal = 0
      for idx, reagentData in ipairs(reagents) do
        local button = reagentIcons[rowID][idx]
        if not button then
          button = CreateFrame("ItemButton", nil, cell, "ProfessionsCrafterOrderRewardTemplate")
          reagentIcons[rowID][idx] = button
          button:ClearNormalTexture(); button:ClearPushedTexture(); button:ClearHighlightTexture()
          button.noProfessionQualityOverlay = true
        end
        button:SetSize(math.max(10, math.floor((19 + (padding or 0)) / 2)), math.max(10, math.floor((19 + (padding or 0)) / 2)))
        button:SetParent(cell)
        reagentIcons[rowID][idx] = button
        button.Count:SetScale(orderOpt.quantityRequired and orderOpt.quantityRequired > 99 and 0.65 or 0.8)
        if idx == 1 then button:SetPoint("TOPLEFT", textField, "TOPLEFT") else button:SetPoint("TOPLEFT", reagentIcons[rowID][idx-1], "TOPRIGHT") end

        local displayQty = reagentData._porcMissingOverrideQty or reagentData.quantityRequired or 0
        local linkItemID = reagentData._porcBestItemID or (reagentData.reagents and reagentData.reagents[1] and reagentData.reagents[1].itemID)
        button:SetReward({count = displayQty, itemLink = linkItemID and ("|cff0070dd|Hitem:"..linkItemID.."|h[]|h|r") or nil})

        do
          local unitPrice
          if self.orderType == Enum.CraftingOrderType.Personal then
            unitPrice = PORC_GetHighestQualityPrice(reagentData)
          else
            unitPrice = addon.PORC_GetCheapestChoicePrice(reagentData)
          end
          local qty = tonumber(displayQty) or 0
          if unitPrice then missingMatsTotal = missingMatsTotal + unitPrice * qty end

          button:SetScript("OnEnter", function(selfBtn)
            GameTooltip:SetOwner(selfBtn, "ANCHOR_RIGHT")
            GameTooltip:SetText("Missing reagent")
            if unitPrice then
              GameTooltip:AddLine(" ")
              GameTooltip:AddDoubleLine("AH (adet)", addon.PORC_MoneyString(unitPrice))
              GameTooltip:AddDoubleLine("Eksik adet", tostring(qty))
              GameTooltip:AddDoubleLine("Toplam", addon.PORC_MoneyString(unitPrice * qty))
            else
              if addon.PORC_HasAuctionator() then
                GameTooltip:AddLine("Auctionator: fiyat bulunamadı", 1, 0.2, 0.2)
              else
                GameTooltip:AddLine("Auctionator yok", 1, 0.2, 0.2)
              end
            end
            GameTooltip:Show()
          end)
          button:SetScript("OnLeave", GameTooltip_Hide)
        end

        button:SetScript("OnClick", function()
          if IsModifiedClick("CHATLINK") and linkItemID then
            local item = Item:CreateFromItemID(linkItemID)
            item:ContinueOnItemLoad(function() ChatEdit_InsertLink(item:GetItemLink()) end)
          end
        end)
      end

      do
        local container = cell
        local costFS = container._porcMissingCostFS
        if not costFS then
          costFS = container:CreateFontString(nil, "OVERLAY", "GameFontHighlightLarge")
          container._porcMissingCostFS = costFS
          costFS:SetJustifyH("LEFT"); costFS:SetWordWrap(false)
        end
        costFS:ClearAllPoints()
        local firstButton = reagentIcons[rowID] and reagentIcons[rowID][1]
        if firstButton and firstButton:IsShown() then
          costFS:SetPoint("TOPLEFT", firstButton, "BOTTOMLEFT", 0, -2)
        else
          costFS:SetPoint("TOPLEFT", textField, "BOTTOMLEFT", 0, -2)
        end
        if (cfg.showMissingCost ~= false) and missingMatsTotal and missingMatsTotal > 0 then
          costFS:SetText(addon.PORC_MoneyString(missingMatsTotal))
          costFS:Show()
        else
          costFS:Hide()
        end
      end

      -- Patron mavi vurgusu (kişiselde uygulanmaz)
      do
        local isPatron = (self.orderType == Enum.CraftingOrderType.Npc) or (self.orderType == Enum.CraftingOrderType.Patron)
        local acuityEq = row._porcAcuityEq or 0
        if isPatron and missingMatsTotal and (acuityEq >= PATRON_MIN_ACUITY)
           and (missingMatsTotal <= acuityEq * PATRON_ACUITY_UNIT_BUDGET)
           and ((not row.ErrorTexture) or (not row.ErrorTexture:IsShown())) then
          local tex = row.PatronTexture or row:CreateTexture(nil, "OVERLAY")
          row.PatronTexture = tex
          tex:SetPoint("TOPLEFT", row, "TOPLEFT"); tex:SetPoint("BOTTOMRIGHT", row, "BOTTOMRIGHT")
          patronTextures[tex] = true
          tex:SetBlendMode("ADD"); tex:SetColorTexture(0, 0.6, 1, 0.18)
          tex:Show()
        end
      end

        -- >>> Personal özel yeşil vurgular (module’a delege) <<<
        if self.orderType == Enum.CraftingOrderType.Personal then
          local commissionCopper = PORC_GetCommissionCopper(orderOpt, row.cells and row.cells[3])
          local highlight = PORC_ShouldGreenHighlight(orderOpt, commissionCopper)

          if highlight and ((not row.ErrorTexture) or (not row.ErrorTexture:IsShown())) then
            local tex = row.PersonalTexture or row:CreateTexture(nil, "OVERLAY")
            row.PersonalTexture = tex
            tex:SetPoint("TOPLEFT", row, "TOPLEFT")
            tex:SetPoint("BOTTOMRIGHT", row, "BOTTOMRIGHT")
            personalTextures[tex] = true
            tex:SetBlendMode("ADD")
            tex:SetColorTexture(0, 1, 0, 0.22)
            tex:Show()
          end
        end

    else -- tüm malzemeler sağlanmış VE kişisel değil
      do
        local container = row.cells and row.cells[4]
        if container and container._porcMissingCostFS then container._porcMissingCostFS:Hide() end
      end
      local showBlue = false
      do
        local isPatron = (self.orderType == Enum.CraftingOrderType.Npc) or (self.orderType == Enum.CraftingOrderType.Patron)
        local acuityEq = row._porcAcuityEq or 0
        if isPatron and (acuityEq >= PATRON_MIN_ACUITY) and ((not row.ErrorTexture) or (not row.ErrorTexture:IsShown())) then
          local tex = row.PatronTexture or row:CreateTexture(nil, "OVERLAY")
          row.PatronTexture = tex
          tex:SetPoint("TOPLEFT", row, "TOPLEFT"); tex:SetPoint("BOTTOMRIGHT", row, "BOTTOMRIGHT")
          patronTextures[tex] = true
          tex:SetBlendMode("ADD"); tex:SetColorTexture(0, 1, 0, 0.18)
          tex:Show(); showBlue = true
        end
      end
      if (not showBlue) and ((not row.ErrorTexture) or (not row.ErrorTexture:IsShown())) then
        local priorityTexture = row.PriorityTexture or row:CreateTexture(nil, "OVERLAY")
        row.PriorityTexture = priorityTexture
        priorityTexture:SetPoint("TOPLEFT", row, "TOPLEFT"); priorityTexture:SetPoint("BOTTOMRIGHT", row, "BOTTOMRIGHT")
        priorityTextures[priorityTexture] = true
        priorityTexture:SetBlendMode("ADD"); priorityTexture:SetColorTexture(0, 1, 0, 0.15)
        priorityTexture:Show()
      end
    end
  end
end

EventUtil.ContinueOnAddOnLoaded("Blizzard_Professions", function()
  hooksecurefunc(ProfessionsFrame.OrdersPage, "ShowGeneric", showGeneric)
  RunNextFrame(function() hooksecurefunc(ProfessionsFrame.OrdersPageOffline, "ShowGeneric", showGeneric) end)

  hooksecurefunc(ProfessionsCrafterTableCellCommissionMixin, "Populate", function(self, rowData, dataIndex)
    if ProfessionsFrame.OrdersPage.browseType ~= 1 then return end
    local goldButton   = self.TipMoneyDisplayFrame.GoldDisplay
    local silverButton = self.TipMoneyDisplayFrame.SilverDisplay
    local copperButton = self.TipMoneyDisplayFrame.CopperDisplay
    if ProfessionsFrame.OrdersPage.orderType ~= 3 then
      goldButton:SetPoint("RIGHT", silverButton, "RIGHT", -36, 0)
      if self._porcSenderFS then self._porcSenderFS:Hide() end
      return
    end
    silverButton:Hide(); goldButton:SetPoint("RIGHT", copperButton, "RIGHT", 0, 0)

    do
      local order = rowData and rowData.option
      if order then
        PORC_RecordOrderMeta(order)
        local senderName = PORC_GetSenderNameFromOrder(order)
        local faction    = PORC_GetFactionSmart(order)
        if not self._porcSenderFS then
          self._porcSenderFS = self:CreateFontString(nil, "OVERLAY", "GameFontHighlightLarge")
          self._porcSenderFS:SetJustifyH("RIGHT")
        end
        local fs = self._porcSenderFS
        fs:ClearAllPoints(); fs:SetPoint("TOPRIGHT", self.TipMoneyDisplayFrame, "BOTTOMRIGHT", 0, -2)
        local fnt, fsize, fflags = GameFontHighlightLarge:GetFont()
        fs:SetFont(fnt, math.floor((fsize or 14) * 1.5 + 0.5), fflags)
        local facTxt  = faction or "?"
        local nameTxt = senderName or "Unknown"
        local qualityPrefix = "Nodata"
        if order.orderType == Enum.CraftingOrderType.Personal then
          local prefix = PORC_GetPersonalOrderQualityPrefix(order)
          if type(prefix) == "string" and prefix ~= "" then
            qualityPrefix = prefix
          end
        end
        fs:SetText(string.format("%s - %s (%s)", qualityPrefix, nameTxt, facTxt))
        fs:Show()
        if not faction then
          local guid = PORC_GetOrderCustomerGUID(order)
          PORC_RequestFactionViaWhisper(guid)
        end
      end
    end
  end)

  -- DECLINE WHISPER HOOK
  if C_CraftingOrders and C_CraftingOrders.RejectOrder then
    hooksecurefunc(C_CraftingOrders, "RejectOrder", function(orderID, crafterNote, profession)
      local meta = addon._porcOrderMetaByID and addon._porcOrderMetaByID[orderID]
      if not meta then return end

      local faction = meta.faction or (meta.guid and addon._porcFactionByGUID[meta.guid])
      local sender  = meta.sender or "?"
      local target, tag
      if faction == "Alliance" then target, tag = "Schazz", "ally" end
      if faction == "Horde"   then target, tag = "Schenol", "horde" end
      if faction == "gc"      then target, tag = "Schenol", "gc" end
      if not target then target, tag = "Schenol", "gc" end

      local detail = ""
      if meta.orderType == Enum.CraftingOrderType.Personal then
        local wrong = PORC_ComputePersonalMissingHQ(meta)
        if #wrong > 0 then
          local segs = {}
          for _, e in ipairs(wrong) do
            table.insert(segs, string.format("%d x %s", e.qty, e.name or (e.itemID and ("#"..e.itemID)) or "?"))
          end
          detail = " - " .. table.concat(segs, " - ")
        end
      end

      local msg = string.format("iptal - %s - %s%s", tostring(sender), tostring(tag), detail)
      SendChatMessage(msg, "WHISPER", nil, target)
    end)
  end
end)

-- Expiration cell
PublicOrdersReagentsColumnProfessionsCrafterTableCellExpirationMixin = CreateFromMixins(TableBuilderCellMixin)

function PublicOrdersReagentsColumnProfessionsCrafterTableCellExpirationMixin:Populate(rowData, dataIndex)
  local order = rowData.option
  local remainingTime = Professions.GetCraftingOrderRemainingTime(order.expirationTime)
  local seconds = remainingTime >= 60 and remainingTime or 60
  self.remainingTime = seconds
  local timeText = Professions.OrderTimeLeftFormatter:Format(seconds)
  if seconds <= Constants.ProfessionConsts.PUBLIC_CRAFTING_ORDER_STALE_THRESHOLD then
    timeText = ERROR_COLOR:WrapTextInColorCode(timeText)
  end
  ProfessionsTableCellTextMixin.SetText(self, timeText)
end

function PublicOrdersReagentsColumnProfessionsCrafterTableCellExpirationMixin:OnEnter()
  self:GetParent().HighlightTexture:Show()
  GameTooltip:SetOwner(self, "ANCHOR_RIGHT")
  local noSeconds = true
  GameTooltip_AddNormalLine(GameTooltip, AUCTION_HOUSE_TOOLTIP_DURATION_FORMAT:format(SecondsToTime(self.remainingTime, noSeconds)))
  if self.remainingTime <= Constants.ProfessionConsts.PUBLIC_CRAFTING_ORDER_STALE_THRESHOLD and self.rowData.option.orderType == Enum.CraftingOrderType.Public then
    GameTooltip_AddBlankLineToTooltip(GameTooltip)
    GameTooltip_AddNormalLine(GameTooltip, PROFESSIONS_ORDER_ABOUT_TO_EXPIRE)
  end
  GameTooltip:Show()
end

function PublicOrdersReagentsColumnProfessionsCrafterTableCellExpirationMixin:OnLeave()
  self:GetParent().HighlightTexture:Hide()
  GameTooltip:Hide()
end
