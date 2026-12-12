--!nonstrict
-- lib/ui_tasks.luau
-- Tasks tab UI: list CRUD, Starred/Today/Upcoming/Completed/All filters, inline subtasks, and Task editor.

local dates = require("./dates.luau")
local theme = require("./theme.luau")
local typography = require("./typography.luau")
local taskHierarchy = require("./task_hierarchy.luau")
local taskOrder = require("./task_order.luau")

local M = {}

local FILTER_MODES = {
  { id = "today", labelKey = "tasks.filters.today" },
  { id = "upcoming", labelKey = "tasks.filters.upcoming" },
  { id = "starred", labelKey = "tasks.filters.starred" },
  { id = "completed", labelKey = "tasks.filters.completed" },
  { id = "all", labelKey = "tasks.filters.all" },
}

local function buildStarredSet(starredIds)
  local set = {}
  for _, id in ipairs(starredIds or {}) do
    if type(id) == "string" and id ~= "" then
      set[id] = true
    end
  end
  return set
end

local function matchesFilter(task, activeFilter, todayStr, starredSet)
  local isCompleted = (task.completed == true)
  local due = if type(task.due_date) == "string" then task.due_date else ""

  if activeFilter == "completed" then
    return isCompleted
  elseif activeFilter == "starred" then
    return starredSet[task.id] == true
  elseif activeFilter == "today" then
    return (not isCompleted) and (due == "" or due <= todayStr)
  elseif activeFilter == "upcoming" then
    return (not isCompleted) and due ~= "" and due >= todayStr
  end
  return true
end

local function filterTasks(tasks, selectedListId, activeFilter, todayStr, searchQuery, starredSet)
  local q = if type(searchQuery) == "string" then noctalia.string.trim(searchQuery):lower() else ""
  local out = {}
  for _, t in ipairs(tasks or {}) do
    if selectedListId == "" or t.tasklist_id == selectedListId then
      if matchesFilter(t, activeFilter, todayStr, starredSet) then
        if q == "" then
          table.insert(out, t)
        else
          local title = tostring(t.title or ""):lower()
          local notes = tostring(t.notes or ""):lower()
          if title:find(q, 1, true) or notes:find(q, 1, true) then
            table.insert(out, t)
          end
        end
      end
    end
  end
  return out
end

local function taskChip(text, fill, fg, icon)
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

local function renderMoveControls(task, props, moveContext)
  if moveContext == nil or props.onMoveSubtask == nil then
    return nil
  end
  return ui.row({ gap = 0, align = "center" }, {
    ui.button({
      glyph = "chevron-up",
      glyphSize = 14,
      width = 22,
      height = 22,
      variant = "ghost",
      tooltip = noctalia.tr("tasks.move_up"),
      enabled = (not props.busy) and moveContext.index > 1,
      onClick = function()
        props.onMoveSubtask(task, moveContext.parentId, moveContext.siblingIds, "up")
      end,
    }),
    ui.button({
      glyph = "chevron-down",
      glyphSize = 14,
      width = 22,
      height = 22,
      variant = "ghost",
      tooltip = noctalia.tr("tasks.move_down"),
      enabled = (not props.busy) and moveContext.index < moveContext.count,
      onClick = function()
        props.onMoveSubtask(task, moveContext.parentId, moveContext.siblingIds, "down")
      end,
    }),
  })
end

local function renderSubtaskControls(task, props, starredSet, isCompleted, moveContext)
  local isConfirming = (props.confirmDeleteTaskId == task.id)
  if isConfirming then
    return ui.row({ gap = 2, align = "center" }, {
      ui.button({
        text = noctalia.tr("tasks.confirm_delete"),
        variant = "primary",
        controlSize = "sm",
        enabled = not props.busy,
        onClick = function()
          props.onConfirmDelete(task)
        end,
      }),
      ui.button({
        text = noctalia.tr("tasks.cancel"),
        variant = "ghost",
        controlSize = "sm",
        onClick = props.onCancelDelete,
      }),
    })
  end

  local controls = {}
  local moveControls = renderMoveControls(task, props, moveContext)
  if moveControls ~= nil then
    table.insert(controls, moveControls)
  end
  table.insert(controls, ui.button({
    glyph = "edit",
    glyphSize = 14,
    width = 24,
    height = 24,
    variant = "ghost",
    tooltip = noctalia.tr("tasks.edit"),
    enabled = not props.busy,
    onClick = function()
      props.onEditTask(task)
    end,
  }))
  table.insert(controls, ui.button({
    glyph = "trash",
    glyphSize = 14,
    width = 24,
    height = 24,
    variant = "ghost",
    tooltip = noctalia.tr("tasks.delete"),
    enabled = not props.busy,
    onClick = function()
      props.onAskDelete(task)
    end,
  }))
  return ui.row({ gap = 2, align = "center" }, controls)
