local root = "."
package.path = table.concat({
    root .. "/truyenviet.koplugin/?.lua",
    root .. "/truyenviet.koplugin/?/init.lua",
    package.path,
}, ";")

local base = os.tmpname()
os.remove(base)
local story_dir = base .. "/story"

local archive_entries, archive_order, archive_fails = {}, {}, false
package.preload["ffi/archiver"] = function()
    return { Writer = { new = function()
        local writer, compression = {}, "deflate"
        function writer:open(path)
            self.file = io.open(path, "wb")
            return self.file ~= nil
        end
        function writer:setZipCompression(value) compression = value end
        function writer:addFileFromMemory(name, content)
            if archive_fails then
                self.err = "disk full"
                return false
            end
            archive_entries[name] = { content = content, compression = compression }
            archive_order[#archive_order + 1] = name
            return self.file:write(content) and true
        end
        function writer:close() self.file:close() end
        return writer
    end } }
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
    return {
        makePath = function() end,
        htmlEntitiesToUtf8 = function(value)
            return (value:gsub("&lt;", "<"):gsub("&gt;", ">"):gsub("&nbsp;", " "):gsub("&amp;", "&"))
        end,
    }
end

local function test(flag, path)
    return os.execute("test " .. flag .. " '" .. path .. "'") == 0
end
package.preload["libs/libkoreader-lfs"] = function()
    return {
        attributes = function(path, what)
            local mode = test("-d", path) and "directory" or (test("-f", path) and "file" or nil)
            if not mode then return nil end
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
local linked_dir = nil
Storage.getLinkedDir = function() return linked_dir end

local tests_run = 0
local function assertEqual(expected, actual, label)
    tests_run = tests_run + 1
    if expected ~= actual then
        error(string.format("%s: expected %s, got %s", label, tostring(expected), tostring(actual)))
    end
end
local function contains(haystack, needle)
    return haystack:find(needle, 1, true) ~= nil
end

local function put(name, content)
    local file = assert(io.open(story_dir .. "/" .. name, "wb"))
    file:write(content)
    file:close()
end
local function exists(name)
    return test("-e", story_dir .. "/" .. name)
end
local function reset(files)
    os.execute("rm -rf '" .. base .. "' && mkdir -p '" .. story_dir .. "'")
    archive_entries, archive_order, archive_fails = {}, {}, false
    for name, content in pairs(files) do put(name, content) end
end

local chapter = "<html><head><title>Chương %d</title></head><body><h1>Chương %d</h1>"
    .. "<p class=\"source\">https://example.test</p><hr/><article><p>Dòng một<br>Tom &amp; Jerry &lt;3</p>"
    .. "<p>Dòng&nbsp;hai\1</p></article></body></html>"
local mixed = {
    ["chuong-1.html"] = chapter:format(1, 1),
    ["chuong-2.html"] = chapter:format(2, 2),
    ["chuong-3.cbz"] = "PK",
    ["chuong-4.html.part"] = "half",
    ["cover.jpg"] = "JPEG",
}
local source, story = { id = "truyenfull" }, { title = "Truyện <thử>", url = "story" }

-- EPUB thật: zip có mimetype đứng đầu, XHTML đúng chuẩn.
reset(mixed)
local path, err, chapters, summary = Storage:mergeChapters(source, story, { output_filename = "gop" })
assertEqual(nil, err, "merge succeeds")
assertEqual(base .. "/gop.epub", path, "output path")
assertEqual(2, #chapters, "text chapters only")
assertEqual("mimetype", archive_order[1], "mimetype is first")
assertEqual("store", archive_entries["mimetype"].compression, "mimetype is stored")
assertEqual("application/epub+zip", archive_entries["mimetype"].content, "mimetype value")
assertEqual(true, archive_entries["META-INF/container.xml"] ~= nil, "container")
assertEqual(true, contains(archive_entries["OEBPS/content.opf"].content, "Truyện &lt;thử&gt;"), "title is escaped")
assertEqual(true, contains(archive_entries["OEBPS/toc.ncx"].content, 'src="chap-2.xhtml"'), "ncx lists chapters")
assertEqual("JPEG", archive_entries["OEBPS/cover.jpg"].content, "cover is embedded")
local first = archive_entries["OEBPS/chap-1.xhtml"].content
assertEqual(true, contains(first, "<p>Dòng một</p>\n<p>Tom &amp; Jerry &lt;3</p>\n<p>Dòng hai</p>"), "paragraphs")
assertEqual(false, contains(first, "<br>"), "no unclosed tags")
assertEqual(false, contains(first, "example.test"), "source line is left out")
assertEqual(true, exists("chuong-1.html"), "originals kept by default")
assertEqual(false, test("-e", path .. ".part"), "no temporary file left")

-- Xóa file gốc: chỉ những chương đã gộp.
reset(mixed)
path, err, chapters, summary = Storage:mergeChapters(source, story, { delete_source_files = true })
assertEqual(2, summary.deleted, "deleted count")
assertEqual(1, summary.skipped, "skipped count")
assertEqual(false, exists("chuong-1.html"), "merged chapter removed")
assertEqual(true, exists("chuong-3.cbz"), "unmerged comic kept")
assertEqual(true, exists("chuong-4.html.part"), "unfinished download kept")
assertEqual(true, exists("cover.jpg"), "cover kept while files remain")

-- Chỉ còn ảnh bìa thì dọn cả thư mục.
reset({ ["chuong-1.html"] = chapter:format(1, 1), ["cover.jpg"] = "JPEG" })
Storage:mergeChapters(source, story, { delete_source_files = true })
assertEqual(false, test("-e", story_dir), "empty story folder removed")

-- Ghi lỗi thì không xóa gì.
reset(mixed)
archive_fails = true
path, err = Storage:mergeChapters(source, story, { delete_source_files = true, output_filename = "gop" })
assertEqual(nil, path, "failed merge")
assertEqual(true, contains(err, "disk full"), "reports the reason")
assertEqual(true, exists("chuong-1.html"), "originals survive a failed merge")
assertEqual(false, test("-e", base .. "/gop.epub"), "no broken output")
assertEqual(false, test("-e", base .. "/gop.epub.part"), "temporary file removed")

-- Thư mục gắn ngoài không bao giờ bị xóa.
reset(mixed)
linked_dir = story_dir
path, err, chapters, summary = Storage:mergeChapters(source, story, { delete_source_files = true })
assertEqual(0, summary.deleted, "linked folder untouched")
assertEqual(true, exists("chuong-1.html"), "linked chapter kept")
linked_dir = nil

-- HTML vẫn giữ nguyên định dạng của chương.
reset(mixed)
path = Storage:mergeChapters(source, story, { format = "html", output_filename = "gop" })
local file = assert(io.open(path, "rb"))
local html = file:read("*a")
file:close()
assertEqual(true, contains(html, "<article><p>Dòng một<br>"), "html keeps markup")

os.execute("rm -rf '" .. base .. "'")
print(string.format("Merge tests passed: %d assertions", tests_run))
