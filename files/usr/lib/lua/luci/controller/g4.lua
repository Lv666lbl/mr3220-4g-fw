module("luci.controller.g4", package.seeall)

local sys  = require "luci.sys"
local http = require "luci.http"
local fs   = require "nixio.fs"

local MC = "/usr/bin/modemctl"

function index()
	entry({"admin", "network", "modem"}, call("action_tool"), "4G 工具箱", 61).leaf = true
	entry({"admin", "network", "sms"}, call("action_sms"), "短信", 62).leaf = true
	entry({"admin", "network", "modemjson"}, call("action_ltejson"), nil).leaf = true
end

local function run(args)
	local ok, out = pcall(sys.exec, MC .. " " .. args .. " 2>&1")
	if not ok then return "" end
	return out or ""
end

local function kv(raw)
	local t = {}
	local imei = raw:match("\r?\n(%d%d%d%d%d%d%d%d%d%d%d%d%d%d%d)\r?\n")
	if not imei then imei = raw:match("\n(%d%d%d%d%d%d%d%d%d%d%d%d%d%d%d)") end
	t.imei = imei or ""
	t.model = raw:match("(EC%d%d%d[A-Z]?)") or ""
	t.rev = raw:match("Revision:%s*([^\r\n]+)") or ""

	if raw:match("%+CPIN:%s*READY") then
		t.sim = "READY"
	elseif raw:match("%+CME ERROR:%s*10") then
		t.sim = "SIM 未插入"
	elseif raw:match("%+CME ERROR:%s*11") or raw:match("%+CME ERROR:%s*6") then
		t.sim = "需要 PIN"
	elseif raw:match("%+CME ERROR") then
		t.sim = "SIM 异常"
	else
		t.sim = ""
	end

	local rssi, ber = raw:match("%+CSQ:%s*(%d+),(%d+)")
	if rssi then
		if tonumber(rssi) == 99 then
			t.csq = "无信号 (99,99)"
		else
			t.csq = string.format("%s,%s (%d dBm)", rssi, ber, -113 + 2 * tonumber(rssi))
		end
	else
		t.csq = ""
	end

	local creg = raw:match("%+CREG:%s*%d+,(%d+)")
	local regmap = { ["0"] = "未注册", ["1"] = "已注册(本地)", ["2"] = "搜索中",
	                 ["3"] = "注册被拒", ["4"] = "未知", ["5"] = "已注册(漫游)" }
	t.creg = creg and (regmap[creg] or creg) or ""

	t.cops = raw:match('%+COPS:%s*%d+,%d+,"([^"]*)"') or ""
	t.act = raw:match('%+COPS:%s*%d+,%d+,"[^"]*",(%d+)') or ""
	local gsm, lte = raw:match('"band",([%w]+),([%w]+)')
	if gsm and lte then
		t.band = gsm .. "," .. lte
		t.lte = lte
	else
		t.band = raw:match('"band",([^%s"]+)') or ""
		t.lte = ""
	end
	-- ICCID
	t.iccid = raw:match('%+QCCID:%s*([%w]+)') or ""
	-- 服务小区详情
	local q = raw:match('+QENG: "servingcell",(.*)')
	if q then
		local f = {}
		for s in q:gmatch('([^,\r\n]+)') do
			f[#f + 1] = (s:gsub('"', ''))
		end
		t.state  = f[1] or ""
		t.duplex = f[3] or ""
		t.mcc    = f[4] or ""
		t.mnc    = f[5] or ""
		t.cellid = f[6] or ""
		t.pci    = f[7] or ""
		t.earfcn = f[8] or ""
		t.bandno = f[10] or ""
		t.rsrp   = f[13] or ""
		t.rsrq   = f[14] or ""
		t.sinr   = f[16] or ""
	end
	local ni = raw:match('%+QNWINFO:%s*(.+)')
	if ni then
		t.nwinfo   = (ni:gsub('"', ''))
		t.bandname = ni:match('"([^"]*BAND[^"]*)"') or ""
		t.oper     = ni:match('^"[^"]*","([^"]*)"') or ""
	end

	return t
end

local function sms_stat(s)
	if s:find("UNREAD") then return "unread", "未读" end
	if s:find("UNSENT") then return "unsent", "待发送" end
	if s:find("SENT") then return "sent", "已发送" end
	return "read", "已读"
end

local function sms_parse(raw)
	local list, pending = {}, nil
	for line in (raw .. "\n"):gmatch("([^\n]*)\n") do
		local idx, stat, num, rest = line:match('%+CMGL:%s*(%d+),"([^"]*)",([^,]*),(.*)$')
		if idx then
			if pending then list[#list] = pending end
			local cls, label = sms_stat(stat)
			local d, h = rest:match('(%d+/%d+/%d+),(%d+:%d+:%d+[%+%-]?%d*)')
			local t = d and (d .. " " .. h) or rest:gsub('"', '')
			pending = { idx = idx, stat = stat, cls = cls, label = label,
			            num = num, time = t, body = "" }
		elseif pending and line ~= "" and line ~= "OK"
			and not line:match("^%s*$") and not line:find("^AT") then
			pending.body = line
			list[#list + 1] = pending
			pending = nil
		end
	end
	if pending then list[#list + 1] = pending end
	return list
end

local function fetch_raw(force)
	local cache = "/tmp/g4.cache"
	local m = fs.stat(cache)
	local age = m and (os.time() - (m.mtime or 0)) or 99999
	if not force and m then
		-- 先返回旧数据，过期则后台异步刷新，保证页面秒开
		if age > 45 then
			os.execute("(/usr/bin/modemctl all > /tmp/g4.cache.tmp 2>/dev/null; " ..
			           "mv /tmp/g4.cache.tmp /tmp/g4.cache) >/dev/null 2>&1 &")
		end
		return fs.readfile(cache) or ""
	end
	local raw = run("all")
	fs.writefile(cache, raw)
	return raw
end

function action_ltejson()
	local st = kv(fetch_raw())
	http.prepare_content("application/json")
	http.write_json({
		model = st.model, rev = st.rev, sim = st.sim, cops = st.cops,
		state = st.state, bandname = st.bandname, bandno = st.bandno,
		earfcn = st.earfcn, pci = st.pci, csq = st.csq,
		rsrp = st.rsrp, rsrq = st.rsrq, sinr = st.sinr,
		imei = st.imei, iccid = st.iccid, mcc = st.mcc, mnc = st.mnc,
		cellid = st.cellid, duplex = st.duplex
	})
end

function action_sms()
	local act = http.formvalue("action") or ""
	local msg = ""
	if act == "sms_send" then
		local num = http.formvalue("num") or ""
		local txt = http.formvalue("txt") or ""
		local out = run(string.format([[sms_send "%s" "%s"]], num, txt))
		msg = out:find("%+CMGS:") and "短信已发送" or ("发送失败：" .. out:gsub("%s+$", ""))
	elseif act == "sms_del" then
		local idx = http.formvalue("idx") or ""
		local out = run("sms_del " .. idx)
		msg = out:find("OK") and ("已删除 #" .. idx) or ("删除失败：" .. out)
	end

	local raw = fetch_raw(act ~= "" or http.formvalue("refresh") ~= nil)
	local st = kv(raw)
	local sms = sms_parse(raw)

	luci.template.render("g4sms", { st = st, sms = sms, msg = msg })
end

function action_tool()
	local msg = nil
	local act = http.formvalue("action") or ""

	if act == "sms_send" then
		local num = http.formvalue("num") or ""
		local txt = http.formvalue("txt") or ""
		local out = run(string.format([[sms_send "%s" "%s"]], num, txt))
		msg = out:find("%+CMGS:") and "短信已发送" or ("发送失败：" .. out:gsub("%s+$", ""))
	elseif act == "sms_del" then
		local idx = http.formvalue("idx") or ""
		local out = run("sms_del " .. idx)
		msg = out:find("OK") and ("已删除 #" .. idx) or ("删除失败：" .. out)
	elseif act == "band_set" then
		local mask = http.formvalue("mask") or ""
		local hex = mask:match("^0x(%x+)$")
		if hex then
			local n = 0
			for i = 1, #hex do n = n * 16 + tonumber(hex:sub(i, i), 16) end
			if n > 0 then
				local out = run(string.format("band_set %.0f", n))
				msg = out:find("OK") and ("已设置频段掩码 " .. mask .. "（十进制 " .. string.format("%.0f", n) .. "）")
				      or ("设置失败：" .. out:gsub("%s+$", ""))
			else
				local out = run("band_clear")
				msg = out:find("OK") and "已恢复全频段" or ("操作失败：" .. out)
			end
		else
			msg = "频段掩码格式错误：" .. mask
		end
	elseif act == "band_clear" then
		local out = run("band_clear")
		msg = out:find("OK") and "已恢复全频段（不限制）" or ("操作失败：" .. out:gsub("%s+$", ""))
	elseif act == "lock_set" then
		local earfcn = http.formvalue("earfcn") or ""
		local pci = http.formvalue("pci") or ""
		if earfcn:match("^%d+$") and pci:match("^%d+$") then
			local out = run(string.format("cell_lock %s %s", earfcn, pci))
			msg = out:find("OK") and ("已锁定 EARFCN " .. earfcn .. " / PCI " .. pci)
			      or ("模组拒绝该命令（本机固件 EC200TCNLBR02A03M16 疑似不支持 QNWLOCK）：" .. out:gsub("%s+$", ""))
		else
			msg = "EARFCN 和 PCI 必须是数字"
		end
	elseif act == "lock_clear" then
		local out = run("cell_unlock")
		msg = out:find("OK") and "已解除小区锁定" or ("模组不支持该命令：" .. out:gsub("%s+$", ""))
	elseif act == "imei_set" then
		local imei = http.formvalue("imei") or ""
		local out = run(string.format([[at "AT+EGMR=1,7,\"%s\"" 2]], imei))
		msg = out:find("OK") and ("IMEI 已写入 " .. imei .. "（需重启模组生效）") or ("写入失败：" .. out)
	elseif act == "at_raw" then
		local cmd = http.formvalue("cmd") or ""
		local out = run(string.format([[at "%s" 2]], cmd))
		msg = "AT 返回：\n" .. out
	end

	local raw = fetch_raw(act ~= "" or http.formvalue("refresh") ~= nil)
	local st = kv(raw)
	local sms = sms_parse(raw)

	luci.template.render("g4", { st = st, sms = sms, msg = msg })
end
