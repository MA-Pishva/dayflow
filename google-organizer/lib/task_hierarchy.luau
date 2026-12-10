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
  local task = taskById[taskId]
  if type(task) == "table" and type(task.title) == "string" then
    return task.title
  end
  return ""
end

function M.parentTitle(taskById, task)
  if type(task) ~= "table" or type(task.parent) ~= "string" then
    return ""
  end
  return M.titleForId(taskById, task.parent)
end

return M
