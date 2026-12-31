local Builder = require("truyenviet/document_builder")
local Storage = require("truyenviet/storage")

local ChapterDownloader = {
    -- Trang web chặn vì tải dồn dập: nghỉ lâu dần rồi tải tiếp đúng chương đó,
    -- hết lượt nghỉ thì dừng để khỏi gọi thêm vào trang đang chặn.
    rest_schedule = { 300, 600, 900 },
    rest_tick = 5,
    -- Lỗi máy chủ thoáng qua (5xx): thử lại vài lần trước khi tính là lỗi.
    retry_delays = { 3, 8 },
}

local function isBlocked(reason)
    local text = tostring(reason or "")
    return text:find("Bị chặn bởi Cloudflare", 1, true) ~= nil
        or text:find("HTTP[/%d%.]* 429%f[%D]") ~= nil
end

local function isServerError(reason)
    return tostring(reason or ""):find("HTTP[/%d%.]* 50[0234]%f[%D]") ~= nil
end

local function defaultSleep(seconds)
    require("socket").sleep(seconds)
end

function ChapterDownloader:listPending(source, story, chapters)
    local pending = {}
    for _, chapter in ipairs(chapters or {}) do
        if not Storage:isDownloaded(source, story, chapter) then
            table.insert(pending, chapter)
        end
    end
    return pending
end

function ChapterDownloader:cleanupPartials(source, story, chapters)
    for _, chapter in ipairs(chapters or {}) do
        os.remove(Storage:getChapterPath(source, story, chapter) .. ".part")
    end
end

-- Lấy nội dung rồi dựng file cho một chương; trả về đường dẫn, hoặc nil, thông
-- báo lỗi và lỗi gốc (không kèm tên chương, dùng để phân loại).
local function fetchAndBuild(fetch, source, story, chapter)
    local ok, payload, fetch_err = pcall(fetch, source, chapter)
    if not ok then
        fetch_err = payload
        payload = nil
    end

    local path
    local build_err
    if payload then
        ok, path, build_err = pcall(Builder.build, Builder, source, story, chapter, payload)
        if not ok then
            build_err = path
            path = nil
        end
    end
    if path then
        return path
    end
    os.remove(Storage:getChapterPath(source, story, chapter) .. ".part")
    local reason = tostring(fetch_err or build_err or "lỗi không xác định")
    return nil, string.format("%s: %s", chapter.title, reason), reason
end

local function fetchWithRetry(fetch, source, story, chapter, wait)
    local attempt = 0
    while true do
        local path, message, reason = fetchAndBuild(fetch, source, story, chapter)
        attempt = attempt + 1
        local delay = ChapterDownloader.retry_delays[attempt]
        if path or not delay or not isServerError(reason) then
            return path, message, reason
        end
        wait(delay)
    end
end

