#!/usr/bin/env bash
# Smoke test for the plugin zip against the real Jellyfin server image. Run by
# custom-release.yml (job smoke-test); see docs/custom-fork.md. Needs docker,
# curl, jq and unzip, and ports 8096 and 8080 free on the host.
#
#   PLUGIN_ZIP=… PLUGIN_NAME=… PLUGIN_VERSION=… JELLYFIN_IMAGE=… MOCK_OIDC_IMAGE=… .github/smoke-test.sh
#
# 1. Installs the zip as /config/plugins/<Name>_<version>/, starts Jellyfin,
#    completes the startup wizard through the API and signs in.
# 2. The plugin is Active; the provider configuration the cluster's bootstrap
#    posts is accepted, listed, and /sso/OID/start redirects to the issuer.
# 3. The whole OpenID sign-in against a mock OpenID provider: role check,
#    administrator flag from AdminRoles on every sign-in, username claim,
#    linking to an existing user, and the AuthenticationResult.
set -euo pipefail

: "${PLUGIN_ZIP:?}" "${PLUGIN_NAME:?}" "${PLUGIN_VERSION:?}" "${JELLYFIN_IMAGE:?}" "${MOCK_OIDC_IMAGE:?}"

JF=http://localhost:8096
IDP=http://localhost:8080
PLUGIN_GUID=505ce9d1d91642fa86ca673ef241d7df
CLIENT='MediaBrowser Client="smoke-test", Device="CI", DeviceId="smoke-test-1", Version="1.0.0"'
work=$(mktemp -d)

fail() { echo "::error::$*" >&2; exit 1; }
pass() { echo "ok: $*"; }
on_exit() {
  status=$?
  if [[ $status -ne 0 ]]; then
    echo "::group::Jellyfin log"; docker logs jellyfin 2>&1 | tail -n 300 || true; echo "::endgroup::"
    echo "::group::Mock OpenID provider log"; docker logs oidc 2>&1 | tail -n 100 || true; echo "::endgroup::"
  fi
  docker rm -f jellyfin oidc >/dev/null 2>&1 || true
}
trap on_exit EXIT

# The plugin goes where Jellyfin installs plugins itself: <data>/plugins/<Name>_<version>.
plugin_dir="$work/config/plugins/${PLUGIN_NAME}_${PLUGIN_VERSION}"
mkdir -p "$plugin_dir" "$work/cache"
unzip -q "$PLUGIN_ZIP" -d "$plugin_dir"
[[ "$(jq -r .version "$plugin_dir/meta.json")" == "$PLUGIN_VERSION" ]] || fail "meta.json does not carry version $PLUGIN_VERSION"
ls -l "$plugin_dir"

# Both on the host network, so the browser side (curl here) and Jellyfin's
# back channel reach the mock provider under the same issuer URL.
docker run -d --name oidc --network host -e SERVER_PORT=8080 "$MOCK_OIDC_IMAGE" >/dev/null
docker run -d --name jellyfin --network host \
  -v "$work/config:/config" -v "$work/cache:/cache" "$JELLYFIN_IMAGE" >/dev/null

wait_for() {
  local url=$1 name=$2 container=$3
  for _ in $(seq 1 150); do
    if curl -fsS -o /dev/null "$url" 2>/dev/null; then return 0; fi
    [[ "$(docker inspect -f '{{.State.Running}}' "$container")" == true ]] || fail "$name exited"
    sleep 2
  done
  fail "$name did not answer $url"
}
# While it starts, Jellyfin 12 runs a setup server on the same port that
# answers /System/Info/Public and 503 elsewhere; /Startup/Configuration
# (anonymous until the wizard is complete) comes only from the real server.
wait_for "$JF/Startup/Configuration" Jellyfin jellyfin
wait_for "$IDP/mock/.well-known/openid-configuration" "the mock OpenID provider" oidc
curl -fsS "$JF/System/Info/Public" | jq -c '{Version, StartupWizardCompleted}'

# --- Startup wizard and admin sign-in --------------------------------------
json() { curl -fsS -H 'Content-Type: application/json' "$@"; }
json -X POST "$JF/Startup/Configuration" \
  -d '{"UICulture":"en-US","MetadataCountryCode":"US","PreferredMetadataLanguage":"en"}'
json "$JF/Startup/User" >/dev/null
json -X POST "$JF/Startup/User" -d '{"Name":"admin","Password":"Smoke-test-password-1"}'
json -X POST "$JF/Startup/Complete"
token=$(json -X POST "$JF/Users/AuthenticateByName" -H "Authorization: $CLIENT" \
  -d '{"Username":"admin","Pw":"Smoke-test-password-1"}' | jq -er .AccessToken)
ADMIN="$CLIENT, Token=\"$token\""
api() { json -H "Authorization: $ADMIN" "$@"; }
[[ "$(api "$JF/Users/Me" | jq -r .Name)" == admin ]] || fail "the admin token does not work"
pass "startup wizard completed, admin signed in"

