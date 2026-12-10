--!nonstrict
-- panel.luau
-- Unified organizer panel entry: renders the Calendar, Tasks, Keep Notes, and account settings.

local cache = require("./lib/cache.luau")
local dates = require("./lib/dates.luau")
local state = require("./lib/state.luau")
local theme = require("./lib/theme.luau")
local typography = require("./lib/typography.luau")
local uiNav = require("./lib/ui_nav.luau")
local uiCalendar = require("./lib/ui_calendar.luau")
local uiTasks = require("./lib/ui_tasks.luau")
local uiNotes = require("./lib/ui_notes.luau")
local uiOnboarding = require("./lib/ui_onboarding.luau")

local client = state.new("panel")
local browserClient = state.new("browser")

local activeTab = "calendar" -- "calendar" | "tasks" | "notes"
local calendarView = "month" -- "month" | "week" | "day" | "upcoming"
local calendarAgendaRange = "month" -- "month" | "week" | "day"
local selectedDate = dates.today()
local selectedCalendarId = ""
local calendarSearchQuery = ""
local calendarSearchActive = false
local calendarSearchKey = 0
local freeBusyVisible = false
local drivePickerOpen = false
local driveSearchQuery = ""
local driveSearchKey = 0

local taskFilter = "today" -- "today" | "upcoming" | "starred" | "completed" | "all"
local selectedTasklistId = ""
local taskSearchQuery = ""
local taskSearchKey = 0
local noteSearchQuery = ""
local noteSearchKey = 0
local noteTitleInput = ""
local noteContentInput = ""
local noteContentFocus = false
local noteComposerKey = 0
local confirmDeleteNoteId = nil
local listEditor = nil
local confirmDeleteList = false
local confirmClearCompleted = false
local inlineSubtaskInput = ""
local inlineSubtaskKey = 0
local pendingInlineSubtask = nil

local showAccount = false
local showAdvancedOAuth = true
local confirmDisconnect = false
local confirmDeleteEventId = nil
local confirmDeleteTaskId = nil
local feedbackError = ""
local editorError = ""
local editorConflict = false
local taskEditorError = ""
local taskEditorConflict = false
local eventEditor = nil
local taskEditor = nil
local editorSeedCounter = 0
local optimisticCalendar = nil
local optimisticTasks = nil

local clientIdInput = ""
local clientIdSeed = ""
local clientIdKey = 0
local clientSecretInput = ""
local clientSecretKey = 0

local render

local function currentStatus()
  local st = noctalia.state.get("organizer_status")
  if type(st) == "table" then
    return st
  end
  return { state = "not_connected", configured = false, connected = false, hasKeepScope = false, keyringAvailable = true }
end

local function formatError(errorKind, message)
  if type(message) ~= "string" or message == "" then
    return ""
  end
  if type(errorKind) == "string" and errorKind ~= "" then
    return "[" .. errorKind .. "] " .. message
  end
  return message
end

local function currentCalendar()
  local cal = noctalia.state.get("organizer_calendar")
  if type(cal) == "table" then
    return cal
  end
  return { timeZone = "UTC", calendars = {}, events = {}, eventColors = {}, searchResults = {}, driveFiles = {} }
end

local function currentTasks()
  local tstate = noctalia.state.get("organizer_tasks")
  if type(tstate) == "table" then
    return tstate
  end
  return { tasklists = {}, tasks = {}, starredTaskIds = {} }
end

local function currentNotes()
  local notes = noctalia.state.get("organizer_notes")
  if type(notes) == "table" then
    return notes
  end
  return { notes = {}, errorKind = "", error = "" }
end

local function resetNotesUi()
  noteSearchQuery = ""
  noteSearchKey += 1
  noteTitleInput = ""
  noteContentInput = ""
  noteContentFocus = false
  noteComposerKey += 1
  confirmDeleteNoteId = nil
end

local function shallowCopy(value)
  local out = {}
  if type(value) == "table" then
    for key, item in pairs(value) do
      out[key] = item
    end
  end
  return out
end

local function cloneRows(rows)
  local out = {}
  if type(rows) == "table" then
    for _, row in ipairs(rows) do
      table.insert(out, shallowCopy(row))
    end
  end
  return out
end

local function cloneCalendarData(value)
  local out = shallowCopy(value)
  out.calendars = cloneRows(value.calendars)
  out.events = cloneRows(value.events)
  out.searchResults = cloneRows(value.searchResults)
  return out
end

local function cloneTasksData(value)
  local out = shallowCopy(value)
  out.tasklists = cloneRows(value.tasklists)
  out.tasks = cloneRows(value.tasks)
  out.starredTaskIds = if type(value.starredTaskIds) == "table" then table.clone(value.starredTaskIds) else {}
  return out
end

local function replaceById(rows, id, replacement)
  for index, row in ipairs(rows) do
    if row.id == id then
      rows[index] = replacement
      return true
    end
  end
  return false
end

local function retainExistingStars(tasks)
  local existingIds = {}
  for _, task in ipairs(tasks.tasks) do
    existingIds[task.id] = true
  end
  local starred = {}
  for _, id in ipairs(tasks.starredTaskIds) do
    if existingIds[id] then table.insert(starred, id) end
  end
  tasks.starredTaskIds = starred
end

