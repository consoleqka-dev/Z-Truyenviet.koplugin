-- Kho truyện Drive riêng của người dùng: một máy chủ WebDAV chỉ đọc (vd.
-- `rclone serve webdav` trỏ vào thư mục Drive) phục vụ
--   <máy chủ>/truyen/<tên bộ>/<đường dẫn file>
--   <máy chủ>/index/index.json  (danh mục để tìm offline)
-- Địa chỉ máy chủ là của riêng từng người nên không ghi vào mã: đọc từ cài đặt
-- của plugin, hoặc từ mục WebDAV "TruyenDrive" trong Cloud storage của KOReader.
local DataStorage = require("datastorage")
local LuaSettings = require("luasettings")
local ffiutil = require("ffi/util")
local json = require("json")
local lfs = require("libs/libkoreader-lfs")
local ko_util = require("util")

local FileDownloader = require("truyenviet/file_downloader")
local Storage = require("truyenviet/storage")
local Util = require("truyenviet/helpers")

local DriveLibrary = {
    source_id = "drive_manga",
    cloud_entry = "truyendrive",
    index_max_age = 24 * 3600,
    -- Tên file trên thẻ nhớ tối đa 255 byte; chừa chỗ cho đuôi ".part".
    max_name_bytes = 200,
}

local cached_index

-- "100.64.0.1:8780/truyen/" -> "http://100.64.0.1:8780". nil nếu không hợp lệ.
function DriveLibrary.normalizeServer(text)
    local url = Util.trim(text)
    if url == "" or url:find("%s") then
        return nil
    end
    if not url:find("^%a[%w+.-]*://") then
        url = "http://" .. url
    end
    url = url:gsub("/+$", ""):gsub("/truyen$", ""):gsub("/index$", "")
    if not url:find("^https?://[^/]+") then
        return nil
    end
    return url
end

function DriveLibrary.serverFromCloudStorage(servers)
    for _, entry in ipairs(type(servers) == "table" and servers or {}) do
        if type(entry) == "table" and entry.type == "webdav"
            and tostring(entry.name or ""):lower() == DriveLibrary.cloud_entry
        then
            return DriveLibrary.normalizeServer(entry.address)
        end
    end
    return nil
end

function DriveLibrary.getServer()
    local saved = DriveLibrary.normalizeServer(Storage:getDriveServer())
    if saved then
        return saved
    end
    local path = ffiutil.joinPath(DataStorage:getSettingsDir(), "cloudstorage.lua")
    if lfs.attributes(path, "mode") ~= "file" then
        return nil
    end
    local ok, servers = pcall(function()
        return LuaSettings:open(path):readSetting("cs_servers")
    end)
    return ok and DriveLibrary.serverFromCloudStorage(servers) or nil
end

