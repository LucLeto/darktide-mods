--- Keystone registry of Perfect Keystones; every tracked keystone as plain data.
-- Lists all 28 keystones of the eight archetypes as the talent trees of game version 1.14.0 define
-- them (nodes with `type = "keystone"`), plus the Sister Novitiate's Miraculous Resilience, a
-- regular talent tracked like Until Death: 27 entries that draw a ring and two Arbitrator companion
-- specialisations, Go Get 'Em! and Unleashed Brutality, that are recognised but deliberately draw
-- nothing (`kind = KIND_NONE`). Each entry names the buff templates it reads, how they are read and
-- where its ring is drawn; the game mechanics behind those readings live in
-- `trackers/PerfectKeystones_sources.lua` and `trackers/PerfectKeystones_kinds.lua`, and the HUD
-- element only ever sees the resulting presentation state.
--
-- Entry fields:
-- `id` setting id of the entry's enable checkbox and its localization id;
-- `archetype` archetype name, as `player:archetype_name()` returns it;
-- `talent` the keystone's talent id (documentation and debug output);
-- `kind` presentation kind, one of the `KIND_*` values;
-- `slot` `SLOT_INNER` for the main keystone, `SLOT_OUTER` for the thin outer ring;
-- `detect` buff templates of which any present means the keystone is selected: the controller or
-- passive buff the talent installs, so disabled talents and talent changes are followed as the game
-- applies them (documentation only for entries without a ring, which the tracker never watches);
-- `buffs` buff templates whose stacks are read, the first one present wins (stack kinds, and the
-- resource phase of a hybrid);
-- `by_slot` for a hybrid whose resource depends on the wielded slot: template by slot name;
-- `cap` where the effective maximum is read, one of the `CAP_*` values;
-- `cap_field` with `CAP_TEMPLATE_FIELD`: the field of the read buff's template that holds the
-- maximum;
-- `active` buff templates of a timed active phase (duration kind, and the active phase of a
-- hybrid), or of the active effect of an `active_resource` entry;
-- `proc_window` for a hybrid whose held stacks are all lost together when the read buff's proc
-- window ends, which every gain refreshes: the window's remaining time drives the shared expiry
-- highlight;
-- `modes` for a mode entry: buff templates that mark each mode while it is the current one, in the
-- game's mode order; `linger` the templates that mark a mode that was left while its effect
-- lingers, and `empower` the templates of each mode's empowered effect, both in the same order;
-- `linger_setting` with `linger`: path of the lingering time in the game's `TalentSettings`, as
-- the lingering templates have no duration of their own;
-- `act_modes` for a mode entry: the mode each ability type's Act enters, by ability type; an Act of
-- the current mode's type keeps the mode and restarts its empowered timer;
-- `empower_setting` with `empower`: path of the empowered time in the game's `TalentSettings`, as
-- the server keeps that timer to itself;
-- `fade_setting`, `flash_setting` ids of a mode entry's settings that fade the ring out after a
-- while and show it again on every Act;
-- `cooldown_setting`, `visibility_setting`, `gate_setting` ids of the entry's extra settings;
-- `ring_setting` for an outer ring entry: id of its setting that can move it to the inner ring,
-- swapping places with the main keystone;
-- `gate` condition the gate setting adds, one of the `GATE_*` values;
-- `settle` seconds a below-maximum deficit is held back after the stack buff first appears, as the
-- starting stacks reach a client over the network;
-- `hide_at_zero` for an entry with a visibility setting: hidden at zero in both modes, so `Always`
-- shows it from the first stack on and `Below maximum` between zero and the maximum;
-- `animate_gains` for a below-maximum entry: newly gained stacks sweep in, and on reaching the
-- maximum the full ring stays visible for a moment before it hides;
-- `restore_progress` for stacks the game restores on a timer, one of the `RESTORE_*` values: the
-- share of the next stack fills in the cooldown colour over the restore interval, rebuilt from
-- observed losses and gains, as the timer itself is not sent to clients;
-- `restore_setting` with `RESTORE_TALENT_SETTING`: path of the interval in the game's
-- `TalentSettings`;
-- `decay_style` `DECAY_STABLE` (stable fill, next stack changes colour) or `DECAY_PROGRESSIVE`
-- (next stack drains); every current stack-decay keystone has the confirmed stable style.
--
-- Every entry that draws a ring also gets an `Apply custom colors` checkbox, `<id>_custom_colors`,
-- with the ring's own colour settings under it (see `OWN_COLORS`), which the HUD element draws the
-- ring with while it is on.
--
-- Loaded through `mod:io_dofile` by `PerfectKeystones_data.lua`, which builds the archetype groups
-- from it, and by `PerfectKeystones.lua`, which caches its settings and stores it as
-- `mod._registry` for the tracker. It requires no game module, so the data file can load it too.
-- module: PerfectKeystones_registry
-- author: LucLeto
local pairs = pairs
local type = type

--- The registry module table.
local Registry = {}

-- ----------------------------------------------------------------------------
-- Constants
-- ----------------------------------------------------------------------------