# Jellyfin 12 has legacy authorization off: the legacy token header is refused.
code=$(curl -s -o /dev/null -w '%{http_code}' -H "X-Emby-Token: $token" "$JF/Users/Me")
[[ "$code" == 401 ]] || fail "X-Emby-Token was accepted ($code): legacy authorization is on"
pass "legacy X-Emby-Token refused (401), Authorization: MediaBrowser … Token accepted"

# --- The plugin is loaded ---------------------------------------------------
api "$JF/Plugins" | jq -c '.[] | {Name, Version, Id, Status}'
# The folder carries meta.json's name; /Plugins the plugin class's Name (SSO-Auth).
api "$JF/Plugins" | jq -e --arg id "$PLUGIN_GUID" --arg v "$PLUGIN_VERSION" \
  '[.[] | select((.Id | gsub("-"; "")) == $id)] | length == 1 and .[0].Status == "Active" and .[0].Version == $v and .[0].Name == "SSO-Auth"' >/dev/null \
  || fail "/Plugins does not list SSO-Auth $PLUGIN_VERSION as Active"
pass "/Plugins lists SSO-Auth $PLUGIN_VERSION ($PLUGIN_GUID) as Active, loaded from plugins/${PLUGIN_NAME}_${PLUGIN_VERSION}/"

# --- The bootstrap's provider configuration ---------------------------------
# Exactly the fields the cluster posts; only the endpoint and client differ.
# A public discovery document whose endpoints share the issuer's host, as the
# default endpoint validation requires (Google's would need DoNotValidateEndpoints).
bootstrap() {
  jq -nc --arg endpoint "$1" --arg client "$2" '{
    OidEndpoint: $endpoint, OidClientId: $client, OidSecret: "smoke-test-secret", Enabled: true,
    EnableAuthorization: true, EnableAllFolders: true, EnabledFolders: [], Roles: ["media", "media-admin"],
    AdminRoles: ["media-admin"], PreserveAdminPermissions: false, EnableFolderRoles: false, FolderRoleMapping: [],
    EnableLiveTvRoles: false, EnableLiveTv: false, EnableLiveTvManagement: false, LiveTvRoles: [],
    LiveTvManagementRoles: [], RoleClaim: "roles", OidScopes: ["email", "roles"], DefaultUsernameClaim: "username",
    SchemeOverride: "https", NewPath: true, DisablePushedAuthorization: true}'
}
ISSUER=https://demo.duendesoftware.com
api -X POST "$JF/sso/OID/Add/quickme" -d "$(bootstrap "$ISSUER" smoke-test-client)"
api "$JF/sso/OID/GetNames" | jq -e '. == ["quickme"]' >/dev/null || fail "GetNames does not return [\"quickme\"]"
pass "POST /sso/OID/Add/quickme accepted, GET /sso/OID/GetNames returns [\"quickme\"]"

authorize=$(curl -fsS "$ISSUER/.well-known/openid-configuration" | jq -er .authorization_endpoint)
read -r code location < <(curl -s -o /dev/null -w '%{http_code} %{redirect_url}\n' "$JF/sso/OID/start/quickme")
[[ "$code" == 302 ]] || fail "/sso/OID/start/quickme answered $code, not a redirect"
[[ "$location" == "$authorize?"* ]] || fail "redirect to $location, not to $authorize"
# query URL KEY: the decoded value of a query parameter.
query() { python3 -c 'import sys, urllib.parse as u; print(u.parse_qs(u.urlsplit(sys.argv[1]).query)[sys.argv[2]][0])' "$1" "$2"; }
[[ "$(query "$location" redirect_uri)" == "https://localhost:8096/sso/OID/redirect/quickme" ]] \
  || fail "redirect_uri is $(query "$location" redirect_uri)"
[[ "$(query "$location" client_id)" == smoke-test-client ]] || fail "client_id is $(query "$location" client_id)"
[[ "$(query "$location" response_type)" == code ]] || fail "response_type is not code"
[[ "$(query "$location" scope)" == "openid profile email roles" ]] || fail "scope is $(query "$location" scope)"
pass "GET /sso/OID/start/quickme redirects to $authorize with redirect_uri https://localhost:8096/sso/OID/redirect/quickme"

# --- A whole sign-in against the mock OpenID provider ----------------------
# The same configuration; the mock provider serves plain HTTP, hence DisableHttps.
api -X POST "$JF/sso/OID/Add/mock" -d "$(bootstrap "$IDP/mock" mock-client | jq -c '.DisableHttps = true')"
api "$JF/sso/OID/GetNames" | jq -e 'sort == ["mock", "quickme"]' >/dev/null || fail "GetNames does not list both providers"

# An existing Jellyfin user the provider's account must link to.
alice_id=$(api -X POST "$JF/Users/New" -d '{"Name":"alice","Password":"Alice-password-1"}' | jq -er .Id)

