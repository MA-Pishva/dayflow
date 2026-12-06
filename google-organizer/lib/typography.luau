--!nonstrict

local M = {}

local PERSIAN_FONT_FAMILY = "B Nazanin"
local ARABIC_UTF8 = "[\216-\219][\128-\191]"

function M.label(props)
  local text = if type(props) == "table" then props.text else nil
  if type(text) == "string" and string.find(text, ARABIC_UTF8) ~= nil then
    local styled = table.clone(props)
    if styled.fontFamily == nil then
      styled.fontFamily = PERSIAN_FONT_FAMILY
    end
    return ui.label(styled)
  end
  return ui.label(props)
end

return M
