local testPath = arg[0]:gsub("\\", "/")
local root = testPath:match("^(.*)/tests/[^/]+$")
assert(root, "Could not locate repository root from test path")

local hierarchy = dofile(root .. "/google-organizer/lib/task_hierarchy.luau")
local allTasks = {
  { id = "parent", title = "Prepare release" },
  { id = "child", title = "Write notes", parent = "parent" },
  { id = "orphan_child", title = "Orphan item", parent = "missing_parent" },
}
local taskById = hierarchy.buildTaskById(allTasks)
local filteredTasks = { allTasks[2], allTasks[3] }

assert(#filteredTasks == 2, "Expected filtered tasks without parent")
assert(hierarchy.isSubtask(filteredTasks[1]) == true)
assert(hierarchy.parentTitle(taskById, filteredTasks[1]) == "Prepare release")
assert(hierarchy.parentTitle(taskById, filteredTasks[2]) == "")
assert(hierarchy.titleForId(taskById, "missing") == "")