// Runs the callback page's script (the page the plugin serves after the
// provider redirects back, written by CallbackPageTests.cs during dotnet test)
// in a simulated browser and in a simulated Jellyfin app that wraps the web
// client, such as Jellyfin for Android. Run with `node --test` after
// `dotnet test`.
import assert from "node:assert/strict";
import { readFileSync } from "node:fs";
import { test } from "node:test";
import vm from "node:vm";

const BASE = "https://media.example.org";

function script(file) {
  const url = new URL(`./generated/${file}`, import.meta.url);
  let html;
  try {
    html = readFileSync(url, "utf8");
  } catch (e) {
    throw new Error(`${url.pathname} is missing: run dotnet test first`, { cause: e });
  }
  return html.match(/<script>([\s\S]*)<\/script>/)[1];
}

// Signs in through the page. `client` plays the web client the page loads
// into its iframe: it gets the iframe's window and the page's localStorage
// once the page sets the iframe's src.
function signIn(file, { userAgent, client }) {
  const storage = new Map();
  const localStorage = {
    getItem: (k) => (storage.has(k) ? storage.get(k) : null),
    setItem: (k, v) => storage.set(k, String(v)),
    removeItem: (k) => storage.delete(k),
  };
  const requests = [];
  const frameWindow = {};
  const iframe = {
    contentWindow: frameWindow,
    set src(url) {
      assert.equal(url, `${BASE}/web/index.html`);
      client(frameWindow, localStorage);
    },
  };

  // Once the test gives up, the page's timers stop, so its waiting loop
  // cannot keep node running.
  let stopped = false;
  const pageSetTimeout = (fn, ms) => (stopped ? undefined : setTimeout(fn, ms));

  return new Promise((resolve, reject) => {
    const timer = setTimeout(() => {
      stopped = true;
      reject(new Error("the page never signed in (still \"Logging in...\")"));
    }, 3000);
    class XMLHttpRequest {
      open(method, url) {
        this.method = method;
        this.url = url;
        this.headers = {};
      }
      setRequestHeader(name, value) {
        this.headers[name] = value;
      }
      send(body) {
        requests.push({ method: this.method, url: this.url, body: JSON.parse(body) });
        setTimeout(() => {
          this.response = JSON.stringify({
            User: { Id: "user-1", ServerId: "server-1" },
            AccessToken: "token-1",
          });
          this.onload();
        }, 10);
      }
    }
    let ready;
    const context = {
      navigator: { userAgent, platform: "Linux armv8l", appVersion: userAgent, maxTouchPoints: 5 },
      document: {
        documentElement: { animate() {} },
        getElementById: (id) => (id === "iframe-main" ? iframe : null),
        addEventListener: (event, fn) => {
          if (event === "DOMContentLoaded") ready = fn;
        },
        createElement: () => ({ style: {} }),
      },
      localStorage,
      XMLHttpRequest,
      setTimeout: pageSetTimeout,
      console,
      location: {
        replace(url) {
          clearTimeout(timer);
          resolve({ url, requests, storage });
        },
      },
    };
    context.window = context;
    vm.createContext(context);
    vm.runInContext(script(file), context);
    ready();
  });
}

function storeServer(localStorage, delay) {
  setTimeout(() => localStorage.setItem("jellyfin_credentials", JSON.stringify({ Servers: [] })), delay / 2);
  setTimeout(
    () => localStorage.setItem("jellyfin_credentials", JSON.stringify({ Servers: [{ Id: "server-1" }] })),
    delay,
  );
}

function checkSignedIn({ url, requests, storage }) {
  assert.equal(url, `${BASE}/web/index.html`);
  const creds = JSON.parse(storage.get("jellyfin_credentials"));
  assert.equal(creds.Servers[0].AccessToken, "token-1");
  assert.equal(creds.Servers[0].UserId, "user-1");
  assert.equal(storage.get("enableAutoLogin"), "true");
  return requests;
}

test("a browser signs in as the web client's device", async () => {
  const requests = checkSignedIn(
    await signIn("callback-oid.html", {
      userAgent:
        "Mozilla/5.0 (X11; Linux x86_64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/140.0.0.0 Safari/537.36",
      client(_frame, localStorage) {
        setTimeout(() => localStorage.setItem("_deviceId2", "browser-device"), 50);
        storeServer(localStorage, 150);
      },
    }),
  );

  assert.deepEqual(requests, [
    {
      method: "POST",
      url: `${BASE}/sso/OID/Auth/quickme`,
      body: {
        deviceId: "browser-device",
        appName: "Jellyfin Web",
        appVersion: "10.8.0",
        deviceName: "Chrome",
        data: "state-123",
      },
    },
  ]);
});

test("an app that wraps the web client signs in as the app's device", async () => {
  // Jellyfin for Android injects NativeShell into the web client it loads and
  // never writes _deviceId2.
  const requests = checkSignedIn(
    await signIn("callback-oid.html", {
      userAgent:
        "Mozilla/5.0 (Linux; Android 15; Pixel 9 Build/AP3A; wv) AppleWebKit/537.36 (KHTML, like Gecko) Version/4.0 Chrome/140.0.0.0 Mobile Safari/537.36",
      client(frame, localStorage) {
        setTimeout(() => {
          frame.NativeShell = {
            AppHost: {
              deviceId: () => "android-device",
              deviceName: () => "Pixel 9",
              appName: () => "Jellyfin Android",
              appVersion: () => "2.6.3",
            },
          };
        }, 50);
        storeServer(localStorage, 150);
      },
    }),
  );

  assert.deepEqual(
    requests.map((r) => r.body),
    [
      {
        deviceId: "android-device",
        appName: "Jellyfin Android",
        appVersion: "2.6.3",
        deviceName: "Pixel 9",
        data: "state-123",
      },
    ],
  );
});

test("linking without a signed-in web client still signs in", async () => {
  const requests = checkSignedIn(
    await signIn("callback-oid-linking.html", {
      userAgent: "Mozilla/5.0 (X11; Linux x86_64; rv:140.0) Gecko/20100101 Firefox/140.0",
      client(_frame, localStorage) {
        localStorage.setItem("_deviceId2", "browser-device");
        storeServer(localStorage, 50);
      },
    }),
  );

  assert.deepEqual(
    requests.map((r) => r.url),
    [`${BASE}/sso/OID/Auth/quickme`],
  );
});
