--!nonstrict
-- lib/task_order.luau
-- Local-only subtask ordering. Google Tasks exposes no creation timestamp and
-- no writable sibling order, so Dayflow freezes the first-seen order and keeps
-- manual moves in the plugin data directory. Nothing here is sent to Google.

local M = {}

local FILE_NAME = "subtask-order.json"
local store = nil

local function dataPath()
  local dir = noctalia.pluginDataDir()
  if type(dir) ~= "string" or dir == "" then
    return ""
  end
  return dir .. "/" .. FILE_NAME
end

local function keyFor(tasklistId, taskId)
  return tostring(tasklistId or "") .. "|" .. tostring(taskId or "")
end

local function emptyStore()
  return {
    version = 1,
    next = 1,
    created = {},
    orders = {},
  }
end

local function ensureLoaded()
  if store ~= nil then
    return store
  end
  store = emptyStore()
  local path = dataPath()
  if path == "" or not noctalia.fileExists(path) then
    return store
  end
  local raw = noctalia.readFile(path)
  if type(raw) ~= "string" or raw == "" then
    return store
  end
  local ok, decoded = pcall(noctalia.json.decode, raw)
  if not ok or type(decoded) ~= "table" then
    return store
  end
  if type(decoded.created) == "table" then
    store.created = decoded.created
  end
  if type(decoded.orders) == "table" then
    store.orders = decoded.orders
  end
  if type(decoded.next) == "number" and decoded.next >= 1 then
    store.next = math.floor(decoded.next)
  end
  return store
end

local function persist()
  local path = dataPath()
  if path == "" then
    return false
  end
  local encoded = noctalia.json.encode({
    version = 1,
    next = store.next,
    created = store.created,
    orders = store.orders,
  })
  if type(encoded) ~= "string" then
    return false
  end
  return noctalia.writeFile(path, encoded) == true
end

local function positionOf(task)
  return if type(task) == "table" and type(task.position) == "string" then task.position else ""
end

local function updatedOf(task)
  return if type(task) == "table" and type(task.updated) == "string" then task.updated else ""
end

-- Used only while seeding tasks that Dayflow has never seen. Google creates new
-- subtasks at the top of a sibling list, so older items generally have a later
-- update timestamp; position breaks ties. After seeding, the frozen sequence
-- wins and later edits never reshuffle the list.
local function seedBefore(a, b)
  local au, bu = updatedOf(a), updatedOf(b)
  if au ~= bu then
    -- A task without metadata is a just-created optimistic row; it belongs at
    -- the bottom, after every synced task.
    if au == "" then return false end
    if bu == "" then return true end
    return au < bu
  end
  local ap, bp = positionOf(a), positionOf(b)
  if ap ~= bp then
    return ap > bp
  end
  return tostring(a.title or ""):lower() < tostring(b.title or ""):lower()
end

local function createdRank(tasklistId, task)
  local seq = store.created[keyFor(tasklistId, task.id)]
  if type(seq) == "number" then
    return seq
  end
  return nil
end

local function displayBefore(tasklistId, a, b)
  local ac = createdRank(tasklistId, a)
  local bc = createdRank(tasklistId, b)
  if ac ~= nil and bc ~= nil and ac ~= bc then
    return ac < bc
  end
  if ac ~= nil and bc == nil then
    return true
  end
  if ac == nil and bc ~= nil then
    return false
  end
  return seedBefore(a, b)
end

-- Freeze a creation sequence for every task that has not been seen before.
-- Returns true only when the local file actually changed.
function M.syncTasks(tasks)
  ensureLoaded()
  local missing = {}
  for _, task in ipairs(tasks or {}) do
    if type(task) == "table" and type(task.id) == "string" and task.id ~= ""
      and task.id:sub(1, 11) ~= "optimistic-"
      and type(store.created[keyFor(task.tasklist_id, task.id)]) ~= "number" then
      table.insert(missing, task)
    end
  end
  if #missing == 0 then
    return false
  end
  table.sort(missing, seedBefore)
  for _, task in ipairs(missing) do
    local key = keyFor(task.tasklist_id, task.id)
    if type(store.created[key]) ~= "number" then
      store.created[key] = store.next
      store.next += 1
    end
  end
  persist()
  return true
end

-- Return subtasks in saved order first, then oldest/created-first for the rest.
function M.order(tasklistId, parentId, children)
  ensureLoaded()
  local saved = store.orders[keyFor(tasklistId, parentId)]
  local rank = {}
  if type(saved) == "table" then
    for index, id in ipairs(saved) do
      if type(id) == "string" and id ~= "" and rank[id] == nil then
        rank[id] = index
      end
    end
  end

  local out = {}
  for _, child in ipairs(children or {}) do
    if type(child) == "table" then
      table.insert(out, child)
    end
  end
  table.sort(out, function(a, b)
    local ar, br = rank[a.id], rank[b.id]
    if ar ~= nil and br ~= nil then
      return ar < br
    elseif ar ~= nil then
      return true
    elseif br ~= nil then
      return false
    end
    return displayBefore(tasklistId, a, b)
  end)
  return out
end

-- Persist a manual move for one sibling list. `ids` is the current display
-- order, so this also works after a filter has hidden some other tasks.
function M.move(tasklistId, parentId, ids, taskId, direction)
  ensureLoaded()
  local ordered = {}
  local seen = {}
  for _, id in ipairs(ids or {}) do
    if type(id) == "string" and id ~= "" and not seen[id] then
      seen[id] = true
      table.insert(ordered, id)
    end
  end
  local index = nil
  for i, id in ipairs(ordered) do
    if id == taskId then
      index = i
      break
    end
  end
  if index == nil then
    return false
  end
  local target = index + (if direction == "up" then -1 elseif direction == "down" then 1 else 0)
  if target < 1 or target > #ordered then
    return false
  end
  ordered[index], ordered[target] = ordered[target], ordered[index]
  store.orders[keyFor(tasklistId, parentId)] = ordered
  persist()
  return true
end

return M
