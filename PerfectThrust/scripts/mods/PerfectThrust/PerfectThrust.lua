--- DMF entry script of Perfect Thrust; settings cache, windup hooks and HUD registration.
-- DMF runs this file as the `mod_script` named in `PerfectThrust.mod`; `PerfectThrust_data.lua`
-- and `PerfectThrust_localization.lua` are loaded by DMF from the same declaration.
--
-- Caches the settings in `mod._settings` and bumps `mod._settings_version` on every change, so
-- the HUD element re-applies them only when needed; the ring settings of the melee and the aiming
-- ring come from `PerfectThrust_ring_settings.lua`, stored as `mod._ring_settings`. On load it
-- first folds the removed opacity setting of earlier versions into the melee ring's colour
-- settings' alpha, once. Once either ring uses the smooth style, it holds the package of the smooth
-- ring's material for the rest of the session and sets `mod._smooth_ring_ready` when it has
-- loaded. Loads the tracker
-- (`PerfectThrust_tracker.lua`) as `mod._tracker` and feeds it from `hook_safe` hooks on the
-- melee windup actions, which only observe the game: no input, timing or buff is changed. Loads
-- the aim tracker (`PerfectThrust_aim_tracker.lua`) as `mod._aim_tracker`, which needs no hooks:
-- the HUD element polls it while aiming down sights. Only for debug output, and only once that is
-- turned on, it hooks the start of shoot actions with `hook_safe`, so the aim tracker can log the
-- game's own critical strike chance at each aimed shot. Registers the ring HUD element
-- (`ui/PerfectThrust_hud_element.lua`).
-- module: PerfectThrust
-- author: LucLeto
local mod = get_mod("PerfectThrust")

mod.version = mod.get_metadata and mod:get_metadata("version") or "unknown"

-- ----------------------------------------------------------------------------
-- Settings
-- ----------------------------------------------------------------------------

--- Ring setting definitions of the melee and the aiming ring, shared with the data file and the HUD element.
mod._ring_settings = mod:io_dofile("PerfectThrust/scripts/mods/PerfectThrust/PerfectThrust_ring_settings")

--- Cached setting values by setting id, initialised with the defaults from `PerfectThrust_data.lua`;
-- both rings' settings are added from `PerfectThrust_ring_settings.lua` below.
-- Colour settings hold DMF's `{ a, r, g, b }` tables; they are only read, never written.
local settings = {
    timing_mode = "predicted",
    show_heavy_threshold = true,
    show_auto_release_marker = true,
    show_ads_blessings = true,
    show_crit_marker = true,
    debug_logging = false
}

--- Every cached setting id, in the order `refresh_settings` reads them; the ring settings follow.
local SETTING_IDS = {
    "timing_mode",
    "show_heavy_threshold",
    "show_auto_release_marker",
    "show_ads_blessings",
    "show_crit_marker",
    "debug_logging"
}

mod._ring_settings.add_settings(settings, SETTING_IDS)

--- Lookup of `SETTING_IDS`, so unrelated setting changes are ignored.
local CACHED_SETTING_IDS = {}

for i = 1, #SETTING_IDS do
    CACHED_SETTING_IDS[SETTING_IDS[i]] = true
end

--- Shared settings cache, and a counter bumped on every change that the HUD element compares against.
mod._settings = settings
mod._settings_version = 0

--- The melee ring's colour setting ids, whose alpha took over from the removed `ring_opacity`
-- setting; the aiming ring's colours came later and never had it.
local COLOR_SETTING_IDS = {
    "unfilled_color",
    "charging_color",
    "heavy_available_color",
    "ready_color",
    "ready_pulse_color"
}

--- Folds the removed `ring_opacity` setting into the alpha of every colour setting, once.
-- Earlier versions multiplied each state's alpha by `ring_opacity`; the colour settings now hold
-- that alpha themselves. DMF stores the colour defaults, which carry the old state alphas, before
-- this script runs, so an updating player's ring keeps exactly its previous look. The old key is
-- deleted afterwards, so later starts do not migrate again; new installs never have it.
local function migrate_ring_opacity()
    local ring_opacity = mod:get("ring_opacity")

    if ring_opacity == nil then
        return
    end

    if type(ring_opacity) == "number" and ring_opacity ~= 100 then
        local opacity = ring_opacity / 100

        for i = 1, #COLOR_SETTING_IDS do
            local setting_id = COLOR_SETTING_IDS[i]
            local color = mod:get(setting_id)

            if type(color) ~= "table" or type(color[1]) ~= "number" then
                color = settings[setting_id]
            end

            mod:set(setting_id, { math.floor(color[1] * opacity), color[2], color[3], color[4] })
        end
    end

    mod:set("ring_opacity", nil)
end

-- ----------------------------------------------------------------------------
-- Smooth ring material
-- ----------------------------------------------------------------------------

--- `ring_style` setting value that draws a ring with the smooth style, and the aiming ring's id of
-- that setting.
local RING_STYLE_SMOOTH = "smooth"
local ADS_RING_STYLE_ID = mod._ring_settings.ADS_PREFIX .. "ring_style"

