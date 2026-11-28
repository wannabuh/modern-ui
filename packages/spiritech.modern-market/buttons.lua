-- Modern Market: buttons are flat stacked views (fill + a TextView "button_label") so they
-- read as buttons; the built-in logic sets captions with ui.text(button, ...), so route
-- those calls to the button's label. Loaded before the built-in scripts.
local raw_text = ui.text
ui.text = function(view, value, ...)
	local ok, label = pcall(ui.find, view, "button_label")
	if ok and label and label ~= 0 and label ~= view then
		return raw_text(label, value, ...)
	end
	return raw_text(view, value, ...)
end
