-- 全支线任务提示 · 运行时状态引擎
-- 由 Next 队列触发器（EnterGame / EnterMapScene）通过 RunLua*questlogic#refresh 调用。
-- 1.11 起不再挂 TimeChange：实机四轮对照证明它高频派发会打断火山口对话流程
-- （即使本函数第一行 return 仍卡），EnterMapScene 实机验证无害且能覆盖换图推进。
-- 只增删本 Mod 自己注入的任务实例（ID 9000xx11 / 9000xx12），绝不修改游戏原有任务。
-- 差量更新：状态未变化时不写容器、不刷新 UI，避免时间流逝时任务面板反复重建。
-- 任务定义 Type=0（传闻 Tab，curType=0）；实例带 circulation=1，让 checkIsGuoShi
-- 的 Type 0 分支直接返回「未过时」，避免被判成「传闻已过时」隐藏；
-- 显示/隐藏完全由本 Mod 按游戏进度控制。

local Q = require 'questdata'

local M = {}

-- 版本号由 build_mod.py 在构建时替换（只维护那边的 MOD_VERSION，避免两处漏改）
local MOD_VERSION = '1.11'

local DEFAULT_SOON_LIMIT = 5

----------------------------------------------------------------------
-- 日志：必须走 Next 自己的通道
-- BepInEx 的 WriteUnityLog = false，UnityEngine.Debug.Log 不会写入
-- LogOutput.log；Main.LogInfo / LogError 一定会写盘（"触发器 [...] 触发成功"
-- 就是它输出的）。之前用 Debug.Log，所以日志看起来一片干净。
----------------------------------------------------------------------
local Main = nil
pcall(function() Main = CS.SkySwordKill.Next.Main end)

local function log(msg)
    local text = '[全支线任务提示] ' .. tostring(msg)
    if Main ~= nil then
        if pcall(function() Main.LogInfo(text) end) then return end
        if pcall(function() Main.LogError(text) end) then return end
    end
    pcall(function() print(text) end)
end

local function logErr(msg)
    local text = '[全支线任务提示] ' .. tostring(msg)
    if Main ~= nil then
        if pcall(function() Main.LogError(text) end) then return end
        if pcall(function() Main.LogInfo(text) end) then return end
    end
    pcall(function() print(text) end)
end

-- 模块加载即打一条，用于区分「Lua 没被 require」和「require 了但 refresh 没跑」
log('questlogic.lua 已加载 | v' .. MOD_VERSION)

----------------------------------------------------------------------
-- 工具
----------------------------------------------------------------------
local function safe(fn)
    local ok, v = pcall(fn)
    if ok then return v, nil end
    return nil, tostring(v)
end

----------------------------------------------------------------------
-- 任务实例容器：env.player.taskMag._TaskData 里的 "Task" 字段
--
-- 三个坑（反编译 Assembly-CSharp.dll + BepInEx 日志实证，别再改回去）：
--   1. TaskMag.taskData 是 **private 字段**（fdPrivate=True）。xLua 只反射
--      public 成员，读 tm.taskData 恒为 nil，且不报错——最难查的一种。
--   2. get__TaskData() 是属性 _TaskData 的访问器。xLua 把 get_*/set_*
--      收进属性里，按方法名调用得到 nil，报
--      "attempt to call a nil value (method 'get__TaskData')"。
--      （C# 自己调 get__TaskData() 没事，因为那是编译期直连。）
--   3. 唯一可行写法：读**属性** tm._TaskData —— 它的 getter 是 public，
--      IL 里就是 `ldarg.0; ldfld taskData; ret`，读到的正是同一份数据。
----------------------------------------------------------------------
local rootDiagDone = false

local function taskDataOf(tm)
    -- 首选：公开属性 _TaskData
    local td, e = safe(function() return tm._TaskData end)
    if td ~= nil then return td, nil, 'prop' end

    -- 兜底：反射强读 private 字段（BindingFlags 32 NonPublic | 4 Instance）
    local td2 = safe(function()
        local ty = tm:GetType()
        local f = ty:GetField('taskData', 36)
        if f == nil then return nil end
        return f:GetValue(tm)
    end)
    if td2 ~= nil then return td2, nil, 'reflect' end

    return nil, e, 'none'
end

-- 返回 root, tm 两个值：root 用于读写实例表，tm 用于调用 addTask
local function getTaskRoot(env)
    local player, e1 = safe(function() return env.player end)
    if player == nil then
        if not rootDiagDone then
            rootDiagDone = true
            logErr('env.player 取不到 | err=' .. tostring(e1))
        end
        return nil
    end

    local tm, e2 = safe(function() return player.taskMag end)
    if tm == nil then
        if not rootDiagDone then
            rootDiagDone = true
            logErr('player.taskMag 为 nil | err=' .. tostring(e2))
        end
        return nil
    end

    local td, e3, how = taskDataOf(tm)
    if td == nil then
        if not rootDiagDone then
            rootDiagDone = true
            logErr('taskMag._TaskData 为 nil（任务容器尚未初始化，等下一次触发重试）| err=' .. tostring(e3))
        end
        return nil
    end

    local root, e4 = safe(function() return td:GetField('Task') end)
    if root == nil then
        root, e4 = safe(function() return td['Task'] end)
    end
    if root == nil then
        if not rootDiagDone then
            rootDiagDone = true
            logErr('taskData["Task"] 为 nil | err=' .. tostring(e4))
        end
        return nil
    end

    if not rootDiagDone then
        rootDiagDone = true
        log('任务容器就绪（经由 ' .. tostring(how) .. '）')
    end
    return root, tm
end

local function boolField(node, key, default)
    if node == nil then return default end
    local has, _ = safe(function() return node:HasField(key) end)
    if not has then return default end
    local v = safe(function() return node:GetField(key) end)
    if v == nil then return default end
    local b = safe(function() return v.b end)
    return b == true
end