--- The smooth ring's material and the package that holds it and its fill texture. The game loads
-- that package only for its HUD in missions and the Psykhanium, so the mod holds its own reference
-- as soon as a ring uses the smooth style; for players who keep the segmented rings the mod never
-- loads it.
local SMOOTH_RING_PACKAGE = "packages/ui/hud/weapon_counter/weapon_counter"
local SMOOTH_RING_MATERIAL = "content/ui/materials/effects/forcesword_bar"

--- Package references held for the whole session. They sit in a persistent table, so a DMF hot
-- reload, which destroys and recreates the HUD element and with it the pass's material, neither
-- takes a second reference nor loses track of the first; the game releases it when it shuts down.
local held_packages = mod:persistent_table("held_packages")

--- The reference this script took itself, the only one whose load callback reaches this script's
-- `mod`; a reference still loading from before a DMF reload is replaced by one.
local own_load_id = nil

--- Whether the smooth ring's material is loaded; the HUD element draws a smooth ring only then and
-- a segmented one until then. `mod._smooth_ring_missing` is set instead if the material is gone.
mod._smooth_ring_ready = false
mod._smooth_ring_missing = false

--- Marks the smooth ring's material ready once its package has loaded, and bumps the settings
-- version so every HUD element applies its ring style again. Does nothing once ready; if a game
-- update moved the material out of the package, it warns once and the rings stay segmented.
local function on_smooth_ring_package_loaded()
    if mod._smooth_ring_ready or mod._smooth_ring_missing then
        return
    end

    if Application.can_get_resource("material", SMOOTH_RING_MATERIAL) then
        mod._smooth_ring_ready = true
        mod._settings_version = mod._settings_version + 1
    else
        mod._smooth_ring_missing = true

        mod:warning("Smooth ring material %s not found; the rings stay segmented.", SMOOTH_RING_MATERIAL)
    end
end

--- Holds the smooth ring's package once either ring uses the smooth style, or marks the material
-- ready if a reference held from before a DMF reload has already loaded it. A reference from
-- before a reload that is still loading would call back the previous script's `mod`, so it is
-- replaced by one of this script's own, taken before the old one is released.
local function request_smooth_ring_material()
    if settings.ring_style ~= RING_STYLE_SMOOTH and settings[ADS_RING_STYLE_ID] ~= RING_STYLE_SMOOTH then
        return
    end

    local load_id = held_packages[SMOOTH_RING_PACKAGE]
    local package_manager = Managers.package

    if load_id then
        if package_manager:has_loaded_id(load_id) then
            if not mod._smooth_ring_ready then
                on_smooth_ring_package_loaded()
            end
        elseif load_id ~= own_load_id then
            own_load_id = package_manager:load(SMOOTH_RING_PACKAGE, "PerfectThrust", on_smooth_ring_package_loaded)
            held_packages[SMOOTH_RING_PACKAGE] = own_load_id

            package_manager:release(load_id)
        end
    elseif Application.can_get_resource("package", SMOOTH_RING_PACKAGE) then
        own_load_id = package_manager:load(SMOOTH_RING_PACKAGE, "PerfectThrust", on_smooth_ring_package_loaded)
        held_packages[SMOOTH_RING_PACKAGE] = own_load_id
    end
end

-- ----------------------------------------------------------------------------
-- Debug hook
-- ----------------------------------------------------------------------------

--- Whether the shoot actions' start is hooked for the debug output. The hook is installed the first
-- time debug output is on and then stays, as DMF cannot remove a hook; until then, players who never
-- turn debug output on run the game's shots without it.
local shoot_debug_hooked = false

--- Hooks the start of shoot actions once debug output is on, so the aim tracker can log the game's
-- own critical strike chance at each aimed shot next to the 100% critical chance marker.
-- `ActionShoot.start` rolls that critical strike; the hit-scan and pellet shots of every weapon with
-- Surgical reach it through `super.start`. The handler only reads; it looks the aim tracker up on
-- each call, as this runs before the tracker is loaded.
local function install_debug_hook()
    if shoot_debug_hooked or not settings.debug_logging then
        return
    end

    shoot_debug_hooked = true

    mod:hook_safe(CLASS.ActionShoot, "start", function (self)
        mod._aim_tracker.on_shoot_start(self)
    end)
end

--- Reads every cached setting from DMF and bumps the settings version.
-- A setting DMF returns nil for keeps its current value. Then holds the smooth ring's package if a
-- ring now uses the smooth style, and hooks the shots for the debug output once it is on.
local function refresh_settings()
    for i = 1, #SETTING_IDS do
        local setting_id = SETTING_IDS[i]
        local value = mod:get(setting_id)

        if value ~= nil then
            settings[setting_id] = value
        end
    end

    mod._settings_version = mod._settings_version + 1

    request_smooth_ring_material()
    install_debug_hook()
end

migrate_ring_opacity()
refresh_settings()

