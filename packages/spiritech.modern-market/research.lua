ui.define("market.research", function()
	local Table = ui.require("core.table")
	local Research = {}
	local page_size = 40

	function Research.create(options)
		local self = {
			mode = "details", page = 0, requirements = {}, modifiers = {}, depth = {},
			history = {}, trends = {}, trend = "quantity", depth_days = 30, trend_days = 0, quality_text = "1",
			details_loaded = false, depth_loaded = false,
		}
		local root = ui.load("research.xml")
		ui.add(options.view("market_pages"), root)
		local function view(name)
			return ui.find(root, name)
		end
		local lists = {}
		local function text_column(id, title, minimum, text)
			return { id = id, title = title, width = 1600, maximum = 1600, minimum = minimum, text = text }
		end
		local function fixed_text(id, title, width, text)
			local column = text_column(id, title, width, text)
			column.width, column.maximum, column.resizable = width, width, false
			return column
		end
		local function numeric(id, title, width, value, flexible)
			local column = options.number_column(id, title, width, value)
			if flexible then
				column.width, column.maximum = 1600, 1600
			end
			return column
		end
		local function create(name, columns, activate, action, icon_rows, selected)
			local result = Table.create({
				host = view(name .. "_table"), columns = columns, fit_columns = true,
				row_height = icon_rows and 44 or 30, default_sort = "", preference = "market_" .. name,
				binding = function(entry) return entry.token or 0 end,
				activate = activate, action = action, selected = selected,
				tooltip = function(entry)
					return entry.description or entry.text or entry.name or
						(options.quality(entry) .. " · " .. options.credits(entry.price) .. " credits/unit")
				end,
			})
			lists[name] = result
			return result
		end
		create("requirements", {
			fixed_text("action", "Action", 100, function(entry) return entry.action end),
			text_column("text", "Requirement", 180, function(entry) return entry.text end),
		})
		create("modifiers", { text_column("text", "Modifier", 220, function(entry) return entry.text end) })
		for _, side in ipairs({ "asks", "bids" }) do
			create(side, {
				numeric("price", "Credits/unit", 100, function(entry) return options.credits(entry.price) end, true),
				numeric("quantity", "Units", 80, function(entry) return tostring(entry.quantity) end),
				numeric("count", "Offers", 60, function(entry) return tostring(entry.count) end),
			}, nil, nil, false, function(entry)
				local buying = self.entry and (self.entry.kind == "search" or self.entry.kind == "buy")
				return entry.side == (buying and "bid" or "ask") and entry.price == options.own_price()
			end)
		end
		for _, side in ipairs({ "ask_quality", "bid_quality" }) do
			create(side, {
				text_column("ql", "QL", 70, options.quality),
				numeric("price", "Best credits/unit", 110, function(entry) return options.credits(entry.price) end),
				numeric("quantity", "Units", 70, function(entry) return tostring(entry.quantity) end),
				numeric("count", "Offers", 50, function(entry) return tostring(entry.count) end),
			}, function(entry)
				if self.entry and self.entry.kind == "search" then
					options.pick_quality(entry)
				end
			end)
		end
		create("sales", {
			text_column("date", "When (UTC)", 180, function(entry) return entry.date end),
			numeric("price", "Credits/unit", 160, function(entry) return options.credits(entry.price) end),
			numeric("quantity", "Units sold", 100, function(entry) return tostring(entry.quantity) end),
		})
		create("history", {
			fixed_text("date", "When (UTC)", 150, function(entry) return entry.date end),
			fixed_text("event", "Event", 140, function(entry) return entry.event end),
			text_column("item", "Item", 120, function(entry) return entry.name ~= "" and entry.name or "—" end),
			fixed_text("listing", "Order", 60, function(entry) return entry.listing end),
			text_column("description", "Details", 240, function(entry) return entry.description end),
		}, function(entry)
			ui.text(view("history_selection"), entry.date .. " UTC · " .. entry.event .. " · " .. entry.name .. "\n" .. entry.description)
		end)
		local trend_columns = {
			options.icon_column(),
			text_column("name", "Item", 220, function(entry) return entry.name end),
			fixed_text("ql", "QL", 74, options.quality),
			numeric("quantity", "Wanted", 90, function(entry) return options.credits(entry.quantity) end),
			numeric("price", "Best bid/unit", 130, function(entry) return options.credits(entry.price) end),
			numeric("count", "Offers", 70, function(entry) return tostring(entry.count) end),
		}
		create("trends", trend_columns, nil, "game.market.choose", true)
		local function slice(entries)
			local result = {}
			for index = self.page * page_size + 1, math.min((self.page + 1) * page_size, #entries) do
				result[#result + 1] = entries[index]
			end
			return result
		end
		local function rows(name, entries)
			local visible = slice(entries)
			lists[name]:show(visible, visible)
		end
		function self:render()
			local active = self.mode
			local count = 0
			for _, mode in ipairs({ "details", "levels", "quality", "sales" }) do
				ui.visible(view(mode .. "_body"), active == mode)
				ui.selected(view("research_" .. mode .. "_tab"), active == mode)
			end
			ui.visible(view("details_controls"), active == "details")
			ui.visible(view("depth_status"), active ~= "details")
			ui.visible(view("depth_summary"), active ~= "details")
			local used = {}
			local function show(name, entries)
				used[name] = true
				count = math.max(count, #entries)
				rows(name, entries)
			end
			if active == "details" then
				show("requirements", self.requirements)
				show("modifiers", self.modifiers)
				ui.text(view("research_scope"), self.details_loaded and "Requirements and modifiers at QL " .. self.resolved_quality or "Choose a quality level and Preview.")
				ui.text(view("requirements_heading"), "Requirements · " .. #self.requirements)
				ui.text(view("modifiers_heading"), "Modifies while worn or wielded · " .. #self.modifiers)
			elseif active == "levels" then
				show("asks", self.depth.ask or {})
				show("bids", self.depth.bid or {})
				local buying = self.entry and (self.entry.kind == "search" or self.entry.kind == "buy")
				local own = options.own_price()
				ui.text(view("research_scope"), "Open offers overlapping QL " .. (self.minimum or "—") .. "–" .. (self.maximum or "—") ..
					" · " .. (buying and "Your bid: " or "Your ask: ") .. (own ~= "" and options.credits(own) or "—") .. " credits/unit")
			elseif active == "quality" then
				show("ask_quality", self.depth.ask_ql or {})
				show("bid_quality", self.depth.bid_ql or {})
				local hint = self.entry and self.entry.kind == "search" and " · select a row to use its QL and price in your offer" or ""
				ui.text(view("research_scope"), "All qualities on the market, including outside your offer range" .. hint)
			else
				show("sales", self.depth.sale or {})
				ui.text(view("research_scope"), "Latest completed sales within QL " .. (self.minimum or "—") .. "–" .. (self.maximum or "—") .. " · last " .. self.depth_days .. " days · UTC")
			end
			for name, list in pairs(lists) do
				if name ~= "history" and name ~= "trends" and not used[name] then
					list:clear()
				end
			end
			ui.text(view("research_empty"), count > 0 and "" or
				(active == "details" and (self.details_loaded and "No requirements or worn modifiers at this QL." or "Item details have not loaded yet.") or
				(self.depth_loaded and "No offers or completed sales in this view." or "Market depth has not loaded yet.")))
			local pages = math.max(1, math.ceil(count / page_size))
			ui.text(view("research_page_range"), "Page " .. (self.page + 1) .. " of " .. pages .. " · up to " .. page_size .. " rows per side")
			ui.enabled(view("research_previous"), self.page > 0)
			ui.enabled(view("research_next"), (self.page + 1) * page_size < count)
		end
		function self:refresh()
			self.requested_quality = self.quality_text
			local quality = self.quality_text:match("^%d+$") and tonumber(self.quality_text) or 0
			game.market.research(self.mode == "details" and "details" or "depth", quality)
		end
		local function tab(mode)
			self.mode, self.page = mode, 0
			self:render()
			if (mode == "details" and not self.details_loaded) or (mode ~= "details" and not self.depth_loaded) then
				self:refresh()
			end
		end
		function self:open(mode, entry)
			if not entry then return end
			local minimum, maximum = options.range()
			local key = tostring(entry.token) .. ":" .. minimum .. ":" .. maximum
			if self.context ~= key then
				self.context = key
				self.requirements, self.modifiers, self.depth = {}, {}, {}
				self.details_loaded, self.depth_loaded = false, false
				self.quality_text = tostring(maximum)
				ui.text(view("research_quality"), self.quality_text)
			end
			self.entry = entry
			ui.text(view("research_name"), entry.name)
			ui.tooltip(view("research_name"), entry.name)
			ui.enabled(view("research_quality"), entry.kind ~= "inventory")
			options.show("research")
			tab(mode)
		end
		function self:show_page(value)
			ui.visible(root, value == "research" or value == "history" or value == "trends")
			for _, name in ipairs({ "research", "history", "trends" }) do
				ui.visible(view(name .. "_page"), name == value)
			end
		end
		function self:status(section, message)
			if section == "details" or section == "depth" then
				ui.text(view(section .. "_status"), message)
			end
		end
		function self:busy(value)
			ui.enabled(root, not value)
		end
		function self:resize(width)
			for name, list in pairs(lists) do
				local half = name == "requirements" or name == "modifiers" or name == "asks" or name == "bids" or name == "ask_quality" or name == "bid_quality"
				if half then ui.size(view(name .. "_panel"), (width - 12) / 2, -1) end
				list:set_width(half and (width - 12) / 2 or width)
			end
		end
		ui.on_text_changed(view("research_quality"), function(text) self.quality_text = text end)
		ui.on_click(view("preview_details"), function() self:refresh() end)
		ui.on_click(view("research_back"), function()
			options.show(self.entry and (self.entry.kind == "buy" or self.entry.kind == "sell") and "orders" or "offer")
		end)
		for _, mode in ipairs({ "details", "levels", "quality", "sales" }) do
			ui.on_click(view("research_" .. mode .. "_tab"), function() tab(mode) end)
		end
		ui.on_click(view("research_previous"), function()
			self.page = math.max(0, self.page - 1)
			self:render()
		end)
		ui.on_click(view("research_next"), function()
			self.page = self.page + 1
			self:render()
		end)
		function market_details(quality, requirements, modifiers)
			self.resolved_quality, self.requirements, self.modifiers = quality, requirements, {}
			self.details_loaded, self.page = true, 0
			for _, line in ipairs(modifiers) do
				self.modifiers[#self.modifiers + 1] = { text = line }
			end
			if self.quality_text == self.requested_quality then
				self.quality_text = tostring(quality)
				ui.text(view("research_quality"), self.quality_text)
			end
			ui.text(view("details_status"), "Loaded for QL " .. quality)
			self:render()
		end
		function market_depth(minimum, maximum, days, entries)
			self.minimum, self.maximum, self.depth_days = minimum, maximum, days
			self.depth, self.depth_loaded, self.page = {}, true, 0
			for _, entry in ipairs(entries) do
				self.depth[entry.side] = self.depth[entry.side] or {}
				local target = self.depth[entry.side]
				if entry.side == "sale" then
					table.insert(target, 1, entry)
				else
					target[#target + 1] = entry
				end
			end
			local bid = self.depth.bid and self.depth.bid[1]
			local ask = self.depth.ask and self.depth.ask[1]
			local sale = self.depth.sale and self.depth.sale[1]
			local gap = bid and ask and tostring(tonumber(ask.price) - tonumber(bid.price)) or nil
			local function price(value) return value and options.credits(value) .. " cr" or "—" end
			ui.text(view("depth_summary"), "Highest buyer: " .. price(bid and bid.price) .. " · Lowest seller: " .. price(ask and ask.price) ..
				" · Gap: " .. price(gap) .. " · Last sale: " .. price(sale and sale.price))
			ui.text(view("depth_status"), "Aggregated public offers; no buyer or seller identities are shown.")
			self:render()
		end
		function market_history(entries)
			self.history = entries
			lists.history:show(entries, entries)
			ui.text(view("history_heading"), "Your market history · " .. #entries .. " events")
			ui.text(view("history_selection"), #entries == 0 and "No market activity yet." or "Select an event to read its full details.")
			options.show("history")
		end
		local function show_trends(kind)
			self.trend = kind
			local entries = self.trends[kind] or {}
			trend_columns[4].title = kind == "sold" and "Sold" or "Wanted"
			trend_columns[5].title = kind == "sold" and "Average/unit" or "Best bid/unit"
			trend_columns[6].title = kind == "sold" and "Trades" or "Offers"
			lists.trends:headings()
			lists.trends:show(entries, entries)
			ui.text(view("trend_scope"), kind == "sold" and "Completed trades in the last " .. self.trend_days .. " days · ranked by units sold" or
				(kind == "quantity" and "Open buy orders · ranked by units wanted" or "Open buy orders · ranked by highest bid per unit"))
			ui.text(view("trends_empty"), #entries > 0 and "" or (kind == "sold" and "No completed trades in this window." or "No open buy offers."))
			for _, mode in ipairs({ "quantity", "price", "sold" }) do
				ui.selected(view("trend_" .. mode), mode == kind)
			end
		end
		for _, mode in ipairs({ "quantity", "price", "sold" }) do
			ui.on_click(view("trend_" .. mode), function() show_trends(mode) end)
		end
		function market_trends(days, entries)
			self.trend_days, self.trends = days, {}
			for _, entry in ipairs(entries) do
				self.trends[entry.list] = self.trends[entry.list] or {}
				local target = self.trends[entry.list]
				target[#target + 1] = entry
			end
			show_trends(self.trend)
			options.show("trends")
		end
		return self
	end

	return Research
end)