local function countField(node, key)
    if node == nil then return 0 end
    local has, _ = safe(function() return node:HasField(key) end)
    if not has then return 0 end
    local v = safe(function() return node:GetField(key) end)
    if v == nil then return 0 end
    local n = safe(function() return v.Count end)
    if n == nil then return 0 end
    return tonumber(n) or 0
end

local function intField(node, key, default)
    if node == nil then return default end
    local has, _ = safe(function() return node:HasField(key) end)
    if not has then return default end
    local v = safe(function() return node:GetField(key) end)
    if v == nil then return default end
    local n = safe(function() return v.i end)
    if n ~= nil and tonumber(n) then return tonumber(n) end
    return default
end

-- 原版任务定义里的数值字段（Type / circulation），带缓存
local defNumCache = { Type = {}, circulation = {} }

local function defNumOf(id, field)
    local cache = defNumCache[field]
    local k = tostring(id)
    local c = cache[k]
    if c ~= nil then return c end
    local inst = safe(function() return CS.jsonData.instance end)
    if inst == nil then return nil end
    local tj = safe(function() return inst.TaskJsonData end)
    if tj == nil then return nil end
    local node = safe(function() return tj:GetField(k) end)
    if node == nil then return nil end
    local t = safe(function() return node:GetField(field) end)
    local v = safe(function() return t.i end)
    v = tonumber(v)
    if v ~= nil then cache[k] = v end
    return v
end

local function defTypeOf(id) return defNumOf(id, 'Type') end
local function defCircOf(id) return defNumOf(id, 'circulation') end

-- 单个原版任务实例是否算「已完成」
--   1) isComplete = 引擎自己的完成位
--   2) 走到最后一步且已停用。存档实证：
--      125「交易纠纷」NowIndex=5 / AllIndex=[1..5] / disableTask=true / isComplete=false
--      16「杜老二」  4/4 步 / disableTask=true / isComplete=false
--      两条都走到终点却没置完成位，只能靠这条规则兜住。
--   仅对「不会重置」的任务成立：Type=1 主线，或 circulation=0 的一次性传闻。
--   循环传闻（英杰会等 circulation>0）会被反复重置，绝不能这么判。
local function taskDone(id, root)
    local key = tostring(id)
    if safe(function() return root:HasField(key) end) ~= true then return false end
    local node = safe(function() return root:GetField(key) end)
    if node == nil then return false end
    if boolField(node, 'isComplete', false) then return true end

    local ty, ci = defTypeOf(id), defCircOf(id)
    local oneShot = (ty == 1) or (ty == 0 and ci == 0)
    if oneShot then
        local all = countField(node, 'AllIndex')
        local now = intField(node, 'NowIndex', 0)
        if all > 0 and now >= all and boolField(node, 'disableTask', false) then
            return true
        end
    end
    return false
end

-- 告示牌委托（d_task.py.xiangxiRenwu.json）是否做过
--
-- 这类任务不进 taskMag，也没有对应的 d_task 定义，所以「做没做过」只能从
-- Avatar.NomelTaskJson 里读。它和 GaoShi / ShengPingRecord 一样都是 JSONObject
-- （字段签名 06 12 80 a8，TypeDef 编码 0xa8 = JSONObject，反编译确认 public）。
--
-- 存档实证（8 年 12 月）：
--   NomelTaskJson["171"] = { TaskID: 2808, StartTime: "0008/12/07",
--                            IsFirstStart: true, IsEnd: true }
--   而 2808 正是「失踪的村民」（d_task.py.xiangxiRenwu.json 里 8 个变体之一）。
--   没做过的条目只有 IsStart=false，没有 IsEnd 字段。
--
-- 每轮 refresh 只遍历一次并缓存结果，避免每条支线都扫 400 条。
local nomelEndedCache = nil

local function nomelEndedSet(env)
    if nomelEndedCache ~= nil then return nomelEndedCache end
    local set = {}
    nomelEndedCache = set            -- 读不到也缓存空表，别每条支线都重试
    local player = safe(function() return env.player end)
    if player == nil then return set end
    local nt = safe(function() return player.NomelTaskJson end)
    if nt == nil then return set end

    -- 优先用 list（Object 的 value 列表，顺序无关），退化到 keys 索引
    local items, n = nil, 0
    local list = safe(function() return nt.list end)
    if list ~= nil then
        items = list
        n = tonumber(safe(function() return list.Count end)) or 0
        for i = 0, n - 1 do
            local node = safe(function() return items[i] end)
            if node ~= nil and boolField(node, 'IsEnd', false) then
                local tid = tonumber(safe(function() return node:GetField('TaskID').i end))
                if tid ~= nil then set[tid] = true end
            end
        end
    end
    return set
end

-- 玩家身上持有某件道具的数量
--
-- 首选 Next 官方查询 DialogEnvironment.GetItemNum(id)。
-- 兜底遍历 player.itemList —— 存档实证 Avatar.itemList 的元素形如
--   { UUID: "...", id: 605, count: 1, index: 0, Seid: {} }
-- 即玩家身上的物品（id 是物品编号、count 是数量）。
--
-- 为什么需要兜底：像「星宫有铃」这种大地图奇遇不在 d_task 里、也不进 taskMag，
-- 唯一能反证「已做完」的痕迹就是包里那件专属奖励道具（605 冰灵面纱）。
-- 这条判据必须稳，读不到就只能让提示永远挂着。
local itemOwnedCache = nil

local function itemOwned(env, id)
    if itemOwnedCache == nil then itemOwnedCache = {} end
    local cached = itemOwnedCache[id]
    if cached ~= nil then return cached end

    -- 注意：safe 返回 (值, 错误信息) 两个值，必须用括号截成单值再 tonumber，
    -- 否则失败时变成 tonumber(nil, "错误字符串") → 直接抛 bad argument #2。
    local n = tonumber((safe(function() return env:GetItemNum(id) end)))
    local owned = (n ~= nil and n > 0)
    if not owned then
        local p = safe(function() return env.player end)
        local list = p and safe(function() return p.itemList end) or nil
        if list ~= nil then
            local cnt = tonumber((safe(function() return list.Count end))) or 0
            for i = 0, cnt - 1 do
                local it = safe(function() return list[i] end)
                if it ~= nil and tonumber((safe(function() return it.id end))) == id then
                    owned = true
                    break
                end
            end
        end
    end
    itemOwnedCache[id] = owned
    return owned
