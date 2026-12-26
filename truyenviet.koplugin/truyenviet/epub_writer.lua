-- Đóng gói các chương chữ thành một file EPUB 2 (zip) mở được ngoài KOReader.
local Util = require("truyenviet/helpers")

local EpubWriter = {}

local STYLE = [[
body { line-height: 1.6; margin: 0; padding: 0 0.5em; }
h1 { text-align: center; font-size: 1.35em; line-height: 1.3; }
h2 { text-align: center; }
p { margin: 0.6em 0; text-indent: 1.5em; text-align: justify; }
.cover { text-align: center; }
.cover img { max-width: 100%; max-height: 80%; }
.toc p { text-indent: 0; text-align: left; }
]]

local IMAGE_TYPES = {
    jpg = "image/jpeg",
    png = "image/png",
    webp = "image/webp",
    gif = "image/gif",
}

-- XML cấm các ký tự điều khiển, chỉ cần một ký tự lọt vào là cả chương hỏng.
local function escape(value)
    value = tostring(value or ""):gsub("[%z\1-\8\11\12\14-\31]", "")
    return Util.encodeHtml(value)
end

-- HTML của nguồn truyện không bảo đảm đúng XML, nên chỉ giữ chữ và ngắt đoạn.
local function paragraphs(body)
    local article = body:match("<article[^>]*>([%s%S]*)</article>")
    local result = {}
    for line in Util.stripTags(article or body):gmatch("[^\n]+") do
        if line:find("%S") then
            result[#result + 1] = "<p>" .. escape(line) .. "</p>"
        end
    end
    return table.concat(result, "\n")
end

local function page(title, content)
    return table.concat({
        '<?xml version="1.0" encoding="utf-8"?>',
        '<!DOCTYPE html PUBLIC "-//W3C//DTD XHTML 1.1//EN" "http://www.w3.org/TR/xhtml11/DTD/xhtml11.dtd">',
        '<html xmlns="http://www.w3.org/1999/xhtml" xml:lang="vi">',
        "<head><title>" .. escape(title) .. "</title>",
        '<link rel="stylesheet" type="text/css" href="style.css"/></head>',
        "<body>",
        content,
        "</body></html>",
    }, "\n")
end

local function buildEntries(book)
    local manifest = {
        '<item id="ncx" href="toc.ncx" media-type="application/x-dtbncx+xml"/>',
        '<item id="style" href="style.css" media-type="text/css"/>',
    }
    local spine, nav_points, toc_links, pages = {}, {}, {}, {}
    local metadata_cover = ""

    local function addPage(id, title, content, in_ncx)
        local name = id .. ".xhtml"
        manifest[#manifest + 1] = string.format(
            '<item id="%s" href="%s" media-type="application/xhtml+xml"/>', id, name)
        spine[#spine + 1] = string.format('<itemref idref="%s"/>', id)
        pages[#pages + 1] = { "OEBPS/" .. name, page(title, content) }
        if in_ncx then
            local order = #nav_points + 1
            nav_points[order] = string.format(
                '<navPoint id="nav%d" playOrder="%d"><navLabel><text>%s</text></navLabel><content src="%s"/></navPoint>',
                order, order, escape(title), name)
        end
    end

    local cover_entry
    if book.include_cover then
        local content = "<h1>" .. escape(book.title) .. "</h1>"
        local cover = book.cover
        if cover and IMAGE_TYPES[cover.extension] then
            local name = "cover." .. cover.extension
            manifest[#manifest + 1] = string.format(
                '<item id="cover-image" href="%s" media-type="%s"/>', name, IMAGE_TYPES[cover.extension])
            metadata_cover = '<meta name="cover" content="cover-image"/>'
            cover_entry = { "OEBPS/" .. name, cover.data }
            content = '<div class="cover"><img src="' .. name .. '" alt="Cover"/></div>\n' .. content
        end
        addPage("title-page", book.title, content, false)
    end

    if book.include_toc then
        for index, chapter in ipairs(book.chapters) do
            toc_links[index] = string.format('<p><a href="chap-%d.xhtml">%s</a></p>', index, escape(chapter.title))
        end
        addPage("toc-page", "Mục lục",
            '<div class="toc">\n<h2>MỤC LỤC TRUYỆN</h2>\n' .. table.concat(toc_links, "\n") .. "\n</div>", false)
    end

    for index, chapter in ipairs(book.chapters) do
        addPage("chap-" .. index, chapter.title,
            "<h1>" .. escape(chapter.title) .. "</h1>\n" .. paragraphs(chapter.body), true)
    end

    local identifier = "urn:truyenviet:" .. escape(book.identifier)
    local opf = table.concat({
        '<?xml version="1.0" encoding="utf-8"?>',
        '<package xmlns="http://www.idpf.org/2007/opf" version="2.0" unique-identifier="book-id">',
        '<metadata xmlns:dc="http://purl.org/dc/elements/1.1/">',
        '<dc:identifier id="book-id">' .. identifier .. "</dc:identifier>",
        "<dc:title>" .. escape(book.title) .. "</dc:title>",
        "<dc:language>vi</dc:language>",
        metadata_cover,
        "</metadata>",
        "<manifest>",
        table.concat(manifest, "\n"),
        "</manifest>",
        '<spine toc="ncx">',
        table.concat(spine, "\n"),
        "</spine>",
        "</package>",
    }, "\n")
    local ncx = table.concat({
        '<?xml version="1.0" encoding="utf-8"?>',
        '<ncx xmlns="http://www.daisy.org/z3986/2005/ncx/" version="2005-1">',
        '<head><meta name="dtb:uid" content="' .. identifier .. '"/></head>',
        "<docTitle><text>" .. escape(book.title) .. "</text></docTitle>",
        "<navMap>",
        table.concat(nav_points, "\n"),
        "</navMap>",
        "</ncx>",
    }, "\n")

    local entries = {
        { "META-INF/container.xml", table.concat({
            '<?xml version="1.0" encoding="utf-8"?>',
            '<container version="1.0" xmlns="urn:oasis:names:tc:opendocument:xmlns:container">',
            '<rootfiles><rootfile full-path="OEBPS/content.opf" media-type="application/oebps-package+xml"/></rootfiles>',
            "</container>",
        }, "\n") },
        { "OEBPS/content.opf", opf },
        { "OEBPS/toc.ncx", ncx },
        { "OEBPS/style.css", STYLE },
    }
    if cover_entry then
        entries[#entries + 1] = cover_entry
    end
    for _, entry in ipairs(pages) do
        entries[#entries + 1] = entry
    end
    return entries
end

-- book: { title, identifier, chapters = { { title, body } }, include_cover,
-- include_toc, cover = { data, extension } }
function EpubWriter.write(path, book)
    local Archiver = require("ffi/archiver")
    local archive = Archiver.Writer:new()
    if not archive:open(path, "zip") then
        return nil, archive.err or "Không thể tạo tệp EPUB"
    end

    local ok, result = pcall(function()
        -- Chuẩn EPUB: mimetype đứng đầu và không nén.
        archive:setZipCompression("store")
        if not archive:addFileFromMemory("mimetype", "application/epub+zip") then
            return false
        end
        archive:setZipCompression("deflate")
        for _, entry in ipairs(buildEntries(book)) do
            if not archive:addFileFromMemory(entry[1], entry[2]) then
                return false
            end
        end
        return true
    end)
    local err = archive.err
    archive:close()

    if ok and result then
        return true
    end
    os.remove(path)
    return nil, "Không thể ghi tệp EPUB: " .. tostring(ok and err or result)
end

return EpubWriter
