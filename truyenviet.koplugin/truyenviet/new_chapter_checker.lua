local BackgroundFetch = require("truyenviet/background_fetch")
local Debug = require("truyenviet/debugger")
local Storage = require("truyenviet/storage")
local UIManager = require("ui/uimanager")
local Windows = require("truyenviet/windows")

-- Kiểm tra ngầm chương mới cho Tủ truyện khi KOReader đang chạy: lúc khởi
-- động, lúc máy thức dậy, khi có mạng và định kỳ. Việc mạng chạy trong tiến
-- trình con (BackgroundFetch) nên không chặn giao diện; nhường mọi việc
-- người dùng tự mở (mở mục lục sẽ hủy lượt kiểm tra đang chạy).
local NewChapterChecker = {
    key = "new-chapters",
    interval = 3 * 3600, -- giữa hai lần kiểm tra xong
    retry_delay = 30 * 60, -- mất mạng, đang tải nền hay bị hủy
    start_delay = 20, -- sau khi khởi động, thức dậy, có mạng
    limit = 30, -- số truyện mỗi lượt, lâu chưa kiểm tra nhất trước
    deadline = 40,
    shown_titles = 4,
}

local scheduled
local running = false

local function storyKey(story)
    return tostring(story.source_id) .. "|" .. tostring(story.url)
end

local function copyTable(value)
    local result = {}
    for key, item in pairs(value) do
        result[key] = item
    end
    return result
end

local function loadRegistry()
    return require("truyenviet/source_registry")
end

local function isOnline()
    local ok, NetworkMgr = pcall(require, "ui/network/manager")
    if not ok or type(NetworkMgr) ~= "table" then
        return false
    end
    for _, name in ipairs({ "isWifiOn", "isWIFIOn" }) do
        if type(NetworkMgr[name]) == "function" then
            local called, on = pcall(NetworkMgr[name], NetworkMgr)
            if called and not on then
                return false
            end
            break
        end
    end
    if type(NetworkMgr.isOnline) == "function" then
        local called, online = pcall(NetworkMgr.isOnline, NetworkMgr)
        return called and online == true
    end
    return true
end

-- Lý do chưa kiểm tra được lúc này, hoặc nil.
local function busyReason()
    if not isOnline() then
        return "không có mạng"
    end
    if BackgroundFetch.isRunning() then
        return "đang làm mới mục lục"
    end
    local DownloadJob = package.loaded["truyenviet/download_job"]
    if DownloadJob and DownloadJob.isRunning() then
        return "đang tải nền"
    end
    return nil
end

-- Truyện cần kiểm tra: nguồn lấy được số chương, chưa hoàn thành; truyện lâu
-- chưa cập nhật số chương nhất xếp trước.
function NewChapterChecker.candidates(favorites, registry, limit)
    local list = {}
    for _, story in ipairs(favorites or {}) do
        local source = registry:get(story.source_id)
        if source and type(source.fetchSearchMeta) == "function" and not story.completed then
            table.insert(list, story)
        end
    end
    table.sort(list, function(left, right)
        local left_time, right_time = tonumber(left.meta_time) or 0, tonumber(right.meta_time) or 0
        if left_time ~= right_time then
            return left_time < right_time
        end
        return storyKey(left) < storyKey(right)
    end)
    for index = #list, (limit or NewChapterChecker.limit) + 1, -1 do
        list[index] = nil
    end
    return list
end

-- Chạy trong tiến trình con: lấy lại số chương, trả về dữ liệu thuần.
function NewChapterChecker.fetch(stories, registry, deadline)
    local SearchService = require("truyenviet/search_service")
    local copies = {}
    for _, story in ipairs(stories) do
        table.insert(copies, copyTable(story))
    end
    local results = {}
    SearchService:enrichMeta(copies, {
        registry = registry,
        force = true,
        limit = #copies,
        deadline = deadline,
        on_success = function(story)
            table.insert(results, {
                source_id = story.source_id,
                url = story.url,
                latest_chapter = story.latest_chapter,
                chapter_count = story.chapter_count,
                completed = story.completed,
            })
        end,
    })
    return results
end