local function encodePath(path)
    local parts = {}
    for part in path:gmatch("[^/]+") do
        parts[#parts + 1] = (Util.urlEncode(part))
    end
    return table.concat(parts, "/")
end

function DriveLibrary.fileUrl(server, series_name, path)
    return server .. "/truyen/" .. encodePath(series_name .. "/" .. path)
end

-- ============ Danh mục ============

function DriveLibrary.getIndexPath()
    Storage:initialize()
    return ffiutil.joinPath(ffiutil.joinPath(Storage:getRootDir(), "cache"), "drive_index.json")
end

local function parseIndex(path)
    local file = io.open(path, "rb")
    if not file then
        return nil
    end
    local content = file:read("*a")
    file:close()
    local ok, data = pcall(json.decode, content)
    if not ok or type(data) ~= "table" or type(data.series) ~= "table" or #data.series == 0 then
        return nil
    end
    return data
end

-- Danh mục đã lưu trên máy (nil nếu chưa có hoặc hỏng), bộ truyện xếp theo tên
-- không dấu.
function DriveLibrary.loadIndex()
    local path = DriveLibrary.getIndexPath()
    local attributes = lfs.attributes(path)
    if not attributes then
        cached_index = nil
        return nil
    end
    local stamp = tostring(attributes.modification) .. ":" .. tostring(attributes.size)
    if cached_index and cached_index.stamp == stamp then
        return cached_index.data
    end
    local data = parseIndex(path)
    if not data then
        return nil
    end
    table.sort(data.series, function(a, b)
        return Util.naturalCompare(a.k, b.k)
    end)
    cached_index = { stamp = stamp, data = data }
    return data
end

function DriveLibrary.isIndexStale()
    local modified = lfs.attributes(DriveLibrary.getIndexPath(), "modification")
    return not modified or os.time() - modified > DriveLibrary.index_max_age
end

-- Tải danh mục mới; file cũ chỉ bị thay khi file mới đọc được.
function DriveLibrary.refreshIndex(server)
    local path = DriveLibrary.getIndexPath()
    local temp_path = path .. ".new"
    os.remove(temp_path)
    os.remove(temp_path .. ".part")
    local ok, err = FileDownloader.download(server .. "/index/index.json", temp_path, nil, nil, {
        block_timeout = 15,
    })
    if not ok then
        os.remove(temp_path .. ".part")
        return nil, err
    end
    if not parseIndex(temp_path) then
        os.remove(temp_path)
        return nil, "Danh mục trên máy chủ không đọc được"
    end
    os.rename(temp_path, path)
    cached_index = nil
    return true
end

-- ============ Tìm kiếm ============

-- Cùng cách rút gọn với danh mục: bỏ dấu, chữ thường, dấu câu thành khoảng trắng.
function DriveLibrary.fold(text)
    local folded = Util.removeAccents(text)
    -- Bàn phím gõ tổ hợp: bỏ dấu rời U+0300..U+036F.
    folded = folded:gsub("\204[\128-\191]", ""):gsub("\205[\128-\175]", "")
    folded = folded:gsub("’", " "):gsub("–", " "):gsub("…", " ")
    folded = folded:gsub("[%z\1-\47\58-\64\91-\96\123-\127]+", " ")
    return Util.trim(folded)
end

-- Bộ có tên chứa đủ mọi từ khóa; tên bắt đầu bằng cả cụm xếp trước.
function DriveLibrary.search(index, query)
    local folded = DriveLibrary.fold(query)
    local words = {}
    for word in folded:gmatch("%S+") do
        words[#words + 1] = word
    end
    if #words == 0 then
        return {}
    end
    local first, rest = {}, {}
    for _, series in ipairs(index.series) do
        local key = tostring(series.k or "")
        local matched = true
        for _, word in ipairs(words) do
            if not key:find(word, 1, true) then
                matched = false
                break
            end
        end
        if matched then
            local bucket = key:sub(1, #folded) == folded and first or rest
            bucket[#bucket + 1] = series
        end
    end
    for _, series in ipairs(rest) do
        first[#first + 1] = series
    end
    return first
end

-- { path, dir, name, size, id }, xếp theo thư mục con rồi theo số trong tên.
function DriveLibrary.listFiles(series)
    local files = {}
    for _, entry in ipairs(series.f or {}) do
        local path = entry[1]
        local dir, name = path:match("^(.*)/([^/]*)$")
        files[#files + 1] = {
            path = path,
            dir = dir or "",
            name = name or path,
            size = tonumber(entry[2]) or 0,
            id = entry[3],
        }
    end
    table.sort(files, function(a, b)
        if a.dir ~= b.dir then
            return Util.naturalCompare(a.dir, b.dir)
        end
        return Util.naturalCompare(a.name, b.name)
    end)
    return files
end

-- ============ File trên máy ============

local function cutUtf8(text, limit)
    if #text <= limit then
        return text
    end
    local cut = limit
    -- Không cắt giữa một ký tự nhiều byte.
    while cut > 0 and text:byte(cut + 1) >= 128 and text:byte(cut + 1) < 192 do
        cut = cut - 1
    end
    return text:sub(1, cut)
end

local function safeComponent(text, suffix)
    local name = tostring(text):gsub('[%c\\/:*?"<>|]', "_")
    name = Util.trim(name):gsub("[%. ]+$", "")
    if name == "" then
        name = "_"
    end
    if #name <= DriveLibrary.max_name_bytes then
        return name
    end
    -- Quá dài: giữ phần đầu và đuôi file, thêm mã file để không trùng tên.
    local extension = name:match("(%.%w+)$") or ""
    local tail = (suffix and suffix ~= "" and " ~" .. suffix:sub(-8) or "") .. extension
    return cutUtf8(name, DriveLibrary.max_name_bytes - #tail) .. tail
end

-- Mọi file của một bộ nằm chung một thư mục (thư mục con ghép vào tên) để
-- "Quản lý File Đã Tải" đếm và xóa được.
function DriveLibrary.localPath(series_name, file)
    Storage:initialize()
    local root = ffiutil.joinPath(Storage:getRootDir(), DriveLibrary.source_id)
    local dir = ffiutil.joinPath(root, safeComponent(series_name))
    return ffiutil.joinPath(dir, safeComponent((file.path:gsub("/", " - ")), file.id))
end

function DriveLibrary.isDownloaded(series_name, file)
    local path = DriveLibrary.localPath(series_name, file)
    return lfs.attributes(path, "mode") == "file", path
end

-- Số byte đã tải dở của file (0 nếu không có).
function DriveLibrary.partialSize(path)
    return lfs.attributes(path .. ".part", "size") or 0
end

function DriveLibrary.removeLocal(path)
    os.remove(path)
    os.remove(path .. ".part")
    -- Thư mục bộ truyện chỉ xóa được khi đã rỗng.
    local dir = path:match("^(.*)/[^/]*$")
    if dir then
        lfs.rmdir(dir)
    end
end

-- Byte còn trống ở nơi lưu, nil nếu không đo được.
function DriveLibrary.freeSpace()
    Storage:initialize()
    if type(ko_util.diskUsage) ~= "function" then
        return nil
    end
    local ok, usage = pcall(ko_util.diskUsage, Storage:getRootDir())
    return ok and usage and tonumber(usage.available) or nil
end

function DriveLibrary.formatSize(bytes)
    bytes = tonumber(bytes) or 0
    if bytes >= 1024 * 1024 * 1024 then
        return string.format("%.1f GB", bytes / (1024 * 1024 * 1024))
    end
    return string.format("%.0f MB", math.max(1, bytes / (1024 * 1024)))
end

return DriveLibrary
