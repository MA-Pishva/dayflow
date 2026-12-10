--!nonstrict
-- lib/ui_onboarding.luau
-- Google account manager: signed-in account cards, keyring banner, and collapsible OAuth client settings.

local theme = require("./theme.luau")
local uiAvatar = require("./ui_avatar.luau")
local typography = require("./typography.luau")

local M = {}

local SUCCESS_STYLE = { fill = "#E6F4EA", fg = "#0D652D" }

local function pill(text, fill, fg)
  return ui.row({
    fill = fill,
    radius = theme.radius.pill,
    paddingH = theme.space.sm,
    paddingV = 2,
    align = "center",
  }, {
    typography.label({
      text = text,
      fontSize = typography.size.labelMd,
      fontWeight = "medium",
      color = fg,
      maxLines = 1,
    }),
  })
end

local function renderAccountRow(acct, busy, props)
  local email = tostring(acct.email or "")
  local title = uiAvatar.displayName(acct)
  local isActive = (acct.active == true)
  local needsReauth = (acct.needs_reauth == true)

  local nameRow = {
    typography.label({
      text = title,
      fontSize = typography.size.titleMd,
      fontWeight = "bold",
      color = theme.colors.onSurface,
      maxLines = 1,
    }),
  }
  if needsReauth then
    table.insert(nameRow, pill(
      noctalia.tr("auth.expired_badge"),
      theme.colors.errorContainer,
      theme.colors.onErrorContainer
    ))
  elseif isActive then
    table.insert(nameRow, pill(
      noctalia.tr("auth.active_badge"),
      theme.colors.primaryContainer,
      theme.colors.onPrimaryContainer
    ))
  end

  local infoItems = {
    ui.row({ gap = theme.space.sm, align = "center" }, nameRow),
    typography.label({
      text = email,
      fontSize = typography.size.bodySm,
      color = theme.colors.onSurfaceVariant,
      maxLines = 2,
    }),
  }

  local actionBtns = {}
  if needsReauth then
    table.insert(actionBtns, ui.button({
      text = noctalia.tr("auth.reverify_account"),
      glyph = "login",
      variant = "primary",
      controlSize = "sm",
      enabled = not busy,
      onClick = function()
        props.onReauthAccount(email)
      end,
    }))
  elseif isActive then
    table.insert(actionBtns, ui.button({
      text = noctalia.tr("auth.current"),
      variant = "secondary",
      controlSize = "sm",
      enabled = false,
    }))
    table.insert(actionBtns, ui.button({
      glyph = "refresh",
      variant = "ghost",
      controlSize = "sm",
      tooltip = noctalia.tr("auth.refresh_token"),
      enabled = not busy,
      onClick = props.onRefreshToken,
    }))
  else
    table.insert(actionBtns, ui.button({
      text = noctalia.tr("auth.switch_account"),
      variant = "secondary",
      controlSize = "sm",
      enabled = not busy,
      onClick = function()
        props.onSwitchAccount(email)
      end,
    }))
  end

  table.insert(actionBtns, ui.button({
    text = noctalia.tr("auth.sign_out_account"),
    variant = "ghost",
    controlSize = "sm",
    enabled = not busy,
    onClick = function()
      props.onSignOutAccount(email)
    end,
  }))

  return ui.row({
    fill = theme.colors.surface,
    radius = theme.radius.md,
    paddingH = theme.space.compact,
    paddingV = 10,
    gap = theme.space.compact,
    align = "center",
  }, {
    uiAvatar.circle(acct, 44),
    ui.column({ gap = 2, align = "stretch", flexGrow = 1 }, infoItems),
    ui.row({ gap = 2, align = "center" }, actionBtns),
  })
end

