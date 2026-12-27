-- Đọc thẳng tập truyện trên Kho Drive theo từng phần nhỏ: máy chủ kho (cùng địa
-- chỉ, cổng riêng) cắt sẵn một khoảng trang của tập thành file CBZ.
--   GET /info/<mã file>              -> {"pages": N}
--   GET /pages/<mã file>/<đầu>-<cuối> -> CBZ các trang đó
-- Phần đầu ngắn để mở nhanh, các phần sau dài hơn. Module này không có giao diện.
local ffiutil = require("ffi/util")
local lfs = require("libs/libkoreader-lfs")

local BackgroundFetch = require("truyenviet/background_fetch")
local Debug = require("truyenviet/debugger")
local DriveLibrary = require("truyenviet/drive_library")
local FileDownloader = require("truyenviet/file_downloader")
local Storage = require("truyenviet/storage")

local DriveStream = {
    port = 8781,
    first = 5,
    size = 20,
    lane = "drive",
    -- Lần đầu mở một tập, máy chủ phải lấy tập đó từ Drive về trước.
    block_timeout = 90,
    timeout = 240,
}

local EXTENSIONS = { pdf = true, cbz = true, zip = true }

-- Cài đặt riêng của một file, không mang sang phần kế tiếp.
local PRIVATE_KEYS = {
    annotations = true, bookmarks = true, bbox = true, doc_pages = true, doc_path = true,
    doc_props = true, last_page = true, page_positions = true, partial_md5_checksum = true,
    percent_finished = true, stats = true, summary = true, toc_ticks_ignored_levels = true,
    readermenu_tab_index = true, cache_file_path = true, metadata_arc = true,
}

function DriveStream.supports(file)
    local extension = tostring(file.name or file.path or ""):match("%.([^%./]+)$")
    return file.id ~= nil and tostring(file.id):find("^[%w_%-]+$") ~= nil
        and extension ~= nil and EXTENSIONS[extension:lower()] == true
end

-- ============ Chia phần ============

function DriveStream.partOf(page)
    page = math.max(1, page or 1)
    if page <= DriveStream.first then
        return 1
    end
    return math.floor((page - DriveStream.first - 1) / DriveStream.size) + 2
end

-- Trang đầu và trang cuối của một phần; pages (tổng số trang) có thể chưa biết.
function DriveStream.range(part, pages)
    local first, last
    if part <= 1 then
        first, last = 1, DriveStream.first
    else
        first = DriveStream.first + 1 + (part - 2) * DriveStream.size
        last = first + DriveStream.size - 1
    end
    return first, pages and math.min(last, pages) or last
end

function DriveStream.partCount(pages)
    return DriveStream.partOf(pages)
end

-- ============ File trên máy ============

function DriveStream.baseDir()
    Storage:initialize()
    return ffiutil.joinPath(ffiutil.joinPath(Storage:getRootDir(), "cache"), "drive_stream")
end

local function volumeDir(id)
    return ffiutil.joinPath(DriveStream.baseDir(), id)
end

-- Tên hiện ở tiêu đề sách của KOReader.
local function partName(file, first, last)
    local name = DriveLibrary.safeComponent((file.name:gsub("%.[^%.]+$", "")), file.id)
    return string.format("%s (trang %d-%d).cbz", name, first, last)
end

-- Mã file, trang đầu, trang cuối của một phần đã tải; nil nếu là file khác.
function DriveStream.parsePath(path)
    if type(path) ~= "string" then
        return nil
    end
    local id, first, last = path:match("/cache/drive_stream/([%w_%-]+)/[^/]* %(trang (%d+)%-(%d+)%)%.cbz$")
    return id, tonumber(first), tonumber(last)
end

