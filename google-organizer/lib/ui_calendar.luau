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

-- Range selector for the agenda beside the month grid.
local AGENDA_RANGES = {
  { id = "month", labelKey = "calendar.views.month" },
  { id = "week", labelKey = "calendar.views.week" },
  { id = "day", labelKey = "calendar.views.day" },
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

local function agendaBounds(selectedDate, range)
  if range == "day" then
    return selectedDate, selectedDate
  end
  if range == "week" then
    local week = dates.weekDates(selectedDate)
    return week[1], week[7]
  end
  local y, m = dates.parseDate(selectedDate)
  if not y then
    return selectedDate, selectedDate
  end
  return dates.formatYMD(y, m, 1), dates.formatYMD(y, m, dates.daysInMonth(y, m))
end

local function eventStartKey(ev)
  local day = if type(ev.start_date) == "string" then ev.start_date else ""
  local time = if ev.is_all_day == true then "00:00"
    elseif type(ev.start_time) == "string" and ev.start_time ~= "" then ev.start_time
    else "99:99"
  return day .. " " .. time
end

-- Events overlapping the range. Inside the current month/week/day, past events
-- are skipped so the panel stays forward-looking.
local function eventsInRange(events, startDate, endDate)
  local todayStr = dates.today()
  local from = startDate
  if todayStr >= startDate and todayStr <= endDate then
    from = todayStr
  end

  local out = {}
  for _, ev in ipairs(events) do
    local evStart = if type(ev.start_date) == "string" then ev.start_date else ""
    local evEnd = if type(ev.inclusive_end_date) == "string" and ev.inclusive_end_date ~= ""
      then ev.inclusive_end_date
      else evStart
    if evStart ~= "" and evStart <= endDate and evEnd >= from then
      table.insert(out, ev)
    end
  end
  table.sort(out, function(a, b)
    return eventStartKey(a) < eventStartKey(b)
  end)
  return out
end

local function agendaTitle(selectedDate, range)
  if range == "day" then
    return dates.prettyDate(selectedDate)
  elseif range == "week" then
    local week = dates.weekDates(selectedDate)
    return dates.shortDayLabel(week[1]) .. "  -  " .. dates.shortDayLabel(week[7])
  end
  return dates.monthTitle(selectedDate)
end

local function eventTimeLabel(ev)
  if ev.is_all_day then
    return noctalia.tr("calendar.all_day")
  end
  return string.format("%s - %s", ev.start_time or "", ev.end_time or "")
end

local function metaChip(text, fill, fg, icon)
  local children = {}
  if icon ~= nil then
    table.insert(children, ui.glyph({ name = icon, size = 12, color = fg }))
  end
  table.insert(children, typography.label({
    text = text,
    fontSize = typography.size.labelMd,
    fontWeight = "medium",
    color = fg,
    maxLines = 1,
  }))
  return ui.row({
    fill = fill,
    radius = theme.radius.pill,
    paddingH = theme.space.sm,
    paddingV = 3,
    gap = theme.space.xs,
    align = "center",
  }, children)
end

local function renderEventCard(ev, props, showDate)
  local isConfirming = (props.confirmDeleteEventId == ev.id)
  local isBirthday = (ev.event_type == "birthday")
  local swatchHex = if type(ev.color_hex) == "string" and ev.color_hex ~= "" then ev.color_hex else ""
  local timeText = eventTimeLabel(ev)
  if showDate and type(ev.start_date) == "string" then
    timeText = dates.shortDayLabel(ev.start_date) .. " · " .. timeText
  end
  if type(ev.attendees) == "table" and #ev.attendees > 0 then
    timeText = timeText .. " · " .. tostring(#ev.attendees) .. " " .. noctalia.tr("calendar.guests_suffix")
  end

  local titleRow = {}
  if swatchHex ~= "" then
    table.insert(titleRow, ui.row({ width = 8, height = 8, fill = swatchHex, radius = theme.radius.pill }, {}))
  end
  if isBirthday then
    table.insert(titleRow, ui.glyph({ name = "gift", size = 14, color = theme.colors.secondary }))
  end
  table.insert(titleRow, typography.label({
    text = ev.summary or "(No title)",
    fontSize = typography.size.titleMd,
    fontWeight = "bold",
    color = theme.colors.onSurface,
    flexGrow = 1,
    maxLines = 2,
  }))

  local metaRow = {
    typography.label({
      text = timeText,
      fontSize = typography.size.labelMd,
      fontWeight = "medium",
      color = theme.colors.onSurfaceVariant,
      maxLines = 1,
      flexGrow = 1,
    }),
  }
  if isBirthday then
    table.insert(metaRow, metaChip(
      noctalia.tr("calendar.birthday_badge"),
      theme.colors.secondaryContainer,
      theme.colors.onSecondaryContainer,
      "gift"
    ))
  elseif type(ev.calendar_summary) == "string" and ev.calendar_summary ~= "" then
    table.insert(metaRow, metaChip(
      ev.calendar_summary,
      theme.colors.primaryContainer,
      theme.colors.onPrimaryContainer,
      nil
    ))
  end

  local infoChildren = {
    ui.row({ gap = theme.space.xs, align = "center" }, titleRow),
    ui.row({ gap = theme.space.sm, align = "center" }, metaRow),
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
        fontSize = 12,
        color = theme.colors.onSurfaceVariant,
        maxLines = 1,
        flexGrow = 1,
      }),
    }))
  end

  if type(ev.description) == "string" and ev.description ~= "" then
    table.insert(infoChildren, typography.label({
      text = ev.description,
      fontSize = 12,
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
    fill = theme.colors.surfaceContainer,
    radius = theme.radius.md,
    paddingH = theme.space.compact,
    paddingV = 10,
    gap = theme.space.sm,
    align = "center",
  }, {
    ui.column({ gap = theme.space.xs, align = "stretch", flexGrow = 1 }, infoChildren),
    actionControls,
  })
end

local RSVP_STYLES = {
  accepted = { fill = "#E6F4EA", fg = "#0D652D", labelKey = "calendar.fields.rsvp_accepted" },
  tentative = { fill = "#FEF7E0", fg = "#7A4100", labelKey = "calendar.fields.rsvp_tentative" },
  declined = { fill = "#FFDAD6", fg = "#93000A", labelKey = "calendar.fields.rsvp_declined" },
}

local AVAILABLE_STYLE = { fill = "#E6F4EA", fg = "#0D652D" }
local BUSY_STYLE = { fill = "#FFDAD6", fg = "#93000A" }

local function fieldLabel(text)
  return typography.label({
    text = text,
    fontSize = typography.size.labelMd,
    color = theme.colors.onSurfaceVariant,
  })
end

local function tonalCard(title, children)
  local items = {}
  if type(title) == "string" and title ~= "" then
    table.insert(items, typography.label({
      text = title,
      fontSize = typography.size.headlineMd,
      fontWeight = "bold",
      color = theme.colors.onSurface,
    }))
  end
  for _, child in ipairs(children) do
    table.insert(items, child)
  end
  return ui.column({
    fill = theme.colors.surfaceContainerLow,
    radius = theme.radius.lg,
    padding = theme.space.compact,
    gap = theme.space.compact,
    align = "stretch",
  }, items)
end

local function fieldColumn(labelText, control, weight)
  return ui.column({ gap = 4, flexGrow = weight or 1, align = "stretch" }, {
    fieldLabel(labelText),
    control,
  })
end

local function renderColorSwatches(palette, selectedId, onPick)
  local swatches = {}
  for _, c in ipairs(palette) do
    local colorId = tostring(c.id)
    local isSelected = (colorId == tostring(selectedId or ""))
    table.insert(swatches, ui.row({
      width = 28,
      height = 28,
      radius = theme.radius.pill,
      fill = if isSelected then theme.colors.primary else theme.colors.surfaceContainerLow,
      align = "center",
      padding = 2,
      onClick = function()
        onPick(colorId)
      end,
    }, {
      ui.row({
        width = 22,
        height = 22,
        radius = theme.radius.pill,
        fill = tostring(c.background),
        align = "center",
      }, {}),
    }))
  end
  return ui.row({ gap = theme.space.sm, align = "center" }, swatches)
end

local function renderAttachmentsSection(ed, props, formItems)
  table.insert(formItems, typography.label({
    text = noctalia.tr("calendar.fields.attachments"),
    fontSize = 12,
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
        fontSize = 12,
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
        fontSize = 12,
        color = theme.colors.onSurfaceVariant,
      }))
    else
      for _, f in ipairs(files) do
        local fileObj = f
        table.insert(pickerItems, ui.row({ gap = 6, align = "center" }, {
          ui.glyph({ name = "file", size = 13, color = theme.colors.secondary }),
          typography.label({
            text = tostring(fileObj.title or fileObj.file_id or ""),
            fontSize = 12,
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

local function taskChipLike(text, fill, fg)
  return ui.row({
    fill = fill,
    radius = theme.radius.pill,
    paddingH = 6,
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

local function rsvpPill(status)
  local style = RSVP_STYLES[status]
  if style == nil then
    return taskChipLike(noctalia.tr("calendar.fields.rsvp_invited"), theme.colors.surfaceContainerHigh, theme.colors.onSurfaceVariant)
  end
  return taskChipLike(noctalia.tr(style.labelKey), style.fill, style.fg)
end

local function renderGuestsAndScheduleSection(ed, props, formItems)
  table.insert(formItems, ui.row({ gap = theme.space.sm, align = "center" }, {
    typography.label({
      text = noctalia.tr("calendar.sections.guests"),
      fontSize = typography.size.headlineMd,
      fontWeight = "bold",
      color = theme.colors.onSurface,
      flexGrow = 1,
    }),
    ui.button({
      text = noctalia.tr("calendar.fields.view_schedules"),
      glyph = "users",
      variant = "secondary",
      controlSize = "sm",
      enabled = not props.busy,
      onClick = props.onCheckSchedules,
    }),
  }))

  table.insert(formItems, ui.row({ gap = theme.space.sm, align = "center" }, {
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
  if #attendees == 0 then
    table.insert(formItems, typography.label({
      text = noctalia.tr("calendar.fields.no_guests"),
      fontSize = typography.size.bodySm,
      color = theme.colors.onSurfaceVariant,
    }))
  else
    for idx, att in ipairs(attendees) do
      local currentIdx = idx
      table.insert(formItems, ui.row({
        fill = theme.colors.surface,
        radius = theme.radius.pill,
        paddingH = theme.space.compact,
        paddingV = 4,
        gap = 6,
        align = "center",
      }, {
        ui.glyph({ name = "user", size = 13, color = theme.colors.onSurfaceVariant }),
        typography.label({
          text = tostring(att.email or ""),
          fontSize = typography.size.bodySm,
          color = theme.colors.onSurface,
          flexGrow = 1,
          maxLines = 1,
        }),
        rsvpPill(tostring(att.response_status or "")),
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
          enabled = not props.busy,
          onClick = function()
            table.remove(ed.attendees, currentIdx)
            props.onRefreshEditor()
          end,
        }),
      }))
    end
  end

  if props.freeBusy ~= nil and type(props.freeBusy.schedules) == "table" and #props.freeBusy.schedules > 0 then
    local busyCount = 0
    for _, sch in ipairs(props.freeBusy.schedules) do
      if sch.inaccessible ~= true and (tonumber(sch.busy_count) or 0) > 0 then
        busyCount += 1
      end
    end

    local summaryPills = {}
    table.insert(summaryPills, taskChipLike(
      if busyCount == 0 then noctalia.tr("calendar.fields.schedule_free") else noctalia.tr("calendar.fields.busy") .. " · " .. tostring(busyCount),
      if busyCount == 0 then AVAILABLE_STYLE.fill else BUSY_STYLE.fill,
      if busyCount == 0 then AVAILABLE_STYLE.fg else BUSY_STYLE.fg
    ))
    local summaryChildren = {
      typography.label({
        text = noctalia.tr("calendar.fields.schedules_heading"),
        fontSize = typography.size.labelMd,
        color = theme.colors.onSurfaceVariant,
        flexGrow = 1,
        maxLines = 1,
      }),
    }
    for _, pill in ipairs(summaryPills) do
      table.insert(summaryChildren, pill)
    end
    table.insert(summaryChildren, ui.button({
      glyph = "x",
      variant = "ghost",
      controlSize = "sm",
      onClick = props.onDismissSchedules,
    }))
    table.insert(formItems, ui.row({
      fill = theme.colors.surface,
      radius = theme.radius.md,
      paddingH = theme.space.sm,
      paddingV = 6,
      gap = theme.space.sm,
      align = "center",
    }, summaryChildren))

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
        stateLabel = noctalia.tr("calendar.fields.busy") .. ": " .. table.concat(parts, ", ")
        stateColor = theme.colors.error
      end
      table.insert(formItems, ui.row({ gap = 6, align = "center" }, {
        typography.label({
          text = tostring(sch.label or sch.id or ""),
          fontSize = typography.size.bodySm,
          color = theme.colors.onSurface,
          flexGrow = 1,
          maxLines = 1,
        }),
        typography.label({
          text = stateLabel,
          fontSize = typography.size.labelMd,
          fontWeight = "medium",
          color = stateColor,
          maxLines = 1,
        }),
      }))
    end
  end
end

local function renderMeetSection(ed, props, formItems)
  if type(ed.hangout_link) == "string" and ed.hangout_link ~= "" then
    table.insert(formItems, ui.row({
      fill = theme.colors.surface,
      radius = theme.radius.md,
      padding = theme.space.sm,
      gap = theme.space.sm,
      align = "center",
    }, {
      ui.glyph({ name = "video", size = 16, color = theme.colors.primary }),
      ui.column({ gap = 2, flexGrow = 1, align = "stretch" }, {
        typography.label({
          text = noctalia.tr("calendar.fields.meet_title"),
          fontSize = typography.size.bodySm,
          color = theme.colors.onSurface,
          maxLines = 1,
        }),
        typography.label({
          text = ed.hangout_link,
          fontSize = typography.size.labelMd,
          color = theme.colors.onSurfaceVariant,
          maxLines = 1,
        }),
      }),
      ui.button({
        text = noctalia.tr("calendar.join_meet"),
        variant = "primary",
        controlSize = "sm",
        onClick = function()
          if props.onOpenUrl then
            props.onOpenUrl(ed.hangout_link)
          end
        end,
      }),
      ui.button({
        text = noctalia.tr("calendar.fields.remove"),
        variant = "ghost",
        controlSize = "sm",
        enabled = not props.busy,
        onClick = function()
          ed.hangout_link = ""
          ed.add_meet = false
          ed.remove_meet = true
          props.onRefreshEditor()
        end,
      }),
    }))
  else
    table.insert(formItems, ui.row({
      fill = theme.colors.surface,
      radius = theme.radius.md,
      padding = theme.space.sm,
      gap = theme.space.sm,
      align = "center",
    }, {
      ui.glyph({ name = "video", size = 16, color = theme.colors.primary }),
      ui.button({
        text = if ed.add_meet then noctalia.tr("calendar.fields.meet_pending") else noctalia.tr("calendar.fields.add_meet"),
        glyph = if ed.add_meet then "check" else "plus",
        variant = if ed.add_meet then "secondary" else "ghost",
        controlSize = "sm",
        flexGrow = 1,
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
    fontSize = 12,
    color = theme.colors.onSurfaceVariant,
  }))

  local reminders = ed.reminders or {}
  if #reminders == 0 then
    table.insert(formItems, typography.label({
      text = noctalia.tr("calendar.fields.default_notifications"),
      fontSize = 12,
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
        fontSize = typography.size.headlineLg,
        fontWeight = "bold",
        color = theme.colors.onSurface,
        flexGrow = 1,
        maxLines = 1,
      }),
      ui.button({
        text = cancelBtnText,
        glyph = "x",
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
      fill = theme.colors.surfaceContainerHigh,
      radius = theme.radius.pill,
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
        fontSize = 12,
        color = theme.colors.error,
        maxLines = 3,
        flexGrow = 1,
      }),
    }))
  end

  local function setColor(colorId)
    ed.color_id = colorId
    props.onRefreshEditor()
  end

  local function colorSwatchRow()
    return renderColorSwatches(palette, ed.color_id, setColor)
  end

  if isBirthday then
    table.insert(formItems, ui.row({
      fill = theme.colors.primaryContainerTint,
      radius = theme.radius.lg,
      padding = theme.space.compact,
      gap = theme.space.sm,
      align = "center",
    }, {
      ui.glyph({ name = "gift", size = 16, color = theme.colors.onPrimaryContainer }),
      typography.label({
        text = noctalia.tr("calendar.birthday_note"),
        fontSize = typography.size.bodySm,
        color = theme.colors.onPrimaryContainer,
        flexGrow = 1,
        maxLines = 2,
      }),
    }))

    table.insert(formItems, ui.row({ gap = theme.space.sm, align = "stretch" }, {
      fieldColumn(noctalia.tr("calendar.fields.birthday_name"), ui.input({
        key = "ev_title_" .. tostring(ed.seedKey),
        value = ed.summary,
        placeholder = noctalia.tr("calendar.fields.birthday_placeholder"),
        focus = true,
        onChange = function(v)
          ed.summary = if type(v) == "string" then v else ""
        end,
      })),
      fieldColumn(noctalia.tr("calendar.fields.birthday_date"), ui.input({
        key = "ev_sdate_" .. tostring(ed.seedKey),
        value = ed.start_date,
        placeholder = "1994-12-10",
        onChange = function(v)
          ed.start_date = if type(v) == "string" then v else ""
        end,
      })),
    }))

    local birthdayCard = {
      fieldLabel(noctalia.tr("calendar.fields.color")),
      colorSwatchRow(),
    }
    renderRemindersSection(ed, props, birthdayCard)
    table.insert(formItems, tonalCard(noctalia.tr("calendar.sections.appearance"), birthdayCard))
  else
    if ed.is_recurring_instance then
      table.insert(formItems, typography.label({
        text = noctalia.tr("calendar.recurring_instance_note"),
        fontSize = 12,
        color = theme.colors.secondary,
        maxLines = 2,
      }))
    end

    if ed.event_id == "" then
      table.insert(formItems, ui.row({ gap = theme.space.sm, align = "stretch" }, {
        fieldColumn(noctalia.tr("calendar.fields.calendar"), ui.select({
          options = calOptions,
          selectedIndex = selectedCalIdx0,
          onChange = function(rawIdx)
            local idx = (tonumber(rawIdx) or 0) + 1
            local chosen = writableCalendars[idx]
            if chosen then
              ed.calendar_id = chosen.id
            end
          end,
        }), 1),
        fieldColumn(noctalia.tr("calendar.fields.title"), ui.input({
          key = "ev_title_" .. tostring(ed.seedKey),
          value = ed.summary,
          placeholder = noctalia.tr("calendar.fields.title_placeholder"),
          focus = true,
          onChange = function(v)
            ed.summary = if type(v) == "string" then v else ""
          end,
        }), 2),
      }))
    else
      table.insert(formItems, fieldLabel(noctalia.tr("calendar.fields.title")))
      table.insert(formItems, ui.input({
        key = "ev_title_" .. tostring(ed.seedKey),
        value = ed.summary,
        placeholder = noctalia.tr("calendar.fields.title_placeholder"),
        focus = true,
        onChange = function(v)
          ed.summary = if type(v) == "string" then v else ""
        end,
      }))
    end

    local dateCard = {
      ui.row({ gap = theme.space.sm, align = "center" }, {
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
        ui.column({ gap = 4, flexGrow = 1, align = "stretch" }, {
          fieldLabel(noctalia.tr("calendar.fields.timezone")),
          ui.input({
            key = "ev_tz_" .. tostring(ed.seedKey),
            value = ed.time_zone,
            placeholder = "Asia/Tehran",
            onChange = function(v)
              ed.time_zone = if type(v) == "string" then v else ""
            end,
          }),
        }),
      }),
      ui.row({ gap = theme.space.sm, align = "stretch" }, {
        fieldColumn(noctalia.tr("calendar.fields.start_date"), ui.input({
          key = "ev_sdate_" .. tostring(ed.seedKey),
          value = ed.start_date,
          placeholder = "2026-12-10",
          onChange = function(v)
            ed.start_date = if type(v) == "string" then v else ""
          end,
        })),
        fieldColumn(noctalia.tr("calendar.fields.end_date"), ui.input({
          key = "ev_edate_" .. tostring(ed.seedKey),
          value = ed.end_date,
          placeholder = "2026-12-10",
          onChange = function(v)
            ed.end_date = if type(v) == "string" then v else ""
          end,
        })),
      }),
      ui.row({ gap = theme.space.sm, align = "stretch" }, {
        fieldColumn(noctalia.tr("calendar.fields.start_time"), ui.input({
          key = "ev_stime_" .. tostring(ed.seedKey),
          value = ed.start_time,
          placeholder = "09:00",
          onChange = function(v)
            ed.start_time = if type(v) == "string" then v else ""
          end,
        })),
        fieldColumn(noctalia.tr("calendar.fields.end_time"), ui.input({
          key = "ev_etime_" .. tostring(ed.seedKey),
          value = ed.end_time,
          placeholder = "10:00",
          onChange = function(v)
            ed.end_time = if type(v) == "string" then v else ""
          end,
        })),
      }),
    }
    table.insert(formItems, tonalCard(noctalia.tr("calendar.sections.datetime"), dateCard))

    local guestItems = {}
    renderGuestsAndScheduleSection(ed, props, guestItems)
    table.insert(formItems, tonalCard("", guestItems))

    local detailItems = {}
    renderMeetSection(ed, props, detailItems)
    table.insert(detailItems, ui.row({ gap = theme.space.sm, align = "stretch" }, {
      fieldColumn(noctalia.tr("calendar.fields.location"), ui.input({
        key = "ev_loc_" .. tostring(ed.seedKey),
        value = ed.location,
        placeholder = noctalia.tr("calendar.fields.location_placeholder"),
        onChange = function(v)
          ed.location = if type(v) == "string" then v else ""
        end,
      })),
      fieldColumn(noctalia.tr("calendar.fields.recurrence"), ui.select({
        options = recOptions,
        selectedIndex = selectedRecIdx0,
        onChange = function(rawIdx)
          local idx = (tonumber(rawIdx) or 0) + 1
          local chosen = RECURRENCE_CHOICES[idx]
          if chosen then
            ed.recurrence = chosen.value
          end
        end,
      })),
    }))

    table.insert(detailItems, fieldLabel(noctalia.tr("calendar.fields.description")))
    local descriptionHeight = typography.multilineInputHeight(ed.description)
    table.insert(detailItems, ui.input({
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

    renderAttachmentsSection(ed, props, detailItems)
    table.insert(formItems, tonalCard(noctalia.tr("calendar.sections.details"), detailItems))

    local appearanceItems = {
      fieldLabel(noctalia.tr("calendar.fields.color")),
      colorSwatchRow(),
    }
    renderRemindersSection(ed, props, appearanceItems)
    table.insert(formItems, tonalCard(noctalia.tr("calendar.sections.appearance"), appearanceItems))
  end

  table.insert(cardItems, ui.scroll({ height = 430, flexGrow = 1, fill = true }, {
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
  return ui.scroll({ height = 320, flexGrow = 1, fill = true }, {
    ui.column({ gap = theme.space.sm, align = "stretch", paddingH = 2 }, body),
  })
end

local function renderMonthCalendar(selectedDate, filteredEvents, props)
  local todayStr = dates.today()
  local grid = dates.monthGrid(selectedDate)
  local leftPane = {
    ui.row({ gap = theme.space.xs, align = "center" }, {
      typography.label({
        text = dates.monthTitle(selectedDate),
        fontSize = typography.size.headlineMd,
        fontWeight = "bold",
        color = theme.colors.onSurface,
        flexGrow = 1,
        maxLines = 1,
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
        glyph = "chevron-left",
        variant = "ghost",
        controlSize = "sm",
        onClick = function()
          props.onSelectDate(dates.shiftMonth(selectedDate, -1))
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
        fontSize = typography.size.labelMd,
        fontWeight = "medium",
        color = theme.colors.onSurfaceVariant,
        maxLines = 1,
      }),
    }))
  end
  table.insert(leftPane, ui.row({ gap = 2, align = "center" }, headerCells))

  for _, weekRow in ipairs(grid) do
    local rowCells = {}
    for _, cell in ipairs(weekRow) do
      local dayEvents = eventsOnDate(filteredEvents, cell.date)
      local hasEvents = (#dayEvents > 0)
      local isSelected = (cell.date == selectedDate)
      local isToday = (cell.date == todayStr)
      local cellFill = nil
      local fg = if cell.inMonth then theme.colors.onSurface else theme.colors.onSurfaceVariant
      if isSelected then
        cellFill = theme.colors.primary
        fg = theme.colors.onPrimary
      elseif isToday then
        cellFill = theme.colors.secondaryContainer
        fg = theme.colors.onSecondaryContainer
      end
      local dotColor = if isSelected then theme.colors.onPrimary
        elseif isToday then theme.colors.onSecondaryContainer
        else theme.colors.primary
      local dotChildren = {}
      if hasEvents then
        table.insert(dotChildren, ui.box({
          width = 5,
          height = 5,
          radius = theme.radius.pill,
          fill = dotColor,
        }))
      end
      table.insert(rowCells, ui.column({
        height = 38,
        flexGrow = 1,
        radius = theme.radius.sm,
        fill = cellFill,
        align = "stretch",
        justify = "center",
        tooltip = if hasEvents then dates.prettyDate(cell.date) else nil,
        onClick = function()
          props.onSelectDate(cell.date)
        end,
      }, {
        typography.label({
          text = tostring(cell.day),
          fontSize = typography.size.labelMd,
          fontWeight = if isSelected or isToday then "bold" else "medium",
          color = fg,
          textAlign = "center",
          maxLines = 1,
        }),
        ui.row({ height = 6, align = "center", justify = "center" }, dotChildren),
      }))
    end
    table.insert(leftPane, ui.row({ gap = 2, align = "center" }, rowCells))
  end

  local agendaRange = props.agendaRange or "month"
  if agendaRange ~= "month" and agendaRange ~= "week" and agendaRange ~= "day" then
    agendaRange = "month"
  end
  local rangeStart, rangeEnd = agendaBounds(selectedDate, agendaRange)
  local agendaEvents = eventsInRange(filteredEvents, rangeStart, rangeEnd)
  local countText = tostring(#agendaEvents) .. " " .. noctalia.tr(
    if #agendaEvents == 1 then "calendar.event_suffix" else "calendar.events_suffix"
  )

  local rangeButtons = {}
  for _, range in ipairs(AGENDA_RANGES) do
    local isSelected = (agendaRange == range.id)
    table.insert(rangeButtons, ui.button({
      text = noctalia.tr(range.labelKey),
      variant = if isSelected then "secondary" else "ghost",
      controlSize = "sm",
      flexGrow = 1,
      onClick = function()
        if props.onSelectAgendaRange then
          props.onSelectAgendaRange(range.id)
        end
      end,
    }))
  end

  local agendaCards = {}
  if #agendaEvents == 0 then
    table.insert(agendaCards, typography.label({
      text = noctalia.tr(if agendaRange == "day" then "calendar.no_events_day" else "calendar.no_events_window"),
      fontSize = typography.size.bodySm,
      color = theme.colors.onSurfaceVariant,
      maxLines = 2,
    }))
  else
    for _, ev in ipairs(agendaEvents) do
      table.insert(agendaCards, renderEventCard(ev, props, true))
    end
  end

  return ui.row({ gap = theme.space.md, align = "stretch", flexGrow = 1 }, {
    ui.column({
      gap = theme.space.sm,
      align = "stretch",
      flexGrow = 5,
      fill = theme.colors.surfaceContainerLow,
      radius = theme.radius.lg,
      padding = theme.space.compact,
    }, leftPane),
    ui.column({ gap = theme.space.sm, align = "stretch", flexGrow = 7 }, {
      ui.row({
        fill = theme.colors.surfaceContainerLow,
        radius = theme.radius.pill,
        padding = theme.space.xs,
        gap = theme.space.xs,
        align = "center",
      }, rangeButtons),
      ui.row({ align = "center", gap = theme.space.sm }, {
        typography.label({
          text = agendaTitle(selectedDate, agendaRange),
          fontSize = typography.size.headlineMd,
          fontWeight = "bold",
          color = theme.colors.onSurface,
          flexGrow = 1,
          maxLines = 1,
        }),
        typography.label({
          text = countText,
          fontSize = typography.size.labelMd,
          fontWeight = "medium",
          color = theme.colors.onSurfaceVariant,
          maxLines = 1,
        }),
      }),
      ui.scroll({ height = 290, flexGrow = 1, fill = true }, {
        ui.column({ gap = theme.space.sm, align = "stretch" }, agendaCards),
      }),
    }),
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
        fontSize = typography.size.headlineMd,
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

  return ui.scroll({ height = 320, flexGrow = 1, fill = true }, {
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
        fontSize = typography.size.headlineMd,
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

  return ui.scroll({ height = 320, flexGrow = 1, fill = true }, {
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

  return ui.scroll({ height = 320, flexGrow = 1, fill = true }, {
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
    ui.row({ align = "center", gap = theme.space.xs }, searchRowChildren),
    ui.row({
      fill = theme.colors.surfaceContainerLow,
      radius = theme.radius.pill,
      padding = theme.space.xs,
      gap = theme.space.xs,
      align = "center",
    }, viewButtons),
    contentNode,
  })
end

return M