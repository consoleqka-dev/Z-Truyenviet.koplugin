-- URL đã lưu từ tên miền cũ (bị nhà mạng chặn) phải được gửi tới tên miền
-- hiện tại của nguồn; tên miền người dùng tự đặt thì giữ nguyên.
local root = "."
package.path = table.concat({
    root .. "/truyenviet.koplugin/?.lua",
    root .. "/truyenviet.koplugin/?/init.lua",
    package.path,
}, ";")

local requests = {}
local Http = {}

function Http:get(url, headers)
    requests[#requests + 1] = { url = url, headers = headers or {} }
    return nil, "offline"
end

function Http:requestAsync(method, url, body, headers)
    requests[#requests + 1] = { url = url, body = body, headers = headers or {} }
    return nil, "offline"
end

package.preload["truyenviet/http_client"] = function()
    return Http
end
package.preload["truyenviet/debugger"] = function()
    return { write = function() end }
end
package.preload["socket.url"] = function()
    return {
        absolute = function(base, href)
            if href:match("^https?://") then
                return href
            end
            return base:gsub("/+$", "") .. "/" .. href:gsub("^/+", "")
        end,
    }
end
package.preload["util"] = function()
    return {
        htmlEntitiesToUtf8 = function(value) return value end,
        urlEncode = function(value) return value end,
        stringLower = function(value) return value:lower() end,
    }
end

local function assertEqual(actual, expected, label)
    if actual ~= expected then
        error(string.format("%s: expected %q, got %q", label, tostring(expected), tostring(actual)), 2)
    end
end

local function lastRequest()
    return requests[#requests]
end

local ZetTruyen = require("truyenviet/sources/zettruyen")
local Truyendich = require("truyenviet/sources/truyendich")

-- ZetTruyen: truyện lưu trên zettruyen4 tải từ tên miền hiện tại.
assertEqual(ZetTruyen.base_url, "https://www.zettruyen6.com", "zettruyen base_url")

ZetTruyen:getStoryDetails({ url = "https://www.zettruyen4.com/truyen-tranh/one-piece" })
assertEqual(lastRequest().url, "https://www.zettruyen6.com/truyen-tranh/one-piece", "zettruyen story url")
assertEqual(lastRequest().headers["Referer"], "https://www.zettruyen6.com/", "zettruyen story referer")

ZetTruyen:getChapter({ url = "https://zettruyen5.com/truyen-tranh/one-piece/chuong-1" })
assertEqual(lastRequest().url, "https://www.zettruyen6.com/truyen-tranh/one-piece/chuong-1", "zettruyen chapter url")

ZetTruyen:fetchChapters({ url = "https://www.zettruyen4.com/truyen-tranh/one-piece" })
assertEqual(
    lastRequest().url,
    "https://www.zettruyen6.com/api/comics/one-piece/chapters?page=1&per_page=100&order=asc",
    "zettruyen chapters api"
)

-- Tên miền không thuộc họ zettruyenN (người dùng tự đặt) giữ nguyên.
ZetTruyen:getStoryDetails({ url = "https://mirror.example.org/truyen-tranh/one-piece" })
assertEqual(lastRequest().url, "https://mirror.example.org/truyen-tranh/one-piece", "zettruyen custom host")

-- Truyendich: .us (và .space/.ai/.fit cũ) chuyển sang .me.
assertEqual(Truyendich.base_url, "https://truyendich.me", "truyendich base_url")

Truyendich:getChapter({ url = "https://truyendich.space/doc-truyen/abc/chuong-1" })
assertEqual(lastRequest().url, "https://truyendich.me/doc-truyen/abc/chuong-1", "truyendich .space chapter")

Truyendich:getChapter({ url = "https://truyendich.ai/doc-truyen/abc/chuong-2" })
assertEqual(lastRequest().url, "https://truyendich.me/doc-truyen/abc/chuong-2", "truyendich .ai chapter")

Truyendich:getStoryPage({ url = "https://truyendich.us/doc-truyen/abc" }, 2)
assertEqual(lastRequest().url, "https://truyendich.me/doc-truyen/abc/trang-2", "truyendich .us story page")

-- AzTruyen: header đi đúng chỗ header, lệnh GET không có nội dung gửi đi.
local AzTruyen = require("truyenviet/sources/aztruyen")
AzTruyen:getChapterAsync({ url = AzTruyen.base_url .. "/abc/chuong-1" })
assertEqual(lastRequest().body, nil, "aztruyen chapter request has no body")
assertEqual(lastRequest().headers["Referer"] ~= nil, true, "aztruyen chapter referer")

print("source_domains_test: OK")
