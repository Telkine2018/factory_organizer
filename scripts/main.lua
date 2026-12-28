local tools = require("scripts.tools")
local commons = require("scripts.commons")
local defs = require("scripts._defs")
local debug = tools.debug

local prefix = commons.prefix

local frame_name = prefix .. "-frame"

---@type table<int, {[1]:integer, [2]:integer}>
local deltas = { { 1, 0 }, { -1, 0 }, { 0, 1 }, { 0, -1 } }

local ignored_types = {
    ["character"] = true,
    ["unit"] = true,
    ["unit-spawner"] = true,
    ["spider-vehicle"] = true,
    ["item-request-proxy"] = true,
    ["rocket-silo-rocket"] = true,
    ["resource"] = true,
    ["construction-robot"] = true,
    ["logistic-robot"] = true,
    ["rocket"] = true,
    ["tile-ghost"] = true,
    ["item-entity"] = true,
    ["offshore-pump"] = true
    -- ["mining-drill"]       = true
}

local collision_unrestricted_types = {
    ["character"] = true,
    ["resource"] = true,
    ["construction-robot"] = true,
    ["logistic-robot"] = true
}

local forbidden_types = {
    ["locomotive"] = true,
    ["cargo-wagon"] = true,
    ["artillery-wagon"] = true,
    ["fluid-wagon"] = true
}

---@type table<string, boolean>
local not_moveable_names = {
    ["request-depot"] = true,
    ["supply-depot-chest"] = true,
    ["buffer-depot"] = true,
    ["fluid-depot"] = true,
    ["fuel-depot"] = true,
    ["supply-depot"] = true,
    ["rocket-silo"] = true
}

local forbidden_names = {}

local rail_types = {
    ["straight-rail"] = true,
    ["curved-rail"] = true,
    ["curved-rail-a"] = true,
    ["curved-rail-b"] = true,
    ["legacy-straight-rail"] = true,
    ["legacy-curved-rail"] = true,
}

local belt_types = {
    ["linked-belt"] = true,
    ["transport-belt"] = true,
    ["underground-belt"] = true,
    ["splitter"] = true,
    ["loader"] = true,
    ["loader-1x1"] = true
}

local rotation_matrix = {
    { { 1, 0 }, { 0, 1 } }, { { 0, -1 }, { 1, 0 } }, { { -1, 0 }, { 0, -1 } }, { { 0, 1 }, { -1, 0 } }
}

---@type table<string, {interface:string, method:string }>
local collect_methods_by_name = {}

---@type table<string, ({interface:string , method:string }[])>
local collect_methods_by_type = {}

---@type table<string, {interface:string, method:string }>
local teleport_methods_by_name = {}

---@type table<string, ({interface:string, method:string }[]) >
local teleport_methods_by_type = {}

---@type table<string, {interface:string, method:string }>
local preteleport_methods_by_name = {}

---@param tile LuaTile
---@return string
local function get_key(tile)
    local pos = tile.position
    return pos.x .. "/" .. pos.y
end

--- @class Teleporter
local Teleporter = {}

---@param info Teleporter
function Teleporter.scan_tiles(info)
    local request_map = {}
    local start_tile = info.start_tile
    info.tile_map = {}
    local tile_map = info.tile_map

    local proto = info.proto
    local pos_key = get_key(start_tile)
    request_map[pos_key] = start_tile

    local surface = info.surface
    local xmin, ymin = start_tile.position.x, start_tile.position.y
    local xmax, ymax = xmin, ymin
    while (true) do
        local _, tile = next(request_map)
        if not tile then break end

        local key = get_key(tile)
        request_map[key] = nil
        tile_map[key] = tile
        for _, delta in pairs(deltas) do
            local pos = tile.position
            local x = pos.x
            local y = pos.y
            if x < xmin then xmin = x end
            if y < ymin then ymin = y end
            if x > xmax then xmax = x end
            if y > ymax then ymax = y end

            x = x + delta[1]
            y = y + delta[2]
            local found_tile = surface.get_tile(x, y)
            if found_tile then
                if found_tile.prototype.name == proto then
                    local found_key = get_key(found_tile)
                    if not tile_map[found_key] then
                        request_map[found_key] = found_tile
                    end
                end
            end
        end
    end

    info.area = {
        left_top = { x = xmin, y = ymin },
        right_bottom = { x = xmax + 1, y = ymax + 1 }
    }
end

---@param info Teleporter
function Teleporter.compute_boundery(info)
    ---@type Boundary
    local boundary = {}

    ---@param x integer
    ---@param y integer
    ---@param dx integer
    ---@param dy integer
    local function check(x, y, x1, y1, dx, dy)
        local key = x .. "/" .. y
        if not info.tile_map[key] then
            table.insert(boundary, {
                p1 = { x = x1, y = y1 },
                p2 = { x = x1 + dx, y = y1 + dy }
            })
        end
    end

    for _, tile in pairs(info.tile_map) do
        local pos = tile.position

        check(pos.x - 1, pos.y, pos.x, pos.y, 0, 1)
        check(pos.x + 1, pos.y, pos.x + 1, pos.y, 0, 1)

        check(pos.x, pos.y - 1, pos.x, pos.y, 1, 0)
        check(pos.x, pos.y + 1, pos.x, pos.y + 1, 1, 0)
    end
    info.boundary = boundary
end

---@param info Teleporter
function Teleporter.display_boundary(info)
    local surface = info.surface
    for _, line in pairs(info.boundary) do
        line.id = rendering.draw_line {
            color = { 0, 1, 0 },
            width = 2,
            from = line.p1,
            to = line.p2,
            surface = surface
        }
    end
end

---@param info Teleporter
---@param dx number
---@param dy number
function Teleporter.move_boundary(info, dx, dy)
    if not info.boundary then return end
    dx = math.floor(dx)
    dy = math.floor(dy)
    for _, line in pairs(info.boundary) do
        line.id.from = { line.p1.x + dx, line.p1.y + dy }
        line.id.to = { line.p2.x + dx, line.p2.y + dy }
    end
end

---@param info Teleporter
function Teleporter.clear_boundary(info)
    if not info or not info.boundary then return end

    for _, line in pairs(info.boundary) do line.id.destroy() end
end

---@param info Teleporter
---@return boolean
function Teleporter.collect_entities(info)
    local surface = info.surface
    local area = info.area
    local entities = surface.find_entities_filtered { area = area }

    return Teleporter.add_entities(info, entities)
end

---@param entity LuaEntity
---@return string
local function get_entity_type(entity)
    if entity.type == "entity-ghost" then
        return entity.ghost_type
    end
    return entity.type
end

---@param entity LuaEntity
---@return string
local function get_entity_name(entity)
    if entity.type == "entity-ghost" then
        return entity.ghost_name
    end
    return entity.name
end

---@param entity LuaEntity
---@return LuaEntityPrototype
local function get_entity_prototype(entity)
    if entity.type == "entity-ghost" then
        return entity.ghost_prototype
    end
    return entity.prototype
end

---@param entity LuaEntity
---@return boolean
function Teleporter.is_forbidden(entity)
    return forbidden_types[get_entity_type(entity)] or forbidden_names[get_entity_name(entity)]
