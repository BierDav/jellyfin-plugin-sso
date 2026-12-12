# The Jellyfin 12 SSO fork

`patched` is the newest [9p4/jellyfin-plugin-sso](https://github.com/9p4/jellyfin-plugin-sso)
release plus the patches listed in `.fork-kit.toml`, for Jellyfin 12 in the
selfhosted-platform cluster. Upstream is archived; its last release,
`v4.0.0.4`, targets Jellyfin 10.11. The Jellyfin 12 port is written here as
ordinary source commits on 9p4's code, from Jellyfin's 12.x API and release
notes. Nothing is merged or cherry-picked from other forks.

Every push to `patched` builds the plugin zip and releases it as the GitHub
release `<upstream>-custom.<n>` (`custom-release.yml`). `<upstream>` is the
newest upstream release merged into `patched` (`4.0.0.4` for `v4.0.0.4`), and
`<n>` counts the fork's releases on it.

## Versions

Jellyfin needs a four-part `System.Version` in `meta.json`, and upstream
already uses all four parts. The fork's version keeps upstream's first three
and puts the release number into the fourth:

| Upstream tag | Fork tag           | `meta.json` version | Plugin folder                         |
| ------------ | ------------------ | ------------------- | ------------------------------------- |
| `v4.0.0.4`   | `4.0.0.4-custom.1` | `4.0.0.4001`        | `SSO Authentication_4.0.0.4001`       |
| `v4.0.0.4`   | `4.0.0.4-custom.2` | `4.0.0.4002`        | `SSO Authentication_4.0.0.4002`       |
| `vA.B.C.D`   | `A.B.C.D-custom.n` | `A.B.C.(D*1000+n)`  | `SSO Authentication_A.B.C.(D*1000+n)` |

Each fork release sorts above upstream's `A.B.C.D` and below upstream's next
release, so Jellyfin never takes an upstream build for a newer one. `n` must
stay below 1000; the build fails otherwise. `build.yaml` keeps upstream's
`version` for local builds; CI passes the fork's version to JPRM.

The plugin keeps upstream's names (`SSO Authentication` in `meta.json` and
the folder, `SSO-Auth` in `/Plugins` and the dashboard), GUID
(`505ce9d1-d916-42fa-86ca-673ef241d7df`) and assembly (`SSO-Auth.dll`), so it
reads an existing `plugins/configurations/SSO-Auth.xml`.

## What the patches do

- **`jellyfin-12`**: targets .NET 10 (`net10.0`) and the Jellyfin 12.4.0
  NuGet packages; `build.yaml` has `targetAbi: 12.0.0.0`. Drops the
  `System.Security.Cryptography.Xml` 6.0.1 package (ASP.NET Core 10 ships it;
  6.0.1 pulled in a vulnerable `System.Security.Cryptography.Pkcs`). Jellyfin
  12 turns legacy authorization off (`EnableLegacyAuthorization = false`), so
  the callback page's account-linking request (`WebResponse.cs`) and the
  bundled `jellyfin-apiclient` 1.10.0 used by `/SSOViews/linking` send
  `Authorization: MediaBrowser …, Token="…"` instead of `X-Emby-Authorization`,
  and build token URLs with `ApiKey` instead of `api_key`. Adds
  `SSO-Auth.Tests`.
- **`plugin-release`**: `custom-release.yml` builds the zip with upstream's own
  method (the JPRM action and `build.yaml`), smoke-tests it in the Jellyfin 12
  server image (`.github/smoke-test.sh`), and releases it.
- **`native-app-sign-in`**: the callback page (`WebResponse.cs`) waited for
  the web client in its iframe to write `_deviceId2`. The apps that wrap the
  web client, such as Jellyfin for Android, give it their device through
  `window.NativeShell.AppHost` instead and never write `_deviceId2`, so the
  page stayed at "Logging in..." in them. It now signs in as the app's device
  (id, name, app name and version from `NativeShell.AppHost`) when the iframe
  has a `NativeShell`, and as the browser's `_deviceId2` otherwise. It also
  waits safely while the stored credentials have no server yet.
  `CallbackPageTests.cs` writes the page to `SSO-Auth.Tests/js/generated/`,
  and `js/callback.test.mjs` runs its script in a simulated browser and a
  simulated app.

Everything else is 9p4's code as released. The Jellyfin 12 API changes that
touch plugins (`IUserManager.Users` → `GetUsers()`, `RenameUser` and friends
taking ids, `IAuthenticationProvider.HasPassword` removed, …) are not used by
this plugin; it builds against 12.4.0 without further source changes.

### The provider configuration the cluster posts

Every field of the cluster's provider configuration exists in 9p4's `OidConfig`
and keeps 9p4's behaviour, except `PreserveAdminPermissions`, which 9p4 does not
have: Jellyfin's JSON binding ignores it. With `EnableAuthorization` on, the
plugin sets the administrator flag from `AdminRoles` on every sign-in, i.e.
`PreserveAdminPermissions: false`. In short:

- a user without one of `Roles` in the `RoleClaim` claim is refused (401 at the
  callback) and no user is created;
- `AdminRoles` sets or clears the administrator flag on every sign-in;
- the username comes from `DefaultUsernameClaim` (falling back to `sub` only
  when the user is refused anyway);
- an existing Jellyfin user of that name is linked, otherwise a user is created;
- `POST /sso/OID/Auth/{provider}` returns Jellyfin's `AuthenticationResult`.

The smoke test checks each of these.

## Building and testing

```sh
dotnet restore && dotnet build --no-restore --warnaserror && dotnet test --no-build
node --test SSO-Auth.Tests/js/*.test.mjs

# The zip, as CI builds it
mkdir -p _dist
uvx --from jprm==1.1.0 jprm plugin build . -o _dist -v 4.0.0.4001 --dotnet-framework net10.0
```