end

local function renderSubtaskRow(task, props, starredSet, moveContext)
  local isCompleted = (task.completed == true)
  return ui.row({
    paddingH = theme.space.xs,
    paddingV = 3,
    gap = 6,
    align = "center",
  }, {
    ui.glyph({ name = "corner-down-right", size = 14, color = theme.colors.onSurfaceVariant }),
    ui.button({
      glyph = if isCompleted then "circle-check" else "circle",
      glyphSize = 16,
      width = 24,
      height = 24,
      variant = if isCompleted then "secondary" else "ghost",
      tooltip = if isCompleted then noctalia.tr("tasks.uncomplete") else noctalia.tr("tasks.complete"),
      enabled = not props.busy,
      onClick = function()
        props.onToggleTask(task)
      end,
    }),
    typography.label({
      text = task.title or "(Untitled subtask)",
      fontSize = typography.size.bodySm,
      fontWeight = if isCompleted then "normal" else "medium",
      color = if isCompleted then theme.colors.onSurfaceVariant else theme.colors.onSurface,
      flexGrow = 1,
      maxLines = 2,
    }),
    renderSubtaskControls(task, props, starredSet, isCompleted, moveContext),
  })
end

local function renderStandaloneSubtaskCard(task, props, todayStr, starredSet)
  local isCompleted = (task.completed == true)
  return ui.row({ gap = 0, align = "stretch" }, {
    ui.box({ width = 20, height = 1 }),
    ui.column({
      fill = theme.colors.surfaceContainerLow,
      radius = theme.radius.lg,
      border = theme.colors.borderSubtle,
      borderWidth = 1,
      paddingH = theme.space.compact,
      paddingV = theme.space.sm,
      gap = 4,
      align = "stretch",
      flexGrow = 1,
    }, {
      renderSubtaskRow(task, props, starredSet),
    }),
  })
end

