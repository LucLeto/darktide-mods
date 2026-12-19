--- The HUD element that draws Perfect Thrust's charge ring around the crosshair.
-- A ring of square segments centred on the screen, like the game's crosshair. While a tracked
-- windup runs, it asks the tracker each frame what to show: segments light up clockwise from the
-- top while charging, the lit segments switch to the heavy attack available colour once a release
-- counts as a heavy attack while charge-dependent effects still build, the whole ring switches to
-- the READY colour at READY, each switch with an optional short pulse, and it hides as soon as the
-- tracker stops. After READY, while the tracker reports the auto-release marker, one segment of the
-- READY ring is drawn in the marker colour and at the marker size, twice the others by default,
-- moving clockwise from the top as the marker's progress advances towards the automatic release,
-- and each segment it leaves gets its READY colour and size back. Without a tracked windup and
-- with the `show_ads_blessings` setting on, it asks the
-- aim tracker instead, which fills the same ring while aiming blessings build and reports READY
-- once they are at their maximum. While aiming with Surgical and the `show_crit_marker` setting on,
-- the aim tracker also reports the 100% critical chance marker, drawn as one segment in its own
-- colour and at its own size, 1.5 times the others by default, where the fill reaches the earliest
-- step from which the aimed shot's critical strike is certain; it stays on the READY ring. Each of
-- the two rings has its own display mode, crosshair
-- following, size, position, READY pulse and colours (amber charging, lime heavy attack available,
-- green READY and the white auto-release marker of the melee ring and the cyan critical chance
-- marker of the aiming ring by default); the element applies
-- the settings of the ring it shows. It feeds the trackers only in a HUD whose player is the local
-- player: DMF also adds it to the spectator HUD of another player, where it clears both trackers
-- once when created and then stays hidden. Colours and geometry are only rewritten when the lit
-- count, the READY or heavy attack state, the pulse colour phase, a marker's segment, the shown
-- ring or the settings change; when only a marker moves, only the segment it leaves and the one
-- it reaches are rewritten. With its `follow_crosshair` setting on, the shown
-- ring moves with the game's crosshair as camera sway, weapon sway and recoil move it, on top of
-- its offset settings.
--
-- With a ring's `ring_style` setting on smooth, and once `PerfectThrust.lua` has loaded the
-- material, that ring is drawn smooth instead, with the same states, colours, sizes and pulses: the
-- filled arc, exactly as far as the fill reaches, is an anti-aliased band drawn through the GUI
-- mask in the fill colour, and the rest of the circle a band of triangles in the unfilled colour.
-- At READY the whole band is the READY colour, and the auto-release marker is a tick across it,
-- moving clockwise from the top at its exact progress. The critical chance marker is such a tick at
-- its exact share of the ring, before and after READY. Only the shown ring's style is drawn.
--
-- Loaded by DMF from the `register_hud_element` call in `PerfectThrust.lua` and returned as the
-- `HudElementPerfectThrust` class, with the crosshair's visibility groups and without the HUD
-- scale. Reads its settings from `mod._settings`, the setting ids of each ring from
-- `mod._ring_settings` and its state from `mod._tracker` and `mod._aim_tracker`.
-- classmod: HudElementPerfectThrust
-- author: LucLeto
local mod = get_mod("PerfectThrust")
local Crosshair = require("scripts/ui/utilities/crosshair")
local UIWidget = require("scripts/managers/ui/ui_widget")
local UIWorkspaceSettings = require("scripts/settings/ui/ui_workspace_settings")
local Tracker = mod._tracker
local AimTracker = mod._aim_tracker
local RingSettings = mod._ring_settings

local Color = Color
local Gui_triangle = Gui.triangle
local Vector3 = Vector3
local math_ceil = math.ceil
local math_clamp = math.clamp
local math_cos = math.cos
local math_floor = math.floor
local math_pi = math.pi
local math_sin = math.sin

-- ----------------------------------------------------------------------------
-- Constants
-- ----------------------------------------------------------------------------

--- `display_mode` setting value that shows the ring only at READY.
local DISPLAY_MODE_READY_ONLY = "ready_only"

--- Sources of the shown ring: a tracked melee windup, or an aim with aiming blessings.
local SOURCE_WINDUP = "windup"
local SOURCE_AIM = "aim"

--- Setting ids of each source's ring settings, by melee setting id.
local RING_KEYS = {
    [SOURCE_WINDUP] = RingSettings.keys(""),
    [SOURCE_AIM] = RingSettings.keys(RingSettings.ADS_PREFIX)
}

--- Number of segments in the ring, the first one at the top and the rest clockwise.
-- Fixed so the widget passes can be built once; the angle of segment `i` is
-- `RING_START_DEG + (i - 1) * 360 / SEGMENT_COUNT` degrees, in screen space with y pointing down.
local SEGMENT_COUNT = 48
local RING_START_DEG = -90
local DEG_TO_RAD = math_pi / 180

--- READY pulse length in seconds, and the extra segment size or smooth band thickness at its peak.
-- Both follow a half sine from 1 to `1 + PULSE_EXTRA_SCALE` and back; the smooth ring's mask quad
-- and fill glyph are sized for the peak.
local PULSE_DURATION = 0.25
local PULSE_EXTRA_SCALE = 0.6

--- Layers of the segments within the ring widget. The marker's larger square overlaps its
-- neighbours, so it is drawn one layer above them.
local SEGMENT_LAYER = 1
local MARKER_LAYER = 2

--- Frame time passed to `Crosshair.position` on the first frame a ring follows the crosshair.
-- The crosshair eases toward its aim point by `min(35 * dt, 1)` per frame, so this lands on it at
-- once instead of sliding in from the screen centre.
local CROSSHAIR_SNAP_DT = 1

