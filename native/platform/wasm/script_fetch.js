// Script fetch() on the web. The runtime's transport (src/script_fetch_binding
// .cpp) hands each request to Module["scriptFetch"], which relays it to the
// proxy page (packages/script_fetch_proxy) in a hidden iframe on a domain of
// its own, so script requests never leave from the editor's origin. The
// iframe is created with the first request and answers on a MessageChannel
// only it holds; see proxy.js for the protocol.
Module["scriptFetch"] = (function () {
  var PROTOCOL = "script-fetch-proxy";
  var VERSION = 1;
  // How long the proxy page gets to load and answer the first request.
  var HANDSHAKE_TIMEOUT_MS = 10000;
  // Most body bytes handed to the runtime in one piece.
  var MAX_RUN_BYTES = 1 << 20;

  var encoder = new TextEncoder();
  var proxyUrl = null;
  var frame = null;
  // The channel offered to the proxy, and the one it accepted.
  var offered = null;
  var port = null;
  var handshakeTimer = 0;
  // Requests waiting for the handshake, as [message, transfer].
  var queued = [];
  // Requests sent or queued and not yet settled or aborted, by id. Each
  // timeout covers the handshake too, and the body unless the runtime says.
  var pending = new Map();

  // Under memory growth a cached heap view detaches, so take a fresh one.
  function heap() {
    return new Uint8Array(Module["wasmMemory"]["buffer"]);
  }

  // 0 when the heap has no room.
  function copyIn(bytes) {
    var ptr = Module["_malloc"](bytes.length || 1);
    if (ptr) {
      heap().set(bytes, ptr);
    }
    return ptr;
  }

  function release(ptrs) {
    for (var i = 0; i < ptrs.length; i++) {
      if (ptrs[i]) {
        Module["_free"](ptrs[i]);
      }
    }
  }

  // The runtime drops outcomes for ids it already settled or forgot.
  function reportError(id, code, message) {
    var codeBytes = encoder.encode(code);
    var messageBytes = encoder.encode(message);
    var codePtr = copyIn(codeBytes);
    var messagePtr = copyIn(messageBytes);
    // Without room for even these, it still fails, with no code or message.
    var told = codePtr && messagePtr;
    Module["_riveScriptFetchFail"](
      id,
      told ? codePtr : 0,
      told ? codeBytes.length : 0,
      told ? messagePtr : 0,
      told ? messageBytes.length : 0
    );
    release([codePtr, messagePtr]);
  }

  // Lets a body the runtime paused carry on, or see that it is over.
  function wake(entry) {
    if (entry && entry.resume) {
      var resume = entry.resume;
      entry.resume = null;
      resume();
    }
  }

  // Forgets `id`; false when it was not pending.
  function settle(id) {
    var entry = pending.get(id);
    if (!entry) {
      return false;
    }
    clearTimeout(entry.timer);
    pending.delete(id);
    wake(entry);
    return true;
  }

  // Takes a request back from the queue, or tells the proxy to stop it.
  function withdraw(id) {
    for (var i = 0; i < queued.length; i++) {
      if (queued[i][0].id === id) {
        queued.splice(i, 1);
        return;
      }
    }
    if (port) {
      port.postMessage({ type: "abort", id: id });
    }
  }

  function fail(id, code, message) {
    if (settle(id)) {
      reportError(id, code, message);
    }
  }

  // Fails a request and stops what the proxy may still be sending.
  function refuse(id, code, message) {
    fail(id, code, message);
    withdraw(id);
  }

  function outOfMemory(id) {
    refuse(id, "tooLarge", "the response does not fit in memory");
    return false;
  }

  // Reports the status and headers ahead of the body. False when the request
  // is over.
  function respond(message, entry) {
    var id = message.id;
    entry.responded = true;
    // statusText, url, then each header's name and value, NUL separated.
    // None of them can hold a NUL: the browser's Headers refuse one.
    var fields = [String(message.statusText), String(message.url)];
    var headers = message.headers || [];
    for (var i = 0; i < headers.length; i++) {
      fields.push(String(headers[i][0]), String(headers[i][1]));
    }
    var meta = encoder.encode(fields.join("\0"));
    var metaPtr = copyIn(meta);
    if (!metaPtr) {
      return outOfMemory(id);
    }
    var taken = Module["_riveScriptFetchRespond"](
      id,
      message.status | 0,
      metaPtr,
      meta.length
    );
    release([metaPtr]);
    // The runtime refused it, and failed the request itself.
    if (!taken && settle(id)) {
      withdraw(id);
    }
    // A body its script reads as it arrives is no longer timed.
    if (taken === 2) {
      clearTimeout(entry.timer);
    }
    return pending.get(id) === entry;
  }

  // Hands the runtime more of the body, waiting whenever it asks for no more
  // yet. False when the request is over.
  async function deliver(id, entry, bytes) {
    for (var at = 0; at < bytes.length; at += MAX_RUN_BYTES) {
      if (pending.get(id) !== entry) {
        return false;
      }
      var run = bytes.subarray(at, at + MAX_RUN_BYTES);
      var ptr = copyIn(run);
      if (!ptr) {
        return outOfMemory(id);
      }
      var more = Module["_riveScriptFetchReceive"](id, ptr, run.length);
      release([ptr]);
      if (!more && pending.get(id) === entry) {
        await new Promise(function (resolve) {
          entry.resume = resolve;
        });
      }
    }
    return pending.get(id) === entry;
  }

  function finish(id) {
    if (settle(id)) {
      Module["_riveScriptFetchFinish"](id);
    }
  }

  // Hands the runtime `body` from the proxy, then calls `next` unless the
  // request ended meanwhile.
  function deliverProxied(id, entry, body, next) {
    deliver(id, entry, new Uint8Array(body || new ArrayBuffer(0))).then(
      function (alive) {
        if (alive) {
          next(id);
        }
      },
      function () {
        fail(id, "network", "the response's body could not be read");
      }
    );
  }

  // Asks the proxy for a streamed body's next run.
  function readOn(id, entry) {
    if (port && pending.get(id) === entry) {
      entry.runOwed = true;
      port.postMessage({ type: "read", id: id });
    }
  }

  function onResponse(message) {
    var entry = pending.get(message.id);
    // A second answer must not fail a body already being handed over.
    if (!entry || entry.responded) {
      return;
    }
    var body = message.body;
    // A proxy that streams sends the body after the response.
    entry.streamed = body === undefined;
    if (!entry.streamed && body !== null && !(body instanceof ArrayBuffer)) {
      fail(message.id, "network", "the script fetch proxy sent a malformed response");
      return;
    }
    if (respond(message, entry)) {
      if (entry.streamed) {
        readOn(message.id, entry);
      } else {
        deliverProxied(message.id, entry, body, finish);
      }
    }
  }

  // A streamed body's next run, or its end.
  function onBody(message) {
    var id = message.id;
    var entry = pending.get(id);
    // Only the run asked for, so runs never overlap.
    if (!entry || !entry.streamed || !entry.runOwed) {
      return;
    }
    entry.runOwed = false;
    if (message.type === "end") {
      finish(id);
    } else if (!(message.body instanceof ArrayBuffer)) {
      refuse(id, "network", "the script fetch proxy sent a malformed response");
    } else {
      deliverProxied(id, entry, message.body, function () {
        readOn(id, entry);
      });
    }
  }

  // Fails the requests already sent, not those waiting for the handshake.
  function failSent(message) {
    var waiting = new Set(
      queued.map(function (item) {
        return item[0].id;
      })
    );
    var ids = Array.from(pending.keys());
    for (var i = 0; i < ids.length; i++) {
      if (!waiting.has(ids[i])) {
        fail(ids[i], "network", message);
      }
    }
  }

  // Drops the iframe and fails everything still waiting on it; the next
  // request starts over with a fresh one.
  function reset(message) {
    clearTimeout(handshakeTimer);
    if (frame) {
      frame.remove();
    }
    if (offered) {
      offered.close();
    }
    frame = null;
    offered = null;
    port = null;
    queued = [];
    var ids = Array.from(pending.keys());
    for (var i = 0; i < ids.length; i++) {
      fail(ids[i], "network", message);
    }
  }

  function onProxyMessage(event) {
    var data = event.data;
    if (!data || typeof data !== "object") {
      return;
    }
    if (data.type === "ready") {
      clearTimeout(handshakeTimer);
      port = offered;
      var waiting = queued;
      queued = [];
      for (var i = 0; i < waiting.length; i++) {
        var message = waiting[i][0];
        var entry = pending.get(message.id);
        if (!entry) {
          continue;
        }
        // Only what the handshake left of the request's time.
        message.timeoutMs = Math.max(
          1,
          Math.ceil(entry.deadline - performance.now())
        );
        port.postMessage(message, waiting[i][1]);
      }
    } else if (data.type === "response") {
      onResponse(data);
    } else if (data.type === "body" || data.type === "end") {
      onBody(data);
    } else if (data.type === "error") {
      if (data.id === 0) {
        reset(String(data.message));
      } else {
        fail(data.id, String(data.code), String(data.message));
      }
    }
  }

  function connect() {
    var origin = new URL(proxyUrl, location.href).origin;
    frame = document.createElement("iframe");
    frame.src = proxyUrl;
    // Its own origin, but nothing else: no popups, top navigation or forms.
    frame.setAttribute("sandbox", "allow-scripts allow-same-origin");
    frame.setAttribute("referrerpolicy", "no-referrer");
    frame.setAttribute("aria-hidden", "true");
    frame.tabIndex = -1;
    frame.style.display = "none";
    frame.addEventListener("load", function () {
      // A load that is not the proxy (an error page, a CSP block) never
      // receives this, since it is addressed to the proxy's origin only.
      if (offered) {
        offered.close();
        failSent("the script fetch proxy reloaded");
      }
      var channel = new MessageChannel();
      offered = channel.port1;
      offered.onmessage = onProxyMessage;
      port = null;
      frame.contentWindow.postMessage(
        { rive: PROTOCOL, type: "connect", version: VERSION },
        origin,
        [channel.port2]
      );
    });
    handshakeTimer = setTimeout(function () {
      reset("the script fetch proxy at " + origin + " did not answer");
    }, HANDSHAKE_TIMEOUT_MS);
    document.body.appendChild(frame);
  }

  function send(message, transfer) {
    if (port) {
      port.postMessage(message, transfer);
      return;
    }
    queued.push([message, transfer]);
    if (!frame) {
      connect();
    }
  }

  return {
    // The proxy page's URL, or null to refuse every request.
    "configure": function (url) {
      url = url || null;
      if (url === proxyUrl) {
        return;
      }
      reset("the script fetch proxy changed");
      proxyUrl = url;
    },
    "start": function (id, url, method, headers, body, timeoutMs, maxBodyBytes) {
      var entry = { deadline: performance.now() + timeoutMs, timer: 0 };
      pending.set(id, entry);
      if (!proxyUrl) {
        fail(id, "disabled", "no script fetch proxy is configured");
        return;
      }
      entry.timer = setTimeout(function () {
        if (pending.get(id) === entry) {
          withdraw(id);
          fail(id, "timeout", "no response before the timeout");
        }
      }, timeoutMs);
      send(
        {
          type: "fetch",
          id: id,
          url: url,
          method: method,
          headers: headers,
          body: body,
          timeoutMs: timeoutMs,
          maxBodyBytes: maxBodyBytes,
          stream: true,
        },
        body ? [body] : []
      );
    },
    "abort": function (id) {
      if (settle(id)) {
        withdraw(id);
      }
    },
    "resume": function (id) {
      wake(pending.get(id));
    },
  };
})();
