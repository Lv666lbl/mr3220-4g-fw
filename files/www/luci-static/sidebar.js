/* LuCI 侧栏：单击展开 / 单击收起；概览页注入 4G LTE 状态 */
(function () {
	'use strict';

	function initSidebar() {
		var tm = document.getElementById('topmenu');
		if (!tm || window.innerWidth < 900) return false;
		if (!tm.children || tm.children.length === 0) return false;
		if (tm.getAttribute('data-g4init') === '1') return true;
		tm.setAttribute('data-g4init', '1');

		var lis = tm.getElementsByTagName('li');
		for (var i = 0; i < lis.length; i++) {
			var li = lis[i];
			if (li.parentNode !== tm) continue;

			var sub = null, a = null, k;
			for (k = 0; k < li.children.length; k++) {
				if (li.children[k].tagName === 'UL') sub = li.children[k];
				if (li.children[k].tagName === 'A') a = li.children[k];
			}
			if (!sub || !a) continue;

			/* 当前所在分支默认展开 */
			if (li.className.indexOf('active') >= 0) li.className += ' open';

			a.addEventListener('click', function (e) {
				var p = this.parentNode;
				if (!p || p.parentNode !== tm) return;
				e.preventDefault();
				e.stopPropagation();
				var isOpen = p.className.indexOf('open') >= 0;
				/* 收起其它已展开项 */
				for (var j = 0; j < tm.children.length; j++) {
					tm.children[j].className = tm.children[j].className.replace(/\s*\bopen\b/g, '');
				}
				if (!isOpen) p.className += ' open';
				return false;
			}, false);
		}
	}

	function fmt(v, unit) {
		if (v === undefined || v === null || v === '' || v === '-') return '—';
		return unit ? (v + ' ' + unit) : v;
	}

	function cell(label, value, unit) {
		return '<div class="g4s-item"><span>' + label + '</span><b>' + fmt(value, unit) + '</b></div>';
	}

	function injectLte() {
		/* 只在概览页注入一次 */
		if (document.getElementById('g4s-box')) return;

		var secs = document.querySelectorAll('.cbi-section, .cbi-section-node, section');
		var anchor = null;
		for (var i = 0; i < secs.length; i++) {
			var t = (secs[i].innerText || '').trim().split('\n')[0];
			if (t === '内存' || t === 'Memory') { anchor = secs[i]; break; }
		}
		if (!anchor) {
			var heads = document.querySelectorAll('h2, h3, legend');
			for (var j = 0; j < heads.length; j++) {
				var ht = (heads[j].innerText || '').trim();
				if (ht === '内存' || ht === 'Memory') {
					anchor = heads[j].closest ? heads[j].closest('.cbi-section') : null;
					if (!anchor) anchor = heads[j].parentNode;
					break;
				}
			}
		}
		if (!anchor) return;

		var box = document.createElement('div');
		box.id = 'g4s-box';
		box.className = 'cbi-section g4s-wrap';
		box.innerHTML = '<h3>4G LTE</h3><div class="g4s-grid" id="g4s-grid">'
			+ '<div class="g4s-item"><span>状态</span><b>读取中…</b></div></div>';

		anchor.parentNode.insertBefore(box, anchor);

		var xhr = new XMLHttpRequest();
		xhr.open('GET', '/cgi-bin/luci/admin/network/modemjson', true);
		xhr.onreadystatechange = function () {
			if (xhr.readyState !== 4) return;
			var grid = document.getElementById('g4s-grid');
			if (!grid) return;
			var d = null;
			try { d = JSON.parse(xhr.responseText); } catch (e) { d = null; }
			if (!d) { grid.innerHTML = cell('状态', '读取失败'); return; }
			var cls = { 'NOCONN': '空闲', 'IDLE': '空闲', 'CONNECT': '已连接', 'SEARCH': '搜网' };
			grid.innerHTML =
				cell('模组', d.model) +
				cell('SIM', d.sim) +
				cell('运营商', d.cops || (d.mcc ? d.mcc + '-' + d.mnc : '')) +
				cell('状态', cls[d.state] || d.state) +
				cell('频段', d.bandname || (d.bandno ? 'B' + d.bandno : '')) +
				cell('EARFCN', d.earfcn) +
				cell('PCI', d.pci) +
				cell('信号', d.csq, '') +
				cell('RSRP', d.rsrp, 'dBm') +
				cell('SINR', d.sinr, 'dB') +
				cell('IMEI', d.imei) +
				cell('ICCID', d.iccid);
		};
		xhr.send();
	}

	function boot() {
		/* 菜单由 JS 异步渲染，轮询等待就绪后再绑定 */
		var tries = 0;
		var timer = setInterval(function () {
			if (initSidebar()) { clearInterval(timer); return; }
			if (++tries > 60) clearInterval(timer);
		}, 250);

		if (/\/admin\/status\/overview|\/cgi-bin\/luci\/$/.test(location.pathname)) {
			setTimeout(injectLte, 400);
			setTimeout(injectLte, 1500);
			setTimeout(injectLte, 3000);
		}
	}

	if (document.readyState === 'complete' || document.readyState === 'interactive') {
		setTimeout(boot, 200);
	} else {
		document.addEventListener('DOMContentLoaded', boot, false);
	}
})();
