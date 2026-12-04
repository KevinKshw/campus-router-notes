'use strict';
'require view';
'require uci';
'require fs';
'require rpc';
'require form';

var callHostHints = rpc.declare({
	object: 'luci-rpc',
	method: 'getHostHints',
	expect: { '': {} }
});

return view.extend({
	load: function() {
		return Promise.all([
			callHostHints(),
			fs.exec('/usr/sbin/devlimit', ['status']),
			uci.load('devlimit')
		]);
	},

	render: function(res) {
		var hosts = res[0] || {};
		var statusOut = ((res[1] && res[1].stdout) || '').trim();
		var active = statusOut.indexOf('active') === 0;

		/* online devices from host hints */
		var choices = [['', _('— custom IP —')]];
		for (var mac in hosts) {
			var h = hosts[mac] || {};
			var ip = h.ipaddr || (h.ipaddrs && h.ipaddrs.length ? h.ipaddrs[0] : null);
			if (!ip || /^10\.0\./.test(ip)) continue;  /* skip campus/WAN-side IPs; adjust to your WAN subnet */
			var nm = h.name ? String(h.name).replace(/\.lan$/,'') : (h.hostname || '');
			choices.push([ip, ip + '  ' + nm + '  (' + mac + ')']);
		}
		choices.sort(function(a,b){ return a[0].localeCompare(b[0], undefined, {numeric:true}); });
		var m, s, o;

		m = new form.Map('devlimit', _('Device Rate Limit'),
			E('div', {}, [
				_('Per-device hard caps. While any limit is enabled the NSS/ECM IPv4 offload is paused so the throttle really applies; with no active limits it runs at full hardware speed.'),
				E('br'), E('br'),
				E('span', { style: 'font-weight:bold;color:' + (active?'green':'gray') },
					active ? _('Status: ACTIVE') : _('Status: inactive')),
				E('pre', { style: 'white-space:pre-wrap;font-size:0.85em;margin-top:6px' }, statusOut)
			])
		);

		s = m.section(form.NamedSection, 'global', 'global', _('Global'));
		o = s.option(form.Flag, 'enabled', _('Master switch'), _('Off = flush all rules, keep entries.'));

		s = m.section(form.TypedSection, 'rule', _('Devices'),
			_('One section per device. MB/s values (×8 = Mbps). Defaults 20 down / 4 up. Click "Edit…" to add.'));
		s.anonymous = false;
		s.addremove = true;

		o = s.option(form.Value, 'name', _('Label'));
		o.rmempty = true;

		o = s.option(form.ListValue, 'ip', _('Device IP'));
		o.rmempty = false;
		for (var i = 0; i < choices.length; i++)
			o.value(choices[i][0], choices[i][1]);
		o.optional = false;

		o = s.option(form.Value, 'down_mbps', _('Download MB/s'),
			_('Hard cap on traffic TO this device; excess dropped.'));
		o.default = '20';
		o.datatype = 'and(uinteger,min(1))';

		o = s.option(form.Value, 'up_mbps', _('Upload MB/s'));
		o.default = '4';
		o.datatype = 'and(uinteger,min(1))';

		o = s.option(form.Flag, 'enabled', _('Enabled'));
		o.default = o.enabled;

		return m.render();
	}
});