local function renderTaskCard(task, props, todayStr, starredSet, subtasks)
  local isCompleted = (task.completed == true)
  local isStarred = (starredSet[task.id] == true)
  local isConfirming = (props.confirmDeleteTaskId == task.id)
  local due = if type(task.due_date) == "string" then task.due_date else ""
  local isOverdue = (not isCompleted) and due ~= "" and due < todayStr
  local parentTitle = if isSubtask then taskHierarchy.parentTitle(taskById, task) else ""

  local metaRow = {}
  if due ~= "" then
    local dueText = if isOverdue
      then noctalia.tr("tasks.overdue_badge") .. " · " .. dates.shortDayLabel(due)
      else noctalia.tr("tasks.due_prefix") .. " " .. dates.shortDayLabel(due)
    table.insert(metaRow, taskChip(
      dueText,
      if isOverdue then theme.colors.errorContainer else theme.colors.primaryContainer,
      if isOverdue then theme.colors.onErrorContainer else theme.colors.onPrimaryContainer,
      if isOverdue then "event-busy" else "calendar"
    ))
  end
  if (props.selectedListId or "") == "" and type(task.tasklist_title) == "string" and task.tasklist_title ~= "" then
    table.insert(metaRow, taskChip(
      task.tasklist_title,
      theme.colors.surfaceContainerHigh,
      theme.colors.onSurfaceVariant,
      "checkbox"
    ))
  end
  local infoChildren = {
    typography.label({
      text = task.title or "(Untitled task)",
      fontSize = typography.size.titleMd,
      fontWeight = if isCompleted then "normal" else "bold",
      color = if isCompleted then theme.colors.onSurfaceVariant else theme.colors.onSurface,
      maxLines = 2,
    }),
  }

  if #metaRow > 0 then
    table.insert(infoChildren, ui.row({ gap = theme.space.sm, align = "center" }, metaRow))
  end

  if type(task.notes) == "string" and task.notes ~= "" then
    table.insert(infoChildren, typography.label({
      text = task.notes,
      fontSize = typography.size.bodySm,
      color = theme.colors.onSurfaceVariant,
      maxLines = 2,
    }))
  end

  if type(task.links) == "table" and #task.links > 0 then
    for _, lk in ipairs(task.links) do
      if type(lk.url) == "string" and lk.url ~= "" then
        local targetUrl = lk.url
        table.insert(infoChildren, ui.row({ gap = 4, align = "center" }, {
          ui.button({
            text = tostring(lk.description or "Source link"),
            glyph = "external-link",
            variant = "ghost",
            controlSize = "sm",
            onClick = function()
              if props.onOpenUrl then
                props.onOpenUrl(targetUrl)
              end
            end,
          }),
        }))
      end
    end
  end

  local actionControls
  if isConfirming then
    actionControls = ui.row({ gap = 4, align = "center" }, {
      ui.button({
        text = noctalia.tr("tasks.confirm_delete"),
        variant = "primary",
        controlSize = "sm",
        enabled = not props.busy,
        onClick = function()
          props.onConfirmDelete(task)
        end,
      }),
      ui.button({
        text = noctalia.tr("tasks.cancel"),
        variant = "ghost",
        controlSize = "sm",
        onClick = props.onCancelDelete,
      }),
    })
  else
    local btns = {
      ui.button({
        glyph = "star",
        variant = if isStarred then "secondary" else "ghost",
        controlSize = "sm",
        tooltip = if isStarred then noctalia.tr("tasks.unstar") else noctalia.tr("tasks.star"),
        enabled = not props.busy,
        onClick = function()
          props.onToggleStar(task, not isStarred)
        end,
      }),
    }
    if (not isCompleted) then
      table.insert(btns, ui.button({
        glyph = "plus",
        variant = "ghost",
        controlSize = "sm",
        tooltip = noctalia.tr("tasks.new_subtask"),
        enabled = not props.busy,
        onClick = function()
          props.onNewSubtask(task)
        end,
      }))
    end
    table.insert(btns, ui.button({
      glyph = "edit",
      variant = "ghost",
      controlSize = "sm",
      tooltip = noctalia.tr("tasks.edit"),
      enabled = not props.busy,
      onClick = function()
        props.onEditTask(task)
      end,
    }))
    table.insert(btns, ui.button({
      glyph = "trash",
      variant = "ghost",
      controlSize = "sm",
      tooltip = noctalia.tr("tasks.delete"),
      enabled = not props.busy,
      onClick = function()
        props.onAskDelete(task)
      end,
    }))
    actionControls = ui.row({ gap = 2, align = "center" }, btns)
  end

  local cardChildren = {
    ui.row({
      gap = theme.space.compact,
      align = "center",
      flexGrow = 1,
    }, {
      ui.button({
        glyph = if isCompleted then "circle-check" else "circle",
        variant = if isCompleted then "secondary" else "ghost",
        controlSize = "sm",
        tooltip = if isCompleted then noctalia.tr("tasks.uncomplete") else noctalia.tr("tasks.complete"),
        enabled = not props.busy,
        onClick = function()
          props.onToggleTask(task)
        end,
      }),
      ui.column({ gap = theme.space.xs, align = "stretch", flexGrow = 1 }, infoChildren),
      actionControls,
    }),
  }

  if subtasks ~= nil and #subtasks > 0 then
    local orderedSubtasks = taskOrder.order(task.tasklist_id, task.id, subtasks)
    local childIds = {}
    for _, child in ipairs(orderedSubtasks) do
      table.insert(childIds, child.id)
    end
    local subtaskRows = {}
    for index, child in ipairs(orderedSubtasks) do
      table.insert(subtaskRows, renderSubtaskRow(child, props, starredSet, {
        parentId = task.id,
        siblingIds = childIds,
        index = index,
        count = #orderedSubtasks,
      }))
    end
    table.insert(cardChildren, ui.separator({}))
    table.insert(cardChildren, ui.column({
      gap = theme.space.sm,
      align = "stretch",
      paddingH = 16,
    }, subtaskRows))
  end

  return ui.column({
    fill = if isCompleted then theme.colors.surfaceContainer else theme.colors.surfaceContainerLow,
    radius = theme.radius.lg,
    border = theme.colors.borderSubtle,
    borderWidth = 1,
    padding = theme.space.compact,
    gap = theme.space.compact,
    align = "stretch",
  }, cardChildren)
end