--- Presentation kinds.
Registry.KIND_DURATION = "duration"
Registry.KIND_STACK_DECAY = "stack_decay"
Registry.KIND_STACK_SHARED = "stack_shared"
Registry.KIND_STACK_DISCRETE = "stack_discrete"
Registry.KIND_HYBRID = "hybrid"
Registry.KIND_PROC_COOLDOWN = "proc_cooldown"
Registry.KIND_REPLENISHMENT = "replenishment"
Registry.KIND_MODE = "mode"
Registry.KIND_ACTIVE_RESOURCE = "active_resource"
Registry.KIND_NONE = "none"

--- Ring slots: the main keystone inside, Until Death, Lone Wolf or Miraculous Resilience in the
-- thin outer ring.
Registry.SLOT_INNER = "inner"
Registry.SLOT_OUTER = "outer"

--- Sources of an effective stack maximum, read from the observed buff instance.
-- `CAP_MAX_STACKS` `buff:max_stacks()`, the template or override maximum plus extra stacks (only
-- for templates without a stack offset, which it would add);
-- `CAP_MAX_STACKS_CAP` `buff:max_stacks_cap()`, the cap plus extra cap, without the offset;
-- `CAP_TEMPLATE_DATA` `buff:template_data().max_stacks`, set by the buff's own `start_func`;
-- `CAP_CHILD_TEMPLATE` `max_stacks` of a parent buff's child template, without the baseline stack;
-- `CAP_TALENT_RESOURCE` the `talent_resource` component's `max_resource`;
-- `CAP_TEMPLATE_FIELD` the field of the buff's template named by the entry's `cap_field`, for a
-- buff that counts stacks held by another one.
Registry.CAP_MAX_STACKS = "max_stacks"
Registry.CAP_MAX_STACKS_CAP = "max_stacks_cap"
Registry.CAP_TEMPLATE_DATA = "template_data"
Registry.CAP_CHILD_TEMPLATE = "child_template"
Registry.CAP_TALENT_RESOURCE = "talent_resource"
Registry.CAP_TEMPLATE_FIELD = "template_field"

--- Gate conditions: the selected Blitz is wielded.
Registry.GATE_BLITZ_WIELDED = "blitz_wielded"

--- Values of the below-maximum visibility settings.
Registry.VISIBILITY_BELOW_MAX = "below_max"
Registry.VISIBILITY_ALWAYS = "always"

--- Stack decay styles.
Registry.DECAY_STABLE = "stable"
Registry.DECAY_PROGRESSIVE = "progressive"

--- Sources of a restore interval. `RESTORE_CHILD_TEMPLATE` the parent buff template's
-- `restore_child_duration`, whose restoration the game pauses while the player is knocked down;
-- `RESTORE_TALENT_SETTING` a value in the game's `TalentSettings`, named by `restore_setting`.
Registry.RESTORE_CHILD_TEMPLATE = "child_template"
Registry.RESTORE_TALENT_SETTING = "talent_setting"

local KIND_DURATION = Registry.KIND_DURATION
local KIND_STACK_DECAY = Registry.KIND_STACK_DECAY
local KIND_STACK_SHARED = Registry.KIND_STACK_SHARED
local KIND_STACK_DISCRETE = Registry.KIND_STACK_DISCRETE
local KIND_HYBRID = Registry.KIND_HYBRID
local KIND_PROC_COOLDOWN = Registry.KIND_PROC_COOLDOWN
local KIND_REPLENISHMENT = Registry.KIND_REPLENISHMENT
local KIND_MODE = Registry.KIND_MODE
local KIND_ACTIVE_RESOURCE = Registry.KIND_ACTIVE_RESOURCE
local KIND_NONE = Registry.KIND_NONE
local SLOT_INNER = Registry.SLOT_INNER
local SLOT_OUTER = Registry.SLOT_OUTER
local CAP_MAX_STACKS = Registry.CAP_MAX_STACKS
local CAP_MAX_STACKS_CAP = Registry.CAP_MAX_STACKS_CAP
local CAP_TEMPLATE_DATA = Registry.CAP_TEMPLATE_DATA
local CAP_CHILD_TEMPLATE = Registry.CAP_CHILD_TEMPLATE
local CAP_TALENT_RESOURCE = Registry.CAP_TALENT_RESOURCE
local CAP_TEMPLATE_FIELD = Registry.CAP_TEMPLATE_FIELD
local DECAY_STABLE = Registry.DECAY_STABLE

--- Settings group of each archetype, in menu order.
Registry.ARCHETYPES = {
    { name = "veteran", group = "veteran_group" },
    { name = "zealot", group = "zealot_group" },
    { name = "ogryn", group = "ogryn_group" },
    { name = "psyker", group = "psyker_group" },
    { name = "adamant", group = "adamant_group" },
    { name = "broker", group = "broker_group" },
    { name = "cryptic", group = "cryptic_group" },
    { name = "dauntless", group = "dauntless_group" }
}

--- Dropdown options of the ring position settings; the values are the slot names.
local RING_OPTIONS = {
    { text = "ring_outer", value = Registry.SLOT_OUTER },
    { text = "ring_inner", value = Registry.SLOT_INNER }
}