local function applyOptimisticMutation(op, args, calendar, tasks)
  local payload = if type(args) == "table" then args else {}
  if op == "calendar_create" or op == "calendar_update" then
    local event = shallowCopy(payload.event)
    local eventId = if type(payload.event_id) == "string" then payload.event_id else "optimistic-" .. tostring(noctalia.nowMs())
    event.id = eventId
    event.calendar_id = payload.calendar_id
    event.inclusive_end_date = if event.is_all_day == true
      then dates.addDays(event.end_date, -1)
      else event.end_date
    event.sort_key = event.start_date .. "T" .. (event.start_time or "00:00")
    if not replaceById(calendar.events, eventId, event) then
      table.insert(calendar.events, event)
    end
    replaceById(calendar.searchResults, eventId, event)
    return true
  elseif op == "calendar_delete" then
    local function withoutEvent(rows)
      local out = {}
      for _, row in ipairs(rows) do
        if row.id ~= payload.event_id then table.insert(out, row) end
      end
      return out
    end
    calendar.events = withoutEvent(calendar.events)
    calendar.searchResults = withoutEvent(calendar.searchResults)
    return true
  elseif op == "tasks_create" or op == "tasks_update" then
    local taskData = shallowCopy(payload.task)
    local taskId = if type(payload.task_id) == "string" then payload.task_id else "optimistic-" .. tostring(noctalia.nowMs())
    local existing
    for _, row in ipairs(tasks.tasks) do
      if row.id == taskId then existing = row break end
    end
    local task = shallowCopy(existing)
    for key, value in pairs(taskData) do task[key] = value end
    task.id = taskId
    task.tasklist_id = payload.target_list_id or payload.tasklist_id
    for _, list in ipairs(tasks.tasklists) do
      if list.id == task.tasklist_id then task.tasklist_title = list.title break end
    end
    task.completed = task.status == "completed"
    if not replaceById(tasks.tasks, taskId, task) then table.insert(tasks.tasks, task) end
    return true
  elseif op == "tasks_toggle" or op == "tasks_star" then
    for index, task in ipairs(tasks.tasks) do
      if task.id == payload.task_id then
        local updated = shallowCopy(task)
        if op == "tasks_toggle" then
          updated.completed = payload.completed == true
          updated.status = if updated.completed then "completed" else "needsAction"
        else
          updated.starred = payload.starred == true
          local starred = {}
          for _, id in ipairs(tasks.starredTaskIds) do
            if id ~= payload.task_id then table.insert(starred, id) end
          end
          if updated.starred then table.insert(starred, payload.task_id) end
          tasks.starredTaskIds = starred
        end
        tasks.tasks[index] = updated
        return true
      end
    end
  elseif op == "tasks_delete" then
    local out = {}
    for _, task in ipairs(tasks.tasks) do
      if task.id ~= payload.task_id and task.parent ~= payload.task_id then table.insert(out, task) end
    end
    tasks.tasks = out
    retainExistingStars(tasks)
    return true
  elseif op == "tasks_clear_completed" then
    local out = {}
    for _, task in ipairs(tasks.tasks) do
      if task.tasklist_id ~= payload.tasklist_id or task.completed ~= true then table.insert(out, task) end
    end
    tasks.tasks = out
    retainExistingStars(tasks)
    return true
  elseif op == "tasklists_create" then
    table.insert(tasks.tasklists, { id = "optimistic-" .. tostring(noctalia.nowMs()), title = payload.title })
    return true
  elseif op == "tasklists_update" then
    for index, list in ipairs(tasks.tasklists) do
      if list.id == payload.tasklist_id then
        local updated = shallowCopy(list)
        updated.title = payload.title
        tasks.tasklists[index] = updated
        for taskIndex, task in ipairs(tasks.tasks) do
          if task.tasklist_id == list.id then
            local updatedTask = shallowCopy(task)
            updatedTask.tasklist_title = payload.title
            tasks.tasks[taskIndex] = updatedTask
          end
        end
        return true
      end
    end
  elseif op == "tasklists_delete" then
    local lists = {}
    for _, list in ipairs(tasks.tasklists) do
      if list.id ~= payload.tasklist_id then table.insert(lists, list) end
    end
    local remainingTasks = {}
    for _, task in ipairs(tasks.tasks) do
      if task.tasklist_id ~= payload.tasklist_id then table.insert(remainingTasks, task) end
    end
    tasks.tasklists = lists
    tasks.tasks = remainingTasks
    retainExistingStars(tasks)
    return true
  end
  return false
end

local function sendMutation(op, args)
  local calendar = cloneCalendarData(currentCalendar())
  local tasks = cloneTasksData(currentTasks())
  if not applyOptimisticMutation(op, args, calendar, tasks) then
    return client.send(op, args)
  end
  if not client.send(op, args, 60000) then return false end
  optimisticCalendar = calendar
  optimisticTasks = tasks
  render()
  return true
end

local function seedClientIdFromStatus(st)
  if clientIdInput == "" and type(st.clientId) == "string" and st.clientId ~= "" then
    clientIdInput = st.clientId
    clientIdSeed = st.clientId
    clientIdKey += 1
  end
end

local function detectRecurrencePreset(ev)
  if type(ev.recurrence) == "table" then
    for _, rule in ipairs(ev.recurrence) do
      if type(rule) == "string" then
        local upper = rule:upper()
        if upper:find("FREQ=DAILY", 1, true) then return "DAILY" end
        if upper:find("FREQ=WEEKLY", 1, true) then return "WEEKLY" end
        if upper:find("FREQ=MONTHLY", 1, true) then return "MONTHLY" end
        if upper:find("FREQ=YEARLY", 1, true) then return "YEARLY" end
      end
    end
  end
  return "NONE"
end

