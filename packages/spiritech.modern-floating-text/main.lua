-- Modern Floating Combat Text (role prk.floating-combat-text): the numbers over heads.
--   Native chat colours are swapped for the Modern UI palette (damage to you soft red, your
--   hits white, nanos teal, pets orange, other people's fights dim, heals green, XP gold);
--   anything unknown keeps its own colour. Each number pops in slightly larger, rises with
--   an ease-out over 2 s, fades over its last 40 % and has a soft drop shadow. Size follows
--   the "Combat text size" option, grows / shrinks with the amount compared with recent
--   numbers of the same kind, and shrinks with distance as the built-in one does.
--   Crits aren't marked: the event has no crit flag and this package may not observe the
--   combat stream ("Combat observations are unavailable for this package").
--   The first distinct texts / colours seen are kept in storage "fct_log" (digits as #),
--   to tune the mapping.
local root = ui.load("root.xml")
ui.root(root)

local LIFETIME = 2.0 -- seconds
local RISE = 60 -- logical px over the lifetime (ease-out)
local SPREAD = 40 -- max sideways start offset either way
local POP, POP_TIME = 1.3, 0.12 -- start scale, and the share of the lifetime it settles in
local FADE_FROM = 0.6 -- share of the lifetime before fading starts
local MINIMUM_SIZE, FULL_DISTANCE = 6, 10
local SHADOW = "#B0000000"
local SETTLE_TICKS = 2 -- placed this many times, still transparent, before it shows

-- Native (chat) colour -> palette. Keys are the built-in CombatText colours.
local PALETTE = {
	[0xFF0000] = "#FF7A70", -- damage to you / environment / attacked-by notices
	[0xD9D9D2] = "#E8ECF1", -- your hits and misses
	[0xFFFFFF] = "#E8ECF1", -- your nanos, casting
	[0x9AD5D9] = "#6CC8D4", -- nano damage
	[0xFF7718] = "#F0A050", -- pets
	[0x999926] = "#8B95A3", -- other people's hits and misses
	[0xFFFF00] = "#F0C060", -- XP / shadowknowledge
	[0x8CB6FF] = "#8FCF9A", -- heals
}

local active = {}
-- Size by amount: each kind (native colour) keeps a running average of its numbers; a hit
-- at the average shows at the set size, twice it about 1.35x, half it about 0.8x (clamped).
-- Relative, so it works at any level. Words ("Miss", special attack names) stay at 1x.
local AVERAGE_WEIGHT = 0.12 -- how fast the average follows new numbers
local SIZE_PER_DOUBLING = 0.35
local SMALLEST, LARGEST = 0.8, 1.6
local averages = {} -- rgb -> running average, in doublings

local function amount_scale(event)
	local amount = tonumber(((event.text or ""):gsub(",", "")):match("^%s*(%d+)%s*$"))
	if not amount or amount <= 0 then return 1 end
	-- Averaged in doublings (log2), so one huge hit only nudges what counts as normal.
	local doublings = math.log(amount, 2)
	local average = averages[event.rgb]
	if not average then
		averages[event.rgb] = doublings
		return 1
	end
	averages[event.rgb] = average + (doublings - average) * AVERAGE_WEIGHT
	local factor = 1 + SIZE_PER_DOUBLING * (doublings - average)
	return math.max(SMALLEST, math.min(LARGEST, factor))
end

-- ------------------------------------------------------------------ discovery log
local LOG_KEY, LOG_BYTES = "fct_log", 3800
local logged, log_text = {}, ui.storage.read(LOG_KEY) or ""
for line in log_text:gmatch("[^\n]+") do logged[line] = true end
local function note(event)
	local line = string.format("%06X\t%s", event.rgb, (event.text or ""):gsub("%d", "#"):sub(1, 80))
	if logged[line] or #log_text + #line + 1 > LOG_BYTES then return end
	logged[line] = true
	log_text = log_text == "" and line or (log_text .. "\n" .. line)
	pcall(ui.storage.write, LOG_KEY, log_text)
end

-- ------------------------------------------------------------------ events
local function ease_out(t) return 1 - (1 - t) * (1 - t) end

function floating_text_spawn(events, now)
	local text_size = math.floor(ui.settings.number("text-size") + 0.5)
	for _, event in ipairs(events) do
		note(event)
		local view = ui.load("text.xml")
		local text, shadow = ui.find(view, "text"), ui.find(view, "shadow")
		ui.text(text, event.text)
		ui.text(shadow, event.text)
		ui.text_color(text, PALETTE[event.rgb] or string.format("#%06X", event.rgb))
		ui.text_color(shadow, SHADOW)
		ui.add(root, view)
		-- Transparent (not hidden: hidden views skip layout) until two ticks have sized and
		-- placed it; otherwise it shows a frame at the layer's default spot and then jumps.
		ui.opacity(view, 0)
		active[#active + 1] = {
			token = event.token,
			view = view,
			text = text,
			shadow = shadow,
			born = now,
			size = text_size * amount_scale(event),
			offset = (event.random * 2 - 1) * SPREAD,
		}
	end
end

function floating_text_tick(readings, now)
	local anchors = {}
	for _, reading in ipairs(readings) do
		anchors[reading.token] = reading
	end
	for index = #active, 1, -1 do
		local event = active[index]
		local age = math.max(0, (now - event.born) / LIFETIME)
		local anchor = anchors[event.token]
		if age >= 1 then
			ui.destroy(event.view)
			ui.floaters.release(event.token)
			table.remove(active, index)
		else
			local shown = anchor ~= nil and anchor.visible
			ui.visible(event.view, shown)
			if shown then
				event.placed = (event.placed or 0) + 1
				local nearness = FULL_DISTANCE / math.max(FULL_DISTANCE, anchor.distance)
				local pop = age < POP_TIME and (POP - (POP - 1) * ease_out(age / POP_TIME)) or 1
				local size = math.max(MINIMUM_SIZE, math.floor(event.size * nearness * pop + 0.5))
				ui.font_size(event.text, size)
				ui.font_size(event.shadow, size)
				local scale = nearness
				local x = anchor.x + event.offset * scale - ui.desired_width(event.view) / 2
				local y = anchor.y - ui.desired_height(event.view) - RISE * scale * ease_out(age)
				ui.place(event.view, math.max(-16384, math.min(16384, math.floor(x))),
					math.max(-16384, math.min(16384, math.floor(y))))
			end
			local settled = (event.placed or 0) > SETTLE_TICKS
			ui.opacity(event.view, not settled and 0 or age <= FADE_FROM and 1 or (1 - age) / (1 - FADE_FROM))
		end
	end
end
