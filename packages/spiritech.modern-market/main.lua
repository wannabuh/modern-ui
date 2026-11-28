-- Modern Market (role prk.market): the Global Market Interface in the Modern UI look.
-- The logic is the built-in Market package's, unchanged; only the window frame (modern-common)
-- and the XML (flat buttons and panels, palette text, flat input fields) differ.
pcall(ui.require, "spiritech.modern-common/screenfit") -- keep window positions through fullscreen changes
local Theme = ui.require("spiritech.modern-common/theme")
local Window = ui.require("core.window")
local Table = ui.require("core.table")
local Filters = ui.require("market.filters")
local Research = ui.require("market.research")
local content = ui.load("content.xml")
local function view(name)
	return ui.find(content, name)
end
local page, source, category = "orders", "search", ""
local page_index, total, selected, busy = 0, 0, nil, false
local price_text, quantity_text = "", "1"
local tables = {}
local frame, filters, research
-- Modern Market: an order has something to collect (items, credits, or it's complete).
local GOLD, DIM = "#F0C060", "#8B95A3"
local function order_ready(entry)
	return entry.pending > 0 or tonumber(entry.credits) > 0 or entry.open == 0
end
local minimum_text, maximum_text, reprice_text = "1", "1", ""
local function credits(value)
	local digits = tostring(value)
	local sign = digits:sub(1, 1) == "-" and "-" or ""
	if sign ~= "" then digits = digits:sub(2) end
	local formatted = digits:reverse():gsub("(%d%d%d)", "%1,"):reverse():gsub("^,", "")
	return sign .. formatted
end
local function quality(entry)
	if entry.minimum_ql == entry.maximum_ql then
		return tostring(entry.maximum_ql)
	end
	return entry.minimum_ql .. "–" .. entry.maximum_ql
end
local function number_column(id, title, width, text)
	return {
		id = id, title = title, width = width, minimum = width, maximum = width,
		resizable = false, kind = "custom", template = "number.xml",
		create = function(cell)
			cell.value = ui.find(cell.root, "value")
		end,
		update = function() end,
		text = text,
	}
end
local function icon_column()
	return {
		id = "icon", title = "", width = 32, minimum = 32, maximum = 32,
		resizable = false, kind = "custom", template = "icon.xml",
		create = function(cell)
			cell.image = ui.find(cell.root, "item_icon")
		end,
		update = function(cell, entry)
			ui.icon(cell.image, entry and entry.icon or 0)
			ui.content(cell.image, entry ~= nil)
		end,
	}
end
local function make_table(host, orders)
	local columns = {
		icon_column(),
		{
			id = "name", title = "Item", width = 1600, maximum = 1600, minimum = orders and 160 or 320,
			text = function(entry) return entry.name end,
			-- Modern Market: orders with something to collect sort first.
			value = orders and function(entry) return (order_ready(entry) and "0" or "1") .. string.lower(entry.name) end or nil,
		},
	}
	if orders then
		columns[2].kind, columns[2].template = "custom", "order_item.xml"
		columns[2].create = function(cell)
			cell.name = ui.find(cell.root, "item_name")
			cell.state = ui.find(cell.root, "item_state")
			cell.collect = ui.find(cell.root, "row_collect")
		end
		columns[2].update = function(cell, entry)
			if not entry then return end
			ui.text(cell.name, entry.name)
			local ready = {}
			if entry.pending > 0 then ready[#ready + 1] = entry.pending .. (entry.pending == 1 and " item" or " items") end
			if tonumber(entry.credits) > 0 then ready[#ready + 1] = credits(entry.credits) .. " cr" end
			local state = #ready > 0 and "Ready: " .. table.concat(ready, " + ") or
				(entry.open > 0 and "Waiting for matches" or "Complete · collect to close")
			ui.text(cell.state, "QL " .. quality(entry) .. " · " .. state)
			-- Modern Market: gold when ready, with a Collect button on the row.
			local is_ready = order_ready(entry)
			ui.text_color(cell.state, is_ready and GOLD or DIM)
			ui.visible(cell.collect, is_ready)
			if is_ready then
				ui.bind(cell.collect, entry.token)
				ui.action(cell.collect, "game.market.collect", entry.token, "left")
				ui.enabled(cell.collect, not busy)
			end
		end
		columns[#columns + 1] = number_column("open", "Open", 38, function(entry)
			return tostring(entry.open)
		end)
		columns[#columns + 1] = number_column("price", "Credits/unit", 100, function(entry)
			return credits(entry.price)
		end)
	else
		columns[#columns + 1] = number_column("ql", "QL", 62, quality)
		columns[#columns + 1] = number_column("quantity", "Stack", 54, function(entry)
			return entry.kind == "inventory" and tostring(entry.quantity) or "—"
		end)
		columns[#columns + 1] = number_column("buys", "Buy offers", 70, function(entry)
			return entry.kind == "search" and tostring(entry.buy_offers) or "—"
		end)
		columns[#columns + 1] = number_column("sells", "Sell offers", 70, function(entry)
			return entry.kind == "search" and tostring(entry.sell_offers) or "—"
		end)
	end
	local result = Table.create({
		host = view(host), fit_columns = true, columns = columns, row_height = orders and 56 or 44,
		preference = "market_" .. host, default_sort = orders and "name" or "",
		binding = function(entry) return entry.token end,
		action = "game.market.choose",
		selected = function(entry) return selected ~= nil and selected.token == entry.token end,
		enabled = function() return not busy end,
		tooltip = function(entry) return entry.name .. " · QL " .. quality(entry) end,
	})
	tables[#tables + 1] = result
	return result
end
local buys = make_table("buy_orders", true)
local sells = make_table("sell_orders", true)
local results = make_table("results", false)
local function show(value)
	page = value
	if value == "history" or value == "trends" then selected = nil end
	if value == "trends" then source = "trends" end
	ui.visible(view("orders_page"), value == "orders")
	ui.visible(view("results_page"), value == "results")
	ui.visible(view("offer_page"), value == "offer")
	ui.visible(view("search_controls"), value == "orders" or value == "results")
	if filters then filters:visible(value == "orders" or value == "results") end
	if research then research:show_page(value) end
	ui.visible(view("order_selection"), value == "orders" and selected ~= nil)
	ui.selected(view("home_button"), value == "orders")
	ui.selected(view("browse_button"), value == "results" and source == "search")
	ui.selected(view("inventory_button"), value == "results" and source == "inventory")
	ui.selected(view("history_button"), value == "history")
	ui.selected(view("trends_button"), value == "trends")
	ui.publish("page", value)
end
local function clear_selection()
	selected = nil
	ui.visible(view("order_selection"), false)
	ui.visible(view("confirm_cancel"), false)
	ui.visible(view("keep_order"), false)
	ui.visible(view("cancel_order"), true)
end
local function browse(index)
	if busy then return end
	clear_selection()
	source = "search"
	game.market.browse(category, index or 0)
end
local function order_buttons()
	local order = selected and (selected.kind == "buy" or selected.kind == "sell")
	ui.enabled(view("collect_order"), not busy and order and
		(selected.pending > 0 or tonumber(selected.credits) > 0 or selected.open == 0) or false)
	ui.enabled(view("cancel_order"), not busy and order and selected.open > 0 or false)
	ui.enabled(view("confirm_cancel"), not busy and order and selected.open > 0 or false)
end
local function offer_total()
	local selling = selected and selected.kind == "inventory"
	local price = math.tointeger(tonumber(price_text) or -1)
	local count = selling and selected.quantity or math.tointeger(tonumber(quantity_text) or -1)
	local valid = price_text:match("^%d+$") and price and price >= 0 and count and count >= 1
		and (selling or quantity_text:match("^%d+$") and count <= 9999)
		and (price == 0 or count <= math.maxinteger // price)
	if valid then
		local label = selling and "Maximum payout: " or "Maximum cost: "
		ui.text(view("offer_total"), label .. credits(tostring(price * count)) .. " credits")
	else
		ui.text(view("offer_total"), "Enter a quantity and a unit price in whole credits.")
	end
	ui.enabled(view("create_offer"), not busy and valid and selected ~= nil or false)
end
local function reprice_estimate()
	local price = math.tointeger(tonumber(reprice_text) or -1)
	local order = selected and (selected.kind == "buy" or selected.kind == "sell")
	local valid = order and selected.open > 0 and reprice_text:match("^%d+$") and price and price >= 0 and price <= 1000000000
	ui.enabled(view("reprice_order"), not busy and valid and tostring(price) ~= selected.price or false)
	if not valid then
		ui.text(view("reprice_estimate"), "Enter a whole-credit unit price. Only unmatched units are repriced.")
		return
	end
	local message = "Applies to " .. selected.open .. " open units. Price changes reset time priority."
	if selected.kind == "buy" then
		local delta = (price - tonumber(selected.price)) * selected.open
		if delta > 0 then message = credits(delta) .. " more credits will be held. " .. message
		elseif delta < 0 then message = credits(-delta) .. " credits will be returned to collect. " .. message end
	end
	ui.text(view("reprice_estimate"), message)
end
local function set_price(value)
	price_text = value
	ui.text(view("price"), value)
	offer_total()
end
for _, name in ipairs({ "query", "search_min", "search_max", "minimum", "maximum", "quantity", "price", "reprice" }) do
	game.market.field(name, view(name))
end
ui.on_text_changed(view("price"), function(text)
	price_text = text
	offer_total()
end)
ui.on_text_changed(view("quantity"), function(text)
	quantity_text = text
	offer_total()
end)
ui.on_text_changed(view("reprice"), function(text)
	reprice_text = text
	reprice_estimate()
end)
for _, name in ipairs({ "minimum", "maximum" }) do
	ui.on_text_changed(view(name), function(text)
		if name == "minimum" then minimum_text = text else maximum_text = text end
		ui.text(view("suggestion"), "Updating suggested price…")
		game.market.draft_changed()
	end)
end
ui.on_click(view("home_button"), function()
	if not busy then game.market.orders() end
end)
ui.on_click(view("browse_button"), function()
	if busy then return end
	clear_selection()
	source = "search"
	results:clear()
	ui.text(view("results_heading"), "Find an item")
	ui.text(view("results_empty"), "Search by name or choose a category.")
	ui.visible(view("results_empty"), true)
	ui.visible(view("paging"), false)
	show("results")
end)
ui.on_click(view("inventory_button"), function()
	if not busy then game.market.inventory() end
end)
ui.on_click(view("search_button"), function() browse(0) end)
ui.on_click(view("history_button"), function()
	if not busy then game.market.history() end
end)
ui.on_click(view("trends_button"), function()
	if not busy then game.market.trends() end
end)
for _, name in ipairs({ "offer_details_button", "order_details_button" }) do
	ui.on_click(view(name), function()
		if not busy then research:open("details", selected) end
	end)
end
for _, name in ipairs({ "offer_depth_button", "order_depth_button" }) do
	ui.on_click(view(name), function()
		if not busy then research:open("levels", selected) end
	end)
end
for _, value in ipairs({ "all", "weapon", "armor", "implant", "nano", "other" }) do
	ui.on_click(view("category_" .. value), function()
		if busy then return end
		category = value == "all" and "" or value
		filters:before_category(category)
		for _, candidate in ipairs({ "all", "weapon", "armor", "implant", "nano", "other" }) do
			ui.selected(view("category_" .. candidate), candidate == value)
		end
		browse(0)
	end)
end
ui.on_click(view("previous_button"), function() browse(math.max(0, page_index - 1)) end)
ui.on_click(view("next_button"), function() browse(page_index + 1) end)
ui.on_click(view("back_button"), function()
	if not busy then
		game.market.leave_offer()
		show(source == "trends" and "trends" or "results")
	end
end)
ui.on_click(view("refresh_button"), function()
	if busy then return end
	game.market.options()
	if page == "orders" then game.market.orders()
	elseif page == "offer" then game.market.draft_changed()
	elseif page == "research" then research:refresh()
	elseif page == "history" then game.market.history()
	elseif page == "trends" then game.market.trends()
	elseif source == "inventory" then game.market.inventory()
	else browse(page_index) end
end)
ui.on_click(view("cancel_order"), function()
	if busy then return end
	ui.visible(view("cancel_order"), false)
	ui.visible(view("confirm_cancel"), true)
	ui.visible(view("keep_order"), true)
end)
ui.on_click(view("keep_order"), function()
	ui.visible(view("cancel_order"), true)
	ui.visible(view("confirm_cancel"), false)
	ui.visible(view("keep_order"), false)
end)
function market_rows(kind, index, count, entries)
	clear_selection()
	if kind == "orders" then
		local buy_entries, sell_entries = {}, {}
		for _, entry in ipairs(entries) do
			local target = entry.kind == "buy" and buy_entries or sell_entries
			target[#target + 1] = entry
		end
		buys:show(buy_entries)
		sells:show(sell_entries)
		-- Modern Market: what's ready to collect across all orders.
		local ready_orders, items, cash = 0, 0, 0
		for _, entry in ipairs(entries) do
			if order_ready(entry) then
				ready_orders = ready_orders + 1
				items = items + entry.pending
				cash = cash + (tonumber(entry.credits) or 0)
			end
		end
		local parts = {}
		if items > 0 then parts[#parts + 1] = items .. (items == 1 and " item" or " items") end
		if cash > 0 then parts[#parts + 1] = credits(math.tointeger(cash) or math.floor(cash)) .. " cr" end
		ui.text(view("orders_summary"), ready_orders == 0 and (#entries == 0 and "No orders yet" or "Nothing to collect · " .. #entries .. " orders open") or
			(ready_orders .. (ready_orders == 1 and " order" or " orders") .. " ready to collect" .. (#parts > 0 and " · " .. table.concat(parts, " + ") or "")))
		ui.text_color(view("orders_summary"), ready_orders > 0 and GOLD or "#E8ECF1")
		ui.text(view("buy_heading"), "Buy orders · " .. #buy_entries)
		ui.text(view("sell_heading"), "Sell orders · " .. #sell_entries)
		ui.visible(view("buy_empty"), #buy_entries == 0)
		ui.visible(view("sell_empty"), #sell_entries == 0)
		show("orders")
	else
		source, page_index, total = kind, index, count
		results:show(entries)
		ui.text(view("results_heading"), kind == "inventory" and "Sell from main inventory" or "Item search · " .. count .. " results")
		ui.text(view("results_empty"), kind == "inventory" and "No eligible items in your main inventory." or "No items match. Try another name, category or QL range.")
		ui.visible(view("results_empty"), #entries == 0)
		ui.visible(view("paging"), kind == "search")
		local first = #entries == 0 and 0 or index * 20 + 1
		local last = #entries == 0 and 0 or index * 20 + #entries
		ui.text(view("page_range"), first .. "–" .. last .. " of " .. count)
		ui.enabled(view("previous_button"), index > 0)
		ui.enabled(view("next_button"), (index + 1) * 20 < count)
		show("results")
	end
end
function market_select(entry)
	selected = entry
	if entry.kind == "buy" or entry.kind == "sell" then
		buys:show(buys.entries)
		sells:show(sells.entries)
		ui.text(view("order_details"), entry.name .. " · QL " .. quality(entry) .. " · " .. entry.open .. "/" .. entry.quantity ..
			" open at " .. credits(entry.price) .. " credits/unit\nReady to collect: " .. entry.pending .. " items and " .. credits(entry.credits) .. " credits.")
		ui.visible(view("cancel_order"), true)
		ui.visible(view("confirm_cancel"), false)
		ui.visible(view("keep_order"), false)
		for _, action in ipairs({ { "collect_order", "game.market.collect" }, { "confirm_cancel", "game.market.cancel" } }) do
			ui.bind(view(action[1]), entry.token)
			ui.action(view(action[1]), action[2], entry.token, "left")
		end
		reprice_text = entry.price
		ui.text(view("reprice"), reprice_text)
		ui.bind(view("reprice_order"), entry.token)
		ui.action(view("reprice_order"), "game.market.reprice", entry.token, "left")
		ui.visible(view("reprice_row"), entry.open > 0)
		show("orders")
		order_buttons()
		reprice_estimate()
		return
	end
	local buying = entry.kind == "search"
	ui.icon(view("offer_icon"), entry.icon)
	ui.content(view("offer_icon"), true)
	ui.text(view("offer_name"), entry.name)
	ui.tooltip(view("offer_name"), entry.name)
	ui.text(view("offer_details"), buying and "Available QL " .. quality(entry) or "QL " .. quality(entry) .. " · entire stack of " .. entry.quantity)
	ui.visible(view("buy_fields"), buying)
	minimum_text, maximum_text = tostring(entry.minimum_ql), tostring(entry.maximum_ql)
	ui.text(view("minimum"), minimum_text)
	ui.text(view("maximum"), maximum_text)
	ui.text(view("back_button"), source == "trends" and "Back to trends" or "Back to results")
	quantity_text = "1"
	ui.text(view("quantity"), quantity_text)
	ui.text(view("suggestion"), "Loading suggested price…")
	ui.text(view("price_label"), buying and "Most you will pay per unit (credits)" or "Least you will accept per unit (credits)")
	ui.text(view("offer_hint"), buying and
		"Credits are held when you place the offer. Matching items and unused credits wait in your order until you collect." or
		"The entire stack is held when listed. Sales match automatically; collect the credits from your order. Cancel to reclaim unsold items.")
	ui.text(view("create_offer"), buying and "Place buy offer" or "List entire stack for sale")
	ui.bind(view("create_offer"), 1)
	ui.action(view("create_offer"), buying and "game.market.buy" or "game.market.sell", 1, "left")
	show("offer")
	set_price("")
	offer_market_reset()
end
function market_price(minimum, maximum)
	ui.text(view("suggestion"), "Suggested: " .. credits(minimum) .. (minimum ~= maximum and "–" .. credits(maximum) or "") .. " credits/unit")
	if price_text == "" then set_price(maximum) end
	if page == "offer" then offer_market_request() end -- Modern Market: depth follows the draft
end
function market_status(message, loading)
	busy = loading
	ui.text(view("market_status"), message)
	ui.enabled(view("navigation"), not busy)
	ui.enabled(view("search_controls"), not busy)
	ui.enabled(view("filter_host"), not busy)
	ui.enabled(view("order_selection"), not busy)
	ui.enabled(view("offer_details_button"), not busy)
	ui.enabled(view("offer_depth_button"), not busy)
	if research then research:busy(busy) end
	ui.enabled(view("back_button"), not busy)
	for _, list in ipairs(tables) do list:show(list.entries) end
	ui.enabled(view("previous_button"), not busy and page_index > 0)
	ui.enabled(view("next_button"), not busy and (page_index + 1) * 20 < total)
	order_buttons()
	offer_total()
	reprice_estimate()
	ui.publish("busy", tostring(busy))
	if not busy and offer_market_pending and page == "offer" then offer_market_request() end
end
function market_open()
	busy = false
	clear_selection()
	buys:clear()
	sells:clear()
	results:clear()
	show("orders")
end
function market_research_status(section, message, loading)
	if section == "price" then ui.text(view("suggestion"), message)
	elseif section == "options" then filters:status(message)
	else research:status(section, message) end
end
-- ------------------------------------------------------------------ Modern Market: offer panel
-- The item page loads market depth by itself (whenever the suggested price updates) and
-- shows highest buyer / lowest seller / last sale, one-click prices, and what is for sale at
-- every QL (click a row to use its QL and price).
local offer_quick = {}
local function offer_set_quick(index, label, value)
	local button = view("quick_" .. index)
	offer_quick[index] = value
	ui.visible(button, value ~= nil)
	if value ~= nil then
		ui.text(button, label .. " · " .. credits(value))
		ui.tooltip(button, "Set the unit price to " .. credits(value) .. " credits")
	end
end
local function offer_pick(entry)
	if not selected then return end
	if selected.kind == "search" then
		if entry.minimum_ql < selected.minimum_ql or entry.maximum_ql > selected.maximum_ql then
			ui.text(view("offer_market_status"), "That quality is outside this item's available range.")
			return
		end
		minimum_text, maximum_text = tostring(entry.minimum_ql), tostring(entry.maximum_ql)
		ui.text(view("minimum"), minimum_text)
		ui.text(view("maximum"), maximum_text)
		game.market.draft_changed()
	end
	set_price(entry.price)
end
local offer_table = Table.create({
	host = view("offer_ql_table"), fit_columns = true, row_height = 26, default_sort = "",
	preference = "market_offer_ql",
	columns = {
		{ id = "ql", title = "QL", width = 1600, maximum = 1600, minimum = 60, text = quality },
		number_column("price", "Lowest/unit", 110, function(entry) return credits(entry.price) end),
		number_column("quantity", "Units", 56, function(entry) return tostring(entry.quantity) end),
		number_column("count", "Offers", 52, function(entry) return tostring(entry.count) end),
	},
	binding = function(entry) return entry.token or 0 end,
	activate = offer_pick,
	tooltip = function(entry) return "QL " .. quality(entry) .. " · " .. credits(entry.price) .. " credits/unit · click to use" end,
})
offer_market_pending = false
function offer_market_request()
	if busy then
		offer_market_pending = true
		return
	end
	offer_market_pending = false
	if not game.market.research("depth", 0) then offer_market_pending = true end
end
function offer_market_reset()
	ui.text(view("offer_market_summary"), "Loading market…")
	ui.text(view("offer_market_status"), "")
	for index = 1, 3 do offer_set_quick(index, "", nil) end
	offer_table:clear()
end
local function offer_market_show(entries)
	local sides = { ask = {}, bid = {}, ask_ql = {}, sale = {} }
	for _, entry in ipairs(entries) do
		if sides[entry.side] then table.insert(sides[entry.side], entry) end
	end
	local ask, bid = sides.ask[1], sides.bid[1]
	local sale = sides.sale[#sides.sale] -- arrives oldest first
	local function price(entry) return entry and credits(entry.price) .. " cr" or "—" end
	ui.text(view("offer_market_summary"), "Lowest seller " .. price(ask) .. " · Highest buyer " .. price(bid) ..
		"\nLast sale " .. price(sale) .. "  (QL " .. minimum_text .. "–" .. maximum_text .. ")")
	local buying = selected and selected.kind == "search"
	local ask_price = ask and math.tointeger(tonumber(ask.price))
	local bid_price = bid and math.tointeger(tonumber(bid.price))
	local sale_price = sale and math.tointeger(tonumber(sale.price))
	if buying then
		offer_set_quick(1, "Lowest seller", ask_price)
		offer_set_quick(2, "Outbid buyers", bid_price and bid_price + 1)
	else
		offer_set_quick(1, "Undercut", ask_price and math.max(0, ask_price - 1))
		offer_set_quick(2, "Highest buyer", bid_price)
	end
	offer_set_quick(3, "Last sale", sale_price)
	offer_table:show(sides.ask_ql, sides.ask_ql)
	ui.text(view("offer_ql_heading"), "For sale by QL · " .. #sides.ask_ql)
	ui.text(view("offer_market_status"), #sides.ask_ql == 0 and "Nobody is selling this item right now." or "")
end
for index = 1, 3 do
	ui.on_click(view("quick_" .. index), function()
		if not busy and offer_quick[index] then set_price(tostring(offer_quick[index])) end
	end)
end

filters = Filters.create({
	view = view, search = browse,
	category = function(value)
		category = value
		for _, key in ipairs({ "all", "weapon", "armor", "implant", "nano", "other" }) do
			ui.selected(view("category_" .. key), key == (value == "" and "all" or value))
		end
	end,
})
research = Research.create({
	view = view, show = show, credits = credits, quality = quality,
	number_column = number_column, icon_column = icon_column,
	own_price = function()
		if selected and (selected.kind == "buy" or selected.kind == "sell") then return selected.price end
		return price_text
	end,
	range = function()
		if selected and selected.kind == "search" then return minimum_text, maximum_text end
		return selected and selected.minimum_ql or 1, selected and selected.maximum_ql or 1
	end,
	pick_quality = function(entry)
		if not selected or selected.kind ~= "search" then return end
		if entry.minimum_ql < selected.minimum_ql or entry.maximum_ql > selected.maximum_ql then
			ui.text(view("depth_status"), "That quality is outside this item's available range.")
			return
		end
		minimum_text, maximum_text = tostring(entry.minimum_ql), tostring(entry.maximum_ql)
		ui.text(view("minimum"), minimum_text)
		ui.text(view("maximum"), maximum_text)
		set_price(entry.price)
		show("offer")
		game.market.draft_changed()
	end,
})
-- research.lua defines market_depth when the research view is created (above); the item
-- page listens in too.
local research_depth = market_depth
function market_depth(minimum, maximum, days, entries)
	research_depth(minimum, maximum, days, entries)
	if page == "offer" then offer_market_show(entries) end
end
frame = Window.create({
	title = "Global Market Interface", content = content, width = 1000, height = 720,
	template = Theme.WINDOW_TEMPLATE,
	horizontal = "center", vertical = "center",
	layout = function(window, width, height)
		width, height = math.max(940, math.min(1600, width)), math.max(660, math.min(1200, height))
		ui.limits(window.root, 940, 660, 1600, 1200)
		ui.request_size(window.root, width, height)
		window:fit_title(width, true)
		window:fit_content(width, height)
		local inner = width - 27
		ui.size(view("buy_panel"), (inner - 12) / 2, -1)
		ui.size(view("sell_panel"), (inner - 12) / 2, -1)
		buys:set_width((inner - 12) / 2)
		sells:set_width((inner - 12) / 2)
		results:set_width(inner)
		offer_table:set_width(math.max(200, inner - 24 - 500 - 18))
		research:resize(inner)
	end,
})
ui.root(frame.root)
ui.selected(view("category_all"), true)
ui.tooltip(view("search_min"), "Optional. Leave blank for any minimum quality.")
ui.tooltip(view("search_max"), "Optional. Leave blank for any maximum quality.")
show("orders")
