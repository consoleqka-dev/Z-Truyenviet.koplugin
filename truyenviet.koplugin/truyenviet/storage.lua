local DataStorage = require("datastorage")
local LuaSettings = require("luasettings")
local ffiutil = require("ffi/util")
local lfs = require("libs/libkoreader-lfs")
local ko_util = require("util")
local Util = require("truyenviet/helpers")

local Storage = {
    settings = nil,
    root_dir = nil,
    cache_dir = nil,
    disabled_sources = nil,
}

local function copyTable(value)
    local result = {}
    for key, item in pairs(type(value) == "table" and value or {}) do
        result[key] = item
    end
    return result
end

local function persistSetting(self, key, value)
    local previous = self.settings:readSetting(key)
    local ok, err = pcall(function()
        self.settings:saveSetting(key, value)
        self.settings:flush()
    end)
    if not ok then
        pcall(self.settings.saveSetting, self.settings, key, previous)
        return nil, tostring(err)
    end
    return true
end

function Storage:initialize()
    if self.settings then
        return
    end

    self.root_dir = ffiutil.joinPath(DataStorage:getFullDataDir(), "truyenviet")
    ko_util.makePath(self.root_dir)
    self.cache_dir = ffiutil.joinPath(self.root_dir, "cache")
    ko_util.makePath(self.cache_dir)
    self.settings = LuaSettings:open(
        ffiutil.joinPath(DataStorage:getSettingsDir(), "truyenviet.lua")
    )
    self.disabled_sources = {}
    local disabled_sources = self.settings:readSetting("disabled_sources", {})
    if type(disabled_sources) ~= "table" then
        disabled_sources = {}
    end
    for source_id, disabled in pairs(disabled_sources) do
        if disabled == true then
            self.disabled_sources[source_id] = true
        end
    end
    self:applyDefaultDisabled()
end

-- Nguồn chết/bị chặn từ VN: tắt một lần duy nhất (làm chậm mọi lượt tìm vì
-- phải chờ hết hạn). Người dùng bật lại thì giữ nguyên lựa chọn đó.
local DEFAULT_DISABLED = { "dualeo" }

function Storage:applyDefaultDisabled()
    local applied = self.settings:readSetting("default_disabled_applied", {})
    if type(applied) ~= "table" then
        applied = {}
    end
    local changed = false
    for _, source_id in ipairs(DEFAULT_DISABLED) do
        if not applied[source_id] then
            applied[source_id] = true
            self.disabled_sources[source_id] = true
            changed = true
        end
    end
    if not changed then
        return
    end
    local saved = {}
    for id, disabled in pairs(self.disabled_sources) do
        if disabled == true then
            saved[id] = true
        end
    end
    pcall(function()
        self.settings:saveSetting("disabled_sources", saved)
        self.settings:saveSetting("default_disabled_applied", applied)
        self.settings:flush()
    end)
end

function Storage:getRootDir()
    self:initialize()
    return self.root_dir
end

function Storage:getCoverCacheDir()
    self:initialize()
    local path = ffiutil.joinPath(self.cache_dir, "covers")
    ko_util.makePath(path)
    return path
end

-- Mục lục chương đã lưu (ChapterCache).
function Storage:getChapterCacheDir()
    self:initialize()
    local path = ffiutil.joinPath(self.cache_dir, "chapters")
    ko_util.makePath(path)
    return path
end

-- Tiến độ việc tải nền (DownloadJob): tiến trình con ghi, tiến trình chính đọc.
function Storage:getDownloadProgressPath()
    self:initialize()
    return ffiutil.joinPath(self.cache_dir, "download.progress")
end

-- Lượt tải chương bị tạm dừng (hoặc dừng vì trang web chặn), để "Tải tiếp".
-- Để ở file riêng: danh sách chương dài, không nên ghi lại mỗi lần lưu cài đặt.
function Storage:getPausedStore()
    self:initialize()
    if not self.paused_store then
        self.paused_store = LuaSettings:open(
            ffiutil.joinPath(DataStorage:getSettingsDir(), "truyenviet_paused.lua")
        )
    end
    return self.paused_store
end

-- { [khóa truyện] = { source_id, story, chapters, remaining, saved_at } }
function Storage:getPausedDownloads()
    local downloads = self:getPausedStore():readSetting("downloads")
    return type(downloads) == "table" and downloads or {}
end

function Storage:savePausedDownload(key, entry)
    local downloads = self:getPausedDownloads()
    downloads[key] = entry
    local store = self:getPausedStore()
    store:saveSetting("downloads", downloads)
    store:flush()
end

function Storage:removePausedDownload(key)
    local downloads = self:getPausedDownloads()
    if downloads[key] == nil then
        return
    end
    downloads[key] = nil
    local store = self:getPausedStore()
    store:saveSetting("downloads", downloads)
    store:flush()
end

function Storage:clearCoverCacheDir()
    local dir = self:getCoverCacheDir()
    local ok = pcall(function()
        for file in lfs.dir(dir) do
            if file ~= "." and file ~= ".." then
                local path = ffiutil.joinPath(dir, file)
                if lfs.attributes(path, "mode") == "file" then
                    os.remove(path)
                end
            end
        end
    end)
    return ok
end

function Storage:getCustomBaseUrl(source_id)
    self:initialize()
    local url = self.settings:readSetting("custom_url_" .. source_id)
    return type(url) == "string" and url ~= "" and url or nil
end

function Storage:setCustomBaseUrl(source_id, url)
    self:initialize()
    if url and url ~= "" then
        url = url:match("^%s*(.-)%s*$"):gsub("/+$", "")
        if url == "" then
            url = nil
        end
    end
    return persistSetting(self, "custom_url_" .. source_id, url)
end

function Storage:getSourceOrder()
    self:initialize()
    local order = self.settings:readSetting("source_order")
    return type(order) == "table" and order or {}
end

function Storage:setSourceOrder(order)
    self:initialize()
    return persistSetting(self, "source_order", order)
end

function Storage:setFastMode(enabled)
    self:initialize()
    return persistSetting(self, "fast_mode", enabled == true)
end

function Storage:isSourceEnabled(source_id)
    self:initialize()
    return self.disabled_sources[source_id] ~= true
end

