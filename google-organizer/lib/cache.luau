--!nonstrict
-- lib/cache.luau
-- Helpers for cached snapshot inspection, offline state classification, and sync age formatting.

local M = {}

function M.hasCachedData(calState, tasksState)
  local hasEvents = type(calState) == "table" and type(calState.events) == "table" and #calState.events > 0
  local hasCals = type(calState) == "table" and type(calState.calendars) == "table" and #calState.calendars > 0
  local hasTasks = type(tasksState) == "table" and type(tasksState.tasks) == "table" and #tasksState.tasks > 0
  local hasLists = type(tasksState) == "table" and type(tasksState.tasklists) == "table" and #tasksState.tasklists > 0
  return hasEvents or hasCals or hasTasks or hasLists
end

function M.isOffline(status)
  return type(status) == "table" and status.state == "offline"
end

function M.formatSyncAge(lastSyncedSec, nowSec)
  if type(lastSyncedSec) ~= "number" or lastSyncedSec <= 0 then
    return ""
  end
  local elapsed = math.max(0, math.floor((nowSec or os.time()) - lastSyncedSec))
  if elapsed < 60 then
    return "just now"
  elseif elapsed < 3600 then
    return tostring(math.floor(elapsed / 60)) .. "m ago"
  end
  return tostring(math.floor(elapsed / 3600)) .. "h ago"
end

return M
