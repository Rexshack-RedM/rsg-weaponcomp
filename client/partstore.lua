----------------------------------------
-- Part store
-- The game rebuilds a carried gun from its own inventory, where every part is an item stored in a slot of the gun, or of
-- another part (stock tint and magazine belong to the stock). GiveWeaponComponentToEntity(ped) does not find those nested
-- slots, so such parts showed on the bench but not in hand. Same rules as Rockstar's gunsmith script.
----------------------------------------
PartStore = {}

local ADD_REASON = 752097756 -- the reason the game's gunsmith uses
local MAX_DEPTH = 3
local ITEM_HASH, ITEM_SLOT, ITEM_EQUIPPED = 4 * 8, 9 * 8, 10 * 8 -- offsets in an inventory item; its guid comes first

local function native(...) return Citizen.InvokeNative(...) end
local function yes(v) return v == true or v == 1 end
local function int(v) return tonumber(v) or 0 end
local function same(a, b) return (a - b) % 4294967296 == 0 end

local function newBuffer()
    local buffer = DataView.ArrayBuffer(8 * 40)
    for i = 0, 39 do buffer:SetInt64(i * 8, 0) end
    return buffer
end

local categories, slots = {}, {} -- fixed game data, read once

local function categoryOf(item)
    if not categories[item] then
        local info = newBuffer()
        categories[item] = yes(native(0xFE90ABBCBFDC13B2, item, info:Buffer())) and info:GetInt32(8) or 0 -- ItemdatabaseFilloutItemInfo
    end
    return categories[item]
end

