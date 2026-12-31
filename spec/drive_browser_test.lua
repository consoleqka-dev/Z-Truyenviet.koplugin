-- Nút tải trên màn bộ truyện của Kho Drive (từng tập và cả bộ): chạy bằng
-- `luajit spec/drive_browser_test.lua`.
package.path = "./truyenviet.koplugin/?.lua;" .. package.path

local tests_run = 0
local function check(condition, message)
    tests_run = tests_run + 1
    assert(condition, message)
end

local function stub(name, value)
    package.preload[name] = function()
        return value
    end
end

local MB = 1024 * 1024
local shown = {}
local function widget(kind)
    return {
        new = function(_, o)
            o.kind = kind
            return o
        end,
    }
end

stub("ui/widget/buttondialog", widget("buttons"))
stub("ui/widget/confirmbox", widget("confirm"))
stub("ui/widget/infomessage", widget("info"))
stub("ui/widget/inputdialog", widget("input"))
stub("ui/widget/notification", widget("note"))
stub("ui/network/manager", { runWhenOnline = function(_, callback) callback() end })
stub("ui/uimanager", {
    show = function(_, w) shown[#shown + 1] = w end,
    close = function() end,
    nextTick = function(_, callback) callback() end,
})
stub("apps/reader/readerui", {})

-- Một việc nền giả: giữ opts lại để test tự chạy task và báo tiến độ.
local job
local DownloadJob = {
    isAvailable = function() return true end,
    start = function(opts)
        if job then
            return false, "busy"
        end
        job = { opts = opts, progress = { done = 0, downloaded = 0, failed = 0 } }
        return true
    end,
    status = function()
        if not job then
            return nil
        end
        local status = { key = job.opts.key, total = job.opts.total }
        for name, value in pairs(job.progress) do
            status[name] = value
        end
        return status
    end,
}
stub("truyenviet/download_job", DownloadJob)

local on_disk, partial, free_bytes = {}, {}, 100000 * MB
stub("truyenviet/drive_library", {
    isDownloaded = function(_, file)
        local path = "/local/" .. file.name
        return on_disk[path] == true, path
    end,
    partialSize = function(path) return partial[path] or 0 end,
    freeSpace = function() return free_bytes end,
    formatSize = function(bytes) return string.format("%.0f MB", bytes / MB) end,
    splitName = function(name) return name end,
    fileUrl = function(server, series, path) return server .. "/" .. series .. "/" .. path end,
    localPath = function(_, file) return "/local/" .. file.name end,
})

local fetched, broken = {}, {}
stub("truyenviet/file_downloader", {
    download = function(url, path, size, on_progress)
        fetched[#fetched + 1] = url
        if broken[path] then
            return nil, "Máy chủ trả lỗi HTTP 404"
        end
        on_progress(size)
        on_disk[path] = true
        return true
    end,
})

local files
stub("truyenviet/drive_reader", {
    session = function(server, series)
        return { server = server, series = series, url = "drive://" .. series.n, files = files }
    end,
    continueFile = function() return nil end,
    canOpen = function() return false end,
})
stub("truyenviet/drive_progress", { volume = function() return nil end })
stub("truyenviet/drive_shelf", { findFavorite = function() return nil end })
stub("truyenviet/storage", {
    initialize = function() end,
    getDownloadProgressPath = function() return "/tmp/progress" end,
})
stub("truyenviet/helpers", { shorten = function(text) return text end })
stub("truyenviet/windows", {})

local view, job_dialogs, redraws = nil, 0, 0
local context = {
    browser = {
        showDownloadJobDialog = function()
            if job then
                job_dialogs = job_dialogs + 1
                return true
            end
            return false
        end,
    },
    showCardView = function(title, items)
        view = { title = title, items = items, updateItems = function() redraws = redraws + 1 end }
        return view
    end,
    FloatingProgress = {
        new = function()
            return { setText = function() end, show = function() end, hide = function() end }
        end,
    },
}
-- DriveBrowser.show gán ui; chưa có địa chỉ máy chủ nên chỉ mở ô nhập.
local DriveLibrary = require("truyenviet/drive_library")
DriveLibrary.getServer = function() return nil end
require("ui/widget/inputdialog").new = function(_, o)
    o.onShowKeyboard = function() end
    return o
end
local DriveBrowser = require("truyenviet/drive_browser")
DriveBrowser.show(context)

local function makeFiles(...)
    local list = {}
    for _, name in ipairs({ ... }) do
        list[#list + 1] = { name = name, label = name, path = name, dir = "", size = 10 * MB }
    end
    return list
end

local function item(text)
    for _, entry in ipairs(view.items) do
        if entry.text == text then
            return entry
        end
    end
end

local function lastShown(kind)
    for index = #shown, 1, -1 do
        if shown[index].kind == kind then
            return shown[index]
        end
    end
end

local series = { n = "Bộ" }
local SERIES_BUTTON = "⤓ Tải cả bộ về máy"

files = makeFiles("v1.cbz", "v2.cbz", "v3.cbz")
on_disk["/local/v1.cbz"] = true
partial["/local/v3.cbz"] = 4 * MB
DriveBrowser.showSeries("http://s", series)

check(item("v1.cbz").button.text_func() == nil, "tập đã tải không còn nút")
check(item("v2.cbz").button.text_func() == "⤓ Tải", "tập chưa tải có nút Tải")
check(item("v3.cbz").button.text_func() == "⤓ Tiếp", "tập tải dở có nút Tiếp")
check(item(SERIES_BUTTON).mandatory_func() == "16 MB", "cỡ còn phải tải của cả bộ")

-- Nút của một tập: hỏi xác nhận rồi tải đúng tập đó.
item("v2.cbz").button.callback()
check(lastShown("confirm").text:find("v2.cbz", 1, true), "nút tập mở hộp xác nhận")

-- Tải cả bộ: chỉ tải các tập còn thiếu, theo thứ tự, tập sau chờ.
item(SERIES_BUTTON).callback()
local confirm = lastShown("confirm")
check(confirm.text:find("Còn 2 tập", 1, true) and confirm.text:find("Đã có 1 tập", 1, true),
    "hộp xác nhận tải cả bộ: " .. confirm.text)
confirm.ok_callback()
check(job and job.opts.key == "drive-series:Bộ" and job.opts.total == 20, "một việc nền cho cả bộ")
check(item("v2.cbz").mandatory_func() == "⤓ đang tải", "tập đầu đang tải")
check(item("v3.cbz").mandatory_func() == "chờ tải", "tập sau đang chờ")
check(item("v3.cbz").button.text_func() == "⤓ …", "tập đang chờ không tải riêng được")
check(item(SERIES_BUTTON).mandatory_func() == "⤓ đang tải", "nút cả bộ báo đang tải")

local before = job_dialogs
item("v3.cbz").button.callback()
item(SERIES_BUTTON).callback()
check(job_dialogs == before + 2, "đang tải thì nút mở hộp tiến độ")

local reports = {}
local result = job.opts.task(function(status) reports[#reports + 1] = status end)
check(#fetched == 2 and fetched[1]:find("v2.cbz", 1, true) and fetched[2]:find("v3.cbz", 1, true),
    "tải đúng các tập còn thiếu")
check(result.downloaded == 2 and result.failed == 0, "kết quả cả bộ")
local final = reports[#reports]
check(final.done == 20 and final.total == 20 and final.downloaded == 2, "tiến độ cuối")

job.progress = { done = 10, downloaded = 1, failed = 0 }
on_disk["/local/v3.cbz"] = nil
redraws = 0
job.opts.on_poll(DownloadJob.status())
check(redraws == 1, "xong một tập thì vẽ lại danh sách")
check(item("v3.cbz").mandatory_func() == "⤓ đang tải", "tập kế tiếp thành tập đang tải")
on_disk["/local/v3.cbz"] = true

local done = job.opts.on_done
job = nil
done(true, result)
check(lastShown("info").text:find("Đã tải xong 2 tập", 1, true), "báo xong cả bộ")
check(lastShown("info").alignment == "center" and lastShown("info").show_icon == false,
    "báo xong căn giữa, không biểu tượng")
check(item(SERIES_BUTTON).mandatory_func() == "✓ Đã tải", "cả bộ đã tải")
item(SERIES_BUTTON).callback()
check(lastShown("note").text == "Cả bộ đã có trên máy", "không tải lại khi đủ")

-- Một tập hỏng thì vẫn tải tiếp; hỏng ba tập liền thì dừng.
files = makeFiles("a.cbz", "b.cbz", "c.cbz", "d.cbz", "e.cbz", "f.cbz")
fetched, broken = {}, { ["/local/a.cbz"] = true, ["/local/c.cbz"] = true,
    ["/local/d.cbz"] = true, ["/local/e.cbz"] = true }
DriveBrowser.showSeries("http://s", series)
item(SERIES_BUTTON).callback()
lastShown("confirm").ok_callback()
result = job.opts.task(function() end)
check(#fetched == 5 and result.downloaded == 1 and result.failed == 4,
    "dừng sau ba lỗi liền: " .. #fetched)
done = job.opts.on_done
job = nil
done(true, result)
check(lastShown("info").text:find("Đã tải 1/6 tập", 1, true)
    and lastShown("info").text:find("Lỗi 4 tập", 1, true), "báo số tập lỗi")

free_bytes = 10 * MB
shown = {}
item(SERIES_BUTTON).callback()
check(not lastShown("confirm") and lastShown("info").text:find("Không đủ chỗ trống", 1, true),
    "thiếu chỗ thì không tải")

files = makeFiles("một.cbz")
DriveBrowser.showSeries("http://s", series)
check(not item(SERIES_BUTTON), "bộ một file không cần nút cả bộ")

print("drive_browser_test: " .. tests_run .. " kiểm tra đạt")