end

local is_forbidden = Teleporter.is_forbidden

---@param entity LuaEntity
---@return boolean
function Teleporter.is_allowed(entity)
    if not ignored_types[get_entity_type(entity)] and entity.unit_number and
        not not_moveable_names[get_entity_name(entity)] then
        return true
    end
    return false
end

local is_allowed = Teleporter.is_allowed

---@param info Teleporter
---@param entities LuaEntity[]
---@return boolean
function Teleporter.add_entities(info, entities)
    local entities_table = info.entities or {}
    local rails = info.rails or {}
    local has_rails = info.has_rails or false
    local entity_map = info.entity_map or {}
    local belts = info.belts or {}
    local rotatable = not info.tile_map

    local others = {}

    ---@param collect_method {interface:string, method:string}
    ---@param entity LuaEntity
    local function call_external(collect_method, entity)
        local collected = remote.call(collect_method.interface,
            collect_method.method, entity)
        if collected then
            for _, e in pairs(collected) do
                table.insert(others, e)
            end
        end
    end

    for _, entity in pairs(entities) do
        local collect_method = collect_methods_by_name[entity.name]
        if collect_method then
            call_external(collect_method, entity)
        end
        local collect_methods = collect_methods_by_type[entity.type]
        if collect_methods then
            for _, collect_method in pairs(collect_methods) do
                call_external(collect_method, entity)
            end
        end
    end

    for _, e in pairs(others) do table.insert(entities, e) end

    for _, entity in pairs(entities) do
        if is_forbidden(entity) then return false end
        if is_allowed(entity) then
            if not entity_map[entity.unit_number] then
                local position = entity.position
                local x = math.floor(position.x)
                local y = math.floor(position.y)
                local key = x .. "/" .. y
                local type = entity.type
                local effective_type = get_entity_type(entity)
                if not info.tile_map or info.tile_map[key] then
                    if rail_types[effective_type] then
                        has_rails = true
                        table.insert(rails, entity)
                        rotatable = false
                    elseif belt_types[effective_type] then
                        table.insert(belts, entity)
                    else
                        local proto = get_entity_prototype(entity)
                        if (entity.supports_direction and not entity.rotatable) or
                            (not entity.supports_direction and proto.tile_width ~= proto.tile_height) then
                            rotatable = false
                        end
                    end
                    table.insert(entities_table, entity)
                    entity_map[entity.unit_number] = entity
                end
            end
        end
    end

    info.entities = entities_table
    info.rails = rails
    info.has_rails = has_rails
    info.belts = belts
    info.entity_map = entity_map
    info.rotatable = rotatable
    info.center = Teleporter.compute_center(info)
    if not rotatable then
        info.rotation = 0
        info.matrix = nil
    else
        info.matrix = rotation_matrix[info.rotation + 1]
    end
    return true
end

---@param info Teleporter
---@param entities LuaEntity[]
---@return boolean
function Teleporter.remove_entities(info, entities)
    local entity_map = info.entity_map or {}

    for _, entity in pairs(entities) do
        if entity.unit_number and entity_map[entity.unit_number] then
            entity_map[entity.unit_number] = nil
        end
    end
    local entities = {}
    for _, entity in pairs(entity_map) do table.insert(entities, entity) end

    info.entities = nil
    info.rails = nil
    info.has_rails = nil
    info.belts = nil
    info.entity_map = nil

    return Teleporter.add_entities(info, entities)
end

---@param info Teleporter
---@param point MapPosition
---@return MapPosition
function Teleporter.rotate_point(info, point)
    local center, matrix = info.center, info.matrix
    local dx = point.x - center.x
    local dy = point.y - center.y

    local dxp = matrix[1][1] * dx + matrix[1][2] * dy
    local dyp = matrix[2][1] * dx + matrix[2][2] * dy

    local x = center.x + dxp
    local y = center.y + dyp
    return { x = x, y = y }
end

---@param info Teleporter
---@param selection_box BoundingBox
function Teleporter.rotate_box(info, selection_box)
    local left_top = selection_box.left_top
    local right_bottom = selection_box.right_bottom

    left_top = Teleporter.rotate_point(info, left_top)
    right_bottom = Teleporter.rotate_point(info, right_bottom)

    local left_top1 = {
        x = math.min(left_top.x, right_bottom.x),
        y = math.min(left_top.y, right_bottom.y)
    }
    local right_bottom1 = {
        x = math.max(left_top.x, right_bottom.x),
        y = math.max(left_top.y, right_bottom.y)
    }

    return { left_top = left_top1, right_bottom = right_bottom1 }
end

---@param info Teleporter
---@return MapPosition
function Teleporter.compute_center(info)
    local xmin, ymin, xmax, ymax

    for _, entity in pairs(info.entities) do
        local bb = entity.bounding_box
        if not xmin then
            xmin, ymin = bb.left_top.x, bb.left_top.y
            xmax, ymax = bb.right_bottom.x, bb.right_bottom.y
        else
            xmin = math.min(xmin, bb.left_top.x)
            ymin = math.min(ymin, bb.left_top.y)
            xmax = math.max(xmax, bb.right_bottom.x)
            ymax = math.max(ymax, bb.right_bottom.y)
        end
    end
    if not xmin then return { x = 0, y = 0 } end

    local x, y = (xmin + xmax) / 2, (ymin + ymax) / 2
    x = math.floor(2 * x + 0.5) / 2
    y = math.floor(2 * y + 0.5) / 2
    local dx = math.floor(xmax - xmin + 0.5) % 2
    local dy = math.floor(ymax - ymin + 0.5) % 2
    if info.has_rails then
        x = 2 * math.floor(x / 2)
        y = 2 * math.floor(y / 2)
    elseif (x + y) % 1 ~= 0 then
        x = x - 0.5
    end
    return { x = x, y = y }
end

---@param info Teleporter
function Teleporter.display_entities(info)
    local entity_ids = {}
    local surface = info.surface
    for _, entity in pairs(info.entities) do
        if entity.valid then
            local selection_box = entity.selection_box
            if selection_box then
                if info.rotation ~= 0 then
                    selection_box = Teleporter.rotate_box(info, selection_box)
                end
                local id = rendering.draw_rectangle {
                    surface = surface,
                    left_top = selection_box.left_top,
                    right_bottom = selection_box.right_bottom,
                    color = { r = 0, g = 1.0, b = 1.0, a = 0.2 },
                    width = 2,
                    draw_on_ground = false,
                    filled = true
                }
                table.insert(entity_ids, id)
            end
        end
    end
    info.entity_ids = entity_ids
end

---@param info Teleporter
function Teleporter.move_entities(info, dx, dy)
    local rdx = dx - info.previous_dx
    local rdy = dy - info.previous_dy
    for _, id in pairs(info.entity_ids) do
        local left_top = id.left_top.position --[[@as MapPosition]]
        id.left_top = { x = left_top.x + rdx, y = left_top.y + rdy }
        local right_bottom = id.right_bottom.position --[[@as MapPosition]]
        id.right_bottom = { x = right_bottom.x + rdx, y = right_bottom.y + rdy }
    end
    if info.arrow_id then
        local pos = info.arrow_id.target.position --[[@as MapPosition]]
        info.arrow_id.target = { x = pos.x + rdx, y = pos.y + rdy }
    end
    info.previous_dx = dx
    info.previous_dy = dy