--- DMF callback for a changed setting.
-- Updates the cached value of a known setting, bumps the settings version, holds the smooth
-- ring's package if a ring now uses the smooth style and hooks the shots once debug output is on; a
-- nil setting id refreshes every setting.
-- ?string: setting_id changed setting
mod.on_setting_changed = function (setting_id)
    if setting_id == nil then
        refresh_settings()

        return
    end

    if not CACHED_SETTING_IDS[setting_id] then
        return
    end

    local value = mod:get(setting_id)

    if value ~= nil then
        settings[setting_id] = value
    end

    mod._settings_version = mod._settings_version + 1

    request_smooth_ring_material()
    install_debug_hook()
end

-- ----------------------------------------------------------------------------
-- Windup hooks
-- ----------------------------------------------------------------------------

--- Charge state and effect detection, shared with the HUD element.
mod._tracker = mod:io_dofile("PerfectThrust/scripts/mods/PerfectThrust/PerfectThrust_tracker")

local Tracker = mod._tracker

--- Aim state and aiming blessing detection, polled by the HUD element.
mod._aim_tracker = mod:io_dofile("PerfectThrust/scripts/mods/PerfectThrust/PerfectThrust_aim_tracker")

local AimTracker = mod._aim_tracker

--- Forwards the start of a windup action to the tracker.
-- tab: self windup action instance
-- tab: action_settings action settings
-- number: t fixed-step time the action started at
local function on_windup_start(self, action_settings, t)
    Tracker.on_windup_start(self, t)
end

--- Forwards a fixed-step update of a windup action to the tracker.
-- tab: self windup action instance
-- number: dt fixed time step
-- number: t fixed-step time
-- number: time_in_action time since the action started
local function on_windup_fixed_update(self, dt, t, time_in_action)
    Tracker.on_windup_update(self, time_in_action)
end

--- Forwards a server correction that leaves a windup action running to the tracker.
-- The game calls it after a misprediction, instead of `start`, on the action that runs in the
-- server's state.
-- tab: self windup action instance
-- param: unit player unit
-- int: from_frame first fixed frame of the correction
-- int: to_frame fixed frame the resimulation runs to
-- string: correction_method `new_action`, `resimulate` or `leave_action`
local function on_windup_server_correction(self, unit, from_frame, to_frame, correction_method)
    Tracker.on_windup_correction(self, correction_method)
end

-- Melee windups: the charge before a light or heavy attack is released.
mod:hook_safe(CLASS.ActionWindup, "start", on_windup_start)
mod:hook_safe(CLASS.ActionWindup, "fixed_update", on_windup_fixed_update)
mod:hook_safe(CLASS.ActionWindup, "finish", function (self, reason, data, t, time_in_action)
    Tracker.on_windup_finish(self, reason, data, time_in_action)
end)
mod:hook_safe(CLASS.ActionWindup, "server_correction_occurred", on_windup_server_correction)

-- Shield block-windups: heavy attacks charged from a block. ActionBlockWindup inherits finish from
-- ActionBlock; instead of hooking that shared base method, its end is caught by the tracker's
-- per-frame weapon_action check.
mod:hook_safe(CLASS.ActionBlockWindup, "start", on_windup_start)
mod:hook_safe(CLASS.ActionBlockWindup, "fixed_update", on_windup_fixed_update)
mod:hook_safe(CLASS.ActionBlockWindup, "server_correction_occurred", on_windup_server_correction)

-- ----------------------------------------------------------------------------
-- DMF callbacks
-- ----------------------------------------------------------------------------

--- DMF callback for game state changes; entering or leaving gameplay stops any tracked windup or aim.
-- string: status `enter` or `exit`
-- string: state_name game state class name
mod.on_game_state_changed = function (status, state_name)
    if state_name == "StateGameplay" then
        Tracker.reset()
        AimTracker.reset()
    end
end

--- DMF callback run when the mod is enabled; re-reads the settings and starts from a clean state.
mod.on_enabled = function ()
    refresh_settings()

    Tracker.reset()
    AimTracker.reset()
end

--- DMF callback run when the mod is disabled; stops tracking, which hides the ring.
-- DMF disables the hooks of a disabled mod, so nothing starts tracking again until it is enabled;
-- the aim tracker is only polled by the HUD element, which DMF removes along with the mod.
mod.on_disabled = function ()
    Tracker.reset()
    AimTracker.reset()
end

-- ----------------------------------------------------------------------------
-- HUD element
-- ----------------------------------------------------------------------------

-- The ring HUD element, with the crosshair's visibility groups. Like the crosshair it ignores the
-- HUD scale option, so it always fits around the crosshair. DMF also adds it to the spectator HUD,
-- where these groups follow the spectated player; the element checks its HUD's player itself.
mod:register_hud_element({
    class_name = "HudElementPerfectThrust",
    filename = "PerfectThrust/scripts/mods/PerfectThrust/ui/PerfectThrust_hud_element",
    use_hud_scale = false,
    visibility_groups = {
        "alive",
        "player_in_danger_zone"
    }
})

return mod
