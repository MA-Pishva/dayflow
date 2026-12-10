--!nonstrict
-- lib/ui_nav.luau
-- Shared Dayflow header, account controls, sync status, and section tabs.

local theme = require("./theme.luau")
local uiAvatar = require("./ui_avatar.luau")
local typography = require("./typography.luau")

local M = {}

local STATUS_META = {
  not_connected = { icon = "unlink", tint = theme.colors.surfacePill, fg = theme.colors.onSurfaceVariant },
  syncing = { icon = "refresh", tint = theme.colors.primaryTint, fg = theme.colors.primary },
  synced = { icon = "check", tint = theme.colors.primaryTint, fg = theme.colors.primary },
  offline = { icon = "wifi-off", tint = theme.colors.errorTint, fg = theme.colors.error },
  error = { icon = "alert-circle", tint = theme.colors.errorTint, fg = theme.colors.error },
}

function M.header(props)
  local stateKey = props.statusKey or "not_connected"
  local meta = STATUS_META[stateKey] or STATUS_META.not_connected
  local statusText = noctalia.tr("status." .. stateKey)
  if type(props.syncAge) == "string" and props.syncAge ~= "" and (stateKey == "synced" or stateKey == "offline") then
    statusText = statusText .. " · " .. props.syncAge
  end

  local activeAcct = props.activeAccount
  local accountControl
  if type(activeAcct) == "table" and type(activeAcct.email) == "string" and activeAcct.email ~= "" then
    accountControl = ui.row({ gap = 6, align = "center" }, {
      uiAvatar.circle(activeAcct, 28),
      ui.button({
        text = uiAvatar.displayName(activeAcct),
        variant = if props.accountOpen then "secondary" else "ghost",
        controlSize = "sm",
        tooltip = activeAcct.email,
        onClick = props.onToggleAccount,
      }),
    })
  else
    accountControl = ui.button({
      glyph = "user",
      variant = if props.accountOpen then "secondary" else "ghost",
      controlSize = "sm",
      tooltip = noctalia.tr("panel.account"),
      onClick = props.onToggleAccount,
    })
  end

  return ui.row({ align = "center", gap = theme.space.sm }, {
    ui.row({ align = "center", gap = theme.space.sm, flexGrow = 1 }, {
      ui.row({
        fill = theme.colors.primary,
        radius = theme.radius.sm,
        padding = 6,
        align = "center",
      }, {
        ui.glyph({ name = "calendar", size = 18, color = theme.colors.onPrimary }),
      }),
      ui.column({ gap = 2, align = "stretch" }, {
        typography.label({
          text = noctalia.tr("title"),
          fontSize = 15,
          fontWeight = "bold",
          color = theme.colors.onSurface,
          maxLines = 1,
        }),
        typography.label({
          text = "Noctalia Shell",
          fontSize = 10,
          color = theme.colors.onSurfaceVariant,
          maxLines = 1,
        }),
      }),
      ui.row({
        fill = meta.tint,
        radius = theme.radius.pill,
        paddingH = 8,
        paddingV = 3,
        gap = 4,
        align = "center",
      }, {
        ui.glyph({ name = meta.icon, size = 12, color = meta.fg }),
        typography.label({
          text = statusText,
          fontSize = 11,
          fontWeight = "medium",
          color = meta.fg,
          maxLines = 1,
        }),
      }),
    }),
    accountControl,
    ui.button({
      glyph = "refresh",
      variant = "ghost",
      controlSize = "sm",
      tooltip = noctalia.tr("panel.refresh"),
      enabled = not (props.busy == true),
      onClick = props.onRefresh,
    }),
    ui.button({
      glyph = "x",
      variant = "ghost",
      controlSize = "sm",
      tooltip = noctalia.tr("panel.close"),
      onClick = props.onClose,
    }),
  })
end

function M.tabs(props)
  local active = props.activeTab or "calendar"
  local items = {
    { id = "calendar", icon = "calendar", label = noctalia.tr("tabs.calendar") },
    { id = "tasks", icon = "checkbox", label = noctalia.tr("tabs.tasks") },
    { id = "notes", icon = "sticky-note", label = noctalia.tr("tabs.notes") },
  }
  local buttons = {}
  for _, tab in ipairs(items) do
    local isSelected = (active == tab.id)
    table.insert(buttons, ui.button({
      text = tab.label,
      glyph = tab.icon,
      variant = if isSelected then "secondary" else "ghost",
      controlSize = "sm",
      flexGrow = 1,
      onClick = function()
        if props.onSelectTab then
          props.onSelectTab(tab.id)
        end
      end,
    }))
  end

  return ui.row({
    fill = theme.colors.surfaceCard,
    radius = theme.radius.md,
    padding = theme.space.xs,
    gap = theme.space.xs,
    align = "center",
  }, buttons)
end

return M