function Storage:setSourceEnabled(source_id, enabled)
    self:initialize()
    local was_disabled = self.disabled_sources[source_id] == true
    if enabled then
        self.disabled_sources[source_id] = nil
    else
        self.disabled_sources[source_id] = true
    end

    local saved = {}
    for id, disabled in pairs(self.disabled_sources) do
        if disabled == true then
            saved[id] = true
        end
    end

    local ok, err = pcall(function()
        self.settings:saveSetting("disabled_sources", saved)
        self.settings:flush()
    end)
    if not ok then
        self.disabled_sources[source_id] = was_disabled and true or nil
        return nil, tostring(err)
    end
    return true
end

-- Đuôi file truyện nhận khi đếm chương đã tải và quét thư viện trên máy.
Storage.BOOK_EXTENSIONS = {
    azw3 = true, cbr = true, cbz = true, djvu = true, epub = true, fb2 = true,
    htm = true, html = true, mobi = true, pdf = true, txt = true, zip = true,
}

function Storage.isBookFile(name)
    if type(name) ~= "string" or name:sub(1, 1) == "." then
        return false
    end
    local lower = name:lower()
    if lower:find("^cover%.") then
        return false
    end
    local extension = lower:match("%.([%w]+)$")
    return extension ~= nil and Storage.BOOK_EXTENSIONS[extension] == true
end

-- Số chương trong tên file, leaf URL hoặc tiêu đề: "chapter-83", "chap-12.5",
-- "x-chap-12-5.cbz" (12.5, chỉ khi ở cuối tên), "Chương 7". nil nếu không có.
function Storage.chapterNumber(name)
    if type(name) ~= "string" or name == "" then
        return nil
    end
    local text = name:lower():gsub("%.%a[%w]*$", "")
    for _, keyword in ipairs({ "chapter", "chương", "chuong", "chap" }) do
        local prefix = keyword .. "[%s%-_%.:]*"
        local whole, part = text:match(prefix .. "(%d+)%.(%d+)")
        if not whole then
            whole, part = text:match(prefix .. "(%d+)%-(%d+)$")
        end
        if whole then
            return tonumber(whole .. "." .. part)
        end
        local number = tonumber(text:match(prefix .. "(%d+)"))
        if number then
            return number
        end
    end
    return nil
end

-- Thư mục plugin tải truyện về (không tạo thư mục).
function Storage:getDownloadDir(source_id, url)
    self:initialize()
    return ffiutil.joinPath(
        ffiutil.joinPath(self.root_dir, source_id),
        Util.urlLeaf(url, "story")
    )
end

-- Thư mục tải của một truyện. Bộ của Kho Drive đặt tên theo thư mục Drive chứ
-- không theo URL.
function Storage:getStoryDownloadDir(story)
    if story.source_id == "drive_manga" and story.drive_name then
        return require("truyenviet/drive_library").localDir(story.drive_name)
    end
    return self:getDownloadDir(story.source_id, story.url)
end

-- Thư mục trên máy (vd. /sdcard/Books/Manga/...) đã gắn vào truyện online.
-- Story mở từ tìm kiếm/lịch sử không mang offline_dir nên tra Tủ truyện.
function Storage:getLinkedDir(story)
    if type(story) ~= "table" or not story.source_id or not story.url then
        return nil
    end
    local dir = story.offline_dir
    if type(dir) ~= "string" then
        local record = self:getFavorites()[story.source_id .. "|" .. story.url]
        dir = type(record) == "table" and record.offline_dir or nil
    end
    if type(dir) == "string" and dir ~= "" and lfs.attributes(dir, "mode") == "directory" then
        return dir
    end
    return nil
end

function Storage:getStoryDir(source, story)
    local linked = self:getLinkedDir(story)
    if linked then
        return linked
    end
    local story_dir = self:getDownloadDir(source.id, story.url)
    ko_util.makePath(story_dir)
    return story_dir
end

-- Mục lục tự tạo (handmade_toc) KOReader lưu trong sidecar .sdr của một file.
-- Trả về mục lục và đường dẫn sidecar; nil khi không có hoặc thiếu DocSettings.
function Storage.readHandmadeToc(path)
    local ok, DocSettings = pcall(require, "docsettings")
    if not ok or type(DocSettings) ~= "table" or type(DocSettings.findSidecarFile) ~= "function" then
        return nil
    end
    local found, sidecar = pcall(DocSettings.findSidecarFile, DocSettings, path)
    if not found or type(sidecar) ~= "string" then
        return nil
    end
    local read, toc = pcall(function()
        return DocSettings:open(path):readSetting("handmade_toc")
    end)
    if not read or type(toc) ~= "table" then
        return nil, sidecar
    end
    return toc, sidecar
end

-- Các chương có số trong mục lục, theo trang tăng dần; mỗi số chỉ lấy trang
-- đầu tiên. Ít hơn 2 chương thì không coi là tệp trọn bộ.
local function bundleChapters(toc)
    local chapters, seen = {}, {}
    for _, entry in ipairs(toc or {}) do
        local page = type(entry) == "table" and tonumber(entry.page)
        local number = page and Storage.chapterNumber(entry.title)
        if number and not seen[number] then
            seen[number] = true
            table.insert(chapters, { number = number, page = page })
        end
    end
    if #chapters < 2 then
        return nil
    end
    table.sort(chapters, function(left, right)
        return left.page < right.page
    end)
    return chapters
end

-- Danh sách file truyện của một thư mục, nhóm theo số chương. File không có số
-- chương trong tên nhưng có mục lục tự tạo là tệp trọn bộ: các chương trong
-- mục lục được tính là đã tải. Cache theo thời điểm sửa thư mục và sidecar.
local offline_index_cache = {}

local function sidecarsChanged(index)
    for _, sidecar in pairs(index.sidecars) do
        if lfs.attributes(sidecar.path, "modification") ~= sidecar.modified then
            return true
        end
    end
    return false
end

function Storage:getOfflineIndex(dir)
    local modified = type(dir) == "string" and lfs.attributes(dir, "modification")
    if not modified then
        return nil
    end
    local cached = offline_index_cache[dir]
    if cached and cached.modified == modified and not sidecarsChanged(cached) then
        return cached
    end
    local names = {}
    pcall(function()
        for name in lfs.dir(dir) do
            if Storage.isBookFile(name)
                    and lfs.attributes(ffiutil.joinPath(dir, name), "mode") == "file" then
                table.insert(names, name)
            end
        end
    end)
    table.sort(names, function(left, right)
        return Util.naturalCompare(left, right)
    end)
    local index = {
        modified = modified,
        files = names,
        by_number = {},
        bundles = {},
        bundle_by_number = {},
        sidecars = {},
    }
    for _, name in ipairs(names) do
        local number = Storage.chapterNumber(name)
        if number then
            if not index.by_number[number] then
                index.by_number[number] = name
            end
        else
            local toc, sidecar = Storage.readHandmadeToc(ffiutil.joinPath(dir, name))
            if sidecar then
                index.sidecars[name] = {
                    path = sidecar,
                    modified = lfs.attributes(sidecar, "modification"),
                }
            end
            local chapters = bundleChapters(toc)
            if chapters then
                index.bundles[name] = chapters
                for _, chapter in ipairs(chapters) do
                    if not index.bundle_by_number[chapter.number] then
                        index.bundle_by_number[chapter.number] = { file = name, page = chapter.page }
                    end
                end
            end
        end
    end
    offline_index_cache[dir] = index
    return index
