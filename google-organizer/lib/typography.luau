--!nonstrict

local M = {}

local PERSIAN_FONT_FAMILY = "Vazirmatn"
local ARABIC_UTF8 = "[\216-\219][\128-\191]"

function M.label(props)
  local text = if type(props) == "table" then props.text else nil
  if type(text) == "string" and string.find(text, ARABIC_UTF8) ~= nil then
    local styled = table.clone(props)
    if styled.fontFamily == nil then
      styled.fontFamily = PERSIAN_FONT_FAMILY
    end
    styled.fontSize = (tonumber(styled.fontSize) or 12) + 2
    return ui.label(styled)
  end
  return ui.label(props)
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
