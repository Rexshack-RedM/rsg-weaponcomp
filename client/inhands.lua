local RSGCore = exports['rsg-core']:GetCoreObject()

local UNARMED = `WEAPON_UNARMED`
local reloadingWeapon = false
local reloadQueued, queuedForce = false, false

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
        -- a holstered pistol stays in this list, so make sure the hand really holds it and not e.g. a rifle
        local _, inHand = GetCurrentPedWeapon(ped, true, v.slot, true)
        local isHeld = inHand and (inHand - (v.hash or joaat(v.name))) % 4294967296 == 0
        if isHeld and obj ~= 0 and DoesEntityExist(obj) then
            guns[#guns + 1] = { slot = v.slot, serial = v.id, hash = v.hash or joaat(v.name), entity = obj }
        end
    end
    if #guns == 0 then
        -- not tracked by rsg-weapons (bows, melee, rifles): the single held weapon, looked up by hash as before
        local wHash = GetPedCurrentHeldWeapon(ped)
        if isArmed(wHash) then
            local ent = GetCurrentPedWeaponEntityIndex(ped, 0)
            local obj = ent and ent ~= 0 and GetObjectIndexFromEntityIndex(ent) or 0
            guns[1] = { slot = 0, serial = GetHeldSerial(wHash) or tostring(wHash), hash = wHash, entity = obj }
        end
    end
    return guns
end

local function gunsSignature(guns)
    local parts = {}
    for _, g in ipairs(guns) do
        -- "has object" is included so the skin is applied again once a late weapon object appears
        parts[#parts + 1] = g.slot .. ':' .. tostring(g.serial) .. ':' .. tostring(g.entity ~= 0)
    end
    return table.concat(parts, '|')
end

--- Weapon object currently in that hand (the game may recreate it when parts change), nil if the gun was put away.
local function heldObject(ped, gun)
    local _, inHand = GetCurrentPedWeapon(ped, true, gun.slot, true)
    if not inHand or (inHand - gun.hash) % 4294967296 ~= 0 then return nil end
    local ent = GetCurrentPedWeaponEntityIndex(ped, gun.slot)
    local obj = ent and ent ~= 0 and GetObjectIndexFromEntityIndex(ent) or 0
    return obj ~= 0 and DoesEntityExist(obj) and obj or nil
end

local function isMounted(object, compName)
    local has = Citizen.InvokeNative(0x76A18844E743BF91, object, joaat(compName)) -- HasWeaponGotWeaponComponent
    return has == true or has == 1
end

--- Puts a part on the held gun; the old part of that slot comes off.
local function attachComponent(ped, gun, compName, options)
    local compHash = joaat(compName)
    local mdl = GetWeaponComponentTypeModel(compHash)
    if mdl and mdl ~= 0 and pcall(RSGCore.Functions.RequestModel, mdl, 3000) then
        SetTimeout(3000, function() SetModelAsNoLongerNeeded(mdl) end) -- the game may rebuild the gun a moment later
    end
    if PartStore.Mount(ped, gun.slot, gun.hash, compName) then return end
    -- no slot found: give it by weapon hash, which cannot tell two guns of the same model apart
    if gun.sameModel then return end
    if not PartStore.Has(ped, gun.slot, gun.hash) then
        for _, option in ipairs(options or {}) do RemoveWeaponComponentFromPed(ped, joaat(option), gun.hash) end
    end
    GiveWeaponComponentToEntity(ped, compHash, gun.hash, true)
end

local function removeComponents(ped, gun, options)
    if PartStore.Has(ped, gun.slot, gun.hash) then
        PartStore.Unmount(ped, gun.slot, gun.hash, options)
    elseif not gun.sameModel then
        for _, option in ipairs(options) do RemoveWeaponComponentFromPed(ped, joaat(option), gun.hash) end
    end
end

local worn = {}    -- [gun key] = { category = part we mounted }
local factory = {} -- [gun key] = { category = part the gun came with }
local refused = {} -- [gun key] = { category = part the game does not accept, not tried again until the next purchase }

--- Category -> part the gun must show; false = take our part off, the gun had none there.
local function buildLoadout(key, available, saved)
    local loadout = {}
    for cat in pairs(available) do
        if saved[cat] then
            loadout[cat] = saved[cat]
        elseif worn[key][cat] then
            loadout[cat] = factory[key][cat] or (WeaponComp.IsFactoryCategory(cat) and available[cat][1]) or false
        end
    end
    return loadout
end

local function reloadGun(ped, gun, forced)
    local weaponName = GetWeaponNameFromHash(gun.hash)
    local result = RSGCore.Functions.AwaitCallback('rsg-weaponcomp:server:getPlayerWeaponComponents', 5000, gun.serial, weaponName)
    if not result then return end -- no answer is not the same as "no skin": leave the gun alone

    local object = heldObject(ped, gun)
    if not object then return end -- put away, or not spawned yet: the watcher calls again when it is in hand

    local key = gun.sameModel and gun.hash .. ':' .. gun.slot or gun.hash
    worn[key], factory[key] = worn[key] or {}, factory[key] or {}
    local available = GetAvailableComponents(weaponName, gun.hash)
    local loadout = buildLoadout(key, available, result.components or {})
    local order = WeaponComp.SortedKeys(loadout)
    local bought = result.components or {} -- may already be on the gun, e.g. after a script restart: not a factory part

    for cat in pairs(loadout) do
        if not worn[key][cat] then
            for _, option in ipairs(available[cat]) do
                if option ~= bought[cat] and isMounted(object, option) then factory[key][cat] = option break end
            end
        end
    end

    -- mount what is missing, then look at the real gun and repeat for whatever did not stick
    local saved = bought
    if forced or not refused[key] then refused[key] = {} end
    local missing = {}
    for try = 1, 4 do
        missing = {}
        for _, cat in ipairs(order) do
            local want, ours = loadout[cat], worn[key][cat] or saved[cat]
            if want then
                if refused[key][cat] ~= want and not isMounted(object, want) then missing[#missing + 1] = cat end
            elseif ours and isMounted(object, ours) then
                missing[#missing + 1] = cat
            end
        end
        if #missing == 0 or try == 4 or reloadQueued then break end
        for _, cat in ipairs(missing) do
            if loadout[cat] then attachComponent(ped, gun, loadout[cat], available[cat]) else removeComponents(ped, gun, available[cat]) end
        end
        Wait(800)
        object = heldObject(ped, gun)
        if not object then return end
    end

    for _, cat in ipairs(order) do worn[key][cat] = saved[cat] and loadout[cat] or nil end
    if not reloadQueued then
        for _, cat in ipairs(missing) do
            refused[key][cat] = loadout[cat] or nil
            print(('^3[rsg-weaponcomp]^7 %s (%s): %s did not mount'):format(weaponName, tostring(gun.serial), tostring(loadout[cat] or cat)))
        end
    end
end

--- force = true waits for the gun to be drawn (used right after a purchase or reset)
AddEventHandler('rsg-weaponcomp:client:reloadWeapon', function(force)
    -- a request made during a reload is queued, never dropped: the weapon may have been swapped meanwhile
    reloadQueued = true
    queuedForce = queuedForce or force == true
    if reloadingWeapon then return end
    reloadingWeapon = true

    while reloadQueued do
        local forced = queuedForce
        reloadQueued, queuedForce = false, false
        -- pcall: one error must not leave reloadingWeapon stuck, which would block skins until a restart
        local ok, err = pcall(function()
            local ped = PlayerPedId()
            local deadline = GetGameTimer() + (forced and 3000 or 0) -- after a save the gun may still be being drawn
            while not isArmed(GetPedCurrentHeldWeapon(ped)) do
                if GetGameTimer() >= deadline then return end
                Wait(100)
            end

            Wait(500) -- let rsg-weapons finish registering the weapon(s)
            -- right hand first, then left hand, each with its own serial and weapon object
            local guns = getHeldGuns(ped)
            for _, gun in ipairs(guns) do
                gun.sameModel = #guns == 2 and guns[1].hash == guns[2].hash
                reloadGun(ped, gun, forced)
            end
        end)
        if not ok then print(('^1[rsg-weaponcomp]^7 could not apply weapon skin: %s'):format(err)) end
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

    local serial = GetHeldSerial(wHash)
    if not serial then return end

    local scopeName = getSavedScope(serial)
    if not scopeName then return end

    local cbName = equip and 'rsg-weaponcomp:server:equipScope' or 'rsg-weaponcomp:server:unequipScope'
    RSGCore.Functions.TriggerCallback(cbName, function(success)
        if not success or GetPedCurrentHeldWeapon(ped) ~= wHash then return end
        playScopeAnim(ped)
        for _, gun in ipairs(getHeldGuns(ped)) do
            if gun.slot == 0 then
                if equip then attachComponent(ped, gun, scopeName) else removeComponents(ped, gun, { scopeName }) end
            end
        end
        RSGCore.Functions.Notify({ title = locale('ui_notify_title'), type = 'success', description = locale(equip and 'cl_scope_equipped_ok' or 'cl_scope_removed_ok') })
    end, serial)
end

RegisterCommand(Config.Commandequipscope, function() toggleScope(true) end, false)
RegisterCommand(Config.Commanddesequipscope, function() toggleScope(false) end, false)

-- /weaponparts: prints to F8 what the held gun should have and what is really mounted on it
RegisterCommand('weaponparts', function()
    local ped = PlayerPedId()
    for _, gun in ipairs(getHeldGuns(ped)) do
        local name, object = GetWeaponNameFromHash(gun.hash), heldObject(ped, gun)
        local result = RSGCore.Functions.AwaitCallback('rsg-weaponcomp:server:getPlayerWeaponComponents', 5000, gun.serial, name)
        local saved = result and result.components or {}
        print(('[rsg-weaponcomp] %s serial %s hand %d'):format(name, tostring(gun.serial), gun.slot))
        local available = object and GetAvailableComponents(name, gun.hash) or {}
        for _, cat in ipairs(WeaponComp.SortedKeys(available)) do
            for _, option in ipairs(available[cat]) do
                local mounted, bought = isMounted(object, option), saved[cat] == option
                if mounted or bought then
                    print(('  %s: %s'):format(option, mounted and bought and 'bought, mounted' or bought and 'BOUGHT BUT NOT MOUNTED' or 'factory'))
                end
            end
        end
    end
end, false)
