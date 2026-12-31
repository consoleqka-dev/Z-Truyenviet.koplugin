package.path = "./truyenviet.koplugin/?.lua;" .. package.path

local responses = {}

package.loaded["truyenviet/http_client"] = {
    get = function(_, url)
        if responses[url] then
            return responses[url]
        end
        return nil, "HTTP 404"
    end,
}
package.loaded["util"] = {
    htmlEntitiesToUtf8 = function(value) return value end,
    urlEncode = function(value) return value end,
}
package.loaded["socket.url"] = {
    absolute = function(_, href) return href end,
}

local Source = require("truyenviet/sources/metruyenvn")

local passed = 0
local function assertEqual(expected, actual, message)
    if expected ~= actual then
        error(string.format("%s: mong đợi %s, nhận %s",
            message, tostring(expected), tostring(actual)), 2)
    end
    passed = passed + 1
end

local function row(href, name)
    return '<tr><td><a class="text-capitalize" href="https://metruyenvn.org/' .. href .. '">'
        .. '<span class="hidden-sm hidden-xs">' .. name .. '</span>'
        .. '<span class="hidden-lg hidden-md">ngắn</span></a></td></tr>'
end

local story = { url = "https://metruyenvn.org/truyen/demo/", title = "Demo" }
responses[story.url] = '<a href="https://metruyenvn.org/chuong-moi-truyen-khac/">Truyện khác</a>'
    .. '<div class="table-wrapper chapter-table"><table>'
    .. row("demo-end/", "Chương END") .. row("demo-part-1/", "Chương 1")
    .. "</table></div>"

local result = assert(Source:getStoryPage(story, 1))
assertEqual(2, #result.chapters, "đọc chương từ bảng, bỏ link ngoài bảng")
assertEqual("Chương 1", result.chapters[1].title, "chương cũ nhất đứng đầu")
assertEqual("https://metruyenvn.org/demo-end/", result.chapters[2].url, "link không có chuong-")

responses[story.url] = '<a href="https://metruyenvn.org/chuong-2/">Chương 2</a>'
    .. '<a href="https://metruyenvn.org/chuong-1/">Chương 1</a>'
result = assert(Source:getStoryPage(story, 1))
assertEqual(2, #result.chapters, "không có bảng thì dùng link chuong-")
assertEqual("Chương 1", result.chapters[1].title, "giữ thứ tự tăng dần")

print(string.format("MeTruyenVN tests passed: %d assertions", passed))
