-- Vị trí đọc các tập trên Kho Drive, theo mã thư mục của bộ và mã file của tập
-- (không đổi khi đổi tên trên Drive). Trang tính theo cả tập, dùng chung cho đọc
-- thẳng và bản đã tải về máy.
--   vị trí[url bộ] = { asked, last, view, files = { [mã file] =
--       { page, pages, size, label, done, at } } }
local DriveStream = require("truyenviet/drive_stream")
local Storage = require("truyenviet/storage")

local DriveProgress = {}

function DriveProgress.record(url, create)
    local all = Storage:getDrivePositions()
    local record = all[url]
    if type(record) ~= "table" and create then
        record = {}
        all[url] = record
    end
    if type(record) ~= "table" then
        return nil
    end
    if type(record.files) ~= "table" then
        record.files = {}
    end
    return record
end

local function labelOf(file)
    return (tostring(file.label or file.name):gsub("%.%w+$", ""))
end

-- Mục của một tập. File trên Drive đã bị thay (khác cỡ): số trang và các phần đã
-- tải của bản cũ không còn đúng.
function DriveProgress.volume(url, file, create)
    local record = DriveProgress.record(url, create)
    if not record or not file.id then
        return nil
    end
    local entry = record.files[file.id]
    if not entry and create then
        entry = { size = file.size }
        record.files[file.id] = entry
    end
    if not entry then
        return nil
    end
    if entry.size and file.size and entry.size ~= file.size then
        entry.pages = nil
        DriveStream.removeVolume(file.id)
    end
    entry.size = file.size
    entry.label = labelOf(file)
    return entry
end

-- Trang nên mở: chỗ đọc dở, hoặc trang 1 khi chưa đọc hay đã đọc xong.
function DriveProgress.startPage(url, file)
    local entry = DriveProgress.volume(url, file)
    if not entry or entry.done then
        return 1
    end
    return entry.page or 1
end

function DriveProgress.setPage(url, file, page, pages)
    local entry = DriveProgress.volume(url, file, true)
    if not entry then
        return
    end
    entry.page = page
    entry.pages = pages or entry.pages
    entry.at = os.time()
    -- Đọc lại từ đầu một tập đã xong: chỉ bỏ dấu khi thật sự lật trang.
    if entry.done and page > 1 and (not entry.pages or page < entry.pages) then
        entry.done = nil
    end
    DriveProgress.record(url).last = file.id
end

function DriveProgress.markDone(url, file)
    local entry = DriveProgress.volume(url, file, true)
    if entry then
        entry.done = true
        entry.page = entry.pages or entry.page
    end
end

function DriveProgress.wasAsked(url)
    local record = DriveProgress.record(url)
    return record ~= nil and record.asked == true
end

function DriveProgress.markAsked(url)
    DriveProgress.record(url, true).asked = true
    return DriveProgress.flush()
end

function DriveProgress.lastFile(url)
    local record = DriveProgress.record(url)
    return record and record.last or nil
end

-- "47/180" cho danh sách tập; nil nếu chưa đọc.
function DriveProgress.pageText(entry)
    if not entry or not entry.page then
        return nil
    end
    return entry.pages and string.format("%d/%d", entry.page, entry.pages) or tostring(entry.page)
end

-- "Tập 1, trang 47/180" của tập đọc gần nhất; nil nếu chưa đọc.
function DriveProgress.summary(url)
    local record = DriveProgress.record(url)
    local entry = record and record.last and record.files[record.last]
    if not entry then
        return nil
    end
    local label = tostring(entry.label or "Tập đang đọc")
    if entry.done then
        return label .. ", đã đọc xong"
    end
    local text = DriveProgress.pageText(entry)
    return text and label .. ", trang " .. text or label
end

-- Url bộ có vị trí đọc của một file.
function DriveProgress.findFile(id)
    for url, record in pairs(Storage:getDrivePositions()) do
        if type(record) == "table" and type(record.files) == "table" and record.files[id] then
            return url
        end
    end
    return nil
end

function DriveProgress.flush()
    return Storage:saveDrivePositions()
end

return DriveProgress
