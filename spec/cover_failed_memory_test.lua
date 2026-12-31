package.path = "./truyenviet.koplugin/?.lua;" .. package.path

local reply
local requests = 0
package.loaded["truyenviet/http_client"] = {
    requestAsync = function()
        requests = requests + 1
        return unpack(reply)
    end,
}
package.loaded["truyenviet/async_pool"] = { inPoolThread = function() return false end }
package.loaded["truyenviet/debugger"] = { write = function() end }
package.loaded["truyenviet/image_utils"] = { isSupported = function() return false end }
package.loaded["truyenviet/storage"] = { getCoverCacheDir = function() return "/nonexistent" end }
package.loaded["truyenviet/helpers"] = { stableHash = function(value) return value:sub(-8) end }
package.loaded["ffi/util"] = { joinPath = function(left, right) return left .. "/" .. right end }
package.loaded["libs/libkoreader-lfs"] = { attributes = function() return nil end }

local CoverCache = require("truyenviet/cover_cache")
local source = { id = "demo", base_url = "https://site.test" }

local assertions = 0
local function assertEqual(expected, actual, message)
    assertions = assertions + 1
    if expected ~= actual then
        error(string.format("%s: expected %s, got %s", message, tostring(expected), tostring(actual)))
    end
end

local function downloadTwice(name, response)
    reply = response
    requests = 0
    local story = { cover_url = "https://site.test/" .. name .. ".jpg" }
    CoverCache:download(story, source)
    local path, err = CoverCache:download(story, source)
    assertEqual(nil, path, name .. " không có đường dẫn ảnh")
    assertEqual(true, err ~= nil, name .. " vẫn trả lý do lỗi")
    return requests
end

assertEqual(1, downloadTwice("404", { nil, "HTTP 404", {}, 404 }), "404 được ghi nhớ")
assertEqual(1, downloadTwice("khong-phai-anh", { "<html>", nil, {}, 200 }), "nội dung không phải ảnh được ghi nhớ")
assertEqual(2, downloadTwice("mat-mang", { nil, "timeout" }), "lỗi mạng được thử lại")
assertEqual(2, downloadTwice("qua-tai", { nil, "HTTP 429", {}, 429 }), "429 được thử lại")
assertEqual(2, downloadTwice("chan-bot", { nil, "Bị chặn bởi Cloudflare", {}, 403 }), "trang chặn bot được thử lại")

CoverCache:forgetFailures()
assertEqual(1, downloadTwice("404", { nil, "HTTP 404", {}, 404 }), "xóa bộ nhớ đệm thì thử lại")

print(string.format("cover_failed_memory_test: %d assertions passed", assertions))