-- opts.subprocess: chạy trong tiến trình con (DownloadJob) nên không yield,
-- không ghi settings; tiến trình chính tự addDocument(result.first_path).
-- Chỉ ở đó mới được ngủ (giãn nhịp source.chapter_delay, chờ thử lại, tạm nghỉ
-- khi bị chặn); ở tiến trình chính, ngủ sẽ treo giao diện nên bị chặn là dừng.
-- opts.on_progress({ done, total, downloaded, failed, resting_until }) gọi sau
-- mỗi chương, lúc bắt đầu và lúc hết tạm nghỉ.
-- opts.sleep, opts.clock: thay được khi test.
-- Dừng vì bị chặn: result.blocked, result.block_error, result.remaining.
function ChapterDownloader:download(source, story, chapters, opts)
    opts = opts or {}
    chapters = chapters or {}
    local subprocess = opts.subprocess == true
    local sleep = opts.sleep or defaultSleep
    local clock = opts.clock or os.time
    local result = {
        downloaded = 0,
        skipped = 0,
        errors = {},
    }
    local rests = 0
    local resting_until = 0

    local function yield(text)
        if not subprocess and coroutine.running() then
            coroutine.yield(text)
        end
    end

    local function doneCount()
        return result.downloaded + result.skipped + #result.errors
    end

    local function report()
        if opts.on_progress then
            opts.on_progress({
                done = doneCount(),
                total = #chapters,
                downloaded = result.downloaded,
                failed = #result.errors,
                resting_until = resting_until,
            })
        end
    end

    local function finishChapter(path, err)
        if path then
            result.downloaded = result.downloaded + 1
            if not result.first_path then
                result.first_path = path
                if not subprocess and G_reader_settings and G_reader_settings.addDocument then
                    G_reader_settings:addDocument(path)
                    G_reader_settings:flush()
                end
            end
        elseif err then
            table.insert(result.errors, err)
        end
        report()
    end

    -- Trả về false khi không nghỉ nữa (hết lượt, hoặc đang ở tiến trình chính).
    local function rest()
        local delay = subprocess and ChapterDownloader.rest_schedule[rests + 1]
        if not delay then
            return false
        end
        rests = rests + 1
        resting_until = clock() + delay
        report()
        while clock() < resting_until do
            sleep(math.min(ChapterDownloader.rest_tick, resting_until - clock()))
        end
        resting_until = 0
        report()
        return true
    end

    local function stopBlocked(message)
        result.blocked = true
        result.block_error = message
        result.remaining = #chapters - doneCount()
    end

    if source.kind == "comic" or type(source.getChapterAsync) ~= "function" then
        local total_chaps = #chapters
        local function wait(seconds)
            if subprocess then
                sleep(seconds)
            end
        end
        local index = 1
        local fetched = false
        while index <= total_chaps do
            local chapter = chapters[index]
            yield(string.format("Đang tải %d/%d chương...", index, total_chaps))
            if Storage:isDownloaded(source, story, chapter) then
                result.skipped = result.skipped + 1
                finishChapter()
                index = index + 1
            else
                if fetched and source.chapter_delay then
                    wait(source.chapter_delay)
                end
                fetched = true
                local path, message, reason =
                    fetchWithRetry(source.getChapter, source, story, chapter, wait)
                if not path and isBlocked(reason) then
                    if not rest() then
                        stopBlocked(message)
                        break
                    end
                else
                    if path then
                        rests = 0
                    end
                    finishChapter(path, message)
                    index = index + 1
                end
            end
            collectgarbage()
        end
    else
        local copas = require("copas")
        local active_downloads = 0
        local max_concurrent = source.max_concurrent or 10
        local queue = {}
        local next_index = 1
        local blocked = {}
        local block_error

        for _, chapter in ipairs(chapters) do
            if Storage:isDownloaded(source, story, chapter) then
                result.skipped = result.skipped + 1
                finishChapter()
            else
                table.insert(queue, chapter)
            end
        end

        local function wait(seconds)
            if subprocess then
                copas.sleep(seconds)
            end
        end

        while next_index <= #queue or active_downloads > 0 or block_error do
            if not block_error and next_index <= #queue and active_downloads < max_concurrent then
                local chapter = queue[next_index]
                next_index = next_index + 1
                active_downloads = active_downloads + 1

                copas.addthread(function()
                    local path, message, reason =
                        fetchWithRetry(source.getChapterAsync, source, story, chapter, wait)
                    if not path and isBlocked(reason) then
                        table.insert(blocked, chapter)
                        block_error = message
                    else
                        if path then
                            rests = 0
                        end
                        finishChapter(path, message)
                    end
                    active_downloads = active_downloads - 1
                end)

                if active_downloads > 0 then
                    copas.step(0)
                end
                yield(string.format("Đang lấy chương... còn %d chương", active_downloads))
                collectgarbage()
            elseif active_downloads > 0 then
                -- Tiến trình con chờ chặn được; tiến trình chính phải nhường UI.
                if subprocess then
                    copas.step()
                else
                    copas.step(0)
                    yield(string.format("Đang tải %d chương...", active_downloads))
                end
            elseif block_error then
                if not rest() then
                    stopBlocked(block_error)
                    break
                end
                for _, chapter in ipairs(blocked) do
                    table.insert(queue, chapter)
                end
                blocked = {}
                block_error = nil
            end
        end
    end

    return result
end

return ChapterDownloader
