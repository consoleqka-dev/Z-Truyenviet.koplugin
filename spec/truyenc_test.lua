package.path = "./truyenviet.koplugin/?.lua;" .. package.path

package.loaded["truyenviet/http_client"] = {
    get = function() return nil, "HTTP 404" end,
}
package.loaded["util"] = {
    htmlEntitiesToUtf8 = function(value) return value end,
    urlEncode = function(value) return value end,
}
package.loaded["socket.url"] = {
    absolute = function(_, href) return href end,
}

local Source = require("truyenviet/sources/truyenc")

assert(Source.search == nil,
    "TruyenC không có tìm kiếm: khai báo search sẽ luôn trả 0 kết quả")
assert(type(Source.getCompleted) == "function", "vẫn duyệt được danh sách")

print("TruyenC tests passed: 2 assertions")