--- Slots an item of this category offers to other parts.
local function slotsOf(category)
    if category == 0 then return {} end
    if not slots[category] then
        local list = {}
        for i = 0, int(native(0x44915068579D7710, category, Citizen.ResultAsInteger())) - 1 do -- ItemdatabaseGetHasSlotCount
            local out = newBuffer()
            if yes(native(0x8A9BD0DB7E8376CF, category, i, out:Buffer())) then list[#list + 1] = out:GetInt32(0) end -- ...GetHasSlotInfo
        end
        slots[category] = list
    end
    return slots[category]
end

local function slotFor(category, part)
    for _, slot in ipairs(slotsOf(category)) do
        if yes(native(0x856FF92C57742AE5, part, category, slot)) then return slot end -- ItemdatabaseCanEquipItemOnCategory
    end
end

local function children(inventory, guid)
    local list = {}
    for i = 0, int(native(0xE843D21A8E2498AA, inventory, guid:Buffer(), Citizen.ResultAsInteger())) - 1 do -- InventoryGetChildrenCount
        local item = newBuffer()
        item:SetInt64(ITEM_SLOT, joaat('SLOTID_NONE'))
        if yes(native(0xCD9A485F2B383B44, inventory, guid:Buffer(), i, item:Buffer())) then -- InventoryGetInventoryItemChild
            list[#list + 1] = { guid = item, item = item:GetInt32(ITEM_HASH), slot = item:GetInt32(ITEM_SLOT), equipped = item:GetInt32(ITEM_EQUIPPED) == 1 }
        end
    end
    table.sort(list, function(a, b) return a.equipped and not b.equipped end) -- parts in use before spare ones
    return list
end

--- The gun, or a part on it, that has a slot for this part.
local function findParent(inventory, node, part, depth)
    local slot = slotFor(categoryOf(node.item), part)
    if slot then return node, slot end
    if depth >= MAX_DEPTH then return end
    for _, child in ipairs(children(inventory, node.guid)) do
        local parent, childSlot = findParent(inventory, child, part, depth + 1)
        if parent then return parent, childSlot end
    end
end

local function add(inventory, parent, slot, item)
    local guid = newBuffer()
    return yes(native(0xCB5D11F9508A928D, inventory, guid:Buffer(), parent.guid:Buffer(), item, slot, 1, ADD_REASON)) and guid or nil -- InventoryAddItemWithGuid
end

local function equip(inventory, guid, state)
    return yes(native(0x734311E2852760D0, inventory, guid:Buffer(), state)) -- InventoryEquipItemWithGuid
end

local function remove(inventory, guid)
    return yes(native(0x3E4E811480B3AE79, inventory, guid:Buffer(), 1, joaat('REMOVE_REASON_DEFAULT'))) -- InventoryRemoveInventoryItemWithGuid
end

--- Inventory id and root item of the gun in a hand (0 right, 1 left), nil when the game does not store it.
local function rootOf(ped, hand, weaponHash)
    local guid = newBuffer()
    if not yes(native(0x6929E22158E52265, ped, hand, guid:Buffer())) then return end -- GetPedWeaponGuidAtAttachPoint
    if not yes(native(0xB881CA836CC4B6D4, guid:Buffer())) or categoryOf(weaponHash) == 0 then return end -- InventoryIsGuidValid
    return int(native(0x13D234A2A3F66E63, ped, Citizen.ResultAsInteger())), { guid = guid, item = weaponHash } -- InventoryGetInventoryIdFromPed
end

--- True when the game stores this gun, so Mount/Unmount can be used on it.
function PartStore.Has(ped, hand, weaponHash)
    return rootOf(ped, hand, weaponHash) ~= nil
end

--- Stores the part in its slot and puts it in use. False when it has no place on this gun or the game refuses it.
function PartStore.Mount(ped, hand, weaponHash, compName)
    local inventory, gun = rootOf(ped, hand, weaponHash)
    if not gun then return false end
    local part = joaat(compName)
    local parent, slot = findParent(inventory, gun, part, 0)
    if not parent then return false end

    local guid, others = nil, {}
    for _, child in ipairs(children(inventory, parent.guid)) do
        if same(child.slot, slot) then
            if same(child.item, part) then guid = child.guid else others[#others + 1] = child end
        end
    end
    for _, child in ipairs(others) do
        if child.equipped then equip(inventory, child.guid, false) end
    end
    guid = guid or add(inventory, parent, slot, part)
    if guid then return equip(inventory, guid, true) end

    -- metals and tints: the slot holds one item, so the old one has to leave first
    local previous
    for _, child in ipairs(others) do
        if remove(inventory, child.guid) and (child.equipped or not previous) then previous = child.item end
    end
    guid = add(inventory, parent, slot, part)
    if guid then return equip(inventory, guid, true) end
    local back = previous and add(inventory, parent, slot, previous) -- never leave the slot empty
    if back then equip(inventory, back, true) end
    return false
end

--- Takes these parts off the gun, wherever they are stored on it.
function PartStore.Unmount(ped, hand, weaponHash, compNames)
    local inventory, gun = rootOf(ped, hand, weaponHash)
    if not gun then return end
    local wanted = {}
    for _, name in ipairs(compNames) do wanted[joaat(name) & 0xFFFFFFFF] = true end
    local function clean(node, depth)
        for _, child in ipairs(children(inventory, node.guid)) do
            if wanted[child.item & 0xFFFFFFFF] then remove(inventory, child.guid)
            elseif depth < MAX_DEPTH then clean(child, depth + 1) end
        end
    end
    clean(gun, 0)
end

local offered = {} -- [weapon hash] = { comps, order }

--- Bench list without the options that have no place on this weapon (neither on the gun nor on one of its parts):
--- the display object accepts them, a carried gun never does.
function PartStore.FilterOffered(weaponHash, comps, order)
    if offered[weaponHash] then return offered[weaponHash].comps, offered[weaponHash].order end
    local parents = { [categoryOf(weaponHash)] = true }
    for _, list in pairs(comps) do
        for _, name in ipairs(list) do parents[categoryOf(joaat(name))] = true end
    end
    parents[0] = nil
    local function fits(name)
        for category in pairs(parents) do
            if slotFor(category, joaat(name)) then return true end
        end
        return false
    end

    local keptComps, keptOrder = {}, {}
    for _, entry in ipairs(order) do
        local list = {}
        for _, name in ipairs(comps[entry.cat]) do
            if fits(name) then list[#list + 1] = name end
        end
        -- the first option is the free factory part: keep it first, or a paid part would be taken for it
        local first = comps[entry.cat][1]
        if #list > 0 and WeaponComp.IsFactoryCategory(entry.cat) and list[1] ~= first then
            table.insert(list, 1, first)
        end
        if #list > 0 then
            keptComps[entry.cat] = list
            keptOrder[#keptOrder + 1] = entry
        end
    end
    if #keptOrder == 0 then return comps, order end -- weapon unknown to the item database: show everything
    offered[weaponHash] = { comps = keptComps, order = keptOrder }
    return keptComps, keptOrder
end