end

-- 「进过副本」判据：天魔眼这种「每 20 年只开一次、里面随机刷事件」的地点
--
-- 游戏不给这类随机事件留完成记录（事件正文在剧情数据里，存档只留一张
-- Avatar.FuBen 记录「进过哪张图、探索了哪些节点、什么时候进的」）：
--   {"F2": {"ExploredNode": [...], "StartTime": "0020/01/11", "NowIndex": 115}}
-- F2 / F3 / F90 / F91 / F100 / F101 都是天魔眼的副本
-- （d_Map.py.SceneName.json：F2 = 天魔眼外围，F3 = 天魔眼核心，
--  其余三个是外围的其它随机布局）。
--
-- 语义：本周期进过这张图 = 这一趟的机会已经用掉。天魔眼 20 年才开一次，
-- 随机事件只在那一趟里刷，玩家出来之后本周期不可能再碰上；
-- 继续挂着「进行中」就是长期谎报。
-- 只认「本周期内」的记录：下个周期重新开放时要重新判定。
local function dungeonVisitYear(node)
    if node == nil then return nil end
    if safe(function() return node:HasField('StartTime') end) ~= true then return nil end
    local v = safe(function() return node:GetField('StartTime') end)
    if v == nil then return nil end
    local s = safe(function() return v.str end)
    if s == nil then s = safe(function() return v.Str end) end
    if s == nil then return nil end
    return tonumber(string.match(tostring(s), '^(%d+)'))
end

local function dungeonVisited(env, ids, fromYear)
    local p = safe(function() return env.player end)
    if p == nil then return false end
    local fu = safe(function() return p.FuBen end)
    if fu == nil then return false end
    for _, did in ipairs(ids or {}) do
        local key = 'F' .. tostring(did)
        if safe(function() return fu:HasField(key) end) == true then
            local y = dungeonVisitYear(safe(function() return fu:GetField(key) end))
            if y ~= nil and (fromYear == nil or y >= fromYear) then return true end
        end
    end
    return false
end

-- 当前周期的起始年。「每 N 年的倍数开一次」的支线只看本周期的记录。
-- 取不到年份（攻略没给 sy / 不是循环支线）时返回 nil，判据退化为「进过就算」。
local function cycleStartYear(q, year)
    if q.cy and q.cy > 0 and q.sy and q.sy > 0 and year ~= nil and year >= q.sy then
        return q.sy + math.floor((year - q.sy) / q.cy) * q.cy
    end
    return nil
end

-- 「一旦判定完成就写死隐藏」的持久归档
--
-- 为什么需要：有些支线（典型是「星宫有铃」这种大地图金色卷轴奇遇）游戏根本不留任务记录，
-- 唯一痕迹只是包里那件奖励道具。玩家一旦把道具卖掉、炼化或送人，判据就失效，
-- 提示会重新冒出来 —— 在玩家眼里就是「做完的支线又活了」。
--
-- 手段：判定为完成的那一刻，往 Next 的**存档级**键值里写一条标记。
--   SkySwordKill.Next.Helper.SetInt(string,int) → DialogAnalysis.SetInt
--     → AvatarNextData.IntGroup.Set          （反编译 Next.dll 确认）
--   SkySwordKill.Next.Helper.GetInt(string)    → IntGroup.Get，缺省 0
-- 它落在存档目录的 AvatarNextData.json（IntGroup.DataDic.Default 组），
-- 是「按存档」保存的，不是 PlayerPrefs，所以新档/换档不会串味。
--
-- 键名用支线序号（q.i）而不是任务 id，序号在 questdata.lua 里是稳定的。
local ARCHIVE_PREFIX = 'QuestHint_Done_'
local archiveCache = nil          -- 本轮缓存：i -> true/false
local archiveBroken = false       -- 本轮 Helper 不可用：剩余条目直接放过，别反复 pcall
local archiveWarned = false       -- 日志去重：整个进程只报一次

local function archiveKey(i)
    return ARCHIVE_PREFIX .. tostring(i)
end

local function isArchived(i)
    if archiveBroken then return false end
    if archiveCache == nil then archiveCache = {} end
    local cached = archiveCache[i]
    if cached ~= nil then return cached end

    local raw = safe(function() return CS.SkySwordKill.Next.Helper.GetInt(archiveKey(i)) end)
    if raw == nil then
        -- 老版本 Next 没有 Helper：退化成「不做持久化」，功能本身不受影响。
        -- 本轮剩余条目直接放过（避免 139 次 pcall 失败），下一轮 refresh 会再试一次。
        archiveBroken = true
        if not archiveWarned then
            archiveWarned = true
            logErr('SkySwordKill.Next.Helper.GetInt 不可用，「完成写死」降级为不持久化')
        end
        return false
    end
    local v = (tonumber((raw)) or 0) > 0
    archiveCache[i] = v
    return v
end

local function markArchived(i, name)
    if isArchived(i) then return false end
    safe(function() CS.SkySwordKill.Next.Helper.SetInt(archiveKey(i), 1) end)
    if archiveCache == nil then archiveCache = {} end
    archiveCache[i] = true
    log('支线已完成，写死归档：' .. tostring(name) .. ' (i=' .. tostring(i) .. ')')
    return true
end

-- 「生平记录」判据：Avatar.ShengPingRecord（public 字段）
--
-- 游戏自己的里程碑表，定义在 d_ShengPing.py.shengping.json（39 种），
-- 存档里的键就是中文 id，值形如 {"time": "0084/02/03 0:00:00"}：
--   {"英杰会冠军": {...}, "猎魔冠军": {...}, "突破元婴": {...}}
-- 无尽海三妖圣既不在 d_task、也不进 taskMag，杀掉之后唯一的痕迹就是
-- "击败九幽" / "击败浪方" / "击败吞云" 这三条（吞云还有"请教吞云"分支）。
-- 判据只问「这个键在不在」，时间戳不关心。
local function shengpingHit(env, ids)
    local p = safe(function() return env.player end)
    if p == nil then return false end
    local rec = safe(function() return p.ShengPingRecord end)
    if rec == nil then return false end
    for _, id in ipairs(ids or {}) do
        if safe(function() return rec:HasField(tostring(id)) end) == true then return true end
    end
    return false