local function cloneReminders(rawList)
  local out = {}
  if type(rawList) == "table" then
    for _, item in ipairs(rawList) do
      if type(item) == "table" and type(item.minutes) == "number" then
        table.insert(out, {
          method = if item.method == "email" then "email" else "popup",
          minutes = math.floor(item.minutes),
        })
      end
    end
  end
  return out
end

local function cloneAttendees(rawList)
  local out = {}
  if type(rawList) == "table" then
    for _, item in ipairs(rawList) do
      if type(item) == "table" and type(item.email) == "string" and item.email ~= "" then
        table.insert(out, {
          email = item.email,
          optional = item.optional == true,
          response_status = if type(item.response_status) == "string" then item.response_status else "needsAction",
        })
      end
    end
  end
  return out
end

local function cloneAttachments(rawList)
  local out = {}
  if type(rawList) == "table" then
    for _, item in ipairs(rawList) do
      if type(item) == "table" and type(item.file_url) == "string" and item.file_url ~= "" then
        table.insert(out, {
          file_id = if type(item.file_id) == "string" then item.file_id else "",
          file_url = item.file_url,
          title = if type(item.title) == "string" then item.title else "Drive attachment",
          mime_type = if type(item.mime_type) == "string" then item.mime_type else "",
        })
      end
    end
  end
  return out
end

local function openCreateEventEditor(calState, initialEventType)
  activeTab = "calendar"
  taskEditor = nil
  freeBusyVisible = false
  drivePickerOpen = false
  editorSeedCounter += 1
  editorError = ""
  editorConflict = false
  local modeType = if initialEventType == "birthday" then "birthday" else "default"
  local defaultCal = if selectedCalendarId ~= "" then selectedCalendarId else "primary"
  local defaultReminders = if modeType == "birthday" then { { method = "popup", minutes = 540 } } else {}
  eventEditor = {
    seedKey = editorSeedCounter,
    event_id = "",
    event_type = modeType,
    calendar_id = defaultCal,
    base_updated = "",
    base_etag = "",
    summary = "",
    description = "",
    location = "",
    is_all_day = (modeType == "birthday"),
    start_date = selectedDate,
    end_date = selectedDate,
    start_time = "09:00",
    end_time = "10:00",
    time_zone = calState.timeZone or "UTC",
    recurrence = "NONE",
    color_id = "",
    reminders = defaultReminders,
    attendees = {},
    attachments = {},
    guestInput = "",
    guestInputKey = 0,
    hangout_link = "",
    add_meet = false,
    remove_meet = false,
    is_recurring_instance = false,
  }
  render()
end

local function openEditEventEditor(ev, calState)
  freeBusyVisible = false
  drivePickerOpen = false
  editorSeedCounter += 1
  editorError = ""
  editorConflict = false
  eventEditor = {
    seedKey = editorSeedCounter,
    event_id = ev.id or "",
    event_type = if ev.event_type == "birthday" then "birthday" else "default",
    calendar_id = ev.calendar_id or "primary",
    base_updated = if type(ev.updated) == "string" then ev.updated else "",
    base_etag = if type(ev.etag) == "string" then ev.etag else "",
    summary = ev.summary or "",
    description = ev.description or "",
    location = ev.location or "",
    is_all_day = ev.is_all_day == true,
    start_date = ev.start_date or selectedDate,
    end_date = ev.end_date or (ev.start_date or selectedDate),
    start_time = if type(ev.start_time) == "string" and ev.start_time ~= "" then ev.start_time else "09:00",
    end_time = if type(ev.end_time) == "string" and ev.end_time ~= "" then ev.end_time else "10:00",
    time_zone = if type(ev.time_zone) == "string" and ev.time_zone ~= "" then ev.time_zone else (calState.timeZone or "UTC"),
    recurrence = detectRecurrencePreset(ev),
    color_id = if type(ev.color_id) == "string" then ev.color_id else "",
    reminders = cloneReminders(ev.reminders),
    attendees = cloneAttendees(ev.attendees),
    attachments = cloneAttachments(ev.attachments),
    guestInput = "",
    guestInputKey = 0,
    hangout_link = if type(ev.hangout_link) == "string" then ev.hangout_link else "",
    add_meet = false,
    remove_meet = false,
    is_recurring_instance = type(ev.recurring_event_id) == "string" and ev.recurring_event_id ~= "",
  }
  render()
end

local function defaultTasklistId(tasksState)
  if selectedTasklistId ~= "" then
    return selectedTasklistId
  end
  local lists = tasksState.tasklists or {}
  if #lists > 0 and type(lists[1].id) == "string" and lists[1].id ~= "" then
    return lists[1].id
  end
  return "@default"
end

local function openCreateTaskEditor(tasksState, parentTask)
  activeTab = "tasks"
  eventEditor = nil
  freeBusyVisible = false
  drivePickerOpen = false
  inlineSubtaskInput = ""
  editorSeedCounter += 1
  taskEditorError = ""
  taskEditorConflict = false
  local listId = if parentTask ~= nil and type(parentTask.tasklist_id) == "string" then parentTask.tasklist_id else defaultTasklistId(tasksState)
  local parentId = if parentTask ~= nil and type(parentTask.id) == "string" then parentTask.id else ""
  taskEditor = {
    seedKey = editorSeedCounter,
    task_id = "",
    tasklist_id = listId,
    target_list_id = listId,
    base_updated = "",
    base_etag = "",
    parent = parentId,
    title = "",
    notes = "",
    due_date = if taskFilter == "today" then dates.today() else "",
    status = "needsAction",
  }
  render()
