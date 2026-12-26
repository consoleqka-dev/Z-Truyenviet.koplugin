local root = "."
package.path = table.concat({
    root .. "/truyenviet.koplugin/?.lua",
    root .. "/truyenviet.koplugin/?/init.lua",
    root .. "/spec/?.lua",
    package.path,
}, ";")

local temp_root = os.tmpname()
os.remove(temp_root)
assert(os.execute("mkdir -p '" .. temp_root .. "'"))

local function join(a, b)
    return a .. "/" .. b
end

local function readFile(path)
    local file = io.open(path, "rb")
    if not file then
        return nil
    end
    local content = file:read("*a")
    file:close()
    return content
end

local function writeFile(path, content)
    local file = assert(io.open(path, "wb"))
    file:write(content)
    file:close()
end

local modified_at = {}
local lfs = {}
function lfs.attributes(path, what)
    local file = io.open(path, "rb")
    if not file then
        return nil
    end
    local size = file:seek("end")
    file:close()
    local attributes = { mode = "file", size = size, modification = modified_at[path] or os.time() }
    if what then
        return attributes[what]
    end
    return attributes
end
function lfs.rmdir(path)
    return os.remove(path)
end

-- Máy chủ giả, cư xử như LuaSocket: trang lỗi cũng được đẩy vào sink.
local server = { files = {}, requests = {} }
local http = {}
function http.request(request)
    table.insert(server.requests, request)
    if server.down then
        return nil, "connection refused"
    end
    local body = server.files[request.url]
    local code, headers = 200, {}
    local range = request.headers.Range
    if server.fail_get and range ~= "bytes=0-0" then
        body, code = "<html>quota exceeded</html>", server.fail_get
    elseif not body then
        body, code = "Not Found", 404
    elseif range and not server.no_range then
        local from, to = range:match("^bytes=(%d+)%-(%d*)$")
        from = tonumber(from)
        to = tonumber(to) or #body - 1
        headers["content-range"] = string.format("bytes %d-%d/%d", from, to, #body)
        body, code = body:sub(from + 1, to + 1), 206
    end
    headers["content-length"] = tostring(#body)
    local limit = server.cut_after or #body
    for index = 1, math.min(#body, limit), 4 do
        request.sink(body:sub(index, math.min(index + 3, limit)))
    end
    if server.cut_after and limit < #body then
        return nil, "closed"
    end
    request.sink(nil)
    return 1, code, headers
end

local cloud_servers
local saved_server = ""
package.preload["socket.http"] = function() return http end
package.preload["socket.url"] = function()
    return { absolute = function(_, href) return href end }
end
package.preload["ltn12"] = function()
    return {
        sink = {
            file = function(handle)
                return function(chunk)
                    if not chunk then
                        handle:close()
                        return 1
                    end
                    local ok, err = handle:write(chunk)
                    return ok and 1, err
                end
            end,
            null = function()
                return function() return 1 end
            end,
        },
    }
end
package.preload["libs/libkoreader-lfs"] = function() return lfs end
package.preload["util"] = function()
    return {
        stringLower = string.lower,
        htmlEntitiesToUtf8 = function(value) return value end,
        makePath = function(path) os.execute("mkdir -p '" .. path .. "'") end,
        diskUsage = function() return { available = 123456 } end,
    }
end
package.preload["ffi/util"] = function() return { joinPath = join } end
package.preload["datastorage"] = function()
    return { getSettingsDir = function() return temp_root end }
end
package.preload["luasettings"] = function()
    return {
        open = function()
            return { readSetting = function() return cloud_servers end }
        end,
    }
end
package.preload["json"] = function()
    local MiniJson = require("support/mini_json")
    return { decode = MiniJson.decode }
end
package.preload["truyenviet/storage"] = function()
    return {
        initialize = function() end,
        getRootDir = function() return temp_root end,
        getDriveServer = function() return saved_server end,
    }
end

local DriveLibrary = require("truyenviet/drive_library")
local FileDownloader = require("truyenviet/file_downloader")

local tests_run = 0
local function check(condition, message)
    tests_run = tests_run + 1
    if not condition then
        error(message, 2)
    end
end

-- ============ Địa chỉ máy chủ ============

check(DriveLibrary.normalizeServer(" 10.0.0.1:8780/truyen/ ") == "http://10.0.0.1:8780", "thêm http, bỏ /truyen")
check(DriveLibrary.normalizeServer("https://host.test/index") == "https://host.test", "giữ https, bỏ /index")
check(DriveLibrary.normalizeServer("") == nil, "trống")
check(DriveLibrary.normalizeServer("a b") == nil, "có khoảng trắng")
check(DriveLibrary.normalizeServer("ftp://host.test") == nil, "không phải http")

check(DriveLibrary.getServer() == nil, "chưa cấu hình")
writeFile(join(temp_root, "cloudstorage.lua"), "return {}")
cloud_servers = {
    { type = "dropbox", name = "TruyenDrive", address = "http://sai.test" },
    { type = "webdav", name = "truyendrive", address = "http://10.0.0.2:8780/" },
}
check(DriveLibrary.getServer() == "http://10.0.0.2:8780", "lấy từ mục WebDAV")
saved_server = "10.0.0.3:8780"
check(DriveLibrary.getServer() == "http://10.0.0.3:8780", "cài đặt của plugin được ưu tiên")

check(
    DriveLibrary.fileUrl("http://h", "Bộ A #1", "Tập 1/a?.cbz")
        == "http://h/truyen/B%E1%BB%99%20A%20%231/T%E1%BA%ADp%201/a%3F.cbz",
    "mã hóa từng đoạn, giữ dấu /"
)

-- ============ Danh mục và tìm kiếm ============

local index_json = [==[{"v":1,"generated":1,"series":[
 {"n":"Thanh Gươm Diệt Quỷ","k":"thanh guom diet quy","f":[["v10.pdf",30,"id10"],["v2.pdf",20,"id2"],["Ngoại truyện/a.cbz",5,"ida"]]},
 {"n":"Gươm thần","k":"guom than","f":[["x.pdf",1,"x"]]},
 {"n":"7 Seeds","k":"7 seeds","f":[["7 Seeds v01.pdf",1,"s"]]}
]}]==]

saved_server = "http://h"
check(DriveLibrary.loadIndex() == nil and DriveLibrary.isIndexStale(), "chưa có danh mục")
local ok, err = DriveLibrary.refreshIndex("http://h")
check(ok == nil and err:find("danh mục"), "máy chủ không có danh mục: " .. tostring(err))
server.files["http://h/index/index.json"] = index_json
check(DriveLibrary.refreshIndex("http://h"), "tải được danh mục")
local index = DriveLibrary.loadIndex()
check(index and #index.series == 3, "đọc danh mục")
check(index.series[1].n == "7 Seeds" and index.series[3].n == "Thanh Gươm Diệt Quỷ", "xếp theo tên không dấu")
check(not DriveLibrary.isIndexStale(), "vừa tải thì còn mới")
modified_at[DriveLibrary.getIndexPath()] = os.time() - DriveLibrary.index_max_age - 10
check(DriveLibrary.isIndexStale(), "quá một ngày thì cũ")

server.files["http://h/index/index.json"] = "<html>lỗi</html>"
ok = DriveLibrary.refreshIndex("http://h")
check(ok == nil and DriveLibrary.loadIndex() ~= nil, "danh mục hỏng không đè bản cũ")
check(readFile(DriveLibrary.getIndexPath()) == index_json, "giữ nguyên nội dung cũ")

check(DriveLibrary.fold("  Thanh-Gươm: DIỆT quỷ!  ") == "thanh guom diet quy", "bỏ dấu và dấu câu")
check(DriveLibrary.fold("Gu\204\155o\204\155m") == "guom", "bỏ dấu rời")
local results = DriveLibrary.search(index, "gươm")
check(#results == 2 and results[1].n == "Gươm thần", "tên bắt đầu bằng từ khóa xếp trước")
results = DriveLibrary.search(index, "quy guom")
check(#results == 1 and results[1].n == "Thanh Gươm Diệt Quỷ", "đủ mọi từ, không cần đúng thứ tự")
check(#DriveLibrary.search(index, "khong co") == 0, "không khớp")
check(#DriveLibrary.search(index, "  ?! ") == 0, "từ khóa rỗng")

local files = DriveLibrary.listFiles(index.series[3])
check(files[1].name == "v2.pdf" and files[2].name == "v10.pdf", "xếp theo số")
check(files[3].dir == "Ngoại truyện" and files[3].name == "a.cbz" and files[3].size == 5, "thư mục con ở sau")

-- ============ Đường dẫn trên máy ============

check(
    DriveLibrary.localPath("A: B?", { path = "d/e.pdf", id = "1" }) == temp_root .. "/drive_manga/A_ B_/d - e.pdf",
    "tên an toàn, gộp thư mục con"
)
local long_path = DriveLibrary.localPath("A", { path = string.rep("ệ", 100) .. ".pdf", id = "abcdefgh12345678" })
local long_name = long_path:match("[^/]+$")
check(#long_name <= DriveLibrary.max_name_bytes, "cắt tên quá dài")
check(long_name:find(" ~12345678%.pdf$"), "giữ đuôi file và mã")
check(long_name:match("^(.-) ~"):gsub("ệ", "") == "", "không cắt giữa ký tự")
check(DriveLibrary.formatSize(1) == "1 MB" and DriveLibrary.formatSize(1610612736) == "1.5 GB", "cỡ file")
check(DriveLibrary.freeSpace() == 123456, "chỗ trống")

-- ============ Tải file ============

local content = string.rep("0123456789", 5)
local url = "http://h/truyen/a.pdf"
server.files[url] = content
local target = join(temp_root, "dl/a.pdf")

local seen = {}
check(FileDownloader.download(url, target, #content, function(bytes) seen[#seen + 1] = bytes end), "tải mới")
check(readFile(target) == content and readFile(target .. ".part") == nil, "đủ nội dung, không còn .part")
check(seen[1] == 4 and seen[#seen] == #content, "báo tiến độ theo số byte")
os.remove(target)

server.cut_after = 20
ok, err = FileDownloader.download(url, target, #content)
check(ok == nil and err:find("Không kết nối"), "đứt giữa chừng")
check(readFile(target .. ".part") == content:sub(1, 20) and readFile(target) == nil, "giữ phần đã tải")
server.cut_after = nil

server.fail_get = 503
ok, err = FileDownloader.download(url, target, #content)
check(ok == nil and err:find("503"), "máy chủ lỗi khi tải tiếp")
check(readFile(target .. ".part") == content:sub(1, 20), "trang lỗi không lẫn vào phần đã tải")
server.fail_get = nil

server.requests = {}
check(FileDownloader.download(url, target, #content), "tải tiếp")
check(server.requests[2].headers.Range == "bytes=20-", "xin đúng phần còn thiếu")
check(readFile(target) == content, "nối đúng")
os.remove(target)

writeFile(target .. ".part", "cũ")
check(FileDownloader.download(url, target, 999), "file trên máy chủ đổi cỡ thì tải lại")
check(readFile(target) == content, "không dùng phần cũ")
os.remove(target)

writeFile(target .. ".part", "xxxxx")
server.no_range = true
check(FileDownloader.download(url, target, #content), "máy chủ không hỗ trợ tải tiếp")
check(readFile(target) == content, "tải lại từ đầu")
server.no_range = nil
os.remove(target)

writeFile(target .. ".part", content)
server.requests = {}
check(FileDownloader.download(url, target, #content) and #server.requests == 1, "đã đủ byte thì chỉ đổi tên")
check(readFile(target) == content, "giữ nội dung")
os.remove(target)

ok, err = FileDownloader.download("http://h/khong-co", target, 10)
check(ok == nil and err:find("không còn"), "404")
check(readFile(target .. ".part") == nil, "không để lại trang lỗi")

server.down = true
writeFile(target .. ".part", "0123")
ok, err = FileDownloader.download(url, target, #content)
check(ok == nil and readFile(target .. ".part") == "0123", "mất mạng thì giữ phần dở")
server.down = nil

check(DriveLibrary.partialSize(target) == 4, "cỡ phần dở")
DriveLibrary.removeLocal(target)
check(DriveLibrary.partialSize(target) == 0, "xóa phần dở")

os.execute("rm -rf '" .. temp_root .. "'")
print("drive_library_test: " .. tests_run .. " kiểm tra đạt")
