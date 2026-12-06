--!nonstrict
-- lib/ui_avatar.luau
-- Circular Google account profile picture with deterministic colored monogram fallback.

local theme = require("./theme.luau")

local M = {}

local AVATAR_PALETTE = {
  "#1a73e8",
  "#0b8043",
  "#8e24aa",
  "#d93025",
  "#e37400",
  "#00897b",
  "#3949ab",
}

local function pickColor(seed)
  if type(seed) ~= "string" or seed == "" then
    return AVATAR_PALETTE[1]
  end
  local total = 0
  for i = 1, #seed do
    total += string.byte(seed, i)
  end
  return AVATAR_PALETTE[(total % #AVATAR_PALETTE) + 1]
end

function M.displayName(account)
  if type(account) ~= "table" then
    return ""
  end
  local rawName = if type(account.name) == "string" then noctalia.string.trim(account.name) else ""
  if rawName ~= "" then
    return rawName
  end
  local rawEmail = if type(account.email) == "string" then noctalia.string.trim(account.email) else ""
  if rawEmail == "" or rawEmail == "default@google.local" then
    return "Google"
  end
  local atPos = rawEmail:find("@", 1, true)
  if atPos and atPos > 1 then
    return rawEmail:sub(1, atPos - 1)
  end
  return rawEmail
end

function M.initial(account)
  local label = M.displayName(account)
  local ch = label:match("%w")
  if type(ch) == "string" and ch ~= "" then
    return ch:upper()
  end
  return "G"
end

function M.circle(account, size)
  local px = size or 28
  local email = if type(account) == "table" and type(account.email) == "string" then account.email else ""
  local avatarPath = if type(account) == "table" and type(account.avatar_path) == "string" then account.avatar_path else ""
  local bg = pickColor(email)

  if avatarPath ~= "" and type(ui.image) == "function" then
    return ui.row({
      width = px,
      height = px,
      radius = theme.radius.pill,
      fill = bg,
      align = "center",
    }, {
      ui.image({
        path = avatarPath,
        width = px,
        height = px,
        radius = theme.radius.pill,
        fit = "cover",
      }),
    })
  end

  return ui.row({
    width = px,
    height = px,
    radius = theme.radius.pill,
    fill = bg,
    align = "center",
  }, {
    ui.label({
      text = M.initial(account),
      fontSize = if px >= 34 then 15 else 12,
      fontWeight = "bold",
      color = "#ffffff",
      maxLines = 1,
    }),
  })
end

return M
