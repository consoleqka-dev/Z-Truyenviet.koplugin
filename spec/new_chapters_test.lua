local root = "."
package.path = table.concat({
    root .. "/truyenviet.koplugin/?.lua",
    root .. "/truyenviet.koplugin/?/init.lua",
    package.path,
}, ";")

local settings = { data = {} }

function settings:readSetting(key, default)
    if self.data[key] == nil then
        self.data[key] = default
    end
    return self.data[key]
end

function settings:saveSetting(key, value)
    self.data[key] = value
    return self
end

function settings:flush()
    return self
end

package.preload["datastorage"] = function()
    return {
        getFullDataDir = function() return "data" end,
        getSettingsDir = function() return "settings" end,
    }
end
package.preload["luasettings"] = function()
    return { open = function() return settings end }
end
package.preload["ffi/util"] = function()
    return { joinPath = function(left, right) return left .. "/" .. right end }
end
package.preload["libs/libkoreader-lfs"] = function()
    return { attributes = function() return nil end }
end
package.preload["util"] = function()
    return { makePath = function() end }
end
package.preload["truyenviet/helpers"] = function()
    return {
        urlLeaf = function(_, fallback) return fallback end,
        safeName = function(_, fallback) return fallback end,
    }
end

local logs = {}
package.preload["truyenviet/debugger"] = function()
    return {
        write = function(message) table.insert(logs, message) end,
        verbose = function(message) table.insert(logs, message) end,
    }
end

-- UIManager giả: giữ các việc đã hẹn để test tự chạy.
local timers, shown = {}, {}
package.preload["ui/uimanager"] = function()
    return {
        scheduleIn = function(_, delay, callback)
            table.insert(timers, { delay = delay, callback = callback })
        end,
        unschedule = function(_, callback)
            for index = #timers, 1, -1 do
                if timers[index].callback == callback then
                    table.remove(timers, index)
                end
            end
        end,
        show = function(_, widget) table.insert(shown, widget) end,
    }
end
package.preload["ui/widget/notification"] = function()
    return { new = function(_, widget) return widget end }
end

local network = { wifi = true, online = true }
package.preload["ui/network/manager"] = function()
    return {
        isWifiOn = function() return network.wifi end,
        isOnline = function() return network.online end,
    }
end

-- BackgroundFetch giả: chạy task ngay trong tiến trình test, giữ on_done lại.
local fetch = { available = true, active = nil, jobs = {} }
package.preload["truyenviet/background_fetch"] = function()
    return {
        isAvailable = function() return fetch.available end,
        isRunning = function() return fetch.active ~= nil end,
        cancel = function() fetch.active = nil end,
        run = function(key, task, on_done, opts)
            local job = { key = key, task = task, on_done = on_done, opts = opts }
            table.insert(fetch.jobs, job)
            return true
        end,
    }
end

local meta_by_url = {}
local enrich_calls = {}
package.preload["truyenviet/search_service"] = function()
    return {
        enrichMeta = function(_, stories, opts)
            table.insert(enrich_calls, opts)
            for _, story in ipairs(stories) do
                local meta = meta_by_url[story.url]
                if meta then
                    for key, value in pairs(meta) do
                        story[key] = value
                    end
                    opts.on_success(story)
                end
            end
            return stories
        end,
    }
end

local with_meta = { fetchSearchMeta = function() end }
local registry = {
    get = function(_, source_id)
        if source_id == "truyenqq" or source_id == "mangadex" then
            return with_meta
        end
        if source_id == "nometa" then
            return {}
        end
        return nil
    end,
}
package.preload["truyenviet/source_registry"] = function()
    return registry
end

local Storage = require("truyenviet/storage")
local Checker = require("truyenviet/new_chapter_checker")

local tests_run = 0
local function assertEqual(expected, actual, message)
    tests_run = tests_run + 1
    if expected ~= actual then
        error(string.format("%s: expected %s, got %s", message, tostring(expected), tostring(actual)), 2)
    end
end

local function favorite(url)
    return Storage:getFavorites()["truyenqq|" .. url]
end

-- Đếm chương mới.
assertEqual(0, Storage.newChapterCount({ latest_chapter = 10 }), "No seen value means nothing new")
assertEqual(3, Storage.newChapterCount({ latest_chapter = 13, seen_latest = 10 }), "Counts by latest chapter")
assertEqual(1, Storage.newChapterCount({ latest_chapter = 10.5, seen_latest = 10 }), "Extra chapter counts as one")
assertEqual(0, Storage.newChapterCount({ latest_chapter = 9, seen_latest = 10 }), "Lower latest is not new")
assertEqual(2, Storage.newChapterCount({ chapter_count = 52, seen_count = 50 }), "Falls back to chapter count")
assertEqual(0, Storage.newChapterCount(nil), "Handles missing story")

