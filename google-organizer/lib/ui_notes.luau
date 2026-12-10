--!nonstrict
-- Keep Notes UI: cached text/checklist previews, creation, search, and deletion.

local theme = require("./theme.luau")
local typography = require("./typography.luau")

local M = {}

local function filteredNotes(notes, query)
  local search = if type(query) == "string" then noctalia.string.trim(query):lower() else ""
  local result = {}
  for _, note in ipairs(notes or {}) do
    local title = tostring(note.title or ""):lower()
    local content = tostring(note.content or ""):lower()
    if search == "" or title:find(search, 1, true) or content:find(search, 1, true) then
      table.insert(result, note)
    end
  end
  return result
end

local function renderNoteCard(note, index, props)
  local noteId = tostring(note.id or "")
  local confirming = props.confirmDeleteNoteId == noteId
  local actions
  if confirming then
    actions = ui.row({ gap = theme.space.xs, align = "center" }, {
      ui.button({
        text = noctalia.tr("notes.confirm_delete"),
        variant = "primary",
        controlSize = "sm",
        enabled = not props.busy and props.connected == true,
        onClick = function()
          props.onDeleteNote(note)
        end,
      }),
      ui.button({
        text = noctalia.tr("notes.cancel"),
        variant = "ghost",
        controlSize = "sm",
        onClick = props.onCancelDelete,
      }),
    })
  else
    actions = ui.button({
      glyph = "trash",
      variant = "ghost",
      controlSize = "sm",
      tooltip = noctalia.tr("notes.delete"),
      enabled = props.connected == true and not props.busy,
      onClick = function()
        props.onAskDeleteNote(note)
      end,
    })
  end

  local children = {
    ui.row({ gap = theme.space.sm, align = "center" }, {
      typography.label({
        text = if type(note.title) == "string" and note.title ~= "" then note.title else noctalia.tr("notes.untitled"),
        fontSize = 14,
        fontWeight = "bold",
        color = theme.colors.onSurface,
        flexGrow = 1,
      }),
      actions,
    }),
  }
  if type(note.content) == "string" and note.content ~= "" then
    table.insert(children, typography.label({
      text = note.content,
      fontSize = 12,
      color = theme.colors.onSurface,
    }))
  end
  if type(note.updated) == "string" and note.updated ~= "" then
    table.insert(children, typography.label({
      text = note.updated,
      fontSize = 10,
      color = theme.colors.onSurfaceVariant,
      maxLines = 1,
    }))
  end

  return ui.column({
    gap = theme.space.sm,
    padding = theme.space.md,
    radius = theme.radius.lg,
    fill = theme.colors.notePalette[((index - 1) % #theme.colors.notePalette) + 1],
    align = "stretch",
  }, children)
end

function M.view(props)
  local formItems = {
    ui.row({ gap = theme.space.sm, align = "center" }, {
      typography.label({
        text = noctalia.tr("notes.new_note"),
        fontSize = 13,
        fontWeight = "bold",
        color = theme.colors.onSurface,
        flexGrow = 1,
      }),
    }),
    ui.input({
      key = "keep_title_" .. tostring(props.composerKey or 0),
      value = props.title or "",
      placeholder = noctalia.tr("notes.title_placeholder"),
      onChange = props.onTitleChange,
    }),
    ui.input({
      key = "keep_content_" .. tostring(props.composerKey or 0) .. "_" .. tostring(typography.multilineInputHeight(props.content)),
      value = props.content or "",
      placeholder = noctalia.tr("notes.content_placeholder"),
      multiline = true,
      submitOnEnter = false,
      focus = props.contentFocus == true,
      height = typography.multilineInputHeight(props.content),
      onChange = props.onContentChange,
    }),
    ui.row({ gap = theme.space.sm, align = "center" }, {
      ui.button({
        text = noctalia.tr("notes.save"),
        glyph = "plus",
        variant = "primary",
        controlSize = "sm",
        enabled = props.connected == true and not props.busy and type(props.title) == "string" and noctalia.string.trim(props.title) ~= "",
        onClick = props.onCreate,
      }),
      ui.button({
        text = noctalia.tr("notes.sync"),
        glyph = "refresh",
        variant = "ghost",
        controlSize = "sm",
        enabled = props.connected == true and not props.busy,
        onClick = props.onSync,
      }),
    }),
  }

  local body = {
    typography.label({
      text = noctalia.tr("notes.heading"),
      fontSize = 18,
      fontWeight = "bold",
      color = theme.colors.onSurface,
    }),
    ui.column({
      gap = theme.space.sm,
      padding = theme.space.md,
      radius = theme.radius.lg,
      fill = theme.colors.surfaceCard,
      align = "stretch",
    }, formItems),
  }

  if props.connected == true and (props.hasKeepScope ~= true or props.errorKind == "keep_access_required") then
    table.insert(body, ui.row({
      fill = theme.colors.secondaryTint,
      radius = theme.radius.md,
      padding = theme.space.sm,
      gap = theme.space.sm,
      align = "center",
    }, {
      ui.glyph({ name = "info", size = 14, color = theme.colors.secondary }),
      typography.label({
        text = noctalia.tr("notes.workspace_required"),
        fontSize = 11,
        color = theme.colors.onSurface,
        flexGrow = 1,
      }),
    }))
  elseif type(props.error) == "string" and props.error ~= "" then
    table.insert(body, ui.row({
      fill = theme.colors.errorTint,
      radius = theme.radius.md,
      padding = theme.space.sm,
      gap = theme.space.sm,
      align = "center",
    }, {
      ui.glyph({ name = "alert-circle", size = 14, color = theme.colors.error }),
      typography.label({
        text = props.error,
        fontSize = 11,
        color = theme.colors.error,
        flexGrow = 1,
      }),
    }))
  end

  table.insert(body, ui.input({
    key = "keep_search_" .. tostring(props.searchKey or 0),
    value = props.searchQuery or "",
    placeholder = noctalia.tr("notes.search_placeholder"),
    onChange = props.onSearchChange,
  }))

  local notes = filteredNotes(props.notes, props.searchQuery)
  local cards = {}
  for index, note in ipairs(notes) do
    table.insert(cards, renderNoteCard(note, index, props))
  end
  if #cards == 0 then
    table.insert(cards, ui.column({
      gap = theme.space.sm,
      padding = theme.space.lg,
      radius = theme.radius.lg,
      fill = theme.colors.surfaceCard,
      align = "center",
    }, {
      typography.label({
        text = if (props.notes or {})[1] == nil then noctalia.tr("notes.empty_title") else noctalia.tr("notes.no_matches"),
        fontSize = 13,
        fontWeight = "bold",
        color = theme.colors.onSurface,
      }),
      typography.label({
        text = noctalia.tr("notes.empty_hint"),
        fontSize = 11,
        color = theme.colors.onSurfaceVariant,
      }),
    }))
  end

  local notesContent
  if #notes <= 1 then
    notesContent = ui.column({ gap = theme.space.sm, align = "stretch" }, cards)
  else
    local leftCards = {}
    local rightCards = {}
    local midpoint = math.ceil(#cards / 2)
    for index, card in ipairs(cards) do
      table.insert(if index <= midpoint then leftCards else rightCards, card)
    end
    notesContent = ui.row({ gap = theme.space.sm, align = "stretch" }, {
      ui.column({ gap = theme.space.sm, align = "stretch", flexGrow = 1 }, leftCards),
      ui.column({ gap = theme.space.sm, align = "stretch", flexGrow = 1 }, rightCards),
    })
  end

  table.insert(body, ui.scroll({ height = 370, maxHeight = 370, flexGrow = 1, fill = true }, {
    notesContent,
  }))

  return ui.column({
    gap = theme.space.md,
    align = "stretch",
    flexGrow = 1,
  }, body)
end

return M
