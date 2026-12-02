-- NCU Strip: your running nano programs as a row of icons for the bottom-centre stack.
-- Standalone addon (Actions -> Addons -> NCU Strip). Data comes from the public effects API,
-- so it works while the NCU window is closed. It cannot cancel programs: use the NCU window
-- (right-click a row) for that.
--
-- Icons fill left to right from the column's left edge and wrap to a new row at 520px,
-- stacking rows bottom to top; the strip grows upward so its bottom edge stays put.
-- Each icon: outline colour by type (red hostile, green team), the time used dimmed from the top, and
-- the time left underneath (amber in the last minute). Right-click for the same sorts as the
-- Modern NCU window: biggest NCU cost first (default), or time left soonest / longest first
-- (permanent programs count as the longest). Packages can't read each other's settings, so
-- the strip keeps its own choice (storage key "sort").
-- Icons are the nano's own (as in the Nano Programs window), looked up by nano_id in
-- nanoicons.lua (tools/gen_nanoicons.py); a nano it doesn't know shows its NCU art. Nano ids
-- missing from the table are noted in storage key "unknown_nanos", for diagnosis.
pcall(ui.require, "spiritech.modern-common/screenfit") -- keep window positions through fullscreen changes
local Theme = ui.require("spiritech.modern-common/theme")
local Move = ui.require("core.move")
local Placement = ui.require("core.placement")

local WIDTH = 520 -- the bottom-centre column
local CELL_W, CELL_H, GAP = 34, 47, 3
local ICON = 32 -- icon box inside the cell's 1px outline
local COLUMNS = math.floor((WIDTH + GAP) / (CELL_W + GAP)) -- 14
local BOTTOM_INSET = 330 -- initial spot only; drag it into your stack
local SOON = 60 -- seconds

local OUTLINES = {
	Hostile = "#B23A3A",
	Team = "#3E8A58",
}
local OUTLINE = "#2A3039"
local SOON_COLOR = "#F0C060"

-- Sort modes: id, menu label. Same ids and labels as spiritech.modern-ncu.
local SORTS = {
	{ "ncu", "Sort by NCU (biggest first)" },
	{ "time", "Sort by time left (soonest first)" },
	{ "time_desc", "Sort by time left (longest first)" },
}
local sort_mode = "ncu"
do
	local ok, saved = pcall(ui.storage.read, "sort")
	for _, sort in ipairs(SORTS) do
		if ok and saved == sort[1] then sort_mode = saved end
	end
end

local root = ui.load("root.xml")
ui.root(root)
local strip = ui.find(ui.load("strip.xml"), "ncu_strip")
ui.add(root, strip)
ui.size(strip, WIDTH, CELL_H)
ui.align(strip, "center", "end")
ui.borders(strip, 0, 0, 0, BOTTOM_INSET)

local shown_height = CELL_H
-- A restored position comes with the height it was saved at; adopt it so the bottom-edge
-- anchoring below doesn't drift when the rows are re-counted after login.
local placement = Placement.attach(strip, {
	only_moved = true,
	remember_open = true,
	resize = function(_, height)
		shown_height = height
		ui.size(strip, WIDTH, height)
	end,
})
Move.attach(strip, { placement = placement })
ui.require("spiritech.modern-common/centre").attach(strip)
ui.register_view(strip, "strip")

local cells = {}
local open_menu -- right-click sort menu, defined below

local function cell(index)
	local existing = cells[index]
	if existing then return existing end
	local loaded = ui.load("cell.xml")
	ui.add(strip, loaded)
	local view = ui.find(loaded, "cell")
	local entry = {
		view = view,
		outline = ui.find(view, "cell_outline"),
		icon = ui.find(view, "cell_icon"),
		nano = ui.find(view, "cell_nano"),
		used = ui.find(view, "cell_used"),
		time = ui.find(view, "cell_time"),
	}
	ui.align(view, "start", "start")
	ui.text_alignment(entry.time, "center")
	ui.align(entry.used, "start", "start") -- the time-used shade grows down from the top
	-- Icons take the pointer (for tooltips), so each one is also a drag handle for the strip,
	-- and right-click opens the sort menu.
	Move.attach(strip, { handle = view, placement = placement })
	ui.on_pointer_release(view, "right", function() open_menu() end)
	cells[index] = entry
	return entry
end

local function short_time(effect)
	if effect.permanent then return "" end
	local seconds = math.max(0, math.floor(effect.remaining or 0))
	if seconds < 60 then return seconds .. "s" end
	if seconds < 3600 then return math.floor(seconds / 60) .. "m" end
	return math.floor(seconds / 3600) .. "h"
end

local function long_time(effect)
	if effect.permanent then return "Permanent" end
	local seconds = math.max(0, math.floor(effect.remaining or 0))
	local minutes = math.floor(seconds / 60)
	if seconds >= 3600 then
		return string.format("%d:%02d:%02d", math.floor(minutes / 60), minutes % 60, seconds % 60)
	end
	return string.format("%d:%02d", minutes, seconds % 60)
end

local function time_left(effect)
	if effect.permanent then return math.huge end
	return math.max(0, effect.remaining or 0)
end

