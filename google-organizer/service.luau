--!nonstrict
-- service.luau
-- Background service entry: owns boot-resilient auth recovery, multi-account switching, delta sync, and CLI commands.

noctalia.setUpdateInterval(1000)

local bootMs = noctalia.nowMs()
local inFlight = false
local lastSeqBySender = {}
local lastPollAttemptMs = 0
local lastAuthProbeMs = 0
local avatarSyncTried = {}
local pendingAuthUrl = ""
local openedAuthUrl = ""
local pendingLogin = nil
local loginPollPending = false
local nextRetryAtSec = 0
local diagnosticEvents = {}
local lastDiagnosticHeartbeatMs = 0
local processSequence = 0

local DIAGNOSTIC_EVENT_LIMIT = 100
local DIAGNOSTIC_FILE = "organizer-diagnostics.json"
local SYNC_TIMEOUT_MS = 150000

local authState = {
  keyringAvailable = true,
  connected = false,
  needsReauth = false,
  hasClientId = false,
  hasClientSecret = false,
  hasDriveScope = false,
  hasKeepScope = false,
  clientId = "",
  activeAccount = nil,
  accounts = {},
  expiresAt = 0,
  lastErrorKind = "",
  lastError = "",
}

local calendarState = {
  timeZone = "UTC",
  calendars = {},
  events = {},
  eventColors = {},
  searchResults = {},
  freeBusy = nil,
  driveFiles = {},
  lastSyncedAt = 0,
}

local tasksState = {
  tasklists = {},
  tasks = {},
  starredTaskIds = {},
  lastSyncedAt = 0,
}

local notesState = {
  notes = {},
  lastSyncedAt = 0,
  errorKind = "",
  error = "",
}

local function redactDiagnosticText(value)
  if type(value) ~= "string" then
    return ""
  end
  local text = value:gsub("[\r\n]+", " "):sub(1, 300)
  text = text:gsub("https?://%S+", "[URL REDACTED]")
  text = text:gsub("%d+%-[%w%-]+%.apps%.googleusercontent%.com", "[CLIENT ID REDACTED]")
  text = text:gsub("[%w%._%+%-]+@[%w%-%.]+%.[%a]+", "[EMAIL REDACTED]")
  text = text:gsub("GOCSPX%-[%w%._%-]+", "[SECRET REDACTED]")
  text = text:gsub("ya29%.[%w%._%-]+", "[TOKEN REDACTED]")
  text = text:gsub("1//[%w%._%-]+", "[TOKEN REDACTED]")
  text = text:gsub("(client_secret[%s\"=:]+)[^%s,]+", "%1[REDACTED]")
  text = text:gsub("(access_token[%s\"=:]+)[^%s,]+", "%1[REDACTED]")
  text = text:gsub("(refresh_token[%s\"=:]+)[^%s,]+", "%1[REDACTED]")
  return text
end

local function recordDiagnostic(eventName, details)
  local event = {
    time = os.time(),
    elapsedMs = noctalia.nowMs(),
    event = eventName,
  }
  local allowedFields = {
    sender = true,
    operation = true,
    seq = true,
    ok = true,
    errorKind = true,
    message = true,
    exitCode = true,
    timedOut = true,
    timeoutMs = true,
    stdoutBytes = true,
    stderrBytes = true,
    inFlight = true,
    authUrlStaged = true,
  }
  for key, value in pairs(details or {}) do
    if allowedFields[key] then
      if key == "message" then
        event[key] = redactDiagnosticText(value)
      elseif type(value) == "string" then
        event[key] = value:sub(1, 80)
      elseif type(value) == "number" or type(value) == "boolean" then
        event[key] = value
      end
    end
  end

  table.insert(diagnosticEvents, event)
  if #diagnosticEvents > DIAGNOSTIC_EVENT_LIMIT then
    table.remove(diagnosticEvents, 1)
  end

  local dataDir = noctalia.pluginDataDir()
  local encoded = noctalia.json.encode({
    version = 1,
    events = diagnosticEvents,
  })
  if type(dataDir) ~= "string" or dataDir == "" or type(encoded) ~= "string" then
    noctalia.log("Dayflow: unable to prepare diagnostics file.")
    return
  end
  if not noctalia.writeFile(dataDir .. "/" .. DIAGNOSTIC_FILE, encoded) then
    noctalia.log("Dayflow: unable to write diagnostics file.")
  end
end

local function cliPath()
  local pdir = noctalia.pluginDir() or "."
  return pdir .. "/helper/organizer_cli.py"
end

local function baseCliArgv()
  local dataDir = noctalia.pluginDataDir()
  if type(dataDir) == "string" and dataDir ~= "" then
    return { "python3", cliPath(), "--state-dir", dataDir }
  end
  return { "python3", cliPath() }
end

local function buildCliCommand(...)
  local argv = baseCliArgv()
  for i = 1, select("#", ...) do
    local arg = select(i, ...)
    if arg ~= nil then
      table.insert(argv, tostring(arg))
    end
  end
  return argv
end

local function cliOperation(argv)
  local index = 3
  if argv[index] == "--state-dir" then
    index += 2
  end
  return if type(argv[index]) == "string" then argv[index] else "unknown"
end

local function cliArgument(argv, name)
  for index, value in ipairs(argv or {}) do
    if value == name then
      return argv[index + 1]
    end
  end
  return nil
end

local function removeRows(rows, predicate)
  local remaining = {}
  for _, row in ipairs(rows or {}) do
    if not predicate(row) then
      table.insert(remaining, row)
    end
  end
  return remaining
end

local function retainExistingStars()
  local existingTaskIds = {}
  for _, task in ipairs(tasksState.tasks) do
    existingTaskIds[task.id] = true
  end
  tasksState.starredTaskIds = removeRows(tasksState.starredTaskIds, function(taskId)
    return not existingTaskIds[taskId]
  end)
end

