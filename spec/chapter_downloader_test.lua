local root = "."
package.path = table.concat({
    root .. "/truyenviet.koplugin/?.lua",
    root .. "/truyenviet.koplugin/?/init.lua",
    package.path,
}, ";")

local downloaded = {
    existing = true,
}

package.preload["truyenviet/storage"] = function()
    return {
        isDownloaded = function(_, _, _, chapter)
            return downloaded[chapter.url] == true
        end,
        getChapterPath = function(_, _, _, chapter)
            return "unused-" .. chapter.url
        end,
    }
end

package.preload["truyenviet/document_builder"] = function()
    return {
        build = function(_, _, _, chapter)
            if chapter.url == "build-fail" then
                return nil, "build failed"
            end
            downloaded[chapter.url] = true
            return "downloaded-" .. chapter.url
        end,
    }
end

local ChapterDownloader = require("truyenviet/chapter_downloader")
local tests_run = 0

local function assertEqual(expected, actual, message)
    tests_run = tests_run + 1
    if expected ~= actual then
        error(string.format(
            "%s: expected %s, got %s",
            message,
            tostring(expected),
            tostring(actual)
        ))
    end
end

local source = {
    getChapter = function(_, chapter)
        if chapter.url == "fetch-fail" then
            return nil, "fetch failed"
        end
        return { content = chapter.title }
    end,
}
local story = { title = "Demo", url = "story" }
local chapters = {
    { title = "Đã có", url = "existing" },
    { title = "Tải được", url = "success" },
    { title = "Lỗi tải", url = "fetch-fail" },
    { title = "Lỗi dựng", url = "build-fail" },
}

