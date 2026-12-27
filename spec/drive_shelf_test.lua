-- Bộ của Kho Drive trong Tủ truyện: lưu bộ (không tải file), đồng bộ theo danh
-- mục, đếm file đã tải và lấy bìa nhỏ từ máy chủ kho.
local root = "."
package.path = table.concat({
    root .. "/truyenviet.koplugin/?.lua",
    root .. "/truyenviet.koplugin/?/init.lua",
    package.path,
}, ";")

-- Cây thư mục giả: đường dẫn -> "file" hoặc "directory".
local disk = {}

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
    return {
        attributes = function(path, what)
            local mode = disk[path]
            if not mode then
                return nil
            end
            local attributes = { mode = mode, size = 1, modification = 0 }
            if what then
                return attributes[what]
            end
            return attributes
        end,
        dir = function(path)
            local entries = { ".", ".." }
            for name in pairs(disk) do
                local parent, entry = name:match("^(.*)/([^/]+)$")
                if parent == path then
                    entries[#entries + 1] = entry
                end
            end
            local index = 0
            return function()
                index = index + 1
                return entries[index]
            end
        end,
    }
end
package.preload["util"] = function()
    return {
        makePath = function() end,
        stringLower = string.lower,
        htmlEntitiesToUtf8 = function(value) return value end,
        trim = function(value) return (value:gsub("^%s+", ""):gsub("%s+$", "")) end,
    }
end
package.preload["socket.http"] = function() return {} end
package.preload["socket.url"] = function() return {} end
package.preload["ltn12"] = function() return {} end
package.preload["json"] = function() return {} end
local downloads = {}
local cached_covers = {}
local fail_download = false
local in_pool = false
package.preload["truyenviet/cover_cache"] = function()
    return {
        get = function(_, story)
            return cached_covers[story.url] or cached_covers[story.cover_url]
        end,
        download = function(_, story, source, override)
            assert(in_pool, "CoverCache:download chỉ chạy được trong luồng AsyncPool")
            downloads[#downloads + 1] = { story = story, source = source, override = override }
            if fail_download then
                error("mất mạng")
            end
            return "covers/" .. story.title .. ".jpg"
        end,
    }
end
package.preload["truyenviet/async_pool"] = function()
    return {
        inPoolThread = function()
            return in_pool
        end,
        run = function(tasks)
            local outer = in_pool
            in_pool = true
            for _, task in ipairs(tasks) do
                task()
            end
            in_pool = outer
        end,
    }
end

local DriveLibrary = require("truyenviet/drive_library")
local DriveShelf = require("truyenviet/drive_shelf")
local Storage = require("truyenviet/storage")

local tests_run = 0
local function check(condition, message)
    tests_run = tests_run + 1
    if not condition then
        error(message, 2)
    end
end

local function countFavorites()
    local count = 0
    for _ in pairs(Storage:getFavorites()) do
        count = count + 1
    end
    return count
end

local function series(name, id, files, cover)
    local list = {}
    for index = 1, files do
        list[index] = { "v" .. index .. ".pdf", 1, "f" .. index }
    end
    return { n = name, i = id, c = cover, f = list }
end

-- ============ Mục Tủ truyện của một bộ ============

local full = series("Bộ A - Tác Giả (Trọn Bộ 3 Chương) full", "ID_a", 3, "ID_a.jpg")
local story = DriveShelf.story(full)
check(story.source_id == "drive_manga" and story.kind == "drive", "nguồn Kho Drive")
check(story.url == "drive://ID_a", "khóa theo mã thư mục")
check(story.drive_name == full.n and story.chapter_count == 3, "tên thư mục và số file")
check(story.title == DriveLibrary.splitName(full.n), "tiêu đề là tên chính")
check(story.completed == true, "bộ đã full")
check(story.cover_url == "drive://cover/ID_a.jpg" and story.cover_found == true, "có bìa")

local plain = DriveShelf.story(series("Bộ B", nil, 1))
check(plain.url == "drive://Bộ B", "danh mục cũ không có mã thì dùng tên")
check(plain.cover_url == nil and plain.cover_found == nil and plain.cover_path == nil, "không bìa")

check(DriveShelf.findFavorite(full) == nil, "chưa thêm")
Storage:addFavorite(story, true)
check(countFavorites() == 1, "thêm một mục")
local stored = DriveShelf.findFavorite(full)
check(stored and stored.drive_name == full.n, "Tủ truyện giữ tên thư mục Drive")
Storage:addFavorite({ source_id = story.source_id, url = story.url, title = story.title })
check(DriveShelf.findFavorite(full).drive_name == full.n, "ghi đè thiếu tên vẫn giữ tên cũ")

-- ============ Đồng bộ theo danh mục ============

-- Đổi tên thư mục và thêm tập: vẫn nhận ra theo mã, báo "+2".
local renamed = series("Bộ A đổi tên", "ID_a", 5, "ID_a.jpg")
local index = { series = { series("Bộ khác", "ID_x", 1), renamed } }
check(DriveShelf.findSeries(index, stored) == renamed, "tìm theo mã")
check(DriveShelf.findFavorite(renamed) ~= nil, "đổi tên vẫn là bộ đã thêm")
check(DriveShelf.sync(index, { stored }) == 1, "một mục thay đổi")
local updated = DriveShelf.findFavorite(renamed)
check(updated.drive_name == renamed.n and updated.chapter_count == 5, "cập nhật tên và số file")
check(Storage.newChapterCount(updated) == 2, "hai file mới")
check(DriveShelf.sync(index, { updated }) == 0, "không đổi thì không ghi")

-- Bộ đã bỏ khỏi Tủ truyện không được đồng bộ thêm lại.
Storage:removeFavorite(updated)
check(DriveShelf.sync({ series = { series("Bộ A đổi tên", "ID_a", 9) } }, { updated }) == 0, "không thêm lại")
check(countFavorites() == 0, "Tủ truyện vẫn trống")

-- Mục lưu theo tên được tìm lại khi danh mục bắt đầu có mã.
local by_name = { source_id = "drive_manga", url = "drive://Bộ B", drive_name = "Bộ B" }
local with_id = series("Bộ B", "ID_b", 1)
check(DriveShelf.findSeries({ series = { with_id } }, by_name) == with_id, "tìm theo tên")
check(DriveShelf.findSeries({ series = { full } }, by_name) == nil, "bộ đã gỡ khỏi Drive")
check(DriveShelf.findSeries(nil, by_name) == nil, "chưa có danh mục")

-- ============ File đã tải ============

local dir = DriveLibrary.localDir(full.n)
check(Storage:getStoryDownloadDir(story) == dir, "thư mục tải đặt theo tên Drive")
check(Storage:getStoryDownloadDir({ source_id = "otruyen", url = "u" }) == "data/truyenviet/otruyen/u",
    "nguồn khác giữ nguyên")
check(Storage:countOfflineChapters(story) == 0, "chưa tải gì")
disk[dir] = "directory"
disk[dir .. "/v1.pdf"] = "file"
disk[dir .. "/v2.pdf"] = "file"
disk[dir .. "/v3.pdf.part"] = "file"
disk[dir .. "/v1.sdr"] = "directory"
check(Storage:countOfflineChapters(story) == 2, "bỏ file tải dở và thư mục tiến độ")

-- ============ Bìa ============

local server = "http://kho.test:8780"
check(DriveShelf.fetchCover(server, story) == "covers/" .. story.title .. ".jpg", "tải bìa")
check(#downloads == 1 and downloads[1].override.url == server .. "/index/covers/ID_a.jpg", "địa chỉ bìa")
check(downloads[1].override.opts.no_curl == true and downloads[1].override.opts.timeout <= 10, "bỏ qua nhanh")
check(next(downloads[1].source.getCoverHeaders()) == nil, "không gửi header riêng")

-- Chỉ lấy đúng file ảnh trong thư mục bìa, không theo địa chỉ lạ.
for _, bad in ipairs({
    "drive://cover/../index.json",
    "drive://cover/a/b.jpg",
    "drive://cover/x.pdf",
    "http://lạ.test/a.jpg",
}) do
    check(DriveShelf.fetchCover(server, { url = bad, title = "x", cover_url = bad }) == nil, bad)
end
check(DriveShelf.fetchCover(nil, story) == nil, "chưa cấu hình máy chủ")
check(#downloads == 1, "không tải gì thêm")

fail_download = true
check(DriveShelf.fetchCover(server, story) == nil, "lỗi mạng không làm hỏng Tủ truyện")
fail_download = false
cached_covers[story.url] = "cache/a.jpg"
check(DriveShelf.fetchCover(nil, story) == "cache/a.jpg", "bìa đã lưu dùng được khi offline")
cached_covers[story.url] = nil

downloads = {}
local stories = { { source_id = "otruyen", url = "u", cover_url = "http://a" }, plain }
for i = 1, 12 do
    stories[#stories + 1] = DriveShelf.story(series("Bộ " .. i, "ID_" .. i, 1, "ID_" .. i .. ".jpg"))
end
check(DriveShelf.fetchCovers(server, stories) == DriveShelf.max_cover_fetch, "tối đa 10 ảnh một lần")
check(#downloads == 10 and stories[3].cover_path ~= nil and stories[14].cover_path == nil, "gắn cover_path")
check(stories[1].cover_path == nil and plain.cover_path == nil, "không đụng nguồn khác hay bộ không bìa")

-- ============ Bìa trên danh sách Kho Drive ============

local shown = {
    series("Bộ có bìa", "ID_c1", 1, "c1.jpg"),
    series("Bộ không bìa", "ID_c2", 1),
    series("Bộ đã lưu bìa", "ID_c3", 1, "c3.jpg"),
}
check(DriveShelf.cachedCover(shown[1]) == nil and DriveShelf.cachedCover(shown[2]) == nil, "chưa có bìa trên máy")
cached_covers["drive://cover/c3.jpg"] = "cache/c3.jpg"
check(DriveShelf.cachedCover(shown[3]) == "cache/c3.jpg", "bìa đã lưu")

local tried = {}
local missing = DriveShelf.missingCovers(shown, tried)
check(#missing == 1 and missing[1] == shown[1], "chỉ tải bìa máy chủ có mà máy chưa có")
downloads = {}
check(DriveShelf.fetchSeriesCovers(server, missing) == 1, "đếm bìa tải được")
check(#downloads == 1 and downloads[1].override.url == server .. "/index/covers/c1.jpg", "đúng địa chỉ bìa")
check(#DriveShelf.missingCovers(shown, tried) == 0, "bìa lỗi không bị thử lại trong cùng màn hình")

fail_download = true
check(DriveShelf.fetchSeriesCovers(server, { shown[1] }) == 0, "máy chủ lỗi thì không bìa nào")
fail_download = false

print("drive_shelf_test: " .. tests_run .. " checks passed")
