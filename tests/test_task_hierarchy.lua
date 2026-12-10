local testPath = arg[0]:gsub("\\", "/")
local root = testPath:match("^(.*)/tests/[^/]+$")
assert(root, "Could not locate repository root from test path")

local hierarchy = dofile(root .. "/google-organizer/lib/task_hierarchy.luau")
local allTasks = {
  { id = "parent", title = "Prepare release" },
  { id = "child", title = "Write notes", parent = "parent" },
}
local taskById = hierarchy.buildTaskById(allTasks)
local filteredTasks = { allTasks[2] }

assert(#filteredTasks == 1, "The parent should be absent from the filtered list")
assert(hierarchy.parentTitle(taskById, filteredTasks[1]) == "Prepare release")
assert(hierarchy.titleForId(taskById, "missing") == "")