--- Default segment colours `{ a, r, g, b }` of the unlit, charging, heavy attack available and
-- READY states, of the auto-release marker and of the critical chance marker, the colour settings'
-- defaults. Used when a colour setting is invalid, `SEG_READY_COLOR` also for the READY pulse
-- colour; never written.
local SEG_DIM_COLOR = RingSettings.default_value("unfilled_color")
local SEG_LIT_COLOR = RingSettings.default_value("charging_color")
local SEG_HEAVY_COLOR = RingSettings.default_value("heavy_available_color")
local SEG_READY_COLOR = RingSettings.default_value("ready_color")
local SEG_MARKER_COLOR = RingSettings.default_value("auto_release_marker_color")
local SEG_CRIT_MARKER_COLOR = RingSettings.default_value("crit_marker_color")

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

--- `ring_style` setting value of the smooth ring.
local RING_STYLE_SMOOTH = "smooth"

--- One full turn in radians; smooth ring angles run clockwise from the top.
local TAU = math_pi * 2

--- The smooth ring's filled arc is drawn through the GUI mask, in exact colours: the game's radial
-- bar material writes an anti-aliased arc into the mask, and one large square glyph of a masked
-- font in the fill colour shows only inside it. The material ties its own alpha to its red
-- channel, so it is drawn white and never shown directly. The UVs mirror it so that, with the arc
-- `{ 1, -1 }`, it fills clockwise from the top: the arc runs from 6 o'clock over [-1, 1] with its
-- seam at the top. Its band is centred on radius `R * size / 2` and `T * size` wide, for
-- `SizeThicknessOutline` `{ R, T, 0 }`, and its circle sits `SMOOTH_MASK_SHIFT * size` to the right
-- of the quad's centre with these UVs, measured in game; the quad is moved left to make up for it.
local SMOOTH_MASK_MATERIAL = "content/ui/materials/effects/forcesword_bar"
local SMOOTH_MASK_FILL_TEXTURE = "content/ui/textures/masks/square"
local SMOOTH_MASK_SHIFT = 0.0255

--- The fill glyph, U+25A0, and its masked font. Its ink is a square `SMOOTH_FILL_GLYPH_SIZE` font
-- sizes wide, centred horizontally and `SMOOTH_FILL_GLYPH_DROP` font sizes below the centre of its
-- text box, measured in game; the font's first glyph source in every language is the same.
local SMOOTH_FILL_GLYPH = "\226\150\160"
local SMOOTH_FILL_FONT = "proxima_nova_bold_masked"
local SMOOTH_FILL_GLYPH_SIZE = 0.571
local SMOOTH_FILL_GLYPH_DROP = 0.048

--- Margin in pixels at 1080p between the widest smooth band, at the READY pulse peak, and the
-- edges of the mask quad and the fill glyph.
local SMOOTH_EDGE_MARGIN = 2

--- The unfilled arc and the auto-release marker of the smooth ring are triangles in exact colours.
-- The unfilled arc's circle is split into one segment per `SMOOTH_SEGMENT_LENGTH` pixels of
-- circumference at 1080p, between the minimum and maximum segment count.
local SMOOTH_SEGMENT_LENGTH = 5
local SMOOTH_MIN_SEGMENTS = 16
local SMOOTH_MAX_SEGMENTS = 96

--- Layers of the smooth ring's parts above the ring node: the unfilled arc, the fill glyph and
-- the auto-release marker.
local SMOOTH_UNFILLED_LAYER = 1
local SMOOTH_FILL_LAYER = 2
local SMOOTH_MARKER_LAYER = 3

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

--- Returns the segment the auto-release marker is on.
-- Each of the `SEGMENT_COUNT` segments covers an equal share of the marker's progress, the first
-- one at the top, so the marker makes one clockwise turn by the predicted automatic release and
-- stays on the last segment from then until the ring hides.
-- ?number: progress marker progress from 0 to 1, or nil without a marker
-- treturn: int marker segment from 1 to `SEGMENT_COUNT`, or 0 without a marker
local function _marker_segment(progress)
    if not progress then
        return 0
    end

    local segment = math_floor(progress * SEGMENT_COUNT) + 1

    if segment > SEGMENT_COUNT then
        return SEGMENT_COUNT
    elseif segment < 1 then
        return 1
    end

    return segment
end

--- Returns the segment the 100% critical chance marker is drawn on.
-- The fill reads as having reached the marker when the segment before it lights, so the marker is
-- drawn on the first segment whose predecessor lights only once the fill has reached the marker's
-- share: `_lit_count` lights segment `i - 1` from a fill of `(i - 1.5) / SEGMENT_COUNT`, and the
-- first segment at any fill, so the marker is never drawn on the second. A marker at the start of
-- the ring, reached already, is drawn on the first segment; one so close to the end that no
-- segment can show it without being early is not drawn.
-- ?number: progress the marker's share of the ring from 0 to 1, or nil without a marker
-- treturn: int marker segment from 1 to `SEGMENT_COUNT`, or 0 without a drawn marker
local function _crit_segment(progress)
    if not progress then
        return 0
    elseif progress <= 0 then
        return 1
    end

    local segment = math_ceil(progress * SEGMENT_COUNT + 1.5)

    if segment > SEGMENT_COUNT then
        return 0
    elseif segment < 3 then
        return 3
    end

    return segment
end

--- Copies a colour into the style colour of one segment.
-- tab: style the ring widget's style table
-- int: i segment from 1 to `SEGMENT_COUNT`
-- tab: source `{ a, r, g, b }` colour to copy
local function _paint_segment(style, i, source)
    local color = style[SEGMENT_STYLE_IDS[i]].color

    color[1] = source[1]
    color[2] = source[2]
    color[3] = source[3]
    color[4] = source[4]
end

--- Sizes one segment as a square centred on its point of the ring, on the given layer.
-- tab: style the ring widget's style table
-- int: i segment from 1 to `SEGMENT_COUNT`
-- number: radius ring radius
-- number: segment_size side of the square
-- int: layer `SEGMENT_LAYER` or `MARKER_LAYER`
local function _size_segment(style, i, radius, segment_size, layer)
    local seg_style = style[SEGMENT_STYLE_IDS[i]]
    local size = seg_style.size
    local offset = seg_style.offset
    local half_size = segment_size * 0.5

    size[1] = segment_size
    size[2] = segment_size
    offset[1] = radius * SEGMENT_COS[i] - half_size
    offset[2] = radius * SEGMENT_SIN[i] - half_size
    offset[3] = layer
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