end

-- 「收到过某条传音符」判据：Avatar.ToalChuanYingFuList / NewChuanYingList
--
-- 天机阁·以物易物交易会不进任务系统，但玩家在里面寄换的宝物成交后，
-- 游戏会发 20820「你在天机阁交易会上寄换的宝物已经成功交易…」，
-- 落进 ToalChuanYingFuList（收到的全部传音符，键就是传音符 id）。
-- 先按字典键判；判不到再遍历 value 列表读 id 字段兜底（同 NomelTaskJson 的写法）。
local function chuanyinNodeHit(node, ids)
    if node == nil then return false end
    for _, id in ipairs(ids or {}) do
        if safe(function() return node:HasField(tostring(id)) end) == true then return true end
    end
    local list = safe(function() return node.list end)
    if list == nil then return false end
    local n = tonumber((safe(function() return list.Count end))) or 0
    for i = 0, n - 1 do
        local nd = safe(function() return list[i] end)
        if nd ~= nil then
            local vid = tonumber((safe(function() return nd:GetField('id').i end)))
            if vid ~= nil then
                for _, id in ipairs(ids or {}) do
                    if vid == id then return true end
                end
            end
        end
    end
    return false
end

local function chuanyinHit(env, ids)
    local p = safe(function() return env.player end)
    if p == nil then return false end
    if chuanyinNodeHit(safe(function() return p.ToalChuanYingFuList end), ids) then return true end
    return chuanyinNodeHit(safe(function() return p.NewChuanYingList end), ids)
end

-- 完成判据：原版同名任务的完成状态 / 已获得的唯一道具、功法 / 告示牌委托 / 进过副本
local function isDone(q, env, root, year)
    for _, c in ipairs(q.chk or {}) do
        local kind, ids = c[1], c[2]
        if kind == 'nomel' then
            local ended = nomelEndedSet(env)
            for _, id in ipairs(ids or {}) do
                if ended[id] then return true end
            end
        elseif kind == 'dgn' then
            if dungeonVisited(env, ids, cycleStartYear(q, year)) then return true end
        elseif kind == 'shengping' then
            if shengpingHit(env, ids) then return true end
        elseif kind == 'chuanyin' then
            if chuanyinHit(env, ids) then return true end
        else
            for _, id in ipairs(ids or {}) do
                if kind == 'task' then
                    if taskDone(id, root) then return true end
                elseif kind == 'item' then
                    if itemOwned(env, id) then return true end
                elseif kind == 'skill' then
                    local a = safe(function() return env:HasStaticSkill(id) end)
                    local b = safe(function() return env:HasSkill(id) end)
                    if a or b then return true end
                end
            end
        end
    end
    return false
end

-- 是否有可靠的完成判据（决定「前置过滤」敢不敢用）
local function hasCheck(q)
    return q.chk ~= nil and #q.chk > 0
end

-- 让「已完成的原版一次性传闻」从传闻列表消失
--
-- 为什么需要：部分支线的入口本身就是原版 Type=0 传闻（例如 10「两派之争」），
-- 游戏不会给这类入口打完成标记 —— 真实进度记在分支任务上（16「杜老二」4/4 步）。
-- 于是本 Mod 的提示条目按判定隐藏后，那条原版条目仍会留在传闻列表里，
-- 看起来就像「刚做完的支线又冒出来了」。
--
-- 手段：给实例写 isBlack = true。反编译 checkIsGuoShi 的 Type 0 分支：
--   HasField("isBlack") && isBlack.b  →  return true（过时）
-- 而 initZhuXianAndChuanWen 对 checkIsGuoShi 为真的条目直接 continue（不进列表）。
-- 这不是自创写法：存档里 5 竹山宗 / 6 离火门 / 7 金虹剑派 / 29 星河剑派 / 30 化尘教
-- 这些「不属于当前门派」的传闻，就是游戏自己标成 isBlack = true 的。
--
-- 只碰 Type=0 且 circulation=0 的一次性传闻：
--   · Type=1 主线在主线 Tab，游戏自己会保留「已完成」状态，不动它；
--   · circulation>0 的循环传闻（英杰会等）会被重置，一旦标黑就永久消失，绝不能碰；
--   · circulation 读不到时按「循环」处理（保守跳过）。
local function hideOrigin(q, root)
    -- 先确认「完成证据来自任务进度」，而不是道具/功法恰好到手。
    -- 否则像「拿到某件道具」这种判据会让一条仍在进行中的原版传闻被误标过时。
    local proven = false
    for _, c in ipairs(q.chk or {}) do
        if c[1] == 'task' then
            for _, id in ipairs(c[2] or {}) do
                if taskDone(id, root) then proven = true end
            end
        end
    end
    if not proven then return 0 end

    -- 证据成立后，把这条支线涉及的原版一次性传闻全部标为过时。
    -- 例：两派之争的判据是 {10, 14, 16}，玩家走完的是分支 16，
    -- 入口 10 自身永远是未完成态，但它已经不该出现在列表里了。
    local n = 0
    for _, c in ipairs(q.chk or {}) do
        if c[1] == 'task' then
            for _, id in ipairs(c[2] or {}) do
                if defTypeOf(id) == 0 and defCircOf(id) == 0 then
                    local key = tostring(id)
                    local node = safe(function() return root:GetField(key) end)
                    if node ~= nil and not boolField(node, 'isBlack', false) then
                        safe(function() node:SetField('isBlack', true) end)
                        if boolField(node, 'isBlack', false) then
                            n = n + 1
                            log('隐藏已完成的原版传闻 ' .. key .. '（' .. tostring(q.n) .. '）')
                        end
                    end
                end
            end
        end
    end
    return n
