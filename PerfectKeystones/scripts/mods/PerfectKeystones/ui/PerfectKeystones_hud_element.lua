--- The HUD element that draws Perfect Keystones' rings around the crosshair.
-- Two concentric rings of square segments centred on the screen, like the game's crosshair and
-- Perfect Thrust's ring: the inner ring shows the main keystone, the thin outer ring Until Death,
-- Lone Wolf or Miraculous Resilience. Each frame it asks the tracker for the presentation state of
-- each ring and draws it; it contains no keystone mechanics.
--
-- Segments light clockwise from the top, so a full ring that empties loses its segments
-- counter-clockwise back toward 12 o'clock. Lit segments use the active colour, the cooldown
-- colour for a cooldown or recharge, or a mode's colour for a keystone with modes; the share of the
-- next expiring stack blends toward the expiring colour as its timer runs down, stacks with a
-- shared timer turn to the expiring colour segment by segment until the whole filled area has
-- turned as they expire, a stack still being restored or sweeping in is drawn in the cooldown
-- colour, a lingering mode's share is drawn in its own colour ahead of the current mode's, and an
-- active effect turns the expiring colour for the last part of its duration, or its resource, set
-- by the near-expiry threshold. Unlit segments use the unfilled colour. Each ring takes these
-- colours from its keystone's palette: the general colours, a keystone with modes its default mode
-- colours, or, while the ring's `Apply custom colors` setting is on, its own. Each ring pulses briefly
-- when the tracker reports a transition, and can show its stack count right of the rings and its
-- remaining seconds left of them, each label moved by its own offset settings. Both rings keep
-- their geometry when the other one hides, and follow the crosshair together.
--
-- With the `ring_style` setting on smooth, both rings are drawn as continuous bands instead, with
-- the same states, colours, sizes, pulses and labels: each band is triangles in exact colours,
-- split into a base, a highlight and an unfilled arc at the exact fractions rather than whole
-- segments, so shares are exact and a shared timer's colour sweeps back continuously; its inner and
-- outer edges are each softened by two half-pixel strips. The smooth style uses no drawing mask and
-- no package, so it does not interfere with Perfect Thrust's smooth ring or other HUD elements.
--
-- Segment colours, geometry and labels are only rewritten when the lit count, the highlight, the
-- colour step, the pulse, the shown value or the settings change; nothing is allocated per frame
-- except a label string when its shown value changes, and the engine's temporary vectors and
-- colours of a smooth band.
--
-- Loaded by DMF from the `register_hud_element` call in `PerfectKeystones.lua` and returned as the
-- `HudElementPerfectKeystones` class, with the crosshair's visibility groups and without the HUD
-- scale. Reads its settings from `mod._settings`, their defaults from `mod._ring_settings` and
-- `mod._registry` and the ring states from `mod._tracker`, and forwards the game's buff added and
-- removed events to the tracker while it exists.
-- classmod: HudElementPerfectKeystones
-- author: LucLeto
local mod = get_mod("PerfectKeystones")
local Crosshair = require("scripts/ui/utilities/crosshair")
local UIFontSettings = require("scripts/managers/ui/ui_font_settings")
local UIWidget = require("scripts/managers/ui/ui_widget")
local UIWorkspaceSettings = require("scripts/settings/ui/ui_workspace_settings")
local Tracker = mod._tracker
local RingSettings = mod._ring_settings
local Registry = mod._registry

local Color = Color
local Gui_triangle = Gui.triangle
local Script_new_array = Script.new_array
local Vector3 = Vector3
local math_ceil = math.ceil
local math_clamp = math.clamp
local math_cos = math.cos
local math_floor = math.floor
local math_huge = math.huge
local math_pi = math.pi
local math_sin = math.sin
local math_sqrt = math.sqrt
local string_format = string.format
local table_clone = table.clone
local type = type

-- ----------------------------------------------------------------------------
-- Constants
-- ----------------------------------------------------------------------------

--- Presentation state values, as `trackers/PerfectKeystones_kinds.lua` defines them.
local BASE_ACTIVE = "active"
local BASE_COOLDOWN = "cooldown"
local HIGHLIGHT_NONE = "none"
local HIGHLIGHT_SHARED = "shared"
local HIGHLIGHT_REFILL = "refill"
local HIGHLIGHT_MODE = "mode"

--- Mode index of each mode base, as the kinds' `BASE_MODES` define them.
local MODE_BASE_INDEX = {
    mode_1 = 1,
    mode_2 = 2,
    mode_3 = 3
}

--- Colour role of an own colour setting that replaces a mode colour, as the registry defines it;
-- the other roles (`active`, `expiring`, `cooldown`) are the names of the palette fields they set.
local COLOR_MODE = Registry.COLOR_MODE

--- Number of segments in each ring, the first one at the top and the rest clockwise.
-- Fixed so the widget passes can be built once; the angle of segment `i` is
-- `RING_START_DEG + (i - 1) * 360 / SEGMENT_COUNT` degrees, in screen space with y pointing down.
local SEGMENT_COUNT = 48
local RING_START_DEG = -90
local DEG_TO_RAD = math_pi / 180

--- Pulse length in seconds, and the extra segment size at its peak, as Perfect Thrust's READY pulse.
-- The segment size follows a half sine from 1 to `1 + PULSE_EXTRA_SCALE` and back.
local PULSE_DURATION = 0.25
local PULSE_EXTRA_SCALE = 0.6

--- Frame time passed to `Crosshair.position` on the first frame the rings follow the crosshair.
-- The crosshair eases toward its aim point by `min(35 * dt, 1)` per frame, so this lands on it at
-- once instead of sliding in from the screen centre.
local CROSSHAIR_SNAP_DT = 1

--- Steps of the blend from the active to the expiring colour; the colours are rewritten once per step.
local COLOR_STEPS = 32

--- Render cache step of a refill highlight, apart from every blend step. A mode highlight of mode
-- `k` uses `REFILL_STEP - k`, apart from both.
local REFILL_STEP = -1

--- Steps of a ring's fade out; the colours are rewritten once per step, and the last step is full
-- opacity.
local FADE_STEPS = 32

--- `ring_style` setting value of the smooth style.
local RING_STYLE_SMOOTH = "smooth"

--- One full turn in radians; smooth arcs run clockwise from the top.
local TAU = math_pi * 2

--- Each edge of a smooth band is softened by two strips `EDGE_STRIP` screen pixels wide: one
-- outside the edge at `EDGE_OUTSIDE_ALPHA` of the colour's alpha, one inside it at
-- `EDGE_INSIDE_ALPHA`. Measured in game: the HUD places triangle corners with sub-pixel precision
-- and blends in gamma space, so this halves the stair-stepping of plain triangles. A band thinner
-- than one pixel is drawn one pixel wide, at its width's share of the alpha.
local EDGE_STRIP = 0.5
local EDGE_OUTSIDE_ALPHA = 0.25
local EDGE_INSIDE_ALPHA = 0.75

