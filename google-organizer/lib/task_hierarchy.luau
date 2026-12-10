--!nonstrict
-- lib/task_hierarchy.luau
-- Resolves subtask-to-parent attribution across the full synced tasks list.

local M = {}

function M.buildTaskById(tasks)
  local taskById = {}
  for _, task in ipairs(tasks or {}) do
    if type(task) == "table" and type(task.id) == "string" and task.id ~= "" then
      taskById[task.id] = task
    end
  end
  return taskById
end

function M.titleForId(taskById, taskId)
  if type(taskById) ~= "table" or type(taskId) ~= "string" or taskId == "" then
    return ""
  end
  local task = taskById[taskId]
  if type(task) == "table" and type(task.title) == "string" then
    return task.title
  end
  return ""
end

function M.parentTitle(taskById, task)
  if type(task) ~= "table" or type(task.parent) ~= "string" or task.parent == "" then
    return ""
  end
  return M.titleForId(taskById, task.parent)
end

function M.isSubtask(task)
  return type(task) == "table" and type(task.parent) == "string" and task.parent ~= ""
end

return M