end

-- 门派：0 散修 / 1 竹山宗 / 2 玄道宗 / 3 金虹剑派 / 4 星河剑派 / 5 离火门 / 6 化尘教
-- Avatar.menPai（AvatarBase 的 public 字段，xLua 可直读）
local function playerSect(env)
    local p = safe(function() return env.player end)
    if p == nil then return nil end
    local m = safe(function() return p.menPai end)
    if m == nil then return nil end
    return tonumber(m)
end

-- mp  = 仅这些门派可见；取不到门派时保守放行，避免整张表被清空
-- mpn = 这些门派不可见（攻略写「宗门非离火门」）
local function sectAllowed(q, sect)
    if sect == nil then return true end
    if q.mp ~= nil then
        local ok = false
        for _, v in ipairs(q.mp) do
            if v == sect then ok = true; break end
        end
        if not ok then return false end
    end
    if q.mpn ~= nil then
        for _, v in ipairs(q.mpn) do
            if v == sect then return false end
        end
    end
    return true
end

-- 无判据支线是否「到期归档」的开关（refresh 每轮刷新）
local ghostArchive = true

-- 过期：超过攻略标注的关闭年份 / 达到关闭境界 / 章节整体归档
local function isExpired(q, year, level)
    if q.ey and q.ey > 0 and year > q.ey then return true end
    if q.el and q.el > 0 and level >= q.el then return true end
    -- 无判据支线（gh=1）：游戏里没有任何进度痕迹，判不出做没做完。
    -- 这类条目若一直挂着，就会长期谎报「进行中」（永安学堂、公孙季英杰会就是这样）。
    -- 所以一跨出本大境界（ch-1）就归档——炼气期的探索类小事件，到筑基还没做基本也就错过了。
    -- 但只归档「时间窗已经打开」的：开始年还没到的条目仍正常当作「即将开始」提示，
    -- 不能被境界顺手收掉（例如第 50 年才开的火麒麟系列任务1）。
    if q.gh == 1 and ghostArchive and q.ch and q.ch > 1 and level >= q.ch - 1
        and (q.sy == nil or q.sy <= 0 or year >= q.sy) then
        return true
    end
    if q.ch and q.ch > 0 and level >= q.ch then return true end
    return false
end

-- 读取设置项的局部函数定义在文件后半段，这里先前向声明，供 preOK 使用
local settingBool

-- 前置链（先决条件）
--
-- 攻略里「条件：完成 XXX」是硬约束：前置没做完，后续事件根本不会刷出来。
-- 所以默认必须收口，否则会出现「林沐心烧烤事件还没触发，倪旭欣烧烤事件已经显示进行中」
-- 这种谎报。
--
--   · 前置有可靠判据（原版同名任务 / 告示牌委托 / 唯一道具）→ 直接判定，未完成就隐藏后续
--   · 前置没有判据（大地图金色卷轴奇遇、纯剧情战之类，游戏不留任何进度痕迹）
--     → 无法确认做完没有。严格模式按「未完成」处理：宁可漏一条提示，也不谎报状态
--   · 兜底：前置自己已经过期（关闭年份 / 关闭境界 / 章节已过）→ 这一环翻篇了，
--     放开后续，避免一条判据缺失把整条系列永久锁死
--   · 玩家可在设置里关掉「严格前置」，关掉后逻辑退回「判据缺失则放行」
-- 前置是不是「别的门派专属」的支线。
-- 例：徐凡个人剧情的条件是「金虹剑派需先完成门派药房丹痴，其他门派无此限制」。
-- 丹痴只对金虹可见（mp={3}），对别的门派压根触发不了，自然也不该卡住他们。
local function preApplies(pq, sect)
    if sect == nil or pq.mp == nil then return true end
    for _, v in ipairs(pq.mp) do
        if v == sect then return true end
    end
    return false
end

local function preOK(q, env, root, year, level, sect)
    if q.pre == nil then return true end
    local strict = settingBool(env, 'QuestHint_StrictPre', true)
    for _, pi in ipairs(q.pre) do
        local pq = Q[pi]
        if pq ~= nil and preApplies(pq, sect) then
            if hasCheck(pq) then
                if not isDone(pq, env, root, year) then return false end
            elseif strict and not isExpired(pq, year, level) then
                return false
            end
        end
    end
    return true
end

-- 各境界的常规起始年，只在「境界还没到、要估算它什么时候开放」时使用。
-- 和 questdata 里的章节基年一致；写死在这里是为了 eta 排序不依赖生成器。
local LEVEL_BASE = { [1] = 1, [2] = 30, [3] = 100, [4] = 300, [5] = 500 }

-- 预计开始年份：循环任务取下一个开放年，其余取攻略标注年份。
-- sy=0 表示攻略没给年份（只按境界解锁），此时不能返回 0 ——
-- 0 会让它在「即将开始」里按 eta 升序排到最前面，把真正临近的条目挤掉。
-- 境界还没到就按该境界的常规起始年估一个，排序才符合玩家直觉。
local function etaYear(q, year, level)
    local base
    if q.cy and q.cy > 0 then
        -- 循环支线（天魔眼这类「每 20 年开一次」）：
        -- 本周期一开始就算「已开启」，eta 取本周期起始年（≤ 当前年），
        -- 这样 refresh 里 eta <= year 成立，条目进「进行中」。
        -- 以前这里取「下一个 N 的倍数年」，导致第 21 年时把已经开着的天魔眼
        -- 说成「即将开始」，点开详情却写着「已开启」（空间裂缝 / 两魔相争）。
        local cs = cycleStartYear(q, year)
        if cs ~= nil then
            base = cs
        else
            base = q.sy or year
        end
    else
        base = q.sy or year
    end
    if q.sl and q.sl > 0 and (level or 1) < q.sl then
        local lb = LEVEL_BASE[q.sl]
        if lb and lb > base then base = lb end
    end
    return base