end

---@param info Teleporter
function Teleporter.clear_display_entities(info)
    if info.entity_ids then
        for _, id in pairs(info.entity_ids) do id.destroy() end
        info.entity_ids = nil
    end
end

---@param info Teleporter
---@param player LuaPlayer
function Teleporter.update_position(info, player)
    local position = player.position
    local dx = math.floor(position.x - info.start_pos.x)
    local dy = math.floor(position.y - info.start_pos.y)

    dx = dx + info.move_x
    dy = dy + info.move_y

    if info.has_rails then
        dx = 2 * math.floor(dx / 2)
        dy = 2 * math.floor(dy / 2)
    end
    Teleporter.move_boundary(info, dx, dy)
    Teleporter.move_entities(info, dx, dy)
end

---@param e EventData.on_player_changed_position
tools.on_event(defines.events.on_player_changed_position, function(e)
    local player = game.players[e.player_index]

    local info = tools.get_vars(player).info --[[@as Teleporter]]
    if not info then return end

    Teleporter.update_position(info, player)
end)

---@param e EventData.on_lua_shortcut
local function start_teleport(e)
    local player = game.players[e.player_index]
    local vars = tools.get_vars(player)
    if vars.info then
        Teleporter.end_teleport(e.player_index)
        return
    end

    local start_pos = player.position
    local tile_position = {
        x = math.floor(start_pos.x + 0.5) + 0.5,
        y = math.floor(start_pos.y - 0.5) + 0.5
    }
    local start_tile = player.surface.get_tile(tile_position.x, tile_position.y)

    if settings.get_player_settings(player)[prefix ..
        "-always_use_selection_tools"].value or not start_tile or
        not start_tile.prototype.mineable_properties or
        not start_tile.prototype.mineable_properties.minable then
        if not player.cursor_stack.valid_for_read or player.cursor_stack.name ~=
            prefix .. "-selection_tool" then
            player.cursor_stack.clear()
            player.cursor_stack.set_stack(prefix .. "-selection_tool")
        else
            player.cursor_stack.clear()
        end
        return
    end

    ---@type Teleporter
    local info = {
        start_tile = start_tile,
        start_pos = start_pos,
        previous_dx = 0,
        previous_dy = 0,
        surface = start_tile.surface,
        proto = start_tile.prototype.name,
        move_x = 0,
        move_y = 0,
        rotation = 0,
        rotatable = true
    }

    vars.info = info
    Teleporter.scan_tiles(info)
    Teleporter.compute_boundery(info)
    Teleporter.display_boundary(info)
    if not Teleporter.collect_entities(info) then
        Teleporter.end_teleport(e.player_index)
        player.print({ prefix .. "-message.cannot_move_train" })
        return
    end
    Teleporter.display_entities(info)
    Teleporter.create_frame(player)
end

function Teleporter.create_frame(player)
    if player.gui.left[frame_name] then return end
    local frame = player.gui.left.add {
        type = "frame",
        name = frame_name,
        caption = { prefix .. ".frame-title" }
    }
    local inner_frame = frame.add {
        type = "frame",
        style = "inside_shallow_frame_with_padding",
        direction = "vertical"
    }
    local bflow = inner_frame.add { type = "flow", direction = "horizontal" }
    bflow.add {
        type = "button",
        name = prefix .. "-bteleport",
        caption = { prefix .. ".bteleport" }
    }
    bflow.add {
        type = "button",
        name = prefix .. "-brotate",
        caption = { prefix .. ".brotate" }
    }
    bflow.add {
        type = "button",
        name = prefix .. "-bcancel",
        caption = { prefix .. ".bcancel" }
    }
end

tools.on_event(defines.events.on_lua_shortcut, function(e)
    if (e.prototype_name ~= prefix .. "-tools") then return end
    start_teleport(e)
end)

---@param player_index integer
function Teleporter.end_teleport(player_index)
    local player = game.players[player_index]
    local vars = tools.get_vars(player)
    local info = vars.info --[[@as Teleporter]]

    if not info then return end

    Teleporter.clear_boundary(info)
    Teleporter.clear_display_entities(info)
    vars.info = nil
    local frame = player.gui.left[frame_name]
    if frame then frame.destroy() end
end

function Teleporter.get_compare_func(dx, dy)
    local compare
    if dx > 0 then
        if dy > 0 then
            compare = function(e1, e2)
                return e1.position.x > e2.position.x or
                    (e1.position.x == e2.position.x and e1.position.y >
                        e2.position.y)
            end
        else
            compare = function(e1, e2)
                return e1.position.x > e2.position.x or
                    (e1.position.x == e2.position.x and e1.position.y <
                        e2.position.y)
            end
        end
    elseif dx < 0 then
        if dy > 0 then
            compare = function(e1, e2)
                return e1.position.x < e2.position.x or
                    (e1.position.x == e2.position.x and e1.position.y >
                        e2.position.y)
            end
        else
            compare = function(e1, e2)
                return e1.position.x < e2.position.x or
                    (e1.position.x == e2.position.x and e1.position.y <
                        e2.position.y)
            end
        end
    else
        if dy > 0 then
            compare = function(e1, e2)
                return e1.position.y > e2.position.y
            end
        else
            compare = function(e1, e2)
                return e1.position.y < e2.position.y
            end
        end
    end
    return compare
end

local tranport_belt_fields = {
    "circuit_enable_disable",
    "circuit_condition",
    "read_contents",
    "read_contents_mode"
}

---@param info Teleporter
---@param ext EntityExtension
---@param fields string[]
local function generic_belt_apply(info, ext, fields)
    local belt = info.entity_map[ext.unit_number]
    if not belt then return end

    if ext.has_cb then
        local cb = belt.get_or_create_control_behavior()
        for _, name in ipairs(fields) do cb[name] = ext[name] end
    end

    if ext.circuit_connection_definitions then
        for _, connection in pairs(ext.circuit_connection_definitions) do
            local target_entity = connection.target_entity
            if type(target_entity) == "number" then
                target_entity = info.entity_map[tonumber(target_entity)]
            end
            if target_entity then
                local connector1 = belt.get_wire_connector(connection.src_connector_id, true)
                local connector2 = target_entity.get_wire_connector(connection.target_connector_id, true);
                connector1.connect_to(connector2, true)
            end
        end
    end
end


---@param info Teleporter
---@param ext EntityExtension
local function transport_belt_apply(info, ext)
    generic_belt_apply(info, ext, tranport_belt_fields)
end

local splitter_fields = {
    "splitter_filter", "splitter_input_priority", "splitter_output_priority"
}

---@param info Teleporter
---@param ext EntityExtension
local function splitter_apply(info, ext)
    local belt = info.entity_map[ext.unit_number]
    if not belt then return end

    for _, name in ipairs(splitter_fields) do belt[name] = ext[name] end
end