--- Columns of a smooth ring's full circle, `ceil(pi * sqrt(5 * r))` for its widest outer radius r in
-- screen pixels, which keeps the polygon within about 0.1 px of the circle, between these limits.
local SMOOTH_MIN_STEPS = 16
local SMOOTH_MAX_STEPS = 128

--- Layers above the ring node: a smooth band, a pulsing smooth band (on top of the other ring where
-- extreme settings make them touch) and the labels, which segmented rings draw their squares below
-- too.
local SMOOTH_LAYER = 1
local SMOOTH_PULSE_LAYER = 2
local LABEL_LAYER = 3

--- Label box size, font size and distance from the outer ring's outer edge, at 1080p.
local LABEL_WIDTH = 80
local LABEL_HEIGHT = 20
local LABEL_FONT_SIZE = 16
local LABEL_MARGIN = 6

--- Value and style ids of the stack count and the remaining seconds label.
local STACK_LABEL_ID = "stack_label"
local TIME_LABEL_ID = "time_label"

--- Remaining seconds below which the time label shows tenths.
local LABEL_TENTHS_BELOW = 10

--- The game's events for a buff instance added to or removed from a player unit, fired by
-- `PlayerUnitBuffExtension`; also the names of the element's methods that forward them.
local BUFF_ADDED_EVENT = "event_player_buff_added"
local BUFF_REMOVED_EVENT = "event_player_buff_removed"

--- Default colours `{ a, r, g, b }`, the colour settings' defaults; used when a colour setting is
-- invalid, never written.
local ACTIVE_COLOR = RingSettings.default_value("active_color")
local UNFILLED_COLOR = RingSettings.default_value("unfilled_color")
local EXPIRING_COLOR = RingSettings.default_value("expiring_color")
local COOLDOWN_COLOR = RingSettings.default_value("cooldown_color")

--- Segment widget of each ring, inner first.
local SLOT_WIDGET_NAMES = {
    "inner_ring",
    "outer_ring"
}

--- Label widget of each ring, inner first; apart from the segments, so a smooth ring draws its
-- labels without its segment passes.
local SLOT_LABEL_WIDGET_NAMES = {
    "inner_labels",
    "outer_labels"
}

local SLOT_INNER = 1
local SLOT_OUTER = 2

--- Style id and unit circle position of each segment, precomputed so the per-frame loops build no strings.
local SEGMENT_STYLE_IDS = {}
local SEGMENT_COS = {}
local SEGMENT_SIN = {}

for i = 1, SEGMENT_COUNT do
    local angle_rad = (RING_START_DEG + (i - 1) * 360 / SEGMENT_COUNT) * DEG_TO_RAD

    SEGMENT_STYLE_IDS[i] = "seg_" .. i
    SEGMENT_COS[i] = math_cos(angle_rad)
    SEGMENT_SIN[i] = math_sin(angle_rad)
end

-- ----------------------------------------------------------------------------
-- Helpers and definitions
-- ----------------------------------------------------------------------------

--- Returns how many segments a fill fraction lights.
-- Any fill above zero lights at least one segment.
-- number: fill_fraction fill from 0 to 1
-- treturn: int lit segments from 0 to `SEGMENT_COUNT`
local function _lit_count(fill_fraction)
    if fill_fraction <= 0 then
        return 0
    end

    local lit = math_floor(fill_fraction * SEGMENT_COUNT + 0.5)

    if lit < 1 then
        lit = 1
    elseif lit > SEGMENT_COUNT then
        lit = SEGMENT_COUNT
    end

    return lit
end

--- Copies a colour setting into a colour array.
-- DMF stores a colour setting as `{ a, r, g, b }`, the layout of a widget style colour. Each
-- channel is clamped to 0-255 and rounded. Anything but a table with four number channels copies
-- the fallback colour instead. Only `color` is written.
-- tab: color `{ a, r, g, b }` array to fill
-- ?tab: argb colour setting value
-- tab: fallback `{ a, r, g, b }` colour copied when the setting is invalid
local function _copy_setting_color(color, argb, fallback)
    if type(argb) == "table" then
        local a, r, g, b = argb[1], argb[2], argb[3], argb[4]

        if type(a) == "number" and type(r) == "number" and type(g) == "number" and type(b) == "number" then
            color[1] = math_floor(math_clamp(a, 0, 255) + 0.5)
            color[2] = math_floor(math_clamp(r, 0, 255) + 0.5)
            color[3] = math_floor(math_clamp(g, 0, 255) + 0.5)
            color[4] = math_floor(math_clamp(b, 0, 255) + 0.5)

            return
        end
    end

    color[1] = fallback[1]
    color[2] = fallback[2]
    color[3] = fallback[3]
    color[4] = fallback[4]
end

--- Copies a colour array into another.
-- tab: target `{ a, r, g, b }` array to fill
-- tab: source `{ a, r, g, b }` colour
local function _set_color(target, source)
    target[1] = source[1]
    target[2] = source[2]
    target[3] = source[3]
    target[4] = source[4]
end

--- Copies a colour array into another with its alpha scaled by a fade step.
-- tab: target `{ a, r, g, b }` array to fill
-- tab: source `{ a, r, g, b }` colour
-- int: fade_step fade step from 0 to `FADE_STEPS`
local function _set_faded_color(target, source, fade_step)
    target[1] = math_floor(source[1] * fade_step / FADE_STEPS + 0.5)
    target[2] = source[2]
    target[3] = source[3]
    target[4] = source[4]
end

--- Returns a presentation state's fade step: `FADE_STEPS` at full opacity, fewer while it fades.
-- tab: ring_state presentation state
-- treturn: int fade step from 0 to `FADE_STEPS`
local function _fade_step(ring_state)
    local opacity = ring_state.opacity

    if not opacity or opacity >= 1 then
        return FADE_STEPS
    elseif opacity <= 0 then
        return 0
    end

    return math_floor(opacity * FADE_STEPS + 0.5)
end

--- Returns whether a value is a usable render scale, a finite number above zero.
-- param: value value to check
-- treturn: bool
local function _is_scale(value)
    return type(value) == "number" and value > 0 and value < math_huge
end

--- Returns a numeric setting, or its default when the setting is not a number.
-- tab: settings `mod._settings`
-- string: id setting id
-- treturn: number
local function _number_setting(settings, id)
    local value = settings[id]

    if type(value) ~= "number" then
        return RingSettings.default_value(id)
    end

    return value
end

--- Returns the colour of a presentation base in a ring's palette: the active colour, the cooldown
-- colour or a mode's colour.
-- tab: palette ring palette, see `_palette_of`
-- string: base presentation base
-- treturn: tab `{ a, r, g, b }` colour
local function _base_color(palette, base)
    if base == BASE_ACTIVE then
        return palette.active
    elseif base == BASE_COOLDOWN then
        return palette.cooldown
    end

    local mode_index = MODE_BASE_INDEX[base]

    return mode_index and palette.modes[mode_index] or palette.active
end

--- Returns the palette a presentation state is drawn with: its keystone's, or the general one for a
-- state without a keystone id.
-- tab: self the HUD element
-- tab: ring_state presentation state
-- treturn: tab ring palette: `active`, `expiring` and `cooldown` colours and `modes`, the mode colours
local function _palette_of(self, ring_state)
    local id = ring_state.id

    return id and self._palettes[id] or self._palette
