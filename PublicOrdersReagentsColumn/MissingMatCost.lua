local addonName, addon = ...

addon._PORC_priceCache = addon._PORC_priceCache or {}

function addon.PORC_HasAuctionator()
  return Auctionator and Auctionator.API and Auctionator.API.v1 and Auctionator.Database
end

local function _getPriceByItemID(itemID)
  if not addon.PORC_HasAuctionator() then return nil end
  if addon._PORC_priceCache[itemID] ~= nil then
    return addon._PORC_priceCache[itemID] or nil
  end
  local ok, price = pcall(Auctionator.API.v1.GetAuctionPriceByItemID, "NoMatsNoMake", itemID)
  if ok and type(price) == "number" then
    addon._PORC_priceCache[itemID] = price
    return price
  else
    addon._PORC_priceCache[itemID] = false
    return nil
  end
end

function addon.PORC_GetPriceByItemID(itemID)
  if not itemID then return nil end
  return _getPriceByItemID(itemID)
end

-- Bir reagent slotunda birden çok “choice” olabilir (kalite varyantı vb).
function addon.PORC_GetCheapestChoicePrice(reagentData)
  local best
  for _, choice in ipairs(reagentData.reagents or {}) do
    local p = _getPriceByItemID(choice.itemID)
    if p and (not best or p < best) then best = p end
  end
  return best
end

function addon.PORC_MoneyString(n)
  if not n or n <= 0 then return "" end
  return GetMoneyString(math.floor(n), true) -- 12 345g 67s
end