local function applyMutationLocally(operation, decoded, argv)
  if operation == "calendar-create" or operation == "calendar-update" then
    local event = decoded.event
    if type(event) ~= "table" then return end
    local item = table.clone(event)
    for _, calendar in ipairs(calendarState.calendars) do
      if calendar.id == item.calendar_id then
        item.calendar_summary = calendar.summary
        break
      end
    end
    calendarState.events = removeRows(calendarState.events, function(existing)
      return existing.id == item.id and existing.calendar_id == item.calendar_id
    end)
    table.insert(calendarState.events, item)
  elseif operation == "calendar-delete" then
    local calendarId = decoded.calendar_id
    local eventId = decoded.event_id
    calendarState.events = removeRows(calendarState.events, function(event)
      return event.calendar_id == calendarId and event.id == eventId
    end)
    calendarState.searchResults = removeRows(calendarState.searchResults, function(event)
      return event.calendar_id == calendarId and event.id == eventId
    end)
  elseif operation == "tasklists-create" or operation == "tasklists-update" then
    local tasklist = decoded.tasklist
    if type(tasklist) ~= "table" then return end
    local found = false
    for index, existing in ipairs(tasksState.tasklists) do
      if existing.id == tasklist.id then
        tasksState.tasklists[index] = table.clone(tasklist)
        found = true
        break
      end
    end
    if not found then
      table.insert(tasksState.tasklists, table.clone(tasklist))
    end
    for _, task in ipairs(tasksState.tasks) do
      if task.tasklist_id == tasklist.id then
        task.tasklist_title = tasklist.title
      end
    end
  elseif operation == "tasklists-delete" then
    local tasklistId = decoded.tasklist_id
    tasksState.tasklists = removeRows(tasksState.tasklists, function(tasklist)
      return tasklist.id == tasklistId
    end)
    tasksState.tasks = removeRows(tasksState.tasks, function(task)
      return task.tasklist_id == tasklistId
    end)
    retainExistingStars()
  elseif operation == "tasks-create" or operation == "tasks-update"
    or operation == "tasks-toggle" or operation == "tasks-move" then
    local task = decoded.task
    if type(task) ~= "table" then return end
    local item = table.clone(task)
    for _, tasklist in ipairs(tasksState.tasklists) do
      if tasklist.id == item.tasklist_id then
        item.tasklist_title = tasklist.title
        break
      end
    end
    local previousTaskId = if operation == "tasks-move" then cliArgument(argv, "--task-id") else item.id
    local previousListId = if operation == "tasks-move" then cliArgument(argv, "--source-list-id") else item.tasklist_id
    tasksState.tasks = removeRows(tasksState.tasks, function(existing)
      return (existing.id == item.id and existing.tasklist_id == item.tasklist_id)
        or (existing.id == previousTaskId and existing.tasklist_id == previousListId)
    end)
    table.insert(tasksState.tasks, item)
    table.sort(tasksState.tasks, function(a, b)
      local aPosition = tostring(a.position or "")
      local bPosition = tostring(b.position or "")
      if aPosition ~= bPosition then
        return aPosition < bPosition
      end
      return tostring(a.title or ""):lower() < tostring(b.title or ""):lower()
    end)
    if operation == "tasks-move" then
      retainExistingStars()
    end
  elseif operation == "tasks-delete" then
    local taskId = decoded.task_id
    local tasklistId = decoded.tasklist_id
    tasksState.tasks = removeRows(tasksState.tasks, function(task)
      return task.tasklist_id == tasklistId and (task.id == taskId or task.parent == taskId)
    end)
    retainExistingStars()
  elseif operation == "tasks-clear-completed" then
    local tasklistId = decoded.tasklist_id
    tasksState.tasks = removeRows(tasksState.tasks, function(task)
      return task.tasklist_id == tasklistId and task.completed == true
    end)
  end
end

local function runWithTimeout(argv, timeoutMs, callback)
  local operation = if argv[1] == "python3" then cliOperation(argv) else argv[1]
  local shouldLogProcess = operation ~= "cat"
  local boundedArgv = {
    "timeout",
    "--signal=TERM",
    "--kill-after=2s",
    tostring(math.max(1, math.ceil(timeoutMs / 1000))),
  }
  for _, arg in ipairs(argv) do
    table.insert(boundedArgv, arg)
  end

  local function shellQuote(value)
    return "'" .. tostring(value):gsub("'", "'\\''") .. "'"
  end

  local commandParts = {}
  for _, arg in ipairs(boundedArgv) do
    table.insert(commandParts, shellQuote(arg))
  end
  processSequence += 1
  local marker = "__DAYFLOW_EXIT_" .. tostring(math.floor(noctalia.nowMs())) .. "_" .. tostring(processSequence) .. "__"
  local shellCommand = table.concat(commandParts, " ") ..
    " 2>&1; dayflow_exit=$?; printf '\\n%s%s\\n' " .. shellQuote(marker) .. " \"$dayflow_exit\""

  if shouldLogProcess then
    recordDiagnostic("process_started", {
      operation = operation,
      timeoutMs = timeoutMs,
    })
  end
  local function finish(res)
    if shouldLogProcess then
      recordDiagnostic("process_finished", {
        operation = operation,
        exitCode = res.exitCode,
        timedOut = res.timedOut,
        stdoutBytes = #res.stdout,
        stderrBytes = #res.stderr,
      })
    end
    callback(res)
  end

  local outputLines = {}
  local completed = false
  local launched = noctalia.runStream(shellCommand, function(line)
    if completed then
      return
    end
    local markerLine = line:gsub("\r$", "")
    local exitCodeText = markerLine:match("^" .. marker .. "(%d+)$")
    if not exitCodeText then
      table.insert(outputLines, line)
      return
    end

    completed = true
    local exitCode = tonumber(exitCodeText) or 1
    local responseLine = nil
    local diagnosticLines = {}
    for _, outputLine in ipairs(outputLines) do
      if not responseLine and outputLine:sub(1, 1) == "{" and outputLine:find('"ok":', 1, true) then
        responseLine = outputLine
      else
        table.insert(diagnosticLines, outputLine)
      end
    end
    finish({
      exitCode = exitCode,
      stdout = responseLine or table.concat(outputLines, "\n"),
      stderr = table.concat(diagnosticLines, "\n"),
      timedOut = exitCode == 124 or exitCode == 137,
    })
  end)
  if launched ~= true then
    completed = true
    finish({
      exitCode = 127,
      stdout = "",
      stderr = "Could not start helper process.",
      timedOut = false,
    })
  end
end

local function readSettings()
  local cfgClientId = noctalia.getConfig("client_id")
  local intervalMinutes = noctalia.getConfig("sync_interval_minutes")
  local confirmDelete = noctalia.getConfig("confirm_delete")
  local trimmedId = if type(cfgClientId) == "string" then noctalia.string.trim(cfgClientId) else ""
  local effectiveClientId = if trimmedId ~= "" then trimmedId else authState.clientId

  return {
    clientId = effectiveClientId,
    syncIntervalMinutes = if type(intervalMinutes) == "number" then math.clamp(math.floor(intervalMinutes), 1, 60) else 5,
    confirmDelete = confirmDelete ~= false,
  }