# Sign in as <sub> with <claims>; prints the HTTP status of the plugin's
# callback and, on success, the AuthenticationResult of /sso/OID/Auth/mock.
sso() {
  local sub=$1 claims=$2 start login callback state status
  start=$(curl -s -o /dev/null -w '%{redirect_url}' "$JF/sso/OID/start/mock")
  [[ "$start" == "$IDP/mock/authorize?"* ]] || fail "start redirected to $start"
  # The mock provider's login form: the subject and the extra claims.
  login=$(curl -s -o /dev/null -w '%{redirect_url}' --data-urlencode "username=$sub" --data-urlencode "claims=$claims" "$start")
  [[ "$login" == "https://localhost:8096/sso/OID/redirect/mock?"* ]] || fail "the provider redirected to $login"
  # SchemeOverride=https: the browser would come back over the TLS proxy; here we call Jellyfin directly.
  callback="$JF${login#https://localhost:8096}"
  state=$(query "$login" state)
  status=$(curl -s -o "$work/callback.html" -w '%{http_code}' "$callback")
  if [[ "$status" != 200 ]]; then echo "$status"; return; fi
  grep -q "var data = '$state'" "$work/callback.html" || fail "the callback page does not carry the state"
  grep -q "'Authorization'," "$work/callback.html" || fail "the callback page does not use the Authorization header"
  echo "$status"
  json -X POST "$JF/sso/OID/Auth/mock" -d "$(jq -nc --arg s "$state" \
    '{DeviceID: "smoke-sso-1", DeviceName: "CI", AppName: "smoke-test", AppVersion: "1.0.0", Data: $s}')"
}

# Admin role: links to the existing alice through the username claim
# (not sub, not preferred_username) and makes her an administrator.
out=$(sso sub-alice '{"username":"alice","preferred_username":"not-alice","email":"alice@example.org","roles":["media","media-admin"]}')
[[ "$(head -n 1 <<<"$out")" == 200 ]] || fail "alice with media-admin was refused: $out"
result=$(tail -n +2 <<<"$out")
jq -c '{User: {Name: .User.Name, Id: .User.Id, Policy: (.User.Policy | {IsAdministrator, EnableAllFolders, EnableLiveTvAccess, EnableLiveTvManagement})}, AccessToken: (.AccessToken | length > 0)}' <<<"$result"
jq -e --arg id "$alice_id" '.User.Id == $id and .User.Name == "alice" and (.AccessToken | length) > 0 and .SessionInfo != null' <<<"$result" >/dev/null \
  || fail "/sso/OID/Auth/mock did not return an AuthenticationResult for the existing alice"
jq -e '.User.Policy | .IsAdministrator == true and .EnableAllFolders == true and .EnableLiveTvAccess == false and .EnableLiveTvManagement == false' <<<"$result" >/dev/null \
  || fail "alice's policy does not follow the configuration"
alice_token=$(jq -r .AccessToken <<<"$result")
[[ "$(json -H "Authorization: $CLIENT, Token=\"$alice_token\"" "$JF/Users/Me" | jq -r .Id)" == "$alice_id" ]] \
  || fail "the SSO token does not authenticate alice"
pass "media-admin: linked to the existing user alice by the username claim, administrator, all folders, no Live TV; token works"

# Without media-admin the next sign-in clears the administrator flag.
out=$(sso sub-alice '{"username":"alice","roles":["media"]}')
[[ "$(head -n 1 <<<"$out")" == 200 ]] || fail "alice with media was refused: $out"
jq -e --arg id "$alice_id" '.User.Id == $id and .User.Policy.IsAdministrator == false' <<<"$(tail -n +2 <<<"$out")" >/dev/null \
  || fail "signing in without media-admin did not clear the administrator flag"
[[ "$(api "$JF/Users/$alice_id" | jq -r .Policy.IsAdministrator)" == false ]] || fail "alice is still an administrator"
pass "media only: same user, administrator flag cleared"

# A new account with an allowed role is created under its username claim.
out=$(sso sub-carol '{"username":"carol","roles":["media"]}')
[[ "$(head -n 1 <<<"$out")" == 200 ]] || fail "carol was refused: $out"
jq -e '.User.Name == "carol" and .User.Policy.IsAdministrator == false' <<<"$(tail -n +2 <<<"$out")" >/dev/null \
  || fail "carol was not created as a non-administrator"
pass "new account carol created from the username claim"

# No allowed role: refused at the callback, no user created, no session.
out=$(sso sub-mallory '{"username":"mallory","roles":["other"]}')
[[ "$out" == 401 ]] || fail "a user without an allowed role was not refused: $out"
api "$JF/Users" | jq -e 'map(.Name) | index("mallory") == null' >/dev/null || fail "mallory was created"
out=$(sso sub-nobody '{"username":"nobody"}')
[[ "$out" == 401 ]] || fail "a user without a roles claim was not refused: $out"
pass "users without one of Roles are refused (401) and not created"

echo "Smoke test passed."
