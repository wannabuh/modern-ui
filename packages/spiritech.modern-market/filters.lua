ui.define("market.filters", function()
	local Filters = {}

	function Filters.create(options)
		local self = { values = {}, menus = {}, anchors = {}, expanded = false, eligible = true }
		local root = ui.load("filters.xml")
		local host = options.view("filter_host")
		ui.add(host, root)
		local function field(key)
			return ui.find(root, "filter_" .. key)
		end
		local categories = { weapon = true, armor = true, implant = true, nano = true, other = true }
		local keys = { "profession", "faction", "profession_items", "sort", "sub", "hands", "damage", "stat" }
		game.market.field("level", ui.find(root, "level"))
		local function set(key, value, label)
			self.values[key] = value
			game.market.filter(key, value)
			ui.text(field(key), label or (key == "sort" and "Default" or "Any"))
			ui.tooltip(field(key), label or "Any")
			for _, entry in ipairs(self.menus) do
				if entry.key == key then
					ui.menu.checked(entry.anchor, entry.index, entry.value == value)
				end
			end
		end
		local function choice(anchor, key, value, label)
			local index = ui.menu.add(anchor, label, (self.values[key] or "") == value, function()
				set(key, value, label)
				if key == "sub" then
					options.search(0)
				end
			end)
			self.menus[#self.menus + 1] = { anchor = anchor, index = index, key = key, value = value }
		end
		local function clear(key)
			ui.menu.clear(field(key))
			local retained = {}
			for _, entry in ipairs(self.menus) do
				if entry.key ~= key then
					retained[#retained + 1] = entry
				end
			end
			self.menus = retained
			choice(field(key), key, "", key == "sort" and "Default" or "Any")
		end
		function self:visible(eligible)
			self.eligible = eligible
			ui.visible(host, eligible and self.expanded)
		end
		function self:before_category(category)
			set("sub", "")
			local item_type = self.values.profession_items
			if (item_type == "crystals" and category ~= "nano") or (item_type == "symbiants" and category ~= "implant") then
				set("profession_items", "")
			end
		end
		function self:status(message)
			ui.text(ui.find(root, "filter_status"), message .. " Use Refresh to retry loading filter choices.")
		end
		ui.on_click(options.view("filters_button"), function()
			self.expanded = not self.expanded
			ui.text(options.view("filters_button"), self.expanded and "Hide filters" or "Filters…")
			self:visible(self.eligible)
		end)
		ui.on_click(ui.find(root, "reset_filters"), function()
			for _, key in ipairs(keys) do
				if key ~= "sub" then
					set(key, "")
				end
			end
			ui.text(ui.find(root, "level"), "")
			ui.text(options.view("search_min"), "")
			ui.text(options.view("search_max"), "")
			options.search(0)
		end)
		function market_options(entries)
			for _, key in ipairs(keys) do
				if key ~= "sub" then
					clear(key)
				end
			end
			for _, anchor in ipairs(self.anchors) do
				ui.destroy(anchor)
			end
			self.anchors = {}
			local stat_groups = {}
			for _, entry in ipairs(entries) do
				local anchor = field(entry.key)
				if entry.key == "stat" then
					anchor = stat_groups[entry.group]
					if not anchor then
						anchor = ui.load("menu_anchor.xml")
						ui.add(root, anchor)
						self.anchors[#self.anchors + 1] = anchor
						stat_groups[entry.group] = anchor
						ui.menu.submenu(field("stat"), entry.group, anchor)
					end
				end
				choice(anchor, entry.key, entry.value, entry.label)
			end
			ui.text(ui.find(root, "filter_status"), "Choose filters, then Search. Blank QL and level fields include any.")
		end
		function market_facets(category, entries)
			options.category(category)
			clear("sub")
			for _, entry in ipairs(entries) do
				if entry.kind == "sub" then
					choice(field("sub"), "sub", entry.key, entry.key .. " · " .. entry.count)
				elseif categories[entry.key] then
					ui.tooltip(options.view("category_" .. entry.key), entry.count .. " matching items")
				end
			end
		end
		clear("sub")
		return self
	end

	return Filters
end)
