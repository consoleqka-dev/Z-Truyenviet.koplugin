package.path = "./truyenviet.koplugin/?.lua;" .. package.path

local reply
local http = {}
function http.request()
    return unpack(reply)
end
package.loaded["socket.http"] = http
package.loaded["ltn12"] = {
    sink = { table = function(t) return t end },
    source = { string = function(value) return value end },
}
package.loaded["socket"] = {
    skip = function(n, ...) return select(n + 1, ...) end,
    select = function() end,
}
package.loaded["socket.url"] = {
    parse = function(url) return { scheme = url:match("^(%a+):") } end,
}
package.loaded["socketutil"] = {}
package.loaded["util"] = {}
package.loaded["truyenviet/debugger"] = {
    write = function() end,
    verbose = function() end,
    isVerbose = function() return false end,
}
package.loaded["truyenviet/async_pool"] = { inPoolThread = function() return false end }

local commands = {}
local curl_output
io.popen = function(command)
    table.insert(commands, command)
    return {
        read = function() return curl_output end,
        close = function() return true end,
    }
end

local Http = require("truyenviet/http_client")

local assertions = 0
local function assertEqual(expected, actual, message)
    assertions = assertions + 1
    if expected ~= actual then
        error(string.format("%s: expected %s, got %s", message, tostring(expected), tostring(actual)))
    end
end

-- Kết nối trực tiếp hỏng thì chuyển sang curl.
reply = { nil, "connection refused" }
curl_output = "noi dung\n__tvexit:0\n"
local content, err = Http:get("https://site.test/a")
assertEqual("noi dung\n", content, "bỏ dấu mã thoát khỏi nội dung curl")
assertEqual(true, commands[1]:find("--connect-timeout 15", 1, true) ~= nil, "curl có giới hạn kết nối")
assertEqual(true, commands[1]:find("--speed-time 30", 1, true) ~= nil, "curl bỏ đường truyền đứng")
assertEqual(true, commands[1]:find("--max-time", 1, true) == nil, "không cắt file lớn")

curl_output = "\0\1nhị phân__tvexit:0\n"
content = Http:get("https://site.test/b")
assertEqual("\0\1nhị phân", content, "giữ nguyên dữ liệu nhị phân")

curl_output = "nua chung__tvexit:28\n"
content, err = Http:get("https://site.test/c")
assertEqual(nil, content, "dữ liệu bị cắt không được coi là thành công")
assertEqual(true, err ~= nil, "có thông báo lỗi khi curl hết giờ")

reply = { 1, 403, { ["cf-mitigated"] = "challenge" }, "HTTP/1.1 403" }
content, err = Http:get("https://site.test/d")
assertEqual(nil, content, "trang chặn bot không trả nội dung")
assertEqual(true, err:find("Cloudflare", 1, true) ~= nil, "nhận ra chặn bot qua header")

reply = { 1, 403, {}, "HTTP/1.1 403" }
content, err = Http:get("https://site.test/e")
assertEqual(true, err:find("Cloudflare", 1, true) == nil, "403 thường không bị gọi là Cloudflare")

print(string.format("http_client_test: %d assertions passed", assertions))