-- Thêm mới: coi như đã thấy hết.
assertEqual(true, Storage:addFavorite({
    source_id = "truyenqq", title = "A", url = "a", latest_chapter = 20, chapter_count = 20,
}), "Adds favorite")
assertEqual(20, favorite("a").seen_latest, "New favorite marks latest as seen")
assertEqual(20, favorite("a").seen_count, "New favorite marks count as seen")

-- Cập nhật số chương từ nơi khác không làm mất mốc đã thấy.
assertEqual(true, Storage:updateFavorite({
    source_id = "truyenqq", title = "A", url = "a", latest_chapter = 22, seen_latest = 999,
}), "Updates favorite")
assertEqual(20, favorite("a").seen_latest, "Seen value ignores the incoming story")
assertEqual(2, Storage.newChapterCount(favorite("a")), "Raised latest is new")
assertEqual(1, Storage:countFavoritesWithNewChapters(), "Counts favorites with new chapters")

-- Mở mục lục: hết mới, cả trên đối tượng đang hiển thị.
local shown_story = { source_id = "truyenqq", title = "A", url = "a", new_chapters = 2 }
assertEqual(true, Storage:markFavoriteSeen(shown_story), "Marks seen")
assertEqual(0, shown_story.new_chapters, "Clears badge on the shown story")
assertEqual(22, favorite("a").seen_latest, "Seen catches up with latest")
assertEqual(0, Storage:countFavoritesWithNewChapters(), "Nothing new after opening")
assertEqual(true, Storage:markFavoriteSeen({ source_id = "truyenqq", title = "X", url = "x" }),
    "Marking a non-favorite is a no-op")
assertEqual(nil, favorite("x"), "Non-favorite is not added")

-- Bản ghi từ phiên bản cũ (chưa có mốc): lần cập nhật đầu lấy số cũ làm mốc.
settings.data.favorites["truyenqq|old"] = {
    source_id = "truyenqq", title = "Old", url = "old", latest_chapter = 40,
}
Storage:mergeFavorites({ { source_id = "truyenqq", title = "Old", url = "old", latest_chapter = 41 } })
assertEqual(40, favorite("old").seen_latest, "Legacy record uses previous latest as baseline")
assertEqual(1, Storage.newChapterCount(favorite("old")), "Legacy record shows the new chapter")

-- Nguồn đánh số lại (số chương giảm): mốc hạ theo.
Storage:mergeFavorites({ { source_id = "truyenqq", title = "Old", url = "old", latest_chapter = 5 } })
assertEqual(5, favorite("old").seen_latest, "Seen value follows a lower latest")
Storage:markFavoriteSeen({ source_id = "truyenqq", title = "Old", url = "old" })

