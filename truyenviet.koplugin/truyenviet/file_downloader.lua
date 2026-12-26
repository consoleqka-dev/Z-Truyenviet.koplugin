-- Tải file lớn thẳng xuống đĩa qua HTTP, tải tiếp được chỗ dở.
-- HttpClient gom cả nội dung vào RAM nên không dùng được cho file hàng trăm MB.
-- Ghi vào "<file>.part", đủ byte mới đổi tên: có file đích nghĩa là tải trọn.
local http = require("socket.http")
local lfs = require("libs/libkoreader-lfs")
local ltn12 = require("ltn12")
local ko_util = require("util")

local ok_socketutil, socketutil = pcall(require, "socketutil")

local FileDownloader = {
    block_timeout = 30,
}

local function fileSize(path)
    return lfs.attributes(path, "size") or 0
end

-- Cắt file về đúng `length` byte. Không cắt được thì trả false.
local function truncate(path, length)
    local ok_ffi, ffi = pcall(require, "ffi")
    if not ok_ffi or (ffi.sizeof("long") < 8 and length >= 2147483647) then
        return false
    end
    -- Đã khai báo ở nơi khác thì cdef lỗi, vẫn dùng được khai báo cũ.
    pcall(ffi.cdef, "int truncate(const char *path, long length);")
    local ok, result = pcall(function()
        return ffi.C.truncate(path, length)
    end)
    return ok and result == 0
end

-- Một request GET. Không qua proxy của KOReader: máy chủ là máy riêng.
local function request(url, headers, sink, block_timeout)
    local old_proxy = http.PROXY
    http.PROXY = nil
    if ok_socketutil and socketutil.set_timeout then
        socketutil:set_timeout(block_timeout or FileDownloader.block_timeout, -1)
    end
    -- Bản gốc nếu HttpClient đã bọc http.request: không ghi địa chỉ vào log.
    local send = http._original_request or http.request
    local ok, result, code, response_headers = pcall(send, {
        url = url,
        method = "GET",
        headers = headers,
        sink = sink,
    })
    if ok_socketutil and socketutil.reset_timeout then
        socketutil:reset_timeout()
    end
    http.PROXY = old_proxy
    if not ok then
        return nil, tostring(result)
    end
    if not result then
        return nil, tostring(code or "không kết nối được")
    end
    return tonumber(code) or code, nil, response_headers or {}
end

local function connectionError(err)
    return "Không kết nối được máy chủ (kiểm tra Wi-Fi và Tailscale): " .. tostring(err)
end

local function statusError(code)
    if code == 404 then
        return "File không còn trên máy chủ, hãy cập nhật danh mục"
    end
    return "Máy chủ trả lỗi HTTP " .. tostring(code)
end

-- Hỏi 1 byte trước khi tải tiếp: máy chủ còn file, hỗ trợ tải tiếp, và cỡ file.
local function probeTotal(url, block_timeout)
    local code, err, headers = request(url, { Range = "bytes=0-0" }, ltn12.sink.null(), block_timeout)
    if not code then
        return nil, connectionError(err)
    end
    if code == 206 then
        return tonumber(tostring(headers["content-range"] or ""):match("/(%d+)%s*$")) or false
    end
    if code == 200 then
        return false
    end
    return nil, statusError(code)
end

-- expected_size theo danh mục (có thể nil); on_progress(số byte đã có trên đĩa).
-- Trả về true, hoặc nil và lỗi; lỗi giữa chừng thì giữ .part để tải tiếp.
function FileDownloader.download(url, save_path, expected_size, on_progress, options)
    options = options or {}
    local part_path = save_path .. ".part"
    local dir = save_path:match("^(.*)/[^/]*$")
    if dir then
        ko_util.makePath(dir)
    end

    local offset = fileSize(part_path)
    local total
    if offset > 0 then
        local err
        total, err = probeTotal(url, options.block_timeout)
        if total == nil then
            return nil, err
        end
        -- Máy chủ không cho tải tiếp, hoặc file đã đổi: tải lại từ đầu.
        if not total or (expected_size and total ~= expected_size) or offset > total then
            os.remove(part_path)
            offset, total = 0, nil
        end
    end

    if not total or offset < total then
        local file, open_error = io.open(part_path, offset > 0 and "ab" or "wb")
        if not file then
            return nil, "Không ghi được file: " .. tostring(open_error)
        end
        local received = offset
        local write_error
        local file_sink = ltn12.sink.file(file)
        local function sink(chunk, err)
            local ok, sink_error = file_sink(chunk, err)
            if not ok then
                write_error = sink_error
            elseif chunk and #chunk > 0 then
                received = received + #chunk
                if on_progress then
                    on_progress(received)
                end
            end
            return ok, sink_error
        end

        local headers = offset > 0 and { Range = "bytes=" .. offset .. "-" } or {}
        local code, request_error, response_headers = request(url, headers, sink, options.block_timeout)
        -- ltn12.sink.file đóng file khi hết dữ liệu; lỗi giữa chừng thì đóng ở đây.
        pcall(file.close, file)

        if write_error then
            return nil, "Không ghi được file: " .. tostring(write_error)
        end
        if not code then
            return nil, connectionError(request_error)
        end
        if code ~= (offset > 0 and 206 or 200) then
            -- LuaSocket ghi cả nội dung trang lỗi vào file: cắt bỏ để phần tải
            -- dở không lẫn rác, không cắt được thì bỏ cả file.
            if offset == 0 or not truncate(part_path, offset) then
                os.remove(part_path)
            end
            return nil, statusError(code)
        end
        total = total or tonumber(response_headers["content-length"]) or expected_size
    end

    local size = fileSize(part_path)
    if total and size < total then
        return nil, "Tải chưa đủ, tải lại để tiếp tục từ chỗ dở"
    end
    if total and size > total then
        os.remove(part_path)
        return nil, "File tải về sai cỡ, hãy tải lại"
    end
    local renamed, rename_error = os.rename(part_path, save_path)
    if not renamed then
        return nil, "Không lưu được file: " .. tostring(rename_error)
    end
    return true
end

return FileDownloader