--- Dropdown options of the below-maximum visibility settings.
local VISIBILITY_OPTIONS = {
    { text = "visibility_below_max", value = Registry.VISIBILITY_BELOW_MAX },
    { text = "visibility_always", value = Registry.VISIBILITY_ALWAYS }
}

-- ----------------------------------------------------------------------------
-- Entries
-- ----------------------------------------------------------------------------

--- Every keystone, in menu order within its archetype. Within one slot, the first selected and
-- enabled entry owns the ring; the talent trees allow only one main keystone per character.
Registry.ENTRIES = {
    -- Veteran ----------------------------------------------------------------
    {
        -- Stacks decay one at a time on a renewable timer.
        id = "marksmans_focus",
        archetype = "veteran",
        talent = "veteran_snipers_focus",
        kind = KIND_STACK_DECAY,
        slot = SLOT_INNER,
        detect = { "veteran_snipers_focus" },
        buffs = { "veteran_snipers_focus_stat_buff", "veteran_snipers_focus_stat_buff_increased_stacks" },
        cap = CAP_MAX_STACKS,
        decay_style = DECAY_STABLE
    },
    {
        -- Held tagging resource in the talent_resource component; the cap is set by the controller.
        -- One stack is gained per stack time after the last change; shown below the maximum by
        -- default.
        id = "focus_target",
        archetype = "veteran",
        talent = "veteran_improved_tag",
        kind = KIND_STACK_DISCRETE,
        slot = SLOT_INNER,
        detect = { "veteran_improved_tag" },
        buffs = { "veteran_improved_tag" },
        cap = CAP_TEMPLATE_DATA,
        visibility_setting = "focus_target_visibility",
        settle = 0.5,
        animate_gains = true,
        restore_progress = Registry.RESTORE_TALENT_SETTING,
        restore_setting = { "veteran", "veteran_tag", "stack_time" }
    },
    {
        -- The active buff of the wielded weapon first, otherwise the resource for the next switch.
        id = "weapons_specialist",
        archetype = "veteran",
        talent = "veteran_weapon_switch_passive",
        kind = KIND_HYBRID,
        slot = SLOT_INNER,
        detect = { "veteran_weapon_switch_passive_buff" },
        active = { "veteran_weapon_switch_ranged_buff", "veteran_weapon_switch_melee_buff" },
        by_slot = {
            slot_primary = "veteran_weapon_switch_ranged_visual",
            slot_secondary = "veteran_weapon_switch_melee_visual"
        },
        cap = CAP_MAX_STACKS,
        visibility_setting = "weapons_specialist_visibility",
        hide_at_zero = true,
        animate_gains = true
    },
    -- Zealot -----------------------------------------------------------------
    {
        -- The rescue proc's protection, or the shorter one of the Zealous Pilgrim modifier, then the
        -- proc's cooldown; hidden while ready.
        id = "until_death",
        archetype = "zealot",
        talent = "zealot_resist_death",
        kind = KIND_PROC_COOLDOWN,
        slot = SLOT_OUTER,
        detect = { "zealot_resist_death" },
        buffs = { "zealot_resist_death" },
        active = { "zealot_resist_death_temp" },
        cooldown_setting = "until_death_show_cooldown",
        ring_setting = "until_death_ring"
    },
    {
        -- The personal buff at full Fury first, otherwise the held Fury.
        id = "blazing_piety",
        archetype = "zealot",
        talent = "zealot_fanatic_rage",
        kind = KIND_HYBRID,
        slot = SLOT_INNER,
        detect = { "zealot_fanatic_rage" },
        active = { "zealot_fanatic_rage_buff" },
        buffs = { "zealot_fanatic_rage" },
        cap = CAP_TALENT_RESOURCE
    },
    {
        -- Stacks derived from missing health segments, against the keystone's strength cap.
        id = "martyrdom",
        archetype = "zealot",
        talent = "zealot_martyrdom",
        kind = KIND_STACK_DISCRETE,
        slot = SLOT_INNER,
        detect = { "zealot_martyrdom_base" },
        buffs = { "zealot_martyrdom_base" },
        cap = CAP_TEMPLATE_DATA,
        visibility_setting = "martyrdom_visibility",
        hide_at_zero = true,
        animate_gains = true
    },
    {
        -- The active buff first, otherwise the held Momentum (child stacks without the baseline).
        id = "inexorable_judgement",
        archetype = "zealot",
        talent = "zealot_quickness_passive",
        kind = KIND_HYBRID,
        slot = SLOT_INNER,
        detect = { "zealot_quickness_passive" },
        active = { "zealot_quickness_active", "zealot_quickness_active_increased_duration" },
        buffs = { "zealot_quickness_passive" },
        cap = CAP_CHILD_TEMPLATE
    },
    -- Ogryn ------------------------------------------------------------------
    {
        -- All stacks share one refreshable timer.
        id = "heavy_hitter",
        archetype = "ogryn",
        talent = "ogryn_passive_heavy_hitter",
        kind = KIND_STACK_SHARED,
        slot = SLOT_INNER,
        detect = { "ogryn_passive_heavy_hitter" },
        buffs = { "ogryn_heavy_hitter_damage_effect" },
        cap = CAP_MAX_STACKS
    },
    {
        -- All stacks share one refreshable timer.
        id = "burst_limiter_override",
        archetype = "ogryn",
        talent = "ogryn_leadbelcher_no_ammo_chance",
        kind = KIND_STACK_SHARED,
        slot = SLOT_INNER,
        detect = { "ogryn_blo_new_passive" },
        buffs = { "ogryn_blo_stacking_buff" },
        cap = CAP_MAX_STACKS
    },
    {
        -- Strength stacks (child stacks without the baseline); shown below the maximum by default.
        -- One stack is restored per restore interval after the last loss and the last gain.
        id = "feel_no_pain",
        archetype = "ogryn",
        talent = "ogryn_carapace_armor",
        kind = KIND_STACK_DISCRETE,
        slot = SLOT_INNER,
        detect = { "ogryn_carapace_armor_parent" },
        buffs = { "ogryn_carapace_armor_parent" },
        cap = CAP_CHILD_TEMPLATE,
        visibility_setting = "feel_no_pain_visibility",
        settle = 0.5,
        animate_gains = true,
        restore_progress = Registry.RESTORE_CHILD_TEMPLATE
    },
    -- Psyker -----------------------------------------------------------------
    {
        -- Warp Charges decay one at a time on a renewable timer.
        id = "warp_siphon",
        archetype = "psyker",
        talent = "psyker_passive_souls_from_elite_kills",
        kind = KIND_STACK_DECAY,
        slot = SLOT_INNER,
        detect = { "psyker_passive_souls_from_elite_kills" },
        buffs = { "psyker_souls", "psyker_souls_increased_max_stacks" },
        cap = CAP_MAX_STACKS,
        decay_style = DECAY_STABLE
    },
    {
        -- Stacks decay one at a time on a renewable timer; the variant sets cap and duration.
        id = "disrupt_destiny",
        archetype = "psyker",
        talent = "psyker_new_mark_passive",
        kind = KIND_STACK_DECAY,
        slot = SLOT_INNER,
        detect = { "psyker_marked_enemies_passive" },
        buffs = {
            "psyker_marked_enemies_passive_bonus_stacking",
            "psyker_marked_enemies_passive_bonus_stacking_increased_stacks",
            "psyker_marked_enemies_passive_bonus_stacking_increased_duration"
        },
        cap = CAP_MAX_STACKS,
        decay_style = DECAY_STABLE
    },
    {
        -- Stored charges; the capacity is set by the visual buff, overflow stacks are excluded.
        id = "empowered_psionics",
        archetype = "psyker",
        talent = "psyker_empowered_ability",
        kind = KIND_STACK_DISCRETE,
        slot = SLOT_INNER,
        detect = { "psyker_empowered_grenades_passive", "psyker_empowered_grenades_passive_improved" },
        buffs = { "psyker_empowered_grenades_passive_visual_buff", "psyker_empowered_grenades_passive_visual_buff_increased" },
        cap = CAP_TEMPLATE_DATA,
        gate = Registry.GATE_BLITZ_WIELDED,
        gate_setting = "empowered_psionics_blitz_only"
    },
    -- Arbitrator -------------------------------------------------------------
    {
        -- The personal buff's remaining time.
        id = "execution_order",
        archetype = "adamant",
        talent = "adamant_execution_order",
        kind = KIND_DURATION,
        slot = SLOT_INNER,
        detect = { "adamant_execution_order" },
        active = { "adamant_execution_order_buff" }
    },
    {
        -- The active main effect first, otherwise the pool for the next weapon switch.
        id = "terminus_warrant",
        archetype = "adamant",
        talent = "adamant_terminus_warrant",
        kind = KIND_HYBRID,
        slot = SLOT_INNER,
        detect = { "adamant_terminus_warrant" },
        active = {
            "adamant_terminus_warrant_melee_stat_buff",
            "adamant_terminus_warrant_ranged_stat_buff",
            "adamant_terminus_warrant_melee_stat_buff_improved",
            "adamant_terminus_warrant_ranged_stat_buff_improved"
        },
        by_slot = {
            slot_primary = "adamant_terminus_warrant_ranged",
            slot_secondary = "adamant_terminus_warrant_melee"
        },
        cap = CAP_MAX_STACKS
    },
    {
        -- Core stacks decay one at a time on a renewable timer.
        id = "forceful",
        archetype = "adamant",
        talent = "adamant_forceful",
        kind = KIND_STACK_DECAY,
        slot = SLOT_INNER,
        detect = { "adamant_forceful" },
        buffs = { "adamant_forceful_stacks" },
        cap = CAP_MAX_STACKS,
        decay_style = DECAY_STABLE
    },
    {
        -- Time until the next automatic Blitz charge, only while charges are missing.
        id = "lone_wolf",
        archetype = "adamant",
        talent = "adamant_disable_companion",
        kind = KIND_REPLENISHMENT,
        slot = SLOT_OUTER,
        detect = { "adamant_grenade_replenishment" },
        buffs = { "adamant_grenade_replenishment" },
        ring_setting = "lone_wolf_ring"
    },
    {
        -- Permanent companion specialisation: recognised, never drawn.
        id = "go_get_em",
        archetype = "adamant",
        talent = "adamant_companion_focus_ranged",
        kind = KIND_NONE,
        detect = { "adamant_companion_focus_ranged" }
    },
    {
        -- Permanent companion specialisation: recognised, never drawn.
        id = "unleashed_brutality",
        archetype = "adamant",
        talent = "adamant_companion_focus_elite",
        kind = KIND_NONE,
        detect = { "adamant_companion_focus_elite" }
    },
    -- Hive Scum --------------------------------------------------------------
    {
        -- All stacks share one refreshable timer; the upgrade extends the instance's duration.
        id = "vultures_mark",
        archetype = "broker",
        talent = "broker_keystone_vultures_mark_on_kill",
        kind = KIND_STACK_SHARED,
        slot = SLOT_INNER,
        detect = { "broker_keystone_vultures_mark_on_kill" },
        buffs = { "vultures_mark" },
        cap = CAP_MAX_STACKS
    },
    {
        -- Frenzy's remaining time first, otherwise the build-up stacks.
        id = "adrenaline_frenzy",
        archetype = "broker",
        talent = "broker_keystone_adrenaline_junkie",
        kind = KIND_HYBRID,
        slot = SLOT_INNER,
        detect = { "broker_keystone_adrenaline_junkie" },
        active = { "broker_keystone_adrenaline_junkie_proc" },
        buffs = { "broker_keystone_adrenaline_junkie_stack" },
        cap = CAP_MAX_STACKS
    },
    {
        -- Stacks decay one at a time on a renewable timer; the upgrade changes cap and duration.
        id = "chemical_dependency",
        archetype = "broker",
        talent = "broker_keystone_chemical_dependency",
        kind = KIND_STACK_DECAY,
        slot = SLOT_INNER,
        detect = { "broker_keystone_chemical_dependency" },
        buffs = { "broker_keystone_chemical_dependency_stack" },
        cap = CAP_MAX_STACKS_CAP,
        decay_style = DECAY_STABLE
    },
    -- Skitarius --------------------------------------------------------------
    {
        -- Core stacks decay one at a time on a renewable timer; the talent adds an extra stack.
        id = "redline_capacitors",
        archetype = "cryptic",
        talent = "cryptic_redline",
        kind = KIND_STACK_DECAY,
        slot = SLOT_INNER,
        detect = { "cryptic_redline" },
        buffs = { "cryptic_redline_stack" },
        cap = CAP_MAX_STACKS_CAP,
        decay_style = DECAY_STABLE
    },
    {
        -- The received Power Overload buff first, otherwise the charge toward the threshold.
        id = "power_overload",
        archetype = "cryptic",
        talent = "cryptic_overload_keystone",
        kind = KIND_HYBRID,
        slot = SLOT_INNER,
        detect = { "cryptic_overload_keystone" },
        active = { "cryptic_overload_keystone_allies_buff" },
        buffs = { "cryptic_overload_keystone_stack" },
        cap = CAP_MAX_STACKS_CAP
    },
    {
        -- Strength stacks without the baseline; shown below the maximum by default.
        id = "flensing_protocols",
        archetype = "cryptic",
        talent = "cryptic_dissector",
        kind = KIND_STACK_DISCRETE,
        slot = SLOT_INNER,
        detect = { "cryptic_dissector" },
        buffs = { "cryptic_dissector_stack" },
        cap = CAP_MAX_STACKS_CAP,
        visibility_setting = "flensing_protocols_visibility",
        settle = 0.5,
        animate_gains = true
    },
    -- Sister Novitiate -------------------------------------------------------
    {
        -- The current mode as a full ring in its colour, without a timer; a mode that was left
        -- lingers as a shrinking arc in its own colour. The icon dummies are only ever added to the
        -- owner's own buffs, never through coherency, so they mark the player's own mode on a
        -- client as on a host. The empowered effect is a coherency buff whose timer the server
        -- keeps, so its countdown is rebuilt from the player's own Acts.
        id = "spell_slinger",
        archetype = "dauntless",
        talent = "dauntless_keystone_spell_slinger",
        kind = KIND_MODE,
        slot = SLOT_INNER,
        detect = { "dauntless_keystone_spell_slinger" },
        modes = {
            "dauntless_keystone_spell_slinger_attack_mode_icon_dummy",
            "dauntless_keystone_spell_slinger_defense_mode_icon_dummy",
            "dauntless_keystone_spell_slinger_tranquility_mode_icon_dummy"
        },
        linger = {
            "dauntless_keystone_spell_slinger_attack_mode_lingering_display_dummy",
            "dauntless_keystone_spell_slinger_defense_mode_lingering_display_dummy",
            "dauntless_keystone_spell_slinger_tranquility_mode_lingering_display_dummy"
        },
        empower = {
            "dauntless_keystone_spell_slinger_attack_mode_empower_increase",
            "dauntless_keystone_spell_slinger_defense_mode_empower_increase",
            "dauntless_keystone_spell_slinger_tranquility_mode_empower_increase"
        },
        linger_setting = { "dauntless", "keystones", "spell_slinger", "lingering_time" },
        act_modes = {
            combat_ability = 1,
            grenade_ability = 2
        },
        empower_setting = { "dauntless", "keystones", "spell_slinger", "empowered_time" },
        fade_setting = "spell_slinger_fade",
        flash_setting = "spell_slinger_flash"
    },
    {
        -- The boost after a proc first, otherwise the held stacks, which the parent buff counts
        -- without the stack buff's baseline. All stacks are lost together when the parent's proc
        -- window ends, which every staggering hit and block refreshes.
        id = "radiance",
        archetype = "dauntless",
        talent = "dauntless_keystone_radiance",
        kind = KIND_HYBRID,
        slot = SLOT_INNER,
        detect = { "dauntless_keystone_radiance" },
        active = { "dauntless_keystone_radiance_boost_on_proc" },
        buffs = { "dauntless_keystone_radiance" },
        cap = CAP_TEMPLATE_FIELD,
        cap_field = "radiance_max_stacks",
        proc_window = true
    },
    {
        -- Stacks from melee kills decay one at a time on a renewable timer; the no-abilities
        -- modifier raises the cap of the instance.
        id = "auto_chastise",
        archetype = "dauntless",
        talent = "dauntless_keystone_auto_chastise",
        kind = KIND_STACK_DECAY,
        slot = SLOT_INNER,
        detect = { "dauntless_keystone_auto_chastise" },
        buffs = { "dauntless_keystone_auto_chastise_stack" },
        cap = CAP_MAX_STACKS_CAP,
        decay_style = DECAY_STABLE
    },
    {
        -- A regular talent: the protection after a lethal hit, while Faith drains; its fill is the
        -- remaining Faith. It has no cooldown and no fixed duration.
        id = "miraculous_resilience",
        archetype = "dauntless",
        talent = "dauntless_passive_resist_death",
        kind = KIND_ACTIVE_RESOURCE,
        slot = SLOT_OUTER,
        detect = { "dauntless_passive_resist_death" },
        active = { "dauntless_passive_resist_death_effect" },
        ring_setting = "miraculous_resilience_ring"
    }
}

