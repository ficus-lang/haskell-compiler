// fic_host_call.js -- Ficus GUI-R3a: Ficus.Host.call in JavaScript output, the twin of runtime/fic_host_task.h with the host side of
// runtime/fic_wasm_shim.js (hostStart, hostCancel, complete). Emitted once, by a program that reaches the function
// (Ficus.JsOverlay, row `Ficus.Host`).
// globalThis.ficusHosts = { <service>: (request, { signal, token }) => result or Promise<result> }, read at every call; a handler
// counts only as the object's own property (the GUI host's is a Proxy that has one for every name). The answer always comes in a later
// microtask, as in the WASM page; a killed process aborts `signal`, and an answer after that is dropped.
// Every run of the task makes a binding of its own (the andThen): Elm's scheduler keeps the kill function in the binding.

var _FicHost_token = 0;

function _FicHost_text(v)
{
	var s = typeof v === 'string' ? v : JSON.stringify(v);
	return s === undefined ? '' : s;
}

var _FicHost_call = F2(function(service, request)
{
	return A2(_Scheduler_andThen, function(_)
	{
		return _Scheduler_binding(function(callback)
		{
			var live = true;
			var hosts = (typeof globalThis === 'undefined' ? null : globalThis.ficusHosts) || {};
			var ctrl = typeof AbortController === 'undefined' ? null : new AbortController();
			var answer = new Promise(function(resolve)
			{
				if (!Object.prototype.hasOwnProperty.call(hosts, service)) { throw new Error('no-host: ' + service); }
				resolve(hosts[service](request, { signal: ctrl ? ctrl.signal : undefined, token: ++_FicHost_token }));
			});
			function done(make, text)
			{
				if (!live) { return; }
				live = false;
				callback(make(text));
			}
			answer.then(
				function(v) { done(_Scheduler_succeed, _FicHost_text(v)); },
				function(e) { done(_Scheduler_fail, e instanceof Error ? e.message : _FicHost_text(e)); });
			return function()
			{
				if (!live) { return; }
				live = false;
				if (ctrl) { ctrl.abort(); }
			};
		});
	}, _Scheduler_succeed(_Utils_Tuple0));
});