end

local function publishStatus()
  local cfg = readSettings()
  local stateKey = "not_connected"
  if inFlight then
    stateKey = "syncing"
  elseif authState.lastErrorKind == "network" then
    stateKey = "offline"
  elseif authState.lastError ~= "" then
    stateKey = "error"
  elseif authState.connected then
    stateKey = "synced"
  end

  noctalia.state.set("organizer_status", {
    state = stateKey,
    busy = inFlight,
    keyringAvailable = authState.keyringAvailable,
    connected = authState.connected,
    configured = authState.connected,
    needsReauth = authState.needsReauth,
    hasClientId = authState.hasClientId or (cfg.clientId ~= ""),
    hasClientSecret = authState.hasClientSecret,
    hasDriveScope = authState.hasDriveScope,
    hasKeepScope = authState.hasKeepScope,
    clientId = cfg.clientId,
    activeAccount = authState.activeAccount,
    accounts = authState.accounts,
    authUrl = if inFlight then pendingAuthUrl else "",
    expiresAt = authState.expiresAt,
    lastErrorKind = authState.lastErrorKind,
    lastError = authState.lastError,
    lastSyncedAt = math.max(calendarState.lastSyncedAt, tasksState.lastSyncedAt),
    nextRetryAt = nextRetryAtSec,
    syncIntervalMinutes = cfg.syncIntervalMinutes,
    confirmDelete = cfg.confirmDelete,
  })
end

local function publishCalendar()
  noctalia.state.set("organizer_calendar", {
    timeZone = calendarState.timeZone,
    calendars = calendarState.calendars,
    events = calendarState.events,
    eventColors = calendarState.eventColors,
    searchResults = calendarState.searchResults,
    freeBusy = calendarState.freeBusy,
    driveFiles = calendarState.driveFiles,
    lastSyncedAt = calendarState.lastSyncedAt,
  })
end

local function publishTasks()
  noctalia.state.set("organizer_tasks", {
    tasklists = tasksState.tasklists,
    tasks = tasksState.tasks,
    starredTaskIds = tasksState.starredTaskIds,
    lastSyncedAt = tasksState.lastSyncedAt,
  })
end

local function publishNotes()
  noctalia.state.set("organizer_notes", {
    notes = notesState.notes,
    lastSyncedAt = notesState.lastSyncedAt,
    errorKind = notesState.errorKind,
    error = notesState.error,
  })
end

local function reply(sender, seq, ok, message, errorKind)
  if sender and seq then
    recordDiagnostic("command_reply", {
      sender = sender,
      seq = seq,
      ok = ok,
      errorKind = errorKind or "",
      message = message or "",
    })
    noctalia.state.set("organizer_evt_" .. sender, {
      seq = seq,
      ok = ok,
      message = message or "",
      errorKind = errorKind or "",
    })
  end
end

local function isWithinStartupGrace()
  return (noctalia.nowMs() - bootMs) < 60000
end

local function applyHelperResponse(res, fallbackClientId, operation, argv)
  local keepOperation = operation == "keep-create" or operation == "keep-delete" or operation == "keep-sync"
  if not res or res.timedOut then
    local message = "Google helper timed out while running '" .. tostring(operation) .. "'."
    if keepOperation then
      notesState.errorKind = "timeout"
      notesState.error = message
      publishNotes()
    else
      authState.lastErrorKind = "timeout"
      authState.lastError = message
    end
    return false, message, "timeout", nil
  end
  local decoded = noctalia.json.decode(res.stdout or "")
  if type(decoded) ~= "table" then
    local message = "Invalid JSON response from Google helper."
    if keepOperation then
      notesState.errorKind = "internal_error"
      notesState.error = message
      publishNotes()
    else
      authState.lastErrorKind = "internal_error"
      authState.lastError = message
    end
    return false, message, "internal_error", nil
  end
  if decoded.ok ~= true then
    local errKind = if type(decoded.error_kind) == "string" then decoded.error_kind else "server"
    if operation == "keep-create" or operation == "keep-delete" or operation == "keep-sync" then
      notesState.errorKind = errKind
      notesState.error = if type(decoded.message) == "string" then decoded.message else "Google Keep operation failed."
      publishNotes()
      return false, notesState.error, errKind, decoded
    end
    if errKind == "keyring_unavailable" then
      authState.keyringAvailable = false
      authState.connected = false
      if isWithinStartupGrace() then
        authState.lastErrorKind = ""
        authState.lastError = ""
        return false, "", errKind, decoded
      end
    elseif errKind == "auth_required" then
      authState.connected = false
    end
    if type(decoded.retry_after) == "number" and decoded.retry_after > 0 then
      nextRetryAtSec = math.floor(noctalia.nowMs() / 1000) + math.floor(decoded.retry_after)
    end
    authState.lastErrorKind = errKind
    authState.lastError = if type(decoded.message) == "string" then decoded.message else "Google operation failed."
    return false, authState.lastError, errKind, decoded
  end

  authState.lastErrorKind = ""
  authState.lastError = ""
  if type(decoded.keyring_available) == "boolean" then
    authState.keyringAvailable = decoded.keyring_available
  end
  if type(decoded.connected) == "boolean" then
    authState.connected = decoded.connected
  end
  if type(decoded.needs_reauth) == "boolean" then
    authState.needsReauth = decoded.needs_reauth
  end
  if type(decoded.has_client_id) == "boolean" then
    authState.hasClientId = decoded.has_client_id
  end
  if type(decoded.has_client_secret) == "boolean" then
    authState.hasClientSecret = decoded.has_client_secret
  end
  if type(decoded.has_drive_scope) == "boolean" then
    authState.hasDriveScope = decoded.has_drive_scope
  end
  if type(decoded.has_keep_scope) == "boolean" then
    authState.hasKeepScope = decoded.has_keep_scope
  end
  if type(decoded.client_id) == "string" and decoded.client_id ~= "" then
    authState.clientId = decoded.client_id
    authState.hasClientId = true
  elseif type(fallbackClientId) == "string" and fallbackClientId ~= "" then
    authState.clientId = fallbackClientId
    authState.hasClientId = true
  end
  if decoded.active_account ~= nil then
    authState.activeAccount = if type(decoded.active_account) == "table" then decoded.active_account else nil
  elseif type(decoded.accounts) == "table" and #decoded.accounts == 0 then
    authState.activeAccount = nil
  end
  if type(decoded.accounts) == "table" then
    authState.accounts = decoded.accounts
  end
  if type(decoded.expires_at) == "number" then
    authState.expiresAt = decoded.expires_at
  end
  if type(decoded.time_zone) == "string" and decoded.time_zone ~= "" then
    calendarState.timeZone = decoded.time_zone
  end
  if type(decoded.calendars) == "table" then
    calendarState.calendars = decoded.calendars
  end
  if type(decoded.events) == "table" then
    calendarState.events = decoded.events
  end
  if type(decoded.event_colors) == "table" then
    calendarState.eventColors = decoded.event_colors
  end
  if type(decoded.search_results) == "table" then
    calendarState.searchResults = decoded.search_results
  end
  if type(decoded.freebusy) == "table" then
    calendarState.freeBusy = decoded.freebusy
  end
  if type(decoded.drive_files) == "table" then
    calendarState.driveFiles = decoded.drive_files
  end
  if type(decoded.tasklists) == "table" then
    tasksState.tasklists = decoded.tasklists
  end
  if type(decoded.tasks) == "table" then
    tasksState.tasks = decoded.tasks
  end
  if type(decoded.starred_task_ids) == "table" then
    tasksState.starredTaskIds = decoded.starred_task_ids
  end
  if type(decoded.notes) == "table" then
    notesState.notes = decoded.notes
  end
  if type(decoded.last_keep_synced_at) == "number" then
    notesState.lastSyncedAt = decoded.last_keep_synced_at
  end
  if type(decoded.keep_error_kind) == "string" then
    notesState.errorKind = decoded.keep_error_kind
  end
  if type(decoded.keep_error) == "string" then
    notesState.error = decoded.keep_error
  end
  if operation == "keep-create" and type(decoded.note) == "table" then
    local createdNote = decoded.note
    local replaced = false
    for index, note in ipairs(notesState.notes) do
      if note.id == createdNote.id then
        notesState.notes[index] = createdNote
        replaced = true
        break
      end
    end
    if not replaced then
      table.insert(notesState.notes, createdNote)
    end
    notesState.errorKind = ""
    notesState.error = ""
  elseif operation == "keep-delete" and type(decoded.note_id) == "string" then
    local remainingNotes = {}
    for _, note in ipairs(notesState.notes) do
      if note.id ~= decoded.note_id and note.name ~= "notes/" .. decoded.note_id then
        table.insert(remainingNotes, note)
      end
    end
    notesState.notes = remainingNotes
    notesState.errorKind = ""
    notesState.error = ""
  end
  applyMutationLocally(operation, decoded, argv)
  if type(decoded.last_synced_at) == "number" and decoded.last_synced_at > 0 then
    calendarState.lastSyncedAt = decoded.last_synced_at
    tasksState.lastSyncedAt = decoded.last_synced_at
    nextRetryAtSec = 0
  end
  if type(decoded.next_retry_at) == "number" and decoded.next_retry_at > 0 then
    nextRetryAtSec = decoded.next_retry_at
  end
  publishNotes()
  return true, "", "", decoded