--- Builds the scenegraph and widget definitions.
-- One 0x0 node centred on the screen, like the crosshair's pivot, and three widgets on it: the
-- segmented ring, with a `rect` pass per segment, and the smooth ring's mask, which writes its
-- material into the GUI mask, and fill, one masked glyph. Pass offsets are relative to the node,
-- so the ring centre is the node position and the offset settings move it; the smooth passes are
-- sized and placed by `_apply_smooth_settings`. A second 0x0 centred node is never moved: the
-- pivot the crosshair position is measured from, so it leaves out the offset settings.
-- treturn: tab definitions for `HudElementBase.init`
local function _build_definitions()
    local passes = {}

    for i = 1, SEGMENT_COUNT do
        passes[i] = {
            pass_type = "rect",
            style_id = SEGMENT_STYLE_IDS[i],
            style = {
                offset = { 0, 0, SEGMENT_LAYER },
                size = { 3, 3 },
                color = { SEG_DIM_COLOR[1], SEG_DIM_COLOR[2], SEG_DIM_COLOR[3], SEG_DIM_COLOR[4] }
            }
        }
    end

    return {
        scenegraph_definition = {
            screen = UIWorkspaceSettings.screen,
            perfect_thrust_ring = {
                parent = "screen",
                horizontal_alignment = "center",
                vertical_alignment = "center",
                size = { 0, 0 },
                position = { 0, 0, 10 }
            },
            perfect_thrust_pivot = {
                parent = "screen",
                horizontal_alignment = "center",
                vertical_alignment = "center",
                size = { 0, 0 },
                position = { 0, 0, 0 }
            }
        },
        widget_definitions = {
            ring = UIWidget.create_definition(passes, "perfect_thrust_ring"),
            smooth_mask = UIWidget.create_definition({
                {
                    pass_type = "texture_uv",
                    value = SMOOTH_MASK_MATERIAL,
                    style_id = "mask",
                    style = {
                        offset = { 0, 0, 0 },
                        size = { 0, 0 },
                        uvs = { { 1, 0 }, { 0, 1 } },
                        color = { 255, 255, 255, 255 },
                        material_values = {
                            amount = 0,
                            arc_top_bottom = { 1, -1 },
                            SizeThicknessOutline = { 0, 0, 0 },
                            fillcolor = { 1, 1, 1, 1 },
                            fill_outline_opacity = { 1, 0 },
                            arcOutline = 0,
                            glow_on_off = 0,
                            lightning_opacity = 0,
                            fillTex = SMOOTH_MASK_FILL_TEXTURE
                        }
                    }
                }
            }, "perfect_thrust_ring", { mask = true }),
            smooth_fill = UIWidget.create_definition({
                {
                    pass_type = "text",
                    value = SMOOTH_FILL_GLYPH,
                    style_id = "fill",
                    style = {
                        font_type = SMOOTH_FILL_FONT,
                        font_size = 0,
                        text_horizontal_alignment = "center",
                        text_vertical_alignment = "center",
                        drop_shadow = false,
                        offset = { 0, 0, SMOOTH_FILL_LAYER },
                        size = { 0, 0 },
                        text_color = { 0, 0, 0, 0 }
                    }
                }
            }, "perfect_thrust_ring")
        }
    }
end

--- Scenegraph and widget definitions shared by every instance of the element.
local Definitions = _build_definitions()

--- The HUD element class, derived from the game's `HudElementBase`.
local HudElementPerfectThrust = class("HudElementPerfectThrust", "HudElementBase")

-- ----------------------------------------------------------------------------
-- HudElementPerfectThrust
-- ----------------------------------------------------------------------------