---@param info Teleporter
---@param ext BeltUndergroundInfo
local function underground_belt_apply(info, ext)
end

local transport_loader_fields = {
    "circuit_set_filters",
    "circuit_read_transfers",
    "circuit_enable_disable",
    "circuit_condition",
    "connect_to_logistic_network",
    "logistic_condition"
}

---@param info Teleporter
---@param ext LoaderInfoExt
local function loader_apply(info, ext)
    local belt = info.entity_map[ext.unit_number]
    if not belt then return end

    belt.loader_type = ext.loader_type
    for i = 1, belt.filter_slot_count do belt.set_filter(i, ext.filters[i]) end

    generic_belt_apply(info, ext, transport_loader_fields)

    if ext.loader_filter_mode then
        belt.loader_filter_mode = ext.loader_filter_mode
    end
    if ext.loader_belt_stack_size_override then
        belt.loader_belt_stack_size_override = ext.loader_belt_stack_size_override
    end
end

---@param info Teleporter
---@param ext LinkedBeltInfoExt
local function linke_belt_apply(info, ext)
    local belt = info.entity_map[ext.unit_number]
    if not belt then return end

    if belt.linked_belt_neighbour then return end
    belt.linked_belt_type = ext.linked_belt_type
    local linked_belt_neighbour = ext.linked_belt_neighbour
    if type(linked_belt_neighbour) == "number" then
        linked_belt_neighbour = info.entity_map[linked_belt_neighbour]
    end
    if not linked_belt_neighbour then return end
    if linked_belt_neighbour.linked_belt_type == belt.linked_belt_type then
        if linked_belt_neighbour.linked_belt_type == 'input' then
            linked_belt_neighbour.linked_belt_type = 'output'
        else
            linked_belt_neighbour.linked_belt_type = 'input'
        end
    end
    belt.connect_linked_belts(linked_belt_neighbour)
end

---@param belt LuaEntity
---@param ext EntityExtension
---@param info Teleporter
local function save_wire_connectors(belt, ext, info)
    local connectors = belt.get_wire_connectors(false)
    if connectors and #connectors > 0 then
        ext.circuit_connection_definitions = {}
        for _, connector in pairs(connectors) do
            for _, connection in pairs(connector.connections) do
                ---@type EntityReference
                local target_entity = connection.target.owner

                if info.entity_map[target_entity.unit_number] then
                    target_entity = target_entity.unit_number
                end
                if target_entity then
                    table.insert(ext.circuit_connection_definitions, {
                        src_connector_id = connector.wire_connector_id,
                        target_entity = target_entity,
                        target_connector_id = connection.target.wire_connector_id
                    })
                end
            end
        end
    end
end

---@param info Teleporter
---@return BeltInfo[]
function Teleporter.destroy_belts(info, dx, dy)
    local belt_infos = {}
    local rotation_offset = 4 * info.rotation
    for _, belt in pairs(info.belts) do
        if belt.valid then
            local is_ghost = belt.type == "entity-ghost"
            local type = get_entity_type(belt)
            local position = belt.position
            if rotation_offset ~= 0 then
                position = Teleporter.rotate_point(info, position)
            end
            ---@type BeltInfo
            local belt_info = {
                position = { position.x + dx, position.y + dy },
                name = belt.name,
                direction = (belt.direction + rotation_offset) % 16,
                force = belt.force
            }
            if is_ghost then
                belt_info.inner_name = belt.ghost_name
                belt_info.quality = belt.quality
                belt_info.tags = belt.tags
                belt_info.player = belt.last_user
            end
            table.insert(belt_infos, belt_info)

            ---@type EntityExtension
            local ext = {}
            belt_info.ext = ext
            ext.unit_number = belt.unit_number
            ext.type = type
            if type == "transport-belt" then
                local cb = belt.get_control_behavior() --[[@as LuaTransportBeltControlBehavior]]
                if cb then
                    ext.has_cb = true
                    ext.apply = transport_belt_apply
                    for _, name in ipairs(tranport_belt_fields) do
                        ext[name] = cb[name]
                    end
                    save_wire_connectors(belt, ext, info)
                end
            elseif type == "splitter" then
                for _, name in ipairs(splitter_fields) do
                    ext[name] = belt[name]
                end
                ext.apply = splitter_apply
            elseif type == "loader" or type == "loader-1x1" then
                belt_info.type = belt.loader_type
                ext.filters = {}
                for slot = 1, belt.filter_slot_count do
                    table.insert(ext.filters, belt.get_filter(slot))
                end
                ext.loader_type = belt.loader_type
                ext.position = belt.position
                ext.name = belt.name
                ext.apply = loader_apply
                save_wire_connectors(belt, ext, info)
                local cb = belt.get_control_behavior() --[[@as LuaLoaderControlBehavior]]
                if cb then
                    ext.has_cb = true
                    for _, name in ipairs(transport_loader_fields) do
                        ext[name] = cb[name]
                    end
                end
                if get_entity_prototype(belt).loader_adjustable_belt_stack_size then
                    ext.loader_belt_stack_size_override = belt.loader_belt_stack_size_override
                end
                ext.loader_filter_mode = belt.loader_filter_mode
            elseif type == "underground-belt" then
                belt_info.type = belt.belt_to_ground_type
                ext.apply = underground_belt_apply
            elseif type == "linked-belt" then
                ext.linked_belt_type = belt.linked_belt_type
                if ext.linked_belt_type == 'output' then
                    belt_info.direction = tools.get_opposite_direction(belt_info.direction)
                end

                ---@type any
                local linked_belt_neighbour = belt.linked_belt_neighbour
                if linked_belt_neighbour and linked_belt_neighbour.valid then
                    if info.entity_map[linked_belt_neighbour.unit_number] then
                        linked_belt_neighbour = linked_belt_neighbour.unit_number
                    end
                    ext.linked_belt_neighbour = linked_belt_neighbour
                end
                ext.apply = linke_belt_apply
            end
            ---@type ItemWithQualityCount[][]
            local lines
            if not is_ghost then
                for line_index = 1, belt.get_max_transport_line_index() do
                    local transport_line = belt.get_transport_line(line_index)
                    if transport_line then
                        local contents = transport_line.get_detailed_contents()
                        if contents and table_size(contents) > 0 then
                            if not lines then
                                lines = {}
                                ext.lines = lines
                            end
                            local line = {}
                            lines[line_index] = line
                            for _, detailedItem in pairs(contents) do
                                local stack = detailedItem.stack
                                table.insert(line, {
                                    name = stack.name,
                                    count = stack.count,
                                    quality = stack.quality,
                                    spoil_percent = stack.spoil_percent,
                                    health = stack.health,
                                    position = detailedItem.position
                                })
                            end
                        end
                    end
                end
            end
        end
    end

    for _, belt in pairs(info.belts) do belt.destroy() end
    return belt_infos
end