end

--- Returns the text pass of one label.
-- The inner ring's labels sit just below the horizontal axis, the outer ring's just above it; the
-- stack count is left-aligned right of the rings, the remaining seconds right-aligned left of them.
-- `_apply_display_settings` sets the offsets.
-- int: slot `SLOT_INNER` or `SLOT_OUTER`
-- string: id value and style id of the label
-- string: text_alignment `left` for the stack count, `right` for the remaining seconds
-- treturn: tab text pass definition
local function _label_pass(slot, id, text_alignment)
    local label_style = table_clone(UIFontSettings.body_small)

    label_style.font_size = LABEL_FONT_SIZE
    label_style.drop_shadow = true
    label_style.horizontal_alignment = "left"
    label_style.vertical_alignment = "top"
    label_style.text_horizontal_alignment = text_alignment
    label_style.text_vertical_alignment = slot == SLOT_INNER and "top" or "bottom"
    label_style.offset = { 0, 0, LABEL_LAYER }
    label_style.size = { LABEL_WIDTH, LABEL_HEIGHT }
    label_style.text_color = { ACTIVE_COLOR[1], ACTIVE_COLOR[2], ACTIVE_COLOR[3], ACTIVE_COLOR[4] }

    return {
        pass_type = "text",
        value_id = id,
        style_id = id,
        value = "",
        style = label_style
    }
end

--- Builds the segment widget definition of one ring: a `rect` pass per segment. Segment offsets
-- are relative to the ring node, so the ring centre is the node position.
-- treturn: tab widget definition
local function _ring_definition()
    local passes = {}

    for i = 1, SEGMENT_COUNT do
        passes[i] = {
            pass_type = "rect",
            style_id = SEGMENT_STYLE_IDS[i],
            style = {
                offset = { 0, 0, 1 },
                size = { 3, 3 },
                color = { UNFILLED_COLOR[1], UNFILLED_COLOR[2], UNFILLED_COLOR[3], UNFILLED_COLOR[4] }
            }
        }
    end

    return UIWidget.create_definition(passes, "perfect_keystones_ring")
end

--- Builds the label widget definition of one ring: a text pass for each of its two labels, on the
-- ring node like the segments.
-- int: slot `SLOT_INNER` or `SLOT_OUTER`
-- treturn: tab widget definition
local function _labels_definition(slot)
    return UIWidget.create_definition({
        _label_pass(slot, STACK_LABEL_ID, "left"),
        _label_pass(slot, TIME_LABEL_ID, "right")
    }, "perfect_keystones_ring")
end

--- Builds the scenegraph and widget definitions.
-- One 0x0 node centred on the screen, like the crosshair's pivot, carries both rings; the offset
-- settings move it. A second 0x0 centred node is never moved: the pivot the crosshair position is
-- measured from, so it leaves out the offset settings.
-- treturn: tab definitions for `HudElementBase.init`
local function _build_definitions()
    return {
        scenegraph_definition = {
            screen = UIWorkspaceSettings.screen,
            perfect_keystones_ring = {
                parent = "screen",
                horizontal_alignment = "center",
                vertical_alignment = "center",
                size = { 0, 0 },
                position = { 0, 0, 10 }
            },
            perfect_keystones_pivot = {
                parent = "screen",
                horizontal_alignment = "center",
                vertical_alignment = "center",
                size = { 0, 0 },
                position = { 0, 0, 0 }
            }
        },
        widget_definitions = {
            [SLOT_WIDGET_NAMES[SLOT_INNER]] = _ring_definition(),
            [SLOT_WIDGET_NAMES[SLOT_OUTER]] = _ring_definition(),
            [SLOT_LABEL_WIDGET_NAMES[SLOT_INNER]] = _labels_definition(SLOT_INNER),
            [SLOT_LABEL_WIDGET_NAMES[SLOT_OUTER]] = _labels_definition(SLOT_OUTER)
        }
    }
end

--- Scenegraph and widget definitions shared by every instance of the element.
local Definitions = _build_definitions()

--- The HUD element class, derived from the game's `HudElementBase`.
local HudElementPerfectKeystones = class("HudElementPerfectKeystones", "HudElementBase")

-- ----------------------------------------------------------------------------
-- HudElementPerfectKeystones
-- ----------------------------------------------------------------------------