local function entries(dir)
    local names = {}
    if lfs.attributes(dir, "mode") == "directory" then
        for name in lfs.dir(dir) do
            if name ~= "." and name ~= ".." then
                names[#names + 1] = name
            end
        end
    end
    return names
end

function DriveStream.findPart(id, part)
    local wanted = DriveStream.range(part)
    local dir = volumeDir(id)
    for _, name in ipairs(entries(dir)) do
        local path = ffiutil.joinPath(dir, name)
        local _, first = DriveStream.parsePath(path)
        if first == wanted then
            return path
        end
    end
    return nil
end

local function removePart(path)
    local ok, err = pcall(function()
        require("docsettings"):open(path):purge()
    end)
    if not ok then
        Debug.write("[Drive] Không dọn được cài đặt của phần cũ: " .. tostring(err))
    end
    os.remove(path)
    local sidecar = path:gsub("%.cbz$", ".sdr")
    if lfs.attributes(sidecar, "mode") == "directory" then
        for _, name in ipairs(entries(sidecar)) do
            os.remove(ffiutil.joinPath(sidecar, name))
        end
        lfs.rmdir(sidecar)
    end
end

local function forgetInHistory(path)
    pcall(function()
        require("readhistory"):removeItemByPath(path)
    end)
end

-- Xóa các phần mà keep(mã file, số phần) không giữ. current là file đang mở:
-- không bao giờ xóa, và là phần duy nhất còn trong Lịch sử của KOReader.
function DriveStream.cleanup(keep, current)
    local base = DriveStream.baseDir()
    local downloading = BackgroundFetch.isRunning(nil, DriveStream.lane)
    for _, id in ipairs(entries(base)) do
        local dir = ffiutil.joinPath(base, id)
        for _, name in ipairs(entries(dir)) do
            local path = ffiutil.joinPath(dir, name)
            local _, first = DriveStream.parsePath(path)
            if first then
                if path ~= current then
                    forgetInHistory(path)
                    if not keep(id, DriveStream.partOf(first)) then
                        removePart(path)
                    end
                end
            elseif not downloading and lfs.attributes(path, "mode") == "file" then
                os.remove(path)
            end
        end
        if not downloading then
            lfs.rmdir(dir)
        end
    end
end

-- File trên Drive đã được thay: các phần cũ không còn khớp.
function DriveStream.removeVolume(id)
    local dir = volumeDir(id)
    for _, name in ipairs(entries(dir)) do
        local path = ffiutil.joinPath(dir, name)
        if DriveStream.parsePath(path) then
            forgetInHistory(path)
            removePart(path)
        end
    end
    lfs.rmdir(dir)
end

-- ============ Cài đặt xem ============

-- Cách xem (thu phóng, chiều lật, độ đậm...) để phần sau mở giống phần trước.
function DriveStream.viewSettings(data)
    local view = {}
    for key, value in pairs(type(data) == "table" and data or {}) do
        if type(key) == "string" and not PRIVATE_KEYS[key] and not key:find("^handmade_") then
            view[key] = value
        end
    end
    return view
end

-- Ghi sẵn trang mở và cách xem trước khi KOReader mở phần này.
function DriveStream.seed(path, page, view)
    local settings = require("docsettings"):open(path)
    for key, value in pairs(view or {}) do
        settings:saveSetting(key, value)
    end
    settings:saveSetting("last_page", page)
    settings:flush()
end

-- ============ Tải ============

function DriveStream.serviceUrl(server)
    local scheme, host = tostring(server or ""):match("^(https?)://([^/:]+)")
    return host and string.format("%s://%s:%d", scheme, host, DriveStream.port) or nil
end

-- Chạy trong tiến trình con.
local function fetchPart(service, file, page, pages)
    local options = { block_timeout = DriveStream.block_timeout }
    local dir = volumeDir(file.id)
    if not pages then
        local info = ffiutil.joinPath(dir, "info.json")
        os.remove(info)
        os.remove(info .. ".part")
        local ok, err = FileDownloader.download(service .. "/info/" .. file.id, info, nil, nil, options)
        if not ok then
            return { err = err }
        end
        local handle = io.open(info, "rb")
        pages = handle and tonumber(handle:read("*a"):match('"pages"%s*:%s*(%d+)'))
        if handle then
            handle:close()
        end
        os.remove(info)
        if not pages or pages < 1 then
            return { err = "Máy chủ không đếm được số trang" }
        end
    end
    local part = DriveStream.partOf(math.min(page, pages))
    local first, last = DriveStream.range(part, pages)
    local path = DriveStream.findPart(file.id, part)
    if not path then
        path = ffiutil.joinPath(dir, partName(file, first, last))
        local url = string.format("%s/pages/%s/%d-%d", service, file.id, first, last)
        local ok, err = FileDownloader.download(url, path, nil, nil, options)
        if not ok then
            return { err = err }
        end
    end
    return { path = path, pages = pages, part = part }
end

-- Lấy phần chứa trang page. on_done({ path, pages, part }) hoặc on_done(nil, lỗi);
-- lỗi "cancelled" khi có phần khác được cần hơn.
function DriveStream.fetch(server, file, page, pages, on_done)
    local service = DriveStream.serviceUrl(server)
    if not service then
        on_done(nil, "Chưa có địa chỉ máy chủ kho truyện")
        return
    end
    Storage:initialize()
    local started = BackgroundFetch.run(DriveStream.key(file, page), function()
        return fetchPart(service, file, page, pages)
    end, function(ok, result, err)
        if ok and type(result) == "table" and result.path then
            on_done(result)
        else
            on_done(nil, type(result) == "table" and result.err or err or "Không rõ lỗi")
        end
    end, { lane = DriveStream.lane, timeout = DriveStream.timeout })
    if not started then
        on_done(nil, "Máy này không tải nền được")
    end
end

function DriveStream.key(file, page)
    return file.id .. ":" .. DriveStream.partOf(page)
end

function DriveStream.isFetching(key)
    return BackgroundFetch.isRunning(key, DriveStream.lane)
end

function DriveStream.cancel()
    BackgroundFetch.cancel(nil, DriveStream.lane)
end

return DriveStream