end

local function openEditTaskEditor(task)
  inlineSubtaskInput = ""
  editorSeedCounter += 1
  taskEditorError = ""
  taskEditorConflict = false
  local lid = task.tasklist_id or "@default"
  taskEditor = {
    seedKey = editorSeedCounter,
    task_id = task.id or "",
    tasklist_id = lid,
    target_list_id = lid,
    base_updated = if type(task.updated) == "string" then task.updated else "",
    base_etag = if type(task.etag) == "string" then task.etag else "",
    parent = if type(task.parent) == "string" then task.parent else "",
    title = task.title or "",
    notes = task.notes or "",
    due_date = if type(task.due_date) == "string" then task.due_date else "",
    status = if task.completed == true then "completed" else "needsAction",
  }
  render()
end

local function flushPendingGuestInput()
  if eventEditor == nil then return end
  local raw = noctalia.string.trim(eventEditor.guestInput or "")
  if raw ~= "" then
    if eventEditor.attendees == nil then eventEditor.attendees = {} end
    table.insert(eventEditor.attendees, { email = raw, optional = false, response_status = "needsAction" })
    eventEditor.guestInput = ""
    eventEditor.guestInputKey = (eventEditor.guestInputKey or 0) + 1
  end
end

local function submitEventEditor(forceOverwrite)
  if eventEditor == nil then return end
  editorError = ""
  flushPendingGuestInput()
  local remindersPayload
  if type(eventEditor.reminders) == "table" and #eventEditor.reminders > 0 then
    remindersPayload = { useDefault = false, overrides = eventEditor.reminders }
  else
    remindersPayload = { useDefault = true }
  end
  local attendeesPayload = ""
  if type(eventEditor.attendees) == "table" and #eventEditor.attendees > 0 then
    attendeesPayload = eventEditor.attendees
  end
  local attachmentsPayload = ""
  if type(eventEditor.attachments) == "table" and #eventEditor.attachments > 0 then
    attachmentsPayload = eventEditor.attachments
  end
  local payload = {
    event_type = eventEditor.event_type or "default",
    summary = eventEditor.summary,
    description = eventEditor.description,
    location = eventEditor.location,
    is_all_day = eventEditor.is_all_day,
    start_date = eventEditor.start_date,
    end_date = eventEditor.end_date,
    start_time = eventEditor.start_time,
    end_time = eventEditor.end_time,
    time_zone = eventEditor.time_zone,
    recurrence = eventEditor.recurrence,
    color_id = eventEditor.color_id or "",
    reminders = remindersPayload,
    attendees = attendeesPayload,
    attachments = attachmentsPayload,
    add_meet = eventEditor.add_meet == true,
    remove_meet = eventEditor.remove_meet == true,
    has_existing_meet = (type(eventEditor.hangout_link) == "string" and eventEditor.hangout_link ~= ""),
  }
  if eventEditor.event_id ~= "" then
    if sendMutation("calendar_update", {
      calendar_id = eventEditor.calendar_id,
      event_id = eventEditor.event_id,
      base_updated = eventEditor.base_updated,
      base_etag = eventEditor.base_etag,
      force = forceOverwrite == true,
      event = payload,
    }) then
      render()
    end
  else
    if sendMutation("calendar_create", { calendar_id = eventEditor.calendar_id, event = payload }) then
      render()
    end
  end
end

local function submitTaskEditor(forceOverwrite)
  if taskEditor == nil then return end
  taskEditorError = ""
  local payload = {
    title = taskEditor.title,
    notes = taskEditor.notes,
    due_date = taskEditor.due_date,
    status = taskEditor.status,
    parent = taskEditor.parent,
  }
  if taskEditor.task_id ~= "" then
    if sendMutation("tasks_update", {
      tasklist_id = taskEditor.tasklist_id,
      target_list_id = taskEditor.target_list_id,
      task_id = taskEditor.task_id,
      base_updated = taskEditor.base_updated,
      base_etag = taskEditor.base_etag,
      force = forceOverwrite == true,
      task = payload,
    }) then
      render()
    end
  else
    if sendMutation("tasks_create", {
      tasklist_id = taskEditor.target_list_id,
      task = payload,
    }) then
      render()
    end
  end
end