end

local function started(q, year, level)
    if q.sl and q.sl > 0 and level < q.sl then return false end
    if q.sy and q.sy > 0 and year < q.sy then return false end
    -- 循环支线（cy>0）只要进了本周期就一直算「已开启」。
    -- 曾经在这里加过 year % cy == 0：只有 20/40/60 那一年才算开始，
    -- 第 21 年就退回「即将开始」，可游戏详情页按 StarTime 判定显示「已开启」，
    -- 两边矛盾（空间裂缝 / 两魔相争）。是否算完成另由 dgn 判据按周期判，和显示状态无关。
    return true
end

-- 添加一个任务实例。
--
-- 走引擎自己的 TaskMag.addTask(int) 而不是在 Lua 里手拼 JSON：
--   * 这个版本的 CS.JSONObject.Parse 是 private 实例方法，根本调不到；
--   * JSONObject 同时有 JSONObject(int) 和 JSONObject(Type) 两个构造，
--     xLua 里 `CS.JSONObject(4)` 会命中 int 重载变成数字 4 而不是空数组，
--     手搓容器非常容易把一个字段类型写错，进而让任务面板整个列表抛异常。
-- addTask 内部按引擎字段表构造（id/NowIndex/AllIndex/disableTask/
-- finishIndex/curTime/continueTime/isComplete/EndTime），只多做一次
-- setTaskIndex(id,1)（写步骤索引，不是「追踪任务」）；定义里 EventValue
-- 为空时不进事件分支，所以不弹提示、不刷新 UI。可以安全调用。
local function add(tm, root, id, endDate)
    local key = tostring(id)
    if safe(function() return root:HasField(key) end) == true then return false end
    if tm == nil then return false end

    safe(function() tm:addTask(id) end)

    if safe(function() return root:HasField(key) end) ~= true then
        return false
    end

    -- addTask 不写 circulation。Type=0（传闻）实例若 circulation=0，
    -- checkIsGuoShi 会走 StarTime/EndTime 与「传闻已过时」判定把条目隐藏。
    -- 反编译确认：HasField("circulation") 且 >0 时直接 return false（不过时），
    -- 于是显示/隐藏完全由本 Mod 按游戏进度控制。
    safe(function()
        local node = root:GetField(key)
        if node == nil then return end
        node:AddField('circulation', 1)
        if endDate ~= nil then node:AddField('EndTime', endDate) end
    end)
    return true
end

local function remove(root, id)
    local key = tostring(id)
    local has = safe(function() return root:HasField(key) end)
    if not has then return false end
    safe(function() root:RemoveField(key) end)
    local still = safe(function() return root:HasField(key) end)
    return still ~= true
end

-- 本 Mod 任务实例的 ID 段（questdata 里从 900011 / 900012 起步）
local OWN_ID_MIN, OWN_ID_MAX = 900000, 910000

-- ------------------------------------------------------------------
-- 顺序自愈：本 Mod 条目必须排在所有原版任务之后
--
-- 面板直接按 taskData["Task"].list 的顺序渲染（initZhuXianAndChuanWen 顺序遍历，
-- 没有权重字段）。本 Mod 用 addTask 追加实例，本来落在末尾；但游戏运行中会新建
-- 原版任务实例（循环传闻跨年重建、剧情推进等），这些实例继续往后追加，
-- 原版条目的显示位置就跑到了我们后面。
--
-- 这里不直接改 list 数组（JSONObject 的 keys 与 list 是配对的，RemoveAt 只动
-- 一半会让两者错位），而是用容器自己的 RemoveField + AddField 搬键：这两个
-- 方法会同步维护 keys/list，结构安全。按目标顺序逐个搬到末尾，最终顺序与
-- ordered 完全一致。
--
-- 已经排在末尾时一次写操作都不做——换图/进游戏每轮都会触发，不能每轮重建。
-- ------------------------------------------------------------------
local function reorderOwnToTail(root, ordered)
    if #ordered == 0 then return 0 end
    local list = safe(function() return root.list end)
    if list == nil then return 0 end
    local rawCount = safe(function() return list.Count end)
    local n = tonumber(rawCount) or 0
    if n < 2 then return 0 end

    local firstOwn, lastOther = nil, -1
    for i = 0, n - 1 do
        local node = safe(function() return list[i] end)
        local id = nil
        if node ~= nil then
            local v = safe(function() return node:GetField('id').i end)
            if v ~= nil then id = tonumber(v) end
        end
        if id ~= nil and id >= OWN_ID_MIN and id < OWN_ID_MAX then
            if firstOwn == nil then firstOwn = i end
        else
            lastOther = i
        end
    end
    -- firstOwn > lastOther 即「本 Mod 条目已经全部在末尾」
    if firstOwn == nil or firstOwn > lastOther then return 0 end

    local moved = 0
    for _, it in ipairs(ordered) do
        local key = tostring(it.id)
        if safe(function() return root:HasField(key) end) == true then
            local node = safe(function() return root:GetField(key) end)
            if node ~= nil then
                local ok = pcall(function() root:RemoveField(key) end)
                if ok and pcall(function() root:AddField(key, node) end) then
                    moved = moved + 1
                end
            end
        end
    end
    return moved
end