---@param info Teleporter
---@param dx integer
---@param dy integer
function Teleporter.teleport(info, dx, dy)
    if not info.entities then return end

    local compare = Teleporter.get_compare_func(dx, dy)

    local rotation_offset = 4 * info.rotation
    local rail_infos = {}
    for _, rail in pairs(info.rails) do
        local position = rail.position
        local railInfo = {
            position = { position.x + dx, position.y + dy },
            name = rail.name,
            direction = (rail.direction + rotation_offset) % 16,
            force = rail.force
        }
        if rail.type == "entity-ghost" then
            railInfo.inner_name = rail.ghost_name
            railInfo.quality = rail.quality
            railInfo.tags = rail.tags
            railInfo.player = rail.last_user
        end
        table.insert(rail_infos, railInfo)
        rail.destroy()
    end

    local belt_infos = Teleporter.destroy_belts(info, dx, dy)

    ---@type LuaEntity[]
    local entities = {}

    for _, entity in pairs(info.entities) do
        if entity.valid and not rail_types[get_entity_type(entity)] then
            table.insert(entities, entity)
        end
    end
    table.sort(entities, compare)

    if next(preteleport_methods_by_name) then
        for _, entity in pairs(entities) do
            if entity.valid then
                local call = preteleport_methods_by_name[entity.name]
                if call then
                    remote.call(call.interface, call.method, entity)
                end
            end
        end
    end

    local event_entities = {}
    local unrotated = {}
    for _, entity in pairs(entities) do
        if entity.valid then
            local position = entity.position
            if rotation_offset ~= 0 then
                position = Teleporter.rotate_point(info, position)
            end
            local x = position.x + dx
            local y = position.y + dy

            local proto = get_entity_prototype(entity)
            local old_direction = entity.direction
            local direction = (old_direction + rotation_offset) % 16

            if not proto.flags["placeable-off-grid"] then
                if direction == 4 or direction == 12 then
                    if proto.tile_height % 2 == 0 then
                        x = math.floor(x)
                    else
                        x = math.floor(x) + 0.5
                    end
                    if proto.tile_width % 2 == 0 then
                        y = math.floor(y)
                    else
                        y = math.floor(y) + 0.5
                    end
                else
                    if proto.tile_width % 2 == 0 then
                        x = math.floor(x)
                    else
                        x = math.floor(x) + 0.5
                    end
                    if proto.tile_height % 2 == 0 then
                        y = math.floor(y)
                    else
                        y = math.floor(y) + 0.5
                    end
                end
            end

            entity.teleport({ x, y }, nil, true)
            if rotation_offset ~= 0 and entity.supports_direction then
                entity.direction = direction
                if entity.direction ~= direction and entity.direction == old_direction then
                    table.insert(unrotated, {
                        entity = entity,
                        target_pos = { x, y },
                        direction = direction,
                        old_direction = old_direction
                    })
                elseif entity.position.x ~= x or entity.position.y ~= y then
                    entity.teleport({ x, y }, nil, true)
                end
            end
            table.insert(event_entities, entity)

            local call = teleport_methods_by_name[entity.name]
            if call then
                remote.call(call.interface, call.method, {
                    entity = entity,
                    old_pos = position,
                    old_direction = old_direction
                })
            end

            local calls = teleport_methods_by_type[entity.type]
            if calls then
                for _, call in pairs(calls) do
                    remote.call(call.interface, call.method, {
                        entity = entity,
                        old_pos = position,
                        old_direction = old_direction
                    })
                end
            end
        end
    end

    if #unrotated > 0 then
        local to_recreate = {}
        for _, entry in pairs(unrotated) do
            local entity = entry.entity
            if entity.valid then
                entity.direction = entry.direction
                if entity.direction ~= entry.direction and entity.direction == entry.old_direction then
                    local proto_name = entity.type == "entity-ghost" and entity.ghost_name or entity.name
                    local temp_pos = info.surface.find_non_colliding_position(proto_name, entry.target_pos, 64, 1)
                    if temp_pos then
                        entity.teleport(temp_pos, nil, true)
                        entity.direction = entry.direction
                        entity.teleport(entry.target_pos, nil, true)
                    end
                    if entity.direction ~= entry.direction and entity.direction == entry.old_direction then
                        local fluids
                        local burner_info
                        local recipe_name
                        local recipe_quality_name
                        local mirroring
                        local crafting_progress
                        local bonus_progress
                        local inventories
                        local wire_connections

                        local ok_recipe, recipe, recipe_quality = pcall(function() return entity.get_recipe() end)
                        if ok_recipe and recipe then
                            recipe_name = recipe.name
                            recipe_quality_name = recipe_quality and recipe_quality.name or nil
                        end
                        local ok_mirror, is_mirrored = pcall(function() return entity.mirroring end)
                        if ok_mirror then
                            mirroring = is_mirrored
                        end

                        if entity.type ~= "entity-ghost" then
                            local ok_cp, cp = pcall(function() return entity.crafting_progress end)
                            if ok_cp then crafting_progress = cp end
                            local ok_bp, bp = pcall(function() return entity.bonus_progress end)
                            if ok_bp then bonus_progress = bp end

                            local ok_fb, fb = pcall(function() return entity.fluidbox end)
                            if ok_fb and fb and #fb > 0 then
                                fluids = {}
                                for i = 1, #fb do
                                    fluids[i] = fb[i]
                                end
                            end
                            local burner_inv_index
                            local ok_burner, burner = pcall(function() return entity.burner end)
                            if ok_burner and burner then
                                burner_info = {
                                    currently_burning = burner.currently_burning,
                                    remaining_burning_fuel = burner.remaining_burning_fuel,
                                    heat = burner.heat,
                                    inventory = {}
                                }
                                local inv = burner.inventory
                                if inv then
                                    burner_inv_index = inv.index
                                    for i = 1, #inv do
                                        local stack = inv[i]
                                        if stack and stack.valid_for_read then
                                            table.insert(burner_info.inventory, {
                                                name = stack.name,
                                                count = stack.count,
                                                quality = stack.quality,
                                                health = stack.health,
                                                spoil_percent = stack.spoil_percent
                                            })
                                        end
                                    end
                                end
                            end

                            local max_inv = entity.get_max_inventory_index()
                            if max_inv then
                                for idx = 1, max_inv do
                                    if idx ~= burner_inv_index then
                                        local inv = entity.get_inventory(idx)
                                        if inv and #inv > 0 then
                                            local stacks = {}
                                            for i = 1, #inv do
                                                local stack = inv[i]
                                                if stack and stack.valid_for_read then
                                                    table.insert(stacks, {
                                                        name = stack.name,
                                                        count = stack.count,
                                                        quality = stack.quality,
                                                        health = stack.health,
                                                        spoil_percent = stack.spoil_percent
                                                    })
                                                end
                                            end
                                            if #stacks > 0 then
                                                inventories = inventories or {}
                                                inventories[idx] = stacks
                                            end
                                        end
                                    end
                                end
                            end
                        end

                        local ok_conn, connectors = pcall(function() return entity.get_wire_connectors(false) end)
                        if ok_conn and connectors then
                            for _, connector in pairs(connectors) do
                                for _, connection in pairs(connector.connections) do
                                    local target_entity = connection.target.owner
                                    if target_entity and target_entity.valid then
                                        wire_connections = wire_connections or {}
                                        local target_ref = (target_entity.unit_number and info.entity_map[target_entity.unit_number])
                                            and target_entity.unit_number or target_entity
                                        table.insert(wire_connections, {
                                            src_connector_id = connector.wire_connector_id,
                                            target_entity = target_ref,
                                            target_connector_id = connection.target.wire_connector_id
                                        })
                                    end
                                end
                            end
                        end

                        local create_param = {
                            name = entity.name,
                            position = entry.target_pos,
                            direction = entry.direction,
                            force = entity.force,
                            quality = entity.quality,
                            player = entity.last_user
                        }
                        if entity.type == "entity-ghost" then
                            create_param.inner_name = entity.ghost_name
                            create_param.tags = entity.tags
                        end
                        table.insert(to_recreate, {
                            old_entity = entity,
                            old_unit_number = entity.unit_number,
                            create_param = create_param,
                            health = entity.type ~= "entity-ghost" and entity.health or nil,
                            fluids = fluids,
                            burner = burner_info,
                            recipe = recipe_name,
                            recipe_quality = recipe_quality_name,
                            mirroring = mirroring,
                            crafting_progress = crafting_progress,
                            bonus_progress = bonus_progress,
                            inventories = inventories,
                            wire_connections = wire_connections
                        })
                    end
                end
            end
        end

        if #to_recreate > 0 then
            local unit_to_item = {}
            for _, item in pairs(to_recreate) do
                if item.old_unit_number then
                    unit_to_item[item.old_unit_number] = item
                end
            end
            for i, e in pairs(entities) do
                if e.valid and e.unit_number and unit_to_item[e.unit_number] then
                    unit_to_item[e.unit_number].entities_idx = i
                end
            end
            for i, e in pairs(event_entities) do
                if e.valid and e.unit_number and unit_to_item[e.unit_number] then
                    unit_to_item[e.unit_number].event_idx = i
                end
            end
            for i, e in pairs(info.entities) do
                if e.valid and e.unit_number and unit_to_item[e.unit_number] then
                    unit_to_item[e.unit_number].info_idx = i
                end
            end

            for _, item in pairs(to_recreate) do
                if item.old_unit_number then
                    info.entity_map[item.old_unit_number] = nil
                end
                item.old_entity.destroy()
            end

            for _, item in pairs(to_recreate) do
                local new_entity = info.surface.create_entity(item.create_param)
                if new_entity then
                    item.new_entity = new_entity
                    if item.recipe then
                        pcall(function() new_entity.set_recipe(item.recipe, item.recipe_quality) end)
                    end
                    if item.mirroring ~= nil then
                        pcall(function() new_entity.mirroring = item.mirroring end)
                    end
                    if item.health then
                        new_entity.health = item.health
                    end
                    if item.crafting_progress then
                        pcall(function() new_entity.crafting_progress = item.crafting_progress end)
                    end
                    if item.bonus_progress then
                        pcall(function() new_entity.bonus_progress = item.bonus_progress end)
                    end
                    if item.fluids then
                        for i, fluid in pairs(item.fluids) do
                            if fluid then
                                new_entity.fluidbox[i] = fluid
                            end
                        end
                    end
                    if item.inventories then
                        for idx, stacks in pairs(item.inventories) do
                            local inv = new_entity.get_inventory(idx)
                            if inv then
                                for _, stack in pairs(stacks) do
                                    inv.insert(stack)
                                end
                            end
                        end
                    end
                    if item.burner and new_entity.burner then
                        if item.burner.currently_burning then
                            new_entity.burner.currently_burning = item.burner.currently_burning
                            new_entity.burner.remaining_burning_fuel = item.burner.remaining_burning_fuel
                        end
                        new_entity.burner.heat = item.burner.heat
                        local inv = new_entity.burner.inventory
                        if inv then
                            for _, stack in pairs(item.burner.inventory) do
                                inv.insert(stack)
                            end
                        end
                    end
                    if new_entity.unit_number then
                        info.entity_map[new_entity.unit_number] = new_entity
                    end
                    if item.entities_idx then entities[item.entities_idx] = new_entity end
                    if item.event_idx then event_entities[item.event_idx] = new_entity end
                    if item.info_idx then info.entities[item.info_idx] = new_entity end
                end
            end

            for _, item in pairs(to_recreate) do
                if item.new_entity and item.wire_connections then
                    for _, conn in pairs(item.wire_connections) do
                        local target_entity = conn.target_entity
                        if type(target_entity) == "number" then
                            target_entity = info.entity_map[target_entity]
                        end
                        if target_entity and target_entity.valid then
                            local c1 = item.new_entity.get_wire_connector(conn.src_connector_id, true)
                            local c2 = target_entity.get_wire_connector(conn.target_connector_id, true)
                            if c1 and c2 then
                                c1.connect_to(c2, true)
                            end
                        end
                    end
                end
            end
        end
    end

    for _, rail_info in pairs(rail_infos) do
        local e = info.surface.create_entity(rail_info)
        table.insert(event_entities, e)
    end

    for _, belt_info in pairs(belt_infos) do
        local ext = belt_info.ext
        belt_info.ext = nil
        local entity = info.surface.create_entity(belt_info --[[@as LuaSurface.create_entity_param ]])
        info.entity_map[ext.unit_number] = entity
        belt_info.ext = ext
        table.insert(event_entities, entity)
    end

    for _, belt_info in pairs(belt_infos) do
        local ext = belt_info.ext
        if ext.apply then ext.apply(info, ext) end
    end

    ---@type LuaEntity
    for _, entity in pairs(entities) do
        if entity.valid then entity.update_connections() end
    end

    -- items back
    for _, belt_info in pairs(belt_infos) do
        local ext = belt_info.ext
        if ext.lines then
            local belt = info.entity_map[ext.unit_number]
            if belt then
                for line_index, contents in pairs(ext.lines) do
                    local transport_line = belt.get_transport_line(line_index)
                    local pos = 0
                    for _, item in pairs(contents) do
                        local stack = item --[[@as ItemStackDefinition]]
                        local pos = item.position
                        local count = item.count
                        item.position = nil
                        transport_line.insert_at(pos, stack, count)
                    end
                end
            end
        end
    end

    if table_size(event_entities) > 0 then
        local data = { entities = event_entities }
        script.raise_event("on_factory_organizer_move", data)
    end