end

local function runCli(argv, timeoutMs, fallbackClientId, sender, seq, onDone)
  if inFlight then
    reply(sender, seq, false, "Another operation is already in progress.", "busy")
    return
  end
  inFlight = true
  publishStatus()
  runWithTimeout(argv, timeoutMs, function(res)
    inFlight = false
    local operation = cliOperation(argv)
    local ok, msg, errKind, decoded = applyHelperResponse(res, fallbackClientId, operation, argv)
    recordDiagnostic("helper_result", {
      operation = operation,
      ok = ok,
      errorKind = errKind,
      message = if ok then "" else msg,
      exitCode = if type(res) == "table" then res.exitCode else -1,
      timedOut = if type(res) == "table" then res.timedOut == true else false,
    })
    publishCalendar()
    publishTasks()
    publishStatus()
    if onDone then
      onDone(ok, msg, errKind, decoded)
    else
      reply(sender, seq, ok, msg, errKind)
    end
  end)
end

local function stageJsonAndRun(filename, payloadTable, buildArgv, timeoutMs, fallbackClientId, sender, seq, onDone)
  local dataDir = noctalia.pluginDataDir()
  if type(dataDir) ~= "string" or dataDir == "" then
    reply(sender, seq, false, "Plugin data directory is unavailable.", "internal_error")
    return
  end
  local filePath = dataDir .. "/" .. filename
  local encoded = noctalia.json.encode(payloadTable)
  if type(encoded) ~= "string" or not noctalia.writeFile(filePath, encoded) then
    reply(sender, seq, false, "Failed to write temporary payload file.", "internal_error")
    return
  end
  runWithTimeout({ "chmod", "600", filePath }, 5000, function()
    runCli(buildArgv(filePath), timeoutMs, fallbackClientId, sender, seq, onDone)
  end)
end

local function syncAllInternal(sender, seq, forceFull)
  local cfg = readSettings()
  lastPollAttemptMs = noctalia.nowMs()
  local argv = if forceFull then buildCliCommand("sync-full", "--force-full") else buildCliCommand("sync-full")
  runCli(argv, SYNC_TIMEOUT_MS, cfg.clientId, sender, seq, nil)
end

local function startLoginFlow(cid, loginHint, sender, seq)
  if inFlight then
    reply(sender, seq, false, "Another operation is already in progress.", "busy")
    return
  end
  local dataDir = noctalia.pluginDataDir()
  if type(dataDir) ~= "string" or dataDir == "" then
    reply(sender, seq, false, "Plugin data directory is unavailable.", "internal_error")
    return
  end

  local resultFile = dataDir .. "/.login_result.tmp"
  local authUrlFile = dataDir .. "/.auth_url.tmp"
  if not noctalia.writeFile(resultFile, "") or not noctalia.writeFile(authUrlFile, "") then
    reply(sender, seq, false, "Failed to prepare temporary sign-in files.", "internal_error")
    return
  end

  pendingAuthUrl = ""
  openedAuthUrl = ""
  authState.lastErrorKind = ""
  authState.lastError = ""
  local argv = buildCliCommand("login", "--timeout", "120", "--result-file", resultFile)
  if cid ~= "" then
    table.insert(argv, "--client-id")
    table.insert(argv, cid)
  end
  if loginHint ~= "" then
    table.insert(argv, "--login-hint")
    table.insert(argv, loginHint)
  end

  local boundedArgv = {
    "timeout",
    "--signal=TERM",
    "--kill-after=2s",
    "155",
  }
  for _, arg in ipairs(argv) do
    table.insert(boundedArgv, arg)
  end

  inFlight = true
  pendingLogin = {
    resultFile = resultFile,
    authUrlFile = authUrlFile,
    clientId = cid,
    sender = sender,
    seq = seq,
    deadlineMs = noctalia.nowMs() + 160000,
  }
  loginPollPending = false
  publishStatus()
  recordDiagnostic("process_started", {
    operation = "login",
    timeoutMs = 155000,
  })
  local launched = noctalia.runAsync(boundedArgv)
  if launched == false then
    pendingLogin = nil
    inFlight = false
    authState.lastErrorKind = "internal_error"
    authState.lastError = "Noctalia could not start the Google sign-in helper."
    publishStatus()
    reply(sender, seq, false, authState.lastError, authState.lastErrorKind)
  end