end

-- Số chương khác nhau đã có file (lẻ hoặc trong tệp trọn bộ), gộp thư mục
-- plugin và thư mục gắn ngoài.
function Storage:countOfflineChapters(story)
    -- Kho Drive: mỗi file là một tập, không đếm theo số chương.
    if story.source_id == "drive_manga" and story.drive_name then
        return require("truyenviet/drive_library").countLocal(story.drive_name)
    end
    local seen, count = {}, 0
    local function mark(key)
        if not seen[key] then
            seen[key] = true
            count = count + 1
        end
    end
    local function add(dir)
        local index = self:getOfflineIndex(dir)
        for _, name in ipairs(index and index.files or {}) do
            local bundle = index.bundles[name]
            if bundle then
                for _, chapter in ipairs(bundle) do
                    mark("#" .. tostring(chapter.number))
                end
            else
                local number = Storage.chapterNumber(name)
                mark(number and ("#" .. tostring(number)) or name)
            end
        end
    end
    add(self:getDownloadDir(story.source_id, story.url))
    add(self:getLinkedDir(story))
    return count
end

-- Số chương của một chương online: từ leaf URL, không có thì từ tiêu đề.
function Storage.chapterNumberOf(chapter)
    return Storage.chapterNumber(Util.urlLeaf(chapter.url, ""))
        or Storage.chapterNumber(chapter.title)
end
local storyChapterNumber = Storage.chapterNumberOf

-- "Chương N" mới nhất chỉ tăng theo chương thật đã thấy (mục lục vừa làm mới,
-- chương đang đọc); không giảm và không tự đặt cho nguồn chỉ báo "N chương".
-- Trả true khi đổi.
function Storage.raiseLatestChapter(story, chapters)
    local latest = tonumber(story.latest_chapter)
    if not latest or latest <= 0 then
        return false
    end
    local highest = latest
    for _, chapter in ipairs(chapters or {}) do
        local number = storyChapterNumber(chapter)
        if number and number > highest then
            highest = number
        end
    end
    if highest == latest then
        return false
    end
    story.latest_chapter = highest
    return true
end

-- Tệp trọn bộ chứa chương này: đường dẫn và trang đầu chương, hoặc nil.
function Storage:getBundleChapter(source, story, chapter)
    local number = storyChapterNumber(chapter)
    if not number then
        return nil
    end
    for _, dir in ipairs({ self:getDownloadDir(source.id, story.url), self:getLinkedDir(story) or false }) do
        local index = dir and self:getOfflineIndex(dir)
        local entry = index and index.bundle_by_number[number]
        if entry then
            return ffiutil.joinPath(dir, entry.file), entry.page
        end
    end
    return nil
end

-- Số chương của tệp trọn bộ tại một trang (chương cuối có trang đầu <= page).
function Storage:bundleChapterAt(path, page)
    page = tonumber(page)
    if type(path) ~= "string" or not page then
        return nil
    end
    local dir, name = path:match("^(.*)/([^/]+)$")
    local index = dir and self:getOfflineIndex(dir)
    local chapters = index and index.bundles[name]
    local number
    for _, chapter in ipairs(chapters or {}) do
        if chapter.page > page then
            break
        end
        number = chapter.number
    end
    return number
end

local function chapterFileName(source, chapter)
    local extension = source.kind == "comic" and ".cbz" or ".html"
    return Util.urlLeaf(chapter.url, Util.safeName(chapter.title, "chapter")) .. extension
end
Storage.chapterFileName = chapterFileName

-- Truyện có thư mục gắn ngoài: file plugin tự đặt tên -> file của người dùng
-- cùng số chương -> file trong thư mục plugin -> tên plugin trong thư mục gắn
-- ngoài (chương tải mới nằm chung thư mục).
function Storage:getChapterPath(source, story, chapter)
    local filename = chapterFileName(source, chapter)
    local linked = self:getLinkedDir(story)
    if not linked then
        return ffiutil.joinPath(self:getStoryDir(source, story), filename)
    end
    local own_path = ffiutil.joinPath(linked, filename)
    if lfs.attributes(own_path, "mode") == "file" then
        return own_path
    end
    local number = storyChapterNumber(chapter)
    local index = number and self:getOfflineIndex(linked)
    if index and index.by_number[number] then
        return ffiutil.joinPath(linked, index.by_number[number])
    end
    local plugin_path = ffiutil.joinPath(self:getDownloadDir(source.id, story.url), filename)
    if lfs.attributes(plugin_path, "mode") == "file" then
        return plugin_path
    end
    return own_path
end

-- Chương có file riêng (lẻ) trên máy.
function Storage:hasChapterFile(source, story, chapter)
    return lfs.attributes(self:getChapterPath(source, story, chapter), "mode") == "file"
end

-- Có file lẻ hoặc nằm trong tệp trọn bộ: không cần tải lại.
function Storage:isDownloaded(source, story, chapter)
    return self:hasChapterFile(source, story, chapter)
        or self:getBundleChapter(source, story, chapter) ~= nil
end

