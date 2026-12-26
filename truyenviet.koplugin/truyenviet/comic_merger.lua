-- Gộp các chương CBZ thành một hay nhiều tập CBZ "trọn bộ": tập nằm trong thư
-- mục tải của truyện và có mục lục tự tạo của KOReader, nên plugin vẫn biết
-- chương nào đã tải và mở đúng trang.
local Util = require("truyenviet/helpers")
local ffiutil = require("ffi/util")
local ko_util = require("util")
local lfs = require("libs/libkoreader-lfs")
local Archiver = require("ffi/archiver")

local ComicMerger = {}

-- Máy đọc e-ink ít RAM: không dồn cả bộ vào một file.
ComicMerger.VOLUME_BYTES = 300 * 1024 * 1024

-- Đuôi riêng để không đụng file .part của lượt tải đang chạy.
local PARTIAL = ".merge.part"
local PROGRESS_KEY = "truyenviet_chapter_progress"

local IMAGE_EXTENSIONS = {
    jpg = true, jpeg = true, png = true, gif = true, webp = true,
    bmp = true, tif = true, tiff = true, jp2 = true,
}
-- File phụ trong CBZ, bỏ qua được. Đuôi lạ khác có thể là ảnh mà KOReader
-- không đếm thành trang, nên chương đó được giữ nguyên thay vì gộp thiếu.
local IGNORED_EXTENSIONS = { xml = true, txt = true, db = true, json = true, nfo = true, url = true }

local function extensionOf(path)
    return (path:lower():match("%.([^%./]+)$")) or ""
end

