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
    absolute = function(base, href)
        if href:match("^https?://") then
            return href
        end
        return base:match("^(https?://[^/]+)") .. href
    end,
}

local Source = require("truyenviet/sources/metruyenchuvn")

local passed = 0
local function assertEqual(expected, actual, message)
    if expected ~= actual then
        error(string.format("%s: mong đợi %s, nhận %s",
            message, tostring(expected), tostring(actual)), 2)
    end
    passed = passed + 1
end

local story = { url = Source.base_url .. "/demo", title = "Demo", source_id = Source.id }
responses[story.url] = [[<div onclick="page(77,1)"></div>]]
local list_html = [[{"data":"<ul><li><a href='/demo/chuong-1'>Chương 1<\/a><\/li>]]
    .. [[<li><a href='/demo/chuong-2'>Chương 2<\/a><\/li><\/ul>]]
    .. [[<div><a href='javascript:void(0)' onclick='page(77,1)'>«Đầu<\/a>]]
    .. [[<a href='javascript:void(0)' onclick='page(77,1)'>‹<\/a><a href='#'>1<\/a><\/div>"}]]
responses[Source.base_url .. "/get/listchap/77?page=1"] = list_html
responses[Source.base_url .. "/get/listchap/77?page=2"] = list_html

local result = assert(Source:getStoryPage(story, 1))
assertEqual(2, #result.chapters, "nút phân trang không được tính là chương")
assertEqual("Chương 1", result.chapters[1].title, "tên chương đầu")
assertEqual(Source.base_url .. "/demo/chuong-2", result.chapters[2].url, "link chương cuối")

local locked = { url = Source.base_url .. "/demo/chuong-2", title = "Chương 2" }
responses[locked.url] = [[<h1>Chương 2</h1><div class="truyen"> <div id="formcode">]]
    .. [[<img src="/theme/img/loading.gif" class="loading"></div> </div>]]
    .. [[<div class="getcode"></div>]]
local content, err = Source:getChapter(locked)
assertEqual(nil, content, "chương bị khóa không trả nội dung")
assertEqual(true, err:find("mã quảng cáo", 1, true) ~= nil, "báo rõ lý do khóa")

print(string.format("MeTruyenChuVN tests passed: %d assertions", passed))