end

---@param info Teleporter
function Teleporter.check_connection(info)
    local surface = info.surface
    for _, entity in pairs(info.entities) do
        if entity.valid then
            local connectors = entity.get_wire_connectors(false)
            for _, connector in pairs(connectors) do
                if entity.type == "electric-pole" then
                    ---@type LuaWireConnector[]
                    local to_remove
                    for _, connection in pairs(connector.connections) do
                        local target = connection.target
                        if target.owner.surface == surface then
                            if not connector.can_wire_reach(target) then
                                if not to_remove then
                                    to_remove = { target }
                                else
                                    table.insert(to_remove, target)
                                end
                            end
                        end
                    end
                    if to_remove then
                        for _, connection in pairs(to_remove) do
                            connector.disconnect_from(connection)
                        end
                    end
                end
            end
        end
    end
end

---@param info Teleporter
---@param dx integer
---@param dy integer
function Teleporter.move_tiles(info, dx, dy)
    if not info.tile_map then return end
    local surface = info.surface
    local proto = info.proto
    local tiles_to_set = {}

    local tiles = {}
    for _, tile in pairs(info.tile_map) do
        if tile.valid then table.insert(tiles, tile) end
    end

    local compare = Teleporter.get_compare_func(dx, dy)
    table.sort(tiles, compare)

    for _, tile in pairs(tiles) do
        local pos = tile.position
        local x = pos.x + dx
        local y = pos.y + dy
        local previous_tile = surface.get_tile(x, y)
        if previous_tile then
            local previous_name = previous_tile.prototype.name
            if previous_tile.prototype.mineable_properties.minable then end
        end
        table.insert(tiles_to_set, { position = { x, y }, name = proto })
        table.insert(tiles_to_set,
            { position = { pos.x, pos.y }, name = tile.hidden_tile })
    end

    if #tiles_to_set > 0 then surface.set_tiles(tiles_to_set) end