local function renderInlineSubtasksSection(ed, props, formItems)
  local taskById = taskHierarchy.buildTaskById(props.tasks)
  local parentTitle = taskHierarchy.titleForId(taskById, ed.task_id)
  table.insert(formItems, ui.separator({}))

  local childTasks = {}
  local completedCount = 0
  for _, candidate in ipairs(props.tasks or {}) do
    if candidate.parent == ed.task_id and candidate.tasklist_id == ed.tasklist_id then
      table.insert(childTasks, candidate)
      if candidate.completed == true then
        completedCount += 1
      end
    end
  end

  local orderedChildren = taskOrder.order(ed.tasklist_id, ed.task_id, childTasks)
  local childIds = {}
  for _, child in ipairs(orderedChildren) do
    table.insert(childIds, child.id)
  end

  table.insert(formItems, ui.row({ gap = theme.space.sm, align = "center" }, {
    typography.label({
      text = noctalia.tr("tasks.subtasks_heading"),
      fontSize = typography.size.labelLg,
      fontWeight = "bold",
      color = theme.colors.onSurface,
      flexGrow = 1,
    }),
    typography.label({
      text = tostring(completedCount) .. " " .. noctalia.tr("tasks.subtasks_of") .. " " .. tostring(#childTasks) .. " " .. noctalia.tr("tasks.subtasks_completed"),
      fontSize = typography.size.labelMd,
      color = theme.colors.onSurfaceVariant,
      maxLines = 1,
    }),
  }))

  if #childTasks == 0 then
    table.insert(formItems, typography.label({
      text = noctalia.tr("tasks.no_subtasks"),
      fontSize = typography.size.bodySm,
      color = theme.colors.onSurfaceVariant,
    }))
  else
    for index, child in ipairs(orderedChildren) do
      local childObj = child
      local childDone = (childObj.completed == true)
      local rowChildren = {
        ui.button({
          glyph = if childDone then "circle-check" else "circle",
          variant = if childDone then "secondary" else "ghost",
          controlSize = "sm",
          enabled = not props.busy,
          onClick = function()
            props.onToggleTask(childObj)
          end,
        }),
        typography.label({
          text = childObj.title or "(Untitled subtask)",
          fontSize = typography.size.bodySm,
          fontWeight = if childDone then "normal" else "medium",
          color = if childDone then theme.colors.onSurfaceVariant else theme.colors.onSurface,
          flexGrow = 1,
          maxLines = 2,
        }),
      }
      local moveControls = renderMoveControls(childObj, props, {
        parentId = ed.task_id,
        siblingIds = childIds,
        index = index,
        count = #orderedChildren,
      })
      if moveControls ~= nil then
        table.insert(rowChildren, moveControls)
      end
      table.insert(rowChildren, ui.button({
        glyph = "edit",
        variant = "ghost",
        controlSize = "sm",
        tooltip = noctalia.tr("tasks.edit"),
        enabled = not props.busy,
        onClick = function()
          props.onEditTask(childObj)
        end,
      }))
      table.insert(rowChildren, ui.button({
        glyph = "trash",
        variant = "ghost",
        controlSize = "sm",
        tooltip = noctalia.tr("tasks.delete"),
        enabled = not props.busy,
        onClick = function()
          props.onConfirmDelete(childObj)
        end,
      }))
      table.insert(formItems, ui.row({
        fill = theme.colors.surfaceContainer,
        radius = theme.radius.sm,
        paddingH = theme.space.sm,
        paddingV = 5,
        gap = theme.space.xs,
        align = "center",
      }, rowChildren))
    end
  end

  table.insert(formItems, ui.row({ gap = theme.space.xs, align = "center" }, {
    ui.input({
      key = "inline_sub_" .. tostring(ed.seedKey) .. "_" .. tostring(props.inlineSubtaskKey or 0),
      value = props.inlineSubtaskInput or "",
      placeholder = noctalia.tr("tasks.subtask_placeholder"),
      flexGrow = 1,
      onChange = props.onInlineSubtaskChange,
    }),
    ui.button({
      text = noctalia.tr("tasks.add_inline_subtask"),
      glyph = "plus",
      variant = "secondary",
      controlSize = "sm",
      enabled = not props.busy,
      onClick = function()
        props.onAddInlineSubtask(ed)
      end,
    }),
  }))
end

local function renderEditor(props)
  local ed = props.editor
  local tasklists = props.tasklists or {}
  local effectiveLists = {}
  for _, tl in ipairs(tasklists) do
    table.insert(effectiveLists, tl)
  end
  if #effectiveLists == 0 then
    table.insert(effectiveLists, { id = "@default", title = noctalia.tr("tasks.default_list") })
  end

  local listOptions = {}
  local selectedListIdx0 = 0
  for i, tl in ipairs(effectiveLists) do
    table.insert(listOptions, tl.title)
    if tl.id == ed.target_list_id then
      selectedListIdx0 = i - 1
    end
  end

  local headingText = noctalia.tr("tasks.create_title")
  if ed.task_id ~= "" then
    headingText = noctalia.tr("tasks.edit_title")
  elseif ed.parent ~= "" then
    headingText = noctalia.tr("tasks.create_subtask_title")
  end

  local primaryBtnText = if props.busy then noctalia.tr("tasks.saving") else (if props.editorConflict then noctalia.tr("sync.conflict_overwrite") else noctalia.tr("tasks.save"))
  local cancelBtnText = if props.editorConflict then noctalia.tr("sync.discard_changes") else noctalia.tr("tasks.cancel")
  local primaryClick = if props.editorConflict then props.onForceSaveEditor else props.onSaveEditor

  local cardItems = {
    ui.row({ align = "center", gap = theme.space.xs }, {
      ui.glyph({ name = "checkbox", size = 16, color = theme.colors.primary }),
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
    }),
  }

  if ed.task_id == "" and ed.parent == "" then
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
        variant = "ghost",
        controlSize = "sm",
        flexGrow = 1,
        onClick = props.onSwitchToCreateEvent,
      }),
      ui.button({
        text = noctalia.tr("create_modes.task"),
        glyph = "checkbox",
        variant = "primary",
        controlSize = "sm",
        flexGrow = 1,
        onClick = function() end,
      }),
      ui.button({
        text = noctalia.tr("create_modes.birthday"),
        glyph = "gift",
        variant = "ghost",
        controlSize = "sm",
        flexGrow = 1,
        onClick = props.onSwitchToCreateBirthday,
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

  if ed.parent == "" then
    table.insert(formItems, ui.row({ gap = theme.space.sm, align = "stretch" }, {
      ui.column({ gap = 4, flexGrow = 1, align = "stretch" }, {
        typography.label({ text = noctalia.tr("tasks.fields.list"), fontSize = 12, color = theme.colors.onSurfaceVariant }),
        ui.select({
          options = listOptions,
          selectedIndex = selectedListIdx0,
          onChange = function(rawIdx)
            local idx = (tonumber(rawIdx) or 0) + 1
            local chosen = effectiveLists[idx]
            if chosen then
              ed.target_list_id = chosen.id
            end
          end,
        }),
      }),
      ui.column({ gap = 4, flexGrow = 1, align = "stretch" }, {
        typography.label({ text = noctalia.tr("tasks.fields.due_date"), fontSize = 12, color = theme.colors.onSurfaceVariant }),
        ui.input({
          key = "task_due_" .. tostring(ed.seedKey),
          value = ed.due_date,
          placeholder = "2026-12-20",
          onChange = function(v)
            ed.due_date = if type(v) == "string" then v else ""
          end,
        }),
      }),
    }))
  else
    table.insert(formItems, typography.label({
      text = noctalia.tr("tasks.subtask_limit_note"),
      fontSize = 12,
      color = theme.colors.secondary,
      maxLines = 2,
    }))
  end

  table.insert(formItems, typography.label({ text = noctalia.tr("tasks.fields.title"), fontSize = 12, color = theme.colors.onSurfaceVariant }))
  table.insert(formItems, ui.input({
    key = "task_title_" .. tostring(ed.seedKey),
    value = ed.title,
    placeholder = noctalia.tr("tasks.fields.title_placeholder"),
    focus = true,
    onChange = function(v)
      ed.title = if type(v) == "string" then v else ""
    end,
  }))

  table.insert(formItems, typography.label({ text = noctalia.tr("tasks.fields.notes"), fontSize = 12, color = theme.colors.onSurfaceVariant }))
  local notesHeight = typography.multilineInputHeight(ed.notes)
  table.insert(formItems, ui.input({
    key = "task_notes_" .. tostring(ed.seedKey) .. "_" .. tostring(notesHeight),
    value = ed.notes,
    placeholder = noctalia.tr("tasks.fields.notes_placeholder"),
    multiline = true,
    submitOnEnter = false,
    focus = ed.notesFocus == true,
    height = notesHeight,
    onChange = function(v)
      local nextValue = if type(v) == "string" then v else ""
      local previousHeight = typography.multilineInputHeight(ed.notes)
      ed.notes = nextValue
      if typography.multilineInputHeight(nextValue) ~= previousHeight then
        ed.notesFocus = true
        props.onEditorTextChange()
        ed.notesFocus = false
      end
    end,
  }))

  table.insert(formItems, typography.label({
    text = noctalia.tr("tasks.api_date_note"),
    fontSize = 12,
    color = theme.colors.onSurfaceVariant,
    maxLines = 2,
  }))

  if ed.task_id ~= "" and ed.parent == "" then
    renderInlineSubtasksSection(ed, props, formItems)
  end

  table.insert(cardItems, ui.column({
    gap = theme.space.sm,
    align = "stretch",
    paddingH = 4,
  }, formItems))
  table.insert(cardItems, ui.row({ gap = theme.space.sm, align = "center" }, {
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
  }))

  return ui.column({
    gap = theme.space.sm,
    padding = theme.space.md,
    paddingH = 14,
    radius = theme.radius.md,
    fill = theme.colors.surfaceCard,
    align = "stretch",
    flexGrow = 1,
  }, cardItems)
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
          ui.glyph({ name = "checkbox", size = 18, color = theme.colors.primary }),
          typography.label({
            text = noctalia.tr("tasks.not_connected_title"),
            fontSize = 14,
            fontWeight = "bold",
            color = theme.colors.onSurface,
          }),
        }),
        typography.label({
          text = noctalia.tr("tasks.not_connected_hint"),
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

  -- The editor takes the full body so its fields and subtask list fit without
  -- squeezing the task cards into an unreadably narrow column. The whole editor
  -- scrolls as one card so the save controls stay reachable.
  if props.editor ~= nil then
    return ui.scroll({ height = 470, flexGrow = 1, fill = true }, {
      ui.column({ gap = theme.space.sm, align = "stretch" }, {
        renderEditor(props),
      }),
    })
  end

  local activeFilter = props.taskFilter or "today"
  local selectedListId = props.selectedListId or ""
  local tasklists = props.tasklists or {}
  local searchQuery = props.searchQuery or ""
  local todayStr = dates.today()
  local starredSet = buildStarredSet(props.starredTaskIds)
  local taskById = taskHierarchy.buildTaskById(props.tasks)

  local listOptions = { noctalia.tr("tasks.all_lists") }
  local listIds = { "" }
  local selectedIdx0 = 0
  local selectedListTitle = ""
  for _, tl in ipairs(tasklists) do
    table.insert(listOptions, tl.title)
    table.insert(listIds, tl.id)
    if tl.id == selectedListId then
      selectedIdx0 = #listOptions - 1
      selectedListTitle = tl.title
    end
  end

  local filterButtons = {}
  for _, filter in ipairs(FILTER_MODES) do
    local isSelected = (activeFilter == filter.id)
    table.insert(filterButtons, ui.button({
      text = noctalia.tr(filter.labelKey),
      variant = if isSelected then "secondary" else "ghost",
      controlSize = "sm",
      flexGrow = 1,
      onClick = function()
        if props.onSelectFilter then
          props.onSelectFilter(filter.id)
        end
      end,
    }))
  end

  local searchRowChildren = {
    ui.input({
      key = "task_search_" .. tostring(props.searchInputKey or 0),
      value = searchQuery,
      placeholder = noctalia.tr("tasks.search_placeholder"),
      flexGrow = 1,
      onChange = props.onSearchQueryChange,
    }),
  }
  if searchQuery ~= "" then
    table.insert(searchRowChildren, ui.button({
      glyph = "x",
      variant = "ghost",
      controlSize = "sm",
      onClick = props.onClearSearch,
    }))
  end

  local allTasks = props.tasks or {}
  local visibleTasks = filterTasks(allTasks, selectedListId, activeFilter, todayStr, searchQuery, starredSet)
  local visibleById = {}
  local taskById = {}
  for _, t in ipairs(visibleTasks) do
    visibleById[t.id] = true
  end
  for _, t in ipairs(allTasks) do
    taskById[t.id] = t
  end

  -- Group every subtask under its owning task. If only its subtasks match the
  -- current filter, include the parent card too so the relation stays obvious.
  local subtasksByParent = {}
  local parentNeeded = {}
  for _, t in ipairs(visibleTasks) do
    local parentId = if type(t.parent) == "string" then t.parent else ""
    if parentId ~= "" then
      local parent = taskById[parentId]
      if parent ~= nil and parent.tasklist_id == t.tasklist_id and not visibleById[parentId] then
        parentNeeded[parentId] = true
      end
    end
  end
  for _, t in ipairs(allTasks) do
    local parentId = if type(t.parent) == "string" then t.parent else ""
    if parentId ~= "" and (selectedListId == "" or t.tasklist_id == selectedListId) then
      if subtasksByParent[parentId] == nil then
        subtasksByParent[parentId] = {}
      end
      table.insert(subtasksByParent[parentId], t)
    end
  end

  local rows = {}
  local renderedParents = {}
  -- Tasks that match the filter keep their normal order.
  for _, t in ipairs(allTasks) do
    local parentId = if type(t.parent) == "string" then t.parent else ""
    if parentId == "" and visibleById[t.id] then
      renderedParents[t.id] = true
      table.insert(rows, renderTaskCard(t, props, todayStr, starredSet, subtasksByParent[t.id]))
    end
  end
  -- A parent that only matched through a child is surfaced at the top so the
  -- matching subtasks stay visible instead of being buried further down.
  local matchedGroups = {}
  for _, t in ipairs(allTasks) do
    local parentId = if type(t.parent) == "string" then t.parent else ""
    if parentId == "" and parentNeeded[t.id] and not visibleById[t.id] then
      renderedParents[t.id] = true
      table.insert(matchedGroups, renderTaskCard(t, props, todayStr, starredSet, subtasksByParent[t.id]))
    end
  end
  for i = #matchedGroups, 1, -1 do
    table.insert(rows, 1, matchedGroups[i])
  end
  -- Keep a subtask reachable when its parent is missing from the synced data.
  for _, t in ipairs(visibleTasks) do
    local parentId = if type(t.parent) == "string" then t.parent else ""
    if parentId ~= "" and not renderedParents[parentId] then
      table.insert(rows, renderStandaloneSubtaskCard(t, props, todayStr, starredSet))
    end
  end

  local contentNode
  if #rows == 0 then
    contentNode = ui.scroll({ height = 330, flexGrow = 1, fill = true }, {
      ui.column({
        gap = theme.space.sm,
        padding = theme.space.lg,
        radius = theme.radius.md,
        fill = theme.colors.surfaceCard,
        align = "stretch",
      }, {
        ui.row({ gap = theme.space.sm, align = "center" }, {
          ui.glyph({ name = "checkbox", size = 18, color = theme.colors.primary }),
          typography.label({
            text = noctalia.tr("tasks.empty_title"),
            fontSize = 14,
            fontWeight = "bold",
            color = theme.colors.onSurface,
          }),
        }),
        typography.label({
          text = noctalia.tr("tasks.empty_hint"),
          fontSize = 12,
          color = theme.colors.onSurfaceVariant,
          maxLines = 3,
        }),
      }),
    })
  else
    contentNode = ui.scroll({ height = 330, flexGrow = 1, fill = true }, {
      ui.column({ gap = theme.space.compact, align = "stretch", paddingH = 2 }, rows),
    })
  end

  local topChildren = {
    ui.row({ align = "center", gap = theme.space.sm }, {
      ui.select({
        options = listOptions,
        selectedIndex = selectedIdx0,
        flexGrow = 1,
        onChange = function(rawIdx)
          local idx = (tonumber(rawIdx) or 0) + 1
          local nextId = listIds[idx] or ""
          if props.onSelectList then
            props.onSelectList(nextId)
          end
        end,
      }),
      ui.button({
        text = noctalia.tr("tasks.new_list"),
        glyph = "plus",
        variant = "secondary",
        controlSize = "sm",
        enabled = (props.configured == true) and (not props.busy),
        onClick = props.onOpenNewList,
      }),
      ui.button({
        text = noctalia.tr("tasks.new_task"),
        glyph = "plus",
        variant = "primary",
        controlSize = "sm",
        enabled = (props.configured == true) and (not props.busy),
        onClick = props.onNewTask,
      }),
    }),
  }

  if props.listEditor ~= nil then
    local led = props.listEditor
    table.insert(topChildren, ui.row({
      fill = theme.colors.surfaceContainerLow,
      radius = theme.radius.md,
      padding = theme.space.sm,
      gap = theme.space.xs,
      align = "center",
    }, {
      ui.input({
        key = "list_ed_" .. tostring(led.seedKey or 0),
        value = led.title or "",
        placeholder = noctalia.tr("tasks.list_title_placeholder"),
        flexGrow = 1,
        focus = true,
        onChange = function(v)
          led.title = if type(v) == "string" then v else ""
        end,
      }),
      ui.button({
        text = noctalia.tr("tasks.save_list"),
        glyph = "check",
        variant = "primary",
        controlSize = "sm",
        enabled = not props.busy,
        onClick = props.onSaveListEditor,
      }),
      ui.button({
        glyph = "x",
        variant = "ghost",
        controlSize = "sm",
        onClick = props.onCancelListEditor,
      }),
    }))
  elseif selectedListId ~= "" and props.configured == true then
    local activeCount = 0
    local completedCount = 0
    for _, t in ipairs(props.tasks or {}) do
      if t.tasklist_id == selectedListId then
        if t.completed == true then
          completedCount += 1
        else
          activeCount += 1
        end
      end
    end

    local listActions = {
      ui.button({
        text = noctalia.tr("tasks.rename_list"),
        glyph = "edit",
        variant = "ghost",
        controlSize = "sm",
        enabled = not props.busy,
        onClick = function()
          props.onOpenRenameList(selectedListId, selectedListTitle)
        end,
      }),
    }
    if props.confirmClearCompleted then
      table.insert(listActions, ui.button({
        text = noctalia.tr("tasks.confirm_clear_completed"),
        variant = "primary",
        controlSize = "sm",
        enabled = not props.busy,
        onClick = function()
          props.onConfirmClearCompleted(selectedListId)
        end,
      }))
      table.insert(listActions, ui.button({
        text = noctalia.tr("tasks.cancel"),
        variant = "ghost",
        controlSize = "sm",
        onClick = props.onCancelClearCompleted,
      }))
    else
      table.insert(listActions, ui.button({
        text = noctalia.tr("tasks.clear_completed"),
        glyph = "check",
        variant = "ghost",
        controlSize = "sm",
        enabled = not props.busy,
        onClick = props.onAskClearCompleted,
      }))
    end
    if props.confirmDeleteList then
      table.insert(listActions, ui.button({
        text = noctalia.tr("tasks.confirm_delete_list"),
        variant = "primary",
        controlSize = "sm",
        enabled = not props.busy,
        onClick = function()
          props.onConfirmDeleteList(selectedListId)
        end,
      }))
      table.insert(listActions, ui.button({
        text = noctalia.tr("tasks.cancel"),
        variant = "ghost",
        controlSize = "sm",
        onClick = props.onCancelDeleteList,
      }))
    else
      table.insert(listActions, ui.button({
        text = noctalia.tr("tasks.delete_list"),
        glyph = "trash",
        variant = "ghost",
        controlSize = "sm",
        enabled = not props.busy,
        onClick = props.onAskDeleteList,
      }))
    end
    table.insert(topChildren, ui.row({
      fill = theme.colors.surfaceContainerLow,
      radius = theme.radius.sm,
      paddingH = theme.space.compact,
      paddingV = theme.space.xs,
      gap = theme.space.sm,
      align = "center",
    }, {
      typography.label({
        text = selectedListTitle .. " · " .. tostring(activeCount) .. " " .. noctalia.tr("tasks.list_summary_active") .. ", " .. tostring(completedCount) .. " " .. noctalia.tr("tasks.list_summary_completed"),
        fontSize = typography.size.labelMd,
        color = theme.colors.onSurfaceVariant,
        flexGrow = 1,
        maxLines = 1,
      }),
      ui.row({ gap = 2, align = "center" }, listActions),
    }))
  end

  table.insert(topChildren, ui.row({
    align = "center",
    gap = theme.space.xs,
    fill = theme.colors.surfaceContainerLow,
    radius = theme.radius.pill,
    paddingH = theme.space.compact,
  }, {
    ui.glyph({ name = "search", size = 14, color = theme.colors.onSurfaceVariant }),
    table.unpack(searchRowChildren),
  }))
  table.insert(topChildren, ui.row({
    fill = theme.colors.surfaceContainerLow,
    radius = theme.radius.pill,
    padding = theme.space.xs,
    gap = theme.space.xs,
    align = "center",
  }, filterButtons))
  table.insert(topChildren, contentNode)

  return ui.column({ gap = theme.space.sm, align = "stretch", flexGrow = 1 }, topChildren)
end

return M