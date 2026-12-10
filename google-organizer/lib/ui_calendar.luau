--!nonstrict
-- lib/ui_calendar.luau
-- Calendar tab UI: Month/Week/Day/Upcoming views, search, Drive attachments, Meet, guests, and Event editor.

local dates = require("./dates.luau")
local theme = require("./theme.luau")
local typography = require("./typography.luau")

local M = {}

local VIEW_MODES = {
  { id = "month", labelKey = "calendar.views.month" },
  { id = "week", labelKey = "calendar.views.week" },
  { id = "day", labelKey = "calendar.views.day" },
  { id = "upcoming", labelKey = "calendar.views.upcoming" },
}

local RECURRENCE_CHOICES = {
  { value = "NONE", labelKey = "calendar.recurrence_options.none" },
  { value = "DAILY", labelKey = "calendar.recurrence_options.daily" },
  { value = "WEEKLY", labelKey = "calendar.recurrence_options.weekly" },
  { value = "MONTHLY", labelKey = "calendar.recurrence_options.monthly" },
  { value = "YEARLY", labelKey = "calendar.recurrence_options.yearly" },
}

local FALLBACK_COLORS = {
  { id = "1", name = "Lavender", background = theme.colors.primary },
  { id = "2", name = "Sage", background = theme.colors.success },
  { id = "3", name = "Grape", background = theme.colors.tertiary },
  { id = "4", name = "Flamingo", background = theme.colors.error },
  { id = "5", name = "Banana", background = theme.colors.warning },
  { id = "6", name = "Tangerine", background = theme.colors.secondary },
  { id = "7", name = "Peacock", background = theme.colors.primaryContainer },
  { id = "8", name = "Graphite", background = theme.colors.onSurfaceVariant },
  { id = "9", name = "Blueberry", background = theme.colors.secondaryContainer },
  { id = "10", name = "Basil", background = theme.colors.tertiaryContainer },
  { id = "11", name = "Tomato", background = theme.colors.errorTint },
}

local REMINDER_PRESETS = {
  { minutes = 0, label = "At time of event" },
  { minutes = 10, label = "10 minutes before" },
  { minutes = 15, label = "15 minutes before" },
  { minutes = 30, label = "30 minutes before" },
  { minutes = 60, label = "1 hour before" },
  { minutes = 540, label = "On the day at 9 AM" },
  { minutes = 1440, label = "1 day before" },
  { minutes = 10080, label = "1 week before" },
}

local function resolvePalette(eventColors)
  if type(eventColors) == "table" and #eventColors > 0 then
    return eventColors
  end
  return FALLBACK_COLORS
end

local function colorHexById(palette, colorId)
  if type(colorId) ~= "string" or colorId == "" then
    return ""
  end
  for _, c in ipairs(palette) do
    if tostring(c.id) == colorId and type(c.background) == "string" then
      return c.background
    end
  end
  return ""
end

local function filterEvents(events, selectedCalId, searchQuery)
  local q = if type(searchQuery) == "string" then noctalia.string.trim(searchQuery):lower() else ""
  local out = {}
  for _, ev in ipairs(events or {}) do
    if selectedCalId == "" or ev.calendar_id == selectedCalId then
      if q == "" then
        table.insert(out, ev)
      else
        local s = tostring(ev.summary or ""):lower()
        local d = tostring(ev.description or ""):lower()
        local l = tostring(ev.location or ""):lower()
        if s:find(q, 1, true) or d:find(q, 1, true) or l:find(q, 1, true) then
          table.insert(out, ev)
        end
      end
    end
  end
  return out
end

local function eventsOnDate(events, targetDate)
  local out = {}
  for _, ev in ipairs(events) do
    if dates.eventOccursOn(ev, targetDate) then
      table.insert(out, ev)
    end
  end
  return out
end

local function eventTimeLabel(ev)
  if ev.is_all_day then
    return noctalia.tr("calendar.all_day")
  end
  return string.format("%s - %s", ev.start_time or "", ev.end_time or "")
end

