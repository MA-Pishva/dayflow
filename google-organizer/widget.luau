--!nonstrict
-- Bar widget entry: displays the Dayflow icon and toggles its panel.

local function render()
  local status = noctalia.state.get("organizer_status")
  local stateKey = if type(status) == "table" and type(status.state) == "string" then status.state else "not_connected"
  barWidget.setGlyph("calendar")
  barWidget.setTooltip(`{noctalia.tr("widget.tooltip")} ({noctalia.tr("status." .. stateKey)})`)
end

noctalia.state.watch("organizer_status", function()
  render()
end)

render()

function onClick()
  noctalia.togglePanel("pishvatir_404/google-organizer:organizer")
end