--- Extra DMF settings, by entry id, nested under the entry's checkbox; without `setting_id` and
-- `tooltip`, which `_extra_widget` adds.
local EXTRA_SETTINGS = {
    focus_target = {
        { id = "focus_target_visibility", type = "dropdown", default_value = Registry.VISIBILITY_BELOW_MAX, options = VISIBILITY_OPTIONS }
    },
    weapons_specialist = {
        { id = "weapons_specialist_visibility", type = "dropdown", default_value = Registry.VISIBILITY_ALWAYS, options = VISIBILITY_OPTIONS }
    },
    martyrdom = {
        { id = "martyrdom_visibility", type = "dropdown", default_value = Registry.VISIBILITY_ALWAYS, options = VISIBILITY_OPTIONS }
    },
    until_death = {
        { id = "until_death_show_cooldown", type = "checkbox", default_value = true },
        { id = "until_death_ring", type = "dropdown", default_value = Registry.SLOT_OUTER, options = RING_OPTIONS }
    },
    feel_no_pain = {
        { id = "feel_no_pain_visibility", type = "dropdown", default_value = Registry.VISIBILITY_BELOW_MAX, options = VISIBILITY_OPTIONS }
    },
    empowered_psionics = {
        { id = "empowered_psionics_blitz_only", type = "checkbox", default_value = false }
    },
    lone_wolf = {
        { id = "lone_wolf_ring", type = "dropdown", default_value = Registry.SLOT_OUTER, options = RING_OPTIONS }
    },
    flensing_protocols = {
        { id = "flensing_protocols_visibility", type = "dropdown", default_value = Registry.VISIBILITY_BELOW_MAX, options = VISIBILITY_OPTIONS }
    },
    -- The fade out and flash toggles; its mode colours are among its own colours below.
    spell_slinger = {
        { id = "spell_slinger_fade", type = "checkbox", default_value = true },
        { id = "spell_slinger_flash", type = "checkbox", default_value = true }
    },
    miraculous_resilience = {
        { id = "miraculous_resilience_ring", type = "dropdown", default_value = Registry.SLOT_OUTER, options = RING_OPTIONS }
    }
}