--- Initialises the element, hidden, and applies the current settings.
-- Records whether its HUD's player is the local player; if not, it ends any tracked windup or aim.
-- tab: parent HUD that owns the element
-- int: draw_layer element draw layer
-- number: start_scale initial UI scale
HudElementPerfectThrust.init = function (self, parent, draw_layer, start_scale)
    HudElementPerfectThrust.super.init(self, parent, draw_layer, start_scale, Definitions)

    -- Keep charge/keystone state and ring animations frame-accurate when UIThrottle (https://www.nexusmods.com/warhammer40kdarktide/mods/1386) is installed.
    self._ui_throttle_exempt = true

    -- DMF adds the element to every HUD, also the spectator HUD of another player. Only a HUD whose
    -- player is the local player feeds the trackers; a HUD keeps its player for life and every
    -- spectated player gets a new HUD, so this is decided once. Any other HUD ends what the
    -- trackers still hold from before the local player's death, once, and never shows the ring.
    local player_manager = Managers.player
    local local_player = player_manager and player_manager:local_player_safe(1)

    self._local_hud = local_player ~= nil and parent:player() == local_player

    if not self._local_hud then
        Tracker.reset("spectating")
        AimTracker.reset("spectating")
    end

    self._radius = 32
    self._thickness = 3
    self._marker_size_scale = 2
    self._crit_marker_size_scale = 1.5
    self._thickness_scale = 1
    self._sized_marker = 0
    self._sized_crit_marker = 0
    self._shown = false
    self._source = nil
    self._ready_seen = false
    self._heavy_seen = false
    self._pulse_remaining = 0
    self._dim_color = { 0, 0, 0, 0 }
    self._lit_color = { 0, 0, 0, 0 }
    self._heavy_color = { 0, 0, 0, 0 }
    self._ready_color = { 0, 0, 0, 0 }
    self._pulse_color = { 0, 0, 0, 0 }
    self._marker_color = { 0, 0, 0, 0 }
    self._crit_marker_color = { 0, 0, 0, 0 }
    self._following_crosshair = false
    self._crosshair_x = 0
    self._crosshair_y = 0
    self._crosshair_pivot = { 0, 0 }

    -- The smooth ring's widgets share the segmented ring's offset table, so following the
    -- crosshair moves whichever style is shown.
    local widgets_by_name = self._widgets_by_name
    local ring_offset = widgets_by_name.ring.offset

    widgets_by_name.smooth_mask.offset = ring_offset
    widgets_by_name.smooth_fill.offset = ring_offset

    self._smooth = false
    self._smooth_mask_style = widgets_by_name.smooth_mask.style.mask
    self._smooth_fill_style = widgets_by_name.smooth_fill.style.fill
    self._smooth_fill = 0
    self._smooth_marker = -1
    self._smooth_crit_marker = -1
    self._smooth_segments = SMOOTH_MIN_SEGMENTS
    self._smooth_cos = Script.new_array(SMOOTH_MAX_SEGMENTS)
    self._smooth_sin = Script.new_array(SMOOTH_MAX_SEGMENTS)
    self._smooth_mask_size = 1
    self._smooth_inner_radius = 0
    self._smooth_outer_radius = 0
    self._smooth_marker_half_length = 0
    self._smooth_crit_half_length = 0
    self._smooth_marker_half_width = 0

    self:_clear_render_cache()

    self._widgets_by_name.ring.content.visible = false

    self:_apply_display_settings(mod._settings, RING_KEYS[SOURCE_WINDUP])
end

--- Forgets the last drawn lit count or smooth fill, READY and heavy attack state, pulse colour
-- phase and marker segments, so the next refresh rewrites every segment colour or the smooth fill.
HudElementPerfectThrust._clear_render_cache = function (self)
    self._last_lit = nil
    self._last_fill = nil
    self._last_ready = nil
    self._last_heavy = nil
    self._last_pulse = nil
    self._last_marker = nil
    self._last_crit_marker = nil
end

--- Updates the ring from the tracker once per frame.
-- In a HUD whose player is not the local player (see `init`) it does nothing. A tracked windup
-- always takes the ring; without one, the aim tracker is refreshed while the
-- `show_ads_blessings` setting is on, which costs one component check while not aiming. With the
-- setting off and no windup this costs one check, as before. It hides the ring when there is
-- nothing to show (or, in that ring's `ready_only` mode, until READY), starts over as a new ring
-- when the other tracker takes it or a shot restarts the aiming blessings after READY, applies the
-- shown ring's settings when that ring or the settings changed, starts the pulse the first time
-- the heavy attack becomes available before READY and the first time READY is reached, and
-- advances it. The auto-release marker comes from the tracker each frame and runs on its own time,
-- so the pulse neither delays nor restarts it; the aim tracker never reports one. The aim tracker
-- reports the critical chance marker instead, with the local player for its base chance; the melee
-- tracker never does.
-- number: dt frame delta time
-- number: t time
-- tab: ui_renderer active UI renderer
-- ?tab: render_settings render settings
-- param: input_service input service
HudElementPerfectThrust.update = function (self, dt, t, ui_renderer, render_settings, input_service)
    HudElementPerfectThrust.super.update(self, dt, t, ui_renderer, render_settings, input_service)

    if not self._local_hud then
        return
    end

    local settings = mod._settings
    local source, visible, fill, ready, heavy_available, marker, crit_marker

    if Tracker.is_charging_heavy_attack() then
        source = SOURCE_WINDUP
        visible, fill, ready, heavy_available, marker = Tracker.refresh(settings.timing_mode)
    elseif settings.show_ads_blessings then
        local parent = self._parent

        source = SOURCE_AIM
        visible, fill, ready, crit_marker = AimTracker.refresh(parent:player_extensions(), parent:player())
        heavy_available = false
    else
        -- Aim tracking was turned off: drop an aim that is still open.
        if AimTracker.is_tracking() then
            AimTracker.reset()
        end

        if self._shown then
            self:_hide()
        end

        return
    end

    local keys = RING_KEYS[source]

    if visible and not ready and settings[keys.display_mode] == DISPLAY_MODE_READY_ONLY then
        visible = false
    end

    if not visible then
        if self._shown then
            self:_hide()
        end

        return
    end

    -- A melee windup during an aim, or a shot after READY, starts a new ring in the same frame, so
    -- no stale READY or pulse state carries over. A windup's READY never goes back.
    if self._shown and (source ~= self._source or source == SOURCE_AIM and self._ready_seen and not ready) then
        self:_hide()
    end

    if keys ~= self._applied_keys or mod._settings_version ~= self._applied_settings_version then
        self:_apply_display_settings(settings, keys)
    end

    local widget = self._widgets_by_name.ring

    if not self._shown then
        self._shown = true
        self._source = source
        widget.content.visible = true
        widget.dirty = true
    end

    if ready and not self._ready_seen then
        self._ready_seen = true
        self._heavy_seen = true

        if settings[keys.ready_pulse] then
            self._pulse_remaining = PULSE_DURATION
        end
    elseif heavy_available and not ready and not self._heavy_seen then
        self._heavy_seen = true

        if settings[keys.ready_pulse] then
            self._pulse_remaining = PULSE_DURATION
        end
    end

    self:_refresh_ring(fill, ready, heavy_available, marker, crit_marker)

    if self._pulse_remaining > 0 then
        local remaining = self._pulse_remaining - dt

        if remaining > 0 then
            self._pulse_remaining = remaining

            self:_apply_geometry(1 + PULSE_EXTRA_SCALE * math_sin(math_pi * (1 - remaining / PULSE_DURATION)))
        else
            self._pulse_remaining = 0

            self:_apply_geometry(1)

            -- Back to the READY colour on the frame the segments return to their normal size.
            self:_refresh_ring(fill, ready, heavy_available, marker, crit_marker)
        end
    end
end

--- Moves the shown ring with the crosshair, then draws the ring in its style.
-- While a ring is shown and its `follow_crosshair` setting is on, the ring widgets' shared offset
-- is the game's crosshair position, from `Crosshair.position` as the crosshair element uses it, on
-- top of the scenegraph position the offset settings set. On the first such frame it starts at the
-- crosshair's aim point; a switch to the other ring that follows too carries on smoothly, as both
-- follow the same crosshair. Otherwise the offset is back at zero, so a ring that does not follow
-- never inherits it. Done here rather than in `update`, like the crosshair, so both read the same
-- frame's camera. Only the shown ring's style is drawn, and nothing while no ring is shown.
-- number: dt frame delta time
-- number: t time
-- param: input_service input service
-- tab: ui_renderer active UI renderer
-- ?tab: render_settings render settings
HudElementPerfectThrust._draw_widgets = function (self, dt, t, input_service, ui_renderer, render_settings)
    local widget = self._widgets_by_name.ring

    if self._shown and mod._settings[RING_KEYS[self._source].follow_crosshair] then
        -- The unscaled world position is the node's own table; scaling it here allocates nothing.
        local world_position = self:scenegraph_world_position("perfect_thrust_pivot")
        local pivot = self._crosshair_pivot
        local scale = ui_renderer.scale

        pivot[1] = world_position[1] * scale
        pivot[2] = world_position[2] * scale

        local x, y = Crosshair.position(self._following_crosshair and dt or CROSSHAIR_SNAP_DT, t, self._parent, ui_renderer, self._crosshair_x, self._crosshair_y, pivot)
        local offset = widget.offset

        self._following_crosshair = true
        self._crosshair_x = x
        self._crosshair_y = y
        offset[1] = x
        offset[2] = y
        widget.dirty = true
    elseif self._following_crosshair then
        local offset = widget.offset

        self._following_crosshair = false
        self._crosshair_x = 0
        self._crosshair_y = 0
        offset[1] = 0
        offset[2] = 0
        widget.dirty = true
    end

    if not self._shown then
        return
    end

    if self._smooth then
        return self:_draw_smooth_ring(ui_renderer, render_settings)
    end

    return UIWidget.draw(widget, ui_renderer)
end

--- Colours the segments for a fill, READY and heavy attack state, pulse colour phase and marker
-- segments, when any of them changed since the last call.
-- At READY every segment is lit in the READY colour, or in the READY pulse colour while the
-- READY pulse runs, except the auto-release marker's segment, which has the marker colour and,
-- through `_resize_marker`, the marker size. Before READY the lit segments use the heavy attack
-- available colour once the heavy attack is available, and the charging colour before that. The
-- critical chance marker's segment (`_crit_segment`) has its own colour and, through
-- `_resize_crit_marker`, its own size, before and at READY; only the aiming ring has it, and only
-- the melee ring the auto-release marker. When only a marker moved, the segment it left gets its
-- colour back and the one it reached the marker colour; anything else rewrites every segment's
-- colour. A smooth ring is refreshed by `_refresh_smooth_ring` instead.
-- number: fill fill fraction from 0 to 1
-- bool: ready whether every tracked effect is at its maximum
-- ?bool: heavy_available whether the heavy attack is available while the effects still build
-- ?number: marker_progress auto-release marker progress from 0 to 1, or nil without a marker
-- ?number: crit_progress the critical chance marker's share of the ring, or nil without a marker
HudElementPerfectThrust._refresh_ring = function (self, fill, ready, heavy_available, marker_progress, crit_progress)
    if self._smooth then
        return self:_refresh_smooth_ring(fill, ready, heavy_available, marker_progress, crit_progress)
    end

    local lit = ready and SEGMENT_COUNT or _lit_count(fill)
    local pulse = ready and self._pulse_remaining > 0
    local heavy = not ready and heavy_available or false
    local marker = ready and _marker_segment(marker_progress) or 0
    local crit = _crit_segment(crit_progress)
    local last_marker = self._last_marker
    local last_crit = self._last_crit_marker
    local ring_unchanged = lit == self._last_lit and ready == self._last_ready and heavy == self._last_heavy and pulse == self._last_pulse

    if ring_unchanged and marker == last_marker and crit == last_crit then
        return
    end

    self._last_lit = lit
    self._last_ready = ready
    self._last_heavy = heavy
    self._last_pulse = pulse
    self._last_marker = marker
    self._last_crit_marker = crit

    local lit_color

    if ready then
        lit_color = pulse and self._pulse_color or self._ready_color
    elseif heavy then
        lit_color = self._heavy_color
    else
        lit_color = self._lit_color
    end

    local dim_color = self._dim_color
    local widget = self._widgets_by_name.ring
    local style = widget.style

    if ring_unchanged then
        -- Only a marker moved.
        if last_marker > 0 then
            _paint_segment(style, last_marker, last_marker <= lit and lit_color or dim_color)
        end

        if last_crit > 0 then
            _paint_segment(style, last_crit, last_crit <= lit and lit_color or dim_color)
        end
    else
        for i = 1, SEGMENT_COUNT do
            local color = style[SEGMENT_STYLE_IDS[i]].color
            local source = i <= lit and lit_color or dim_color

            color[1] = source[1]
            color[2] = source[2]
            color[3] = source[3]
            color[4] = source[4]
        end
    end

    if crit > 0 then
        _paint_segment(style, crit, self._crit_marker_color)
    end

    if marker > 0 then
        _paint_segment(style, marker, self._marker_color)
    end

    if marker ~= self._sized_marker then
        self:_resize_marker(marker)
    end

    if crit ~= self._sized_crit_marker then
        self:_resize_crit_marker(crit)
    end

    widget.dirty = true
end

--- Positions and sizes every segment on the ring.
-- Each segment is a square of the thickness setting, centred on the ring's radius; the
-- auto-release marker's segment is `auto_release_marker_size` times as large and the critical
-- chance marker's `crit_marker_size` times, on their own layer.
-- A smooth ring is sized by `_apply_smooth_geometry` instead.
-- number: thickness_scale multiplier of the segment size, above 1 during the READY pulse
HudElementPerfectThrust._apply_geometry = function (self, thickness_scale)
    if self._smooth then
        return self:_apply_smooth_geometry(thickness_scale)
    end

    local radius = self._radius
    local segment_size = self._thickness * thickness_scale
    local half_size = segment_size * 0.5
    local widget = self._widgets_by_name.ring
    local style = widget.style

    self._thickness_scale = thickness_scale

    for i = 1, SEGMENT_COUNT do
        local seg_style = style[SEGMENT_STYLE_IDS[i]]
        local size = seg_style.size
        local offset = seg_style.offset

        size[1] = segment_size
        size[2] = segment_size
        offset[1] = radius * SEGMENT_COS[i] - half_size
        offset[2] = radius * SEGMENT_SIN[i] - half_size
    end

    local marker = self._sized_marker

    if marker > 0 then
        _size_segment(style, marker, radius, segment_size * self._marker_size_scale, MARKER_LAYER)
    end

    local crit = self._sized_crit_marker

    if crit > 0 then
        _size_segment(style, crit, radius, segment_size * self._crit_marker_size_scale, MARKER_LAYER)
    end

    widget.dirty = true
end

--- Moves the auto-release marker's size to another segment.
-- The segment the marker left gets the normal size and layer back, and the new one the marker's
-- size and layer, at the current pulse scale. The caller marks the widget dirty. Only the
-- segmented ring has a sized marker segment: `_sized_marker` is above 0 only while it is shown.
-- int: marker marker segment from 1 to `SEGMENT_COUNT`, or 0 without a marker
HudElementPerfectThrust._resize_marker = function (self, marker)
    local previous = self._sized_marker
    local style = self._widgets_by_name.ring.style
    local radius = self._radius
    local segment_size = self._thickness * self._thickness_scale

    self._sized_marker = marker

    if previous > 0 then
        _size_segment(style, previous, radius, segment_size, SEGMENT_LAYER)
    end

    if marker > 0 then
        _size_segment(style, marker, radius, segment_size * self._marker_size_scale, MARKER_LAYER)
    end
end

--- Moves the critical chance marker's size to another segment, as `_resize_marker` does for the
-- auto-release marker: the segment it left gets the normal size and layer back, and the new one
-- `crit_marker_size` times the segment size on the marker layer, at the current pulse scale. The
-- caller marks the widget dirty; `_sized_crit_marker` is above 0 only while a segmented aiming ring
-- shows the marker.
-- int: crit marker segment from 1 to `SEGMENT_COUNT`, or 0 without a marker
HudElementPerfectThrust._resize_crit_marker = function (self, crit)
    local previous = self._sized_crit_marker
    local style = self._widgets_by_name.ring.style
    local radius = self._radius
    local segment_size = self._thickness * self._thickness_scale

    self._sized_crit_marker = crit

    if previous > 0 then
        _size_segment(style, previous, radius, segment_size, SEGMENT_LAYER)
    end

    if crit > 0 then
        _size_segment(style, crit, radius, segment_size * self._crit_marker_size_scale, MARKER_LAYER)
    end
end

-- ----------------------------------------------------------------------------
-- Smooth ring
-- ----------------------------------------------------------------------------

--- Sizes the smooth ring for the ring size and thickness settings.
-- The unfilled arc's circle gets one segment per `SMOOTH_SEGMENT_LENGTH` pixels of circumference,
-- with the unit circle position of each segment's end precomputed clockwise from the top. The
-- mask quad and the fill glyph are sized for the widest band, at the READY pulse peak, so a pulse
-- only changes the band's thickness. Called by `_apply_display_settings` before the geometry.
HudElementPerfectThrust._apply_smooth_settings = function (self)
    local radius = self._radius
    local segments = math_ceil(TAU * radius / SMOOTH_SEGMENT_LENGTH)

    if segments < SMOOTH_MIN_SEGMENTS then
        segments = SMOOTH_MIN_SEGMENTS
    elseif segments > SMOOTH_MAX_SEGMENTS then
        segments = SMOOTH_MAX_SEGMENTS
    end

    local cos_table = self._smooth_cos
    local sin_table = self._smooth_sin

    for i = 1, segments - 1 do
        local angle = TAU * i / segments

        cos_table[i] = math_cos(angle)
        sin_table[i] = math_sin(angle)
    end

    -- The last segment ends exactly at the top, where the arc starts.
    cos_table[segments] = 1
    sin_table[segments] = 0
    self._smooth_segments = segments

    local reach = radius + self._thickness * (1 + PULSE_EXTRA_SCALE) * 0.5 + SMOOTH_EDGE_MARGIN
    local mask_size = reach / (0.5 - SMOOTH_MASK_SHIFT)
    local mask_style = self._smooth_mask_style
    local mask_offset = mask_style.offset
    local mask_quad = mask_style.size

    self._smooth_mask_size = mask_size
    mask_quad[1] = mask_size
    mask_quad[2] = mask_size
    mask_offset[1] = -mask_size * (0.5 + SMOOTH_MASK_SHIFT)
    mask_offset[2] = -mask_size * 0.5
    mask_style.material_values.SizeThicknessOutline[1] = 2 * radius / mask_size

    -- The glyph's ink square reaches `reach` from the ring centre on every side.
    local font_size = reach / (SMOOTH_FILL_GLYPH_SIZE * 0.5)
    local box_size = font_size * 1.5
    local fill_style = self._smooth_fill_style
    local fill_offset = fill_style.offset
    local fill_box = fill_style.size

    fill_style.font_size = font_size
    fill_box[1] = box_size
    fill_box[2] = box_size
    fill_offset[1] = -box_size * 0.5
    fill_offset[2] = -box_size * 0.5 - font_size * SMOOTH_FILL_GLYPH_DROP
end

--- Sizes the smooth ring's band and markers for a pulse scale.
-- The band is the thickness setting wide, centred on the ring's radius, in the mask and in the
-- unfilled arc alike. Each marker is a tick across the ring, as wide as the band and
-- `auto_release_marker_size` or `crit_marker_size` times as long.
-- number: thickness_scale multiplier of the band thickness, above 1 during the READY pulse
HudElementPerfectThrust._apply_smooth_geometry = function (self, thickness_scale)
    local radius = self._radius
    local band = self._thickness * thickness_scale
    local half_band = band * 0.5

    self._thickness_scale = thickness_scale
    self._smooth_inner_radius = radius - half_band
    self._smooth_outer_radius = radius + half_band
    self._smooth_marker_half_length = half_band * self._marker_size_scale
    self._smooth_crit_half_length = half_band * self._crit_marker_size_scale
    self._smooth_marker_half_width = half_band
    self._smooth_mask_style.material_values.SizeThicknessOutline[2] = band / self._smooth_mask_size
end

--- Updates the smooth ring for a fill, READY and heavy attack state, pulse colour phase,
-- auto-release marker progress and critical chance marker share.
-- The fill is drawn at its exact fraction, all of it at READY; the fill glyph gets the READY
-- colour, the READY pulse colour while the READY pulse runs, the heavy attack available colour
-- once the heavy attack is available and the charging colour before that. The auto-release marker
-- is stored at its exact progress for `_draw_smooth_ring`, only at READY, and the critical chance
-- marker at its exact share, before and at READY. The mask's arc only changes with the fill and the
-- glyph's colour only with the state.
-- number: fill fill fraction from 0 to 1
-- bool: ready whether every tracked effect is at its maximum
-- ?bool: heavy_available whether the heavy attack is available while the effects still build
-- ?number: marker_progress auto-release marker progress from 0 to 1, or nil without a marker
-- ?number: crit_progress the critical chance marker's share of the ring, or nil without a marker
HudElementPerfectThrust._refresh_smooth_ring = function (self, fill, ready, heavy_available, marker_progress, crit_progress)
    if not crit_progress then
        self._smooth_crit_marker = -1
    elseif crit_progress > 1 then
        self._smooth_crit_marker = 1
    elseif crit_progress < 0 then
        self._smooth_crit_marker = 0
    else
        self._smooth_crit_marker = crit_progress
    end

    if ready then
        fill = 1

        if not marker_progress then
            self._smooth_marker = -1
        elseif marker_progress > 1 then
            self._smooth_marker = 1
        elseif marker_progress < 0 then
            self._smooth_marker = 0
        else
            self._smooth_marker = marker_progress
        end
    else
        self._smooth_marker = -1

        if fill < 0 then
            fill = 0
        elseif fill > 1 then
            fill = 1
        end
    end

    local pulse = ready and self._pulse_remaining > 0
    local heavy = not ready and heavy_available or false
    local state_unchanged = ready == self._last_ready and heavy == self._last_heavy and pulse == self._last_pulse

    if state_unchanged and fill == self._last_fill then
        return
    end

    self._last_fill = fill
    self._smooth_fill = fill
    self._smooth_mask_style.material_values.amount = fill

    if state_unchanged then
        return
    end

    self._last_ready = ready
    self._last_heavy = heavy
    self._last_pulse = pulse

    local source

    if ready then
        source = pulse and self._pulse_color or self._ready_color
    elseif heavy then
        source = self._heavy_color
    else
        source = self._lit_color
    end

    local text_color = self._smooth_fill_style.text_color

    text_color[1] = source[1]
    text_color[2] = source[2]
    text_color[3] = source[3]
    text_color[4] = source[4]
end

--- Draws the smooth ring at the ring node and the crosshair offset.
-- Above an empty fill, the mask widget writes the filled arc into the GUI mask and the fill glyph
-- shows through it in the fill colour. Below a full fill, the rest of the circle is drawn as
-- triangles in the unfilled colour; at READY with an auto-release marker, that marker's tick
-- instead, as it only exists at a full fill. The critical chance marker's tick is drawn on top,
-- before and at READY; only the aiming ring has it, and only the melee ring the auto-release
-- marker. Nothing is drawn in a fully transparent colour. The triangles are faded with the HUD like
-- the widgets' passes.
-- tab: ui_renderer active UI renderer
-- tab: render_settings render settings
HudElementPerfectThrust._draw_smooth_ring = function (self, ui_renderer, render_settings)
    local widgets_by_name = self._widgets_by_name
    local fill = self._smooth_fill

    if fill > 0 then
        UIWidget.draw(widgets_by_name.smooth_mask, ui_renderer)
        UIWidget.draw(widgets_by_name.smooth_fill, ui_renderer)
    end

    local unfilled = fill < 1
    local crit = self._smooth_crit_marker

    if not unfilled and self._smooth_marker < 0 and crit < 0 then
        return
    end

    local alpha_multiplier = (render_settings.alpha_multiplier or 1) * (ui_renderer.alpha_multiplier or 1)
    local color = unfilled and self._dim_color or self._marker_color
    local alpha = (unfilled or self._smooth_marker >= 0) and color[1] * alpha_multiplier or 0
    local crit_color = self._crit_marker_color
    local crit_alpha = crit >= 0 and crit_color[1] * alpha_multiplier or 0

    if alpha <= 0 and crit_alpha <= 0 then
        return
    end

    local scale = ui_renderer.scale
    local position = self:scenegraph_world_position("perfect_thrust_ring")
    local offset = widgets_by_name.ring.offset
    local x = (position[1] + offset[1]) * scale
    local y = (position[2] + offset[2]) * scale
    local layer = (render_settings.start_layer or 0) + position[3]
    local intensity = (render_settings.color_intensity_multiplier or 1) * (ui_renderer.color_intensity_multiplier or 1)
    local gui = ui_renderer.gui

    if alpha > 0 then
        if unfilled then
            self:_draw_smooth_unfilled(gui, scale, x, y, fill, layer + SMOOTH_UNFILLED_LAYER, Color(alpha, color[2] * intensity, color[3] * intensity, color[4] * intensity))
        else
            self:_draw_smooth_marker(gui, scale, x, y, self._smooth_marker, self._smooth_marker_half_length, layer + SMOOTH_MARKER_LAYER, Color(alpha, color[2] * intensity, color[3] * intensity, color[4] * intensity))
        end
    end

    if crit_alpha > 0 then
        return self:_draw_smooth_marker(gui, scale, x, y, crit, self._smooth_crit_half_length, layer + SMOOTH_MARKER_LAYER, Color(crit_alpha, crit_color[2] * intensity, crit_color[3] * intensity, crit_color[4] * intensity))
    end
end

--- Draws the smooth ring's unfilled arc as triangles, from a fill fraction clockwise to the top.
-- The first segment starts exactly at the fill's angle; the others end at the precomputed segment
-- ends, the last one exactly at the top.
-- userdata: gui gui to draw in
-- number: scale UI scale
-- number: x ring centre x in pixels
-- number: y ring centre y in pixels
-- number: from fill fraction from 0, below 1
-- int: layer draw layer
-- userdata: color unfilled colour
HudElementPerfectThrust._draw_smooth_unfilled = function (self, gui, scale, x, y, from, layer, color)
    local inner_radius = self._smooth_inner_radius * scale
    local outer_radius = self._smooth_outer_radius * scale
    local segments = self._smooth_segments
    local cos_table = self._smooth_cos
    local sin_table = self._smooth_sin
    local angle = from * TAU
    local s = math_sin(angle)
    local c = math_cos(angle)
    local inner = Vector3(x + inner_radius * s, 0, y - inner_radius * c)
    local outer = Vector3(x + outer_radius * s, 0, y - outer_radius * c)

    for i = math_floor(from * segments) + 1, segments do
        s = sin_table[i]
        c = cos_table[i]

        local next_inner = Vector3(x + inner_radius * s, 0, y - inner_radius * c)
        local next_outer = Vector3(x + outer_radius * s, 0, y - outer_radius * c)

        Gui_triangle(gui, inner, outer, next_outer, layer, color)
        Gui_triangle(gui, inner, next_outer, next_inner, layer, color)

        inner = next_inner
        outer = next_outer
    end
end

--- Draws one of the smooth ring's markers, the auto-release or the critical chance marker: a tick
-- across the ring at its progress, clockwise from the top, as two triangles.
-- userdata: gui gui to draw in
-- number: scale UI scale
-- number: x ring centre x in pixels
-- number: y ring centre y in pixels
-- number: progress marker progress from 0 to 1
-- number: marker_half_length half the tick's length across the ring at 1080p
-- int: layer draw layer
-- userdata: color marker colour
HudElementPerfectThrust._draw_smooth_marker = function (self, gui, scale, x, y, progress, marker_half_length, layer, color)
    local angle = progress * TAU
    local s = math_sin(angle)
    local c = math_cos(angle)
    local radius = self._radius * scale
    local half_length = marker_half_length * scale
    local half_width = self._smooth_marker_half_width * scale
    local center_x = x + radius * s
    local center_y = y - radius * c
    -- Half the tick along the radius, and half its width along the ring.
    local radial_x = s * half_length
    local radial_y = -c * half_length
    local along_x = c * half_width
    local along_y = s * half_width
    local inner_start = Vector3(center_x - radial_x - along_x, 0, center_y - radial_y - along_y)
    local outer_end = Vector3(center_x + radial_x + along_x, 0, center_y + radial_y + along_y)

    Gui_triangle(gui, inner_start, Vector3(center_x + radial_x - along_x, 0, center_y + radial_y - along_y), outer_end, layer, color)
    Gui_triangle(gui, inner_start, outer_end, Vector3(center_x - radial_x + along_x, 0, center_y - radial_y + along_y), layer, color)
end

--- Hides the ring, ends a running pulse and resets the per-windup or per-aim display state.
HudElementPerfectThrust._hide = function (self)
    self._shown = false
    self._source = nil
    self._ready_seen = false
    self._heavy_seen = false
    self._smooth_fill = 0
    self._smooth_marker = -1
    self._smooth_crit_marker = -1

    if self._sized_marker > 0 then
        self:_resize_marker(0)
    end

    if self._sized_crit_marker > 0 then
        self:_resize_crit_marker(0)
    end

    if self._pulse_remaining > 0 then
        self._pulse_remaining = 0

        self:_apply_geometry(1)
    end

    self:_clear_render_cache()

    local widget = self._widgets_by_name.ring

    widget.content.visible = false
    widget.dirty = true
end

--- Applies one ring's style, position, radius, thickness, marker size and colour settings.
-- Records the settings version and the ring it applied, so `update` only calls it again after a
-- change or when the other ring is shown. A ring set to the smooth style is drawn segmented until
-- `PerfectThrust.lua` reports the smooth ring's material loaded, which bumps the settings version.
-- Leaving the segmented style first gives the markers' segments their normal size back;
-- the widgets of the style left are no longer drawn, and the style entered is fully redrawn.
-- tab: settings `mod._settings`
-- tab: keys setting ids of the ring's settings, an entry of `RING_KEYS`
HudElementPerfectThrust._apply_display_settings = function (self, settings, keys)
    self._applied_settings_version = mod._settings_version
    self._applied_keys = keys

    local smooth = settings[keys.ring_style] == RING_STYLE_SMOOTH and mod._smooth_ring_ready == true

    if smooth ~= self._smooth then
        if self._sized_marker > 0 then
            self:_resize_marker(0)
        end

        if self._sized_crit_marker > 0 then
            self:_resize_crit_marker(0)
        end

        self._smooth = smooth
    end

    self:set_scenegraph_position("perfect_thrust_ring", settings[keys.offset_x] or 0, settings[keys.offset_y] or 0)

    self._radius = settings[keys.ring_radius] or RingSettings.default_value("ring_radius")
    self._thickness = settings[keys.ring_thickness] or RingSettings.default_value("ring_thickness")
    self._marker_size_scale = settings[keys.auto_release_marker_size] or RingSettings.default_value("auto_release_marker_size")
    self._crit_marker_size_scale = settings[keys.crit_marker_size] or RingSettings.default_value("crit_marker_size")
    self._pulse_remaining = 0

    _copy_setting_color(self._dim_color, settings[keys.unfilled_color], SEG_DIM_COLOR)
    _copy_setting_color(self._lit_color, settings[keys.charging_color], SEG_LIT_COLOR)
    _copy_setting_color(self._heavy_color, settings[keys.heavy_available_color], SEG_HEAVY_COLOR)
    _copy_setting_color(self._ready_color, settings[keys.ready_color], SEG_READY_COLOR)
    _copy_setting_color(self._pulse_color, settings[keys.ready_pulse_color], SEG_READY_COLOR)
    _copy_setting_color(self._marker_color, settings[keys.auto_release_marker_color], SEG_MARKER_COLOR)
    _copy_setting_color(self._crit_marker_color, settings[keys.crit_marker_color], SEG_CRIT_MARKER_COLOR)

    if smooth then
        self:_apply_smooth_settings()
    end

    self:_apply_geometry(1)
    self:_clear_render_cache()
end

return HudElementPerfectThrust
