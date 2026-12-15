-- Run from the repository root with Lua 5.3 or newer.
if hs and hs.reload then error("Run this test in standalone Lua, outside Hammerspoon") end

local hotkey, stream, recording, completeRecording, scroll, completeStop
local now, scrolls, updates, stops = 0, 0, 0, 0
local canvas = {bars = {}}
for _, method in ipairs({"behavior", "level", "clickActivating", "canvasMouseEvents", "show", "delete"}) do
  canvas[method] = function(self) return self end
end
function canvas:replaceElements(elements)
  self.bars = {}
  for i = 2, #elements do self.bars[i - 1] = elements[i].frame.h end
end
function canvas:elementAttribute(index, key, frame)
  assert(key == "frame")
  self.bars[index - 1] = frame.h
  if index == 25 then updates = updates + 1 end
end

hs = {
  eventtap = {
    event = {rawFlagMasks = {deviceRightCommand = 1}, types = {flagsChanged = 1}},
    new = function(_, callback)
      hotkey = callback
      return {start = function() end}
    end,
  },
  screen = {primaryScreen = function()
    return {fullFrame = function() return {x = 0, y = 0, w = 800, h = 600} end}
  end},
  canvas = {new = function() return canvas end},
  menubar = {new = function() end},
  task = {new = function(_, done, receive, args)
    if args then
      assert(args[2] == "record" and args[3] == "--stream")
      stream, completeRecording = receive, done
      recording = {start = function() return true end}
      return recording
    end
    assert(receive[2] == "stop")
    return {start = function()
      stops = stops + 1
      completeStop = done
      return true
    end}
  end},
  timer = {absoluteTime = function() return now end, doEvery = function(interval, callback)
    assert(interval == 1 / 14)
    scroll = function()
      scrolls = scrolls + 1
      callback()
    end
    return {stop = function() scroll = nil end}
  end, doAfter = function() return {stop = function() end} end},
}

dofile("dictate/hammerspoon-dictate.lua")

local function press(flags)
  hotkey({getKeyCode = function() return 54 end, rawFlags = function() return flags end})
end

local prefix = "lavfi.astats.Overall.RMS_level="
local function samples(level, count)
  for _ = 1, count do
    now = now + 20e6
    assert(stream(recording, prefix .. level .. "\n"))
  end
  return canvas.bars[24]
end

press(1)
assert(canvas.bars[24] == 2 and not scroll)
assert(stream(recording, "CAPTURE_"))
assert(not scroll, "a split startup line must wait")
assert(stream(recording, "OPEN\n") and scroll)
assert(samples(-45, 20) == 2, "room noise should stay flat")
assert(samples(-120, 1) == 2 and samples(-45, 1) == 2, "digital silence should preserve the floor")
assert(samples(-39, 1) == 2, "levels within 6 dB of the floor should stay flat")
local quiet = samples(-29, 6)
assert(quiet > 2 and quiet < 10, "quiet speech should lift the bars slightly")
assert(samples(-15, 1) == 26, "a peak should reach full height on the first reading")
assert(canvas.bars[23] == 2 and scrolls == 0, "samples must not move the history")
scroll()
assert(canvas.bars[23] == 26 and canvas.bars[24] == 26 and scrolls == 1)
assert(samples(-45, 1) == 21, "release should retain most of the height over 20 ms")
assert(canvas.bars[23] == 26 and scrolls == 1, "only the newest bar should change between scrolls")
assert(samples(-45, 4) == 10, "release should drop to one-third height after 100 ms")
assert(samples(-45, 15) == 2, "the bars should settle back to rest")
assert(samples(-55, 1) == 2 and samples(-49, 1) == 2, "the gate should follow a quieter floor")
assert(samples(-40, 1) > 2, "the floor should not jump upward with the signal")
assert(samples(-40, 600) == 2, "the floor should adapt to sustained louder room noise")
assert(samples(-15, 6) == 26)

local printed = {}
local originalPrint = print
print = function(message) printed[#printed + 1] = message end
for _ = 1, 2 do
  now = now + 20e6
  assert(stream(recording, ("%s-15 %.0f\n"):format(prefix, now - 1e6)))
end
press(0)
print = originalPrint
assert(not scroll and stops == 1)
assert(#printed == 3 and printed[1]:find("write%-to%-stream mean 1%.000"))
assert(printed[2]:find("stream gap mean 20%.000") and printed[3]:find("canvas submission"))
local oldStream, oldRecording = stream, recording
completeRecording(0)
completeStop(0, "")
press(1)
assert(not oldStream(oldRecording, "CAPTURE_OPEN\n"))
assert(stream(recording, "CAPTURE_OPEN\n"))
assert(canvas.bars[24] == 2 and samples(-45, 1) == 2, "each recording should start at rest")

local previousUpdates = updates
assert(stream(recording, prefix .. "-1"))
assert(updates == previousUpdates, "an incomplete level line must wait")
assert(stream(recording, "5\n" .. prefix .. "-29\n" .. prefix .. "-15\n"))
assert(updates == previousUpdates + 3 and canvas.bars[24] == 26, "each complete level updates the newest bar")
completeRecording(1)
assert(not scroll and stops == 1, "recorder failure should end the overlay")

press(1)
press(0)
assert(stops == 1, "early release should wait for the capture directory")
assert(stream(recording, "CAPTURE_OPEN\n"))
assert(stops == 2 and not scroll, "early release should stop without restarting the waveform")
completeRecording(0)
completeStop(0, "")

press(1)
assert(stream(recording, "CAPTURE_OPEN\n") and scroll)
assert(stream(recording, "CAPTURE_TIMEOUT\n"))
assert(not scroll and stops == 2, "a readiness timeout should close the overlay while held")
completeRecording(0)
press(0)
press(1)
assert(stream(recording, "CAPTURE_OPEN\n") and scroll, "the next press should start a recording")
completeRecording(1)

print("waveform checks passed (14 Hz scroll, immediate attack, 90 ms release)")