--- Colour roles: the presentation colour a ring's own colour setting replaces. `COLOR_ACTIVE` the
-- filled part, `COLOR_EXPIRING` the expiring stacks and an effect's last moments, `COLOR_COOLDOWN`
-- a cooldown, a countdown and stacks being restored or sweeping in, `COLOR_MODE` one mode of a mode
-- entry, by `mode_index`.
Registry.COLOR_ACTIVE = "active"
Registry.COLOR_EXPIRING = "expiring"
Registry.COLOR_COOLDOWN = "cooldown"
Registry.COLOR_MODE = "mode"

--- Suffix of the setting id of a ring's `Apply custom colors` checkbox.
local CUSTOM_COLORS_SUFFIX = "_custom_colors"

--- The general colours' defaults, which must stay equal to those in
-- `PerfectKeystones_ring_settings.lua`: the defaults of every ring's own colours, so a ring looks the
-- same when its own colours are first switched on. Stored as `{ a, r, g, b }`; never written.
local DEFAULT_ACTIVE_COLOR = { 235, 170, 90, 255 }
local DEFAULT_EXPIRING_COLOR = { 235, 255, 90, 70 }
local DEFAULT_COOLDOWN_COLOR = { 220, 110, 175, 235 }

--- The mode entry's (Sainted Reliquae's) mode colours in the order of its `modes`, which take the
-- place of its active colour. Their defaults are also its colours while its own colours are off.
local MODE_COLORS = {
    { id = "spell_slinger_attack_color", default_value = { 235, 255, 150, 40 } },
    { id = "spell_slinger_defense_color", default_value = { 235, 70, 200, 255 } },
    { id = "spell_slinger_tranquility_color", default_value = { 235, 110, 225, 130 } }
}

