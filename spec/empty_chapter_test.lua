package.path = "./truyenviet.koplugin/?.lua;" .. package.path

local output_path = os.tmpname()
os.remove(output_path)

package.preload["ffi/archiver"] = function() return { Writer = {} } end
package.preload["libs/libkoreader-lfs"] = function() return { attributes = function() end } end
package.preload["socket"] = function() return { sleep = function() end } end
package.preload["truyenviet/debugger"] = function() return { write = function() end } end
package.preload["truyenviet/storage"] = function()
    return { getChapterPath = function() return output_path end }
end
package.preload["truyenviet/http_client"] = function() return {} end
package.preload["util"] = function()
    return {
        htmlEntitiesToUtf8 = function(value) return value end,
        urlEncode = function(value) return value end,
    }
end
package.preload["socket.url"] = function()
    return {
        absolute = function(base, href)
            if href:match("^https?://") then
                return href
            end
            return base:match("^(https?://[^/]+)") .. href
        end,
    }
end

local Util = require("truyenviet/helpers")

assert(not Util.hasReadableContent(nil))
assert(not Util.hasReadableContent("<div><div></div>&nbsp;\194\160 \n</div>"))
assert(Util.hasReadableContent("<p>Chữ</p>"))
assert(Util.hasReadableContent('<div><img src="a.jpg"></div>'), "chương toàn ảnh vẫn hợp lệ")

-- Chương chữ rỗng thì không được lưu thành file (sẽ bị coi là đã tải).
local DocumentBuilder = require("truyenviet/document_builder")
local story = { title = "Truyện", url = "https://example.test/truyen" }
local path, err = DocumentBuilder:buildText(
    { id = "s", name = "Nguồn" },
    story,
    { title = "Chương 1", url = "https://example.test/c1" },
    { title = "Chương 1", content = "<div></div><div></div>" }
)
assert(path == nil and err == "Trang trả về chương trống nên không lưu", tostring(err))
assert(io.open(output_path, "rb") == nil, "không được tạo file cho chương trống")

-- TruyenDich xáo trộn nội dung: báo đúng nguyên nhân thay vì trả chương trắng.
local Truyendich = require("truyenviet/sources/truyendich")
local payload, parse_err = Truyendich:parseChapter(
    '<article><div class="mystic-cipher">𓀀</div>'
        .. '<div id="original-content-tab"><div></div><div></div></div></article>',
    { title = "Chương 1", url = "https://truyendich.me/doc-truyen/a/chuong-1" }
)
assert(payload == nil and parse_err:find("mã hoá", 1, true), tostring(parse_err))

-- TruyenQQ khoá chương sau đăng nhập: không đổ lỗi cho tên miền.
local TruyenQQ = require("truyenviet/sources/truyenqq")
local images, locked_err = TruyenQQ:parseChapter(
    '<div class="reading-content"><h2>Truyện này yêu cầu đăng nhập</h2></div>',
    { title = "Chapter 8", url = TruyenQQ.base_url .. "/truyen/chapter-8" }
)
assert(images == nil and locked_err:find("đăng nhập Google", 1, true), tostring(locked_err))

print("empty_chapter_test: passed")