-- 清理「可同时追踪多个任务」类 Mod 留在存档里的失效追踪记录
--
-- 那类 Mod 把追踪列表挂在 Avatar.TaskZhuiZhong（JSONObject）的 CurTaskList 数组下，
-- 每项形如 { CurTaskID, curType, CurisChuanWen }。本 Mod 的条目在「即将开始 ↔ 进行中」
-- 切换时会换 ID，归档 / 隐藏 / 关闭开关时则整条消失，追踪记录于是变成指向空任务的孤儿。
-- 那个 Mod 刷新追踪栏时遇到孤儿会中断，表现为「追踪栏一直空着，重进游戏、取消订阅都不自愈」。
--
-- 判据刻意收紧成「该 ID 确实不在任务容器里」才删：
-- 仍在的条目（玩家正常追踪、状态没变）一律保留，不会把可用的追踪一起清掉。
-- 调用点在本轮增删移位全部做完之后，看到的就是最终状态。
-- 整段都依赖对方的字段命名，所以全部包在 safe 里：读不到即静默跳过，绝不影响主流程。
local function pruneTracking(env, root)
    local avatar = safe(function() return env.player end)
    if avatar == nil then return 0 end
    local holder = safe(function() return avatar.TaskZhuiZhong end)
    if holder == nil then return 0 end          -- 没装那类 Mod：没有这个字段，直接跳过
    local dropped = 0

    -- 追踪列表：从后往前删，RemoveAt 会让后续索引前移（那个 Mod 自己也是这么删的）
    if safe(function() return holder:HasField('CurTaskList') end) == true then
        local arr = safe(function() return holder:GetField('CurTaskList') end)
        if arr ~= nil and safe(function() return arr.IsArray end) == true then
            local lst = safe(function() return arr.list end)
            local n = 0
            if lst ~= nil then n = tonumber((safe(function() return lst.Count end))) or 0 end
            for i = n - 1, 0, -1 do
                local it = safe(function() return lst[i] end)
                local tid = nil
                if it ~= nil then
                    -- JSONObject 的整数字段只有 .i（小写）；xLua 读不存在的 .I 会静默返回 nil，
                    -- 一旦写错大小写，清理逻辑读到 nil 就等于什么都没删（V1.09 的真实事故）。
                    tid = tonumber((safe(function() return it:GetField('CurTaskID').i end)))
                end
                if tid ~= nil and tid >= OWN_ID_MIN and tid < OWN_ID_MAX
                    and safe(function() return root:HasField(tostring(tid)) end) ~= true then
                    -- void 方法：pcall 才判得出成功与否（safe 只回第一个返回值，这里是 nil）
                    if pcall(function() lst:RemoveAt(i) end) then dropped = dropped + 1 end
                end
            end
        end
    end

    -- 顶层主追踪指针：指向已不存在的本 Mod 条目时复位成 -1
    -- （那个 Mod 的 SetCurZhuiZhong 就是用 -1 表示「当前无主追踪」）
    local cur = safe(function() return holder:GetField('CurTaskID') end)
    local cid = nil
    if cur ~= nil then cid = tonumber((safe(function() return cur.i end))) end
    if cid ~= nil and cid >= OWN_ID_MIN and cid < OWN_ID_MAX
        and safe(function() return root:HasField(tostring(cid)) end) ~= true then
        if pcall(function() holder:SetField('CurTaskID', -1) end) then
            dropped = dropped + 1
        end
    end

    return dropped
end

settingBool = function(env, key, default)
    local v = safe(function() return env:GetBoolSetting(key) end)
    if v ~= nil then return v end
    return default
end

local function settingInt(env, key, default)
    local v = safe(function() return env:GetIntSetting(key) end)
    if v ~= nil and tonumber(v) and tonumber(v) > 0 then return tonumber(v) end
    return default
end

local function nowYear(env)
    local dt = safe(function() return env:GetNowTime() end)
    if dt == nil then return nil end
    local y = safe(function() return tonumber(dt.Year) end)
    if y then return y end
    return nil
end

local function levelType(env)
    local lv = safe(function() return env:GetLevelType() end)
    if lv ~= nil and tonumber(lv) then return tonumber(lv) end
    return 1
end

-- 确认 Next 已把本 Mod 的 Data 增量载入任务定义表（诊断用）
local function probeDef()
    local inst = safe(function() return CS.jsonData.instance end)
    if inst == nil then return 'jsonData.instance=nil' end
    local tj = safe(function() return inst.TaskJsonData end)
    if tj == nil then return 'TaskJsonData=nil' end
    local has = safe(function() return tj:HasField('900011') end)
    return has == true and 'yes' or 'no'
end

-- 任务定义是否已就绪。
-- initZhuXianAndChuanWen 是「先取 TaskJsonData[id]["Type"] 再判 HasField」，
-- 若容器里有实例但定义缺失，整个任务列表会抛异常。所以没有定义就绝不注入。
local function hasDef(id)
    local inst = safe(function() return CS.jsonData.instance end)
    if inst == nil then return true end          -- 取不到就保守放行，避免误删
    local tj = safe(function() return inst.TaskJsonData end)
    if tj == nil then return true end
    local has = safe(function() return tj:HasField(tostring(id)) end)
    return has == true
end

----------------------------------------------------------------------
-- 入口
----------------------------------------------------------------------
local firstRun = true

-- 上一次的注入顺序。唯一决定「任务面板里的排列顺序」：
-- initZhuXianAndChuanWen 直接遍历 taskData["Task"].list，list 顺序 = 注入顺序。
-- 所以排序只能靠「按目标顺序重新注入」，不能靠字段权重。
local lastOrder = nil

