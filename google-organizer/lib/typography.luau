--!nonstrict
-- lib/typography.luau
-- Stitch type scale with a hard 12px floor so every label stays readable inside the 860x680 panel.

local M = {}

local PERSIAN_FONT_FAMILY = "Vazirmatn"
local ARABIC_UTF8 = "[\216-\219][\128-\191]"
local MIN_FONT_SIZE = 12

-- Type scale mirrored from the Stitch references.
M.size = {
  headlineLg = 17,
  headlineMd = 15,
  titleMd = 14,
  bodyMd = 13,
  bodySm = 12,
  labelLg = 12,
  labelMd = 12,
  monoSm = 12,
}

M.weight = {
  regular = "normal",
  medium = "medium",
  semibold = "bold",
  bold = "bold",
}

local function readable(props)
  local styled = table.clone(props)
  local size = tonumber(styled.fontSize)
  if size == nil then
    size = M.size.bodyMd
  end
  styled.fontSize = math.max(MIN_FONT_SIZE, math.floor(size))
  return styled
end

function M.label(props)
  local text = if type(props) == "table" then props.text else nil
  if type(text) == "string" and string.find(text, ARABIC_UTF8) ~= nil then
    local styled = readable(props)
    if styled.fontFamily == nil then
      styled.fontFamily = PERSIAN_FONT_FAMILY
    end
    styled.fontSize = styled.fontSize + 2
    return ui.label(styled)
  end
  return ui.label(readable(props))
end

function M.multilineInputHeight(value)
  local text = if type(value) == "string" then value else ""
  local visualLines = 0
  for line in (text .. "\n"):gmatch("(.-)\n") do
    local lineLength = if utf8 then (utf8.len(line) or #line) else #line
    visualLines += math.max(1, math.ceil(lineLength / 60))
  end
  return 24 + visualLines * 20
end

return M
