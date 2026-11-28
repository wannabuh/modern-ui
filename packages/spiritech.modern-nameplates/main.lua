-- Modern Nameplates (role prk.nameplates): flat overhead labels in the Modern UI palette.
--   Name (thin outline; GM green, blue NPCs, server name colours and the PvP / roleplay
--   markers as the built-in plates), a slim flat health bar on a dark track coloured by
--   relative level (the built-in green -> yellow -> red, unchanged), then the
--   organization in small dim text. Selected / attacking show flat corner marks around the
--   plate (teal / red) instead of the bracket graphics. No text backing, whatever the
--   "text backing" option says.
-- Drawing only: placement, depth clipping and distance scaling stay native.
ui.root(ui.load("root.xml"))

local canvas = ui.nameplates

-- 0xRRGGBBAA from "#RRGGBB" and an alpha byte.
local function rgba(hex, alpha)
	return tonumber(hex:sub(2), 16) * 256 + (alpha or 255)
end

local style = {
	font = 13,
	organization_font = 11,
	outline = 2,
	pad_x = 6, -- left / right room inside the plate (the corner marks sit at its edges)
	pad_top = 3,
	pad_bottom = 3,
	bar_width = 72,
	bar_height = 3,
	bar_gap = 3, -- name baseline to bar top
	organization_gap = 3, -- bar (or name) to the organization's ascent
	corner_arm = 6,
	corner_thick = 2,
	anchored_height = 32,
	pixels_per_world_unit = 128,
	full_size_distance = 15,
	font_limit_margin = 1,
}

local color = {
	name = rgba("#E8ECF1"),
	staff = rgba("#7CE08A"),
	blue_npc = rgba("#6FA8FF"),
	organization = rgba("#A3ADBA"),
	track = rgba("#2A313B"),
	track_edge = rgba("#0A0D12", 230),
	selected = rgba("#4FB3BF"),
	attacking = rgba("#FF7A70"),
	corner_shadow = rgba("#000000", 150),
	unknown = 0xAAAAAAFF, -- built-in unknown-level grey
}

canvas.placement(style.anchored_height, style.pixels_per_world_unit, style.full_size_distance,
	style.font_limit_margin, math.max(style.font, style.organization_font))

local function caption(plate)
	local name = plate.name
	local tint = plate.has_name_color and plate.name_rgba or color.name
	if not plate.has_character then
		return name, tint
	end
	if not plate.npc then
		if plate.green_name then
			tint = color.staff
			if name ~= "" then name = "GM " .. name end
		end
		if name ~= "" then
			if plate.pvp_flagged then
				name = "** " .. name .. " **"
			elseif plate.roleplay_tag then
				name = "= " .. name .. " ="
			end
		end
	elseif plate.blue_name then
		tint = color.blue_npc
	end
	return name, tint
end

local layout = {}

local function measure(plate)
	local name, tint = caption(plate)
	local organization = plate.organization or ""
	local half_outline = style.outline / 2
	local widest = canvas.measure(name, style.font, "width")
	if plate.has_bar then widest = math.max(widest, style.bar_width) end

	local y = style.pad_top
	local name_baseline = math.ceil(y + canvas.measure(name, style.font, "ascent"))
	y = name_baseline + canvas.measure(name, style.font, "descent") + half_outline
	local bar_top
	if plate.has_bar then
		bar_top = name_baseline + style.bar_gap
		y = math.max(y, bar_top + style.bar_height + 1)
	end
	local organization_baseline
	if organization ~= "" then
		widest = math.max(widest, canvas.measure(organization, style.organization_font, "width"))
		organization_baseline = math.ceil(y + style.organization_gap
			+ canvas.measure(organization, style.organization_font, "ascent"))
		y = organization_baseline + canvas.measure(organization, style.organization_font, "descent") + half_outline
	end

	local width = math.ceil(widest + style.pad_x * 2)
	local height = math.ceil(y + style.pad_bottom)
	canvas.layout(width, height)
	layout.name = name
	layout.tint = tint
	layout.organization = organization
	layout.width = width
	layout.height = height
	layout.center = width / 2
	layout.name_baseline = name_baseline
	layout.bar_top = bar_top
	layout.organization_baseline = organization_baseline
	return layout
end

-- Relative level colours exactly as the built-in plates (players know them): green easy,
-- yellow even, red hard; grey unknown.
local function health_color(plate)
	if not plate.has_consider then
		return plate.bar_rgb * 256 + 255
	end
	local consider = math.min(plate.consider, 1)
	if consider < 0 then
		return color.unknown
	end
	local red, green
	if consider < 0.5 then
		red, green = math.floor(consider * 2 * 255), 255
	else
		red, green = 255, math.floor((1 - consider) * 2 * 255)
	end
	return red * 0x1000000 + green * 0x10000 + 255
end

-- Flat L-shaped marks in the plate's four corners, over a 1px dark edge so they read on
-- bright scenery.
local function corners(width, height, tint)
	local arm, thick = style.corner_arm, style.corner_thick
	local marks = {
		{ 0, 0, arm, thick }, { 0, 0, thick, arm },
		{ width - arm, 0, arm, thick }, { width - thick, 0, thick, arm },
		{ 0, height - thick, arm, thick }, { 0, height - arm, thick, arm },
		{ width - arm, height - thick, arm, thick }, { width - thick, height - arm, thick, arm },
	}
	for _, mark in ipairs(marks) do
		canvas.rectangle(mark[1] - 1, mark[2] - 1, mark[3] + 2, mark[4] + 2, color.corner_shadow)
	end
	for _, mark in ipairs(marks) do
		canvas.rectangle(mark[1], mark[2], mark[3], mark[4], tint)
	end
end

function nameplate_draw(plate, frame)
	local layout = measure(plate)
	canvas.place()
	if plate.brackets == "selected" then
		corners(layout.width, layout.height, color.selected)
	elseif plate.brackets == "attacking" then
		corners(layout.width, layout.height, color.attacking)
	end
	canvas.text(layout.name, layout.center, layout.name_baseline, style.font, layout.tint, style.outline)
	if layout.bar_top then
		local left, top = layout.center - style.bar_width / 2, layout.bar_top
		canvas.rectangle(left - 1, top - 1, style.bar_width + 2, style.bar_height + 2, color.track_edge)
		canvas.rectangle(left, top, style.bar_width, style.bar_height, color.track)
		local filled = math.floor(style.bar_width * math.max(0, math.min(1, plate.health)) + 0.5)
		if filled > 0 then
			canvas.rectangle(left, top, filled, style.bar_height, health_color(plate))
		end
	end
	if layout.organization_baseline then
		canvas.text(layout.organization, layout.center, layout.organization_baseline,
			style.organization_font, color.organization, style.outline)
	end
end