--- Rings whose own colours are on by default, with their own defaults by role: Miraculous
-- Resilience is drawn in Until Death's light blue, the default cooldown colour.
local OWN_COLORS_ON = {
    miraculous_resilience = {
        [Registry.COLOR_ACTIVE] = DEFAULT_COOLDOWN_COLOR
    }
}

--- Each renderable entry's own colours by entry id: `setting_id` and `default_value` of its
-- `Apply custom colors` checkbox, and `colors`, its colour settings in menu order, each with
-- `id`, `role`, `mode_index` (for `COLOR_MODE`), `default_value`, `title` and `tooltip`. A ring only
-- gets the colours its kind can draw: an active colour unless it only counts down
-- (`KIND_REPLENISHMENT`), a mode entry its mode colours instead; an expiring colour unless its stacks
-- have no timer (`KIND_STACK_DISCRETE`) or it only counts down; a cooldown colour when it shows a
-- cooldown (`KIND_PROC_COOLDOWN`), a countdown (`KIND_REPLENISHMENT`) or a stack being restored
-- (`restore_progress`).
local OWN_COLORS = {}

for i = 1, #Registry.ENTRIES do
    local entry = Registry.ENTRIES[i]

    if entry.kind ~= KIND_NONE then
        local id = entry.id
        local own_defaults = OWN_COLORS_ON[id]
        local colors = {}

        if entry.kind == KIND_MODE then
            for j = 1, #MODE_COLORS do
                local mode_color = MODE_COLORS[j]

                colors[j] = {
                    id = mode_color.id,
                    role = Registry.COLOR_MODE,
                    mode_index = j,
                    default_value = mode_color.default_value,
                    title = mode_color.id,
                    tooltip = mode_color.id .. "_tooltip"
                }
            end
        elseif entry.kind ~= KIND_REPLENISHMENT then
            colors[1] = {
                id = id .. "_active_color",
                role = Registry.COLOR_ACTIVE,
                default_value = own_defaults and own_defaults[Registry.COLOR_ACTIVE] or DEFAULT_ACTIVE_COLOR,
                title = "active_color",
                tooltip = "custom_active_color_tooltip"
            }
        end

        if entry.kind ~= KIND_STACK_DISCRETE and entry.kind ~= KIND_REPLENISHMENT then
            colors[#colors + 1] = {
                id = id .. "_expiring_color",
                role = Registry.COLOR_EXPIRING,
                default_value = DEFAULT_EXPIRING_COLOR,
                title = "expiring_color",
                tooltip = "custom_expiring_color_tooltip"
            }
        end

        if entry.kind == KIND_PROC_COOLDOWN or entry.kind == KIND_REPLENISHMENT or entry.restore_progress then
            colors[#colors + 1] = {
                id = id .. "_cooldown_color",
                role = Registry.COLOR_COOLDOWN,
                default_value = DEFAULT_COOLDOWN_COLOR,
                title = "cooldown_color",
                tooltip = "custom_cooldown_color_tooltip"
            }
        end

        OWN_COLORS[id] = {
            setting_id = id .. CUSTOM_COLORS_SUFFIX,
            default_value = own_defaults ~= nil,
            colors = colors
        }
    end
