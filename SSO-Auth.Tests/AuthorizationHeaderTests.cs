using System.IO;
using Xunit;

namespace Jellyfin.Plugin.SSO_Auth.Tests;

/// <summary>
/// Jellyfin 12 turns legacy authorization off (EnableLegacyAuthorization = false):
/// it ignores X-Emby-Authorization, X-Emby-Token and the api_key query parameter.
/// The JavaScript this plugin serves must use the standard Authorization header.
/// </summary>
public class AuthorizationHeaderTests
{
    private static string ReadResource(string name)
    {
        var assembly = typeof(SSOPlugin).Assembly;
        using var stream = assembly.GetManifestResourceStream(name);
        Assert.NotNull(stream);
        using var reader = new StreamReader(stream);
        return reader.ReadToEnd();
    }

    [Theory]
    [InlineData("OID", true)]
    [InlineData("OID", false)]
    [InlineData("SAML", true)]
    public void CallbackPageSendsStandardAuthorizationHeader(string mode, bool isLinking)
    {
        var page = WebResponse.Generator("state", "quickme", "https://media.example.org", mode, isLinking);

        Assert.Contains("xhr.setRequestHeader(\n           'Authorization',\n           `MediaBrowser Client=", page.Replace("\r\n", "\n", System.StringComparison.Ordinal), System.StringComparison.Ordinal);
        Assert.Contains("Token=\"${jfToken}\"`", page, System.StringComparison.Ordinal);
        Assert.DoesNotContain("X-Emby-", page, System.StringComparison.Ordinal);
        Assert.Contains("'https://media.example.org/sso/" + mode + "/Auth/quickme'", page, System.StringComparison.Ordinal);
    }

    [Fact]
    public void BundledApiClientSendsStandardAuthorizationHeader()
    {
        var bundle = ReadResource("Jellyfin.Plugin.SSO_Auth.Views.jellyfin-apiClient.esm.min.js");

        Assert.Contains("e.Authorization=a", bundle, System.StringComparison.Ordinal);
        Assert.DoesNotContain("X-Emby-Authorization", bundle, System.StringComparison.Ordinal);
        Assert.DoesNotContain("api_key", bundle, System.StringComparison.Ordinal);
    }

    [Fact]
    public void LinkingPagesSendNoLegacyHeaders()
    {
        foreach (var name in new[]
        {
            "Jellyfin.Plugin.SSO_Auth.Config.linking.js",
            "Jellyfin.Plugin.SSO_Auth.Config.linking.html",
            "Jellyfin.Plugin.SSO_Auth.Config.config.js",
            "Jellyfin.Plugin.SSO_Auth.Views.apiClient.js",
        })
        {
            var source = ReadResource(name);
            Assert.DoesNotContain("X-Emby-", source, System.StringComparison.Ordinal);
            Assert.DoesNotContain("X-MediaBrowser-Token", source, System.StringComparison.Ordinal);
            Assert.DoesNotContain("api_key", source, System.StringComparison.Ordinal);
        }
    }
}
