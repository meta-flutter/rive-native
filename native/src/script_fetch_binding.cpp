/*
 * Copyright 2026 Rive
 */

// Gives scripts' fetch() a network transport. Desktop builds use the
// platform's own (scriptnet::makePlatformProvider). On the web, requests go
// to the page's Module["scriptFetch"] (platform/wasm/script_fetch.js), which
// relays them through a proxy iframe on a domain of its own, so they never
// leave from the editor's origin. NetPolicy and the per-VM limits have
// checked every request before either transport sees it.

#include "rive_native/external.hpp"

#ifdef WITH_RIVE_SCRIPTNET
#include "rive/scriptnet/net.hpp"

#include <string>
#include <vector>

using namespace rive;
using namespace rive::scriptnet;
#endif

#if defined(WITH_RIVE_SCRIPTNET) && defined(__EMSCRIPTEN__)
#include <emscripten/threading.h>

namespace
{
// clang-format off
EM_JS_DEPS(riveScriptFetch, "$UTF8ToString");

EM_JS(int, rive_script_fetch_start, (uint32_t id, const char* url, const char* method, const char* const* headers, uint32_t headerCount, const uint8_t* body, uint32_t bodySize, uint32_t timeoutMs, uint32_t maxBodyBytes), {
    var bridge = Module["scriptFetch"];
    if (!bridge || typeof document === "undefined") {
        return 0;
    }
    var list = [];
    for (var i = 0; i < headerCount; i++) {
        var at = (headers >>> 2) + i * 2;
        list.push([UTF8ToString(HEAPU32[at]), UTF8ToString(HEAPU32[at + 1])]);
    }
    // A copy out of the shared heap, so it can be transferred.
    var bytes = bodySize === 0 ? null : HEAPU8.slice(body, body + bodySize).buffer;
    bridge["start"](id, UTF8ToString(url), UTF8ToString(method), list, bytes, timeoutMs, maxBodyBytes);
    return 1;
});

EM_JS(void, rive_script_fetch_abort, (uint32_t id), {
    var bridge = Module["scriptFetch"];
    if (bridge) {
        bridge["abort"](id);
    }
});

EM_JS(void, rive_script_fetch_resume, (uint32_t id), {
    var bridge = Module["scriptFetch"];
    if (bridge) {
        bridge["resume"](id);
    }
});
// clang-format on

class WebProxyProvider : public Provider
{
public:
  void start(RequestId id, const HttpRequest& request) override
  {
    // The proxy iframe lives in the page; a worker has no way to reach it.
    if (!emscripten_is_main_browser_thread())
    {
      fail(
          id,
          {NetErrorCode::Network,
           "on the web, only scripts on the page's main thread can fetch"});
      return;
    }
    std::vector<const char*> headers;
    headers.reserve(request.headers.size() * 2);
    for (const HttpHeader& header : request.headers)
    {
      headers.push_back(header.name.c_str());
      headers.push_back(header.value.c_str());
    }
    if (!rive_script_fetch_start(
            id,
            request.url.c_str(),
            request.method.c_str(),
            headers.data(),
            (uint32_t)request.headers.size(),
            request.body.data(),
            (uint32_t)request.body.size(),
            request.timeoutMs,
            limits().maxResponseBodyBytes))
    {
      fail(id, {NetErrorCode::Disabled, "this page has no script fetch proxy"});
    }
  }

  void abort(RequestId id) override { rive_script_fetch_abort(id); }

  void resume(RequestId id) override { rive_script_fetch_resume(id); }
};
} // namespace

// `meta` is the status text, final URL, then header names and values, NUL
// separated. 0 refuses the response; 1 keeps timing the body, 2 does not.
EXPORT int riveScriptFetchRespond(
    uint32_t id,
    uint32_t status,
    const char* meta,
    uint32_t metaLength)
{
  std::vector<std::string> fields;
  size_t fieldStart = 0;
  for (size_t i = 0; i <= metaLength; i++)
  {
    if (i == metaLength || meta[i] == '\0')
    {
      fields.emplace_back(meta + fieldStart, i - fieldStart);
      fieldStart = i + 1;
    }
  }
  if (fields.size() < 2 || fields.size() % 2 != 0 || status > 999)
  {
    fail(
        id,
        {NetErrorCode::Network,
         "the script fetch proxy sent a malformed response"});
    return 0;
  }
  HttpResponse response;
  response.status = (uint16_t)status;
  response.statusText = std::move(fields[0]);
  response.url = std::move(fields[1]);
  for (size_t i = 2; i < fields.size(); i += 2)
  {
    response.headers.push_back(
        {std::move(fields[i]), std::move(fields[i + 1])});
  }
  // The proxy refuses redirects, since the browser would send every hop
  // before either side could check it. Should a proxy page still follow
  // them, a script at least never sees a response from a host the policy
  // refuses.
  if (!response.url.empty())
  {
    HttpRequest landed;
    landed.url = response.url;
    NetError error;
    if (!NetPolicy::check(landed, limits(), &error))
    {
      fail(
          id,
          {NetErrorCode::Policy, "a redirect was refused: " + error.message});
      return 0;
    }
  }
  return respond(id, std::move(response)) ? 1 : 2;
}

// More of the body. False when the transport is to read no more: until it is
// resumed, or at all once the request is over.
EXPORT bool riveScriptFetchReceive(
    uint32_t id,
    const uint8_t* bytes,
    uint32_t length)
{
  return receive(id, bytes, length);
}

EXPORT void riveScriptFetchFinish(uint32_t id) { finish(id); }

// With no code and no message, when the page had no memory for either.
EXPORT void riveScriptFetchFail(
    uint32_t id,
    const char* code,
    uint32_t codeLength,
    const char* message,
    uint32_t messageLength)
{
  if (code == nullptr || message == nullptr)
  {
    fail(
        id,
        {NetErrorCode::Network,
         "the request failed and the page is out of memory"});
    return;
  }
  fail(
      id,
      {netErrorCodeFromName(code, codeLength),
       std::string(message, messageLength)});
}
#endif

// Returns whether scripts can now reach the network: false once disabled,
// and on platforms without a transport (or builds without script networking)
// even when asked to enable.
EXPORT bool riveScriptFetchSetEnabled(bool enabled)
{
#ifdef WITH_RIVE_SCRIPTNET
  if (!enabled)
  {
    // Requests already started finish on the transport that started them.
    setProvider(nullptr);
    return false;
  }
  if (!hasProvider())
  {
#ifdef __EMSCRIPTEN__
    setProvider(make_rcp<WebProxyProvider>());
#else
    setProvider(makePlatformProvider());
#endif
  }
  return hasProvider();
#else
  return false;
#endif
}