end

local function pollLoginResult()
  local login = pendingLogin
  if login == nil then
    loginPollPending = false
    return
  end
  runWithTimeout({ "cat", login.resultFile }, 2000, function(res)
    loginPollPending = false
    if pendingLogin ~= login then
      return
    end

    local output = if res and res.exitCode == 0 and type(res.stdout) == "string" then noctalia.string.trim(res.stdout) else ""
    if output ~= "" then
      if not noctalia.writeFile(login.resultFile, "") then
        recordDiagnostic("login_result_cleanup_failed", { operation = "login" })
        runWithTimeout({ "rm", "-f", login.resultFile }, 5000, function(cleanupRes)
          if not cleanupRes or cleanupRes.exitCode ~= 0 then
            recordDiagnostic("login_result_cleanup_failed", { operation = "login" })
          end
        end)
      end
      pendingLogin = nil
      inFlight = false
      local response = { stdout = output }
      local ok, message, errorKind = applyHelperResponse(response, login.clientId, "login")
      recordDiagnostic("helper_result", {
        operation = "login",
        ok = ok,
        errorKind = errorKind,
        message = if ok then "" else message,
        exitCode = 0,
        timedOut = false,
      })
      publishCalendar()
      publishTasks()
      publishStatus()
      if ok then
        syncAllInternal(login.sender, login.seq, true)
      else
        reply(login.sender, login.seq, false, message, errorKind)
      end
      return
    end

    if noctalia.nowMs() >= login.deadlineMs then
      pendingLogin = nil
      inFlight = false
      authState.lastErrorKind = "timeout"
      authState.lastError = "Google sign-in did not finish before its local timeout."
      recordDiagnostic("helper_result", {
        operation = "login",
        ok = false,
        errorKind = authState.lastErrorKind,
        message = authState.lastError,
        exitCode = 124,
        timedOut = true,
      })
      publishStatus()
      reply(login.sender, login.seq, false, authState.lastError, authState.lastErrorKind)
    end
  end)
end

local function missingAvatarExists()
  for _, acct in ipairs(authState.accounts or {}) do
    if type(acct) == "table" and type(acct.email) == "string" and acct.email ~= "" then
      local pic = if type(acct.picture) == "string" then acct.picture else ""
      local av = if type(acct.avatar_path) == "string" then acct.avatar_path else ""
      if pic ~= "" and av == "" and not avatarSyncTried[acct.email] then
        return true
      end
    end
  end
  return false
end

local function markAvatarSyncTried()
  for _, acct in ipairs(authState.accounts or {}) do
    if type(acct) == "table" and type(acct.email) == "string" and acct.email ~= "" then
      avatarSyncTried[acct.email] = true
    end
  end
end

local function probeAuthAndSync(sender, seq)
  lastAuthProbeMs = noctalia.nowMs()
  runCli(buildCliCommand("auth-status"), 10000, readSettings().clientId, sender, seq, function(ok, msg, errKind)
    if ok and authState.connected then
      if missingAvatarExists() then
        markAvatarSyncTried()
        runCli(buildCliCommand("avatar-sync"), 15000, readSettings().clientId, nil, nil, function()
          syncAllInternal(sender, seq, false)
        end)
      else
        syncAllInternal(sender, seq, false)
      end
    elseif sender ~= nil then
      reply(sender, seq, ok, msg, errKind)
    end
  end)
end

local function openBrowserUrl(targetUrl, onDone)
  if type(targetUrl) ~= "string" or targetUrl:sub(1, 8) ~= "https://" then
    if onDone then onDone(false, "Only HTTPS URLs can be opened.") end
    return
  end
  local argv = buildCliCommand("open-url", "--url", targetUrl)
  recordDiagnostic("browser_launch_requested", { operation = "open-url" })
  runWithTimeout(argv, 15000, function(res)
    local decoded = if res and type(res.stdout) == "string" then noctalia.json.decode(res.stdout) else nil
    local ok = res ~= nil and res.timedOut ~= true and type(decoded) == "table" and decoded.ok == true
    local message = if ok then "" elseif type(decoded) == "table" and type(decoded.message) == "string" then decoded.message else "Could not open the sign-in link in a browser."
    recordDiagnostic("browser_launch_result", {
      ok = ok,
      errorKind = if ok then "" else "browser",
      message = message,
    })
    if onDone then onDone(ok, message) end
  end)
end

local function pollLoginFlow()
  local login = pendingLogin
  if login == nil or loginPollPending then
    return
  end
  loginPollPending = true
  runWithTimeout({ "cat", login.authUrlFile }, 2000, function(res)
    if pendingLogin ~= login then
      loginPollPending = false
      return
    end
    local cleanUrl = if res and res.exitCode == 0 and type(res.stdout) == "string" then noctalia.string.trim(res.stdout) else ""
    if cleanUrl:sub(1, 8) == "https://" then
      local changed = pendingAuthUrl ~= cleanUrl
      pendingAuthUrl = cleanUrl
      if changed then
        recordDiagnostic("auth_url_staged", {
          operation = "login",
          authUrlStaged = true,
        })
        publishStatus()
      end
      if openedAuthUrl ~= cleanUrl then
        openedAuthUrl = cleanUrl
        openBrowserUrl(cleanUrl, function(ok, message)
          if not ok and pendingLogin == login then
            authState.lastErrorKind = "browser"
            authState.lastError = message
            publishStatus()
          end
          pollLoginResult()
        end)
        return
      end
    end
    pollLoginResult()
  end)