render = function()
  local status = currentStatus()
  local timedOutCommand = client.watchdog()
  local timedOutBrowserCommand = browserClient.watchdog()
  if timedOutCommand ~= nil then
    optimisticCalendar = nil
    optimisticTasks = nil
    if pendingInlineSubtask ~= nil then
      inlineSubtaskInput = pendingInlineSubtask
      pendingInlineSubtask = nil
      inlineSubtaskKey += 1
    end
    feedbackError = formatError("timeout", "No response from the organizer service while running '" .. tostring(timedOutCommand) .. "'.")
  elseif timedOutBrowserCommand ~= nil then
    feedbackError = formatError("timeout", "No response from the browser helper while running '" .. tostring(timedOutBrowserCommand) .. "'.")
  end
  local calState = optimisticCalendar or currentCalendar()
  local tasksState = optimisticTasks or currentTasks()
  local notesData = currentNotes()
  seedClientIdFromStatus(status)
  local statusError = formatError(status.lastErrorKind, status.lastError)
  local visibleError = if feedbackError ~= "" then feedbackError else statusError
  local stateKey = if type(status.state) == "string" then status.state else "not_connected"
  local isBusy = (status.busy == true) or client.busy()
  local hasCache = cache.hasCachedData(calState, tasksState)
  local syncAge = cache.formatSyncAge(status.lastSyncedAt, os.time())

  local bodyView
  if showAccount then
    bodyView = uiOnboarding.view({
      status = status,
      busy = isBusy,
      showAdvancedOAuth = showAdvancedOAuth,
      feedbackError = visibleError,
      confirmDisconnect = confirmDisconnect,
      clientIdSeed = clientIdSeed,
      clientIdKey = clientIdKey,
      clientSecretKey = clientSecretKey,
      onCloseAccount = function()
        showAccount = false
        confirmDisconnect = false
        render()
      end,
      onToggleAdvancedOAuth = function()
        showAdvancedOAuth = not showAdvancedOAuth
        render()
      end,
      onClientIdChange = function(val)
        clientIdInput = if type(val) == "string" then val else ""
        clientIdSeed = clientIdInput
      end,
      onClientSecretChange = function(val)
        clientSecretInput = if type(val) == "string" then val else ""
      end,
      onSaveSecret = function()
        feedbackError = ""
        local sec = clientSecretInput
        clientSecretInput = ""
        clientSecretKey += 1
        if client.send("save_client_secret", { clientId = clientIdInput, clientSecret = sec }) then
          render()
        end
      end,
      onSignIn = function()
        feedbackError = ""
        if clientIdInput ~= "" then
          clientIdSeed = clientIdInput
        end
        local sec = clientSecretInput
        clientSecretInput = ""
        clientSecretKey += 1
        if client.send("login", { clientId = clientIdInput, clientSecret = sec }) then
          render()
        end
      end,
      onOpenAuthUrl = function(url)
        browserClient.send("open_url", { url = url })
      end,
      onCopyText = function(txt)
        browserClient.send("copy_text", { text = txt })
      end,
      onSwitchAccount = function(email)
        feedbackError = ""
        selectedCalendarId = ""
        selectedTasklistId = ""
        if client.send("account_switch", { email = email }) then
          resetNotesUi()
          render()
        end
      end,
      onReauthAccount = function(email)
        feedbackError = ""
        if client.send("login", { loginHint = email }) then
          render()
        end
      end,
      onSignOutAccount = function(email)
        feedbackError = ""
        selectedCalendarId = ""
        selectedTasklistId = ""
        if client.send("logout", { email = email }) then
          resetNotesUi()
          render()
        end
      end,
      onRefreshToken = function()
        feedbackError = ""
        if client.send("refresh", {}) then
          render()
        end
      end,
      onAskDisconnect = function()
        confirmDisconnect = true
        render()
      end,
      onCancelDisconnect = function()
        confirmDisconnect = false
        render()
      end,
      onSignOutAll = function()
        feedbackError = ""
        confirmDisconnect = false
        selectedCalendarId = ""
        selectedTasklistId = ""
        if client.send("logout", { all = true }) then
          resetNotesUi()
          render()
        end
      end,
    })
  elseif activeTab == "tasks" then
    bodyView = uiTasks.view({
      configured = status.connected == true,
      hasCachedData = hasCache,
      busy = isBusy,
      taskFilter = taskFilter,
      selectedListId = selectedTasklistId,
      tasklists = tasksState.tasklists or {},
      tasks = tasksState.tasks or {},
      starredTaskIds = tasksState.starredTaskIds or {},
      searchQuery = taskSearchQuery,
      searchInputKey = taskSearchKey,
      listEditor = listEditor,
      confirmDeleteList = confirmDeleteList,
      confirmClearCompleted = confirmClearCompleted,
      inlineSubtaskInput = inlineSubtaskInput,
      inlineSubtaskKey = inlineSubtaskKey,
      confirmDeleteTaskId = confirmDeleteTaskId,
      editor = taskEditor,
      editorError = taskEditorError,
      editorConflict = taskEditorConflict,
      onOpenAccount = function()
        showAccount = true
        render()
      end,
      onOpenUrl = function(url)
        client.send("open_url", { url = url })
      end,
      onSelectList = function(nextListId)
        selectedTasklistId = nextListId
        confirmDeleteTaskId = nil
        confirmDeleteList = false
        confirmClearCompleted = false
        listEditor = nil
        render()
      end,
      onOpenNewList = function()
        editorSeedCounter += 1
        confirmDeleteList = false
        confirmClearCompleted = false
        listEditor = { mode = "create", tasklist_id = "", title = "", seedKey = editorSeedCounter }
        render()
      end,
      onOpenRenameList = function(listId, currentTitle)
        editorSeedCounter += 1
        confirmDeleteList = false
        confirmClearCompleted = false
        listEditor = { mode = "rename", tasklist_id = listId, title = currentTitle or "", seedKey = editorSeedCounter }
        render()
      end,
      onCancelListEditor = function()
        listEditor = nil
        render()
      end,
      onSaveListEditor = function()
        if listEditor == nil then return end
        feedbackError = ""
        if listEditor.mode == "rename" then
          if sendMutation("tasklists_update", { tasklist_id = listEditor.tasklist_id, title = listEditor.title }) then
            render()
          end
        else
          if sendMutation("tasklists_create", { title = listEditor.title }) then
            render()
          end
        end
      end,
      onAskDeleteList = function()
        confirmDeleteList = true
        confirmClearCompleted = false
        render()
      end,
      onCancelDeleteList = function()
        confirmDeleteList = false
        render()
      end,
      onConfirmDeleteList = function(listId)
        confirmDeleteList = false
        if sendMutation("tasklists_delete", { tasklist_id = listId }) then
          render()
        end
      end,
      onAskClearCompleted = function()
        confirmClearCompleted = true
        confirmDeleteList = false
        render()
      end,
      onCancelClearCompleted = function()
        confirmClearCompleted = false
        render()
      end,
      onConfirmClearCompleted = function(listId)
        confirmClearCompleted = false
        if sendMutation("tasks_clear_completed", { tasklist_id = listId }) then
          render()
        end
      end,
      onSelectFilter = function(nextFilter)
        taskFilter = nextFilter
        confirmDeleteTaskId = nil
        render()
      end,
      onSearchQueryChange = function(val)
        taskSearchQuery = if type(val) == "string" then val else ""
        render()
      end,
      onClearSearch = function()
        taskSearchQuery = ""
        taskSearchKey += 1
        render()
      end,
      onNewTask = function()
        openCreateTaskEditor(tasksState, nil)
      end,
      onNewSubtask = function(parentTask)
        openCreateTaskEditor(tasksState, parentTask)
      end,
      onInlineSubtaskChange = function(val)
        inlineSubtaskInput = if type(val) == "string" then val else ""
      end,
      onAddInlineSubtask = function(parentEditor)
        local subTitle = noctalia.string.trim(inlineSubtaskInput or "")
        if subTitle == "" or parentEditor == nil then return end
        taskEditorError = ""
        pendingInlineSubtask = subTitle
        inlineSubtaskInput = ""
        inlineSubtaskKey += 1
        if not sendMutation("tasks_create", {
          tasklist_id = parentEditor.tasklist_id,
          task = { title = subTitle, parent = parentEditor.task_id, status = "needsAction" },
        }) then
          inlineSubtaskInput = subTitle
          pendingInlineSubtask = nil
          inlineSubtaskKey += 1
          render()
        end
      end,
      onSwitchToCreateEvent = function()
        openCreateEventEditor(calState, "default")
      end,
      onSwitchToCreateBirthday = function()
        openCreateEventEditor(calState, "birthday")
      end,
      onEditTask = function(task)
        openEditTaskEditor(task)
      end,
      onToggleStar = function(task, nextStarred)
        if sendMutation("tasks_star", { task_id = task.id, starred = nextStarred == true }) then
          render()
        end
      end,
      onToggleTask = function(task)
        if sendMutation("tasks_toggle", { tasklist_id = task.tasklist_id, task_id = task.id, completed = not (task.completed == true) }) then
          render()
        end
      end,
      onAskDelete = function(task)
        if status.confirmDelete == false then
          sendMutation("tasks_delete", { tasklist_id = task.tasklist_id, task_id = task.id })
          render()
        else
          confirmDeleteTaskId = task.id
          render()
        end
      end,
      onCancelDelete = function()
        confirmDeleteTaskId = nil
        render()
      end,
      onConfirmDelete = function(task)
        confirmDeleteTaskId = nil
        if sendMutation("tasks_delete", { tasklist_id = task.tasklist_id, task_id = task.id }) then
          render()
        end
      end,
      onCancelEditor = function()
        taskEditor = nil
        taskEditorError = ""
        taskEditorConflict = false
        render()
      end,
      onEditorTextChange = function()
        render()
      end,
      onSaveEditor = function()
        submitTaskEditor(false)
      end,
      onForceSaveEditor = function()
        submitTaskEditor(true)
      end,
    })
  elseif activeTab == "notes" then
    bodyView = uiNotes.view({
      connected = status.connected == true,
      hasKeepScope = status.hasKeepScope == true,
      busy = isBusy,
      notes = notesData.notes or {},
      errorKind = notesData.errorKind or "",
      error = notesData.error or "",
      searchQuery = noteSearchQuery,
      searchKey = noteSearchKey,
      title = noteTitleInput,
      content = noteContentInput,
      contentFocus = noteContentFocus,
      composerKey = noteComposerKey,
      confirmDeleteNoteId = confirmDeleteNoteId,
      onTitleChange = function(value)
        noteTitleInput = if type(value) == "string" then value else ""
      end,
      onContentChange = function(value)
        local nextValue = if type(value) == "string" then value else ""
        local previousHeight = typography.multilineInputHeight(noteContentInput)
        noteContentInput = nextValue
        noteContentFocus = true
        if typography.multilineInputHeight(nextValue) ~= previousHeight then
          noteComposerKey += 1
          render()
        end
      end,
      onSearchChange = function(value)
        noteSearchQuery = if type(value) == "string" then value else ""
        render()
      end,
      onFocusComposer = function()
        noteContentFocus = true
        render()
      end,
      onCreate = function()
        if client.send("keep_create", {
          note = { title = noteTitleInput, content = noteContentInput },
        }) then
          noteContentFocus = false
          render()
        end
      end,
      onSync = function()
        if client.send("keep_sync", {}) then
          render()
        end
      end,
      onAskDeleteNote = function(note)
        confirmDeleteNoteId = note.id
        render()
      end,
      onCancelDelete = function()
        confirmDeleteNoteId = nil
        render()
      end,
      onDeleteNote = function(note)
        if client.send("keep_delete", { note_id = note.id }) then
          render()
        end
      end,
    })
  else
    bodyView = uiCalendar.view({
      configured = status.connected == true,
      hasCachedData = hasCache,
      busy = isBusy,
      calendarView = calendarView,
      agendaRange = calendarAgendaRange,
      selectedDate = selectedDate,
      selectedCalendarId = selectedCalendarId,
      calendars = calState.calendars or {},
      events = calState.events or {},
      eventColors = calState.eventColors or {},
      searchQuery = calendarSearchQuery,
      searchInputKey = calendarSearchKey,
      searchActive = calendarSearchActive,
      searchResults = calState.searchResults or {},
      freeBusy = if freeBusyVisible then calState.freeBusy else nil,
      drivePickerOpen = drivePickerOpen,
      driveSearchQuery = driveSearchQuery,
      driveSearchKey = driveSearchKey,
      driveFiles = calState.driveFiles or {},
      confirmDeleteEventId = confirmDeleteEventId,
      editor = eventEditor,
      editorError = editorError,
      editorConflict = editorConflict,
      onOpenAccount = function()
        showAccount = true
        render()
      end,
      onOpenUrl = function(url)
        client.send("open_url", { url = url })
      end,
      onToggleDrivePicker = function()
        drivePickerOpen = not drivePickerOpen
        if drivePickerOpen then
          editorError = ""
          client.send("drive_search", { query = driveSearchQuery })
        end
        render()
      end,
      onCloseDrivePicker = function()
        drivePickerOpen = false
        render()
      end,
      onDriveQueryChange = function(val)
        driveSearchQuery = if type(val) == "string" then val else ""
      end,
      onSearchDrive = function()
        editorError = ""
        if client.send("drive_search", { query = driveSearchQuery }) then
          render()
        end
      end,
      onSelectCalendar = function(nextCalId)
        selectedCalendarId = nextCalId
        render()
      end,
      onSearchQueryChange = function(val)
        calendarSearchQuery = if type(val) == "string" then val else ""
        if calendarSearchQuery == "" then
          calendarSearchActive = false
        end
        render()
      end,
      onRunServerSearch = function()
        if calendarSearchQuery ~= "" then
          calendarSearchActive = true
          if client.send("calendar_search", { query = calendarSearchQuery, calendar_id = selectedCalendarId }) then
            render()
          end
        end
      end,
      onClearSearch = function()
        calendarSearchQuery = ""
        calendarSearchActive = false
        calendarSearchKey += 1
        render()
      end,
      onCheckSchedules = function()
        if eventEditor == nil then return end
        editorError = ""
        flushPendingGuestInput()
        local emailList = {}
        for _, att in ipairs(eventEditor.attendees or {}) do
          if type(att.email) == "string" and att.email ~= "" then
            table.insert(emailList, att.email)
          end
        end
        freeBusyVisible = true
        if client.send("calendar_freebusy", {
          start_date = eventEditor.start_date,
          end_date = eventEditor.end_date,
          start_time = eventEditor.start_time,
          end_time = eventEditor.end_time,
          is_all_day = eventEditor.is_all_day == true,
          emails = table.concat(emailList, ","),
          time_zone = eventEditor.time_zone,
        }) then
          render()
        end
      end,
      onDismissSchedules = function()
        freeBusyVisible = false
        render()
      end,
      onSelectView = function(nextView)
        calendarView = nextView
        calendarSearchActive = false
        confirmDeleteEventId = nil
        render()
      end,
      onSelectAgendaRange = function(nextRange)
        calendarAgendaRange = nextRange
        confirmDeleteEventId = nil
        render()
      end,
      onSelectDate = function(nextDate)
        selectedDate = nextDate
        confirmDeleteEventId = nil
        render()
      end,
      onNewEvent = function()
        openCreateEventEditor(calState, "default")
      end,
      onSwitchToCreateTask = function()
        openCreateTaskEditor(tasksState, nil)
      end,
      onEditEvent = function(ev)
        openEditEventEditor(ev, calState)
      end,
      onAskDelete = function(ev)
        if status.confirmDelete == false then
          sendMutation("calendar_delete", { calendar_id = ev.calendar_id, event_id = ev.id })
          render()
        else
          confirmDeleteEventId = ev.id
          render()
        end
      end,
      onCancelDelete = function()
        confirmDeleteEventId = nil
        render()
      end,
      onConfirmDelete = function(ev)
        confirmDeleteEventId = nil
        if sendMutation("calendar_delete", { calendar_id = ev.calendar_id, event_id = ev.id }) then
          render()
        end
      end,
      onRefreshEditor = function()
        editorSeedCounter += 1
        if eventEditor ~= nil then
          eventEditor.seedKey = editorSeedCounter
        end
        render()
      end,
      onEditorTextChange = function()
        render()
      end,
      onCancelEditor = function()
        eventEditor = nil
        freeBusyVisible = false
        drivePickerOpen = false
        editorError = ""
        editorConflict = false
        render()
      end,
      onSaveEditor = function()
        submitEventEditor(false)
      end,
      onForceSaveEditor = function()
        submitEventEditor(true)
      end,
    })
  end

  local layoutChildren = {
    uiNav.header({
      statusKey = stateKey,
      syncAge = syncAge,
      busy = isBusy,
      accountOpen = showAccount,
      activeAccount = status.activeAccount,
      onToggleAccount = function()
        showAccount = not showAccount
        confirmDisconnect = false
        render()
      end,
      onRefresh = function()
        feedbackError = ""
        if status.connected == true then
          if client.send("sync_all", {}) then
            render()
          end
        else
          showAccount = true
          render()
        end
      end,
      onClose = function()
        panel.close()
      end,
    }),
  }

  table.insert(layoutChildren, uiNav.tabs({
    activeTab = if showAccount then "account" else activeTab,
    onSelectTab = function(nextTab)
      activeTab = nextTab
      showAccount = false
      confirmDisconnect = false
      if nextTab ~= "notes" then
        noteContentFocus = false
      end
      render()
    end,
  }))

  if not showAccount then
    if cache.isOffline(status) then
      local offlineMessage = if statusError ~= "" then statusError else noctalia.tr("sync.offline_banner")
      local offlineItems = {
        ui.glyph({ name = "wifi-off", size = 14, color = theme.colors.error }),
        typography.label({
          text = offlineMessage,
          fontSize = 12,
          color = theme.colors.error,
          maxLines = 4,
          flexGrow = 1,
        }),
      }
      if statusError ~= "" then
        table.insert(offlineItems, ui.button({
          text = noctalia.tr("auth.copy_error_details"),
          glyph = "copy",
          variant = "ghost",
          controlSize = "sm",
          onClick = function()
            browserClient.send("copy_text", { text = offlineMessage })
          end,
        }))
      end
      table.insert(offlineItems, ui.button({
        text = noctalia.tr("sync.retry"),
        variant = "ghost",
        controlSize = "sm",
        enabled = not isBusy,
        onClick = function()
          if client.send("sync_all", {}) then render() end
        end,
      }))
      table.insert(layoutChildren, ui.row({
        fill = theme.colors.errorTint,
        radius = theme.radius.sm,
        paddingH = 12,
        paddingV = 8,
        gap = 8,
        align = "center",
      }, offlineItems))
    else
      local bannerMsg = visibleError
      if bannerMsg ~= "" and eventEditor == nil and taskEditor == nil then
        local needsReconnect = (status.lastErrorKind == "auth_required" or status.lastErrorKind == "keyring_unavailable")
        table.insert(layoutChildren, ui.row({
          fill = theme.colors.errorTint,
          radius = theme.radius.sm,
          paddingH = 12,
          paddingV = 8,
          gap = 8,
          align = "center",
        }, {
          ui.glyph({ name = "alert-circle", size = 14, color = theme.colors.error }),
          typography.label({
            text = bannerMsg,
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
              browserClient.send("copy_text", { text = bannerMsg })
            end,
          }),
          ui.button({
            text = if needsReconnect then noctalia.tr("sync.reconnect") else noctalia.tr("sync.retry"),
            variant = "ghost",
            controlSize = "sm",
            enabled = not isBusy,
            onClick = function()
              feedbackError = ""
              if needsReconnect then
                showAccount = true
                render()
              elseif client.send("sync_all", {}) then
                render()
              end
            end,
          }),
        }))
      end
    end
  end

  table.insert(layoutChildren, ui.separator({}))
  table.insert(layoutChildren, bodyView)

  panel.render(ui.scroll({ height = 688, maxHeight = 688, flexGrow = 1, fill = true }, {
    ui.column({
      gap = theme.space.md,
      padding = theme.space.lg,
      paddingH = 16,
      align = "stretch",
      fill = true,
    }, layoutChildren),
  }))