local function sorted(effects)
	local list = {}
	for _, effect in ipairs(effects) do
		if not effect.hidden then list[#list + 1] = effect end
	end
	table.sort(list, function(a, b)
		if sort_mode == "ncu" then
			if a.ncu_cost ~= b.ncu_cost then return a.ncu_cost > b.ncu_cost end
		else
			-- Whole seconds, so two programs ticking down together don't swap places.
			local left_a, left_b = time_left(a), time_left(b)
			if left_a ~= math.huge then left_a = math.floor(left_a) end
			if left_b ~= math.huge then left_b = math.floor(left_b) end
			if left_a ~= left_b then
				if sort_mode == "time" then return left_a < left_b end
				return left_a > left_b
			end
		end
		if a.name ~= b.name then return a.name < b.name end
		return a.reference < b.reference
	end)
	return list
end

-- Keeps the strip's bottom edge where it is when rows are added or removed, so extra
-- rows push upward instead of covering whatever sits below it.
local function set_height(height)
	if height == shown_height then return end
	local grow = height - shown_height
	shown_height = height
	ui.size(strip, WIDTH, height)
	if ui.vertical_alignment(strip) == "start" then -- dragged: placed by its top-left corner
		Move.place(strip, ui.local_x(strip), ui.local_y(strip) - grow)
		placement:changed()
	end
end

local last_effects = {}

-- The nano's own icon (an rdb URI), or nil: then the cell shows the effect's NCU art.
local unknown, unknown_list = {}, {}
local function nano_image(effect)
	local id = effect.nano_id
	local icon = id and NANO_ICONS and NANO_ICONS[id]
	if icon then return "rdb://icon/" .. icon end
	if id and not unknown[id] then
		unknown[id] = true
		unknown_list[#unknown_list + 1] = string.format("%d %s", id, effect.name or "")
		pcall(ui.storage.write, "unknown_nanos", table.concat(unknown_list, "\n"))
	end
end

local function present(effects)
	last_effects = effects
	local list = sorted(effects)
	local count = #list
	local rows = math.max(1, math.ceil(count / COLUMNS))
	set_height(rows * CELL_H + (rows - 1) * GAP)
	for index, effect in ipairs(list) do
		local view = cell(index)
		local slot = index - 1
		-- Left to right, wrapping to a new row once the 520px column is full. The first row
		-- sits at the bottom and later rows stack on top of it.
		local row = math.floor(slot / COLUMNS)
		local left = (slot % COLUMNS) * (CELL_W + GAP)
		ui.place(view.view, left, (rows - 1 - row) * (CELL_H + GAP))
		ui.visible(view.view, true)
		local image = nano_image(effect)
		if image ~= view.image then
			view.image = image
			ui.image(view.nano, image or "")
		end
		-- The NCU art only when there's no nano icon: an item slot with content but no icon
		-- draws a "?". Like Core's grid/table: mark the slot as holding content, then set its icon.
		ui.content(view.icon, image == nil)
		ui.icon(view.icon, image and 0 or effect.icon)
		local used = 0
		if not effect.permanent and (effect.duration or 0) > 0 then
			used = math.max(0, math.min(1, 1 - (effect.remaining or 0) / effect.duration))
		end
		-- Time used: dim that share of the icon from the top (whole pixels).
		local dimmed = math.floor(used * ICON + 0.5)
		ui.visible(view.used, dimmed > 0)
		if dimmed > 0 then ui.size(view.used, ICON, dimmed) end
		ui.fill_color(view.outline, OUTLINES[effect.kind] or OUTLINE)
		ui.text(view.time, short_time(effect))
		local soon = not effect.permanent and (effect.remaining or 0) < SOON
		ui.text_color(view.time, soon and SOON_COLOR or Theme.color.text)
		ui.tooltip(view.view, string.format("%s\n%d NCU  ·  %s\nCancel from the NCU window. Right-click to sort.",
			effect.name, effect.ncu_cost or 0, long_time(effect)))
	end
	for index = count + 1, #cells do
		ui.visible(cells[index].view, false)
		ui.icon(cells[index].icon, 0)
		if cells[index].image then
			cells[index].image = nil
			ui.image(cells[index].nano, "")
		end
		ui.content(cells[index].icon, false)
	end
end

local function set_sort(mode)
	sort_mode = mode
	pcall(ui.storage.write, "sort", mode)
	for index, sort in ipairs(SORTS) do ui.menu.checked(strip, index, sort[1] == mode) end
	present(last_effects)
end

-- Built once (menus are limited per package); opening only shows it.
for _, sort in ipairs(SORTS) do
	ui.menu.add(strip, sort[2], sort[1] == sort_mode, function() set_sort(sort[1]) end)
end
open_menu = function() ui.menu.show(strip) end
ui.on_pointer_release(strip, "right", function() open_menu() end)

-- Your own effects. Subscribe by the "self" alias; if that collection never becomes known,
-- also subscribe by your character's lifetime reference (from game.character).
local current_reference, by_reference, self_known = nil, nil, false

local function deliver(update, accept)
	local data = update and update.data
	if not data then return end
	for _, owner in ipairs(data) do
		if accept(owner) and owner.known then
			present(owner.effects or {})
			return true
		end
	end
end

game.effects.subscribe("self", function(update)
	if deliver(update, function() return true end) then self_known = true end
end)

game.character.subscribe("self", "", function(_, character)
	local reference = character and character.reference
	if not reference or reference == current_reference then return end
	current_reference = reference
	if by_reference and game.observation then
		pcall(game.observation.unsubscribe, by_reference)
	end
	by_reference = game.effects.subscribe(reference, function(update)
		if self_known then return end
		deliver(update, function(owner) return owner.subject == current_reference end)
	end)
end)
