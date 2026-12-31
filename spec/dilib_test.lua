package.path = "./truyenviet.koplugin/?.lua;" .. package.path

local requested = {}
local pages = {}
local redirects = {}
local Http = {}
function Http:get(url)
    table.insert(requested, url)
    if pages[url] then
        return pages[url]
    end
    return nil, "HTTP 500"
end
function Http:request(_, url, _, _, options)
    table.insert(requested, url)
    assert(options and options.redirect == false, "không được tự theo chuyển hướng")
    if redirects[url] then
        return nil, "HTTP 301", { location = redirects[url] }, 301
    end
    return "<html></html>", nil, {}, 200
end
package.loaded["truyenviet/http_client"] = Http
package.loaded["truyenviet/debugger"] = { write = function() end }
package.loaded["truyenviet/storage"] = {}
package.loaded["util"] = {
    htmlEntitiesToUtf8 = function(value) return value end,
    urlEncode = function(value) return value end,
    stringLower = string.lower,
}
package.loaded["socket.url"] = {
    absolute = function(base, href)
        if href:match("^https?://") then
            return href
        end
        return base:match("^(https?://[^/]+)") .. href
    end,
}

local Dilib = require("truyenviet/sources/dilib")
local GDrive = require("truyenviet/gdrive_downloader")

local assertions = 0
local function assertEqual(expected, actual, message)
    assertions = assertions + 1
    if expected ~= actual then
        error(string.format("%s: expected %s, got %s", message, tostring(expected), tostring(actual)))
    end
end

local base = "https://dilib.vn"
local category = { url = base .. "/thu-vien/" }
local listing = '<a class="woocommerce-LoopProduct-link" title="Sách Demo PDF" href="/demo-1.html">x</a>'
    .. '<b>Trang </b>2/996 '

pages[base .. "/thu-vien/page/2"] = listing
local result = Dilib:getCategoryBooks(category, 2)
assertEqual(base .. "/thu-vien/page/2", requested[1], "trang 2 dùng /page/2")
assertEqual(996, result.total_pages, "đọc tổng số trang")
assertEqual("Demo", result.books[1].title, "tên sách")

pages[base .. "/thu-vien/"] = "không có số trang"
result = Dilib:getCategoryBooks(category, 1)
assertEqual(base .. "/thu-vien/", requested[2], "trang 1 giữ nguyên địa chỉ")
assertEqual(1, result.total_pages, "không có số trang thì coi là một trang")

local book = { title = "Demo", url = base .. "/demo-1.html" }
pages[book.url] = '<h1>Demo</h1><a href="/download/epub/abc">EPUB</a><a href="/download/abc">PDF</a>'
local detail = Dilib:getBookDetail(book)
assertEqual(base .. "/download/abc", detail.pdf_download_url, "link PDF không lấy nhầm EPUB")
assertEqual(base .. "/download/epub/abc", detail.epub_download_url, "link EPUB")
assertEqual(true, detail.has_epub, "có EPUB")

pages[book.url] = '<h1>Demo</h1><a href="/download/epub/abc">EPUB</a>'
detail = Dilib:getBookDetail(book)
assertEqual(false, detail.has_pdf, "sách chỉ có EPUB thì không hiện PDF")

local drive = "https://drive.google.com/u/0/uc?id=1AbCdEfGhIjKlMnOpQrStUvWx&export=download"
redirects[base .. "/download/epub/abc"] = drive
redirects[base .. "/download/abc"] = "/hop/abc"
redirects[base .. "/hop/abc"] = drive
assertEqual(drive, (Dilib:resolveDriveUrl(base .. "/download/abc")), "theo nhiều bước tới Drive")
assertEqual(drive, (Dilib:resolveDriveUrl(drive)), "link Drive giữ nguyên")

local url, err = Dilib:resolveDriveUrl(base .. "/download/missing")
assertEqual(nil, url, "không có chuyển hướng thì báo lỗi")
assertEqual(true, err:find("Google Drive", 1, true) ~= nil, "lỗi nói rõ lý do")

redirects[base .. "/vong"] = base .. "/vong"
assertEqual(nil, (Dilib:resolveDriveUrl(base .. "/vong")), "chuyển hướng vòng thì dừng")

local drive_content, drive_source
GDrive.download = function(_, source_url, path)
    drive_source = source_url
    local file = assert(io.open(path, "wb"))
    file:write(drive_content)
    file:close()
    return path
end

local function exists(path)
    local file = io.open(path, "rb")
    if file then
        file:close()
    end
    return file ~= nil
end

detail = { epub_download_url = base .. "/download/epub/abc", pdf_download_url = base .. "/download/abc" }
local target = os.tmpname()

drive_content = "PK\3\4mimetypeapplication/epub+zip"
assertEqual(target, (Dilib:downloadEpub(detail, target)), "tải EPUB")
assertEqual(drive, drive_source, "GDrive nhận link có ID file")

drive_content = "%PDF-1.4 demo"
assertEqual(target, (Dilib:downloadPdf(detail, target)), "tải PDF")

drive_content = "<html>Quota exceeded</html>"
local path
path, err = Dilib:downloadEpub(detail, target)
assertEqual(nil, path, "trang HTML không được coi là sách")
assertEqual(false, exists(target), "xóa file hỏng")
assertEqual(true, err:find("EPUB", 1, true) ~= nil, "lỗi nói rõ định dạng")

path, err = Dilib:downloadEpub({}, target)
assertEqual(nil, path, "không có link EPUB")
os.remove(target)

print(string.format("dilib: %d checks passed", assertions))