-- Chỉ xóa file do plugin tải; file của người dùng trong thư mục gắn ngoài
-- (tên khác tên plugin đặt) không bao giờ bị xóa, kể cả khi tự dọn chương cũ.
function Storage:removeDownload(source, story, chapter)
    local path = self:getChapterPath(source, story, chapter)
    local filename = chapterFileName(source, chapter)
    if path:sub(-(#filename + 1)) ~= "/" .. filename then
        return true
    end
    if lfs.attributes(path, "mode") == "file" then
        return os.remove(path)
    end
    return true
end

-- Xóa chương đã nằm trong file gộp, kèm thư mục .sdr của nó (không còn ai đọc
-- tới). .sdr có đánh dấu hay ghi chú của người đọc thì giữ lại.
function Storage:removeMergedChapter(path)
    local sidecar
    pcall(function()
        local DocSettings = require("docsettings")
        if not DocSettings:findSidecarFile(path) then return end
        -- Mở khi file còn đó: vị trí sidecar kiểu "hash" tính từ nội dung file.
        local settings = DocSettings:open(path)
        for _, key in ipairs({ "annotations", "bookmarks", "highlight" }) do
            local value = settings:readSetting(key)
            if type(value) == "table" and next(value) then return end
        end
        local summary = settings:readSetting("summary")
        if type(summary) == "table" and summary.note and summary.note ~= "" then return end
        sidecar = settings
    end)
    if not os.remove(path) then return false end
    if sidecar then pcall(sidecar.purge, sidecar) end
    return true
end

function Storage:removeAllDownloads()
    local path = self:getRootDir()
    if lfs.attributes(path, "mode") ~= "directory" then return true end

    local function rmdir_recursive(dir_path)
        for file in lfs.dir(dir_path) do
            if file ~= "." and file ~= ".." then
                local full_path = dir_path .. "/" .. file
                if lfs.attributes(full_path, "mode") == "directory" then
                    rmdir_recursive(full_path)
                else
                    os.remove(full_path)
                end
            end
        end
        lfs.rmdir(dir_path)
    end

    local ok, err = pcall(rmdir_recursive, path)
    -- Recreate the root directory after deletion
    lfs.mkdir(path)
    return ok, err
end

function Storage:getFavorites()
    self:initialize()
    local favorites = self.settings:readSetting("favorites", {})
    return type(favorites) == "table" and favorites or {}
end

function Storage:isFavorite(story)
    if not story or not story.source_id or not story.url then return false end
    return self:getFavorites()[story.source_id .. "|" .. story.url] ~= nil
end

local function favoriteRecord(story)
    return {
        source_id = story.source_id,
        title = story.title,
        url = story.url,
        cover_url = story.cover_url,
        kind = story.kind,
        details = story.details,
        offline_dir = story.offline_dir,
        latest_chapter = story.latest_chapter,
        chapter_count = story.chapter_count,
        completed = story.completed,
        meta_time = story.meta_time,
        cover_source_id = story.cover_source_id,
        cover_found = story.cover_found,
        cover_time = story.cover_time,
        partial_md5 = story.partial_md5,
        -- Tên thư mục trên Drive của bộ thuộc Kho Drive.
        drive_name = story.drive_name,
    }
end

-- Trường chỉ Tủ truyện biết: story mở từ tìm kiếm/lịch sử không có nên giữ
-- giá trị cũ thay vì xóa.
local KEPT_FAVORITE_FIELDS = {
    "offline_dir", "latest_chapter", "chapter_count", "completed", "meta_time",
    "cover_source_id", "cover_found", "cover_time", "details", "partial_md5",
    "drive_name",
}

-- So sánh sâu hai giá trị thuần (bảng so theo từng khóa).
local function sameValue(left, right)
    if left == right then
        return true
    end
    if type(left) ~= "table" or type(right) ~= "table" then
        return false
    end
    for key, value in pairs(left) do
        if not sameValue(value, right[key]) then
            return false
        end
    end
    for key in pairs(right) do
        if left[key] == nil then
            return false
        end
    end
    return true
end

-- Số chương người dùng đã thấy, chỉ Storage ghi: không lấy từ story truyền vào
-- (bản chụp ở Lịch sử đọc có thể đã cũ). Mục mới thêm coi như đã thấy hết;
-- mục cũ chưa có thì lấy số trước lần cập nhật này, để chương vừa xuất hiện
-- được tính là mới. Số chương giảm (nguồn đánh số lại) thì hạ theo.
local SEEN_FIELDS = { latest_chapter = "seen_latest", chapter_count = "seen_count" }

local function keepSeen(record, previous, mark_seen)
    for field, seen_field in pairs(SEEN_FIELDS) do
        local seen
        if mark_seen or type(previous) ~= "table" then
            seen = record[field]
        elseif previous[seen_field] ~= nil then
            seen = previous[seen_field]
        else
            seen = previous[field]
        end
        local current = tonumber(record[field])
        if current and tonumber(seen) and tonumber(seen) > current then
            seen = record[field]
        end
        record[seen_field] = seen
    end
end

-- Số chương mới so với lần cuối người dùng mở truyện (0 nếu không rõ).
-- Ưu tiên "Chương N"; nguồn chỉ báo tổng số chương thì so tổng.
function Storage.newChapterCount(story)
    if type(story) ~= "table" then
        return 0
    end
    local latest, seen = tonumber(story.latest_chapter), tonumber(story.seen_latest)
    if latest and seen then
        if latest > seen then
            return math.max(1, math.floor(latest) - math.floor(seen))
        end
        return 0
    end
    local count, seen_count = tonumber(story.chapter_count), tonumber(story.seen_count)
    if count and seen_count and count > seen_count then
        return math.floor(count - seen_count)
    end
    return 0
end

-- mark_seen: người dùng vừa mở mục lục truyện, mọi chương hiện có là đã thấy.
function Storage:addFavorite(story, mark_seen)
    local favorites = copyTable(self:getFavorites())
    local key = story.source_id .. "|" .. story.url
    local previous = favorites[key]
    local record = favoriteRecord(story)
    if type(previous) == "table" then
        for _, field in ipairs(KEPT_FAVORITE_FIELDS) do
            if record[field] == nil then
                record[field] = previous[field]
            end
        end
        -- Bìa lớn đã tìm được không bị thay bằng ảnh nhỏ của trang tìm kiếm
        if previous.cover_found and not story.cover_found then
            record.cover_url = previous.cover_url
            record.cover_source_id = previous.cover_source_id
        end
    end
    keepSeen(record, previous, mark_seen)
    -- Mở lại truyện không đổi gì thì khỏi ghi lại cả file settings.
    if sameValue(record, previous) then
        return true
    end
    favorites[key] = record
    return persistSetting(self, "favorites", favorites)
end

-- Ghi nhiều bản ghi Tủ truyện trong một lần flush. Chỉ thêm/cập nhật.
function Storage:mergeFavorites(records)
    local favorites = copyTable(self:getFavorites())
    for _, record in ipairs(records or {}) do
        local key = record.source_id .. "|" .. record.url
        local stored = favoriteRecord(record)
        keepSeen(stored, favorites[key])
        favorites[key] = stored
    end
    return persistSetting(self, "favorites", favorites)
end

function Storage:updateFavorite(story)
    if self:isFavorite(story) then
        return self:addFavorite(story)
    end
    return true
end

-- Mở mục lục một truyện trong Tủ truyện: bỏ dấu chương mới của truyện đó.
function Storage:markFavoriteSeen(story)
    if story and story.new_chapters then
        story.new_chapters = 0
    end
    if self:isFavorite(story) then
        return self:addFavorite(story, true)
    end
    return true
end

-- Số truyện trong Tủ truyện đang có chương mới.
function Storage:countFavoritesWithNewChapters()
    local count = 0
    for _, story in pairs(self:getFavorites()) do
        if Storage.newChapterCount(story) > 0 then
            count = count + 1
        end
    end
    return count
end

-- Vị trí đọc các tập trên Kho Drive (xem drive_progress.lua). Trả về chính bảng
-- đang giữ trong bộ nhớ: lật trang chỉ sửa bảng, saveDrivePositions mới ghi đĩa.
function Storage:getDrivePositions()
    self:initialize()
    local positions = self.settings:readSetting("drive_positions", {})
    if type(positions) ~= "table" then
        positions = {}
        self.settings:saveSetting("drive_positions", positions)
    end
    return positions
end

function Storage:saveDrivePositions()
    return persistSetting(self, "drive_positions", self:getDrivePositions())
end

local DRIVE_SOURCE = "drive_manga"

-- Người dùng tự bỏ bộ Drive khỏi Tủ truyện: lần đọc sau không hỏi thêm lại nữa.
local function rememberShelfRemoval(self, story)
    if story.source_id == DRIVE_SOURCE and type(story.url) == "string" then
        local positions = self:getDrivePositions()
        positions[story.url] = type(positions[story.url]) == "table" and positions[story.url] or {}
        positions[story.url].asked = true
    end
end

function Storage:removeFavorite(story)
    return self:removeFavorites({ story })
end

-- Xóa nhiều mục khỏi Tủ truyện trong một lần lưu.
function Storage:removeFavorites(stories)
    local favorites = copyTable(self:getFavorites())
    for _, story in ipairs(stories or {}) do
        favorites[story.source_id .. "|" .. story.url] = nil
        rememberShelfRemoval(self, story)
    end
    return persistSetting(self, "favorites", favorites)
end

-- Xóa tất cả file đã tải của một truyện (dùng cho xóa hết)
local function deleteStoryDownloads(self, story_record)
    local story_dir = self:getStoryDownloadDir(story_record)
    if lfs.attributes(story_dir, "mode") ~= "directory" then return end
    local function rmdir(dir)
        for file in lfs.dir(dir) do
            if file ~= "." and file ~= ".." then
                local fp = dir .. "/" .. file
                if lfs.attributes(fp, "mode") == "directory" then
                    rmdir(fp)
                else
                    os.remove(fp)
                end
            end
        end
        lfs.rmdir(dir)
    end
    pcall(rmdir, story_dir)
end

function Storage:clearAllFavorites(with_downloads)
    self:initialize()
    for _, story in pairs(self:getFavorites()) do
        if type(story) == "table" then
            if with_downloads then
                pcall(deleteStoryDownloads, self, story)
            end
            rememberShelfRemoval(self, story)
        end
    end
    return persistSetting(self, "favorites", {})
end

function Storage:listFavorites()
    local result = {}
    for _, story in pairs(self:getFavorites()) do
        if type(story) == "table"
                and type(story.title) == "string"
                and type(story.url) == "string"
                and type(story.source_id) == "string" then
            -- Bản sao: trường hiển thị gắn thêm (số chương đã tải, bìa) không
            -- được lẫn vào bản ghi lưu trong settings.
            table.insert(result, copyTable(story))
        end
    end
    table.sort(result, function(left, right)
        return left.title:lower() < right.title:lower()
    end)
    return result
end

function Storage:getHistory()
    self:initialize()
    local history = self.settings:readSetting("history", {})
    if type(history) ~= "table" then
        return {}
    end

    local valid_history = {}
    for _, item in ipairs(history) do
        if type(item) == "table"
                and type(item.story) == "table"
                and type(item.story.source_id) == "string"
                and type(item.story.title) == "string"
                and type(item.story.url) == "string"
                and type(item.chapter) == "table"
                and type(item.chapter.title) == "string"
                and type(item.chapter.url) == "string" then
            table.insert(valid_history, item)
        end
    end
    return valid_history
end

function Storage:saveHistory(story, chapter)
    local history = copyTable(self:getHistory())
    local existing_idx
    for i, item in ipairs(history) do
        if item.story.source_id == story.source_id and item.story.url == story.url then
            existing_idx = i
            break
        end
    end
    if existing_idx then
        table.remove(history, existing_idx)
    end
    if Storage.raiseLatestChapter(story, { chapter }) then
        self:updateFavorite(story)
    end
    
    local clean_story = favoriteRecord(story)
    table.insert(history, 1, {
        story = clean_story,
        chapter = {
            title = chapter.title,
            url = chapter.url,
        },
        time = os.time(),
    })
    
    while #history > 100 do
        table.remove(history)
    end
    
    return persistSetting(self, "history", history)
end

function Storage:removeHistory(story)
    local history = copyTable(self:getHistory())
    local existing_idx
    for i, item in ipairs(history) do
        if item.story.source_id == story.source_id and item.story.url == story.url then
            existing_idx = i
            break
        end
    end
    if story.source_id == DRIVE_SOURCE then
        self:getDrivePositions()[story.url] = nil
    end
    if existing_idx then
        table.remove(history, existing_idx)
        return persistSetting(self, "history", history)
    end
    return true
end

-- Sửa bản ghi Tủ truyện và Lịch sử đọc, mỗi loại một lần lưu.
-- edit(record) trả về bản sao đã sửa, hoặc nil khi giữ nguyên;
-- edit_chapter(chapter, story) tương tự cho chương của mục lịch sử.
-- Trả về số bản ghi đã sửa.
function Storage:rewriteRecords(edit, edit_chapter)
    local changed = 0
    local favorites, moved = {}, {}
    for key, record in pairs(self:getFavorites()) do
        local new_record = type(record) == "table" and edit(record) or nil
        if new_record then
            table.insert(moved, new_record)
        else
            favorites[key] = record
        end
    end
    -- Bản ghi dời tới chỗ đã có mục khác: giữ bản dời (còn bìa, md5...).
    for _, record in ipairs(moved) do
        favorites[record.source_id .. "|" .. record.url] = record
    end
    if #moved > 0 then
        local ok, err = persistSetting(self, "favorites", favorites)
        if not ok then
            return nil, err
        end
        changed = changed + #moved
    end

    local history, seen, history_changed = {}, {}, false
    for _, item in ipairs(self:getHistory()) do
        local story = edit(item.story)
        local chapter = edit_chapter and edit_chapter(item.chapter, story or item.story)
        if story or chapter then
            item = copyTable(item)
            item.story = story or item.story
            item.chapter = chapter or item.chapter
            history_changed = true
            changed = changed + 1
        end
        -- Hai mục trùng sau khi dời: giữ mục mới đọc hơn (đứng trước).
        local key = item.story.source_id .. "|" .. item.story.url
        if seen[key] then
            history_changed = true
        else
            seen[key] = true
            table.insert(history, item)
        end
    end
    if history_changed then
        local ok, err = persistSetting(self, "history", history)
        if not ok then
            return nil, err
        end
    end
    return changed
end

function Storage:clearAllHistory(with_downloads)
    self:initialize()
    if with_downloads then
        for _, item in ipairs(self:getHistory()) do
            if type(item) == "table" and type(item.story) == "table" then
                pcall(deleteStoryDownloads, self, item.story)
            end
        end
    end
    self.settings:saveSetting("drive_positions", {})
    return persistSetting(self, "history", {})
end

-- Ebook storage methods for TVE-4U and Dilib sources

function Storage:getEbookDir(source, book)
    self:initialize()
    local source_dir = ffiutil.joinPath(self.root_dir, source.id)
    local book_slug = Util.urlLeaf(book.url, Util.safeName(book.title, "book"))
    local book_dir = ffiutil.joinPath(source_dir, book_slug)
    ko_util.makePath(book_dir)
    return book_dir
end

function Storage:getEbookPath(source, book, filename)
    return ffiutil.joinPath(self:getEbookDir(source, book), Util.safeName(filename, "file"))
end

function Storage:isEbookDownloaded(source, book, filename)
    local path = self:getEbookPath(source, book, filename)
    return lfs.attributes(path, "mode") == "file", path
end

-- Địa chỉ máy chủ Kho truyện Drive do người dùng nhập ("" = chưa đặt).
function Storage:getDriveServer()
    self:initialize()
    return self.settings:readSetting("drive_library_url") or ""
end

function Storage:setDriveServer(url)
    self:initialize()
    return persistSetting(self, "drive_library_url", tostring(url or ""))
end

function Storage:getGDriveDir()
    self:initialize()
    local path = ffiutil.joinPath(self.root_dir, "gdrive")
    ko_util.makePath(path)
    return path
end

function Storage:isPrefetchEnabled()
    self:initialize()
    return self.settings:readSetting("prefetch_enabled", true) == true
end

function Storage:setPrefetchEnabled(enabled)
    self:initialize()
    return persistSetting(self, "prefetch_enabled", enabled == true)
end

function Storage:getPrefetchCount()
    self:initialize()
    return tonumber(self.settings:readSetting("prefetch_count", 3)) or 3
end

function Storage:setPrefetchCount(count)
    self:initialize()
    return persistSetting(self, "prefetch_count", tonumber(count) or 3)
end

function Storage:isAutoPurgeEnabled()
    self:initialize()
    return self.settings:readSetting("auto_purge_enabled", true) == true
end

function Storage:setAutoPurgeEnabled(enabled)
    self:initialize()
    return persistSetting(self, "auto_purge_enabled", enabled == true)
end

function Storage:isNewChapterCheckEnabled()
    self:initialize()
    return self.settings:readSetting("new_chapter_check", true) == true
end

function Storage:setNewChapterCheckEnabled(enabled)
    self:initialize()
    return persistSetting(self, "new_chapter_check", enabled == true)
end

function Storage:getNewChapterCheckTime()
    self:initialize()
    return tonumber(self.settings:readSetting("new_chapter_check_time", 0)) or 0
end

function Storage:setNewChapterCheckTime(time)
    self:initialize()
    return persistSetting(self, "new_chapter_check_time", tonumber(time) or 0)
end

function Storage:isOpenOnStartEnabled()
    self:initialize()
    return self.settings:readSetting("open_on_start", false) == true
end

function Storage:setOpenOnStartEnabled(enabled)
    self:initialize()
    return persistSetting(self, "open_on_start", enabled == true)
end

function Storage:getPurgeDistance()
    self:initialize()
    return tonumber(self.settings:readSetting("purge_distance", 5)) or 5
end

function Storage:setPurgeDistance(distance)
    self:initialize()
    return persistSetting(self, "purge_distance", tonumber(distance) or 5)
end

-- ============ Quản lý Cập nhật OTA (OTA Update Settings) ============

function Storage:isAutoUpdateCheckEnabled()
    self:initialize()
    return self.settings:readSetting("ota_auto_check", true) == true
end

function Storage:setAutoUpdateCheckEnabled(enabled)
    self:initialize()
    return persistSetting(self, "ota_auto_check", enabled == true)
end

function Storage:getLastUpdateCheckTime()
    self:initialize()
    return tonumber(self.settings:readSetting("ota_last_check_time", 0)) or 0
end

function Storage:setLastUpdateCheckTime(timestamp)
    self:initialize()
    return persistSetting(self, "ota_last_check_time", tonumber(timestamp) or os.time())
end

function Storage:getUpdateCheckFrequency()
    self:initialize()
    return tonumber(self.settings:readSetting("ota_check_frequency", 86400)) or 86400
end

function Storage:setUpdateCheckFrequency(freq)
    self:initialize()
    return persistSetting(self, "ota_check_frequency", tonumber(freq) or 86400)
end

function Storage:getIgnoredUpdateVersion()
    self:initialize()
    return self.settings:readSetting("ota_ignored_version", "")
end

function Storage:setIgnoredUpdateVersion(ver)
    self:initialize()
    return persistSetting(self, "ota_ignored_version", tostring(ver or ""))
end

-- Quản lý File Đã Tải (Downloaded Files Management)

function Storage:listDownloadedStories()
    self:initialize()
    local result = {}
    local path = self.root_dir
    if lfs.attributes(path, "mode") ~= "directory" then return result end

    for source_id in lfs.dir(path) do
        if source_id ~= "." and source_id ~= ".." and source_id ~= "cache" and source_id ~= "custom_sources" then
            local source_dir = ffiutil.joinPath(path, source_id)
            if lfs.attributes(source_dir, "mode") == "directory" then
                for story_slug in lfs.dir(source_dir) do
                    if story_slug ~= "." and story_slug ~= ".." then
                        local story_dir = ffiutil.joinPath(source_dir, story_slug)
                        if lfs.attributes(story_dir, "mode") == "directory" then
                            local chapter_count = 0
                            local total_bytes = 0
                            for file in lfs.dir(story_dir) do
                                if file ~= "." and file ~= ".." and not file:find("%.part$") then
                                    local fp = ffiutil.joinPath(story_dir, file)
                                    local attr = lfs.attributes(fp)
                                    if attr and attr.mode == "file" then
                                        chapter_count = chapter_count + 1
                                        total_bytes = total_bytes + (attr.size or 0)
                                    end
                                end
                            end
                            if chapter_count > 0 then
                                table.insert(result, {
                                    source_id = source_id,
                                    story_slug = story_slug,
                                    dir_path = story_dir,
                                    chapter_count = chapter_count,
                                    total_bytes = total_bytes,
                                })
                            end
                        end
                    end
                end
            end
        end
    end
    return result
end

-- Đuôi file chương đã tải. Chỉ file chữ mới gộp được thành EPUB/HTML.
local TEXT_CHAPTER_EXTENSIONS = { html = true, htm = true, txt = true }
local BOOK_CHAPTER_EXTENSIONS = {
    azw3 = true, cbr = true, cbz = true, djvu = true,
    epub = true, fb2 = true, mobi = true, pdf = true,
}

function Storage:listDownloadedChapters(source, story)
    local dir = self:getStoryDir(source, story)
    local chapters = {}
    -- Kho Drive lưu nguyên file gốc (pdf, cbz, zip...), không phải chương html.
    local any_file = source.id == "drive_manga"
    if lfs.attributes(dir, "mode") == "directory" then
        for file in lfs.dir(dir) do
            if file ~= "." and file ~= ".." and not file:find("%.part$") then
                local lower_f = file:lower()
                local extension = lower_f:match("%.([^%.]+)$") or ""
                local is_text = TEXT_CHAPTER_EXTENSIONS[extension] == true
                if any_file
                    or ((is_text or BOOK_CHAPTER_EXTENSIONS[extension]) and not lower_f:find("^cover%.")) then
                    local fp = ffiutil.joinPath(dir, file)
                    local attr = lfs.attributes(fp)
                    if attr and attr.mode == "file" then
                        table.insert(chapters, {
                            filename = file,
                            path = fp,
                            size = attr.size,
                            is_text = is_text,
                        })
                    end
                end
            end
        end
    end
    table.sort(chapters, function(a, b) return Util.naturalCompare(a.filename, b.filename) end)
    return chapters
end

function Storage:deleteChapters(source, story, chapter_filenames)
    local dir = self:getStoryDir(source, story)
    local count = 0
    for _, fname in ipairs(chapter_filenames or {}) do
        local fp = ffiutil.joinPath(dir, fname)
        if lfs.attributes(fp, "mode") == "file" then
            if os.remove(fp) then
                count = count + 1
            end
        end
    end
    return count
end

function Storage:removeStoryDirIfOnlyCover(dir)
    local covers = {}
    for file in lfs.dir(dir) do
        if file ~= "." and file ~= ".." then
            if not file:lower():find("^cover%.") then
                return
            end
            covers[#covers + 1] = ffiutil.joinPath(dir, file)
        end
    end
    for _, path in ipairs(covers) do
        os.remove(path)
    end
    lfs.rmdir(dir)
end

function Storage:mergeChapters(source, story, options)
    options = options or {}
    local format = (options.format == "html") and "html" or "epub"
    local include_cover = options.include_cover ~= false
    local include_toc = options.include_toc ~= false
    local delete_source_files = options.delete_source_files == true

    local ok, res, err_msg, chapters, summary = pcall(function()
        local dir = self:getStoryDir(source, story)
        local all_chapters = self:listDownloadedChapters(source, story)
        local chapters = {}
        for _, chapter in ipairs(all_chapters) do
            if chapter.is_text then
                chapters[#chapters + 1] = chapter
            end
        end
        if #chapters == 0 then
            return nil, "Không có chương chữ nào để gộp (CBZ gộp riêng, PDF không gộp được)"
        end

        local raw_name = options.output_filename
        if not raw_name or raw_name == "" then
            raw_name = Util.safeName(story.title or story.url, "story") .. "_gop"
        else
            raw_name = Util.safeName(raw_name, "story")
        end

        local output_filename = raw_name .. "." .. format
        local output_path = ffiutil.joinPath(self:getRootDir(), output_filename)
        -- Ghi vào file tạm: gộp lỗi giữa chừng không để lại file hỏng và không
        -- xóa nhầm bản gộp cũ hay chương gốc.
        local temp_path = output_path .. ".part"

        -- 1. Tìm ảnh bìa trong cache hoặc thư mục truyện (nếu include_cover = true)
        local cover = nil
        if include_cover then
            local cover_path = nil
            pcall(function()
                local CoverCache = require("truyenviet/cover_cache")
                cover_path = CoverCache:get(story)
            end)

            if not cover_path and lfs.attributes(dir, "mode") == "directory" then
                for _, ext in ipairs({"jpg", "png", "webp", "jpeg"}) do
                    local p = ffiutil.joinPath(dir, "cover." .. ext)
                    if lfs.attributes(p, "mode") == "file" then
                        cover_path = p
                        break
                    end
                end
            end

            if cover_path then
                local img_f = io.open(cover_path, "rb")
                if img_f then
                    local data = img_f:read("*a")
                    img_f:close()
                    if data and #data > 0 then
                        local extension = (cover_path:lower():match("%.([^%./]+)$")) or "jpg"
                        if extension == "jpeg" then
                            extension = "jpg"
                        end
                        cover = { data = data, extension = extension }
                    end
                end
            end
        end

        -- 2. Bóc tách danh sách tiêu đề & nội dung các chương
        local chapter_data = {}
        for i, chap in ipairs(chapters) do
            local f = io.open(chap.path, "r")
            if f then
                local content = f:read("*a")
                f:close()
                if content then
                    local title = content:match("<title>(.-)</title>")
                        or content:match("<h[12][^>]*>(.-)</h[12]>")
                        or chap.filename:gsub("%.html$", ""):gsub("^%d+_%d+_", "")
                    title = Util.decodeHtml(Util.stripTags(title or ""))
                    if title == "" then
                        title = "Chương " .. i
                    end

                    local body = content:match("<body[^>]*>([%s%S]-)</body>") or content
                    table.insert(chapter_data, {
                        index = i,
                        title = title,
                        body = body,
                        path = chap.path,
                    })
                end
            end
        end

        -- Sắp xếp chương theo thứ tự tự nhiên (Natural Sort Order: 1, 2, 3... 9, 10, 11...)
        table.sort(chapter_data, function(a, b)
            return Util.naturalCompare(a.title or a.path, b.title or b.path)
        end)
        for idx, item in ipairs(chapter_data) do
            item.index = idx
        end


        if #chapter_data == 0 then
            return nil, "Không đọc được chương nào để gộp"
        end

        -- 3. Ghi file gộp
        if format == "epub" then
            local written, write_err = require("truyenviet/epub_writer").write(temp_path, {
                title = story.title or "Truyện",
                identifier = raw_name .. "-" .. os.time(),
                chapters = chapter_data,
                include_cover = include_cover,
                include_toc = include_toc,
                cover = cover,
            })
            if not written then
                return nil, write_err
            end
        else
            local out_file, err = io.open(temp_path, "w")
            if not out_file then
                return nil, "Không thể tạo file gộp: " .. tostring(err)
            end

            out_file:write("<!DOCTYPE html>\n<html>\n<head>\n<meta charset=\"utf-8\">\n")
            out_file:write("<title>" .. Util.encodeHtml(story.title or "Truyện") .. "</title>\n")
            out_file:write("<style>\n")
            out_file:write("  body { font-family: sans-serif; margin: 0; padding: 20px; line-height: 1.6; }\n")
            out_file:write("  .cover-box { text-align: center; page-break-after: always; padding: 20px 0; }\n")
            out_file:write("  .cover-box img { max-width: 100%; max-height: 85vh; height: auto; border-radius: 6px; box-shadow: 0 4px 12px rgba(0,0,0,0.2); }\n")
            out_file:write("  .story-main-title { text-align: center; margin-top: 15px; font-size: 2em; }\n")
            out_file:write("  .toc-box { page-break-after: always; padding: 10px 0; }\n")
            out_file:write("  .toc-title { text-align: center; border-bottom: 2px solid #333; padding-bottom: 8px; margin-bottom: 20px; font-size: 1.6em; }\n")
            out_file:write("  .toc-list { list-style-type: none; padding-left: 0; line-height: 2.2; }\n")
            out_file:write("  .toc-item { border-bottom: 1px dashed #ddd; padding: 6px 0; }\n")
            out_file:write("  .toc-item a { text-decoration: none; color: #1a0dab; font-size: 1.1em; display: block; }\n")
            out_file:write("  .chapter-block { page-break-before: always; padding-top: 15px; }\n")
            out_file:write("</style>\n</head>\n<body>\n")

            -- TRANG BÌA (COVER PAGE)
            if include_cover then
                out_file:write("<div class=\"cover-box\">\n")
                local ok_mime, mime = pcall(require, "mime")
                if cover and ok_mime and type(mime.b64) == "function" then
                    local mime_type = cover.extension == "jpg" and "image/jpeg" or "image/" .. cover.extension
                    out_file:write("  <img src=\"data:" .. mime_type .. ";base64," .. mime.b64(cover.data) .. "\" alt=\"Cover\" />\n")
                end
                out_file:write("  <h1 class=\"story-main-title\">" .. Util.encodeHtml(story.title or "Truyện") .. "</h1>\n")
                out_file:write("</div>\n")
            end

            -- MỤC LỤC TRUYỆN (TABLE OF CONTENTS)
            if include_toc then
                out_file:write("<div class=\"toc-box\">\n")
                out_file:write("  <h2 class=\"toc-title\">MỤC LỤC TRUYỆN</h2>\n")
                out_file:write("  <ul class=\"toc-list\">\n")
                for _, item in ipairs(chapter_data) do
                    out_file:write("    <li class=\"toc-item\"><a href=\"#chap_" .. item.index .. "\">" .. Util.encodeHtml(item.title) .. "</a></li>\n")
                end
                out_file:write("  </ul>\n")
                out_file:write("</div>\n")
            end

            -- NỘI DUNG CÁC CHƯƠNG TRUYỆN
            for _, item in ipairs(chapter_data) do
                out_file:write("<div id=\"chap_" .. item.index .. "\" class=\"chapter-block\">\n")
                out_file:write(item.body .. "\n")
                out_file:write("</div>\n")
            end

            local flushed, write_err = out_file:write("</body>\n</html>\n")
            local closed, close_err = out_file:close()
            if not flushed or not closed then
                os.remove(temp_path)
                return nil, "Không thể ghi file gộp: " .. tostring(write_err or close_err)
            end
        end

        local renamed, rename_err = os.rename(temp_path, output_path)
        if not renamed then
            os.remove(temp_path)
            return nil, "Không thể lưu file gộp: " .. tostring(rename_err)
        end

        -- 4. Chỉ xóa đúng những chương đã nằm trong file gộp (CBZ/PDF và file
        -- không đọc được vẫn còn). Không bao giờ xóa trong thư mục gắn ngoài.
        local deleted = 0
        if delete_source_files and not self:getLinkedDir(story) then
            for _, item in ipairs(chapter_data) do
                if self:removeMergedChapter(item.path) then
                    deleted = deleted + 1
                end
            end
            self:removeStoryDirIfOnlyCover(dir)
        end

        return output_path, nil, chapters, {
            merged = #chapter_data,
            deleted = deleted,
            skipped = #all_chapters - #chapters,
        }
    end)

    if ok then
        return res, err_msg, chapters, summary
    else
        return nil, tostring(res)
    end
end

-- Chương ảnh: gộp thành các tập CBZ trong thư mục tải của truyện (không bao giờ
-- ghi hay xóa trong thư mục gắn ngoài).
function Storage:mergeComics(source, story, options)
    options = options or {}
    local ok, result, err = pcall(function()
        local name = options.output_filename
        if not name or name == "" then
            name = (story.title or story.url or "story") .. "_gop"
        end
        return require("truyenviet/comic_merger").merge{
            files = self:listDownloadedChapters(source, story),
            dest_dir = self:getDownloadDir(source.id, story.url),
            name = Util.safeName(name, "story"),
            delete_source = options.delete_source_files == true and not self:getLinkedDir(story),
            volume_bytes = options.volume_bytes,
        }
    end)
    if ok then
        return result, err
    end
    return nil, tostring(result)
end

function Storage:mergeChaptersToEpub(source, story, output_path)
    return self:mergeChapters(source, story, {
        format = "epub",
        include_cover = true,
        include_toc = true,
        output_filename = output_path,
        delete_source_files = false,
    })
end

return Storage



