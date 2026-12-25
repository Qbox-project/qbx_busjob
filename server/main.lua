local config = require 'config.server'
local clientConfig = require 'config.client'
local sharedConfig = require 'config.shared'
local activeBuses = {}
local busesSpawning = {}

local function isAllowedModel(model)
    if type(model) ~= 'number' then return false end

    for i = 1, #clientConfig.allowedVehicles do
        if clientConfig.allowedVehicles[i].model == model then return true end
    end

    return false
end

local function isWorkBus(model)
    return isAllowedModel(model) or model == joaat('dynasty')
end

local function getBus(bus)
    local vehicle = NetworkGetEntityFromNetworkId(bus.netId)
    -- network ids and handles are both reused, but not as the same pair
    if vehicle == bus.entity and DoesEntityExist(vehicle) then return vehicle end
end

local function isWreck(vehicle)
    local engine, tank = GetVehicleEngineHealth(vehicle), GetVehiclePetrolTankHealth(vehicle)
    -- a dead engine reads 0, but both values also do until a client has reported them
    return engine < 0 or tank < 0 or engine == 0 and tank > 0
end

local function isOccupied(vehicle)
    for seat = -1, 15 do
        if GetPedInVehicleSeat(vehicle, seat) ~= 0 then return true end
    end

    return false
end

local function canReplace(vehicle)
    if isOccupied(vehicle) then return false end

    return isWreck(vehicle) or #(GetEntityCoords(vehicle) - sharedConfig.location.xyz) > 50.0
end

local function getNearbyStop(coords)
    for i = 1, #sharedConfig.npcLocations.locations do
        if #(coords - sharedConfig.npcLocations.locations[i].xyz) <= 20.0 then return i end
    end
end

lib.callback.register('qbx_busjob:server:spawnBus', function(source, model)
    local player = exports.qbx_core:GetPlayer(source)
    local ped = GetPlayerPed(source)
    if not player or player.PlayerData.job.name ~= 'bus' or ped == 0 or not isAllowedModel(model) then return end
    if busesSpawning[source] or #(GetEntityCoords(ped) - sharedConfig.location.xyz) > 7.5 then return end

    local activeBus = activeBuses[source]
    local oldBus = activeBus and getBus(activeBus)
    if oldBus and activeBus.spawned and not canReplace(oldBus) then return false end

    busesSpawning[source] = true
    if oldBus and activeBus.spawned then DeleteEntity(oldBus) end
    local success, netId = pcall(qbx.spawnVehicle, { model = model, spawnSource = sharedConfig.location, warp = ped })
    busesSpawning[source] = nil
    if not success then
        lib.print.error(netId)
        return
    end
    if not netId or netId == 0 then return end

    local veh = NetworkGetEntityFromNetworkId(netId)
    if not veh or veh == 0 then return end
    local currentPlayer = exports.qbx_core:GetPlayer(source)
    if not currentPlayer or currentPlayer.PlayerData.citizenid ~= player.PlayerData.citizenid then
        DeleteEntity(veh)
        return
    end

    -- the route goes on, or the first stop could be paid again with every new bus
    local routeIndex = oldBus and activeBus.routeIndex or 1
    activeBuses[source] = {
        netId = netId,
        entity = veh,
        spawned = true,
        routeIndex = routeIndex,
        nextPayment = 0
    }

    Entity(veh).state:set('isJobBus', true, true)
    local plate = locale('info.bus_plate') .. tostring(math.random(1000, 9999))
    SetVehicleNumberPlateText(veh, plate)
    if GetResourceState('qbx_vehiclekeys') == 'started' then
        exports.qbx_vehiclekeys:GiveKeys(source, veh)
    else
        TriggerClientEvent('vehiclekeys:client:SetOwner', source, plate)
    end
    return netId, routeIndex
end)

RegisterNetEvent('qbx_busjob:server:NpcPay', function()
    local src = source
    local player = exports.qbx_core:GetPlayer(src)
    local ped = GetPlayerPed(src)
    if not player or player.PlayerData.job.name ~= 'bus' or ped == 0 then return end

    local vehicle = GetVehiclePedIsIn(ped, false)
    if vehicle == 0 or GetPedInVehicleSeat(vehicle, -1) ~= ped then return end

    local bus = activeBuses[src]
    if not bus or not getBus(bus) then
        local stopIndex = getNearbyStop(GetEntityCoords(ped))
        if not stopIndex or not isWorkBus(GetEntityModel(vehicle)) then return end

        bus = { netId = NetworkGetNetworkIdFromEntity(vehicle), entity = vehicle, routeIndex = stopIndex, nextPayment = 0 }
        activeBuses[src] = bus
    end
    if bus.entity ~= vehicle or os.time() < bus.nextPayment then return end

    local stop = sharedConfig.npcLocations.locations[bus.routeIndex]
    if not stop or #(GetEntityCoords(ped) - stop.xyz) > 20.0 then return end

    bus.nextPayment = os.time() + 15
    bus.routeIndex = (bus.routeIndex + 1) % #sharedConfig.npcLocations.locations + 1

    local payment = math.random(15, 25)
    if math.random(1, 100) < config.bonusChance then
        payment = payment + math.random(10, 20)
    end
    player.Functions.AddMoney('cash', payment)
end)

local function removeBus(playerId)
    local bus = activeBuses[playerId]
    if bus and bus.spawned and getBus(bus) then DeleteEntity(bus.entity) end
    activeBuses[playerId] = nil
end

AddEventHandler('qbx_core:server:playerLoggedOut', removeBus)

AddEventHandler('playerDropped', function()
    removeBus(source)
    busesSpawning[source] = nil
end)

AddEventHandler('onResourceStop', function(resourceName)
    if resourceName ~= GetCurrentResourceName() then return end

    for _, bus in pairs(activeBuses) do
        if bus.spawned and getBus(bus) then DeleteEntity(bus.entity) end
    end
end)
