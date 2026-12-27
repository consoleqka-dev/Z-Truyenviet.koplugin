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

-- ============ Tên hiển thị ============
-- Tên thư mục trên Drive thường là "Tên - Tên khác - Tác giả [N chương]", quá dài
-- cho một dòng. Chỉ đổi cách hiển thị: đường dẫn trên máy vẫn dùng tên đầy đủ.

local CLOSERS = { [")"] = "(", ["]"] = "[" }
local TITLE_SEPARATORS = { " - ", " – " }

-- Chia tên theo " - " nằm ngoài ngoặc; mỗi đoạn là danh sách mảnh chữ hoặc
-- nội dung trong ngoặc, theo đúng thứ tự.
local function parseName(name)
    local closing, stack = {}, {}
    for i = 1, #name do
        local char = name:sub(i, i)
        if char == "(" or char == "[" then
            stack[#stack + 1] = i
        elseif CLOSERS[char] then
            for s = #stack, 1, -1 do
                if name:sub(stack[s], stack[s]) == CLOSERS[char] then
                    closing[stack[s]] = i
                    for k = #stack, s, -1 do
                        stack[k] = nil
                    end
                    break
                end
            end
        end
    end

    local segments = { {} }
    local start, i = 1, 1
    local function push(text, group)
        text = Util.trim(text)
        if text ~= "" then
            table.insert(segments[#segments], { text = text, group = group })
        end
    end
    while i <= #name do
        local separator
        for _, candidate in ipairs(TITLE_SEPARATORS) do
            if name:sub(i, i + #candidate - 1) == candidate then
                separator = candidate
            end
        end
        if closing[i] then
            push(name:sub(start, i - 1))
            push(name:sub(i + 1, closing[i] - 1), true)
            i = closing[i] + 1
            start = i
        elseif separator then
            push(name:sub(start, i - 1))
            segments[#segments + 1] = {}
            i = i + #separator
            start = i
        else
            i = i + 1
        end
    end
    push(name:sub(start))
    return segments
end

local function tidy(text)
    return (text:gsub("%s+", " "):gsub("^[%s,%-]+", ""):gsub("[%s,%-]+$", ""))
end

-- "Full HD", "full màu" nói về bản scan, không phải bộ đã đủ.
local QUALITY_AFTER_FULL = { "^%s*[Hh][Dd]", "^%s*[Mm]àu", "^%s*[Cc]olor" }

local function stripFull(text)
    return (text:gsub("%f[%a][Ff][Uu][Ll][Ll]%f[%A]()", function(after)
        for _, pattern in ipairs(QUALITY_AFTER_FULL) do
            if text:find(pattern, after) then
                return nil
            end
        end
        return ""
    end))
end

-- "Trọn Bộ 129 Chương Tiếng Việt" -> "129 chương". Chữ "trọn bộ", "full" được
-- bỏ vì thẻ đã có nhãn Full riêng.
local function cleanNote(text)
    text = text:gsub("%s+%-%s+", ", "):gsub("[Tt]iếng [Vv]iệt", "")
    for _, phrase in ipairs({ "[Tt]rọn [Bb]ộ", "TRỌN BỘ" }) do
        text = text:gsub(phrase, "")
    end
    return (tidy(stripFull(text)):gsub("(%d) Chương", "%1 chương"):gsub("(%d) Tập", "%1 tập"))
end

-- Bộ đã đủ theo tên thư mục. "full", "end", "hoàn thành" chỉ tính khi nằm trong
-- ngoặc, để tên truyện như "Full Metal Alchemist" không bị nhận nhầm.
function DriveLibrary.isComplete(name)
    local lower = name:lower():gsub("Đ", "đ")
    if lower:find("đang ra", 1, true) or lower:find("tạm ngưng", 1, true) then
        return false
    end
    if name:find("[Tt]rọn [Bb]ộ") or name:find("TRỌN BỘ", 1, true) then
        return true
    end
    for group in name:gmatch("[%(%[]([^%(%)%[%]]*)[%)%]]") do
        if stripFull(group) ~= group
            or group:lower():find("%f[%a]end%f[%A]")
            or group:find("[Hh]oàn [Tt]hành") then
            return true
        end
    end
    return false
end

-- Trả tên chính và dòng phụ (nil nếu không có gì thêm).
function DriveLibrary.splitName(name)
    local segments = parseName(name)
    local title, title_segment
    for index, segment in ipairs(segments) do
        local words = {}
        for _, piece in ipairs(segment) do
            if not piece.group then
                words[#words + 1] = piece.text
            end
        end
        if #words > 0 then
            title, title_segment = table.concat(words, " "), index
            break
        end
    end
    if not title then
        return name, nil
    end

    local details, seen = {}, {}
    for index, segment in ipairs(segments) do
        for _, piece in ipairs(segment) do
            if piece.group or index ~= title_segment then
                local text = piece.group and cleanNote(piece.text) or piece.text
                local key = DriveLibrary.fold(text)
                if text ~= "" and not seen[key] then
                    seen[key] = true
                    details[#details + 1] = text
                end
            end
        end
    end
    return title, #details > 0 and table.concat(details, " · ") or nil
end

-- string.lower chỉ đổi chữ ASCII nên ghi sẵn cả dạng chữ hoa có dấu.
local VOLUME_WORDS = {
    "vol", "tập", "tẬp", "tap", "chapter", "chap", "chương", "chƯƠng",
    "quyển", "quyỂn", "cuốn", "cuỐn", "phần", "phẦn",
}

local function startsVolume(lower, p)
    for _, word in ipairs(VOLUME_WORDS) do
        if lower:sub(p, p + #word - 1) == word and lower:find("^[%s%._#]*%d", p + #word) then
            return true
        end
    end
    if lower:find("^[tcv]%d", p) then
        return true
    end
    -- Số trần ở cuối ("... 05.pdf") chỉ rút khi tên bộ đủ dài để đáng bỏ.
    return p > 30 and lower:find("^%d+%.%a+$", p) ~= nil
end

-- Phần đứng trước "Vol 01", "Tập 1", "T1"... trong tên file; nil nếu không có.
local function volumePrefix(name)
    local lower = name:lower()
    for p = 2, #lower do
        if lower:sub(p - 1, p - 1):find("^[%s%-_%.%]%)]") and startsVolume(lower, p) then
            return name:sub(1, p - 1)
        end
    end
end

-- Gán file.label: bỏ phần tên bộ lặp lại ở đầu để số tập hiện ra trước. Chỉ bỏ
-- khi từ hai file trong cùng thư mục có chung phần đó.
function DriveLibrary.labelFiles(files)
    local shared = {}
    for _, file in ipairs(files) do
        local prefix = volumePrefix(file.name)
        if prefix then
            local key = file.dir .. "\0" .. prefix
            shared[key] = (shared[key] or 0) + 1
        end
    end
    for _, file in ipairs(files) do
        local prefix = volumePrefix(file.name)
        if prefix and shared[file.dir .. "\0" .. prefix] > 1 then
            file.label = file.name:sub(#prefix + 1)
        else
            file.label = file.name
        end
    end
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

DriveLibrary.safeComponent = safeComponent

-- Mọi file của một bộ nằm chung một thư mục (thư mục con ghép vào tên) để
-- "Quản lý File Đã Tải" đếm và xóa được.
function DriveLibrary.localDir(series_name)
    Storage:initialize()
    local root = ffiutil.joinPath(Storage:getRootDir(), DriveLibrary.source_id)
    return ffiutil.joinPath(root, safeComponent(series_name))
end

function DriveLibrary.localPath(series_name, file)
    local dir = DriveLibrary.localDir(series_name)
    return ffiutil.joinPath(dir, safeComponent((file.path:gsub("/", " - ")), file.id))
end

-- Số file đã tải xong của một bộ (bỏ file đang tải dở và thư mục tiến độ đọc).
function DriveLibrary.countLocal(series_name)
    local dir = DriveLibrary.localDir(series_name)
    if lfs.attributes(dir, "mode") ~= "directory" then
        return 0
    end
    local count = 0
    for entry in lfs.dir(dir) do
        if not entry:match("%.part$")
            and lfs.attributes(ffiutil.joinPath(dir, entry), "mode") == "file" then
            count = count + 1
        end
    end
    return count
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
