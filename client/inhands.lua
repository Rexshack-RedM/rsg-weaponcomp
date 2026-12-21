local RSGCore = exports['rsg-core']:GetCoreObject()

local UNARMED = `WEAPON_UNARMED`
local reloadingWeapon = false

local function isArmed(wHash)
    return wHash and wHash ~= 0 and wHash ~= UNARMED
end

--- Guns currently held, one entry per hand: { slot, serial, hash, entity }.
--- Dual wielding two pistols (even the same model) gives two entries, each with its own weapon object,
--- so a skin is never applied to, or cleared from, the wrong gun.
local function getHeldGuns(ped)
    local guns = {}
    local equipped = exports['rsg-weapons']:EquippedWeapons() or {}
    for _, v in ipairs(equipped) do
        local ent = GetCurrentPedWeaponEntityIndex(ped, v.slot)
        local obj = ent and ent ~= 0 and GetObjectIndexFromEntityIndex(ent) or 0
        if obj ~= 0 and DoesEntityExist(obj) then
            guns[#guns + 1] = { slot = v.slot, serial = v.id, hash = v.hash or joaat(v.name), entity = obj }
        end
    end
    if #guns == 0 then
        -- not tracked by rsg-weapons (bows, melee, rifles): the single held weapon, looked up by hash as before
        local wHash = GetPedCurrentHeldWeapon(ped)
        if isArmed(wHash) then
            local ent = GetCurrentPedWeaponEntityIndex(ped, 0)
            local obj = ent and ent ~= 0 and GetObjectIndexFromEntityIndex(ent) or 0
            guns[1] = { slot = 0, serial = exports['rsg-weapons']:weaponInHands()[wHash] or tostring(wHash), hash = wHash, entity = obj }
        end
    end
    return guns
end

local function gunsSignature(guns)
    local parts = {}
    for _, g in ipairs(guns) do parts[#parts + 1] = g.slot .. ':' .. tostring(g.serial) end
    return table.concat(parts, '|')
end

local function attachComponent(ped, gun, compHash)
    if compHash == 0 then return end
    local mdl = GetWeaponComponentTypeModel(compHash)
    local loaded = mdl and mdl ~= 0 and pcall(RSGCore.Functions.RequestModel, mdl, 1000)

    if gun.entity and gun.entity ~= 0 then
        GiveWeaponComponentToEntity(gun.entity, compHash, gun.hash, true)
    else
        GiveWeaponComponentToEntity(ped, compHash, gun.hash, true)
    end
    -- ApplyShopItemToPed is ped-wide and cannot target a hand, so only use it for the right-hand gun
    if gun.slot == 0 then ApplyShopItemToPed(ped, compHash, true, true, true) end

    if loaded then SetModelAsNoLongerNeeded(mdl) end
end

local function clearAllComponents(ped, gun, available)
    for _, list in pairs(available) do
        for _, comp in ipairs(list) do
            if gun.entity and gun.entity ~= 0 then
                RemoveWeaponComponentFromWeaponObject(gun.entity, joaat(comp))
            elseif gun.slot == 0 then
                RemoveWeaponComponentFromPed(ped, joaat(comp), gun.hash)
            end
        end
    end
end

--- Saved modifications plus the factory part for every structural slot that wasn't modified,
--- so the weapon never ends up without its wood stock/grip/barrel after the clear.
local function buildLoadout(available, saved)
    local loadout = {}
    for cat, list in pairs(available) do
        if saved[cat] then
            loadout[cat] = saved[cat]
        elseif WeaponComp.IsFactoryCategory(cat) and list[1] then
            loadout[cat] = list[1]
        end
    end
    return loadout
end

local function applyLoadout(ped, gun, loadout, finishesOnly)
    for _, cat in ipairs(WeaponComp.SortedKeys(loadout)) do
        if not finishesOnly or WeaponComp.Priority(cat) >= 20 then
            attachComponent(ped, gun, joaat(loadout[cat]))
            if WeaponComp.Priority(cat) >= 20 then Wait(25) end
        end
    end
    Citizen.InvokeNative(0x76A18844E743BF91, ped) -- refresh ped visuals
end

local function stillHeld(ped, gun)
    local ent = GetCurrentPedWeaponEntityIndex(ped, gun.slot)
    if gun.entity == 0 then return GetPedCurrentHeldWeapon(ped) == gun.hash end
    return ent and ent ~= 0 and GetObjectIndexFromEntityIndex(ent) == gun.entity or false
end

local function reloadGun(ped, gun, force)
    local weaponName = GetWeaponNameFromHash(gun.hash)
    local p = promise.new()
    RSGCore.Functions.TriggerCallback('rsg-weaponcomp:server:getPlayerWeaponComponents', function(result)
        p:resolve(result)
    end, gun.serial, weaponName)
    local result = Citizen.Await(p)

    local saved = result and result.components or {}
    if (not next(saved) and not force) or not stillHeld(ped, gun) or not HasPedGotWeapon(ped, gun.hash, false, false) then return end

    local available = GetAvailableComponents(weaponName, gun.hash)
    local loadout = buildLoadout(available, saved)

    clearAllComponents(ped, gun, available)
    Wait(150)
    applyLoadout(ped, gun, loadout)

    -- finishes sometimes don't stick on the first pass; re-apply them a few times
    for _ = 1, 3 do
        Wait(500)
        if not stillHeld(ped, gun) then break end
        applyLoadout(ped, gun, loadout, true)
    end
end

--- force = true re-applies even when nothing is saved (after a reset, to strip old parts)
AddEventHandler('rsg-weaponcomp:client:reloadWeapon', function(force)
    if reloadingWeapon then return end
    reloadingWeapon = true

    local ped = PlayerPedId()
    if not isArmed(GetPedCurrentHeldWeapon(ped)) then reloadingWeapon = false return end

    Wait(500) -- let rsg-weapons finish registering the weapon(s)
    -- right hand first, then left hand, each with its own serial and weapon object
    for _, gun in ipairs(getHeldGuns(ped)) do
        reloadGun(ped, gun, force)
    end
    reloadingWeapon = false
end)
RegisterNetEvent('rsg-weaponcomp:client:reloadWeapon')

-- Re-apply components whenever the held weapon(s) change, including the off-hand gun of a dual wield
CreateThread(function()
    local lastSig
    while true do
        Wait(500)
        local ped = PlayerPedId()
        if isArmed(GetPedCurrentHeldWeapon(ped)) then
            local sig = gunsSignature(getHeldGuns(ped))
            if sig ~= lastSig then
                lastSig = sig
                TriggerEvent('rsg-weaponcomp:client:reloadWeapon')
            end
        else
            lastSig = nil
        end
    end
end)

----------------------------------------
-- Scope
----------------------------------------
local SCOPE_ANIM = { dict = 'mech_inspection@weapons@longarms@rifle_bolt_action@base', clip = 'aim_enter', duration = 2000 }

local function playScopeAnim(ped)
    if not pcall(RSGCore.Functions.RequestAnimDict, SCOPE_ANIM.dict, 2000) then return end
    TaskPlayAnim(ped, SCOPE_ANIM.dict, SCOPE_ANIM.clip, 8.0, -8.0, SCOPE_ANIM.duration, 0, 0, false, false, false)
    RemoveAnimDict(SCOPE_ANIM.dict)
end

local function getSavedScope(serial)
    for _, item in pairs(RSGCore.Functions.GetPlayerData().items or {}) do
        if item.info and tostring(item.info.serie) == tostring(serial) then
            return item.info.componentshash and item.info.componentshash.SCOPE
        end
    end
end

local function toggleScope(equip)
    local ped = PlayerPedId()
    local wHash = GetPedCurrentHeldWeapon(ped)
    if not isArmed(wHash) then return end

    local serial = exports['rsg-weapons']:weaponInHands()[wHash]
    if not serial then return end

    local scopeName = getSavedScope(serial)
    if not scopeName then return end

    local cbName = equip and 'rsg-weaponcomp:server:equipScope' or 'rsg-weaponcomp:server:unequipScope'
    RSGCore.Functions.TriggerCallback(cbName, function(success)
        if not success or GetPedCurrentHeldWeapon(ped) ~= wHash then return end
        playScopeAnim(ped)
        local ent = GetCurrentPedWeaponEntityIndex(ped, 0)
        local heldEntity = ent and ent ~= 0 and GetObjectIndexFromEntityIndex(ent) or 0
        if equip then
            attachComponent(ped, { slot = 0, hash = wHash, entity = heldEntity }, joaat(scopeName))
        else
            if heldEntity ~= 0 then RemoveWeaponComponentFromWeaponObject(heldEntity, joaat(scopeName))
            else RemoveWeaponComponentFromPed(ped, joaat(scopeName), wHash) end
        end
        RSGCore.Functions.Notify({ title = locale('ui_notify_title'), type = 'success', description = locale(equip and 'cl_scope_equipped_ok' or 'cl_scope_removed_ok') })
    end, serial)
end

RegisterCommand(Config.Commandequipscope, function() toggleScope(true) end, false)
RegisterCommand(Config.Commanddesequipscope, function() toggleScope(false) end, false)