end

--- Extra setting definitions, and the own colour definitions, by setting id.
local EXTRA_BY_ID = {}

for _, extras in pairs(EXTRA_SETTINGS) do
    for i = 1, #extras do
        EXTRA_BY_ID[extras[i].id] = extras[i]
    end
end

for _, own in pairs(OWN_COLORS) do
    local colors = own.colors

    for i = 1, #colors do
        EXTRA_BY_ID[colors[i].id] = colors[i]
    end
end

-- ----------------------------------------------------------------------------
-- Helpers
-- ----------------------------------------------------------------------------

--- Returns a deep copy of a value; other values than tables are returned as they are.
-- DMF localizes dropdown option texts in place and stores default values, so no two widgets may
-- share a table.
-- param: value value to copy
-- treturn: param the copy
local function _copy(value)
    if type(value) ~= "table" then
        return value
    end

    local copy = {}

    for key, item in pairs(value) do
        copy[key] = _copy(item)
    end

    return copy
end

--- Returns whether an entry draws a ring and so has an enable checkbox.
-- tab: entry registry entry
-- treturn: bool
Registry.is_renderable = function (entry)
    return entry.kind ~= KIND_NONE
end

--- Returns the DMF widget of an extra setting, as a new table; a colour's default is copied too.
-- tab: extra extra setting definition
-- treturn: tab DMF widget definition
local function _extra_widget(extra)
    local widget = {
        setting_id = extra.id,
        type = extra.type,
        default_value = _copy(extra.default_value),
        has_alpha = extra.has_alpha,
        tooltip = extra.id .. "_tooltip"
    }

    if extra.options then
        widget.options = _copy(extra.options)
    end

    return widget