end

---@param info Teleporter
---@param dx integer
---@param dy integer
---@return boolean failed
---@return boolean invalid_position
function Teleporter.check_collision(info, dx, dy)
    local surface = info.surface
    local failed = false
    local invalid_position = false
    local reported_tiles = {}

    for _, entity in pairs(info.entities) do
        if entity.valid then
            local position = entity.position
            if info.rotation ~= 0 then
                position = Teleporter.rotate_point(info, position)
            end
            position = { position.x + dx, position.y + dy }
            local can_place_param = {
                name = entity.name,
                force = entity.force,
                position = position,
                direction = (entity.direction + 4 * info.rotation) % 16
            }
            if entity.type == "entity-ghost" then
                can_place_param.inner_name = entity.ghost_name
            end
            if not surface.can_place_entity(can_place_param) then
                local bb = entity.bounding_box
                if info.rotation ~= 0 then
                    bb = Teleporter.rotate_box(info, bb)
                end
                bb = {
                    { bb.left_top.x + dx,     bb.left_top.y + dy },
                    { bb.right_bottom.x + dx, bb.right_bottom.y + dy }
                }
                local collision_mask = get_entity_prototype(entity).collision_mask
                local layers = collision_mask and collision_mask.layers or {}
                local collidings = surface.find_entities_filtered { area = bb }
                local entity_failed = false
                local has_moved_colliding = false

                for _, colliding in pairs(collidings) do
                    if not collision_unrestricted_types[colliding.type] then
                        local cmask = get_entity_prototype(colliding).collision_mask
                        local collides = false
                        if cmask and cmask.layers then
                            for layer, value in pairs(layers) do
                                if value and cmask.layers[layer] then
                                    collides = true
                                    break
                                end
                            end
                        end
                        if collides then
                            if colliding.unit_number and info.entity_map[colliding.unit_number] then
                                has_moved_colliding = true
                            else
                                failed = true
                                entity_failed = true
                                rendering.draw_circle {
                                    surface = surface,
                                    color = { 1, 0, 0 },
                                    target = colliding.position,
                                    radius = 0.2,
                                    time_to_live = 120,
                                    filled = true
                                }
                                game.print(get_entity_prototype(colliding).localised_name)
                            end
                        end
                    end
                end

                local tile_failed = false
                local tiles = surface.find_tiles_filtered { area = bb }
                for _, tile in pairs(tiles) do
                    local tmask = tile.prototype.collision_mask
                    if tmask and tmask.layers then
                        local collides = false
                        for layer, value in pairs(layers) do
                            if value and tmask.layers[layer] then
                                collides = true
                                break
                            end
                        end
                        if collides then
                            failed = true
                            invalid_position = true
                            tile_failed = true
                            rendering.draw_circle {
                                surface = surface,
                                color = { 1, 0, 0 },
                                target = { tile.position.x + 0.5, tile.position.y + 0.5 },
                                radius = 0.2,
                                time_to_live = 120,
                                filled = true
                            }
                            if not reported_tiles[tile.name] then
                                reported_tiles[tile.name] = true
                                game.print(tile.prototype.localised_name)
                            end
                        end
                    end
                end

                if not entity_failed and not tile_failed and not has_moved_colliding then
                    failed = true
                    invalid_position = true
                    rendering.draw_circle {
                        surface = surface,
                        color = { 1, 0, 0 },
                        target = position,
                        radius = 0.2,
                        time_to_live = 120,
                        filled = true
                    }
                end
            end
        end
    end
    return failed, invalid_position
end

---@param e EventData.CustomInputEvent
local function on_teleport(e)
    local player = game.players[e.player_index]
    local vars = tools.get_vars(player)
    local info = vars.info --[[@as Teleporter]]
    if not info then return end

    local position = player.position
    local dx = math.floor(position.x - info.start_pos.x) + info.move_x
    local dy = math.floor(position.y - info.start_pos.y) + info.move_y
    if dx == 0 and dy == 0 and info.rotation == 0 then return end
    if info.has_rails then
        dx = 2 * math.floor(dx / 2)
        dy = 2 * math.floor(dy / 2)
    end

    local failed, invalid_position = Teleporter.check_collision(info, dx, dy)
    if failed then
        if invalid_position then
            player.print({ prefix .. "-message.invalid_destination" }, { 1, 0, 0 })
        else
            player.print({ prefix .. "-message.collision" }, { 1, 0, 0 })
        end
        return
    end

    Teleporter.teleport(info, dx, dy)
    -- bplayer.teleport({ info.start_pos.x + dx - info.move_x, info.start_pos.y + dy - info.move_y })
    Teleporter.move_tiles(info, dx, dy)
    Teleporter.check_connection(info)
    Teleporter.end_teleport(e.player_index)
end

---@param e EventData.CustomInputEvent
local function on_end_teleport(e) Teleporter.end_teleport(e.player_index) end

script.on_event(prefix .. "-start_teleport", start_teleport)
script.on_event(prefix .. "-escape", on_end_teleport)
tools.on_gui_click(prefix .. "-bteleport", on_teleport)
tools.on_gui_click(prefix .. "-brotate", function(e)
    local player = game.players[e.player_index]
    local info = tools.get_vars(player).info --[[@as Teleporter]]
    if not info then return end
    Teleporter.rotate(info, player)
end)
tools.on_gui_click(prefix .. "-bcancel", on_end_teleport)
tools.on_event(defines.events.on_player_changed_surface, on_end_teleport)

--------------------------------

---@param event EventData.on_player_selected_area
local function on_player_selected_area(event)
    local player = game.players[event.player_index]

    if event.item ~= prefix .. "-selection_tool" then return end

    local vars = tools.get_vars(player)
    --- @type Teleporter
    local info = vars.info
    local entities = event.entities
    local start_pos = player.position

    if not info then
        ---@type Teleporter
        info = {
            start_pos = start_pos,
            previous_dx = 0,
            previous_dy = 0,
            surface = player.surface,
            move_x = 0,
            move_y = 0,
            rotation = 0
        }

        vars.info = info
    else
        Teleporter.clear_display_entities(info)
        info.previous_dx = 0
        info.previous_dy = 0
        info.start_pos = start_pos
    end

    if not Teleporter.add_entities(info, entities) or table_size(info.entities) ==
        0 then
        Teleporter.end_teleport(event.player_index)
        player.print({ prefix .. "-message.cannot_move_train" })
        return
    end
    Teleporter.display_entities(info)
    Teleporter.create_frame(player)
