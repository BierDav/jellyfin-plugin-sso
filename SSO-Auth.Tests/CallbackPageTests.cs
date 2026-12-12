using System;
using System.IO;
using Xunit;

namespace Jellyfin.Plugin.SSO_Auth.Tests;

/// <summary>
/// Writes the callback page the plugin serves after the provider's redirect to
/// SSO-Auth.Tests/js/generated/, where js/callback.test.mjs runs its script in
/// a simulated browser and a simulated Jellyfin app. CI runs dotnet test first.
/// </summary>
public class CallbackPageTests
{
    private static string GeneratedDirectory()
    {
        var dir = new DirectoryInfo(AppContext.BaseDirectory);
        while (dir != null && !File.Exists(Path.Combine(dir.FullName, "SSO-Auth.Tests.csproj")))
        {
            dir = dir.Parent;
        }

        Assert.NotNull(dir);
        var generated = Path.Combine(dir.FullName, "js", "generated");
        Directory.CreateDirectory(generated);
        return generated;
    }

    [Theory]
    [InlineData("OID", false, "callback-oid.html")]
    [InlineData("OID", true, "callback-oid-linking.html")]
    public void WritesCallbackPage(string mode, bool isLinking, string file)
    {
        var page = WebResponse.Generator("state-123", "quickme", "https://media.example.org", mode, isLinking);
        File.WriteAllText(Path.Combine(GeneratedDirectory(), file), page);

        // Object spread and the like would break the page on older TV browsers.
        Assert.DoesNotContain("{...", page, StringComparison.Ordinal);
    }
}
