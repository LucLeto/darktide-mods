--- Aiming blessing detection for Perfect Thrust; decides what the ring shows while aiming down sights.
-- Tracks the local player's ranged aim (the game's alternate fire) for blessings that gain a step
-- per interval while aiming and start over on every shot: Surgical, built on the
-- `chance_based_on_aim_time` buff template (a `stepped_stat_buff`), and Pinpointing Target, built on
-- `power_level_on_aim_time` (a `proc_buff` with a lerped stat) and, on the Grenadier Gauntlet, on a
-- clone of `chance_based_on_aim_time` with its own step functions. Every weapon's blessing is a
-- clone of one of these two base templates and shares its `start_func`, so the blessings are
-- recognised by that function rather than by a per-weapon list, and their interval and step count
-- are resolved per buff from the blessing tier's override data.
--
-- Both base templates compute their steps from the same inputs: whether alternate fire is active,
-- the later of its start and the last shot, and the latest fixed-step time. No stack count is
-- replicated that could confirm them - a stepped buff computes its steps on demand, and the proc
-- events of a non-predicted buff run on the server only - but the local player predicts these
-- components on the same fixed frames the server simulates. This module evaluates the game's
-- formula on them, so the `timing_mode` setting does not apply to aiming.
--
-- With the `show_crit_marker` setting on, an aim with Surgical also reports the 100% critical
-- chance marker: the earliest step of Surgical from which the next aimed shot's ranged critical
-- strike chance is certain, as a share of the ring. The game rolls that shot's critical strike once,
-- when the shot action starts, from the buff stats it aggregated earlier in the same fixed step, the
-- archetype's base chance and the shot action's weapon handling template, and its roll is certain
-- once the chance rounds to 1 (`CriticalStrike.chance`, `CriticalStrike.is_critical_strike`). This
-- module evaluates that formula for each Surgical step on the stats aggregated for the latest fixed
-- step, minus the share Surgical's own current steps add to them, so a total above 100% is never
-- distorted. It never calls the roll or the action's check.
--
-- Loaded by `PerfectThrust.lua` through `mod:io_dofile` and stored as `mod._aim_tracker`. The HUD
-- element of a HUD whose player is the local player calls `refresh` with that player's extensions
-- once per frame while no melee windup is tracked and the `show_ads_blessings` setting is on. The
-- active buffs are scanned once per aim, when alternate fire starts or the wielded slot changes;
-- the shot's weapon handling template and the base chance are resolved once per aim with Surgical,
-- and the marker once per fixed step. Only game state is read, and all state lives in module locals
-- with preallocated tables, so nothing is allocated per frame. With debug output on,
-- `PerfectThrust.lua` also feeds `on_shoot_start` from a hook, to log the game's own chance at each
-- aimed shot next to the marker.
-- module: PerfectThrust_aim_tracker
-- author: LucLeto
local mod = get_mod("PerfectThrust")
local BaseWeaponTraitBuffTemplates = require("scripts/settings/buff/weapon_traits_buff_templates/base_weapon_trait_buff_templates")
local CriticalStrike = require("scripts/utilities/attack/critical_strike")
local FixedFrame = require("scripts/utilities/fixed_frame")

local math_floor = math.floor
local math_huge = math.huge
local pairs = pairs
local pcall = pcall
local string_find = string.find
local string_format = string.format
local table_concat = table.concat
local table_clear = table.clear
    or function (t)
        for k in pairs(t) do
            t[k] = nil
        end
    end
local type = type

-- ----------------------------------------------------------------------------
-- Constants
-- ----------------------------------------------------------------------------

--- Base templates of the aiming blessings, if the game still defines them.
local STEPPED_AIM_TEMPLATE = BaseWeaponTraitBuffTemplates.chance_based_on_aim_time
local LERPED_AIM_TEMPLATE = BaseWeaponTraitBuffTemplates.power_level_on_aim_time