end

---@param event EventData.on_player_selected_area
local function on_player_alt_selected_area(event)
    local player = game.players[event.player_index]

    if event.item ~= prefix .. "-selection_tool" then return end

    local vars = tools.get_vars(player)
    --- @type Teleporter
    local info = vars.info
    if not info then return end

    local entities = event.entities
    Teleporter.clear_display_entities(info)
    Teleporter.remove_entities(info, entities)
    Teleporter.display_entities(info)
end

tools.on_event(defines.events.on_player_selected_area, on_player_selected_area)
tools.on_event(defines.events.on_player_alt_selected_area,
    on_player_alt_selected_area)

---@param info Teleporter
---@return integer
local function get_delta(info) return info.has_rails and 2 or 1 end

---@param player LuaPlayer
---@return Teleporter?
function Teleporter.create_from_selected(player)
    local selected = player.selected
    if not selected then return nil end
    if is_forbidden(selected) then return nil end
    if not is_allowed(selected) then return nil end

    local vars = tools.get_vars(player)
    local entities = { selected }
    local start_pos = player.position

    ---@type Teleporter
    local info = {
        start_pos = start_pos,
        previous_dx = 0,
        previous_dy = 0,
        surface = player.surface,
        move_x = 0,
        move_y = 0,
        rotation = 0
    }

    vars.info = info
    if not Teleporter.add_entities(info, entities) or table_size(info.entities) ==
        0 then
        Teleporter.end_teleport(player.index)
        player.print({ prefix .. "-message.cannot_move_train" })
        return nil
    end
    Teleporter.display_entities(info)
    Teleporter.create_frame(player)
    return info
end

--- @param e EventData.on_lua_shortcut
script.on_event(prefix .. "-north", function(e)
    local player = game.players[e.player_index]

    --- @type Teleporter?
    local info
    info = tools.get_vars(player).info
    if not info then
        info = Teleporter.create_from_selected(player)
        if not info then return end
    end

    info.move_y = info.move_y - get_delta(info)
    Teleporter.update_position(info, player)
end)

--- @param e EventData.on_lua_shortcut
script.on_event(prefix .. "-south", function(e)
    local player = game.players[e.player_index]

    --- @type Teleporter?
    local info
    info = tools.get_vars(player).info
    if not info then
        info = Teleporter.create_from_selected(player)
        if not info then return end
    end

    info.move_y = info.move_y + get_delta(info)
    Teleporter.update_position(info, player)
end)

--- @param e EventData.on_lua_shortcut
script.on_event(prefix .. "-west", function(e)
    local player = game.players[e.player_index]

    --- @type Teleporter?
    local info
    info = tools.get_vars(player).info
    if not info then
        info = Teleporter.create_from_selected(player)
        if not info then return end
    end

    info.move_x = info.move_x - get_delta(info)
    Teleporter.update_position(info, player)
end)

--- @param e EventData.on_lua_shortcut
script.on_event(prefix .. "-east", function(e)
    local player = game.players[e.player_index]

    --- @type Teleporter?
    local info
    info = tools.get_vars(player).info
    if not info then
        info = Teleporter.create_from_selected(player)
        if not info then return end
    end

    info.move_x = info.move_x + get_delta(info)
    Teleporter.update_position(info, player)
end)

script.on_event(prefix .. "-enter", --- @param e EventData.CustomInputEvent
    function(e)
        local player = game.players[e.player_index]

        --- @type Teleporter?
        local info
        info = tools.get_vars(player).info
        if not info then
            info = Teleporter.create_from_selected(player)
            if not info then return end
        end

        on_teleport(e)
    end)

---@param info Teleporter
---@param player LuaPlayer
function Teleporter.rotate(info, player)
    if not info.rotatable then
        player.print({ prefix .. "-message.cannot_rotate" }, { 1, 0, 0 })
        return
    end
    info.rotation = (info.rotation + 1) % 4
    info.matrix = rotation_matrix[info.rotation + 1]
    local frame = player.gui.left[frame_name]
    if frame then
        local brotate = frame.children[1].children[1][prefix .. "-brotate"]
        if brotate then
            brotate.caption = { "", { prefix .. ".brotate" }, " (" .. (info.rotation * 90) .. "°)" }
        end
    end
    Teleporter.clear_display_entities(info)
    info.previous_dx = 0
    info.previous_dy = 0
    Teleporter.display_entities(info)
    Teleporter.update_position(info, player)
end

script.on_event(prefix .. "-rotate", --- @param e EventData.CustomInputEvent
    function(e)
        local player = game.players[e.player_index]

        --- @type Teleporter?
        local info = tools.get_vars(player).info
        if not info then
            info = Teleporter.create_from_selected(player)
            if not info then return end
        end

        Teleporter.rotate(info, player)
    end)


---@param names string[]
function Teleporter.add_forbidden(names)
    for _, name in pairs(names) do forbidden_names[name] = true end
end

---@param names string[]
function Teleporter.add_not_moveable(names)
    for _, name in pairs(names) do not_moveable_names[name] = true end
end

---@param name string
---@param interface string
---@param method string
function Teleporter.add_collect_method(name, interface, method)
    collect_methods_by_name[name] = { interface = interface, method = method }
end

---@param name string
---@param interface string
---@param method string
function Teleporter.add_teleport_method(name, interface, method)
    teleport_methods_by_name[name] = { interface = interface, method = method }
end

---@param name string
---@param interface string
---@param method string
function Teleporter.add_preteleport_method(name, interface, method)
    preteleport_methods_by_name[name] = { interface = interface, method = method }
end

---@param call_table table<string, {interface:string, method:string}[]>
---@param name string
---@param interface string
---@param method string
local function table_insert_call(call_table, name, interface, method)
    local calls = call_table[name]
    if not calls then
        calls = {}
        call_table[name] = calls
    else
        for _, call in pairs(calls) do
            if call.interface == interface and call.method == method then
                return
            end
        end
    end
    table.insert(calls, { interface = interface, method = method })
end

---@param name string
---@param interface string
---@param method string
function Teleporter.add_collect_method_by_type(name, interface, method)
    table_insert_call(collect_methods_by_type, name, interface, method)
end

---@param name string
---@param interface string
---@param method string
function Teleporter.add_teleport_method_by_type(name, interface, method)
    table_insert_call(teleport_methods_by_type, name, interface, method)
end

remote.add_interface("factory_organizer", {
    add_forbidden = Teleporter.add_forbidden,
    add_not_moveable = Teleporter.add_not_moveable,
    add_collect_method = Teleporter.add_collect_method,
    add_collect_method_by_type = Teleporter.add_collect_method_by_type,
    add_teleport_method = Teleporter.add_teleport_method,
    add_teleport_method_by_type = Teleporter.add_teleport_method_by_type,
    add_preteleport_method = Teleporter.add_preteleport_method,
})