end

local function handleCommand(sender, cmd)
  if type(cmd) ~= "table" or type(cmd.seq) ~= "number" then
    return
  end
  local op = cmd.op
  recordDiagnostic("command_received", {
    sender = sender,
    seq = cmd.seq,
    operation = if type(op) == "string" then op else "unknown",
  })
  local prevSeq = lastSeqBySender[sender] or 0
  if cmd.seq <= prevSeq then
    recordDiagnostic("command_ignored_duplicate", {
      sender = sender,
      seq = cmd.seq,
    })
    return
  end
  lastSeqBySender[sender] = cmd.seq
  noctalia.state.set("organizer_svc_seq", lastSeqBySender)

  local args = if type(cmd.args) == "table" then cmd.args else {}
  local cfg = readSettings()

  if op == "open_url" then
    local targetUrl = if type(args.url) == "string" then noctalia.string.trim(args.url) else ""
    if targetUrl:sub(1, 8) == "https://" then
      openBrowserUrl(targetUrl, function(ok, message)
        reply(sender, cmd.seq, ok, message, if ok then "" else "browser")
      end)
    else
      reply(sender, cmd.seq, false, "Only HTTPS URLs can be opened.", "validation")
    end
  elseif op == "copy_text" then
    local textVal = if type(args.text) == "string" then args.text else ""
    if textVal ~= "" then
      local copyScript = [[
        if command -v wl-copy >/dev/null 2>&1; then
          printf %s "$1" | wl-copy
        elif command -v xclip >/dev/null 2>&1; then
          printf %s "$1" | xclip -selection clipboard
        elif command -v xsel >/dev/null 2>&1; then
          printf %s "$1" | xsel --clipboard --input
        else
          exit 127
        fi
      ]]
      runWithTimeout({ "sh", "-c", copyScript, "_", textVal }, 5000, function(res)
        local ok = res ~= nil and res.timedOut ~= true and res.exitCode == 0
        reply(sender, cmd.seq, ok, if ok then "" else "Could not copy the sign-in link to the clipboard.", if ok then "" else "clipboard")
      end)
    else
      reply(sender, cmd.seq, false, "Nothing to copy.", "validation")
    end
  elseif op == "drive_search" then
    local q = if type(args.query) == "string" then noctalia.string.trim(args.query) else ""
    runCli(buildCliCommand("drive-search", "--query", q, "--limit", "15"), 20000, cfg.clientId, sender, cmd.seq, nil)
  elseif op == "keep_sync" then
    runCli(buildCliCommand("keep-sync"), SYNC_TIMEOUT_MS, cfg.clientId, sender, cmd.seq, nil)
  elseif op == "keep_create" then
    local payload = if type(args.note) == "table" then args.note else {}
    stageJsonAndRun(".keep_create.tmp", payload, function(path)
      return buildCliCommand("keep-create", "--payload-file", path)
    end, 20000, cfg.clientId, sender, cmd.seq, nil)
  elseif op == "keep_delete" then
    local noteId = if type(args.note_id) == "string" then args.note_id else ""
    runCli(buildCliCommand("keep-delete", "--note-id", noteId), 20000, cfg.clientId, sender, cmd.seq, nil)
  elseif op == "auth_status" or op == "accounts_list" then
    runCli(buildCliCommand("auth-status"), 10000, cfg.clientId, sender, cmd.seq, nil)
  elseif op == "account_switch" then
    local targetEmail = if type(args.email) == "string" then noctalia.string.trim(args.email) else ""
    calendarState.calendars = {}
    calendarState.events = {}
    calendarState.searchResults = {}
    calendarState.freeBusy = nil
    calendarState.driveFiles = {}
    calendarState.lastSyncedAt = 0
    tasksState.tasklists = {}
    tasksState.tasks = {}
    tasksState.starredTaskIds = {}
    tasksState.lastSyncedAt = 0
    notesState.notes = {}
    notesState.lastSyncedAt = 0
    notesState.errorKind = ""
    notesState.error = ""
    publishNotes()
    runCli(buildCliCommand("account-switch", "--email", targetEmail), 10000, cfg.clientId, sender, cmd.seq, function(ok, msg, errKind)
      if ok and authState.connected then
        syncAllInternal(sender, cmd.seq, false)
      else
        reply(sender, cmd.seq, ok, msg, errKind)
      end
    end)
  elseif op == "save_client_secret" then
    local cid = if type(args.clientId) == "string" then noctalia.string.trim(args.clientId) else ""
    local rawSecret = if type(args.clientSecret) == "string" then args.clientSecret else ""
    local dataDir = noctalia.pluginDataDir()
    if type(dataDir) ~= "string" or dataDir == "" then
      reply(sender, cmd.seq, false, "Plugin data directory is unavailable.", "internal_error")
      return
    end
    local secretFile = dataDir .. "/.secret.tmp"
    if not noctalia.writeFile(secretFile, rawSecret) then
      reply(sender, cmd.seq, false, "Failed to stage temporary secret file.", "internal_error")
      return
    end
    runWithTimeout({ "chmod", "600", secretFile }, 5000, function()
      local argv = buildCliCommand("save-client-secret", "--secret-file", secretFile)
      if cid ~= "" then
        table.insert(argv, "--client-id")
        table.insert(argv, cid)
      end
      runCli(argv, 10000, if cid ~= "" then cid else cfg.clientId, sender, cmd.seq, nil)
    end)
  elseif op == "login" then
    local cid = if type(args.clientId) == "string" and noctalia.string.trim(args.clientId) ~= "" then noctalia.string.trim(args.clientId) else cfg.clientId
    if cid ~= "" then
      authState.clientId = cid
      authState.hasClientId = true
    end
    local loginHint = if type(args.loginHint) == "string" then noctalia.string.trim(args.loginHint) else ""
    local inlineSecret = if type(args.clientSecret) == "string" then noctalia.string.trim(args.clientSecret) else ""
    if inlineSecret ~= "" then
      local dataDir = noctalia.pluginDataDir()
      if type(dataDir) ~= "string" or dataDir == "" then
        reply(sender, cmd.seq, false, "Plugin data directory is unavailable.", "internal_error")
        return
      end
      local secretFile = dataDir .. "/.secret.tmp"
      if not noctalia.writeFile(secretFile, inlineSecret) then
        reply(sender, cmd.seq, false, "Failed to stage temporary secret file.", "internal_error")
        return
      end
      runWithTimeout({ "chmod", "600", secretFile }, 5000, function()
        local saveArgv = buildCliCommand("save-client-secret", "--secret-file", secretFile)
        if cid ~= "" then
          table.insert(saveArgv, "--client-id")
          table.insert(saveArgv, cid)
        end
        runCli(saveArgv, 10000, cid, sender, cmd.seq, function(secOk, secMsg, secKind)
          if secOk then
            startLoginFlow(cid, loginHint, sender, cmd.seq)
          else
            reply(sender, cmd.seq, false, secMsg, secKind)
          end
        end)
      end)
    else
      startLoginFlow(cid, loginHint, sender, cmd.seq)
    end
  elseif op == "refresh" then
    runCli(buildCliCommand("refresh", "--client-id", cfg.clientId, "--force"), 15000, cfg.clientId, sender, cmd.seq, function(ok, msg, errKind)
      if ok then
        syncAllInternal(sender, cmd.seq, false)
      else
        reply(sender, cmd.seq, false, msg, errKind)
      end
    end)
  elseif op == "logout" then
    local targetEmail = if type(args.email) == "string" then noctalia.string.trim(args.email) else ""
    local logoutAll = (args.all == true)
    authState.expiresAt = 0
    authState.hasDriveScope = false
    authState.hasKeepScope = false
    authState.lastErrorKind = ""
    authState.lastError = ""
    nextRetryAtSec = 0
    calendarState.calendars = {}
    calendarState.events = {}
    calendarState.searchResults = {}
    calendarState.freeBusy = nil
    calendarState.driveFiles = {}
    calendarState.lastSyncedAt = 0
    tasksState.tasklists = {}
    tasksState.tasks = {}
    tasksState.starredTaskIds = {}
    tasksState.lastSyncedAt = 0
    notesState.notes = {}
    notesState.lastSyncedAt = 0
    notesState.errorKind = ""
    notesState.error = ""
    publishNotes()
    local argv = buildCliCommand("logout", "--keep-client")
    if logoutAll then
      table.insert(argv, "--all")
    elseif targetEmail ~= "" then
      table.insert(argv, "--email")
      table.insert(argv, targetEmail)
    end
    runCli(argv, 15000, cfg.clientId, sender, cmd.seq, function(ok, msg, errKind)
      if ok and authState.connected then
        syncAllInternal(sender, cmd.seq, false)
      else
        reply(sender, cmd.seq, ok, msg, errKind)
      end
    end)
  elseif op == "sync_all" then
    nextRetryAtSec = 0
    syncAllInternal(sender, cmd.seq, args.force_full == true)
  elseif op == "calendar_freebusy" then
    local sDate = if type(args.start_date) == "string" then args.start_date else ""
    local eDate = if type(args.end_date) == "string" then args.end_date else sDate
    local sTime = if type(args.start_time) == "string" then args.start_time else "09:00"
    local eTime = if type(args.end_time) == "string" then args.end_time else "10:00"
    local emailsStr = if type(args.emails) == "string" then args.emails else ""
    local tzStr = if type(args.time_zone) == "string" then args.time_zone else ""
    local allDayFlag = if args.is_all_day == true then "--all-day" else nil
    runCli(
      buildCliCommand("calendar-freebusy", "--start-date", sDate, "--end-date", eDate, "--start-time", sTime, "--end-time", eTime, "--emails", emailsStr, "--tz", tzStr, allDayFlag),
      20000,
      cfg.clientId,
      sender,
      cmd.seq,
      nil
    )
  elseif op == "calendar_search" then
    local q = if type(args.query) == "string" then noctalia.string.trim(args.query) else ""
    local calId = if type(args.calendar_id) == "string" then args.calendar_id else ""
    if q == "" then
      calendarState.searchResults = {}
      publishCalendar()
      reply(sender, cmd.seq, true, "", "")
      return
    end
    runCli(buildCliCommand("calendar-search", "--query", q, "--calendar-id", calId), 20000, cfg.clientId, sender, cmd.seq, nil)
  elseif op == "calendar_create" then
    local calId = if type(args.calendar_id) == "string" and args.calendar_id ~= "" then args.calendar_id else "primary"
    local payload = if type(args.event) == "table" then args.event else {}
    stageJsonAndRun(".event_create.tmp", payload, function(path)
      return buildCliCommand("calendar-create", "--calendar-id", calId, "--payload-file", path)
    end, 20000, cfg.clientId, sender, cmd.seq, function(ok, msg, errKind)
      reply(sender, cmd.seq, ok, msg, errKind)
    end)
  elseif op == "calendar_update" then
    local calId = if type(args.calendar_id) == "string" and args.calendar_id ~= "" then args.calendar_id else "primary"
    local eventId = if type(args.event_id) == "string" then args.event_id else ""
    local baseUpdated = if type(args.base_updated) == "string" then args.base_updated else ""
    local baseEtag = if type(args.base_etag) == "string" then args.base_etag else ""
    local forceFlag = if args.force == true then "--force" else nil
    local payload = if type(args.event) == "table" then args.event else {}
    stageJsonAndRun(".event_update.tmp", payload, function(path)
      return buildCliCommand("calendar-update", "--calendar-id", calId, "--event-id", eventId, "--payload-file", path, "--base-updated", baseUpdated, "--base-etag", baseEtag, forceFlag)
    end, 20000, cfg.clientId, sender, cmd.seq, function(ok, msg, errKind)
      reply(sender, cmd.seq, ok, msg, errKind)
    end)
  elseif op == "calendar_delete" then
    local calId = if type(args.calendar_id) == "string" and args.calendar_id ~= "" then args.calendar_id else "primary"
    local eventId = if type(args.event_id) == "string" then args.event_id else ""
    runCli(buildCliCommand("calendar-delete", "--calendar-id", calId, "--event-id", eventId), 20000, cfg.clientId, sender, cmd.seq, function(ok, msg, errKind)
      reply(sender, cmd.seq, ok, msg, errKind)
    end)
  elseif op == "tasklists_create" then
    local title = if type(args.title) == "string" then noctalia.string.trim(args.title) else ""
    runCli(buildCliCommand("tasklists-create", "--title", title), 20000, cfg.clientId, sender, cmd.seq, function(ok, msg, errKind)
      reply(sender, cmd.seq, ok, msg, errKind)
    end)
  elseif op == "tasklists_update" then
    local listId = if type(args.tasklist_id) == "string" then args.tasklist_id else ""
    local title = if type(args.title) == "string" then noctalia.string.trim(args.title) else ""
    runCli(buildCliCommand("tasklists-update", "--tasklist-id", listId, "--title", title), 20000, cfg.clientId, sender, cmd.seq, function(ok, msg, errKind)
      reply(sender, cmd.seq, ok, msg, errKind)
    end)
  elseif op == "tasklists_delete" then
    local listId = if type(args.tasklist_id) == "string" then args.tasklist_id else ""
    runCli(buildCliCommand("tasklists-delete", "--tasklist-id", listId), 20000, cfg.clientId, sender, cmd.seq, function(ok, msg, errKind)
      reply(sender, cmd.seq, ok, msg, errKind)
    end)
  elseif op == "tasks_clear_completed" then
    local listId = if type(args.tasklist_id) == "string" then args.tasklist_id else ""
    runCli(buildCliCommand("tasks-clear-completed", "--tasklist-id", listId), 20000, cfg.clientId, sender, cmd.seq, function(ok, msg, errKind)
      reply(sender, cmd.seq, ok, msg, errKind)
    end)
  elseif op == "tasks_star" then
    local taskId = if type(args.task_id) == "string" then args.task_id else ""
    local starFlag = if args.starred == true then "true" else "false"
    runCli(buildCliCommand("tasks-star", "--task-id", taskId, "--starred", starFlag), 10000, cfg.clientId, sender, cmd.seq, nil)
  elseif op == "tasks_create" then
    local listId = if type(args.tasklist_id) == "string" and args.tasklist_id ~= "" then args.tasklist_id else "@default"
    local payload = if type(args.task) == "table" then args.task else {}
    stageJsonAndRun(".task_create.tmp", payload, function(path)
      return buildCliCommand("tasks-create", "--tasklist-id", listId, "--payload-file", path)
    end, 20000, cfg.clientId, sender, cmd.seq, function(ok, msg, errKind)
      reply(sender, cmd.seq, ok, msg, errKind)
    end)
  elseif op == "tasks_update" then
    local srcListId = if type(args.tasklist_id) == "string" and args.tasklist_id ~= "" then args.tasklist_id else "@default"
    local dstListId = if type(args.target_list_id) == "string" and args.target_list_id ~= "" then args.target_list_id else srcListId
    local taskId = if type(args.task_id) == "string" then args.task_id else ""
    local baseUpdated = if type(args.base_updated) == "string" then args.base_updated else ""
    local baseEtag = if type(args.base_etag) == "string" then args.base_etag else ""
    local forceFlag = if args.force == true then "--force" else nil
    local payload = if type(args.task) == "table" then args.task else {}
    stageJsonAndRun(".task_update.tmp", payload, function(path)
      return buildCliCommand("tasks-update", "--tasklist-id", srcListId, "--task-id", taskId, "--payload-file", path, "--base-updated", baseUpdated, "--base-etag", baseEtag, forceFlag)
    end, 20000, cfg.clientId, sender, cmd.seq, function(ok, msg, errKind)
      if not ok then
        reply(sender, cmd.seq, false, msg, errKind)
        return
      end
      if dstListId ~= srcListId then
        runCli(buildCliCommand("tasks-move", "--source-list-id", srcListId, "--target-list-id", dstListId, "--task-id", taskId), 20000, cfg.clientId, sender, cmd.seq, function(moveOk, moveMsg, moveErrKind)
          reply(sender, cmd.seq, moveOk, moveMsg, moveErrKind)
        end)
      else
        reply(sender, cmd.seq, true, "", "")
      end
    end)
  elseif op == "tasks_toggle" then
    local listId = if type(args.tasklist_id) == "string" and args.tasklist_id ~= "" then args.tasklist_id else "@default"
    local taskId = if type(args.task_id) == "string" then args.task_id else ""
    local completedFlag = if args.completed == true then "true" else "false"
    runCli(buildCliCommand("tasks-toggle", "--tasklist-id", listId, "--task-id", taskId, "--completed", completedFlag), 20000, cfg.clientId, sender, cmd.seq, function(ok, msg, errKind)
      reply(sender, cmd.seq, ok, msg, errKind)
    end)
  elseif op == "tasks_delete" then
    local listId = if type(args.tasklist_id) == "string" and args.tasklist_id ~= "" then args.tasklist_id else "@default"
    local taskId = if type(args.task_id) == "string" then args.task_id else ""
    runCli(buildCliCommand("tasks-delete", "--tasklist-id", listId, "--task-id", taskId), 20000, cfg.clientId, sender, cmd.seq, function(ok, msg, errKind)
      reply(sender, cmd.seq, ok, msg, errKind)
    end)
  else
    reply(sender, cmd.seq, false, "Unknown command.", "validation")
  end