-- Chọn truyện cần kiểm tra.
local candidates = Checker.candidates({
    { source_id = "truyenqq", url = "new", meta_time = 300 },
    { source_id = "truyenqq", url = "done", completed = true },
    { source_id = "nometa", url = "nometa" },
    { source_id = "local", url = "/sdcard/book" },
    { source_id = "mangadex", url = "older", meta_time = 100 },
    { source_id = "truyenqq", url = "never" },
}, registry, 2)
assertEqual(2, #candidates, "Limits candidates")
assertEqual("never", candidates[1].url, "Never-checked story first")
assertEqual("older", candidates[2].url, "Then the oldest check")

-- Lấy số chương trong tiến trình con: bỏ qua cache, chỉ trả trường cần.
meta_by_url = { a = { latest_chapter = 25, title = "changed" } }
local fetched = Checker.fetch({ favorite("a") }, registry, 30)
assertEqual(true, enrich_calls[1].force, "Fetch forces a fresh lookup")
assertEqual(30, enrich_calls[1].deadline, "Fetch passes the deadline")
assertEqual(1, #fetched, "Returns fetched story")
assertEqual(25, fetched[1].latest_chapter, "Returns latest chapter")
assertEqual(nil, fetched[1].title, "Returns only meta fields")
assertEqual(22, favorite("a").latest_chapter, "Fetch does not touch saved favorites")

-- Áp kết quả: chỉ báo truyện vừa có thêm chương mới.
Storage:addFavorite({ source_id = "truyenqq", title = "B", url = "b", latest_chapter = 7 })
local fresh = Checker.apply({
    { source_id = "truyenqq", url = "a", latest_chapter = 25 },
    { source_id = "truyenqq", url = "b", latest_chapter = 6 },
    { source_id = "truyenqq", url = "gone", latest_chapter = 3 },
}, 1000)
assertEqual(1, #fresh, "Reports only stories with new chapters")
assertEqual("A", fresh[1].title, "Reports story title")
assertEqual(3, fresh[1].count, "Reports new chapter count")
assertEqual(1000, favorite("a").meta_time, "Stores check time")
assertEqual(7, favorite("b").latest_chapter, "Latest chapter never decreases")
assertEqual(1000, favorite("b").meta_time, "Checked story without news still gets check time")
assertEqual(nil, favorite("gone"), "Removed story is not re-added")
fresh = Checker.apply({ { source_id = "truyenqq", url = "a", latest_chapter = 25 } }, 1001)
assertEqual(0, #fresh, "Same news is not reported twice")

assertEqual("Tủ truyện có chương mới\n+3 chương · A",
    table.concat(Checker.messages({ { title = "A", count = 3 } }), "\n"), "Lines for one story")
assertEqual("Tủ truyện có chương mới\n+1 chương · A\n+2 chương · B\n+3 chương · C\n+4 chương · D\nvà 2 truyện khác",
    table.concat(Checker.messages({
        { title = "A", count = 1 }, { title = "B", count = 2 }, { title = "C", count = 3 },
        { title = "D", count = 4 }, { title = "E", count = 5 }, { title = "F", count = 6 },
    }), "\n"), "Lists a few stories, one per line")

-- Lịch kiểm tra.
local function runTimers()
    local pending = timers
    timers = {}
    for _, timer in ipairs(pending) do
        timer.callback()
    end
end

timers = {}
Checker.schedule(5)
assertEqual(1, #timers, "Schedules a check")
Checker.schedule(5)
assertEqual(1, #timers, "Rescheduling replaces the old timer")

settings.data.new_chapter_check_time = os.time() - 60
runTimers()
assertEqual(0, #fetch.jobs, "Does not check before the interval")
assertEqual(1, #timers, "Waits for the rest of the interval")
assertEqual(true, timers[1].delay > Checker.interval - 120, "Waits about one interval")

settings.data.new_chapter_check_time = 0
network.online = false
timers = {}
Checker.tick()
assertEqual(0, #fetch.jobs, "Does not check offline")
assertEqual(Checker.retry_delay, timers[1].delay, "Retries later when offline")

network.online = true
fetch.active = {}
timers = {}
Checker.tick()
assertEqual(0, #fetch.jobs, "Does not cancel a running background fetch")
fetch.active = nil

timers = {}
meta_by_url = { b = { latest_chapter = 9 } }
Checker.tick()
assertEqual(1, #fetch.jobs, "Starts a background check")
local job = fetch.jobs[1]
assertEqual(Checker.key, job.key, "Uses its own background key")
assertEqual(true, Checker.isRunning(), "Marks itself running")
Checker.tick()
assertEqual(1, #fetch.jobs, "Does not start twice")
-- Trang chủ đang mở vẽ lại số "N mới"; cửa sổ đã đóng thì không.
local Windows = require("truyenviet/windows")
local home, closed_home = { updates = 0 }, { updates = 0 }
for _, widget in ipairs({ home, closed_home }) do
    widget.updateItems = function(self) self.updates = self.updates + 1 end
    Windows.track(widget)
    Windows.setLive(widget)
end
Windows.untrack(closed_home)
job.on_done(true, job.task(), nil)
assertEqual(false, Checker.isRunning(), "Clears running state")
assertEqual(1, home.updates, "Refreshes the open home menu")
assertEqual(0, closed_home.updates, "Leaves closed windows alone")
assertEqual(2, #shown, "Shows one notification per line")
assertEqual("Tủ truyện có chương mới", shown[1].text, "Notification heading")
assertEqual("+2 chương · B", shown[2].text, "Notification story line")
assertEqual(Checker.interval, timers[#timers].delay, "Schedules the next periodic check")
assertEqual(true, Storage:getNewChapterCheckTime() > 0, "Stores last check time")

settings.data.new_chapter_check_time = 0
timers = {}
Checker.tick()
job = fetch.jobs[2]
job.on_done(false, nil, "cancelled")
assertEqual(2, #shown, "No notification when cancelled")
assertEqual(Checker.retry_delay, timers[#timers].delay, "Retries after cancellation")
assertEqual(0, Storage:getNewChapterCheckTime(), "Cancelled check does not count")

Storage:setNewChapterCheckEnabled(false)
timers = {}
Checker.schedule()
assertEqual(0, #timers, "Disabled check schedules nothing")
Storage:setNewChapterCheckEnabled(true)
fetch.available = false
Checker.schedule()
assertEqual(0, #timers, "No background process support schedules nothing")

print(string.format("New chapter tests passed: %d assertions", tests_run))
