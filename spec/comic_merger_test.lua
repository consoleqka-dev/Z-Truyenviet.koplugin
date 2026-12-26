local root = "."
package.path = table.concat({
    root .. "/truyenviet.koplugin/?.lua",
    root .. "/truyenviet.koplugin/?/init.lua",
    package.path,
}, ";")

local base = os.tmpname()
os.remove(base)
local story_dir = base .. "/story"

-- Zip giả: mỗi mục là "tên\ndung lượng\nnội dung", kết thúc bằng bản ghi cuối
-- của zip thật.
local ZIP_END = "PK\5\6" .. string.rep("\0", 18)
local writer_fails, writer_drops_end = false, false

local function parse(path)
    local file = io.open(path, "rb")
    if not file then return nil end
    local data = file:read("*a")
    file:close()
    if data:sub(1, 5) ~= "FAKE\n" then return nil end
    local entries, position = {}, 6
    while true do
        local name, size, start = data:match("^([^\n]+)\n(%d+)\n()", position)
        if not name then break end
        size = tonumber(size)
        entries[#entries + 1] = {
            path = name, size = size, mode = "file", index = #entries + 1,
            content = data:sub(start, start + size - 1),
        }
        position = start + size
    end
    return entries
end

package.preload["ffi/archiver"] = function()
    return {
        Reader = { new = function()
            local reader = {}
            function reader:open(path)
                self.entries = parse(path)
                return self.entries ~= nil or nil
            end
            function reader:iterate()
                local index = 0
                return function()
                    index = index + 1
                    return self.entries[index]
                end
            end
            function reader:extractToMemory(key) return self.entries[key].content end
            function reader:close() end
            return reader
        end },
        Writer = { new = function()
            local writer = {}
            function writer:open(path)
                self.file = io.open(path, "wb")
                if not self.file then return false end
                self.file:write("FAKE\n")
                return true
            end
            function writer:setZipCompression() end
            function writer:addFileFromMemory(name, content)
                if writer_fails then
                    self.err = "disk full"
                    return false
                end
                return self.file:write(name, "\n", #content, "\n", content) and true
            end
            function writer:close()
                if not writer_drops_end then self.file:write(ZIP_END) end
                self.file:close()
            end
            return writer
        end },
    }
end

local sidecars = {}
package.preload["docsettings"] = function()
    local DocSettings = {}
    function DocSettings:findSidecarFile(path)
        if sidecars[path] then return path .. ".sdr" end
    end
    function DocSettings:open(path)
        local data = sidecars[path] or {}
        return {
            readSetting = function(_, key) return data[key] end,
            saveSetting = function(_, key, value) data[key] = value end,
            delSetting = function(_, key) data[key] = nil end,
            flush = function() sidecars[path] = data end,
            purge = function() sidecars[path] = nil end,
        }
    end
    return DocSettings
end

package.preload["datastorage"] = function()
    return { getFullDataDir = function() return base end, getSettingsDir = function() return base end }
end
package.preload["luasettings"] = function() return { open = function() return {} end } end
package.preload["ffi/util"] = function()
    return { joinPath = function(left, right) return left .. "/" .. right end }
end
package.preload["socket.url"] = function() return {} end
package.preload["util"] = function()
    return { makePath = function() end, htmlEntitiesToUtf8 = function(value) return value end }
end

local function test(flag, path)
    return os.execute("test " .. flag .. " '" .. path .. "'") == 0
end
local clock = 0
package.preload["libs/libkoreader-lfs"] = function()
    return {
        attributes = function(path, what)
            local mode = test("-d", path) and "directory" or (test("-f", path) and "file" or nil)
            if not mode then return nil end
            if what == "modification" then
                clock = clock + 1
                return clock
            end
            if what then return mode end
            return { mode = mode, size = 1 }
        end,
        dir = function(path)
            local listing = io.popen("ls -A '" .. path .. "'")
            local names = {}
            for name in listing:lines() do names[#names + 1] = name end
            listing:close()
            local index = 0
            return function()
                index = index + 1
                return names[index]
            end
        end,
        rmdir = os.remove,
    }
end

local Storage = require("truyenviet/storage")
Storage.getRootDir = function() return base end
Storage.getStoryDir = function() return story_dir end
Storage.getDownloadDir = function() return story_dir end
local linked_dir = nil
Storage.getLinkedDir = function() return linked_dir end

local tests_run = 0
local function assertEqual(expected, actual, label)
    tests_run = tests_run + 1
    if expected ~= actual then
        error(string.format("%s: expected %s, got %s", label, tostring(expected), tostring(actual)))
    end
end

local function exists(name)
    return test("-e", story_dir .. "/" .. name)
end

local function putRaw(name, content)
    local file = assert(io.open(story_dir .. "/" .. name, "wb"))
    file:write(content)
    file:close()
end
-- Chương CBZ: danh sách { tên trang, nội dung }.
local function putChapter(name, pages)
    local parts = { "FAKE\n" }
    for _, page in ipairs(pages) do
        parts[#parts + 1] = page[1] .. "\n" .. #page[2] .. "\n" .. page[2]
    end
    parts[#parts + 1] = ZIP_END
    putRaw(name, table.concat(parts))
end

local function reset()
    os.execute("rm -rf '" .. base .. "' && mkdir -p '" .. story_dir .. "'")
    sidecars, writer_fails, writer_drops_end, linked_dir = {}, false, false, nil
end

local function standardChapters()
    reset()
    -- Cố ý ghi trang lộn thứ tự, kèm file phụ.
    putChapter("chapter-1.cbz", { { "2.jpg", "b1" }, { "10.jpg", "c1" }, { "1.jpg", "a1" }, { "ComicInfo.xml", "x" } })
    putChapter("chapter-2.cbz", { { "0001.png", "a2" } })
    putChapter("chapter-2-5.cbz", { { "0001.jpg", "half" }, { "0002.jpg", "half2" } })
    putChapter("chapter-10.cbz", { { "0001.jpg", "a10" } })
    sidecars[story_dir .. "/chapter-1.cbz"] = { summary = { status = "complete" }, percent_finished = 0.7 }
    sidecars[story_dir .. "/chapter-2.cbz"] = { percent_finished = 0.5 }
end

local source, story = { id = "zettruyen" }, { title = "bo-truyen", url = "bo-truyen" }
local function merge(options)
    return Storage:mergeComics(source, story, options or { output_filename = "gop" })
end

-- Gộp một tập: đúng thứ tự trang, mục lục và tiến độ.
standardChapters()
local result, err = merge()
assertEqual(nil, err, "merge succeeds")
assertEqual(1, #result.volumes, "one volume")
assertEqual(4, result.merged, "merged chapters")
local volume = story_dir .. "/gop_001-010.cbz"
assertEqual(volume, result.volumes[1], "volume name")
local names, contents = {}, {}
for _, entry in ipairs(parse(volume)) do
    names[#names + 1] = entry.path
    contents[entry.path] = entry.content
end
table.sort(names)
assertEqual(
    "c0001_p0001.jpg c0001_p0002.jpg c0001_p0003.jpg c0002_p0001.png c0003_p0001.jpg c0003_p0002.jpg c0004_p0001.jpg",
    table.concat(names, " "), "page names sort in reading order")
assertEqual("b1", contents["c0001_p0002.jpg"], "2.jpg is page two, before 10.jpg")
assertEqual("half", contents["c0003_p0001.jpg"], "chapter 2.5 sits between 2 and 10")
local toc = sidecars[volume].handmade_toc
assertEqual(4, #toc, "toc entries")
assertEqual("Chương 2.5", toc[3].title, "decimal title")
assertEqual(5, toc[3].page, "toc page")
assertEqual(7, toc[4].page, "last toc page")
assertEqual(true, sidecars[volume].handmade_toc_enabled, "toc enabled")
assertEqual(1, sidecars[volume].truyenviet_chapter_progress["1"], "finished chapter")
assertEqual(0.5, sidecars[volume].truyenviet_chapter_progress["2"], "partly read chapter")
assertEqual(nil, sidecars[volume].truyenviet_chapter_progress["10"], "unread chapter")
assertEqual(true, exists("chapter-1.cbz"), "originals kept by default")
assertEqual(0, result.deleted, "nothing deleted")
local index = Storage:getOfflineIndex(story_dir)
assertEqual(7, index.bundle_by_number[10].page, "plugin finds chapters inside the volume")

-- Gộp lại: chương đã nằm trong tập thì bỏ qua.
result, err = merge()
assertEqual(nil, result, "nothing left to merge")
assertEqual(true, err:find("ít nhất 2 chương", 1, true) ~= nil, "explains why")

-- Xóa gốc; file không rõ số, file hỏng và chương có ảnh lạ được giữ.
standardChapters()
sidecars[story_dir .. "/chapter-2.cbz"].annotations = { { page = 1, note = "hay" } }
putRaw("mag-version-242.cbz", "FAKE\n")
putRaw("chapter-11.cbz", "broken")
putChapter("chapter-12.cbz", { { "1.avif", "z" }, { "2.jpg", "y" } })
result = merge({ output_filename = "gop", delete_source_files = true })
assertEqual(4, result.deleted, "deleted merged chapters")
assertEqual(1, result.unnumbered, "unnumbered count")
assertEqual(2, result.unreadable, "unreadable count")
assertEqual(false, exists("chapter-1.cbz"), "merged chapter removed")
assertEqual(nil, sidecars[story_dir .. "/chapter-1.cbz"], "sidecar removed with its chapter")
assertEqual(true, sidecars[story_dir .. "/chapter-2.cbz"] ~= nil, "annotated sidecar kept")
assertEqual(false, exists("chapter-2.cbz"), "annotated chapter file still removed")
assertEqual(0.5, sidecars[result.volumes[1]].truyenviet_chapter_progress["2"], "progress carried first")

-- Giữ file gốc thì .sdr cũng giữ.
standardChapters()
merge({ output_filename = "gop" })
assertEqual(true, sidecars[story_dir .. "/chapter-1.cbz"] ~= nil, "sidecar kept with its chapter")

-- Ghi chú đánh giá và đánh dấu kiểu cũ cũng được giữ.
standardChapters()
sidecars[story_dir .. "/chapter-1.cbz"] = { summary = { status = "reading", note = "đọc lại" } }
sidecars[story_dir .. "/chapter-2.cbz"] = { bookmarks = { { page = "1" } } }
merge({ output_filename = "gop", delete_source_files = true })
assertEqual(true, sidecars[story_dir .. "/chapter-1.cbz"] ~= nil, "review note kept")
assertEqual(true, sidecars[story_dir .. "/chapter-2.cbz"] ~= nil, "old bookmarks kept")

standardChapters()
putRaw("mag-version-242.cbz", "FAKE\n")
putRaw("chapter-11.cbz", "broken")
putChapter("chapter-12.cbz", { { "1.avif", "z" }, { "2.jpg", "y" } })
result = merge({ output_filename = "gop", delete_source_files = true })
assertEqual(true, exists("mag-version-242.cbz"), "unnumbered kept")
assertEqual(true, exists("chapter-11.cbz"), "broken kept")
assertEqual(true, exists("chapter-12.cbz"), "unknown image kept")

-- Chia tập theo dung lượng; chương lẻ cuối dồn vào tập trước.
reset()
for number = 1, 5 do
    putChapter("chapter-" .. number .. ".cbz", { { "1.jpg", string.rep("x", 100) } })
end
result = merge({ output_filename = "gop", volume_bytes = 200, delete_source_files = true })
assertEqual(2, #result.volumes, "two volumes")
assertEqual(story_dir .. "/gop_001-002.cbz", result.volumes[1], "first volume")
assertEqual(story_dir .. "/gop_003-005.cbz", result.volumes[2], "no one-chapter volume")
assertEqual(5, result.deleted, "all deleted")

-- Ghi lỗi hay file cụt thì không xóa gì và không để lại file.
for _, failure in ipairs({ "write", "truncated" }) do
    standardChapters()
    writer_fails = failure == "write"
    writer_drops_end = failure == "truncated"
    result, err = merge({ output_filename = "gop", delete_source_files = true })
    assertEqual(nil, result, failure .. " merge fails")
    assertEqual(true, err ~= nil, failure .. " reports a reason")
    assertEqual(true, exists("chapter-1.cbz"), failure .. " keeps originals")
    assertEqual(false, exists("gop_001-010.cbz"), failure .. " no output")
    assertEqual(false, exists("gop_001-010.cbz.merge.part"), failure .. " no temporary file")
end

-- Không ghi đè file có sẵn; tên có "chapter N" được đổi.
standardChapters()
putRaw("gop_001-010.cbz", "mine")
result = merge()
assertEqual(story_dir .. "/gop_001-010_2.cbz", result.volumes[1], "keeps the existing file")
standardChapters()
result = merge({ output_filename = "bo-chapter-1" })
assertEqual(story_dir .. "/truyen_gop_001-010.cbz", result.volumes[1], "name cannot look like a chapter")

-- Thư mục gắn ngoài: không xóa gì.
standardChapters()
linked_dir = story_dir
result = merge({ output_filename = "gop", delete_source_files = true })
assertEqual(0, result.deleted, "linked folder untouched")
assertEqual(true, exists("chapter-1.cbz"), "linked chapter kept")

-- Hủy giữa chừng để lại file tạm; dọn được mà không đụng file tải dở.
reset()
putRaw("gop.cbz.merge.part", "half")
putRaw("chapter-3.cbz.part", "downloading")
require("truyenviet/comic_merger").cleanupPartials(story_dir)
assertEqual(false, exists("gop.cbz.merge.part"), "merge leftover removed")
assertEqual(true, exists("chapter-3.cbz.part"), "download partial kept")

os.execute("rm -rf '" .. base .. "'")
print(string.format("Comic merge tests passed: %d assertions", tests_run))