end

noctalia.state.watch("organizer_cmd_panel", function(cmd)
  handleCommand("panel", cmd)
end)

noctalia.state.watch("organizer_cmd_browser", function(cmd)
  handleCommand("browser", cmd)
end)

recordDiagnostic("service_started", { inFlight = inFlight })
publishCalendar()
publishTasks()
publishNotes()
publishStatus()
runCli(buildCliCommand("sync-status"), 8000, readSettings().clientId, nil, nil, function()
  probeAuthAndSync(nil, nil)
end)

function update()
  local currentTimeMs = noctalia.nowMs()
  if currentTimeMs - lastDiagnosticHeartbeatMs >= 15000 then
    lastDiagnosticHeartbeatMs = currentTimeMs
    recordDiagnostic("service_heartbeat", { inFlight = inFlight })
  end
  local cfg = readSettings()
  if inFlight then
    pollLoginFlow()
  else
    pendingAuthUrl = ""
    openedAuthUrl = ""
  end
  publishStatus()
  if inFlight then
    return
  end
  if authState.connected then
    local nowSec = math.floor(currentTimeMs / 1000)
    local intervalMs = cfg.syncIntervalMinutes * 60 * 1000
    if nowSec >= nextRetryAtSec and (currentTimeMs - lastPollAttemptMs) >= intervalMs then
      syncAllInternal(nil, nil, false)
    end
  elseif not authState.needsReauth then
    local probeIntervalMs = if isWithinStartupGrace() then 10000 else 30000
    if (currentTimeMs - lastAuthProbeMs) >= probeIntervalMs then
      probeAuthAndSync(nil, nil)
    end
  end
end