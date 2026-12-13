'use strict';
'require form';
'require network';

return network.registerProtocol('cp3cell', {
	getI18n: function() {
		return _('CP3NV1 Cellular (SIPA)');
	},

	getIfname: function() {
		return 'sipa_eth0';
	},

	getPackageName: function() {
		return 'cp3cell';
	},

	isFloating: function() {
		return true;
	},

	isVirtual: function() {
		return true;
	},

	getDevices: function() {
		return null;
	},

	containsDevice: function(ifname) {
		return (network.getIfnameOf(ifname) == 'sipa_eth0');
	},

	renderFormOptions: function(s) {
		var o;

		o = s.taboption('general', form.Value, 'apn', _('APN'));
		o.placeholder = '3gnet';
		o.rmempty = true;

		o = s.taboption('general', form.ListValue, 'pdptype', _('PDP Type'));
		o.value('IPV4V6', 'IPv4/IPv6');
		o.value('IP', 'IPv4');
		o.default = 'IPV4V6';

		o = s.taboption('general', form.Flag, 'peerdns', _('Use DNS servers advertised by peer'));
		o.default = o.enabled;
	}
});