--- Initialises the element, both rings hidden, applies the current settings and registers for the
-- game's buff events, which keep the tracker's buff instances current without scanning.
-- tab: parent HUD that owns the element
-- int: draw_layer element draw layer
-- number: start_scale initial UI scale
HudElementPerfectKeystones.init = function (self, parent, draw_layer, start_scale)
    HudElementPerfectKeystones.super.init(self, parent, draw_layer, start_scale, Definitions)

    -- Keep charge/keystone state and ring animations frame-accurate when UIThrottle (https://www.nexusmods.com/warhammer40kdarktide/mods/1386) is installed.
    self._ui_throttle_exempt = true

    self._active_color = { 0, 0, 0, 0 }
    self._unfilled_color = { 0, 0, 0, 0 }
    self._expiring_color = { 0, 0, 0, 0 }
    self._cooldown_color = { 0, 0, 0, 0 }

    --- One palette per ring, by registry entry id, and the same palettes as a list: the colours the
    -- ring is drawn with, which `_apply_display_settings` points at the general colours, or at the
    -- ring's own colours (`own`, one array per colour setting) while its `Apply custom colors` is on.
    -- A mode entry's modes default to `default_modes`, its colour settings' defaults.
    self._palettes = {}
    self._palette_list = {}

    --- The palette of a state without a keystone id: the general colours, and the first mode entry's
    -- default mode colours.
    self._palette = {
        active = self._active_color,
        expiring = self._expiring_color,
        cooldown = self._cooldown_color,
        modes = {}
    }

    local entries = Registry.ENTRIES

    for i = 1, #entries do
        local own = Registry.own_colors(entries[i].id)

        if own then
            local colors = own.colors
            local own_arrays = Script_new_array(#colors)
            local modes = {}
            local default_modes = {}

            for j = 1, #colors do
                local color = colors[j]

                own_arrays[j] = { 0, 0, 0, 0 }

                if color.role == COLOR_MODE then
                    local default_value = color.default_value

                    default_modes[color.mode_index] = { default_value[1], default_value[2], default_value[3], default_value[4] }
                    modes[color.mode_index] = default_modes[color.mode_index]
                end
            end

            local palette = {
                setting_id = own.setting_id,
                colors = colors,
                own = own_arrays,
                default_modes = default_modes,
                active = self._active_color,
                expiring = self._expiring_color,
                cooldown = self._cooldown_color,
                modes = modes
            }

            self._palettes[entries[i].id] = palette
            self._palette_list[#self._palette_list + 1] = palette

            if #default_modes > 0 and #self._palette.modes == 0 then
                self._palette.modes = default_modes
            end
        end
    end

    self._near_threshold = 0
    self._following_crosshair = false
    self._crosshair_x = 0
    self._crosshair_y = 0
    self._crosshair_pivot = { 0, 0 }

    --- Resolution scale the segment geometry is snapped to whole screen pixels for.
    self._pixel_scale = _is_scale(start_scale) and start_scale or 1

    --- Whether the rings are drawn in the smooth style, from the `ring_style` setting.
    self._smooth = false

    local widgets_by_name = self._widgets_by_name

    --- The crosshair offset, one table shared by all four widgets, so they move together and the
    -- smooth rings are drawn where the segments would be.
    local ring_offset = widgets_by_name[SLOT_WIDGET_NAMES[SLOT_INNER]].offset

    self._ring_offset = ring_offset

    --- Per-ring display state: geometry, pulse, the blended highlight colour, the render and label
    -- caches, and the smooth band's arcs, colours and unit circle columns.
    self._slots = {}

    for slot = 1, #SLOT_WIDGET_NAMES do
        local widget = widgets_by_name[SLOT_WIDGET_NAMES[slot]]
        local label_widget = widgets_by_name[SLOT_LABEL_WIDGET_NAMES[slot]]

        widget.content.visible = false
        widget.offset = ring_offset
        label_widget.offset = ring_offset

        self._slots[slot] = {
            widget = widget,
            label_widget = label_widget,
            radius = 0,
            thickness = 0,
            shown = false,
            pulse_remaining = 0,
            blend_color = { 0, 0, 0, 0 },
            last_lit = nil,
            last_highlight_start = nil,
            last_base = nil,
            last_step = nil,
            last_near = nil,
            last_fade_step = nil,
            last_blend_step = nil,
            last_label_stacks = nil,
            last_label_key = nil,
            last_label_base = nil,
            last_label_fade_step = nil,
            last_palette = nil,
            last_label_palette = nil,
            last_blend_palette = nil,
            smooth_inner = 0,
            smooth_outer = 0,
            smooth_fill = 0,
            smooth_split = 0,
            smooth_base_color = self._active_color,
            smooth_highlight_color = self._active_color,
            smooth_fade_step = FADE_STEPS,
            smooth_steps = SMOOTH_MIN_STEPS,
            smooth_cos = Script_new_array(SMOOTH_MAX_STEPS),
            smooth_sin = Script_new_array(SMOOTH_MAX_STEPS)
        }
    end

    self:_apply_display_settings(mod._settings)

    local event_manager = Managers.event

    if event_manager then
        event_manager:register(self, BUFF_ADDED_EVENT, BUFF_ADDED_EVENT, BUFF_REMOVED_EVENT, BUFF_REMOVED_EVENT)

        self._registered_events = true

        Tracker.set_event_driven(true)
    end
end

--- Unregisters the buff events, so the tracker scans again should another element still poll it,
-- then destroys the element.
-- tab: ui_renderer active UI renderer
HudElementPerfectKeystones.destroy = function (self, ui_renderer)
    if self._registered_events then
        local event_manager = Managers.event

        if event_manager then
            event_manager:unregister(self, BUFF_ADDED_EVENT)
            event_manager:unregister(self, BUFF_REMOVED_EVENT)
        end

        self._registered_events = false

        Tracker.set_event_driven(false)
    end

    HudElementPerfectKeystones.super.destroy(self, ui_renderer)
end

--- Forwards the game's event for a new buff instance of any player unit to the tracker.
-- param: player player whose unit got the buff
-- tab: buff_instance the new buff instance
HudElementPerfectKeystones[BUFF_ADDED_EVENT] = function (self, player, buff_instance)
    Tracker.on_buff_added(buff_instance)
end

--- Forwards the game's event for a buff instance of any player unit that is about to be removed to
-- the tracker.
-- param: player player whose unit loses the buff
-- tab: buff_instance the removed buff instance
HudElementPerfectKeystones[BUFF_REMOVED_EVENT] = function (self, player, buff_instance)
    Tracker.on_buff_removed(buff_instance)
end

--- Forgets a ring's last drawn colours and labels, so the next refresh rewrites them.
-- tab: slot per-ring display state
local function _clear_render_cache(slot)
    slot.last_lit = nil
    slot.last_highlight_start = nil
    slot.last_base = nil
    slot.last_step = nil
    slot.last_near = nil
    slot.last_fade_step = nil
    slot.last_blend_step = nil
    slot.last_label_stacks = nil
    slot.last_label_key = nil
    slot.last_label_base = nil
    slot.last_label_fade_step = nil
    slot.last_palette = nil
    slot.last_label_palette = nil
    slot.last_blend_palette = nil
end

--- Updates both rings from the tracker once per frame.
-- Applies the settings after a change, or after the resolution scale changed, asks the tracker for
-- each ring's presentation state, hides a ring without one, starts a ring's pulse on a frame its
-- state reports a transition and the `pulse` setting is on, redraws what changed and advances the
-- pulses. Without the HUD scale, `render_settings.scale` is the resolution scale the rings are
-- drawn with.
-- number: dt frame delta time
-- number: t time
-- tab: ui_renderer active UI renderer
-- ?tab: render_settings render settings
-- param: input_service input service
HudElementPerfectKeystones.update = function (self, dt, t, ui_renderer, render_settings, input_service)
    HudElementPerfectKeystones.super.update(self, dt, t, ui_renderer, render_settings, input_service)

    local settings = mod._settings
    local pixel_scale = render_settings and render_settings.scale

    if _is_scale(pixel_scale) and pixel_scale ~= self._pixel_scale then
        self._pixel_scale = pixel_scale

        self:_apply_display_settings(settings)
    elseif mod._settings_version ~= self._applied_settings_version then
        self:_apply_display_settings(settings)
    end

    local parent = self._parent
    local inner_state, outer_state = Tracker.refresh(parent:player_extensions(), parent:player())
    local slots = self._slots

    self:_update_slot(slots[SLOT_INNER], inner_state, settings, dt)
    self:_update_slot(slots[SLOT_OUTER], outer_state, settings, dt)
end

--- Updates one ring from its presentation state.
-- tab: slot per-ring display state
-- ?tab: ring_state presentation state, nil when the ring is hidden
-- tab: settings `mod._settings`
-- number: dt frame delta time
HudElementPerfectKeystones._update_slot = function (self, slot, ring_state, settings, dt)
    if not ring_state then
        if slot.shown then
            self:_hide_slot(slot)
        end

        return
    end

    local widget = slot.widget

    if not slot.shown then
        slot.shown = true
        widget.content.visible = true
        widget.dirty = true
        slot.label_widget.dirty = true
    end

    if ring_state.pulse and settings.pulse then
        slot.pulse_remaining = PULSE_DURATION
    end

    self:_refresh_ring(slot, ring_state)
    self:_refresh_labels(slot, ring_state, settings)

    if slot.pulse_remaining > 0 then
        local remaining = slot.pulse_remaining - dt

        if remaining > 0 then
            slot.pulse_remaining = remaining

            self:_apply_geometry(slot, 1 + PULSE_EXTRA_SCALE * math_sin(math_pi * (1 - remaining / PULSE_DURATION)))
        else
            slot.pulse_remaining = 0

            self:_apply_geometry(slot, 1)
        end
    end
end

--- Moves the shown rings with the crosshair, then draws them in their style, and their labels.
-- While a ring is shown and the `follow_crosshair` setting is on, the widgets' shared offset is the
-- game's crosshair position, from `Crosshair.position` as the crosshair element uses it, on top of
-- the scenegraph position the offset settings set. On the first such frame it starts at the
-- crosshair's aim point. Otherwise the offset is back at zero. Done here rather than in `update`,
-- like the crosshair, so both read the same frame's camera. Only shown rings are drawn, so a hidden
-- ring costs nothing, and the label widgets only while a label setting is on.
-- number: dt frame delta time
-- number: t time
-- param: input_service input service
-- tab: ui_renderer active UI renderer
-- tab: render_settings render settings
HudElementPerfectKeystones._draw_widgets = function (self, dt, t, input_service, ui_renderer, render_settings)
    local slots = self._slots
    local inner_slot = slots[SLOT_INNER]
    local outer_slot = slots[SLOT_OUTER]
    local inner_shown = inner_slot.shown
    local outer_shown = outer_slot.shown
    local settings = mod._settings

    if (inner_shown or outer_shown) and settings.follow_crosshair then
        -- The unscaled world position is the node's own table; scaling it here allocates nothing.
        local world_position = self:scenegraph_world_position("perfect_keystones_pivot")
        local pivot = self._crosshair_pivot
        local scale = ui_renderer.scale

        pivot[1] = world_position[1] * scale
        pivot[2] = world_position[2] * scale

        local x, y = Crosshair.position(self._following_crosshair and dt or CROSSHAIR_SNAP_DT, t, self._parent, ui_renderer, self._crosshair_x, self._crosshair_y, pivot)

        self._following_crosshair = true
        self._crosshair_x = x
        self._crosshair_y = y

        self:_set_widget_offsets(x, y)
    elseif self._following_crosshair then
        self._following_crosshair = false
        self._crosshair_x = 0
        self._crosshair_y = 0

        self:_set_widget_offsets(0, 0)
    end

    if not inner_shown and not outer_shown then
        return
    end

    if self._smooth then
        -- One centre for both rings, the node position plus the crosshair offset, so they stay
        -- concentric; faded with the HUD like the widgets' passes.
        local position = self:scenegraph_world_position("perfect_keystones_ring")
        local offset = self._ring_offset
        local scale = ui_renderer.scale
        local x = (position[1] + offset[1]) * scale
        local y = (position[2] + offset[2]) * scale
        local layer = (render_settings.start_layer or 0) + position[3]
        local alpha_multiplier = (render_settings.alpha_multiplier or 1) * (ui_renderer.alpha_multiplier or 1)
        local intensity = (render_settings.color_intensity_multiplier or 1) * (ui_renderer.color_intensity_multiplier or 1)
        local gui = ui_renderer.gui

        if inner_shown then
            self:_draw_smooth_ring(inner_slot, gui, scale, x, y, layer, alpha_multiplier, intensity)
        end

        if outer_shown then
            self:_draw_smooth_ring(outer_slot, gui, scale, x, y, layer, alpha_multiplier, intensity)
        end
    else
        if inner_shown then
            UIWidget.draw(inner_slot.widget, ui_renderer)
        end

        if outer_shown then
            UIWidget.draw(outer_slot.widget, ui_renderer)
        end
    end

    if not settings.show_stack_label and not settings.show_time_label then
        return
    end

    if inner_shown then
        UIWidget.draw(inner_slot.label_widget, ui_renderer)
    end

    if outer_shown then
        UIWidget.draw(outer_slot.label_widget, ui_renderer)
    end
end

--- Sets the widgets' shared offset.
-- number: x horizontal offset
-- number: y vertical offset
HudElementPerfectKeystones._set_widget_offsets = function (self, x, y)
    local offset = self._ring_offset
    local slots = self._slots
    local inner_slot = slots[SLOT_INNER]
    local outer_slot = slots[SLOT_OUTER]

    offset[1] = x
    offset[2] = y
    inner_slot.widget.dirty = true
    inner_slot.label_widget.dirty = true
    outer_slot.widget.dirty = true
    outer_slot.label_widget.dirty = true
end

--- Colours a ring's segments for its presentation state, when anything drawn changed since the
-- last call.
-- Lit segments before the highlight use the base colour (the expiring colour in an active effect's
-- near-expiry part); unlit segments use the unfilled colour. The highlight depends on its mode: the
-- next expiring stack's share uses the active colour blended toward the expiring colour by the
-- state's elapsed timer fraction, in `COLOR_STEPS` steps; with a shared timer, the lit segments
-- turn to the expiring colour one after another, from the end of the filled area back toward 12
-- o'clock, so the share of turned segments is the elapsed fraction and the last one turns as the
-- stacks expire. More stacks light more segments, which then turn faster. A refill highlight draws
-- the lit segments from its start, a stack still being restored or sweeping in, in the cooldown
-- colour; a mode highlight draws them, the current mode behind a lingering one, in that mode's
-- colour. A smooth ring is refreshed by `_refresh_smooth_ring` instead.
-- tab: slot per-ring display state
-- tab: ring_state presentation state
HudElementPerfectKeystones._refresh_ring = function (self, slot, ring_state)
    if self._smooth then
        return self:_refresh_smooth_ring(slot, ring_state)
    end

    local lit = _lit_count(ring_state.fill)
    local base = ring_state.base
    local highlight = ring_state.highlight
    local highlight_start = lit + 1
    local step = 0
    local near = false
    local expiry = ring_state.expiry

    if highlight == HIGHLIGHT_REFILL and lit > 0 then
        highlight_start = _lit_count(ring_state.highlight_from) + 1
        step = REFILL_STEP
    elseif highlight == HIGHLIGHT_MODE and lit > 0 then
        local mode_index = MODE_BASE_INDEX[ring_state.highlight_base]

        if mode_index then
            highlight_start = _lit_count(ring_state.highlight_from) + 1
            step = REFILL_STEP - mode_index
        end
    elseif highlight ~= HIGHLIGHT_NONE and expiry and lit > 0 then
        local elapsed = math_clamp(expiry, 0, 1)

        if highlight == HIGHLIGHT_SHARED then
            highlight_start = lit + 1 - math_floor(elapsed * lit)
            step = COLOR_STEPS
        else
            step = math_floor(elapsed * COLOR_STEPS + 0.5)
            highlight_start = _lit_count(ring_state.highlight_from) + 1

            if highlight_start > lit then
                highlight_start = lit
            end
        end
    elseif ring_state.countdown and ring_state.fill < self._near_threshold then
        near = true
    end

    local fade_step = _fade_step(ring_state)
    local palette = _palette_of(self, ring_state)

    if lit == slot.last_lit and highlight_start == slot.last_highlight_start and base == slot.last_base and step == slot.last_step and near == slot.last_near and fade_step == slot.last_fade_step and palette == slot.last_palette then
        return
    end

    slot.last_lit = lit
    slot.last_highlight_start = highlight_start
    slot.last_base = base
    slot.last_step = step
    slot.last_near = near
    slot.last_fade_step = fade_step
    slot.last_palette = palette

    local base_color

    if near then
        base_color = palette.expiring
    else
        base_color = _base_color(palette, base)
    end

    local highlight_color = slot.blend_color

    if highlight_start <= lit then
        if step == REFILL_STEP then
            highlight_color = palette.cooldown
        elseif step < REFILL_STEP then
            highlight_color = palette.modes[REFILL_STEP - step] or palette.active
        else
            local active_color = palette.active
            local expiring_color = palette.expiring
            local blend = step / COLOR_STEPS

            for channel = 1, 4 do
                local from = active_color[channel]

                highlight_color[channel] = math_floor(from + (expiring_color[channel] - from) * blend + 0.5)
            end
        end
    end

    local unfilled_color = self._unfilled_color
    local widget = slot.widget
    local style = widget.style
    local faded = fade_step < FADE_STEPS

    for i = 1, SEGMENT_COUNT do
        local source

        if i > lit then
            source = unfilled_color
        elseif i >= highlight_start then
            source = highlight_color
        else
            source = base_color
        end

        if faded then
            _set_faded_color(style[SEGMENT_STYLE_IDS[i]].color, source, fade_step)
        else
            _set_color(style[SEGMENT_STYLE_IDS[i]].color, source)
        end
    end

    widget.dirty = true
end

--- Writes a ring's two labels, when a shown value changed since the last call.
-- With `show_stack_label` on, the stack label shows the held stacks of a state that has them; with
-- `show_time_label` on, the time label shows the seconds of the timer shown or behind the
-- highlight, with tenths below `LABEL_TENTHS_BELOW` seconds. Timed phases carry no stack count, so
-- a resource the ring hides is never shown either. Both labels take the ring's base colour, a
-- lingering mode's colour while its time is shown.
-- tab: slot per-ring display state
-- tab: ring_state presentation state
-- tab: settings `mod._settings`
HudElementPerfectKeystones._refresh_labels = function (self, slot, ring_state, settings)
    local stacks = settings.show_stack_label and ring_state.stacks or nil
    local remaining = settings.show_time_label and ring_state.remaining or nil
    local key

    if remaining then
        if remaining < LABEL_TENTHS_BELOW then
            key = math_floor(remaining * 10)
        else
            -- Whole seconds, kept apart from the tenths keys.
            key = -1 - math_floor(remaining)
        end
    end

    local base = ring_state.base
    local fade_step = _fade_step(ring_state)
    local palette = _palette_of(self, ring_state)

    if stacks == slot.last_label_stacks and key == slot.last_label_key and base == slot.last_label_base and fade_step == slot.last_label_fade_step and palette == slot.last_label_palette then
        return
    end

    slot.last_label_stacks = stacks
    slot.last_label_key = key
    slot.last_label_base = base
    slot.last_label_fade_step = fade_step
    slot.last_label_palette = palette

    local seconds_text = ""

    if key then
        seconds_text = key >= 0 and string_format("%.1f", key / 10) or string_format("%d", -1 - key)
    end

    local widget = slot.label_widget
    local content = widget.content
    local style = widget.style
    local color = _base_color(palette, base)

    content[STACK_LABEL_ID] = stacks and string_format("%d", stacks) or ""
    content[TIME_LABEL_ID] = seconds_text

    if fade_step < FADE_STEPS then
        _set_faded_color(style[STACK_LABEL_ID].text_color, color, fade_step)
        _set_faded_color(style[TIME_LABEL_ID].text_color, color, fade_step)
    else
        _set_color(style[STACK_LABEL_ID].text_color, color)
        _set_color(style[TIME_LABEL_ID].text_color, color)
    end

    widget.dirty = true
end

--- Positions and sizes every segment of a ring on its radius.
-- Each segment is a square of the ring's thickness, centred on the ring's radius. The renderer
-- multiplies sizes and offsets by the resolution scale, so a square of a fractional pixel size, or
-- at a fractional pixel distance from its neighbours, would cover a different number of pixels
-- from square to square. The size is therefore rounded to whole screen pixels, at least one, and
-- each square's offset from the ring centre to whole pixels too: every square then shares the
-- centre's sub-pixel position and covers exactly the same pixels. A smooth ring is sized by
-- `_apply_smooth_geometry` instead.
-- tab: slot per-ring display state
-- number: thickness_scale multiplier of the segment size, above 1 during a pulse
HudElementPerfectKeystones._apply_geometry = function (self, slot, thickness_scale)
    if self._smooth then
        return self:_apply_smooth_geometry(slot, thickness_scale)
    end

    local scale = self._pixel_scale
    local inverse_scale = 1 / scale
    local size_px = math_floor(slot.thickness * thickness_scale * scale + 0.5)

    if size_px < 1 then
        size_px = 1
    end

    local half_size_px = size_px * 0.5
    local radius_px = slot.radius * scale
    local segment_size = size_px * inverse_scale
    local widget = slot.widget
    local style = widget.style

    for i = 1, SEGMENT_COUNT do
        local seg_style = style[SEGMENT_STYLE_IDS[i]]
        local size = seg_style.size
        local offset = seg_style.offset

        size[1] = segment_size
        size[2] = segment_size
        offset[1] = math_floor(radius_px * SEGMENT_COS[i] - half_size_px + 0.5) * inverse_scale
        offset[2] = math_floor(radius_px * SEGMENT_SIN[i] - half_size_px + 0.5) * inverse_scale
    end

    widget.dirty = true
end

--- Hides a ring, ends its pulse and forgets what it drew.
-- tab: slot per-ring display state
HudElementPerfectKeystones._hide_slot = function (self, slot)
    slot.shown = false

    if slot.pulse_remaining > 0 then
        slot.pulse_remaining = 0

        self:_apply_geometry(slot, 1)
    end

    _clear_render_cache(slot)

    local widget = slot.widget
    local label_widget = slot.label_widget

    widget.content.visible = false
    widget.dirty = true
    label_widget.content[STACK_LABEL_ID] = ""
    label_widget.content[TIME_LABEL_ID] = ""
    label_widget.dirty = true
end

--- Applies the position, geometry, label, colour and threshold settings.
-- The inner ring takes the ring radius and thickness; the outer ring lies the outer ring gap
-- outside it, measured between the rings' edges, with its own thickness. The stack labels start
-- the same distance right of the outer ring's outer edge as the time labels end left of it, whether
-- or not that ring is shown, each moved by its label's offset settings; the inner ring's labels sit
-- below the horizontal axis and the outer ring's above it. The ring style applies to both rings.
-- Records the settings version, so `update` only calls it again after a change.
-- tab: settings `mod._settings`
HudElementPerfectKeystones._apply_display_settings = function (self, settings)
    self._applied_settings_version = mod._settings_version
    self._smooth = settings.ring_style == RING_STYLE_SMOOTH

    self:set_scenegraph_position("perfect_keystones_ring", _number_setting(settings, "offset_x"), _number_setting(settings, "offset_y"))

    local inner_radius = _number_setting(settings, "ring_radius")
    local inner_thickness = _number_setting(settings, "ring_thickness")
    local outer_thickness = _number_setting(settings, "outer_ring_thickness")
    local outer_radius = inner_radius + inner_thickness * 0.5 + _number_setting(settings, "outer_ring_gap") + outer_thickness * 0.5
    local label_x = outer_radius + outer_thickness * 0.5 + LABEL_MARGIN
    local slots = self._slots

    slots[SLOT_INNER].radius = inner_radius
    slots[SLOT_INNER].thickness = inner_thickness
    slots[SLOT_OUTER].radius = outer_radius
    slots[SLOT_OUTER].thickness = outer_thickness

    _copy_setting_color(self._active_color, settings.active_color, ACTIVE_COLOR)
    _copy_setting_color(self._unfilled_color, settings.unfilled_color, UNFILLED_COLOR)
    _copy_setting_color(self._expiring_color, settings.expiring_color, EXPIRING_COLOR)
    _copy_setting_color(self._cooldown_color, settings.cooldown_color, COOLDOWN_COLOR)

    local palette_list = self._palette_list

    for i = 1, #palette_list do
        local palette = palette_list[i]
        local modes = palette.modes
        local default_modes = palette.default_modes

        palette.active = self._active_color
        palette.expiring = self._expiring_color
        palette.cooldown = self._cooldown_color

        for mode_index = 1, #default_modes do
            modes[mode_index] = default_modes[mode_index]
        end

        if settings[palette.setting_id] == true then
            local colors = palette.colors
            local own = palette.own

            for j = 1, #colors do
                local definition = colors[j]
                local color = own[j]

                _copy_setting_color(color, settings[definition.id], definition.default_value)

                if definition.role == COLOR_MODE then
                    modes[definition.mode_index] = color
                else
                    palette[definition.role] = color
                end
            end
        end
    end

    self._near_threshold = math_clamp(_number_setting(settings, "near_expiry_threshold"), 0, 100) / 100

    local stack_x = label_x + _number_setting(settings, "stack_label_offset_x")
    local stack_y = _number_setting(settings, "stack_label_offset_y")
    local time_x = -label_x - LABEL_WIDTH + _number_setting(settings, "time_label_offset_x")
    local time_y = _number_setting(settings, "time_label_offset_y")

    for slot_index = 1, #slots do
        local slot = slots[slot_index]
        local label_widget = slot.label_widget
        local style = label_widget.style
        local stack_offset = style[STACK_LABEL_ID].offset
        local time_offset = style[TIME_LABEL_ID].offset
        local row_y = slot_index == SLOT_INNER and 1 or -1 - LABEL_HEIGHT

        stack_offset[1] = stack_x
        stack_offset[2] = row_y + stack_y
        time_offset[1] = time_x
        time_offset[2] = row_y + time_y
        label_widget.dirty = true
        slot.pulse_remaining = 0

        if self._smooth then
            self:_apply_smooth_settings(slot)
        end

        self:_apply_geometry(slot, 1)
        _clear_render_cache(slot)
    end
end

-- ----------------------------------------------------------------------------
-- Smooth style
-- ----------------------------------------------------------------------------

--- Precomputes a smooth ring's columns for its radius, thickness and the resolution scale.
-- The circle is split into `ceil(pi * sqrt(5 * r))` columns for the band's outer feather radius r
-- in screen pixels at the pulse peak, between `SMOOTH_MIN_STEPS` and `SMOOTH_MAX_STEPS`, with the
-- unit circle position of columns 1 to `steps - 1` precomputed clockwise from the top; `_draw_arc`
-- computes each arc's two ends exactly, the top as (0, 1). Called by `_apply_display_settings`,
-- also after a change of the resolution scale.
-- tab: slot per-ring display state
HudElementPerfectKeystones._apply_smooth_settings = function (self, slot)
    local reach = (slot.radius + slot.thickness * (1 + PULSE_EXTRA_SCALE) * 0.5) * self._pixel_scale + EDGE_STRIP
    local steps = math_ceil(math_pi * math_sqrt(5 * reach))

    if steps < SMOOTH_MIN_STEPS then
        steps = SMOOTH_MIN_STEPS
    elseif steps > SMOOTH_MAX_STEPS then
        steps = SMOOTH_MAX_STEPS
    end

    local cos_table = slot.smooth_cos
    local sin_table = slot.smooth_sin

    for i = 1, steps - 1 do
        local angle = TAU * i / steps

        cos_table[i] = math_cos(angle)
        sin_table[i] = math_sin(angle)
    end

    slot.smooth_steps = steps
end

--- Sizes a smooth ring's band for a pulse scale: the ring's thickness wide, centred on its radius.
-- The pulse only thickens the band; its arcs keep their ends.
-- tab: slot per-ring display state
-- number: thickness_scale multiplier of the band thickness, above 1 during a pulse
HudElementPerfectKeystones._apply_smooth_geometry = function (self, slot, thickness_scale)
    local half_band = slot.thickness * thickness_scale * 0.5
    local radius = slot.radius

    slot.smooth_inner = radius - half_band
    slot.smooth_outer = radius + half_band
end

--- Updates a smooth ring for its presentation state: the fill, where the highlight starts, the
-- base and highlight colours and the fade step.
-- The same branches as `_refresh_ring`, at exact fractions: the base arc runs from 12 o'clock to
-- the highlight's start, the highlight arc on to the fill, and the unfilled arc the rest of the
-- way round. With a shared timer, the highlight's start sweeps back from the end of the fill to
-- 12 o'clock as the elapsed fraction grows; the next expiring stack's share takes the active colour
-- blended toward the expiring colour in `COLOR_STEPS` steps, rewritten only when the step changes.
-- Without a highlight, its start is the fill, so only the base and unfilled arcs are drawn.
-- tab: slot per-ring display state
-- tab: ring_state presentation state
HudElementPerfectKeystones._refresh_smooth_ring = function (self, slot, ring_state)
    local fill = ring_state.fill

    if not (fill > 0) then
        fill = 0
    elseif fill > 1 then
        fill = 1
    end

    local highlight = ring_state.highlight
    local expiry = ring_state.expiry
    local split = fill
    local palette = _palette_of(self, ring_state)
    local base_color, highlight_color

    if highlight == HIGHLIGHT_REFILL and fill > 0 then
        split = math_clamp(ring_state.highlight_from, 0, fill)
        highlight_color = palette.cooldown
    elseif highlight == HIGHLIGHT_MODE and fill > 0 then
        local mode_index = MODE_BASE_INDEX[ring_state.highlight_base]

        if mode_index then
            split = math_clamp(ring_state.highlight_from, 0, fill)
            highlight_color = palette.modes[mode_index]
        end
    elseif highlight ~= HIGHLIGHT_NONE and expiry and fill > 0 then
        local elapsed = math_clamp(expiry, 0, 1)

        if highlight == HIGHLIGHT_SHARED then
            split = fill * (1 - elapsed)
            highlight_color = palette.expiring
        else
            local step = math_floor(elapsed * COLOR_STEPS + 0.5)

            highlight_color = slot.blend_color

            if step ~= slot.last_blend_step or palette ~= slot.last_blend_palette then
                local active_color = palette.active
                local expiring_color = palette.expiring
                local blend = step / COLOR_STEPS

                for channel = 1, 4 do
                    local from = active_color[channel]

                    highlight_color[channel] = math_floor(from + (expiring_color[channel] - from) * blend + 0.5)
                end

                slot.last_blend_step = step
                slot.last_blend_palette = palette
            end

            split = math_clamp(ring_state.highlight_from, 0, fill)
        end
    elseif ring_state.countdown and ring_state.fill < self._near_threshold then
        base_color = palette.expiring
    end

    base_color = base_color or _base_color(palette, ring_state.base)
    slot.smooth_fill = fill
    slot.smooth_split = split
    slot.smooth_base_color = base_color
    slot.smooth_highlight_color = highlight_color or base_color
    slot.smooth_fade_step = _fade_step(ring_state)
end

--- Draws one arc of a smooth band as triangles, clockwise from one fill fraction to a larger one.
-- The band has five strips: the core in the full colour and, at each edge, `EDGE_STRIP` px inside
-- at `EDGE_INSIDE_ALPHA` and outside at `EDGE_OUTSIDE_ALPHA` of its alpha; the core is left out
-- when the band is exactly one pixel wide. The first and last columns lie at the arc's exact ends,
-- the others at the ring's precomputed columns, so neighbouring arcs share their end columns and
-- leave no seam. Nothing is drawn in a fully transparent colour.
-- userdata: gui gui to draw in
-- tab: slot per-ring display state
-- number: x ring centre x in pixels
-- number: y ring centre y in pixels
-- number: inner band inner radius in pixels
-- number: outer band outer radius in pixels, at least one pixel outside `inner`
-- number: from start fraction from 0
-- number: to end fraction, above `from`, up to 1
-- int: layer draw layer
-- tab: color `{ a, r, g, b }` colour
-- number: alpha_scale multiplier of the colour's alpha
-- number: intensity multiplier of the colour's channels
local function _draw_arc(gui, slot, x, y, inner, outer, from, to, layer, color, alpha_scale, intensity)
    local alpha = color[1] * alpha_scale

    if alpha <= 0 then
        return
    end

    local red = color[2] * intensity
    local green = color[3] * intensity
    local blue = color[4] * intensity
    local solid = Color(alpha, red, green, blue)
    local inside = Color(alpha * EDGE_INSIDE_ALPHA, red, green, blue)
    local outside = Color(alpha * EDGE_OUTSIDE_ALPHA, red, green, blue)
    local r1 = inner - EDGE_STRIP
    local r3 = inner + EDGE_STRIP
    local r4 = outer - EDGE_STRIP
    local r6 = outer + EDGE_STRIP
    local core = r4 > r3
    local steps = slot.smooth_steps
    local cos_table = slot.smooth_cos
    local sin_table = slot.smooth_sin
    local angle = from * TAU
    local s = math_sin(angle)
    local c = math_cos(angle)
    local p1 = Vector3(x + r1 * s, 0, y - r1 * c)
    local p2 = Vector3(x + inner * s, 0, y - inner * c)
    local p3 = Vector3(x + r3 * s, 0, y - r3 * c)
    local p4 = Vector3(x + r4 * s, 0, y - r4 * c)
    local p5 = Vector3(x + outer * s, 0, y - outer * c)
    local p6 = Vector3(x + r6 * s, 0, y - r6 * c)
    local last = math_ceil(to * steps) - 1
    local end_s, end_c

    if to >= 1 then
        end_s = 0
        end_c = 1
    else
        angle = to * TAU
        end_s = math_sin(angle)
        end_c = math_cos(angle)
    end

    for i = math_floor(from * steps) + 1, last + 1 do
        if i > last then
            s = end_s
            c = end_c
        else
            s = sin_table[i]
            c = cos_table[i]
        end

        local q1 = Vector3(x + r1 * s, 0, y - r1 * c)
        local q2 = Vector3(x + inner * s, 0, y - inner * c)
        local q3 = Vector3(x + r3 * s, 0, y - r3 * c)
        local q4 = Vector3(x + r4 * s, 0, y - r4 * c)
        local q5 = Vector3(x + outer * s, 0, y - outer * c)
        local q6 = Vector3(x + r6 * s, 0, y - r6 * c)

        Gui_triangle(gui, p1, p2, q2, layer, outside)
        Gui_triangle(gui, p1, q2, q1, layer, outside)
        Gui_triangle(gui, p2, p3, q3, layer, inside)
        Gui_triangle(gui, p2, q3, q2, layer, inside)

        if core then
            Gui_triangle(gui, p3, p4, q4, layer, solid)
            Gui_triangle(gui, p3, q4, q3, layer, solid)
        end

        Gui_triangle(gui, p4, p5, q5, layer, inside)
        Gui_triangle(gui, p4, q5, q4, layer, inside)
        Gui_triangle(gui, p5, p6, q6, layer, outside)
        Gui_triangle(gui, p5, q6, q5, layer, outside)

        p1, p2, p3, p4, p5, p6 = q1, q2, q3, q4, q5, q6
    end
end

--- Draws a smooth ring: its base arc from 12 o'clock to the highlight's start, its highlight arc on
-- to the fill and its unfilled arc the rest of the way round, each only when it is not empty. A
-- pulsing ring is drawn one layer up, on top of the other ring where extreme settings make them
-- touch. The fade step scales every arc's alpha, like the segments'.
-- tab: slot per-ring display state
-- userdata: gui gui to draw in
-- number: scale UI scale
-- number: x ring centre x in pixels
-- number: y ring centre y in pixels
-- int: layer ring node's draw layer
-- number: alpha_multiplier the HUD's alpha multiplier
-- number: intensity the HUD's colour intensity multiplier
HudElementPerfectKeystones._draw_smooth_ring = function (self, slot, gui, scale, x, y, layer, alpha_multiplier, intensity)
    local alpha_scale = alpha_multiplier * slot.smooth_fade_step / FADE_STEPS

    if alpha_scale <= 0 then
        return
    end

    local inner = slot.smooth_inner * scale
    local outer = slot.smooth_outer * scale
    local width = outer - inner

    if width < 1 then
        local middle = (inner + outer) * 0.5

        inner = middle - 0.5
        outer = middle + 0.5
        alpha_scale = alpha_scale * width
    end

    layer = layer + (slot.pulse_remaining > 0 and SMOOTH_PULSE_LAYER or SMOOTH_LAYER)

    local fill = slot.smooth_fill
    local split = slot.smooth_split

    if split > 0 then
        _draw_arc(gui, slot, x, y, inner, outer, 0, split, layer, slot.smooth_base_color, alpha_scale, intensity)
    end

    if fill > split then
        _draw_arc(gui, slot, x, y, inner, outer, split, fill, layer, slot.smooth_highlight_color, alpha_scale, intensity)
    end

    if fill < 1 then
        return _draw_arc(gui, slot, x, y, inner, outer, fill, 1, layer, self._unfilled_color, alpha_scale, intensity)
    end
end

return HudElementPerfectKeystones
