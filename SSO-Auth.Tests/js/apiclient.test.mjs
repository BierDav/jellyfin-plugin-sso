// Runs the bundled jellyfin-apiclient the standalone linking page uses
// (/SSOViews/ApiClient.js) and checks the headers and URLs it builds.
// Jellyfin 12 accepts only `Authorization: MediaBrowser ..., Token="..."` and
// the ApiKey query parameter by default. Run with `node --test`.
import assert from "node:assert/strict";
import { test } from "node:test";

globalThis.self = globalThis;
const { default: jellyfinApiclient } =
  await import("../../SSO-Auth/Views/jellyfin-apiClient.esm.min.js");

function client() {
  const apiClient = new jellyfinApiclient.ApiClient(
    "https://media.example.org",
    "SSO-Auth",
    "0.0.0.9000",
    "DUMMY",
    "device-1",
  );
  apiClient.setAuthenticationInfo("secret-token", "user-1");
  return apiClient;
}

test("authenticated requests carry the standard Authorization header", () => {
  const headers = {};
  client().setRequestHeaders(headers);

  assert.deepEqual(Object.keys(headers), ["Authorization"]);
  assert.match(headers.Authorization, /^MediaBrowser /);
  assert.match(headers.Authorization, /Client="SSO-Auth"/);
  assert.match(headers.Authorization, /DeviceId="device-1"/);
  assert.match(headers.Authorization, /Token="secret-token"/);
});

test("fetch sends the Authorization header", async () => {
  const seen = [];
  globalThis.fetch = async (url, init) => {
    seen.push({ url, headers: init.headers });
    return new Response("{}", {
      status: 200,
      headers: { "Content-Type": "application/json" },
    });
  };
  const apiClient = client();
  await apiClient.fetch({
    type: "GET",
    url: apiClient.getUrl("sso/oid/links/user-1"),
  });

  assert.equal(seen.length, 1);
  assert.equal(seen[0].url, "https://media.example.org/sso/oid/links/user-1");
  assert.match(seen[0].headers.Authorization, /Token="secret-token"/);
  assert.equal(seen[0].headers["X-Emby-Authorization"], undefined);
});

test("token URLs use the ApiKey query parameter", () => {
  const url = client().getItemDownloadUrl("item-1");

  assert.match(url, /[?&]ApiKey=secret-token(&|$)/);
  assert.doesNotMatch(url, /api_key/);
});