local function renderEventCard(ev, props, showDate)
  local isConfirming = (props.confirmDeleteEventId == ev.id)
  local isBirthday = (ev.event_type == "birthday")
  local metaParts = { eventTimeLabel(ev) }
  if showDate and type(ev.start_date) == "string" then
    table.insert(metaParts, 1, dates.shortDayLabel(ev.start_date))
  end
  if isBirthday then
    table.insert(metaParts, noctalia.tr("calendar.birthday_badge"))
  elseif type(ev.calendar_summary) == "string" and ev.calendar_summary ~= "" then
    table.insert(metaParts, ev.calendar_summary)
  end
  if type(ev.attendees) == "table" and #ev.attendees > 0 then
    table.insert(metaParts, tostring(#ev.attendees) .. " " .. noctalia.tr("calendar.guests_suffix"))
  end

  local titleRow = {}
  local swatchHex = if type(ev.color_hex) == "string" and ev.color_hex ~= "" then ev.color_hex else ""
  if swatchHex ~= "" then
    table.insert(titleRow, ui.row({ fill = swatchHex, radius = theme.radius.pill, padding = 4 }, {}))
  end
  if isBirthday then
    table.insert(titleRow, ui.glyph({ name = "gift", size = 14, color = theme.colors.secondary }))
  end
  table.insert(titleRow, typography.label({
    text = ev.summary or "(No title)",
    fontSize = 13,
    fontWeight = "bold",
    color = theme.colors.onSurface,
    flexGrow = 1,
    maxLines = 2,
  }))

  local infoChildren = {
    ui.row({ gap = 6, align = "center" }, titleRow),
    typography.label({
      text = table.concat(metaParts, "  ·  "),
      fontSize = 11,
      color = theme.colors.primary,
      maxLines = 1,
    }),
  }

  if ev.has_meet == true and type(ev.hangout_link) == "string" and ev.hangout_link ~= "" then
    table.insert(infoChildren, ui.row({ gap = 6, align = "center" }, {
      ui.button({
        text = noctalia.tr("calendar.join_meet"),
        glyph = "video",
        variant = "secondary",
        controlSize = "sm",
        onClick = function()
          if props.onOpenUrl then
            props.onOpenUrl(ev.hangout_link)
          end
        end,
      }),
    }))
  end

  if type(ev.attachments) == "table" and #ev.attachments > 0 then
    for _, att in ipairs(ev.attachments) do
      if type(att.file_url) == "string" and att.file_url ~= "" then
        local targetLink = att.file_url
        table.insert(infoChildren, ui.row({ gap = 4, align = "center" }, {
          ui.button({
            text = tostring(att.title or "Drive attachment"),
            glyph = "paperclip",
            variant = "ghost",
            controlSize = "sm",
            onClick = function()
              if props.onOpenUrl then
                props.onOpenUrl(targetLink)
              end
            end,
          }),
        }))
      end
    end
  end

  if type(ev.location) == "string" and ev.location ~= "" then
    table.insert(infoChildren, ui.row({ gap = 4, align = "center" }, {
      ui.glyph({ name = "map-pin", size = 12, color = theme.colors.onSurfaceVariant }),
      typography.label({
        text = ev.location,
        fontSize = 11,
        color = theme.colors.onSurfaceVariant,
        maxLines = 1,
        flexGrow = 1,
      }),
    }))
  end

  if type(ev.description) == "string" and ev.description ~= "" then
    table.insert(infoChildren, typography.label({
      text = ev.description,
      fontSize = 11,
      color = theme.colors.onSurfaceVariant,
      maxLines = 2,
    }))
  end

  local actionControls
  if isConfirming then
    actionControls = ui.row({ gap = 4, align = "center" }, {
      ui.button({
        text = noctalia.tr("calendar.confirm_delete"),
        variant = "primary",
        controlSize = "sm",
        enabled = not props.busy,
        onClick = function()
          props.onConfirmDelete(ev)
        end,
      }),
      ui.button({
        text = noctalia.tr("calendar.cancel"),
        variant = "ghost",
        controlSize = "sm",
        onClick = props.onCancelDelete,
      }),
    })
  else
    local rowBtns = {}
    if type(ev.reminders) == "table" and #ev.reminders > 0 then
      table.insert(rowBtns, ui.glyph({ name = "bell", size = 13, color = theme.colors.onSurfaceVariant }))
    end
    if ev.is_recurring then
      table.insert(rowBtns, ui.glyph({ name = "repeat", size = 13, color = theme.colors.secondary }))
    end
    table.insert(rowBtns, ui.button({
      glyph = "edit",
      variant = "ghost",
      controlSize = "sm",
      tooltip = noctalia.tr("calendar.edit"),
      enabled = not props.busy,
      onClick = function()
        props.onEditEvent(ev)
      end,
    }))
    table.insert(rowBtns, ui.button({
      glyph = "trash",
      variant = "ghost",
      controlSize = "sm",
      tooltip = noctalia.tr("calendar.delete"),
      enabled = not props.busy,
      onClick = function()
        props.onAskDelete(ev)
      end,
    }))
    actionControls = ui.row({ gap = 2, align = "center" }, rowBtns)
  end

  return ui.row({
    fill = theme.colors.surfaceCard,
    radius = theme.radius.sm,
    paddingH = 10,
    paddingV = 8,
    gap = 8,
    align = "center",
  }, {
    ui.column({ gap = 3, align = "stretch", flexGrow = 1 }, infoChildren),
    actionControls,
  })
end

local function renderAttachmentsSection(ed, props, formItems)
  table.insert(formItems, typography.label({
    text = noctalia.tr("calendar.fields.attachments"),
    fontSize = 11,
    color = theme.colors.onSurfaceVariant,
  }))

  local attached = ed.attachments or {}
  for idx, att in ipairs(attached) do
    local currentIdx = idx
    local targetLink = tostring(att.file_url or "")
    table.insert(formItems, ui.row({
      fill = theme.colors.surface,
      radius = theme.radius.sm,
      paddingH = 8,
      paddingV = 4,
      gap = theme.space.xs,
      align = "center",
    }, {
      ui.glyph({ name = "paperclip", size = 13, color = theme.colors.primary }),
      typography.label({
        text = tostring(att.title or "Drive attachment"),
        fontSize = 11,
        color = theme.colors.onSurface,
        flexGrow = 1,
        maxLines = 1,
      }),
      ui.button({
        glyph = "external-link",
        variant = "ghost",
        controlSize = "sm",
        onClick = function()
          if targetLink ~= "" and props.onOpenUrl then
            props.onOpenUrl(targetLink)
          end
        end,
      }),
      ui.button({
        glyph = "x",
        variant = "ghost",
        controlSize = "sm",
        onClick = function()
          table.remove(ed.attachments, currentIdx)
          props.onRefreshEditor()
        end,
      }),
    }))
  end

  table.insert(formItems, ui.row({ gap = theme.space.xs, align = "center" }, {
    ui.button({
      text = noctalia.tr("calendar.fields.add_drive_attachment"),
      glyph = "paperclip",
      variant = if props.drivePickerOpen then "secondary" else "ghost",
      controlSize = "sm",
      enabled = not props.busy,
      onClick = props.onToggleDrivePicker,
    }),
  }))

  if props.drivePickerOpen == true then
    local pickerItems = {
      ui.row({ gap = theme.space.xs, align = "center" }, {
        ui.input({
          key = "drive_q_" .. tostring(ed.seedKey) .. "_" .. tostring(props.driveSearchKey or 0),
          value = props.driveSearchQuery or "",
          placeholder = noctalia.tr("calendar.fields.drive_search_placeholder"),
          flexGrow = 1,
          onChange = props.onDriveQueryChange,
        }),
        ui.button({
          text = noctalia.tr("calendar.fields.drive_search_btn"),
          glyph = "search",
          variant = "secondary",
          controlSize = "sm",
          enabled = not props.busy,
          onClick = props.onSearchDrive,
        }),
        ui.button({
          glyph = "x",
          variant = "ghost",
          controlSize = "sm",
          onClick = props.onCloseDrivePicker,
        }),
      }),
    }

    local files = props.driveFiles or {}
    if #files == 0 then
      table.insert(pickerItems, typography.label({
        text = noctalia.tr("calendar.fields.drive_no_files"),
        fontSize = 11,
        color = theme.colors.onSurfaceVariant,
      }))
    else
      for _, f in ipairs(files) do
        local fileObj = f
        table.insert(pickerItems, ui.row({ gap = 6, align = "center" }, {
          ui.glyph({ name = "file", size = 13, color = theme.colors.secondary }),
          typography.label({
            text = tostring(fileObj.title or fileObj.file_id or ""),
            fontSize = 11,
            color = theme.colors.onSurface,
            flexGrow = 1,
            maxLines = 1,
          }),
          ui.button({
            text = noctalia.tr("calendar.fields.attach_file"),
            variant = "primary",
            controlSize = "sm",
            onClick = function()
              if ed.attachments == nil then ed.attachments = {} end
              local exists = false
              for _, existing in ipairs(ed.attachments) do
                if existing.file_url == fileObj.file_url then
                  exists = true
                  break
                end
              end
              if not exists then
                table.insert(ed.attachments, {
                  file_id = fileObj.file_id or "",
                  file_url = fileObj.file_url,
                  title = fileObj.title or "Drive attachment",
                  mime_type = fileObj.mime_type or "",
                })
              end
              props.onRefreshEditor()
            end,
          }),
        }))
      end
    end

    table.insert(formItems, ui.column({
      gap = 6,
      padding = theme.space.sm,
      radius = theme.radius.sm,
      fill = theme.colors.surface,
      align = "stretch",
    }, pickerItems))
  end
end

local function renderGuestsAndScheduleSection(ed, props, formItems)
  table.insert(formItems, typography.label({
    text = noctalia.tr("calendar.fields.guests"),
    fontSize = 11,
    color = theme.colors.onSurfaceVariant,
  }))

  table.insert(formItems, ui.row({ gap = theme.space.xs, align = "center" }, {
    ui.input({
      key = "ev_guest_" .. tostring(ed.seedKey) .. "_" .. tostring(ed.guestInputKey or 0),
      value = ed.guestInput or "",
      placeholder = noctalia.tr("calendar.fields.guest_placeholder"),
      flexGrow = 1,
      onChange = function(v)
        ed.guestInput = if type(v) == "string" then v else ""
      end,
    }),
    ui.button({
      text = noctalia.tr("calendar.fields.add_guest"),
      glyph = "plus",
      variant = "secondary",
      controlSize = "sm",
      onClick = function()
        local raw = noctalia.string.trim(ed.guestInput or "")
        if raw ~= "" then
          if ed.attendees == nil then ed.attendees = {} end
          local exists = false
          for _, a in ipairs(ed.attendees) do
            if tostring(a.email or ""):lower() == raw:lower() then
              exists = true
              break
            end
          end
          if not exists then
            table.insert(ed.attendees, { email = raw, optional = false, response_status = "needsAction" })
          end
          ed.guestInput = ""
          ed.guestInputKey = (ed.guestInputKey or 0) + 1
          props.onRefreshEditor()
        end
      end,
    }),
  }))

  local attendees = ed.attendees or {}
  for idx, att in ipairs(attendees) do
    local currentIdx = idx
    local statusTag = ""
    if att.response_status == "accepted" then
      statusTag = " · Accepted"
    elseif att.response_status == "declined" then
      statusTag = " · Declined"
    elseif att.response_status == "tentative" then
      statusTag = " · Tentative"
    end
    table.insert(formItems, ui.row({
      fill = theme.colors.surface,
      radius = theme.radius.sm,
      paddingH = 8,
      paddingV = 4,
      gap = theme.space.xs,
      align = "center",
    }, {
      ui.glyph({ name = "user", size = 13, color = theme.colors.primary }),
      typography.label({
        text = tostring(att.email or "") .. statusTag,
        fontSize = 11,
        color = theme.colors.onSurface,
        flexGrow = 1,
        maxLines = 1,
      }),
      ui.button({
        text = if att.optional then noctalia.tr("calendar.fields.guest_optional") else noctalia.tr("calendar.fields.guest_required"),
        variant = "ghost",
        controlSize = "sm",
        onClick = function()
          att.optional = not (att.optional == true)
          props.onRefreshEditor()
        end,
      }),
      ui.button({
        glyph = "x",
        variant = "ghost",
        controlSize = "sm",
        onClick = function()
          table.remove(ed.attendees, currentIdx)
          props.onRefreshEditor()
        end,
      }),
    }))
  end

  table.insert(formItems, ui.row({ gap = theme.space.xs, align = "center" }, {
    ui.button({
      text = noctalia.tr("calendar.fields.view_schedules"),
      glyph = "users",
      variant = "ghost",
      controlSize = "sm",
      enabled = not props.busy,
      onClick = props.onCheckSchedules,
    }),
  }))

  if props.freeBusy ~= nil and type(props.freeBusy.schedules) == "table" and #props.freeBusy.schedules > 0 then
    local schedRows = {
      ui.row({ align = "center", gap = theme.space.xs }, {
        typography.label({
          text = noctalia.tr("calendar.fields.schedules_heading"),
          fontSize = 11,
          fontWeight = "bold",
          color = theme.colors.primary,
          flexGrow = 1,
        }),
        ui.button({
          glyph = "x",
          variant = "ghost",
          controlSize = "sm",
          onClick = props.onDismissSchedules,
        }),
      }),
    }
    for _, sch in ipairs(props.freeBusy.schedules) do
      local stateLabel
      local stateColor = theme.colors.primary
      if sch.inaccessible == true then
        stateLabel = noctalia.tr("calendar.fields.schedule_inaccessible")
        stateColor = theme.colors.onSurfaceVariant
      elseif (tonumber(sch.busy_count) or 0) == 0 then
        stateLabel = noctalia.tr("calendar.fields.schedule_free")
      else
        local parts = {}
        for _, slot in ipairs(sch.busy or {}) do
          table.insert(parts, tostring(slot.start_time or "") .. "-" .. tostring(slot.end_time or ""))
        end
        stateLabel = "Busy: " .. table.concat(parts, ", ")
        stateColor = theme.colors.error
      end
      table.insert(schedRows, ui.row({ gap = 6, align = "center" }, {
        typography.label({
          text = tostring(sch.label or sch.id or ""),
          fontSize = 11,
          color = theme.colors.onSurface,
          flexGrow = 1,
          maxLines = 1,
        }),
        typography.label({
          text = stateLabel,
          fontSize = 11,
          fontWeight = "medium",
          color = stateColor,
          maxLines = 1,
        }),
      }))
    end
    table.insert(formItems, ui.column({
      gap = 4,
      padding = theme.space.sm,
      radius = theme.radius.sm,
      fill = theme.colors.surface,
      align = "stretch",
    }, schedRows))
  end
end

local function renderMeetSection(ed, props, formItems)
  if type(ed.hangout_link) == "string" and ed.hangout_link ~= "" then
    table.insert(formItems, ui.row({
      fill = theme.colors.primaryTint,
      radius = theme.radius.sm,
      paddingH = 8,
      paddingV = 6,
      gap = theme.space.xs,
      align = "center",
    }, {
      ui.glyph({ name = "video", size = 15, color = theme.colors.primary }),
      typography.label({
        text = ed.hangout_link,
        fontSize = 11,
        color = theme.colors.primary,
        flexGrow = 1,
        maxLines = 1,
      }),
      ui.button({
        text = noctalia.tr("calendar.join_meet"),
        variant = "secondary",
        controlSize = "sm",
        onClick = function()
          if props.onOpenUrl then
            props.onOpenUrl(ed.hangout_link)
          end
        end,
      }),
      ui.button({
        glyph = "x",
        variant = "ghost",
        controlSize = "sm",
        tooltip = noctalia.tr("calendar.fields.remove_meet"),
        onClick = function()
          ed.hangout_link = ""
          ed.add_meet = false
          ed.remove_meet = true
          props.onRefreshEditor()
        end,
      }),
    }))
  else
    table.insert(formItems, ui.row({ gap = theme.space.xs, align = "center" }, {
      ui.button({
        text = if ed.add_meet then noctalia.tr("calendar.fields.meet_pending") else noctalia.tr("calendar.fields.add_meet"),
        glyph = if ed.add_meet then "check" else "video",
        variant = if ed.add_meet then "secondary" else "ghost",
        controlSize = "sm",
        onClick = function()
          ed.add_meet = not (ed.add_meet == true)
          ed.remove_meet = false
          props.onRefreshEditor()
        end,
      }),
    }))
  end
end

local function renderRemindersSection(ed, props, formItems)
  table.insert(formItems, typography.label({
    text = noctalia.tr("calendar.fields.notifications"),
    fontSize = 11,
    color = theme.colors.onSurfaceVariant,
  }))

  local reminders = ed.reminders or {}
  if #reminders == 0 then
    table.insert(formItems, typography.label({
      text = noctalia.tr("calendar.fields.default_notifications"),
      fontSize = 11,
      color = theme.colors.onSurfaceVariant,
    }))
  else
    for idx, rem in ipairs(reminders) do
      local choices = {}
      local choiceMinutes = {}
      local selectedIdx0 = 0
      local matchedPreset = false
      for i, p in ipairs(REMINDER_PRESETS) do
        table.insert(choices, p.label)
        table.insert(choiceMinutes, p.minutes)
        if p.minutes == rem.minutes then
          selectedIdx0 = i - 1
          matchedPreset = true
        end
      end
      if not matchedPreset then
        table.insert(choices, 1, tostring(rem.minutes) .. " minutes before")
        table.insert(choiceMinutes, 1, rem.minutes)
        selectedIdx0 = 0
      end

      local currentIdx = idx
      table.insert(formItems, ui.row({ gap = theme.space.xs, align = "center" }, {
        ui.glyph({ name = "bell", size = 14, color = theme.colors.primary }),
        ui.select({
          options = choices,
          selectedIndex = selectedIdx0,
          flexGrow = 1,
          onChange = function(rawIdx)
            local pick = (tonumber(rawIdx) or 0) + 1
            if choiceMinutes[pick] ~= nil then
              rem.minutes = choiceMinutes[pick]
            end
          end,
        }),
        ui.button({
          text = if rem.method == "email" then "Email" else "Popup",
          variant = "ghost",
          controlSize = "sm",
          onClick = function()
            rem.method = if rem.method == "email" then "popup" else "email"
            props.onRefreshEditor()
          end,
        }),
        ui.button({
          glyph = "x",
          variant = "ghost",
          controlSize = "sm",
          onClick = function()
            table.remove(ed.reminders, currentIdx)
            props.onRefreshEditor()
          end,
        }),
      }))
    end
  end

  if #reminders < 5 then
    table.insert(formItems, ui.row({ align = "center" }, {
      ui.button({
        text = noctalia.tr("calendar.fields.add_notification"),
        glyph = "plus",
        variant = "ghost",
        controlSize = "sm",
        onClick = function()
          if ed.reminders == nil then ed.reminders = {} end
          local defaultMin = if ed.event_type == "birthday" then 540 else 30
          table.insert(ed.reminders, { method = "popup", minutes = defaultMin })
          props.onRefreshEditor()
        end,
      }),
    }))
  end
end

local function renderEditor(props)
  local ed = props.editor
  local isBirthday = (ed.event_type == "birthday")
  local calendars = props.calendars or {}
  local palette = resolvePalette(props.eventColors)

  local writableCalendars = {}
  for _, c in ipairs(calendars) do
    if c.access_role == "owner" or c.access_role == "writer" or c.primary then
      table.insert(writableCalendars, c)
    end
  end
  if #writableCalendars == 0 then
    table.insert(writableCalendars, { id = "primary", summary = "Primary" })
  end

  local calOptions = {}
  local selectedCalIdx0 = 0
  for i, c in ipairs(writableCalendars) do
    table.insert(calOptions, c.summary)
    if c.id == ed.calendar_id then
      selectedCalIdx0 = i - 1
    end
  end

  local recOptions = {}
  local selectedRecIdx0 = 0
  for i, r in ipairs(RECURRENCE_CHOICES) do
    table.insert(recOptions, noctalia.tr(r.labelKey))
    if r.value == ed.recurrence then
      selectedRecIdx0 = i - 1
    end
  end

  local colorOptions = { noctalia.tr("calendar.fields.default_color") }
  local colorIds = { "" }
  local selectedColorIdx0 = 0
  for _, c in ipairs(palette) do
    table.insert(colorOptions, tostring(c.id) .. " · " .. tostring(c.name))
    table.insert(colorIds, tostring(c.id))
    if tostring(c.id) == tostring(ed.color_id or "") then
      selectedColorIdx0 = #colorOptions - 1
    end
  end

  local headingText
  if ed.event_id ~= "" then
    headingText = if isBirthday then noctalia.tr("calendar.edit_birthday_title") else noctalia.tr("calendar.edit_title")
  else
    headingText = if isBirthday then noctalia.tr("calendar.create_birthday_title") else noctalia.tr("calendar.create_title")
  end

  local saveLabel = if isBirthday then noctalia.tr("calendar.save_birthday") else noctalia.tr("calendar.save")
  local primaryBtnText = if props.busy then noctalia.tr("calendar.saving") else (if props.editorConflict then noctalia.tr("sync.conflict_overwrite") else saveLabel)
  local cancelBtnText = if props.editorConflict then noctalia.tr("sync.discard_changes") else noctalia.tr("calendar.cancel")
  local primaryClick = if props.editorConflict then props.onForceSaveEditor else props.onSaveEditor

  local cardItems = {
    ui.row({ align = "center", gap = theme.space.xs }, {
      ui.glyph({ name = if isBirthday then "gift" else "calendar", size = 16, color = theme.colors.primary }),
      typography.label({
        text = headingText,
        fontSize = 14,
        fontWeight = "bold",
        color = theme.colors.onSurface,
        flexGrow = 1,
        maxLines = 1,
      }),
      ui.button({
        text = cancelBtnText,
        variant = "ghost",
        controlSize = "sm",
        enabled = not props.busy,
        onClick = props.onCancelEditor,
      }),
      ui.button({
        text = primaryBtnText,
        glyph = "check",
        variant = "primary",
        controlSize = "sm",
        enabled = not props.busy,
        onClick = primaryClick,
      }),
    }),
  }

  if ed.event_id == "" then
    table.insert(cardItems, ui.row({
      fill = theme.colors.surface,
      radius = theme.radius.sm,
      padding = theme.space.xs,
      gap = theme.space.xs,
      align = "center",
    }, {
      ui.button({
        text = noctalia.tr("create_modes.event"),
        glyph = "calendar",
        variant = if not isBirthday then "primary" else "ghost",
        controlSize = "sm",
        flexGrow = 1,
        onClick = function()
          ed.event_type = "default"
          props.onRefreshEditor()
        end,
      }),
      ui.button({
        text = noctalia.tr("create_modes.task"),
        glyph = "checkbox",
        variant = "ghost",
        controlSize = "sm",
        flexGrow = 1,
        onClick = props.onSwitchToCreateTask,
      }),
      ui.button({
        text = noctalia.tr("create_modes.birthday"),
        glyph = "gift",
        variant = if isBirthday then "primary" else "ghost",
        controlSize = "sm",
        flexGrow = 1,
        onClick = function()
          ed.event_type = "birthday"
          ed.is_all_day = true
          props.onRefreshEditor()
        end,
      }),
    }))
  end

  local formItems = {}

  if type(props.editorError) == "string" and props.editorError ~= "" then
    table.insert(formItems, ui.row({
      fill = theme.colors.errorTint,
      radius = theme.radius.sm,
      padding = theme.space.sm,
      gap = 6,
      align = "center",
    }, {
      ui.glyph({ name = "alert-circle", size = 14, color = theme.colors.error }),
      typography.label({
        text = props.editorError,
        fontSize = 11,
        color = theme.colors.error,
        maxLines = 3,
        flexGrow = 1,
      }),
    }))
  end

  if isBirthday then
    table.insert(formItems, typography.label({
      text = noctalia.tr("calendar.birthday_note"),
      fontSize = 11,
      color = theme.colors.secondary,
      maxLines = 2,
    }))
    table.insert(formItems, typography.label({ text = noctalia.tr("calendar.fields.birthday_name"), fontSize = 11, color = theme.colors.onSurfaceVariant }))
    table.insert(formItems, ui.input({
      key = "ev_title_" .. tostring(ed.seedKey),
      value = ed.summary,
      placeholder = noctalia.tr("calendar.fields.birthday_placeholder"),
      focus = true,
      onChange = function(v)
        ed.summary = if type(v) == "string" then v else ""
      end,
    }))
    table.insert(formItems, typography.label({ text = noctalia.tr("calendar.fields.birthday_date"), fontSize = 11, color = theme.colors.onSurfaceVariant }))
    table.insert(formItems, ui.input({
      key = "ev_sdate_" .. tostring(ed.seedKey),
      value = ed.start_date,
      placeholder = "2026-12-10",
      onChange = function(v)
        ed.start_date = if type(v) == "string" then v else ""
      end,
    }))
  else
    if ed.is_recurring_instance then
      table.insert(formItems, typography.label({
        text = noctalia.tr("calendar.recurring_instance_note"),
        fontSize = 11,
        color = theme.colors.secondary,
        maxLines = 2,
      }))
    end

    if ed.event_id == "" then
      table.insert(formItems, typography.label({ text = noctalia.tr("calendar.fields.calendar"), fontSize = 11, color = theme.colors.onSurfaceVariant }))
      table.insert(formItems, ui.select({
        options = calOptions,
        selectedIndex = selectedCalIdx0,
        onChange = function(rawIdx)
          local idx = (tonumber(rawIdx) or 0) + 1
          local chosen = writableCalendars[idx]
          if chosen then
            ed.calendar_id = chosen.id
          end
        end,
      }))
    end

    table.insert(formItems, typography.label({ text = noctalia.tr("calendar.fields.title"), fontSize = 11, color = theme.colors.onSurfaceVariant }))
    table.insert(formItems, ui.input({
      key = "ev_title_" .. tostring(ed.seedKey),
      value = ed.summary,
      placeholder = noctalia.tr("calendar.fields.title_placeholder"),
      focus = true,
      onChange = function(v)
        ed.summary = if type(v) == "string" then v else ""
      end,
    }))

    table.insert(formItems, ui.row({ gap = theme.space.sm, align = "center" }, {
      ui.button({
        text = noctalia.tr("calendar.fields.all_day"),
        glyph = if ed.is_all_day then "check" else "calendar",
        variant = if ed.is_all_day then "secondary" else "ghost",
        controlSize = "sm",
        onClick = function()
          ed.is_all_day = not ed.is_all_day
          if ed.is_all_day and ed.end_date <= ed.start_date then
            ed.end_date = dates.addDays(ed.start_date, 1)
          end
          props.onRefreshEditor()
        end,
      }),
    }))

    table.insert(formItems, ui.row({ gap = theme.space.sm, align = "center" }, {
      ui.column({ gap = 3, flexGrow = 1 }, {
        typography.label({ text = noctalia.tr("calendar.fields.start_date"), fontSize = 11, color = theme.colors.onSurfaceVariant }),
        ui.input({
          key = "ev_sdate_" .. tostring(ed.seedKey),
          value = ed.start_date,
          placeholder = "2026-12-10",
          onChange = function(v)
            ed.start_date = if type(v) == "string" then v else ""
          end,
        }),
      }),
      ui.column({ gap = 3, flexGrow = 1 }, {
        typography.label({ text = noctalia.tr("calendar.fields.end_date"), fontSize = 11, color = theme.colors.onSurfaceVariant }),
        ui.input({
          key = "ev_edate_" .. tostring(ed.seedKey),
          value = ed.end_date,
          placeholder = "2026-12-10",
          onChange = function(v)
            ed.end_date = if type(v) == "string" then v else ""
          end,
        }),
      }),
    }))

    if not ed.is_all_day then
      table.insert(formItems, ui.row({ gap = theme.space.sm, align = "center" }, {
        ui.column({ gap = 3, flexGrow = 1 }, {
          typography.label({ text = noctalia.tr("calendar.fields.start_time"), fontSize = 11, color = theme.colors.onSurfaceVariant }),
          ui.input({
            key = "ev_stime_" .. tostring(ed.seedKey),
            value = ed.start_time,
            placeholder = "09:00",
            onChange = function(v)
              ed.start_time = if type(v) == "string" then v else ""
            end,
          }),
        }),
        ui.column({ gap = 3, flexGrow = 1 }, {
          typography.label({ text = noctalia.tr("calendar.fields.end_time"), fontSize = 11, color = theme.colors.onSurfaceVariant }),
          ui.input({
            key = "ev_etime_" .. tostring(ed.seedKey),
            value = ed.end_time,
            placeholder = "10:00",
            onChange = function(v)
              ed.end_time = if type(v) == "string" then v else ""
            end,
          }),
        }),
      }))

      table.insert(formItems, typography.label({ text = noctalia.tr("calendar.fields.timezone"), fontSize = 11, color = theme.colors.onSurfaceVariant }))
      table.insert(formItems, ui.input({
        key = "ev_tz_" .. tostring(ed.seedKey),
        value = ed.time_zone,
        placeholder = "Asia/Tehran",
        onChange = function(v)
          ed.time_zone = if type(v) == "string" then v else ""
        end,
      }))
    end

    renderGuestsAndScheduleSection(ed, props, formItems)
    renderMeetSection(ed, props, formItems)

    table.insert(formItems, typography.label({ text = noctalia.tr("calendar.fields.location"), fontSize = 11, color = theme.colors.onSurfaceVariant }))
    table.insert(formItems, ui.input({
      key = "ev_loc_" .. tostring(ed.seedKey),
      value = ed.location,
      placeholder = noctalia.tr("calendar.fields.location_placeholder"),
      onChange = function(v)
        ed.location = if type(v) == "string" then v else ""
      end,
    }))

    table.insert(formItems, typography.label({ text = noctalia.tr("calendar.fields.recurrence"), fontSize = 11, color = theme.colors.onSurfaceVariant }))
    table.insert(formItems, ui.select({
      options = recOptions,
      selectedIndex = selectedRecIdx0,
      onChange = function(rawIdx)
        local idx = (tonumber(rawIdx) or 0) + 1
        local chosen = RECURRENCE_CHOICES[idx]
        if chosen then
          ed.recurrence = chosen.value
        end
      end,
    }))

    table.insert(formItems, typography.label({ text = noctalia.tr("calendar.fields.description"), fontSize = 11, color = theme.colors.onSurfaceVariant }))
    local descriptionHeight = typography.multilineInputHeight(ed.description)
    table.insert(formItems, ui.input({
      key = "ev_desc_" .. tostring(ed.seedKey) .. "_" .. tostring(descriptionHeight),
      value = ed.description,
      placeholder = noctalia.tr("calendar.fields.description_placeholder"),
      multiline = true,
      submitOnEnter = false,
      focus = ed.descriptionFocus == true,
      height = descriptionHeight,
      onChange = function(v)
        local nextValue = if type(v) == "string" then v else ""
        local previousHeight = typography.multilineInputHeight(ed.description)
        ed.description = nextValue
        if typography.multilineInputHeight(nextValue) ~= previousHeight then
          ed.descriptionFocus = true
          props.onEditorTextChange()
          ed.descriptionFocus = false
        end
      end,
    }))

    renderAttachmentsSection(ed, props, formItems)
  end

  local chosenHex = colorHexById(palette, ed.color_id)
  local colorRow = {
    ui.select({
      options = colorOptions,
      selectedIndex = selectedColorIdx0,
      flexGrow = 1,
      onChange = function(rawIdx)
        local idx = (tonumber(rawIdx) or 0) + 1
        ed.color_id = colorIds[idx] or ""
        props.onRefreshEditor()
      end,
    }),
  }
  if chosenHex ~= "" then
    table.insert(colorRow, 1, ui.row({ fill = chosenHex, radius = theme.radius.pill, padding = 6 }, {}))
  end
  table.insert(formItems, typography.label({ text = noctalia.tr("calendar.fields.color"), fontSize = 11, color = theme.colors.onSurfaceVariant }))
  table.insert(formItems, ui.row({ gap = theme.space.sm, align = "center" }, colorRow))

  renderRemindersSection(ed, props, formItems)

  table.insert(cardItems, ui.scroll({ height = 480, maxHeight = 480, flexGrow = 1, fill = true }, {
    ui.column({ gap = theme.space.sm, align = "stretch", paddingH = 4 }, formItems),
  }))

  return ui.column({
    gap = theme.space.sm,
    padding = theme.space.md,
    paddingH = 14,
    radius = theme.radius.md,
    fill = theme.colors.surfaceCard,
    align = "stretch",
    flexGrow = 7,
  }, cardItems)
end

local function renderSearchResults(props)
  local results = props.searchResults or {}
  local body = {
    ui.row({ gap = theme.space.xs, align = "center" }, {
      ui.glyph({ name = "search", size = 14, color = theme.colors.primary }),
      typography.label({
        text = noctalia.tr("calendar.search_results_heading") .. " (" .. tostring(#results) .. ")",
        fontSize = 12,
        fontWeight = "bold",
        color = theme.colors.primary,
        flexGrow = 1,
      }),
      ui.button({
        text = noctalia.tr("calendar.clear_search"),
        variant = "ghost",
        controlSize = "sm",
        onClick = props.onClearSearch,
      }),
    }),
  }
  if #results == 0 then
    table.insert(body, typography.label({
      text = noctalia.tr("calendar.no_search_results"),
      fontSize = 12,
      color = theme.colors.onSurfaceVariant,
    }))
  else
    for _, ev in ipairs(results) do
      table.insert(body, renderEventCard(ev, props, true))
    end
  end
  return ui.scroll({ height = 385, maxHeight = 385, flexGrow = 1, fill = true }, {
    ui.column({ gap = theme.space.sm, align = "stretch", paddingH = 2 }, body),
  })
end

local function renderMonthCalendar(selectedDate, filteredEvents, props)
  local todayStr = dates.today()
  local grid = dates.monthGrid(selectedDate)
  local calendarBody = {
    ui.row({ gap = theme.space.xs, align = "center" }, {
      ui.button({
        glyph = "chevron-left",
        variant = "ghost",
        controlSize = "sm",
        onClick = function()
          props.onSelectDate(dates.shiftMonth(selectedDate, -1))
        end,
      }),
      typography.label({
        text = dates.monthTitle(selectedDate),
        fontSize = 13,
        fontWeight = "bold",
        color = theme.colors.onSurface,
        flexGrow = 1,
      }),
      ui.button({
        text = noctalia.tr("calendar.today"),
        variant = "ghost",
        controlSize = "sm",
        onClick = function()
          props.onSelectDate(todayStr)
        end,
      }),
      ui.button({
        glyph = "chevron-right",
        variant = "ghost",
        controlSize = "sm",
        onClick = function()
          props.onSelectDate(dates.shiftMonth(selectedDate, 1))
        end,
      }),
    }),
  }

  local headerCells = {}
  for _, wd in ipairs(dates.weekdayHeaders()) do
    table.insert(headerCells, ui.row({ flexGrow = 1, align = "center", paddingV = 2 }, {
      typography.label({
        text = wd,
        fontSize = 10,
        fontWeight = "bold",
        color = theme.colors.onSurfaceVariant,
      }),
    }))
  end
  table.insert(calendarBody, ui.row({ gap = 2, align = "center" }, headerCells))

  for _, weekRow in ipairs(grid) do
    local rowCells = {}
    for _, cell in ipairs(weekRow) do
      local dayEvents = eventsOnDate(filteredEvents, cell.date)
      local hasEvents = (#dayEvents > 0)
      local isSelected = (cell.date == selectedDate)
      local isToday = (cell.date == todayStr)
      local labelTxt = tostring(cell.day) .. (if hasEvents then " •" else "")
      local btnVariant = "ghost"
      if isSelected then
        btnVariant = "primary"
      elseif isToday then
        btnVariant = "secondary"
      end
      table.insert(rowCells, ui.button({
        text = labelTxt,
        variant = btnVariant,
        controlSize = "sm",
        flexGrow = 1,
        onClick = function()
          props.onSelectDate(cell.date)
        end,
      }))
    end
    table.insert(calendarBody, ui.row({ gap = 2, align = "center" }, rowCells))
  end

  return ui.column({
    gap = theme.space.xs,
    padding = theme.space.sm,
    radius = theme.radius.md,
    fill = theme.colors.surfaceCard,
    align = "stretch",
    flexGrow = 5,
  }, {
    ui.scroll({ height = 480, maxHeight = 480, flexGrow = 1, fill = true }, {
      ui.column({ gap = theme.space.xs, align = "stretch", paddingH = 2 }, calendarBody),
    }),
  })
end

local function renderDayAgenda(selectedDate, filteredEvents, props)
  local selectedDayEvents = eventsOnDate(filteredEvents, selectedDate)
  local agendaBody = {
    typography.label({
      text = dates.prettyDate(selectedDate),
      fontSize = 14,
      fontWeight = "bold",
      color = theme.colors.primary,
    }),
    ui.separator({}),
  }
  if #selectedDayEvents == 0 then
    table.insert(agendaBody, typography.label({
      text = noctalia.tr("calendar.no_events_day"),
      fontSize = 12,
      color = theme.colors.onSurfaceVariant,
    }))
  else
    for _, ev in ipairs(selectedDayEvents) do
      table.insert(agendaBody, renderEventCard(ev, props, false))
    end
  end

  return ui.column({
    gap = theme.space.xs,
    padding = theme.space.sm,
    radius = theme.radius.md,
    fill = theme.colors.surfaceCard,
    align = "stretch",
    flexGrow = 7,
  }, {
    ui.scroll({ height = 480, maxHeight = 480, flexGrow = 1, fill = true }, {
      ui.column({ gap = theme.space.sm, align = "stretch", paddingH = 2 }, agendaBody),
    }),
  })
end

local function renderMonthView(selectedDate, filteredEvents, props)
  return ui.row({ gap = theme.space.sm, align = "stretch", flexGrow = 1 }, {
    renderMonthCalendar(selectedDate, filteredEvents, props),
    renderDayAgenda(selectedDate, filteredEvents, props),
  })
end

local function renderWeekView(selectedDate, filteredEvents, props)
  local todayStr = dates.today()
  local week = dates.weekDates(selectedDate)
  local rangeLabel = dates.shortDayLabel(week[1]) .. "  -  " .. dates.shortDayLabel(week[7])
  local body = {
    ui.row({ gap = theme.space.xs, align = "center" }, {
      ui.button({
        glyph = "chevron-left",
        variant = "ghost",
        controlSize = "sm",
        onClick = function()
          props.onSelectDate(dates.addDays(selectedDate, -7))
        end,
      }),
      typography.label({
        text = rangeLabel,
        fontSize = 12,
        fontWeight = "bold",
        color = theme.colors.onSurface,
        flexGrow = 1,
      }),
      ui.button({
        text = noctalia.tr("calendar.today"),
        variant = "ghost",
        controlSize = "sm",
        onClick = function()
          props.onSelectDate(todayStr)
        end,
      }),
      ui.button({
        glyph = "chevron-right",
        variant = "ghost",
        controlSize = "sm",
        onClick = function()
          props.onSelectDate(dates.addDays(selectedDate, 7))
        end,
      }),
    }),
  }

  local anyEvent = false
  for _, dayStr in ipairs(week) do
    local dayEvs = eventsOnDate(filteredEvents, dayStr)
    if #dayEvs > 0 then
      anyEvent = true
      table.insert(body, typography.label({
        text = dates.prettyDate(dayStr),
        fontSize = 12,
        fontWeight = "bold",
        color = if dayStr == todayStr then theme.colors.primary else theme.colors.onSurfaceVariant,
      }))
      for _, ev in ipairs(dayEvs) do
        table.insert(body, renderEventCard(ev, props, false))
      end
    end
  end

  if not anyEvent then
    table.insert(body, typography.label({
      text = noctalia.tr("calendar.no_events_window"),
      fontSize = 12,
      color = theme.colors.onSurfaceVariant,
    }))
  end

  return ui.scroll({ height = 385, maxHeight = 385, flexGrow = 1, fill = true }, {
    ui.column({ gap = theme.space.sm, align = "stretch", paddingH = 2 }, body),
  })
end

local function renderDayView(selectedDate, filteredEvents, props)
  local todayStr = dates.today()
  local dayEvs = eventsOnDate(filteredEvents, selectedDate)
  local body = {
    ui.row({ gap = theme.space.xs, align = "center" }, {
      ui.button({
        glyph = "chevron-left",
        variant = "ghost",
        controlSize = "sm",
        onClick = function()
          props.onSelectDate(dates.addDays(selectedDate, -1))
        end,
      }),
      typography.label({
        text = dates.prettyDate(selectedDate),
        fontSize = 13,
        fontWeight = "bold",
        color = theme.colors.onSurface,
        flexGrow = 1,
      }),
      ui.button({
        text = noctalia.tr("calendar.today"),
        variant = "ghost",
        controlSize = "sm",
        onClick = function()
          props.onSelectDate(todayStr)
        end,
      }),
      ui.button({
        glyph = "chevron-right",
        variant = "ghost",
        controlSize = "sm",
        onClick = function()
          props.onSelectDate(dates.addDays(selectedDate, 1))
        end,
      }),
    }),
  }

  if #dayEvs == 0 then
    table.insert(body, typography.label({
      text = noctalia.tr("calendar.no_events_day"),
      fontSize = 12,
      color = theme.colors.onSurfaceVariant,
    }))
  else
    for _, ev in ipairs(dayEvs) do
      table.insert(body, renderEventCard(ev, props, false))
    end
  end

  return ui.scroll({ height = 385, maxHeight = 385, flexGrow = 1, fill = true }, {
    ui.column({ gap = theme.space.sm, align = "stretch", paddingH = 2 }, body),
  })
end

local function renderUpcomingView(filteredEvents, props)
  local todayStr = dates.today()
  local upcoming = {}
  for _, ev in ipairs(filteredEvents) do
    local endD = if type(ev.inclusive_end_date) == "string" and ev.inclusive_end_date ~= "" then ev.inclusive_end_date else (ev.start_date or "")
    if endD >= todayStr then
      table.insert(upcoming, ev)
    end
  end

  local body = {}
  if #upcoming == 0 then
    table.insert(body, typography.label({
      text = noctalia.tr("calendar.no_events_window"),
      fontSize = 12,
      color = theme.colors.onSurfaceVariant,
    }))
  else
    for _, ev in ipairs(upcoming) do
      table.insert(body, renderEventCard(ev, props, true))
    end
  end

  return ui.scroll({ height = 385, maxHeight = 385, flexGrow = 1, fill = true }, {
    ui.column({ gap = theme.space.sm, align = "stretch", paddingH = 2 }, body),
  })
end

function M.view(props)
  if props.configured ~= true and not props.hasCachedData then
    return ui.column({ gap = theme.space.md, align = "stretch", flexGrow = 1 }, {
      ui.column({
        gap = theme.space.sm,
        padding = theme.space.lg,
        radius = theme.radius.md,
        fill = theme.colors.surfaceCard,
        align = "stretch",
      }, {
        ui.row({ gap = theme.space.sm, align = "center" }, {
          ui.glyph({ name = "calendar", size = 18, color = theme.colors.primary }),
          typography.label({
            text = noctalia.tr("calendar.not_connected_title"),
            fontSize = 14,
            fontWeight = "bold",
            color = theme.colors.onSurface,
          }),
        }),
        typography.label({
          text = noctalia.tr("calendar.not_connected_hint"),
          fontSize = 12,
          color = theme.colors.onSurfaceVariant,
          maxLines = 3,
        }),
        ui.row({ gap = theme.space.sm }, {
          ui.button({
            text = noctalia.tr("auth.open_account"),
            glyph = "user",
            variant = "primary",
            controlSize = "sm",
            onClick = props.onOpenAccount,
          }),
        }),
      }),
    })
  end

  local activeView = props.calendarView or "month"
  local selectedDate = props.selectedDate or dates.today()
  local selectedCalId = props.selectedCalendarId or ""
  local calendars = props.calendars or {}
  local searchQuery = props.searchQuery or ""
  local filteredEvents = filterEvents(props.events or {}, selectedCalId, searchQuery)

  local calOptions = { noctalia.tr("calendar.all_calendars") }
  local calIds = { "" }
  local selectedIdx0 = 0
  for _, c in ipairs(calendars) do
    table.insert(calOptions, c.summary)
    table.insert(calIds, c.id)
    if c.id == selectedCalId then
      selectedIdx0 = #calOptions - 1
    end
  end

  local viewButtons = {}
  for _, mode in ipairs(VIEW_MODES) do
    local isSelected = (activeView == mode.id)
    table.insert(viewButtons, ui.button({
      text = noctalia.tr(mode.labelKey),
      variant = if isSelected then "secondary" else "ghost",
      controlSize = "sm",
      flexGrow = 1,
      onClick = function()
        if props.onSelectView then
          props.onSelectView(mode.id)
        end
      end,
    }))
  end

  local searchRowChildren = {
    ui.input({
      key = "cal_search_" .. tostring(props.searchInputKey or 0),
      value = searchQuery,
      placeholder = noctalia.tr("calendar.search_placeholder"),
      flexGrow = 1,
      onChange = props.onSearchQueryChange,
    }),
  }
  if searchQuery ~= "" then
    table.insert(searchRowChildren, ui.button({
      text = noctalia.tr("calendar.search_button"),
      glyph = "search",
      variant = "secondary",
      controlSize = "sm",
      enabled = (props.configured == true) and (not props.busy),
      onClick = props.onRunServerSearch,
    }))
    table.insert(searchRowChildren, ui.button({
      glyph = "x",
      variant = "ghost",
      controlSize = "sm",
      tooltip = noctalia.tr("calendar.clear_search"),
      onClick = props.onClearSearch,
    }))
  end

  local contentNode
  if props.editor ~= nil then
    contentNode = ui.row({ gap = theme.space.md, align = "stretch", flexGrow = 1 }, {
      renderMonthCalendar(selectedDate, filteredEvents, props),
      renderEditor(props),
    })
  elseif props.searchActive == true then
    contentNode = renderSearchResults(props)
  elseif activeView == "week" then
    contentNode = renderWeekView(selectedDate, filteredEvents, props)
  elseif activeView == "day" then
    contentNode = renderDayView(selectedDate, filteredEvents, props)
  elseif activeView == "upcoming" then
    contentNode = renderUpcomingView(filteredEvents, props)
  else
    contentNode = renderMonthView(selectedDate, filteredEvents, props)
  end

  return ui.column({ gap = theme.space.sm, align = "stretch", flexGrow = 1 }, {
    ui.row({ align = "center", gap = theme.space.sm }, {
      ui.row({
        fill = theme.colors.surfaceCard,
        radius = theme.radius.pill,
        padding = theme.space.xs,
        gap = theme.space.xs,
        align = "center",
        flexGrow = 1,
      }, viewButtons),
      ui.select({
        options = calOptions,
        selectedIndex = selectedIdx0,
        flexGrow = 1,
        onChange = function(rawIdx)
          local idx = (tonumber(rawIdx) or 0) + 1
          local nextId = calIds[idx] or ""
          if props.onSelectCalendar then
            props.onSelectCalendar(nextId)
          end
        end,
      }),
      ui.row({ align = "center", gap = theme.space.xs, flexGrow = 1 }, searchRowChildren),
      ui.button({
        text = noctalia.tr("calendar.new_event"),
        glyph = "plus",
        variant = "primary",
        controlSize = "sm",
        enabled = (props.configured == true) and (not props.busy),
        onClick = props.onNewEvent,
      }),
    }),
    contentNode,
  })
end

return M