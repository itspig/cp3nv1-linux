'use strict';
'require view';
'require rpc';
'require ui';
'require poll';

var callGet = rpc.declare({ object: 'cp3status', method: 'get' });
var callSetCharge = rpc.declare({ object: 'cp3status', method: 'set_charge', params: [ 'limit' ] });
var callSetMode = rpc.declare({ object: 'cp3status', method: 'set_mode', params: [ 'mode' ] });
var callPower = rpc.declare({ object: 'cp3status', method: 'power', params: [ 'action' ] });

function table(rows) {
	var t = E('div', { 'class': 'table' });
	rows.forEach(function(r) {
		t.appendChild(E('div', { 'class': 'tr' }, [
			E('div', { 'class': 'td left', style: 'width:40%' }, [ r[0] ]),
			E('div', { 'class': 'td left' }, [ String(r[1]) ])
		]));
	});
	return t;
}

return view.extend({
	load: function() { return callGet(); },
	render: function(data) {
		var batt = E('div', {});
		var sig = E('div', {});
		function update(d) {
			batt.innerHTML = '';
			batt.appendChild(table([
				[ _('Level'), (d.capacity / 10).toFixed(1) + ' %' ],
				[ _('Voltage'), (d.voltage_uv / 1000000).toFixed(3) + ' V' ],
				[ _('Current'), (d.current_ua / 1000).toFixed(0) + ' mA' ],
				[ _('Temperature'), (d.temp_dc / 10).toFixed(1) + ' °C' ],
				[ _('Cycles'), d.cycles ]
			]));
			var rsrp = d.rsrp_idx ? (-140 + d.rsrp_idx) + ' dBm' : 'n/a';
			var sinr = d.sinr_idx ? (-23 + d.sinr_idx * 0.5) + ' dB' : 'n/a';
			sig.innerHTML = '';
			sig.appendChild(table([
				[ _('Network'), d.rat || 'Cellular' ],
				[ _('Mode lock'), d.mode || 'auto' ],
				[ _('RSRP'), rsrp ],
				[ _('SINR'), sinr ],
				[ _('Operator'), d.cops || 'n/a' ],
				[ _('Uptime'), Math.floor(d.uptime / 60) + ' min' ]
			]));
		}
		update(data);
		poll.add(function() { return callGet().then(update); }, 10);

		var slider = E('input', { type: 'range', min: 50, max: 100, step: 5, value: data.charge_limit || 80, style: 'width:300px' });
		var sliderVal = E('span', {}, [ (data.charge_limit || 80) + ' %' ]);
		slider.addEventListener('input', function() { sliderVal.textContent = slider.value + ' %'; });

		var modeSel = E('select', {}, [
			E('option', { value: 'auto' }, [ _('Automatic') ]),
			E('option', { value: '4g' }, [ _('4G LTE only') ]),
			E('option', { value: 'sa' }, [ _('5G SA only') ]),
			E('option', { value: 'nsa' }, [ _('5G NSA only') ])
		]);
		modeSel.value = data.mode || 'auto';

		return E('div', {}, [
			E('h2', {}, [ _('CP3NV1 Status') ]),
			E('div', { 'class': 'cbi-section' }, [
				E('h3', {}, [ _('Battery') ]), batt,
				E('div', {}, [
					_('Charge limit'), ' ', slider, ' ', sliderVal, ' ',
					E('button', { 'class': 'btn cbi-button-action', click: function() {
						callSetCharge(parseInt(slider.value)).then(function() {
							ui.addNotification(null, E('p', {}, [ _('Charge limit saved') ]));
						});
					} }, [ _('Save') ])
				])
			]),
			E('div', { 'class': 'cbi-section' }, [
				E('h3', {}, [ _('Cellular signal') ]), sig,
				E('div', {}, [
					_('Network mode'), ' ', modeSel, ' ',
					E('button', { 'class': 'btn cbi-button-action', click: function() {
						if (confirm(_('Apply network mode? Cellular drops for about a minute.')))
							callSetMode(modeSel.value).then(function() {
								ui.addNotification(null, E('p', {}, [ _('Network mode applying') ]));
							});
					} }, [ _('Apply') ])
				])
			]),
			E('div', { 'class': 'cbi-section' }, [
				E('h3', {}, [ _('Power') ]),
				E('button', { 'class': 'btn cbi-button-action', click: function() {
					if (confirm(_('Reboot now?'))) callPower('reboot');
				} }, [ _('Reboot') ]), ' ',
				E('button', { 'class': 'btn cbi-button-negative', click: function() {
					if (confirm(_('Power off? USB cable plugged in will boot it again.'))) callPower('poweroff');
				} }, [ _('Power off') ])
			])
		]);
	},
	handleSaveApply: null,
	handleSave: null,
	handleReset: null
});