-- Ghi kết quả vào Tủ truyện (đọc lại bản đang lưu, vì người dùng có thể đã
-- mở hay xóa truyện trong lúc chờ). "Chương N" chỉ tăng, như mục lục.
-- Trả về các truyện vừa có thêm chương mới: { title, count }.
function NewChapterChecker.apply(results, now)
    local favorites = Storage:getFavorites()
    local records, before = {}, {}
    for _, result in ipairs(results or {}) do
        local key = storyKey(result)
        local stored = favorites[key]
        if type(stored) == "table" then
            local record = copyTable(stored)
            before[key] = Storage.newChapterCount(stored)
            local latest, stored_latest = tonumber(result.latest_chapter), tonumber(stored.latest_chapter)
            if latest and not (stored_latest and stored_latest > latest) then
                record.latest_chapter = result.latest_chapter
            end
            if result.chapter_count ~= nil then
                record.chapter_count = result.chapter_count
            end
            if result.completed ~= nil then
                record.completed = result.completed
            end
            record.meta_time = now or os.time()
            table.insert(records, record)
        end
    end
    if #records == 0 then
        return {}
    end
    local ok, err = Storage:mergeFavorites(records)
    if not ok then
        Debug.write("[Chương mới] Không lưu được Tủ truyện: " .. tostring(err))
        return {}
    end
    local saved = Storage:getFavorites()
    local fresh = {}
    for _, record in ipairs(records) do
        local key = storyKey(record)
        local count = Storage.newChapterCount(saved[key])
        if count > (before[key] or 0) then
            table.insert(fresh, { title = tostring(record.title), count = count })
        end
    end
    return fresh
end

-- Mỗi truyện một dòng: Notification của KOReader chỉ hiện một dòng và cắt
-- phần thừa, nên số chương đứng trước tên truyện.
function NewChapterChecker.messages(fresh)
    local lines = { "Tủ truyện có chương mới" }
    for index, item in ipairs(fresh) do
        if index > NewChapterChecker.shown_titles then
            table.insert(lines, string.format("và %d truyện khác", #fresh - index + 1))
            break
        end
        table.insert(lines, string.format("+%d chương · %s", item.count, item.title))
    end
    return lines
end

-- Các Notification tự xếp chồng từ trên xuống, và không chặn thao tác đọc.
local function notify(fresh)
    local Notification = require("ui/widget/notification")
    for _, line in ipairs(NewChapterChecker.messages(fresh)) do
        UIManager:show(Notification:new{ text = line, timeout = 8 })
    end
end

function NewChapterChecker.cancelSchedule()
    if scheduled then
        UIManager:unschedule(scheduled)
        scheduled = nil
    end
end

-- Hẹn lần kiểm tra sau `delay` giây (thay lịch hẹn cũ).
function NewChapterChecker.schedule(delay)
    NewChapterChecker.cancelSchedule()
    if not Storage:isNewChapterCheckEnabled() or not BackgroundFetch.isAvailable() then
        return
    end
    local job
    job = function()
        if scheduled == job then
            scheduled = nil
        end
        NewChapterChecker.tick()
    end
    scheduled = job
    UIManager:scheduleIn(math.max(1, tonumber(delay) or NewChapterChecker.start_delay), job)
end

function NewChapterChecker.isRunning()
    return running
end

function NewChapterChecker.tick(now)
    now = now or os.time()
    if running or not Storage:isNewChapterCheckEnabled() or not BackgroundFetch.isAvailable() then
        return
    end
    local wait = Storage:getNewChapterCheckTime() + NewChapterChecker.interval - now
    if wait > 0 then
        NewChapterChecker.schedule(wait)
        return
    end
    local reason = busyReason()
    if reason then
        Debug.verbose("[Chương mới] Hoãn kiểm tra: " .. reason)
        NewChapterChecker.schedule(NewChapterChecker.retry_delay)
        return
    end

    local registry = loadRegistry()
    local stories = NewChapterChecker.candidates(Storage:listFavorites(), registry, NewChapterChecker.limit)
    if #stories == 0 then
        Storage:setNewChapterCheckTime(now)
        NewChapterChecker.schedule(NewChapterChecker.interval)
        return
    end

    running = true
    local deadline = NewChapterChecker.deadline
    local started = BackgroundFetch.run(NewChapterChecker.key, function()
        return NewChapterChecker.fetch(stories, registry, deadline)
    end, function(ok, results, err)
        running = false
        if not ok or type(results) ~= "table" then
            Debug.write("[Chương mới] Chưa kiểm tra xong: " .. tostring(err or "kết quả sai"))
            NewChapterChecker.schedule(NewChapterChecker.retry_delay)
            return
        end
        local finished = os.time()
        Storage:setNewChapterCheckTime(finished)
        local fresh = NewChapterChecker.apply(results, finished)
        Debug.write(string.format("[Chương mới] Kiểm tra %d truyện, lấy được %d, có chương mới %d",
            #stories, #results, #fresh))
        if #fresh > 0 then
            Windows.refreshLive()
            notify(fresh)
        end
        NewChapterChecker.schedule(NewChapterChecker.interval)
    end, { timeout = deadline + 20 })
    if not started then
        running = false
        NewChapterChecker.schedule(NewChapterChecker.retry_delay)
    end
end

return NewChapterChecker