-- Tên các trang theo đúng thứ tự KOReader hiển thị; nil khi không gộp được.
local function listPages(path)
    local reader = Archiver.Reader:new()
    if not reader:open(path) then
        return nil
    end
    local pages, bytes, usable = {}, 0, true
    for entry in reader:iterate() do
        if entry.mode == "file" and not entry.path:find("^__MACOSX/") then
            local extension = extensionOf(entry.path)
            if IMAGE_EXTENSIONS[extension] then
                pages[#pages + 1] = entry.path
                bytes = bytes + tonumber(entry.size)
            elseif not IGNORED_EXTENSIONS[extension] then
                usable = false
            end
        end
    end
    local failed = reader.err
    reader:close()
    if failed or not usable or #pages == 0 then
        return nil
    end
    table.sort(pages, function(a, b) return Util.naturalCompare(a, b) end)
    return pages, bytes
end

-- Mỗi tập ít nhất 2 chương, vì plugin chỉ coi file là trọn bộ từ 2 chương.
local function groupByVolume(chapters, limit)
    local volumes, current, size = {}, {}, 0
    for _, chapter in ipairs(chapters) do
        if #current >= 2 and size + chapter.bytes > limit then
            volumes[#volumes + 1] = current
            current, size = {}, 0
        end
        current[#current + 1] = chapter
        size = size + chapter.bytes
    end
    if #current == 1 and #volumes > 0 then
        table.insert(volumes[#volumes], current[1])
    else
        volumes[#volumes + 1] = current
    end
    return volumes
end

local function label(number)
    return string.format("%03d", math.floor(number)) .. (tostring(number):match("%.%d+$") or "")
end

local function volumePath(dir, base, volume)
    local Storage = require("truyenviet/storage")
    local range = "_" .. label(volume[1].number) .. "-" .. label(volume[#volume].number)
    -- Tên có "chapter N" sẽ bị hiểu là một chương lẻ.
    if Storage.chapterNumber(base .. range .. ".cbz") then
        base = "truyen_gop"
    end
    local path, copy = ffiutil.joinPath(dir, base .. range .. ".cbz"), 1
    while lfs.attributes(path, "mode") do
        copy = copy + 1
        path = ffiutil.joinPath(dir, base .. range .. "_" .. copy .. ".cbz")
    end
    return path
end

local function writeChapter(writer, chapter, index)
    local ranks = {}
    for page, name in ipairs(chapter.pages) do
        ranks[name] = page
    end
    local reader = Archiver.Reader:new()
    if not reader:open(chapter.path) then
        return nil, "Không mở được " .. chapter.filename
    end
    local written = 0
    for entry in reader:iterate() do
        local page = entry.mode == "file" and ranks[entry.path]
        if page then
            local content = reader:extractToMemory(entry.index)
            local name = string.format("c%04d_p%04d.%s", index, page, extensionOf(entry.path))
            if not content then
                reader:close()
                return nil, "Không đọc được trang trong " .. chapter.filename
            end
            if not writer:addFileFromMemory(name, content, os.time()) then
                reader:close()
                return nil, writer.err or ("Không thể ghi " .. name)
            end
            written = written + 1
        end
    end
    reader:close()
    if written ~= #chapter.pages then
        return nil, "Thiếu trang trong " .. chapter.filename
    end
    return true
end

-- KOReader không báo lỗi khi đóng file zip. Bản ghi mục lục zip nằm ở 22 byte
-- cuối, nên còn đủ nghĩa là file đã được ghi trọn.
local function hasZipEnd(path)
    local file = io.open(path, "rb")
    if not file then return false end
    local tail = file:seek("end", -22) and file:read(4)
    file:close()
    return tail == "PK\5\6"
end

-- Ghi một tập vào file tạm rồi đọc lại: đủ số trang và dung lượng mới nhận.
local function writeVolume(path, volume)
    local writer = Archiver.Writer:new()
    if not writer:open(path, "zip") then
        return nil, writer.err or "Không thể tạo tệp CBZ"
    end
    writer:setZipCompression("store")
    local pages, bytes = 0, 0
    for index, chapter in ipairs(volume) do
        local ok, err = writeChapter(writer, chapter, index)
        if not ok then
            writer:close()
            return nil, err
        end
        pages = pages + #chapter.pages
        bytes = bytes + chapter.bytes
        collectgarbage()
    end
    writer:close()

    local written_pages, written_bytes = listPages(path)
    if not written_pages or #written_pages ~= pages or written_bytes ~= bytes
            or not hasZipEnd(path) then
        return nil, "File gộp ghi không đủ (kiểm tra dung lượng trống)"
    end
    return true
end

-- Tiến độ đọc của chương lẻ (0..1), nil khi chưa mở.
local function readPercent(DocSettings, path)
    local ok, percent = pcall(function()
        if not DocSettings:findSidecarFile(path) then return nil end
        local settings = DocSettings:open(path)
        local summary = settings:readSetting("summary")
        if type(summary) == "table" and summary.status == "complete" then
            return 1
        end
        return tonumber(settings:readSetting("percent_finished"))
    end)
    return ok and percent or nil
end

-- Ghi mục lục và tiến độ đã đọc vào sidecar của tập, rồi đọc lại để chắc chắn.
local function writeSidecar(path, volume)
    local Storage = require("truyenviet/storage")
    local ok, result = pcall(function()
        local DocSettings = require("docsettings")
        local toc, progress, page = {}, {}, 1
        for _, chapter in ipairs(volume) do
            toc[#toc + 1] = { depth = 1, page = page, title = "Chương " .. tostring(chapter.number) }
            progress[tostring(chapter.number)] = readPercent(DocSettings, chapter.path)
            page = page + #chapter.pages
        end
        local settings = DocSettings:open(path)
        -- Sidecar còn sót của một file cùng tên đã xóa.
        settings:delSetting("percent_finished")
        settings:delSetting("last_page")
        settings:saveSetting("handmade_toc", toc)
        settings:saveSetting("handmade_toc_enabled", true)
        settings:saveSetting(PROGRESS_KEY, progress)
        settings:flush()
        local saved = Storage.readHandmadeToc(path)
        return saved ~= nil and #saved == #toc
    end)
    return ok and result
end

function ComicMerger.cleanupPartials(dir)
    if lfs.attributes(dir, "mode") ~= "directory" then return end
    local partials = {}
    for name in lfs.dir(dir) do
        if name:sub(-#PARTIAL) == PARTIAL then
            partials[#partials + 1] = ffiutil.joinPath(dir, name)
        end
    end
    for _, path in ipairs(partials) do
        os.remove(path)
    end
end

-- args: files (từ listDownloadedChapters), dest_dir, name, delete_source,
-- volume_bytes. Trả về bảng kết quả, hoặc nil và thông báo lỗi.
function ComicMerger.merge(args)
    local Storage = require("truyenviet/storage")
    ko_util.makePath(args.dest_dir)
    ComicMerger.cleanupPartials(args.dest_dir)

    local summary = { volumes = {}, merged = 0, deleted = 0, unnumbered = 0, unreadable = 0, already = 0 }
    local index = Storage:getOfflineIndex(args.dest_dir)
    local chapters = {}
    for _, file in ipairs(args.files) do
        if extensionOf(file.filename) == "cbz" then
            local number = Storage.chapterNumber(file.filename)
            if not number then
                -- Gồm cả các tập đã gộp trước đó.
                if not (index and index.bundles[file.filename]) then
                    summary.unnumbered = summary.unnumbered + 1
                end
            elseif index and index.bundle_by_number[number] then
                summary.already = summary.already + 1
            else
                local pages, bytes = listPages(file.path)
                if pages then
                    chapters[#chapters + 1] = {
                        number = number, path = file.path, filename = file.filename,
                        pages = pages, bytes = bytes,
                    }
                else
                    summary.unreadable = summary.unreadable + 1
                end
            end
        end
    end
    if #chapters < 2 then
        return nil, "Cần ít nhất 2 chương CBZ đọc được, có số chương và chưa gộp"
    end
    table.sort(chapters, function(a, b)
        if a.number ~= b.number then return a.number < b.number end
        return Util.naturalCompare(a.filename, b.filename)
    end)

    for _, volume in ipairs(groupByVolume(chapters, args.volume_bytes or ComicMerger.VOLUME_BYTES)) do
        local path = volumePath(args.dest_dir, args.name, volume)
        local temp_path = path .. PARTIAL
        local ok, err = writeVolume(temp_path, volume)
        if ok then
            ok, err = os.rename(temp_path, path)
        end
        if not ok then
            os.remove(temp_path)
        elseif not writeSidecar(path, volume) then
            os.remove(path)
            ok, err = nil, "Không ghi được mục lục của file gộp"
        end
        if not ok then
            -- Các tập trước đã hoàn chỉnh và được giữ lại.
            if #summary.volumes > 0 then
                err = string.format("%s (đã xong %d tập)", tostring(err), #summary.volumes)
            end
            return nil, err
        end
        summary.volumes[#summary.volumes + 1] = path
        summary.merged = summary.merged + #volume
        if args.delete_source then
            for _, chapter in ipairs(volume) do
                if Storage:removeMergedChapter(chapter.path) then
                    summary.deleted = summary.deleted + 1
                end
            end
        end
    end
    return summary
end

return ComicMerger