end

noctalia.state.watch("organizer_status", function()
  render()
end)

noctalia.state.watch("organizer_calendar", function()
  render()
end)

noctalia.state.watch("organizer_tasks", function()
  render()
end)

noctalia.state.watch("organizer_notes", function()
  render()
end)

noctalia.state.watch("organizer_evt_panel", function(evt)
  local op = client.take(evt)
  if op ~= nil then
    optimisticCalendar = nil
    optimisticTasks = nil
    if evt.ok == true then
      pendingInlineSubtask = nil
      feedbackError = ""
      editorError = ""
      editorConflict = false
      taskEditorError = ""
      taskEditorConflict = false
      if op == "calendar_create" or op == "calendar_update" then
        eventEditor = nil
        freeBusyVisible = false
        drivePickerOpen = false
      elseif op == "tasks_update" then
        taskEditor = nil
      elseif op == "tasks_create" then
        if taskEditor == nil or taskEditor.task_id == "" then
          taskEditor = nil
        end
      elseif op == "tasklists_create" or op == "tasklists_update" then
        listEditor = nil
      elseif op == "tasklists_delete" then
        listEditor = nil
        selectedTasklistId = ""
      elseif op == "keep_create" then
        noteTitleInput = ""
        noteContentInput = ""
        noteContentFocus = false
        noteComposerKey += 1
      elseif op == "keep_delete" then
        confirmDeleteNoteId = nil
      end
    else
      if pendingInlineSubtask ~= nil then
        inlineSubtaskInput = pendingInlineSubtask
        pendingInlineSubtask = nil
        inlineSubtaskKey += 1
      end
      local msg = if type(evt.message) == "string" then evt.message else "Operation failed."
      local isConflict = (evt.errorKind == "conflict")
      if eventEditor ~= nil then
        editorError = formatError(evt.errorKind, msg)
        editorConflict = isConflict
      elseif taskEditor ~= nil then
        taskEditorError = formatError(evt.errorKind, msg)
        taskEditorConflict = isConflict
      elseif op == "keep_create" or op == "keep_delete" or op == "keep_sync" then
        confirmDeleteNoteId = nil
      else
        feedbackError = formatError(evt.errorKind, msg)
      end
    end
    render()
  end
end)

noctalia.state.watch("organizer_evt_browser", function(evt)
  local op = browserClient.take(evt)
  if op ~= nil then
    if evt.ok == true then
      if op == "open_url" then
        feedbackError = ""
      end
    else
      feedbackError = formatError(evt.errorKind, if type(evt.message) == "string" then evt.message else "Browser action failed.")
    end
    render()
  end
end)

function onOpen(_context)
  render()
end

render()