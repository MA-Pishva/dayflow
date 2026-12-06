--!nonstrict
-- lib/dates.luau
-- Local calendar date math, weekday alignment, and Month/Week/Day range helpers.

local M = {}

local MONTHS = {
  "January", "February", "March", "April", "May", "June",
  "July", "August", "September", "October", "November", "December",
}

local SHORT_MONTHS = {
  "Jan", "Feb", "Mar", "Apr", "May", "Jun",
  "Jul", "Aug", "Sep", "Oct", "Nov", "Dec",
}

local SHORT_WEEKDAYS = { "Mon", "Tue", "Wed", "Thu", "Fri", "Sat", "Sun" }

function M.today()
  return os.date("%Y-%m-%d")
end

function M.parseDate(dateStr)
  if type(dateStr) ~= "string" then
    return nil
  end
  local y, m, d = dateStr:match("^(%d%d%d%d)%-(%d%d)%-(%d%d)$")
  if not y then
    return nil
  end
  return tonumber(y), tonumber(m), tonumber(d)
end

function M.formatYMD(year, month, day)
  return string.format("%04d-%02d-%02d", year, month, day)
end

function M.addDays(dateStr, deltaDays)
  local y, m, d = M.parseDate(dateStr)
  if not y then
    return M.today()
  end
  local ts = os.time({ year = y, month = m, day = d + deltaDays, hour = 12 })
  return os.date("%Y-%m-%d", ts)
end

function M.shiftMonth(dateStr, deltaMonths)
  local y, m, d = M.parseDate(dateStr)
  if not y then
    return M.today()
  end
  local total = (y * 12 + (m - 1)) + deltaMonths
  local nextY = math.floor(total / 12)
  local nextM = (total % 12) + 1
  local maxDay = M.daysInMonth(nextY, nextM)
  local clampedD = math.min(d, maxDay)
  return M.formatYMD(nextY, nextM, clampedD)
end

function M.daysInMonth(year, month)
  local ts = os.time({ year = year, month = month + 1, day = 0, hour = 12 })
  return os.date("*t", ts).day
end

-- Returns 0 for Monday .. 6 for Sunday.
function M.weekdayMon0(year, month, day)
  local ts = os.time({ year = year, month = month, day = day, hour = 12 })
  local wday = os.date("*t", ts).wday -- 1 = Sunday .. 7 = Saturday
  return (wday + 5) % 7
end

function M.monthTitle(dateStr)
  local y, m = M.parseDate(dateStr)
  if not y then
    return dateStr or ""
  end
  return string.format("%s %04d", MONTHS[m] or "", y)
end

function M.prettyDate(dateStr)
  local y, m, d = M.parseDate(dateStr)
  if not y then
    return dateStr or ""
  end
  local wIdx = M.weekdayMon0(y, m, d) + 1
  return string.format("%s, %d %s %04d", SHORT_WEEKDAYS[wIdx] or "", d, SHORT_MONTHS[m] or "", y)
end

function M.shortDayLabel(dateStr)
  local y, m, d = M.parseDate(dateStr)
  if not y then
    return dateStr or ""
  end
  local wIdx = M.weekdayMon0(y, m, d) + 1
  return string.format("%s %d %s", SHORT_WEEKDAYS[wIdx] or "", d, SHORT_MONTHS[m] or "")
end

function M.weekdayHeaders()
  return SHORT_WEEKDAYS
end

-- Returns list of 7 YYYY-MM-DD strings (Monday .. Sunday) containing dateStr.
function M.weekDates(dateStr)
  local y, m, d = M.parseDate(dateStr)
  if not y then
    dateStr = M.today()
    y, m, d = M.parseDate(dateStr)
  end
  local offset = M.weekdayMon0(y, m, d)
  local monday = M.addDays(dateStr, -offset)
  local out = {}
  for i = 0, 6 do
    table.insert(out, M.addDays(monday, i))
  end
  return out
end

-- Returns 6 rows x 7 cells for a full Monday-first monthly calendar grid.
function M.monthGrid(dateStr)
  local y, m = M.parseDate(dateStr)
  if not y then
    y, m = M.parseDate(M.today())
  end
  local firstDow = M.weekdayMon0(y, m, 1)
  local firstDate = M.formatYMD(y, m, 1)
  local gridStart = M.addDays(firstDate, -firstDow)
  local rows = {}
  local cursor = 0
  for _ = 1, 6 do
    local row = {}
    for _ = 1, 7 do
      local cellDate = M.addDays(gridStart, cursor)
      local cy, cm, cd = M.parseDate(cellDate)
      table.insert(row, {
        date = cellDate,
        day = cd,
        inMonth = (cy == y and cm == m),
      })
      cursor += 1
    end
    table.insert(rows, row)
  end
  return rows
end

-- True if event spans targetDate (inclusive).
function M.eventOccursOn(ev, targetDate)
  if type(ev) ~= "table" or type(ev.start_date) ~= "string" then
    return false
  end
  local endDate = if type(ev.inclusive_end_date) == "string" and ev.inclusive_end_date ~= "" then ev.inclusive_end_date else ev.start_date
  return targetDate >= ev.start_date and targetDate <= endDate
end

return M