local pending = ChapterDownloader:listPending(source, story, chapters)
assertEqual(3, #pending, "Pending chapter count")

local result = ChapterDownloader:download(source, story, chapters)
assertEqual(1, result.downloaded, "Downloaded chapter count")
assertEqual(1, result.skipped, "Skipped chapter count")
assertEqual(2, #result.errors, "Failed chapter count")
assertEqual(true, downloaded.success, "Successful chapter is persisted")

-- Chế độ tiến trình con: không yield (kể cả khi đang trong coroutine),
-- không ghi settings, báo tiến độ từng chương, trả first_path.
local settings_touched = false
G_reader_settings = setmetatable({}, {
    __index = function()
        settings_touched = true
        return function() end
    end,
})
downloaded = { existing = true }
local progress = {}
local co = coroutine.create(function()
    return ChapterDownloader:download(source, story, chapters, {
        subprocess = true,
        on_progress = function(status) table.insert(progress, status) end,
    })
end)
local ok, sub_result = coroutine.resume(co)
assertEqual(true, ok, "Subprocess download runs")
assertEqual("dead", coroutine.status(co), "Subprocess download never yields")
assertEqual(1, sub_result.downloaded, "Subprocess downloaded count")
assertEqual("downloaded-success", sub_result.first_path, "First downloaded path is returned")
assertEqual(4, #progress, "Progress reported for every chapter")
assertEqual(4, progress[4].done, "Progress done count")
assertEqual(4, progress[4].total, "Progress total")
assertEqual(2, progress[4].failed, "Progress failed count")
assertEqual(false, settings_touched, "Subprocess mode leaves settings alone")

-- Nguồn async (Copas giả chạy luồng ngay): cũng không yield trong tiến trình con.
local copas_steps = 0
package.preload["copas"] = function()
    return {
        addthread = function(fn) fn() end,
        step = function() copas_steps = copas_steps + 1 end,
    }
end
local async_source = {
    getChapterAsync = source.getChapter,
}
downloaded = { existing = true }
progress = {}
co = coroutine.create(function()
    return ChapterDownloader:download(async_source, story, chapters, {
        subprocess = true,
        on_progress = function(status) table.insert(progress, status) end,
    })
end)
ok, sub_result = coroutine.resume(co)
assertEqual(true, ok, "Async subprocess download runs")
assertEqual("dead", coroutine.status(co), "Async subprocess download never yields")
assertEqual(1, sub_result.downloaded, "Async downloaded count")
assertEqual(4, #progress, "Async progress for every chapter")
assertEqual(false, settings_touched, "Async subprocess mode leaves settings alone")

-- Tiến trình chính (cách cũ): chương đầu tải được thì ghi vào lịch sử KOReader.
local added
G_reader_settings = {
    addDocument = function(_, path) added = path end,
    flush = function() end,
}
downloaded = { existing = true }
co = coroutine.create(function()
    return ChapterDownloader:download(async_source, story, chapters)
end)
local yields = 0
repeat
    ok, sub_result = coroutine.resume(co)
    assertEqual(true, ok, "Main-process async download runs")
    if coroutine.status(co) ~= "dead" then
        yields = yields + 1
    end
until coroutine.status(co) == "dead"
assertEqual(true, yields > 0, "Main-process download yields to the UI")
assertEqual("downloaded-success", added, "Main-process download adds first chapter to history")
G_reader_settings = nil

-- Bị chặn, lỗi máy chủ, giãn nhịp. Đồng hồ ảo: sleep chỉ tua giờ.
local now, slept, calls, script
local function reset(answers)
    downloaded = {}
    now, slept, calls, script = 1000, {}, {}, answers or {}
end
-- script[url] = danh sách lỗi trả lần lượt; hết danh sách thì thành công.
local flaky = {
    kind = "comic",
    getChapter = function(_, chapter)
        table.insert(calls, chapter.url)
        local reason = table.remove(script[chapter.url] or {}, 1)
        if reason then
            return nil, reason
        end
        return { content = chapter.title }
    end,
}
local three = { { title = "A", url = "a" }, { title = "B", url = "b" }, { title = "C", url = "c" } }
local function run(src, subprocess)
    progress = {}
    return ChapterDownloader:download(src, story, three, {
        subprocess = subprocess,
        on_progress = function(status) table.insert(progress, status) end,
        clock = function() return now end,
        sleep = function(seconds)
            table.insert(slept, seconds)
            now = now + seconds
        end,
    })
end
local function total(list)
    local sum = 0
    for _, value in ipairs(list) do
        sum = sum + value
    end
    return sum
end
local function restTimes()
    local times, previous = {}, 0
    for _, status in ipairs(progress) do
        if status.resting_until > 0 and previous == 0 then
            table.insert(times, status.resting_until)
        end
        previous = status.resting_until
    end
    return times
end
local too_many = "Máy chủ trả về HTTP HTTP/1.1 429 Too Many Requests"
local cloudflare = "Bị chặn bởi Cloudflare (Anti-Bot, HTTP 403)"
local server_error = "Máy chủ trả về HTTP HTTP/1.1 500 Internal Server Error"

-- Bị chặn: nghỉ 5 rồi 10 phút, tải tiếp đúng chương đó, không mất chương nào.
reset({ b = { too_many, cloudflare } })
local blocked_result = run(flaky, true)
assertEqual(3, blocked_result.downloaded, "Chapters downloaded after resting")
assertEqual(0, #blocked_result.errors, "A block is not a failed chapter")
assertEqual(nil, blocked_result.blocked, "Recovered download is not blocked")
assertEqual("a b b b c", table.concat(calls, " "), "Blocked chapter is retried in place")
assertEqual(900, total(slept), "Rested 5 then 10 minutes")
assertEqual(2, #restTimes(), "Both rests are reported")
assertEqual(1300, restTimes()[1], "Resume time of the first rest")
assertEqual(0, progress[#progress].resting_until, "Resting flag is cleared")

-- Vẫn bị chặn sau 5, 10, 15 phút: dừng, không gọi thêm chương nào.
reset({ b = { cloudflare, cloudflare, cloudflare, cloudflare } })
blocked_result = run(flaky, true)
assertEqual(true, blocked_result.blocked, "Gives up when still blocked")
assertEqual(2, blocked_result.remaining, "Remaining chapter count")
assertEqual(1, blocked_result.downloaded, "Downloaded before the block")
assertEqual(1800, total(slept), "All rests used")
assertEqual("a b b b b", table.concat(calls, " "), "No request after giving up")

-- Một chương tải được thì tính lại lượt nghỉ từ đầu.
reset({ a = { too_many, too_many, too_many }, c = { too_many } })
blocked_result = run(flaky, true)
assertEqual(3, blocked_result.downloaded, "Rest counter resets after a success")
assertEqual(2100, total(slept), "Next block rests 5 minutes again")

-- Tiến trình chính không được ngủ: bị chặn là dừng ngay.
reset({ b = { too_many } })
G_reader_settings = nil
blocked_result = run(flaky, false)
assertEqual(true, blocked_result.blocked, "Main process stops on a block")
assertEqual(0, #slept, "Main process never sleeps")
assertEqual(2, blocked_result.remaining, "Main process remaining count")

-- Lỗi 500 được thử lại 2 lần; vẫn lỗi thì tính là chương lỗi và đi tiếp.
reset({ a = { server_error, server_error }, b = { server_error, server_error, server_error } })
blocked_result = run(flaky, true)
assertEqual(2, blocked_result.downloaded, "500 is retried")
assertEqual(1, #blocked_result.errors, "Persistent 500 fails the chapter")
assertEqual("a a a b b b c", table.concat(calls, " "), "Two retries per chapter")
assertEqual(22, total(slept), "Retry delays 3s and 8s")

-- Giãn nhịp: nghỉ giữa các lần gọi trang, chương đã có thì không tính.
local paced = { kind = "comic", chapter_delay = 2, getChapter = flaky.getChapter }
reset()
run(paced, true)
assertEqual("2 2", table.concat(slept, " "), "Delay between fetches only")
reset()
downloaded = { a = true }
run(paced, true)
assertEqual("2", table.concat(slept, " "), "Skipped chapters are not paced")
reset()
run(paced, false)
assertEqual(0, #slept, "Main process is not paced")

-- Nguồn async cũng nghỉ rồi tải lại chương bị chặn.
package.loaded["copas"].sleep = function(seconds) table.insert(slept, seconds) end
local async_flaky = { getChapterAsync = flaky.getChapter }
reset({ b = { cloudflare } })
blocked_result = run(async_flaky, true)
assertEqual(3, blocked_result.downloaded, "Async download resumes after a rest")
assertEqual(0, #blocked_result.errors, "Async block is not a failed chapter")
assertEqual(300, total(slept), "Async rested once")
assertEqual("a b c b", table.concat(calls, " "), "Async blocked chapter is queued again")
-- C tải được ở giữa nên lượt nghỉ tính lại từ đầu trước khi dừng hẳn.
reset({ b = { too_many, too_many, too_many, too_many, too_many } })
blocked_result = run(async_flaky, true)
assertEqual(true, blocked_result.blocked, "Async gives up when still blocked")
assertEqual(1, blocked_result.remaining, "Async remaining count")

print(string.format(
    "Chapter downloader tests passed: %d assertions",
    tests_run
))
