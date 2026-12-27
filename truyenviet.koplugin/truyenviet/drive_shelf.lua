-- Bộ truyện của Kho Drive nằm trong Tủ truyện: chỉ lưu tên bộ, số file và bìa,
-- không tải file truyện nào. Bìa là ảnh nhỏ máy chủ kho tạo sẵn.
local AsyncPool = require("truyenviet/async_pool")
local CoverCache = require("truyenviet/cover_cache")
local DriveLibrary = require("truyenviet/drive_library")
local Storage = require("truyenviet/storage")

local DriveShelf = {
    source_name = "Kho Drive",
    max_cover_fetch = 10,
    cover_concurrency = 4,
    cover_deadline = 15,
}

local URL_PREFIX = "drive://"
local COVER_PREFIX = "drive://cover/"
local SYNC_FIELDS = { "drive_name", "title", "chapter_count", "completed", "cover_url", "cover_found" }

function DriveShelf.isDrive(story)
    return type(story) == "table" and story.source_id == DriveLibrary.source_id
end

-- Khóa của bộ là mã thư mục Drive (không đổi khi đổi tên); danh mục cũ chưa có
-- mã thì dùng tên.
function DriveShelf.seriesUrl(series)
    return URL_PREFIX .. (series.i or series.n)
end

function DriveShelf.story(series)
    local title = DriveLibrary.splitName(series.n)
    local cover_url = series.c and (COVER_PREFIX .. series.c) or nil
    return {
        source_id = DriveLibrary.source_id,
        url = DriveShelf.seriesUrl(series),
        title = title,
        drive_name = series.n,
        kind = "drive",
        chapter_count = #(series.f or {}),
        completed = DriveLibrary.isComplete(series.n),
        cover_url = cover_url,
        cover_found = cover_url and true or nil,
    }
end

-- Mục Tủ truyện của một bộ trong danh mục, nil nếu chưa thêm.
function DriveShelf.findFavorite(series)
    local url = DriveShelf.seriesUrl(series)
    local by_name
    for _, record in pairs(Storage:getFavorites()) do
        if DriveShelf.isDrive(record) then
            if record.url == url then
                return record
            end
            if record.drive_name == series.n then
                by_name = record
            end
        end
    end
    return by_name
end

-- Bộ trong danh mục ứng với một mục Tủ truyện: theo mã, không có thì theo tên.
function DriveShelf.findSeries(index, story)
    local id = tostring(story.url or ""):sub(#URL_PREFIX + 1)
    local by_name
    for _, series in ipairs(index and index.series or {}) do
        if series.i == id then
            return series
        end
        if series.n == story.drive_name or series.n == id then
            by_name = series
        end
    end
    return by_name
end

-- Cập nhật mục Tủ truyện theo danh mục mới (đổi tên thư mục, thêm tập, có bìa).
-- Trả về số mục đã đổi.
function DriveShelf.sync(index, favorites)
    local changed = {}
    for _, favorite in ipairs(favorites or {}) do
        local series = DriveShelf.isDrive(favorite) and DriveShelf.findSeries(index, favorite)
        if series then
            local fresh = DriveShelf.story(series)
            -- Chỉ cập nhật mục đang có, không tự thêm vào Tủ truyện.
            local stored = Storage:getFavorites()[favorite.source_id .. "|" .. favorite.url]
            local record
            for _, field in ipairs(stored and SYNC_FIELDS or {}) do
                if fresh[field] ~= nil and fresh[field] ~= stored[field] then
                    if not record then
                        record = {}
                        for key, value in pairs(stored) do
                            record[key] = value
                        end
                    end
                    record[field] = fresh[field]
                end
            end
            if record then
                changed[#changed + 1] = record
            end
        end
    end
    if #changed > 0 then
        Storage:mergeFavorites(changed)
    end
    return #changed
end

-- Tải ảnh bìa nhỏ từ máy chủ kho vào cache; nil nếu bộ này chưa có bìa hoặc
-- không tải được.
function DriveShelf.fetchCover(server, story)
    local cached = CoverCache:get(story)
    if cached then
        return cached
    end
    local file = tostring(story.cover_url or ""):match("^drive://cover/([%w_%-]+%.jpg)$")
    if not file or not server then
        return nil
    end
    local source = {
        id = DriveLibrary.source_id,
        getCoverHeaders = function()
            return {}
        end,
    }
    local path
    local function download()
        local ok, result = pcall(CoverCache.download, CoverCache, story, source, {
            url = server .. "/index/covers/" .. file,
            -- Máy chủ không tới được thì bỏ qua nhanh; curl không có giới hạn giờ.
            opts = { timeout = 8, max_retries = 0, no_curl = true },
        })
        path = ok and result or nil
    end
    -- CoverCache tải bất đồng bộ nên phải chạy trong luồng của AsyncPool; gọi
    -- thẳng từ nút bấm thì Copas báo lỗi và không có bìa.
    if AsyncPool.inPoolThread() then
        download()
    else
        AsyncPool.run({ download }, { deadline = DriveShelf.cover_deadline })
    end
    return path
end

-- Đường dẫn bìa đã có trong cache của một bộ trong danh mục, nil nếu chưa có.
function DriveShelf.cachedCover(series)
    if not series.c then
        return nil
    end
    return CoverCache:get({ cover_url = COVER_PREFIX .. series.c })
end

-- Các bộ có bìa trên máy chủ mà máy chưa có. tried ghi các bộ đã đưa ra một
-- lần trong màn hình này, để bìa tải lỗi không bị thử lại liên tục.
function DriveShelf.missingCovers(series_list, tried)
    local missing = {}
    for _, series in ipairs(series_list) do
        if series.c and not tried[series] and not DriveShelf.cachedCover(series) then
            tried[series] = true
            missing[#missing + 1] = series
        end
    end
    return missing
end

-- Tải bìa cho các bộ đang hiện trên màn hình; trả về số bìa tải được.
function DriveShelf.fetchSeriesCovers(server, series_list)
    local stories = {}
    for index, series in ipairs(series_list) do
        stories[index] = DriveShelf.story(series)
    end
    DriveShelf.fetchCovers(server, stories)
    local fetched = 0
    for _, story in ipairs(stories) do
        if story.cover_path then
            fetched = fetched + 1
        end
    end
    return fetched
end

-- Gắn cover_path cho các mục còn thiếu bìa, tối đa max_cover_fetch ảnh một lần.
function DriveShelf.fetchCovers(server, stories)
    local tasks = {}
    for _, story in ipairs(stories) do
        if DriveShelf.isDrive(story) and story.cover_url and not story.cover_path then
            local target = story
            tasks[#tasks + 1] = function()
                target.cover_path = DriveShelf.fetchCover(server, target)
            end
            if #tasks >= DriveShelf.max_cover_fetch then
                break
            end
        end
    end
    if #tasks > 0 then
        AsyncPool.run(tasks, {
            concurrency = DriveShelf.cover_concurrency,
            deadline = DriveShelf.cover_deadline,
        })
    end
    return #tasks
end

return DriveShelf
