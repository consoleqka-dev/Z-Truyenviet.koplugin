-- Đọc thẳng Kho Drive: chia phần, lưu vị trí theo trang của cả tập, tự chuyển
-- phần và chuyển tập, dọn phần cũ, dùng chung vị trí với bản đã tải.
local root = "."
package.path = table.concat({
    root .. "/truyenviet.koplugin/?.lua",
    root .. "/truyenviet.koplugin/?/init.lua",
    package.path,
}, ";")

local disk = {}
os.remove = function(path)
    disk[path] = nil
    return true
end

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
function settings:flush() return self end

package.preload["datastorage"] = function()
    return {
        getFullDataDir = function() return "/data" end,
        getSettingsDir = function() return "/settings" end,
    }
end
package.preload["luasettings"] = function()
    return { open = function() return settings end }
end
package.preload["ffi/util"] = function()
    return { joinPath = function(left, right) return left .. "/" .. right end }
end
package.preload["libs/libkoreader-lfs"] = function()
    local lfs = {}
    -- Thư mục có mặt khi có file bên trong.
    local function mode(path)
        if disk[path] then
            return "file"
        end
        for name in pairs(disk) do
            if name:sub(1, #path + 1) == path .. "/" then
                return "directory"
            end
        end
    end
    function lfs.attributes(path, what)
        local kind = mode(path)
        if not kind then
            return nil
        end
        local attributes = { mode = kind, size = disk[path] or 0, modification = 0 }
        return what and attributes[what] or attributes
    end
    function lfs.dir(path)
        local seen, names, index = {}, {}, 0
        for name in pairs(disk) do
            local entry = name:sub(1, #path + 1) == path .. "/" and name:sub(#path + 2):match("^[^/]+")
            if entry and not seen[entry] then
                seen[entry] = true
                names[#names + 1] = entry
            end
        end
        return function()
            index = index + 1
            return names[index]
        end
    end
    function lfs.rmdir() end
    return lfs
end
package.preload["util"] = function()
    return {
        makePath = function() end,
        stringLower = string.lower,
        htmlEntitiesToUtf8 = function(value) return value end,
        trim = function(value) return (value:gsub("^%s+", ""):gsub("%s+$", "")) end,
    }
end
for _, name in ipairs({ "socket.url", "json", "truyenviet/cover_cache", "truyenviet/async_pool" }) do
    package.preload[name] = function() return {} end
end
package.preload["truyenviet/debugger"] = function() return { write = function() end } end

-- ============ Giao diện giả ============
local shown, delayed = {}, {}
package.preload["ui/uimanager"] = function()
    return {
        show = function(_, widget) shown[#shown + 1] = widget end,
        close = function(_, widget)
            for index = #shown, 1, -1 do
                if shown[index] == widget then
                    table.remove(shown, index)
                end
            end
            if widget.dismiss_callback then
                widget.dismiss_callback()
            end
        end,
        nextTick = function(_, callback) callback() end,
        scheduleIn = function(_, _, callback) delayed[#delayed + 1] = callback end,
    }
end
local function settle()
    local callbacks = delayed
    delayed = {}
    for _, callback in ipairs(callbacks) do
        callback()
    end
end
local function widgetModule(kind)
    return function()
        return { new = function(_, definition)
            definition.kind = kind
            return definition
        end }
    end
end
package.preload["ui/widget/confirmbox"] = widgetModule("confirm")
package.preload["ui/widget/infomessage"] = widgetModule("info")
package.preload["ui/event"] = function()
    return { new = function(_, name, ...) return { name = name, args = { ... } } end }
end
package.preload["truyenviet/windows"] = function() return { closeAll = function() end } end
local ReaderUI = {}
package.preload["apps/reader/readerui"] = function() return ReaderUI end

local forgotten = {}
package.preload["readhistory"] = function()
    return { removeItemByPath = function(_, path) forgotten[path] = true end }
end
local sidecars = {}
package.preload["docsettings"] = function()
    return { open = function(_, path)
        local doc = { data = sidecars[path] or {} }
        function doc:saveSetting(key, value) self.data[key] = value end
        function doc:flush() sidecars[path] = self.data end
        function doc:purge() sidecars[path] = nil end
        return doc
    end }
end

-- ============ Máy chủ giả ============
local online = true
local PAGES = { vol1 = 47, vol2 = 3 }
local requests = {}
local server_error
package.preload["truyenviet/file_downloader"] = function()
    return { download = function(url, path)
        requests[#requests + 1] = url:match(":8781(/.*)$")
        if server_error then
            return nil, server_error
        end
        disk[path] = 1
        return true
    end }
end
local real_open = io.open
io.open = function(path, ...)
    local id = path:match("/drive_stream/([^/]+)/info%.json$")
    if id then
        return { read = function() return '{"pages": ' .. PAGES[id] .. "}" end, close = function() end }
    end
    return real_open(path, ...)
end
local job
package.preload["truyenviet/background_fetch"] = function()
    local BackgroundFetch = {}
    function BackgroundFetch.isRunning(key)
        return job ~= nil and (key == nil or job.key == key)
    end
    function BackgroundFetch.run(key, task, on_done)
        if job and job.key == key then
            table.insert(job.callbacks, on_done)
            return true
        end
        local old = job
        job = { key = key, task = task, callbacks = { on_done } }
        for _, callback in ipairs(old and old.callbacks or {}) do
            callback(false, nil, "cancelled")
        end
        return true
    end
    function BackgroundFetch.cancel() job = nil end
    return BackgroundFetch
end
local function finishFetch()
    local done = assert(job, "không có việc tải nào")
    local result = done.task()
    job = nil
    for _, callback in ipairs(done.callbacks) do
        callback(true, result)
    end
end

local opened, reopened
package.preload["truyenviet/reader"] = function()
    return { openDriveBook = function(_, path, on_return)
        opened = path
        reopened = on_return
    end }
end
package.preload["truyenviet/browser"] = function()
    return { driveContext = function()
        return {
            isOnline = function() return online end,
            runOnline = function(callback) online = true callback() end,
        }
    end }
end

local DriveLibrary = require("truyenviet/drive_library")
local DriveProgress = require("truyenviet/drive_progress")
local DriveReader = require("truyenviet/drive_reader")
local DriveShelf = require("truyenviet/drive_shelf")
local DriveStream = require("truyenviet/drive_stream")
local Storage = require("truyenviet/storage")
Storage:initialize()

local tests_run = 0
local function equal(actual, expected, message)
    tests_run = tests_run + 1
    if actual ~= expected then
        error(string.format("%s: cần %s, nhận %s", message, tostring(expected), tostring(actual)), 2)
    end
end

local series = { n = "Bo Thu - Tac Gia", k = "bo thu", i = "folder1", f = {
    { "Tap 1.pdf", 1000, "vol1" },
    { "Tap 2.cbz", 2000, "vol2" },
    { "Tap 3.mobi", 3000, "vol3" },
} }
DriveLibrary.getServer = function() return "http://kho.test:8780" end
DriveLibrary.loadIndex = function() return { series = { series } } end
local url = DriveShelf.seriesUrl(series)

-- Giả lập KOReader mở file vừa được yêu cầu.
local function openInReader(path, page_count, start)
    local ready
    local ui = {
        document = { file = path, getPageCount = function() return page_count end },
        doc_settings = { data = { last_page = 1, zoom_mode = "page", stats = {} } },
        view = {},
        paging = { onGotoViewRel = function() return "lật trang" end },
        page = start or (sidecars[path] and sidecars[path].last_page) or 1,
    }
    function ui:getCurrentPage() return self.page end
    function ui:registerPostReaderReadyCallback(callback) ready = callback end
    function ui:saveSettings() end
    function ui:handleEvent(event)
        if event.name == "GotoPage" then
            self.page = event.args[1]
        end
    end
    local watcher = DriveReader.watch(ui, path)
    ReaderUI.instance = ui
    if ready then
        ready()
    end
    return ui, watcher
end
local function closeReader(watcher)
    ReaderUI.instance = nil
    watcher.onClose()
end
local function has(id, part)
    return DriveStream.findPart(id, part) ~= nil
end

-- Chia phần
for _, case in ipairs({ { 1, 1 }, { 5, 1 }, { 6, 2 }, { 25, 2 }, { 26, 3 }, { 45, 3 }, { 46, 4 } }) do
    equal(DriveStream.partOf(case[1]), case[2], "phần của trang " .. case[1])
end
local first, last = DriveStream.range(4, 47)
equal(first .. "-" .. last, "46-47", "phần cuối cắt theo số trang")
equal(DriveStream.supports({ name = "a.mobi", id = "x" }), false, "mobi không đọc thẳng")
equal(DriveStream.supports({ name = "a.PDF", id = "x" }), true, "PDF đọc thẳng")

-- Mở tập lần đầu
local returned = false
local session = DriveReader.session("http://kho.test:8780", series, function() returned = true end)
local vol1, vol2, vol3 = session.files[1], session.files[2], session.files[3]
equal(DriveReader.open(session, vol3), false, "mobi phải tải cả tập")
equal(DriveReader.open(session, vol1), true, "mở tập 1")
equal(shown[#shown].text:match("^Đang lấy trang"), "Đang lấy trang", "báo đang lấy trang")
finishFetch()
equal(#shown, 0, "đóng thông báo khi mở sách")
equal(table.concat(requests, " "), "/info/vol1 /pages/vol1/1-5", "chỉ hỏi số trang và 5 trang đầu")
local id, part_first, part_last = DriveStream.parsePath(opened)
equal(id .. part_first .. "-" .. part_last, "vol11-5", "mở phần 1")

local ui, watcher = openInReader(opened, 5)
equal(watcher.footerText(), "trang 1/47 · Tap 1", "trang theo cả tập")
equal(Storage:getHistory()[1].story.url, url, "ghi Lịch sử đọc dù chưa vào Tủ")
equal(Storage:isFavorite(DriveShelf.story(series)), false, "không tự thêm vào Tủ")
equal(job, nil, "chưa tải sẵn ngay lúc mở")
settle()
finishFetch()
equal(requests[#requests], "/pages/vol1/6-25", "tải sẵn phần 2")

ui.view.footer = { pageno = 2 }
equal(watcher.footerText(), "trang 2/47 · Tap 1", "chân trang vẽ trước khi nhận sự kiện lật trang")
ui.view.footer = nil

-- Hết phần: mở phần sau ngay, không cần mạng
online = false
ui.page = 5
watcher.onPage(5)
equal(DriveProgress.summary(url), "Tap 1, trang 5/47", "vị trí trong phần 1")
ui.doc_settings.data.contrast = 1.5
equal(watcher.onEnd(), true, "tự chuyển phần")
equal(select(2, DriveStream.parsePath(opened)), 6, "mở phần 2 đã có sẵn")
equal(sidecars[opened].last_page, 1, "mở ở trang đầu phần 2")
equal(sidecars[opened].contrast, 1.5, "giữ cách xem")
equal(sidecars[opened].stats, nil, "không mang thống kê sang phần khác")
local old = watcher
ui, watcher = openInReader(opened, 20)
old.onClose()
settle()
equal(job, nil, "không có mạng thì không tải sẵn")

-- Hết phần 2 khi mất mạng: báo, giữ vị trí
watcher.onPage(20)
equal(watcher.onEnd(), true, "không để KOReader hiện hộp hết sách")
equal(shown[#shown].kind, "confirm", "hỏi bật mạng")
equal(DriveProgress.summary(url), "Tap 1, trang 25/47", "vị trí vẫn còn")
shown[#shown].ok_callback()
shown = {}
finishFetch()
equal(select(2, DriveStream.parsePath(opened)), 26, "có mạng thì mở phần 3")
old = watcher
ui, watcher = openInReader(opened, 20)
old.onClose()
settle()
equal(has("vol1", 1), false, "dọn phần 1")
equal(has("vol1", 2), true, "giữ phần trước")
finishFetch()
equal(has("vol1", 4), true, "tải sẵn phần sau")

-- Lùi ở trang đầu phần: về cuối phần trước
ui.page = 2
equal(ui.paging:onGotoViewRel(-1), "lật trang", "giữa phần thì lật bình thường")
ui.page = 1
equal(ui.paging:onGotoViewRel(1), "lật trang", "lật tới bình thường")
equal(ui.paging:onGotoViewRel(-1), true, "lùi qua phần trước")
equal(sidecars[opened].last_page, 20, "mở ở trang cuối phần 2")
equal(select(2, DriveStream.parsePath(opened)), 6, "là phần 2")

-- Đóng sách giữa chừng rồi Đọc tiếp
watcher.onPage(3)
closeReader(watcher)
equal(DriveProgress.summary(url), "Tap 1, trang 28/47", "đóng ở trang 28")
returned = false
reopened()
equal(returned, true, "đóng sách thì về danh sách đang đứng")
equal(DriveReader.continueStory(DriveShelf.story(series), nil), true, "đọc tiếp được")
equal(sidecars[opened].last_page, 3, "nhảy đúng trang 28")

-- Bỏ chờ thì kết quả tới sau không bật sách lên
disk = {}
opened = nil
DriveReader.open(session, vol1)
require("ui/uimanager"):close(shown[#shown])
finishFetch()
equal(opened, nil, "đã bỏ chờ thì không mở")

-- Lỗi máy chủ
disk = {}
server_error = "Máy chủ trả lỗi HTTP 502"
DriveReader.open(session, vol1)
finishFetch()
equal(shown[#shown].text:find("HTTP 502", 1, true) ~= nil, true, "báo lỗi máy chủ")
equal(DriveProgress.startPage(url, vol1), 28, "lỗi không làm mất vị trí")
server_error = nil
shown = {}

-- Hết tập: đánh dấu xong, sang tập 2
DriveReader.open(session, vol1, 47)
finishFetch()
ui, watcher = openInReader(opened, 2)
equal(watcher.footerText(), "trang 47/47 · Tap 1", "trang cuối tập")
watcher.onEnd()
equal(DriveProgress.volume(url, vol1).done, true, "tập 1 đã đọc xong")
equal(DriveReader.continueFile(session).id, "vol2", "đọc tiếp là tập 2")
finishFetch()
equal((DriveStream.parsePath(opened)), "vol2", "tự mở tập 2")
old = watcher
ui, watcher = openInReader(opened, 3)
old.onClose()
equal(DriveProgress.volume(url, vol1).done, true, "tập 1 vẫn xong sau khi chuyển")
equal(DriveProgress.summary(url), "Tap 2, trang 1/3", "tập đang đọc là tập 2")
watcher.onPage(3)
watcher.onEnd()
equal(shown[#shown].text:find("không đọc thẳng được", 1, true) ~= nil, true, "tập sau là mobi thì báo")
closeReader(watcher)
shown = {}

-- Dùng chung vị trí với bản đã tải
local path = DriveLibrary.localPath(series.n, vol1)
disk[path] = 1000
DriveProgress.setPage(url, vol1, 30, 47)
DriveReader.open(session, vol1)
equal(opened, path, "có bản đã tải thì mở bản đó")
ui, watcher = openInReader(path, 47, 1)
equal(ui.page, 30, "bản đã tải mở đúng trang đọc thẳng")
watcher.onPage(33)
closeReader(watcher)
disk[path] = nil
equal(DriveProgress.startPage(url, vol1), 33, "xóa bản tải vẫn nhớ trang")

-- File trên Drive bị thay
local replaced = { id = "vol1", name = "Tap 1.pdf", label = "Tap 1.pdf", size = 999 }
disk[DriveStream.baseDir() .. "/vol1/Tap 1 (trang 26-45).cbz"] = 1
equal(DriveProgress.volume(url, replaced, true).pages, nil, "số trang cũ bị bỏ")
equal(has("vol1", 3), false, "phần của file cũ bị xóa")

-- Tủ truyện và Lịch sử
local story = DriveShelf.story(series)
equal(DriveProgress.wasAsked(url), false, "chưa hỏi")
Storage:addFavorite(story, true)
Storage:removeFavorite(story)
equal(DriveProgress.wasAsked(url), true, "đã bỏ khỏi Tủ thì không hỏi lại")
equal(DriveProgress.summary(url) ~= nil, true, "bỏ khỏi Tủ vẫn giữ vị trí")
Storage:addFavorite(story, true)
Storage:removeHistory(story)
equal(DriveProgress.summary(url), nil, "xóa Lịch sử là xóa vị trí")
equal(DriveProgress.wasAsked(url), false, "xóa Lịch sử thì hỏi lại")
equal(Storage:isFavorite(story), true, "bộ vẫn ở trong Tủ")

print(tests_run .. " kiểm tra đọc thẳng Kho Drive: đạt")