`custom-release.yml` runs on every pull request into `patched` and every push
to it. Its jobs are the required checks:

- `test`: upstream's .NET workflow (`dotnet.yml`, disabled here: restore,
  build with warnings as errors, test), then the JavaScript tests under Node:
  the bundled API client must send the `Authorization` header and `ApiKey`,
  and the callback page must sign in from a browser and from an app. They read
  the pages `dotnet test` writes, so run `dotnet test` first.
- `build`: the JPRM action from upstream's `build.yml` with the fork's version.
  Checks `meta.json` (version, `targetAbi`, GUID) and the DLLs in the zip, and
  writes the `.sha256`.
- `smoke-test` (`.github/smoke-test.sh`): installs the zip as
  `/config/plugins/SSO Authentication_<version>/` in
  `docker.io/jellyfin/jellyfin:12.4.20261026-211555` (pinned by digest),
  completes the startup wizard through the API (`/Startup/Configuration`,
  `/Startup/User`, `/Startup/Complete`) and signs in. Then:
  - the legacy `X-Emby-Token` header is refused (401) and the
    `Authorization: MediaBrowser …, Token="…"` header works;
  - `/Plugins` lists the plugin (GUID above, runtime name `SSO-Auth`) at the
    built version as `Active`;
  - `POST /sso/OID/Add/quickme` accepts the cluster's provider configuration
    (pointed at the public `https://demo.duendesoftware.com`, whose endpoints
    share the issuer's host as the default endpoint validation requires;
    Google's would need `DoNotValidateEndpoints`), and `GET /sso/OID/GetNames`
    returns `["quickme"]`;
  - `GET /sso/OID/start/quickme` redirects (302) to the issuer's
    `authorization_endpoint` with `redirect_uri=https://localhost:8096/sso/OID/redirect/quickme`
    (`SchemeOverride: https`), the client id, `response_type=code` and the
    scopes `openid profile email roles`;
  - a whole sign-in against a mock OpenID provider
    (`ghcr.io/navikt/mock-oauth2-server`) with the same configuration
    (plus `DisableHttps`, as it serves plain HTTP): `media-admin` links to
    the existing user `alice` through the `username` claim (not `sub` or
    `preferred_username`) and makes her an administrator with all folders and
    no Live TV, and her token works; signing in again with only `media` clears
    the administrator flag; a new account `carol` is created from its
    `username` claim; users with no allowed role, or no `roles` claim, are
    refused with 401 and not created. Each sign-in ends with
    `POST /sso/OID/Auth/mock` returning an `AuthenticationResult`.

Only a push to `patched` publishes: a git tag `<upstream>-custom.<n>` and a
GitHub release with the zip, its `.sha256`, and `manifest.json`, a Jellyfin
plugin repository listing just this version (MD5 `checksum`, as Jellyfin
checks it). Add
`https://github.com/BierDav/jellyfin-plugin-sso/releases/latest/download/manifest.json`
as a plugin repository to follow the newest release, or install the zip into
`plugins/SSO Authentication_<version>/` directly.

## Keeping up with upstream

[fork-kit](https://github.com/BierDav/fork-kit) runs centrally: the workflow in
`BierDav/fork-kit` syncs every repository where its GitHub App is installed
and `.fork-kit.toml` is on the default branch. This repository runs only the
guard (`.github/workflows/fork-kit.yml`) and holds no fork-kit credentials.

Upstream is archived, so a sync is not expected. fork-kit tracks the highest
four-part release tag (`track = 'tag:v\d+\.\d+\.\d+\.\d+'`), which is
`v4.0.0.4`. `track = "release"` would not do: upstream marked `v4.0.0.3` as
its GitHub "latest release", older than `v4.0.0.4`. Should 9p4 tag a new
release after all, fork-kit merges it into `fork-kit/sync` and keeps one
pull request into `patched` open for it:

- **Clean merge, green checks, no upstream `.github/` changes:** the PR merges
  itself, and the push to `patched` publishes a new release.
- **Conflicts:** the PR is labelled `fork-kit:conflict` and lists the
  conflicting files with the patches they belong to. Resolve them on
  `fork-kit/sync` (`npx github:BierDav/fork-kit#v0.3.1 resolve`, or GitHub's
  conflict editor), keeping each patch's behaviour, and merge the PR yourself.
  An upstream change of target framework or Jellyfin packages conflicts with
  `jellyfin-12`; keep `net10.0`, Jellyfin 12 and `targetAbi: 12.0.0.0`.
- **Upstream changed `.github/`:** nothing is pushed until a human has reviewed
  the change and let fork-kit take it.
- **Holding a PR:** add the label `fork-kit:hold` to any PR into `patched`.
  The required check `fork-kit/hold` then fails and auto-merge goes off, so the
  PR cannot merge until the label is removed. It holds that PR only, not
  releases.

## Repository settings this relies on

- `patched` is the default branch. `main` is upstream's branch as forked.
- **Upstream's workflows are disabled** in this fork: `build.yml`,
  `publish.yml` and `publish-nightly.yml` build and publish releases and a
  manifest for upstream, `dotnet.yml` (replaced by `test`) and `prettier.yml`
  run on upstream's `main`. Only `custom-release.yml` and `fork-kit.yml` run.
  Disable any workflow upstream adds when you review its `.github/` change.
- **No fork-kit secrets, variables or environment** here; the central workflow
  has the App's credentials.
- **A ruleset on `patched`:** a pull request and the checks `test`, `build`,
  `smoke-test` and `fork-kit/hold`; no force pushes or deletion. Repository
  admins may bypass it.
- **Auto-merge and merge commits** are allowed; the default `GITHUB_TOKEN` is
  read-only (the workflows ask for what they need).
