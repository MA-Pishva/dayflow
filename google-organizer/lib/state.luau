--!nonstrict
-- lib/state.luau
-- Sequenced command/event IPC helper between panel.luau and service.luau.

local M = {}

local WATCHDOG_MS = 180000

function M.new(sender)
  local self = {
    sender = sender,
    seq = 0,
    pending = nil,
  }

  function self.reserve()
    local svcs = noctalia.state.get("organizer_svc_seq")
    if type(svcs) == "table" and type(svcs[sender]) == "number" and svcs[sender] >= self.seq then
      self.seq = svcs[sender]
    end
    self.seq = self.seq + 1
    return self.seq
  end

  function self.send(op, args, timeoutMs)
    if self.pending ~= nil then
      return false
    end
    local nextSeq = self.reserve()
    self.pending = {
      seq = nextSeq,
      op = op,
      since = noctalia.nowMs(),
      timeoutMs = timeoutMs,
    }
    noctalia.state.set("organizer_cmd_" .. sender, {
      seq = nextSeq,
      op = op,
      args = args or {},
    })
    return true
  end

  function self.busy()
    return self.pending ~= nil
  end

  function self.take(msg)
    if type(msg) ~= "table" or self.pending == nil then
      return nil
    end
    if msg.seq ~= self.pending.seq then
      return nil
    end
    local op = self.pending.op
    self.pending = nil
    return op
  end

  function self.watchdog()
    local timeoutMs = if self.pending ~= nil and type(self.pending.timeoutMs) == "number"
      then self.pending.timeoutMs
      else WATCHDOG_MS
    if self.pending ~= nil and (noctalia.nowMs() - (self.pending.since or 0)) > timeoutMs then
      local op = self.pending.op
      self.pending = nil
      return op
    end
    return nil
  end

  return self
end

return M
