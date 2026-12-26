// fmn_host_call.js -- Firmiana GUI-R3a: Firmiana.Host.call in JavaScript output, the twin of runtime/fmn_host_task.h with the host side of
// runtime/fmn_wasm_shim.js (hostStart, hostCancel, complete). Emitted once, by a program that reaches the function
// (Firmiana.JsOverlay, row `Firmiana.Host`).
// globalThis.firmianaHosts = { <service>: (request, { signal, token }) => result or Promise<result> }, read at every call; a handler
// counts only as the object's own property (the GUI host's is a Proxy that has one for every name). The answer always comes in a later
// microtask, as in the WASM page; a killed process aborts `signal`, and an answer after that is dropped.
// Every run of the task makes a binding of its own (the andThen): Elm's scheduler keeps the kill function in the binding.

var _FmnHost_token = 0;

function _FmnHost_text(v)
{
	var s = typeof v === 'string' ? v : JSON.stringify(v);
	return s === undefined ? '' : s;
}

var _FmnHost_call = F2(function(service, request)
{
	return A2(_Scheduler_andThen, function(_)
	{
		return _Scheduler_binding(function(callback)
		{
			var live = true;
			var hosts = (typeof globalThis === 'undefined' ? null : globalThis.firmianaHosts) || {};
			var ctrl = typeof AbortController === 'undefined' ? null : new AbortController();
			var answer = new Promise(function(resolve)
			{
				if (!Object.prototype.hasOwnProperty.call(hosts, service)) { throw new Error('no-host: ' + service); }
				resolve(hosts[service](request, { signal: ctrl ? ctrl.signal : undefined, token: ++_FmnHost_token }));
			});
			function done(make, text)
			{
				if (!live) { return; }
				live = false;
				callback(make(text));
			}
			answer.then(
				function(v) { done(_Scheduler_succeed, _FmnHost_text(v)); },
				function(e) { done(_Scheduler_fail, e instanceof Error ? e.message : _FmnHost_text(e)); });
			return function()
			{
				if (!live) { return; }
				live = false;
				if (ctrl) { ctrl.abort(); }
			};
		});
	}, _Scheduler_succeed(_Utils_Tuple0));
});
