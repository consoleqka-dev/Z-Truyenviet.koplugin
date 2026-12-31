local TruyenQQ = require("truyenviet/sources/truyenqq")

-- truyenqqko.com là một site TruyenQQ khác, không cùng dữ liệu với
-- truyenqq.com.vn (nguồn "TruyenQQ"). Trang truyện và trang chương cùng khung
-- với tên miền cũ mà TruyenQQ vẫn đọc được, chỉ khác đường dẫn danh sách.
local Source = setmetatable({
    id = "truyenqqko",
    name = "TruyenQQKo",
    base_url = "https://truyenqqko.com",
    paths = {
        hot = "/top-tuan",
        updating = "/truyen-moi-cap-nhat",
        completed = "/truyen-hoan-thanh",
    },
}, { __index = TruyenQQ })

-- Phân trang bằng /trang-N; trang truyện hoàn thành cần giữ thêm ?status=2.
-- `?page=N` bị site bỏ qua và luôn trả trang 1.
function Source:pageUrl(url, page)
    if page <= 1 then
        return url
    end
    local paged = url .. "/trang-" .. page
    if url:sub(-#self.paths.completed) == self.paths.completed then
        paged = paged .. "?status=2"
    end
    return paged
end

return Source
