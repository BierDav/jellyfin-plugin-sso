using System.IO;
using System.Linq;
using System.Text.Json;
using System.Xml.Serialization;
using Jellyfin.Extensions.Json;
using Jellyfin.Plugin.SSO_Auth.Config;
using Xunit;

namespace Jellyfin.Plugin.SSO_Auth.Tests;

/// <summary>
/// The provider configuration as a client posts it to <c>/sso/OID/Add/{provider}</c>
/// and as Jellyfin stores it (XML in plugins/configurations/SSO-Auth.xml).
/// </summary>
public class OidConfigTests
{
    // A provider configuration as the selfhosted-platform bootstrap posts it,
    // including a field this plugin does not have (PreserveAdminPermissions).
    private const string BootstrapJson = """
        {"OidEndpoint":"https://auth.example.org/oidc","OidClientId":"client-id","OidSecret":"client-secret","Enabled":true,
         "EnableAuthorization":true,"EnableAllFolders":true,"EnabledFolders":[],"Roles":["media","media-admin"],
         "AdminRoles":["media-admin"],"PreserveAdminPermissions":false,"EnableFolderRoles":false,"FolderRoleMapping":[],
         "EnableLiveTvRoles":false,"EnableLiveTv":false,"EnableLiveTvManagement":false,"LiveTvRoles":[],
         "LiveTvManagementRoles":[],"RoleClaim":"roles","OidScopes":["email","roles"],"DefaultUsernameClaim":"username",
         "SchemeOverride":"https","NewPath":true,"DisablePushedAuthorization":true}
        """;

    private static void AssertBootstrapConfig(OidConfig config)
    {
        Assert.Equal("https://auth.example.org/oidc", config.OidEndpoint);
        Assert.Equal("client-id", config.OidClientId);
        Assert.Equal("client-secret", config.OidSecret);
        Assert.True(config.Enabled);
        Assert.True(config.EnableAuthorization);
        Assert.True(config.EnableAllFolders);
        Assert.Empty(config.EnabledFolders);
        Assert.Equal(new[] { "media", "media-admin" }, config.Roles);
        Assert.Equal(new[] { "media-admin" }, config.AdminRoles);
        Assert.False(config.EnableFolderRoles);
        Assert.Empty(config.FolderRoleMapping);
        Assert.False(config.EnableLiveTvRoles);
        Assert.False(config.EnableLiveTv);
        Assert.False(config.EnableLiveTvManagement);
        Assert.Empty(config.LiveTvRoles);
        Assert.Empty(config.LiveTvManagementRoles);
        Assert.Equal("roles", config.RoleClaim);
        Assert.Equal(new[] { "email", "roles" }, config.OidScopes);
        Assert.Equal("username", config.DefaultUsernameClaim);
        Assert.Equal("https", config.SchemeOverride);
        Assert.True(config.NewPath);
        Assert.True(config.DisablePushedAuthorization);

        // Not in the posted configuration: upstream's defaults.
        Assert.False(config.DisableHttps);
        Assert.False(config.DoNotValidateEndpoints);
        Assert.False(config.DoNotValidateIssuerName);
        Assert.False(config.DoNotLoadProfile);
        Assert.Null(config.PortOverride);
        Assert.Null(config.DefaultProvider);
        Assert.Null(config.AvatarUrlFormat);
    }

    /// <summary>
    /// Jellyfin 12 binds request bodies with <see cref="JsonDefaults.PascalCaseOptions"/>;
    /// every field keeps its value and unknown fields are ignored.
    /// </summary>
    [Fact]
    public void BootstrapJsonBindsWithJellyfinJsonOptions()
    {
        var config = JsonSerializer.Deserialize<OidConfig>(BootstrapJson, JsonDefaults.PascalCaseOptions);

        Assert.NotNull(config);
        AssertBootstrapConfig(config);
    }

    /// <summary>
    /// Jellyfin persists the plugin configuration with <see cref="XmlSerializer"/>;
    /// the provider and its fields survive a save and a load.
    /// </summary>
    [Fact]
    public void ProviderSurvivesXmlRoundTrip()
    {
        var configuration = new PluginConfiguration();
        configuration.OidConfigs["quickme"] = JsonSerializer.Deserialize<OidConfig>(BootstrapJson, JsonDefaults.PascalCaseOptions);
        // As the controller does it: CanonicalLinks returns a new, detached dictionary while unset.
        var links = configuration.OidConfigs["quickme"].CanonicalLinks;
        links["alice"] = new System.Guid("8c6c7b2e-6a43-4d3c-9a43-1f8c1b4e7d11");
        configuration.OidConfigs["quickme"].CanonicalLinks = links;

        var serializer = new XmlSerializer(typeof(PluginConfiguration));
        using var stream = new MemoryStream();
        serializer.Serialize(stream, configuration);
        stream.Position = 0;
        var loaded = (PluginConfiguration)serializer.Deserialize(stream);

        Assert.Equal(new[] { "quickme" }, loaded.OidConfigs.Keys.ToArray());
        AssertBootstrapConfig(loaded.OidConfigs["quickme"]);
        Assert.Equal(new System.Guid("8c6c7b2e-6a43-4d3c-9a43-1f8c1b4e7d11"), loaded.OidConfigs["quickme"].CanonicalLinks["alice"]);
    }
}