end

--- Returns the DMF widget of an entry's `Apply custom colors` checkbox, as a new table, with its
-- colour pickers as sub-widgets, which DMF shows only while it is on. The pickers share the general
-- colours' titles; each default is copied.
-- tab: own the entry's own colours, from `OWN_COLORS`
-- treturn: tab DMF widget definition
local function _own_colors_widget(own)
    local colors = own.colors
    local sub_widgets = {}

    for i = 1, #colors do
        local color = colors[i]

        sub_widgets[i] = {
            setting_id = color.id,
            type = "color",
            default_value = _copy(color.default_value),
            has_alpha = true,
            title = color.title,
            tooltip = color.tooltip
        }
    end

    return {
        setting_id = own.setting_id,
        type = "checkbox",
        default_value = own.default_value,
        title = "custom_colors",
        tooltip = "custom_colors_tooltip",
        sub_widgets = sub_widgets
    }
end

-- ----------------------------------------------------------------------------
-- Settings menu
-- ----------------------------------------------------------------------------

--- Appends one archetype's widgets: each renderable entry's enable checkbox, titled by its id.
-- An entry's extra settings, then its `Apply custom colors` checkbox, are the checkbox's own
-- sub-widgets, so DMF shows them indented under the keystone they belong to, and hides them while
-- that keystone is switched off. Entries without a ring get no widget.
-- tab: sub_widgets DMF widget list to append to
-- string: archetype archetype name
Registry.append_widgets = function (sub_widgets, archetype)
    local entries = Registry.ENTRIES

    for i = 1, #entries do
        local entry = entries[i]

        if entry.archetype == archetype and Registry.is_renderable(entry) then
            local entry_widgets = {}
            local extras = EXTRA_SETTINGS[entry.id]

            if extras then
                for j = 1, #extras do
                    entry_widgets[j] = _extra_widget(extras[j])
                end
            end

            entry_widgets[#entry_widgets + 1] = _own_colors_widget(OWN_COLORS[entry.id])

            sub_widgets[#sub_widgets + 1] = {
                setting_id = entry.id,
                type = "checkbox",
                default_value = true,
                tooltip = entry.id .. "_tooltip",
                sub_widgets = entry_widgets
            }
        end
    end
end

-- ----------------------------------------------------------------------------
-- Runtime
-- ----------------------------------------------------------------------------

--- Returns the default value of an extra setting or own colour. Colour tables are shared and must
-- not be written.
-- string: id setting id
-- treturn: param default value
Registry.extra_default = function (id)
    return EXTRA_BY_ID[id].default_value
end

--- Returns a renderable entry's own colours: `setting_id` and `default_value` of its
-- `Apply custom colors` checkbox, and `colors`, each with `id`, `role`, `mode_index` and
-- `default_value`. Shared tables; never written.
-- string: id entry id
-- treturn: ?tab own colours, nil for an entry without a ring
Registry.own_colors = function (id)
    return OWN_COLORS[id]
end

--- Adds every entry setting to a settings cache: each default to `settings` by setting id, and each
-- setting id to `setting_ids`, in menu order.
-- tab: settings settings cache by setting id
-- tab: setting_ids list of cached setting ids
Registry.add_settings = function (settings, setting_ids)
    local entries = Registry.ENTRIES

    for i = 1, #entries do
        local entry = entries[i]

        if Registry.is_renderable(entry) then
            settings[entry.id] = true
            setting_ids[#setting_ids + 1] = entry.id

            local extras = EXTRA_SETTINGS[entry.id]

            if extras then
                for j = 1, #extras do
                    local extra = extras[j]

                    settings[extra.id] = extra.default_value
                    setting_ids[#setting_ids + 1] = extra.id
                end
            end

            local own = OWN_COLORS[entry.id]
            local colors = own.colors

            settings[own.setting_id] = own.default_value
            setting_ids[#setting_ids + 1] = own.setting_id

            for j = 1, #colors do
                local color = colors[j]

                settings[color.id] = color.default_value
                setting_ids[#setting_ids + 1] = color.id
            end
        end
    end
end

return Registry