--- `start_func` shared by every clone of the stepped base template (Surgical, and the Grenadier
-- Gauntlet's Pinpointing Target, which replaces only the step functions), and by every clone of
-- the lerped one (Pinpointing Target). Both read the alternate_fire and action_shoot components.
local STEPPED_AIM_START_FUNC = STEPPED_AIM_TEMPLATE and STEPPED_AIM_TEMPLATE.start_func
local LERPED_AIM_START_FUNC = LERPED_AIM_TEMPLATE and LERPED_AIM_TEMPLATE.start_func

--- Kinds of aiming blessing, by the base template they are cloned from.
local KIND_STEPPED = "stepped"
local KIND_LERPED = "lerped"

--- Most aiming blessings tracked during one aim; further matches are ignored.
local MAX_EFFECTS = 4

--- Highest fill before every blessing has reached its last step.
-- Keeps the time-based fill from showing a full ring ahead of the game's own step count.
local NEARLY_FULL = 0.999

--- Prefix of every debug line, as in `PerfectThrust_tracker.lua`.
local DEBUG_PREFIX = "[Perfect Thrust] "

--- Stands in for a buff's missing override data; never written.
local EMPTY_TABLE = {}

--- Buff stats that add to the chance of a ranged critical strike, as `CriticalStrike.chance` reads
-- them; the stats of a blessing's step are summed over these.
local CRIT_STAT = "critical_strike_chance"
local RANGED_CRIT_STAT = "ranged_critical_strike_chance"

--- Lowest chance the game turns into a certain critical strike. `CriticalStrike.is_critical_strike`
-- rounds the chance to two decimals and the roll succeeds without randomness from 1 on, so from
-- 0.995. The margin keeps a sum that lands exactly on 0.995 from counting as reached: whether the
-- game rounds it up depends on the order in which it added the buffs, which is not known here.
local GUARANTEED_CHANCE = 0.995 + 1e-9

--- Action kinds that start alternate fire, from whose chain actions the aimed shot is found; the
-- kind of an action that charges before the shot and is followed one chain further; the start of
-- every shooting action kind.
local AIM_ACTION_KINDS = {
    aim = true,
    block_aiming = true
}
local CHARGE_ACTION_KIND = "charge_ammo"
local SHOOT_KIND_PREFIX = "shoot"

--- Why the 100% critical chance marker shows or not, for the debug output.
local CRIT_REACHED = "reached"
local CRIT_AT_READY = "only at READY"
local CRIT_UNREACHABLE = "unreachable"
local CRIT_GUARANTEED = "guaranteed by a keyword"
local CRIT_PREVENTED = "prevented by a keyword"
local CRIT_UNAVAILABLE = "stats unavailable"

--- The aim tracker module table returned to `PerfectThrust.lua`.
local AimTracker = {}

-- ----------------------------------------------------------------------------
-- State
-- ----------------------------------------------------------------------------

--- Blessing kind by buff template name, or false for a template that is no aiming blessing.
-- Templates never change at runtime, so each one is resolved at most once.
local kind_cache = {}

--- Preallocated pool of the blessings tracked during the current aim.
-- Only the first `state.effect_count` entries are in use. Fields:
-- `name` buff template name;
-- `kind` `KIND_STEPPED` or `KIND_LERPED`;
-- `duration` seconds per step;
-- `max_steps` steps at which the blessing is at its maximum;
-- `steps` steps the game grants at the latest refresh, from 0 to `max_steps`;
-- `crit_per_step` ranged critical strike chance each step adds, 0 for a blessing that adds none
-- and -1 for one whose share cannot be counted per step.
local effects = {}

--- Scratch list of the per-blessing parts of a debug line.
local debug_parts = {}

for i = 1, MAX_EFFECTS do
    effects[i] = {
        name = nil,
        kind = nil,
        duration = 1,
        max_steps = 1,
        steps = 0,
        crit_per_step = 0
    }
end

--- Scratch results of the walk over the wielded weapon's actions for the aimed shot: the lowest
-- critical strike chance modifier of a shot found, that shot's action name, and whether a shot's
-- weapon handling template could not be read.
local shot_walk = {
    modifier = nil,
    action_name = nil,
    failed = false
}

--- The aim being tracked.
-- `unit_data_extension` is the local player's unit data extension the three cached components
-- were read from; they are read again only when it changes. `active` is set while an aim is open,
-- with or without blessings: `start_t` is alternate fire's start time and `wielded_slot` the slot
-- it was scanned for, `effect_count` the blessings found and `span` the seconds the slowest of them
-- needs to reach its maximum. `check_t` is the later of `start_t` and the last shot, from which the
-- game counts the steps, `shots` the shots fired during the aim and `elapsed` the fixed-step time
-- since `check_t` at the latest refresh. `fill` and `ready` are the last values returned by
-- `AimTracker.refresh`; `ready` stays set until the next shot.
--
-- The 100% critical chance marker: `crit_index` is the tracked blessing that adds critical strike
-- chance per step (Surgical), or 0 without one. `crit_resolved` is set once the shot and the base
-- chance were looked up for the aim and `crit_ready` if that succeeded, with `crit_base` the
-- archetype's base chance, `crit_handling` the aimed shot's chance modifier and `crit_shot_action`
-- its action name. `crit_t` is the fixed-step time the marker was last evaluated for,
-- `crit_required` the step from which the chance is certain, or -1, `crit_reason` why, and
-- `crit_marker` the marker's share of the ring, or nil. `crit_guaranteed` is whether a keyword
-- guaranteed the critical strike at the last evaluation, and `crit_guarantee_spent` is set by a shot
-- fired with that guarantee until the keyword has gone; it outlasts the aim, as the guarantee does,
-- and only a new player unit or `reset` clears it otherwise.
local state = {
    unit_data_extension = nil,
    alternate_fire_component = nil,
    action_shoot_component = nil,
    inventory_component = nil,
    active = false,
    start_t = 0,
    wielded_slot = nil,
    effect_count = 0,
    span = 0,
    check_t = 0,
    shots = 0,
    elapsed = 0,
    fill = 0,
    ready = false,
    crit_index = 0,
    crit_resolved = false,
    crit_ready = false,
    crit_base = 0,
    crit_handling = 0,
    crit_shot_action = nil,
    crit_t = -1,
    crit_required = -1,
    crit_reason = nil,
    crit_marker = nil,
    crit_guaranteed = false,
    crit_guarantee_spent = false
}

-- ----------------------------------------------------------------------------
-- Blessing discovery
-- ----------------------------------------------------------------------------

--- Returns the cached kind of a buff template, resolving it on first use.
-- tab: template buff template
-- treturn: string|bool `KIND_STEPPED`, `KIND_LERPED`, or false when it is no aiming blessing
local function _kind(template)
    local name = template.name

    if not name then
        return false
    end

    local kind = kind_cache[name]

    if kind == nil then
        local start_func = template.start_func

        if start_func == nil then
            kind = false
        elseif start_func == STEPPED_AIM_START_FUNC then
            kind = KIND_STEPPED
        elseif start_func == LERPED_AIM_START_FUNC then
            kind = KIND_LERPED
        else
            kind = false
        end

        kind_cache[name] = kind
    end

    return kind
end

--- Returns whether one of the first `count` tracked blessings already uses the given template.
-- int: count blessings filled in so far
-- string: name buff template name
-- treturn: bool
local function _has_effect(count, name)
    for i = 1, count do
        if effects[i].name == name then
            return true
        end
    end

    return false
end

--- Returns the interval and step count of an aiming blessing, as its buff resolves them.
-- A stepped buff takes `duration_per_stack` from the tier's override data or the template, and its
-- maximum from `min_max_step_func`, called with the buff's own template data and context as
-- `SteppedStatBuff` does; its single stack adds nothing, as `stack_offset` takes it back to zero. A
-- lerped buff takes `duration_per_step` and `num_steps_for_max_stat` from the override data or the
-- template. Nothing is returned when a value is missing or not a positive finite number. The
-- lowest step is the stepped buff's minimum from `min_max_step_func`, and 0 for a lerped buff.
-- tab: buff_instance active buff
-- tab: template its buff template
-- string: kind `KIND_STEPPED` or `KIND_LERPED`
-- treturn: ?number seconds per step
-- treturn: ?number steps at the maximum
-- treturn: ?number lowest step, nil if the stepped buff's minimum is not a number
local function _resolve_steps(buff_instance, template, kind)
    local override_data = buff_instance._template_override_data

    if type(override_data) ~= "table" then
        override_data = EMPTY_TABLE
    end

    local duration, max_steps
    local min_steps = 0

    if kind == KIND_STEPPED then
        duration = override_data.duration_per_stack or template.duration_per_stack
        min_steps = nil

        local min_max_step_func = template.min_max_step_func

        if min_max_step_func then
            local ok, min, max = pcall(min_max_step_func, buff_instance._template_data, buff_instance._template_context)

            if ok then
                max_steps = max

                if type(min) == "number" then
                    min_steps = min
                end
            end
        end
    else
        duration = override_data.duration_per_step or template.duration_per_step
        max_steps = override_data.num_steps_for_max_stat or template.num_steps_for_max_stat
    end

    -- The comparisons also reject NaN, which fails every one of them.
    if type(duration) ~= "number" or not (duration > 0 and duration < math_huge) or type(max_steps) ~= "number" or not (max_steps >= 1 and max_steps < math_huge) then
        return nil
    end

    return duration, max_steps, min_steps
end

--- Returns the critical strike chance one of a table's stats adds per step, as
-- `Buff._calculate_stat_buffs` applies it: the trait tier's `stat_buffs` value replaces the
-- template's, and either is added once per step.
-- tab: stats a buff template's stat table
-- ?tab: overrides the trait tier's `stat_buffs`, or nil
-- string: key `CRIT_STAT` or `RANGED_CRIT_STAT`
-- treturn: ?number chance per step, 0 without the stat, nil if it is not a number
local function _crit_stat_per_step(stats, overrides, key)
    local value = stats[key]

    if value == nil then
        return 0
    end

    value = overrides and overrides[key] or value

    if type(value) ~= "number" then
        return nil
    end

    return value
end

--- Returns the ranged critical strike chance a stepped aiming blessing adds per step.
-- Sums both critical strike chance stats of the template's `stat_buffs` and of its conditional
-- stats, the trait tier's `conditional_stat_buffs` replacing the template's, each with the tier's
-- `stat_buffs` values, as `Buff.update_stat_buffs` adds them once per step. The aggregate the game
-- rolls against then holds exactly `steps` times this value; that only holds when the value cannot
-- vary and the buff's own stack adds no step, so a blessing with stat multipliers, per-stat
-- conditions, stepped or lerped stat tables, a stack that counts past the stack offset or a lowest
-- step other than 0 is reported as not countable. Plain table reads; called through pcall.
-- tab: buff_instance active stepped buff
-- tab: template its buff template
-- ?number: min_steps its lowest step from `min_max_step_func`
-- treturn: number chance per step; 0 for a blessing that adds none, -1 for one that cannot be counted
local function _crit_per_step(buff_instance, template, min_steps)
    local override_data = buff_instance._template_override_data

    if type(override_data) ~= "table" then
        override_data = EMPTY_TABLE
    end

    local overrides = override_data.stat_buffs

    if type(overrides) ~= "table" then
        overrides = nil
    end

    local per_step = 0
    local stats = template.stat_buffs

    for pass = 1, 2 do
        if pass == 2 then
            stats = override_data.conditional_stat_buffs or template.conditional_stat_buffs
        end

        if type(stats) == "table" then
            local crit = _crit_stat_per_step(stats, overrides, CRIT_STAT)
            local ranged_crit = _crit_stat_per_step(stats, overrides, RANGED_CRIT_STAT)

            if not crit or not ranged_crit then
                return -1
            end

            per_step = per_step + crit + ranged_crit
        end
    end

    if per_step == 0 then
        return 0
    end

    local stack_count = buff_instance:stack_count()
    local stack_offset = template.stack_offset or 0

    -- The comparison also rejects NaN.
    if not (per_step > 0 and per_step < math_huge) or template.stat_buff_multiplier or template.stat_buff_multipliers or template.conditional_stat_buffs_funcs or override_data.stepped_stat_buffs or template.stepped_stat_buffs or template.lerped_stat_buffs or template.conditional_lerped_stat_buffs or type(stack_count) ~= "number" or type(stack_offset) ~= "number" or stack_count + stack_offset > 0 or min_steps ~= 0 then
        return -1
    end

    return per_step
end

--- Walks one chain of a weapon's actions for the aimed shot; defined below.
local _visit_chain

--- Records a chained action as the aimed shot if it shoots, or follows a charging action's own
-- chain once, as the Helbore charges before its aimed shot. A shot's chance modifier is read from
-- the wielded weapon's built weapon handling template of that action, as the game reads it when the
-- shot starts: 0 without a template or without a `critical_strike` block, as for the Headhunter
-- Autogun's bursts. The lowest modifier of all shots found is kept, so a weapon with several aimed
-- shots never shows the marker early.
-- tab: weapon_extension the local player's weapon extension
-- tab: actions the wielded weapon template's actions
-- string: action_name chained action
-- int: depth chains followed so far
local function _visit_shot(weapon_extension, actions, action_name, depth)
    local action = actions[action_name]

    if type(action) ~= "table" then
        return
    end

    local kind = action.kind

    if type(kind) ~= "string" then
        return
    end

    if string_find(kind, SHOOT_KIND_PREFIX, 1, true) == 1 then
        local modifier = 0
        local template_name = action.weapon_handling_template

        if template_name ~= nil and template_name ~= "none" then
            local template = weapon_extension:_weapon_tweak_template("weapon_handling", template_name)

            if type(template) ~= "table" then
                shot_walk.failed = true

                return
            end

            local critical_strike = template.critical_strike

            modifier = type(critical_strike) == "table" and critical_strike.chance_modifier or 0

            -- The comparisons also reject NaN.
            if type(modifier) ~= "number" or not (modifier > -math_huge and modifier < math_huge) then
                shot_walk.failed = true

                return
            end
        end

        if shot_walk.modifier == nil or modifier < shot_walk.modifier then
            shot_walk.modifier = modifier
            shot_walk.action_name = action_name
        end
    elseif kind == CHARGE_ACTION_KIND and depth < 2 then
        _visit_chain(weapon_extension, actions, action.allowed_chain_actions, depth + 1)
    end
end

--- Visits every action an action's chain actions lead to. An entry names one action, or is a list
-- of entries, as the wield chain is.
-- tab: weapon_extension the local player's weapon extension
-- tab: actions the wielded weapon template's actions
-- ?tab: chain an action's `allowed_chain_actions`
-- int: depth chains followed so far, counting this one
_visit_chain = function (weapon_extension, actions, chain, depth)
    if type(chain) ~= "table" then
        return
    end

    for _, entry in pairs(chain) do
        if type(entry) == "table" then
            local action_name = entry.action_name

            if action_name ~= nil then
                _visit_shot(weapon_extension, actions, action_name, depth)
            else
                local i = 1
                local item = entry[1]

                while item ~= nil do
                    if type(item) == "table" and item.action_name ~= nil then
                        _visit_shot(weapon_extension, actions, item.action_name, depth)
                    end

                    i = i + 1
                    item = entry[i]
                end
            end
        end
    end
end

--- Returns the archetype's base critical strike chance and the critical strike chance modifier and
-- action name of the wielded weapon's aimed shot.
-- The aimed shot is found from the actions that start alternate fire, `aim` or `block_aiming`:
-- every action their chains lead to that shoots, or that a charging action they lead to chains to
-- (see `_visit_shot`). Nothing is returned when the base chance is not a number, no shot is found
-- or a shot's weapon handling template cannot be read. Writes only `shot_walk`; called through
-- pcall.
-- ?tab: player the local player
-- ?tab: weapon_extension the local player's weapon extension
-- treturn: ?number base critical strike chance
-- treturn: ?number the aimed shot's critical strike chance modifier
-- treturn: ?string the aimed shot's action name
local function _resolve_crit_inputs(player, weapon_extension)
    local profile = player and player:profile()
    local archetype = profile and profile.archetype
    local base = archetype and archetype.base_critical_strike_chance

    -- The comparisons also reject NaN.
    if type(base) ~= "number" or not (base > -math_huge and base < math_huge) or not weapon_extension or not weapon_extension._weapon_tweak_template then
        return nil
    end

    local weapon_template = weapon_extension:weapon_template()
    local actions = weapon_template and weapon_template.actions

    if type(actions) ~= "table" then
        return nil
    end

    shot_walk.modifier = nil
    shot_walk.action_name = nil
    shot_walk.failed = false

    for _, action in pairs(actions) do
        if type(action) == "table" and AIM_ACTION_KINDS[action.kind] then
            _visit_chain(weapon_extension, actions, action.allowed_chain_actions, 1)
        end
    end

    if shot_walk.failed or shot_walk.modifier == nil then
        return nil
    end

    return base, shot_walk.modifier, shot_walk.action_name
end

--- Ends the tracked aim and clears its state; the cached components are kept.
local function _reset_session()
    state.active = false
    state.start_t = 0
    state.wielded_slot = nil
    state.effect_count = 0
    state.span = 0
    state.check_t = 0
    state.shots = 0
    state.elapsed = 0
    state.fill = 0
    state.ready = false
    state.crit_index = 0
    state.crit_resolved = false
    state.crit_ready = false
    state.crit_base = 0
    state.crit_handling = 0
    state.crit_shot_action = nil
    state.crit_t = -1
    state.crit_required = -1
    state.crit_reason = nil
    state.crit_marker = nil
    state.crit_guaranteed = false
end

--- Ends the tracked aim and forgets the cached components and a spent critical strike guarantee.
local function _reset_state()
    _reset_session()

    state.crit_guarantee_spent = false
    state.unit_data_extension = nil
    state.alternate_fire_component = nil
    state.action_shoot_component = nil
    state.inventory_component = nil
end

--- Caches the components of a new local player unit.
-- The components stay nil when one of them cannot be read; `AimTracker.refresh` then shows nothing.
-- tab: unit_data_extension the local player's unit data extension
local function _bind_unit(unit_data_extension)
    state.unit_data_extension = unit_data_extension

    local read_component = unit_data_extension.read_component

    if not read_component then
        return
    end

    local alternate_fire_component = read_component(unit_data_extension, "alternate_fire")
    local action_shoot_component = read_component(unit_data_extension, "action_shoot")
    local inventory_component = read_component(unit_data_extension, "inventory")

    if alternate_fire_component and action_shoot_component and inventory_component then
        state.alternate_fire_component = alternate_fire_component
        state.action_shoot_component = action_shoot_component
        state.inventory_component = inventory_component
    end
end

-- ----------------------------------------------------------------------------
-- Debug output
-- ----------------------------------------------------------------------------

--- Formats the tracked blessings as `name steps/max` pairs, or with `with_interval` as
-- `name max x interval` pairs, for a debug line.
-- ?bool: with_interval whether to show the interval instead of the current steps
-- treturn: string
local function _debug_effects(with_interval)
    table_clear(debug_parts)

    for i = 1, state.effect_count do
        local effect = effects[i]

        if with_interval then
            debug_parts[i] = string_format("%s %d x %gs", effect.name, effect.max_steps, effect.duration)
        else
            debug_parts[i] = string_format("%s %d/%d", effect.name, effect.steps, effect.max_steps)
        end
    end

    return table_concat(debug_parts, ", ")
end

--- Writes the end of a tracked aim with blessings to the log when debug output is enabled.
-- param: reason why tracking ended
local function _debug_finish(reason)
    if not state.active or state.effect_count == 0 or not mod._settings.debug_logging then
        return
    end

    mod:info(DEBUG_PREFIX .. "ADS end (%s) after %.2fs, %d shots, ready=%s: %s", tostring(reason), state.elapsed, state.shots, tostring(state.ready), _debug_effects())
end

-- ----------------------------------------------------------------------------
-- Aim tracking
-- ----------------------------------------------------------------------------

--- Ends an open aim whose alternate fire start time or last shot time is not a number.
-- treturn: bool false, the ring is not visible
-- treturn: number fill fraction 0
-- treturn: bool false, not READY
local function _end_untimed_aim()
    if state.active then
        _debug_finish("timing unavailable")
        _reset_session()
    end

    return false, 0, false
end

--- Starts tracking an aim and finds its blessings.
-- Scans the active buffs once and keeps the aiming blessings of the wielded slot; like the game's
-- own stat check, blessings of a weapon that is not wielded do not count. A stepped blessing's
-- critical strike chance per step is read here too; the one blessing that adds some (Surgical)
-- becomes `crit_index`, unless a second one does or its share cannot be counted per step.
-- ?tab: buff_extension the local player's buff extension
-- number: start_t alternate fire's start time
-- number: fire_last_t time of the last shot
-- string: wielded_slot the wielded inventory slot
local function _start_session(buff_extension, start_t, fire_last_t, wielded_slot)
    local buffs = buff_extension and buff_extension.buffs and buff_extension:buffs()
    local debug_logging = mod._settings.debug_logging
    local count = 0
    local span = 0
    local crit_index = 0
    local buff_count = buffs and #buffs or 0

    for i = 1, buff_count do
        local buff_instance = buffs[i]
        local template = buff_instance:template()
        local kind = template and _kind(template)

        if kind and buff_instance:item_slot_name() == wielded_slot and not _has_effect(count, template.name) then
            local duration, max_steps, min_steps = _resolve_steps(buff_instance, template, kind)

            if duration then
                count = count + 1

                local effect = effects[count]

                effect.name = template.name
                effect.kind = kind
                effect.duration = duration
                effect.max_steps = max_steps
                effect.steps = 0

                local crit_per_step = 0

                if kind == KIND_STEPPED then
                    local ok, value = pcall(_crit_per_step, buff_instance, template, min_steps)

                    crit_per_step = ok and value or -1
                end

                effect.crit_per_step = crit_per_step

                if crit_per_step ~= 0 then
                    -- A second blessing with critical strike chance, or one that cannot be counted,
                    -- leaves the aim without a marker.
                    crit_index = crit_index == 0 and crit_per_step > 0 and count or -1
                end

                local effect_span = max_steps * duration

                if effect_span > span then
                    span = effect_span
                end

                if count == MAX_EFFECTS then
                    break
                end
            elseif debug_logging then
                mod:info(DEBUG_PREFIX .. "%s skipped: its interval or step count could not be resolved", tostring(template.name))
            end
        end
    end

    state.active = true
    state.start_t = start_t
    state.wielded_slot = wielded_slot
    state.effect_count = count
    state.span = span
    state.check_t = fire_last_t > start_t and fire_last_t or start_t
    state.shots = 0
    state.elapsed = 0
    state.fill = 0
    state.ready = false
    state.crit_index = crit_index > 0 and crit_index or 0

    if debug_logging then
        if count == 0 then
            mod:info(DEBUG_PREFIX .. "ADS %s: no aiming blessing", tostring(wielded_slot))
        else
            mod:info(DEBUG_PREFIX .. "ADS %s: expected READY %.2fs, blessings: %s", tostring(wielded_slot), span, _debug_effects(true))

            if crit_index < 0 then
                mod:info(DEBUG_PREFIX .. "ADS 100%% crit marker unavailable: more than one blessing adds critical chance, or one's share cannot be counted per step")
            end
        end
    end
end

-- ----------------------------------------------------------------------------
-- 100% critical chance marker
-- ----------------------------------------------------------------------------

--- Writes a change of the 100% critical chance marker to the log; only called with debug output on.
-- string: reason one of the `CRIT_*` reasons
-- int: required step from which the chance is certain, or -1
-- tab: effect the blessing that adds critical strike chance
-- number: crit the aggregated `critical_strike_chance`
-- number: ranged_crit the aggregated `ranged_critical_strike_chance`
-- number: convert the aggregated `critical_strike_chance_to_damage_convert`
-- number: best the chance at the blessing's maximum, for an unreachable marker
local function _debug_crit(reason, required, effect, crit, ranged_crit, convert, best)
    local steps = effect.steps
    local per_step = effect.crit_per_step

    if reason == CRIT_REACHED or reason == CRIT_AT_READY then
        mod:info(DEBUG_PREFIX .. "ADS 100%% crit %s from %d/%d steps (%.2fs): base %.3f, crit %.3f (Surgical %.3f at %d/%d), ranged %.3f, handling %+.3f, convert %.2f", reason, required, effect.max_steps, required * effect.duration, state.crit_base, crit, steps * per_step, steps, effect.max_steps, ranged_crit, state.crit_handling, convert)
    elseif reason == CRIT_UNREACHABLE then
        mod:info(DEBUG_PREFIX .. "ADS 100%% crit unreachable, %.3f at %d/%d steps: base %.3f, crit %.3f (Surgical %.3f at %d/%d), ranged %.3f, handling %+.3f, convert %.2f", best, effect.max_steps, effect.max_steps, state.crit_base, crit, steps * per_step, steps, effect.max_steps, ranged_crit, state.crit_handling, convert)
    else
        mod:info(DEBUG_PREFIX .. "ADS 100%% crit %s", reason)
    end
end

--- Evaluates the 100% critical chance marker on the latest fixed step's aggregated buff stats.
-- The aggregate holds the critical strike chance of every buff, Surgical's at the steps
-- `refresh` has just counted for the same fixed step; taking those out leaves the chance without
-- Surgical, uncapped. For each step from 0 to Surgical's maximum, the chance of the aimed shot is
-- then computed as `CriticalStrike.chance` does: the base chance plus the stats and the shot's
-- modifier, clamped to 0..1, times what critical strike chance conversion leaves; the first step
-- from `GUARANTEED_CHANCE` on is the marker's. `prevent_critical_strike` hides the marker, and
-- `guaranteed_critical_strike` or `guaranteed_ranged_critical_strike` puts it at 0, as they take
-- precedence in `ActionWeaponBase._check_for_critical_strike` - except while a guarantee is still
-- present after a shot fired with it, as a guarantee the server removes reaches the client late.
-- The marker is the step's time on the ring; a step reached only at the ring's end, READY, shows
-- none, as READY marks it already.
-- ?tab: buff_extension the local player's buff extension
local function _update_crit_marker(buff_extension)
    local effect = effects[state.crit_index]
    local required = -1
    local reason = CRIT_UNAVAILABLE
    local crit, ranged_crit, convert
    local best = 0

    state.crit_guaranteed = false

    if buff_extension then
        local stat_buffs = buff_extension:stat_buffs()

        crit = stat_buffs.critical_strike_chance
        ranged_crit = stat_buffs.ranged_critical_strike_chance
        convert = stat_buffs.critical_strike_chance_to_damage_convert
    end

    if type(crit) ~= "number" or type(ranged_crit) ~= "number" or type(convert) ~= "number" then
        reason = CRIT_UNAVAILABLE
    elseif buff_extension:has_keyword("prevent_critical_strike") then
        reason = CRIT_PREVENTED
    else
        local guaranteed = buff_extension:has_keyword("guaranteed_critical_strike") or buff_extension:has_keyword("guaranteed_ranged_critical_strike")

        state.crit_guaranteed = guaranteed

        if not guaranteed then
            state.crit_guarantee_spent = false
        end

        if guaranteed and not state.crit_guarantee_spent then
            required = 0
            reason = CRIT_GUARANTEED
        else
            local per_step = effect.crit_per_step
            local other = crit + ranged_crit - effect.steps * per_step
            local base = state.crit_base
            local handling = state.crit_handling
            local factor = 1 - convert

            for step = 0, effect.max_steps do
                local chance = base + ((other + step * per_step) + handling)

                if chance > 1 then
                    chance = 1
                elseif chance < 0 then
                    chance = 0
                end

                best = chance * factor

                if best >= GUARANTEED_CHANCE then
                    required = step

                    break
                end
            end

            reason = required >= 0 and CRIT_REACHED or CRIT_UNREACHABLE
        end
    end

    local marker = nil

    if required >= 0 then
        marker = required * effect.duration / state.span

        if marker >= 1 then
            marker = nil
            reason = CRIT_AT_READY
        end
    end

    state.crit_marker = marker

    if required ~= state.crit_required or reason ~= state.crit_reason then
        state.crit_required = required
        state.crit_reason = reason

        if mod._settings.debug_logging then
            _debug_crit(reason, required, effect, crit, ranged_crit, convert, best)
        end
    end
end

--- Returns the 100% critical chance marker of the tracked aim with Surgical.
-- On the first call of an aim it resolves the base chance and the aimed shot (`_resolve_crit_inputs`,
-- through pcall); without them the aim shows no marker. Afterwards it evaluates the marker once
-- per fixed step. While the latest fixed step is the one in which alternate fire started or the
-- last shot was fired (`elapsed` 0), the aggregate still holds Surgical's steps from before, so the
-- marker keeps its previous value for that step.
-- tab: player_extensions the local player's extensions, with `buff` and `weapon`
-- ?tab: player the local player
-- number: latest_t the latest fixed-step time
-- number: elapsed fixed-step time since `check_t`
-- treturn: ?number the marker's share of the ring from 0, below 1, or nil without a marker
local function _crit_marker(player_extensions, player, latest_t, elapsed)
    if not state.crit_resolved then
        state.crit_resolved = true

        local ok, base, handling, shot_action = pcall(_resolve_crit_inputs, player, player_extensions.weapon)

        if ok and base then
            state.crit_ready = true
            state.crit_base = base
            state.crit_handling = handling
            state.crit_shot_action = shot_action
        end

        if mod._settings.debug_logging then
            local effect = effects[state.crit_index]

            if state.crit_ready then
                mod:info(DEBUG_PREFIX .. "ADS crit: %s %+.3f per step, shot %s handling %+.3f, base %.3f", effect.name, effect.crit_per_step, tostring(shot_action), handling, base)
            else
                mod:info(DEBUG_PREFIX .. "ADS 100%% crit marker unavailable: base chance or aimed shot not resolved (%s)", ok and "not found" or tostring(base))
            end
        end
    end

    if not state.crit_ready then
        return nil
    end

    if latest_t ~= state.crit_t then
        state.crit_t = latest_t

        if elapsed > 0 then
            _update_crit_marker(player_extensions.buff)
        end
    end

    return state.crit_marker
end

--- Updates the tracked aim and returns what the ring should show.
-- Called by the HUD element every frame while no melee windup is tracked and the
-- `show_ads_blessings` setting is on. The aim ends when alternate fire is no longer active, which
-- covers leaving ADS, reloads, weapon switches, staggers and the Shotpistol & Shield push; a new
-- alternate fire start time or wielded slot starts a new aim and scans the buffs again.
--
-- Each blessing's steps follow the game's formula, `floor(elapsed / interval)` capped at its
-- maximum, with `elapsed` the latest fixed-step time minus the later of the aim start and the last
-- shot. A shot therefore restarts every blessing, and READY waits until every one of them has
-- reached its maximum, so with two blessings it follows the slower one. Before READY the ring
-- fills with `elapsed` over the slowest blessing's time to its maximum; once READY, it stays full
-- until the next shot.
--
-- Alternate fire's start time and the last shot's time must be numbers before an aim starts or any
-- step is counted; another player's unit replicates neither. Without them nothing is shown and an
-- open aim ends.
--
-- With the `show_crit_marker` setting on and Surgical tracked, it also returns the 100% critical
-- chance marker (see `_crit_marker`); it changes neither the fill nor READY. An aimed shot fired
-- while a keyword guaranteed the critical strike marks that guarantee as spent until the keyword
-- has gone, which is also checked between aims while one is spent.
-- ?tab: player_extensions the local player's extensions, with `unit_data`, `buff` and `weapon`
-- ?tab: player the local player, for the base critical strike chance
-- treturn: bool whether the ring should be visible
-- treturn: number fill fraction from 0 to 1
-- treturn: bool whether every tracked blessing is at its maximum
-- treturn: ?number the 100% critical chance marker's share of the ring, or nil without one
AimTracker.refresh = function (player_extensions, player)
    local unit_data_extension = player_extensions and player_extensions.unit_data

    if unit_data_extension ~= state.unit_data_extension then
        _debug_finish("player unit changed")
        _reset_state()

        if unit_data_extension then
            _bind_unit(unit_data_extension)
        end
    end

    local alternate_fire_component = state.alternate_fire_component

    if not alternate_fire_component then
        return false, 0, false
    end

    if not alternate_fire_component.is_active then
        if state.active then
            _debug_finish("left ADS")
            _reset_session()
        end

        -- A spent guarantee is forgotten once its keyword has gone, also between aims; this costs
        -- two keyword reads per frame only while one is spent, about one ping after the shot.
        if state.crit_guarantee_spent then
            local buff_extension = player_extensions.buff

            if buff_extension and not buff_extension:has_keyword("guaranteed_critical_strike") and not buff_extension:has_keyword("guaranteed_ranged_critical_strike") then
                state.crit_guarantee_spent = false
            end
        end

        return false, 0, false
    end

    local start_t = alternate_fire_component.start_t
    local wielded_slot = state.inventory_component.wielded_slot

    if not state.active or start_t ~= state.start_t or wielded_slot ~= state.wielded_slot then
        local fire_last_t = state.action_shoot_component.fire_last_t

        -- Husks of other players do not replicate these times; without them no step can be counted.
        if type(start_t) ~= "number" or type(fire_last_t) ~= "number" then
            return _end_untimed_aim()
        end

        if state.active then
            _debug_finish(wielded_slot ~= state.wielded_slot and "weapon switched" or "ADS restarted")
            _reset_session()
        end

        _start_session(player_extensions.buff, start_t, fire_last_t, wielded_slot)
    end

    local count = state.effect_count

    if count == 0 then
        return false, 0, false
    end

    local fire_last_t = state.action_shoot_component.fire_last_t

    if type(fire_last_t) ~= "number" then
        return _end_untimed_aim()
    end

    local check_t = fire_last_t > start_t and fire_last_t or start_t

    if check_t ~= state.check_t then
        if mod._settings.debug_logging then
            mod:info(DEBUG_PREFIX .. "ADS shot after %.2fs, ready=%s: %s", state.elapsed, tostring(state.ready), _debug_effects())
        end

        state.check_t = check_t
        state.shots = state.shots + 1
        state.ready = false

        if state.crit_guaranteed then
            state.crit_guarantee_spent = true
        end
    end

    local latest_t = FixedFrame.get_latest_fixed_time()
    local elapsed = latest_t - check_t
    local maxed = true

    for i = 1, count do
        local effect = effects[i]
        local max_steps = effect.max_steps
        local steps = math_floor(elapsed / effect.duration)

        if steps >= max_steps then
            steps = max_steps
        else
            maxed = false

            if steps < 0 then
                steps = 0
            end
        end

        effect.steps = steps
    end

    state.elapsed = elapsed

    local fill = 1

    if not state.ready then
        if maxed then
            state.ready = true

            if mod._settings.debug_logging then
                mod:info(DEBUG_PREFIX .. "READY after %.2fs (ADS): %s", elapsed, _debug_effects())
            end
        else
            fill = elapsed / state.span

            if fill > NEARLY_FULL then
                fill = NEARLY_FULL
            elseif fill < 0 then
                fill = 0
            end
        end
    end

    state.fill = fill

    local crit_marker = nil

    if state.crit_index > 0 and mod._settings.show_crit_marker then
        crit_marker = _crit_marker(player_extensions, player, latest_t, elapsed)
    end

    return true, fill, state.ready, crit_marker
end

-- ----------------------------------------------------------------------------
-- Public API
-- ----------------------------------------------------------------------------

--- Returns whether an aim is being tracked, with or without blessings.
-- treturn: bool
AimTracker.is_tracking = function ()
    return state.active
end

--- Writes the game's own critical strike chance of an aimed shot next to the marker; debug output.
-- Called from `PerfectThrust.lua`'s hook after `ActionShoot.start`, which is where the game rolls
-- the critical strike of every aimed shot that is not automatic fire, against the buff stats of the
-- same fixed step. Only for the local player's unit while an aim with a resolved marker is tracked
-- on the same slot, and not while the game resimulates past fixed steps after a server correction.
-- It recomputes the steps at the roll from the components, where the shot's own time is not yet
-- written, reads the chance with `CriticalStrike.chance`, which only reads, and the keywords, and
-- logs them with the rounded chance the roll uses, its result and the marker's step. Nothing is
-- written to the game.
-- tab: action the `ActionShoot` that started
AimTracker.on_shoot_start = function (action)
    if not mod._settings.debug_logging or not state.active or not state.crit_ready or action._is_auto_fire_weapon then
        return
    end

    local unit_data_extension = action._unit_data_extension

    if unit_data_extension == nil or unit_data_extension ~= state.unit_data_extension or unit_data_extension.is_resimulating or action._wielded_slot ~= state.wielded_slot then
        return
    end

    local effect = effects[state.crit_index]
    local start_t = state.alternate_fire_component.start_t
    local fire_last_t = state.action_shoot_component.fire_last_t

    if type(start_t) ~= "number" or type(fire_last_t) ~= "number" then
        return
    end

    local steps = math_floor((FixedFrame.get_latest_fixed_time() - (fire_last_t > start_t and fire_last_t or start_t)) / effect.duration)

    if steps > effect.max_steps then
        steps = effect.max_steps
    elseif steps < 0 then
        steps = 0
    end

    local weapon_handling_template = action._weapon_extension:weapon_handling_template() or EMPTY_TABLE
    local chance = CriticalStrike.chance(action._player, weapon_handling_template, true, false, false)
    local buff_extension = action._buff_extension
    local keyword = buff_extension:has_keyword("prevent_critical_strike") and ", prevented by a keyword" or (buff_extension:has_keyword("guaranteed_critical_strike") or buff_extension:has_keyword("guaranteed_ranged_critical_strike")) and ", guaranteed by a keyword" or ""
    local required = state.crit_required

    mod:info(DEBUG_PREFIX .. "ADS crit roll (%s) at %d/%d steps: game chance %.4f, rounded %.2f%s, crit=%s; marker from %s (%s)", tostring(action._action_settings and action._action_settings.name), steps, effect.max_steps, chance, math_floor(chance * 100 + 0.5) / 100, keyword, tostring(action._critical_strike_component.is_active), required >= 0 and string_format("%d/%d", required, effect.max_steps) or "-", tostring(state.crit_reason))
end

--- Stops tracking and forgets the cached components; used on game state changes, when the mod is
-- enabled or disabled, when the `show_ads_blessings` setting is turned off and when the HUD
-- element is created in a HUD whose player is not the local player.
-- ?string: reason why an open aim ended, for the debug output; omitted, nothing is written
AimTracker.reset = function (reason)
    if reason then
        _debug_finish(reason)
    end

    _reset_state()
end

return AimTracker