function M.refresh(runner, env)
    if env == nil then
        logErr('refresh 收到 env=nil，调用环境异常')
        return
    end

    nomelEndedCache = nil                 -- 每轮重读告示牌委托状态，避免跨存档串味
    itemOwnedCache = nil                  -- 同上：道具也可能在轮次之间被消耗/出售
    archiveCache = nil                    -- 同上：换档后归档集合完全不同
    archiveBroken = false                 -- 每轮重试一次；真不可用也只是降级，不影响判定

    local root, tm = getTaskRoot(env)
    if root == nil then return end

    -- 定义没生效时绝不注入实例：initZhuXianAndChuanWen 会在
    -- TaskJsonData[id]["Type"] 处抛异常，导致整个任务列表空白。
    if not hasDef(Q[1] and Q[1].soon or 900011) then
        for _, q in ipairs(Q) do
            remove(root, q.soon)
            remove(root, q.active)
        end
        logErr('TaskJsonData 里没有本 Mod 定义（Data/TaskJsonData.json 未生效），已清除残留实例以免任务面板报错')
        return
    end

    local enabled = settingBool(env, 'QuestHint_Enable', true)
    local ordered = {}                    -- 有序数组：{ id =..., ed =..., q =... }
    local year, level, sect = nil, nil, nil
    local hidden = 0                      -- 本轮标为「过时」的原版传闻条数
    local archivedNow = 0                 -- 本轮新写入的「已完成」持久归档条数

    if not enabled then
        -- 关闭开关：ordered 为空，下面会清空本 Mod 注入的全部实例
    else
        year = nowYear(env)
        if year == nil then
            logErr('GetNowTime 不可用，保持现状不误清空')
            return
        end
        level = levelType(env)
        sect = playerSect(env)
        local limit = settingInt(env, 'QuestHint_SoonLimit', DEFAULT_SOON_LIMIT)
        ghostArchive = settingBool(env, 'QuestHint_GhostArchive', true)

        local soonList, activeList = {}, {}
        for _, q in ipairs(Q) do
            -- 已写死归档的支线：不再参与任何判定，也不进列表
            if not isArchived(q.i) then
                -- 支线判定为完成后，把它对应的原版一次性传闻一并标为过时，
                -- 否则本 Mod 条目消失、原版条目还挂着，看起来像「又冒出来了」
                hidden = hidden + hideOrigin(q, root)

                if isDone(q, env, root, year) then
                    -- 判定完成的瞬间落一条持久标记：之后即使判据失效（道具被卖掉、
                    -- 原版任务实例被清），这条支线也不会再出现。
                    if markArchived(q.i, q.n) then archivedNow = archivedNow + 1 end
                elseif not isExpired(q, year, level)
                    and sectAllowed(q, sect)
                    and preOK(q, env, root, year, level, sect) then
                    local eta = etaYear(q, year, level)
                    if started(q, year, level) and eta <= year then
                        activeList[#activeList + 1] = { q = q, id = q.active, ed = q.ed }
                    else
                        soonList[#soonList + 1] = { q = q, id = q.soon, ed = q.ed, eta = eta }
                    end
                end
            end
        end

        -- 进行中：按结束时间升序（越早截止越靠前）
        table.sort(activeList, function(a, b)
            if a.ed == b.ed then return a.q.i < b.q.i end
            return a.ed < b.ed
        end)
        -- 即将开始：按开始时间升序（越快开始越靠前）
        table.sort(soonList, function(a, b)
            if a.eta == b.eta then return a.q.i < b.q.i end
            return a.eta < b.eta
        end)

        -- 先进行中、后即将开始；即将开始只取最近 limit 条
        for _, it in ipairs(activeList) do ordered[#ordered + 1] = it end
        for k = 1, math.min(limit, #soonList) do ordered[#ordered + 1] = soonList[k] end
    end

    local orderKey = ""
    for _, it in ipairs(ordered) do orderKey = orderKey .. it.id .. "," end

    -- 顺序或集合变了才重建；重建 = 清掉本 Mod 全部实例再按序灌回去，
    -- 这样 list 顺序与目标顺序严格一致（差量增删会把新条目甩到末尾，排序会乱）
    local needRebuild = (orderKey ~= lastOrder)
    if not needRebuild and #ordered > 0 then
        if safe(function() return root:HasField(tostring(ordered[1].id)) end) ~= true then
            needRebuild = true                   -- 换存档 / 实例被清过
        end
    end

    local added, removed = 0, 0
    if needRebuild then
        for _, q in ipairs(Q) do
            if remove(root, q.soon) then removed = removed + 1 end
            if remove(root, q.active) then removed = removed + 1 end
        end
        for _, it in ipairs(ordered) do
            if add(tm, root, it.id, it.ed) then added = added + 1 end
        end
        lastOrder = orderKey
    end

    -- 游戏会把运行时新建的原版任务实例追加到容器末尾，从而排到本 Mod 条目后面。
    -- 每轮检查一次，位置不对就把本 Mod 条目按目标顺序搬回末尾（已正确时零写入）。
    local moved = reorderOwnToTail(root, ordered)

    -- 放在最后：此时本轮的删 / 增 / 移位都已落定，容器里剩下的就是「真实存在」的条目，
    -- 拿它当判据才能既清掉孤儿追踪、又不误删玩家仍在追踪的有效条目。
    local pruned = pruneTracking(env, root)

    if firstRun then
        firstRun = false
        log(string.format(
            'refresh OK | v%s | 定义[900011]=%s | 年份=%s 境界=%s 门派=%s 开关=%s | 目标=%d 新增=%d 删除=%d 隐藏原版=%d 归档=%d 移位=%d 清理追踪=%d',
            MOD_VERSION, probeDef(), tostring(year), tostring(level), tostring(sect), tostring(enabled),
            #ordered, added, removed, hidden, archivedNow, moved, pruned))
        -- 一条能直接定位失败点的结论：目标不为 0 却一条都没写进容器，
        -- 说明 addTask 没能构造实例（容器或定义异常），而不是"算出来是空集"
        if #ordered > 0 and added == 0 then
            local has = safe(function() return root:HasField(tostring(ordered[1].id)) end)
            logErr('注入失败：目标 ' .. #ordered .. ' 条，addTask 却一条也没写进容器'
                .. '（第一条 has=' .. tostring(has) .. '）')
        end
    elseif added > 0 or removed > 0 or hidden > 0 or archivedNow > 0 or moved > 0 or pruned > 0 then
        log(string.format('refresh 变更 | 年份=%s 境界=%s 门派=%s | 目标=%d 新增=%d 删除=%d 隐藏原版=%d 归档=%d 移位=%d 清理追踪=%d',
            tostring(year), tostring(level), tostring(sect), #ordered, added, removed, hidden, archivedNow, moved, pruned))
    end

    -- 任务面板已经打开时立即重建列表；无变化则完全不触碰 UI
    if added > 0 or removed > 0 or hidden > 0 or moved > 0 then
        safe(function()
            local mgr = CS.TaskUIManager.inst
            if mgr ~= nil then
                mgr:initTaskList(mgr:getCurType())
            end
        end)
    end
end

return M