function M.view(props)
  local status = props.status or {}
  local keyringOk = status.keyringAvailable ~= false
  local connected = status.connected == true
  local hasClientId = status.hasClientId == true
  local hasDriveScope = status.hasDriveScope == true
  local hasKeepScope = status.hasKeepScope == true
  local busy = props.busy == true
  local accounts = if type(status.accounts) == "table" then status.accounts else {}
  local showClientForm = (not hasClientId) or (props.showAdvancedOAuth == true)

  local children = {
    ui.column({
      gap = theme.space.compact,
      padding = theme.space.compact,
      radius = theme.radius.lg,
      fill = theme.colors.surfaceContainerLow,
      align = "stretch",
    }, {
      ui.row({ gap = theme.space.sm, align = "center" }, {
        ui.button({
          text = noctalia.tr("panel.back"),
          glyph = "arrow-left",
          variant = "ghost",
          controlSize = "sm",
          enabled = keyringOk and not busy,
          onClick = props.onSignIn,
        }),
        ui.column({ gap = 1, flexGrow = 1, align = "stretch" }, {
          typography.label({
            text = noctalia.tr("auth.heading"),
            fontSize = typography.size.headlineLg,
            fontWeight = "bold",
            color = theme.colors.onSurface,
            maxLines = 1,
          }),
          typography.label({
            text = noctalia.tr("auth.description"),
            fontSize = typography.size.bodySm,
            color = theme.colors.onSurfaceVariant,
            maxLines = 2,
          }),
        }),
      }),
      ui.row({
        fill = if keyringOk then SUCCESS_STYLE.fill else theme.colors.errorTint,
        radius = theme.radius.md,
        paddingH = theme.space.compact,
        paddingV = 8,
        gap = theme.space.sm,
        align = "center",
      }, {
        ui.glyph({
          name = if keyringOk then "check" else "alert-circle",
          size = 14,
          color = if keyringOk then SUCCESS_STYLE.fg else theme.colors.error,
        }),
        typography.label({
          text = if keyringOk then noctalia.tr("auth.keyring_ok") else noctalia.tr("auth.keyring_missing"),
          fontSize = typography.size.bodySm,
          color = if keyringOk then SUCCESS_STYLE.fg else theme.colors.error,
          maxLines = 3,
          flexGrow = 1,
        }),
      }),
    }),
  }

  if busy and type(status.authUrl) == "string" and status.authUrl ~= "" then
    local pendingUrl = status.authUrl
    table.insert(children, ui.column({
      gap = theme.space.xs,
      padding = theme.space.md,
      radius = theme.radius.lg,
      fill = theme.colors.primaryTint,
      align = "stretch",
    }, {
      typography.label({
        text = "Complete Google sign-in in your browser:",
        fontSize = 12,
        fontWeight = "bold",
        color = theme.colors.primary,
      }),
      ui.row({ gap = theme.space.sm, align = "center" }, {
        ui.button({
          text = "Open in Browser",
          glyph = "external-link",
          variant = "primary",
          controlSize = "sm",
          onClick = function()
            if props.onOpenAuthUrl then props.onOpenAuthUrl(pendingUrl) end
          end,
        }),
        ui.button({
          text = "Copy Link",
          glyph = "copy",
          variant = "secondary",
          controlSize = "sm",
          onClick = function()
            if props.onCopyText then props.onCopyText(pendingUrl) end
          end,
        }),
      }),
    }))
  end

  if type(props.feedbackError) == "string" and props.feedbackError ~= "" then
    table.insert(children, ui.row({
      fill = theme.colors.errorTint,
      radius = theme.radius.md,
      padding = theme.space.compact,
      gap = theme.space.sm,
      align = "center",
    }, {
      ui.glyph({ name = "alert-circle", size = 16, color = theme.colors.error }),
      typography.label({
        text = props.feedbackError,
        fontSize = 12,
        color = theme.colors.error,
        maxLines = 4,
        flexGrow = 1,
      }),
      ui.button({
        text = noctalia.tr("auth.copy_error_details"),
        glyph = "copy",
        variant = "ghost",
        controlSize = "sm",
        onClick = function()
          if props.onCopyText then props.onCopyText(props.feedbackError) end
        end,
      }),
    }))
  end

  if #accounts > 0 then
    local acctCardItems = {
      typography.label({
        text = noctalia.tr("auth.accounts_heading"),
        fontSize = typography.size.headlineMd,
        fontWeight = "bold",
        color = theme.colors.onSurface,
      }),
    }
    for _, acct in ipairs(accounts) do
      if type(acct) == "table" and type(acct.email) == "string" and acct.email ~= "" then
        table.insert(acctCardItems, renderAccountRow(acct, busy, props))
      end
    end
    if connected and not hasDriveScope then
      table.insert(acctCardItems, typography.label({
        text = noctalia.tr("auth.drive_scope_missing"),
        fontSize = typography.size.bodySm,
        color = theme.colors.secondary,
        maxLines = 3,
      }))
    end
    if connected and not hasKeepScope then
      table.insert(acctCardItems, typography.label({
        text = noctalia.tr("auth.keep_scope_missing"),
        fontSize = 11,
        color = theme.colors.secondary,
        maxLines = 4,
      }))
    end

    local footerBtns = {}
    if #accounts > 1 then
      if props.confirmDisconnect then
        table.insert(footerBtns, ui.button({
          text = noctalia.tr("auth.confirm_sign_out_all"),
          glyph = "logout",
          variant = "primary",
          controlSize = "sm",
          enabled = not busy,
          onClick = props.onSignOutAll,
        }))
        table.insert(footerBtns, ui.button({
          text = noctalia.tr("auth.cancel"),
          variant = "ghost",
          controlSize = "sm",
          enabled = not busy,
          onClick = props.onCancelDisconnect,
        }))
      else
        table.insert(footerBtns, ui.button({
          text = noctalia.tr("auth.sign_out_all"),
          glyph = "logout",
          variant = "ghost",
          controlSize = "sm",
          enabled = not busy,
          onClick = props.onAskDisconnect,
        }))
      end
    end
    if #footerBtns > 0 then
      table.insert(acctCardItems, ui.row({ gap = theme.space.sm, align = "center" }, footerBtns))
    end

    table.insert(children, ui.column({
      gap = theme.space.compact,
      padding = theme.space.compact,
      radius = theme.radius.lg,
      fill = theme.colors.surfaceContainerLow,
      align = "stretch",
    }, acctCardItems))
  elseif hasClientId then
    table.insert(children, ui.column({
      gap = theme.space.sm,
      padding = theme.space.compact,
      radius = theme.radius.lg,
      fill = theme.colors.surfaceContainerLow,
      align = "stretch",
    }, {
      ui.button({
        text = if busy then noctalia.tr("auth.signing_in") else noctalia.tr("auth.sign_in"),
        glyph = "login",
        variant = "primary",
        controlSize = "sm",
        enabled = keyringOk and not busy,
        onClick = props.onSignIn,
      }),
    }))
  end

  if not showClientForm then
    table.insert(children, ui.column({
      padding = theme.space.compact,
      radius = theme.radius.lg,
      fill = theme.colors.surfaceContainerLow,
      align = "stretch",
    }, {
      ui.row({ gap = theme.space.sm, align = "center" }, {
        ui.glyph({ name = "key", size = 15, color = theme.colors.primary }),
        typography.label({
          text = noctalia.tr("auth.oauth_settings_toggle"),
          fontSize = typography.size.headlineMd,
          fontWeight = "bold",
          color = theme.colors.onSurface,
          flexGrow = 1,
        }),
        ui.button({
          glyph = "chevron-down",
          variant = "ghost",
          controlSize = "sm",
          tooltip = noctalia.tr("auth.oauth_settings_toggle"),
          onClick = props.onToggleAdvancedOAuth,
        }),
      }),
    }))
    return ui.scroll({ height = 540, flexGrow = 1, fill = true }, {
      ui.column({ gap = theme.space.compact, align = "stretch", paddingH = 2 }, children),
    })
  end

  local oauthSectionItems = {
    ui.row({ gap = theme.space.sm, align = "center" }, {
      ui.glyph({ name = "key", size = 15, color = theme.colors.primary }),
      typography.label({
        text = noctalia.tr("auth.oauth_settings_toggle"),
        fontSize = typography.size.headlineMd,
        fontWeight = "bold",
        color = theme.colors.onSurface,
        flexGrow = 1,
      }),
    }),
  }
  if hasClientId then
    table.insert(oauthSectionItems[1], ui.button({
      glyph = "chevron-up",
      variant = "ghost",
      controlSize = "sm",
      tooltip = noctalia.tr("auth.cancel"),
      onClick = props.onToggleAdvancedOAuth,
    }))
  end

  table.insert(oauthSectionItems, typography.label({
    text = noctalia.tr("auth.oauth_settings_hint"),
    fontSize = typography.size.bodySm,
    color = theme.colors.onSurfaceVariant,
    maxLines = 2,
  }))
  table.insert(oauthSectionItems, typography.label({
    text = noctalia.tr("auth.client_id_label"),
    fontSize = 12,
    fontWeight = "medium",
    color = theme.colors.onSurface,
    maxLines = 1,
  }))
  table.insert(oauthSectionItems, ui.input({
    key = "cid_" .. tostring(props.clientIdKey or 0),
    value = props.clientIdSeed or "",
    placeholder = noctalia.tr("auth.client_id_placeholder"),
    onChange = props.onClientIdChange,
  }))

  local secretRow = {
    typography.label({
      text = noctalia.tr("auth.client_secret_label"),
      fontSize = 12,
      fontWeight = "medium",
      color = theme.colors.onSurface,
      flexGrow = 1,
      maxLines = 2,
    }),
  }
  if status.hasClientSecret == true then
    table.insert(secretRow, pill(noctalia.tr("auth.client_secret_saved_short"), SUCCESS_STYLE.fill, SUCCESS_STYLE.fg))
  end
  table.insert(oauthSectionItems, ui.row({ gap = theme.space.sm, align = "center" }, secretRow))
  table.insert(oauthSectionItems, ui.input({
    key = "csec_" .. tostring(props.clientSecretKey or 0),
    value = "",
    placeholder = noctalia.tr("auth.client_secret_placeholder"),
    password = true,
    onChange = props.onClientSecretChange,
  }))

  local cfgBtns = {
    ui.button({
      text = noctalia.tr("auth.save_secret"),
      glyph = "check",
      variant = "secondary",
      controlSize = "sm",
      enabled = keyringOk and not busy,
      onClick = props.onSaveSecret,
    }),
  }
  if #accounts == 0 and not hasClientId then
    table.insert(cfgBtns, 1, ui.button({
      text = if busy then noctalia.tr("auth.signing_in") else noctalia.tr("auth.sign_in"),
      glyph = "login",
      variant = "primary",
      controlSize = "sm",
      enabled = keyringOk and not busy,
      onClick = props.onSignIn,
    }))
  end
  table.insert(oauthSectionItems, ui.row({ gap = theme.space.sm, align = "center" }, cfgBtns))

  table.insert(children, ui.column({
    gap = theme.space.compact,
    padding = theme.space.compact,
    radius = theme.radius.lg,
    fill = theme.colors.surfaceContainerLow,
    align = "stretch",
  }, oauthSectionItems))

  return ui.scroll({ height = 540, flexGrow = 1, fill = true }, {
    ui.column({ gap = theme.space.compact, align = "stretch", paddingH = 2 }, children),
  })
end

return M
