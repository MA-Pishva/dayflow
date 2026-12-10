--!nonstrict
-- lib/ui_tasks.luau
-- Tasks tab UI: list CRUD, Starred/Today/Upcoming/Completed/All filters, inline subtasks, and Task editor.

local dates = require("./dates.luau")
local theme = require("./theme.luau")
local typography = require("./typography.luau")
local taskHierarchy = require("./task_hierarchy.luau")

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

local function renderTaskCard(task, props, todayStr, isSubtask, starredSet, taskById)
  local isCompleted = (task.completed == true)
  local isStarred = (starredSet[task.id] == true)
  local isConfirming = (props.confirmDeleteTaskId == task.id)
  local due = if type(task.due_date) == "string" then task.due_date else ""
  local isOverdue = (not isCompleted) and due ~= "" and due < todayStr
  local parentTitle = if isSubtask then taskHierarchy.parentTitle(taskById, task) else ""

  local metaParts = {}
  if due ~= "" then
    if isOverdue then
      table.insert(metaParts, noctalia.tr("tasks.overdue_badge") .. " · " .. dates.shortDayLabel(due))
    else
      table.insert(metaParts, noctalia.tr("tasks.due_prefix") .. " " .. dates.shortDayLabel(due))
    end
  end
  if (props.selectedListId or "") == "" and type(task.tasklist_title) == "string" and task.tasklist_title ~= "" then
    table.insert(metaParts, task.tasklist_title)
  end

  local infoChildren = {
    typography.label({
      text = task.title or "(Untitled task)",
      fontSize = 13,
      fontWeight = if isCompleted then "normal" else "bold",
      color = if isCompleted then theme.colors.onSurfaceVariant else theme.colors.onSurface,
      maxLines = 2,
    }),
  }

  if isSubtask then
    local badgeText = if parentTitle ~= ""
      then noctalia.tr("tasks.subtask_of") .. " " .. parentTitle
      else noctalia.tr("tasks.subtask_badge")
    table.insert(infoChildren, ui.row({
      fill = theme.colors.primaryTint,
      radius = theme.radius.pill,
      paddingH = 8,
      paddingV = 2,
      gap = 4,
      align = "center",
    }, {
      typography.label({
        text = badgeText,
        fontSize = 10,
        fontWeight = "medium",
        color = theme.colors.primary,
        maxLines = 1,
      }),
    }))
  end

  if #metaParts > 0 then
    table.insert(infoChildren, typography.label({
      text = table.concat(metaParts, "  ·  "),
      fontSize = 11,
      color = if isOverdue then theme.colors.error else theme.colors.primary,
      maxLines = 2,
    }))
  end

  if type(task.notes) == "string" and task.notes ~= "" then
    table.insert(infoChildren, typography.label({
      text = task.notes,
      fontSize = 11,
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
    if (not isSubtask) and (not isCompleted) then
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

  local card = ui.row({
    fill = if isSubtask then theme.colors.surfacePill else theme.colors.surfaceCard,
    radius = theme.radius.sm,
    paddingH = 10,
    paddingV = 8,
    gap = 8,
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
    ui.column({ gap = 3, align = "stretch", flexGrow = 1 }, infoChildren),
    actionControls,
  })

  if isSubtask then
    return ui.row({ gap = 6, align = "center", paddingH = 8 }, {
      ui.glyph({ name = "corner-down-right", size = 14, color = theme.colors.primary }),
      card,
    })
  end
  return card
end

local function renderInlineSubtasksSection(ed, props, formItems)
  local taskById = taskHierarchy.buildTaskById(props.tasks)
  local parentTitle = taskHierarchy.titleForId(taskById, ed.task_id)
  table.insert(formItems, ui.separator({}))
  table.insert(formItems, typography.label({
    text = noctalia.tr("tasks.subtasks_for") .. " " .. parentTitle,
    fontSize = 12,
    fontWeight = "bold",
    color = theme.colors.primary,
  }))

  local childTasks = {}
  for _, candidate in ipairs(props.tasks or {}) do
    if candidate.parent == ed.task_id and candidate.tasklist_id == ed.tasklist_id then
      table.insert(childTasks, candidate)
    end
  end

  if #childTasks == 0 then
    table.insert(formItems, typography.label({
      text = noctalia.tr("tasks.no_subtasks"),
      fontSize = 11,
      color = theme.colors.onSurfaceVariant,
    }))
  else
    for _, child in ipairs(childTasks) do
      local childObj = child
      local childDone = (childObj.completed == true)
      table.insert(formItems, ui.row({
        fill = theme.colors.surface,
        radius = theme.radius.sm,
        paddingH = 8,
        paddingV = 4,
        gap = theme.space.xs,
        align = "center",
      }, {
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
          fontSize = 12,
          color = if childDone then theme.colors.onSurfaceVariant else theme.colors.onSurface,
          flexGrow = 1,
          maxLines = 2,
        }),
        ui.button({
          glyph = "trash",
          variant = "ghost",
          controlSize = "sm",
          enabled = not props.busy,
          onClick = function()
            props.onConfirmDelete(childObj)
          end,
        }),
      }))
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
        fontSize = 14,
        fontWeight = "bold",
        color = theme.colors.onSurface,
        flexGrow = 1,
        maxLines = 1,
      }),
      ui.button({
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
      fill = theme.colors.surface,
      radius = theme.radius.sm,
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
        fontSize = 11,
        color = theme.colors.error,
        maxLines = 3,
        flexGrow = 1,
      }),
    }))
  end

  if ed.parent == "" then
    table.insert(formItems, typography.label({ text = noctalia.tr("tasks.fields.list"), fontSize = 11, color = theme.colors.onSurfaceVariant }))
    table.insert(formItems, ui.select({
      options = listOptions,
      selectedIndex = selectedListIdx0,
      onChange = function(rawIdx)
        local idx = (tonumber(rawIdx) or 0) + 1
        local chosen = effectiveLists[idx]
        if chosen then
          ed.target_list_id = chosen.id
        end
      end,
    }))
  else
    table.insert(formItems, typography.label({
      text = noctalia.tr("tasks.subtask_limit_note"),
      fontSize = 11,
      color = theme.colors.secondary,
      maxLines = 2,
    }))
  end

  table.insert(formItems, typography.label({ text = noctalia.tr("tasks.fields.title"), fontSize = 11, color = theme.colors.onSurfaceVariant }))
  table.insert(formItems, ui.input({
    key = "task_title_" .. tostring(ed.seedKey),
    value = ed.title,
    placeholder = noctalia.tr("tasks.fields.title_placeholder"),
    focus = true,
    onChange = function(v)
      ed.title = if type(v) == "string" then v else ""
    end,
  }))

  table.insert(formItems, typography.label({ text = noctalia.tr("tasks.fields.due_date"), fontSize = 11, color = theme.colors.onSurfaceVariant }))
  table.insert(formItems, ui.input({
    key = "task_due_" .. tostring(ed.seedKey),
    value = ed.due_date,
    placeholder = "2026-12-20",
    onChange = function(v)
      ed.due_date = if type(v) == "string" then v else ""
    end,
  }))

  table.insert(formItems, typography.label({
    text = noctalia.tr("tasks.api_date_note"),
    fontSize = 11,
    color = theme.colors.onSurfaceVariant,
    maxLines = 2,
  }))

  table.insert(formItems, typography.label({ text = noctalia.tr("tasks.fields.notes"), fontSize = 11, color = theme.colors.onSurfaceVariant }))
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

  if ed.task_id ~= "" and ed.parent == "" then
    renderInlineSubtasksSection(ed, props, formItems)
  end

  table.insert(cardItems, ui.scroll({ height = 480, maxHeight = 480, flexGrow = 1, fill = true }, {
    ui.column({ gap = theme.space.sm, align = "stretch", paddingH = 4 }, formItems),
  }))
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

  local visibleTasks = filterTasks(props.tasks or {}, selectedListId, activeFilter, todayStr, searchQuery, starredSet)
  local visibleById = {}
  local subtasksByParent = {}
  for _, t in ipairs(visibleTasks) do
    visibleById[t.id] = true
    if type(t.parent) == "string" and t.parent ~= "" then
      if subtasksByParent[t.parent] == nil then
        subtasksByParent[t.parent] = {}
      end
      table.insert(subtasksByParent[t.parent], t)
    end
  end

  local rows = {}
  for _, t in ipairs(visibleTasks) do
    local parentId = if type(t.parent) == "string" then t.parent else ""
    if parentId == "" or not visibleById[parentId] then
      local renderAsSub = (parentId ~= "")
      local kids = subtasksByParent[t.id]
      if parentId == "" and kids ~= nil then
        local groupItems = {
          renderTaskCard(t, props, todayStr, false, starredSet, taskById),
        }
        for _, child in ipairs(kids) do
          table.insert(groupItems, renderTaskCard(child, props, todayStr, true, starredSet, taskById))
        end
        table.insert(rows, ui.column({
          gap = theme.space.sm,
          padding = theme.space.sm,
          radius = theme.radius.lg,
          fill = theme.colors.surfaceCard,
          align = "stretch",
        }, groupItems))
      else
        table.insert(rows, renderTaskCard(t, props, todayStr, renderAsSub, starredSet, taskById))
      end
    end
  end

  local contentNode
  if #rows == 0 then
    contentNode = ui.scroll({ height = 480, maxHeight = 480, flexGrow = 1, fill = true }, {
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
    contentNode = ui.scroll({ height = 480, maxHeight = 480, flexGrow = 1, fill = true }, {
      ui.column({ gap = theme.space.xs, align = "stretch", paddingH = 2 }, rows),
    })
  end

  local topChildren = {
    ui.row({ align = "center", gap = theme.space.sm }, {
      ui.row({
        fill = theme.colors.surfaceCard,
        radius = theme.radius.pill,
        padding = theme.space.xs,
        gap = theme.space.xs,
        align = "center",
        flexGrow = 1,
      }, filterButtons),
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
      fill = theme.colors.surfaceCard,
      radius = theme.radius.sm,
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
    table.insert(topChildren, ui.row({ gap = theme.space.xs, align = "center" }, listActions))
  end

  table.insert(topChildren, ui.row({ align = "center", gap = theme.space.xs }, searchRowChildren))
  local workspace = contentNode
  if props.editor ~= nil then
    workspace = ui.row({ gap = theme.space.md, align = "stretch", flexGrow = 1 }, {
      ui.column({ align = "stretch", flexGrow = 1 }, { contentNode }),
      renderEditor(props),
    })
  end
  table.insert(topChildren, workspace)

  return ui.column({ gap = theme.space.sm, align = "stretch", flexGrow = 1 }, topChildren)
end

return M