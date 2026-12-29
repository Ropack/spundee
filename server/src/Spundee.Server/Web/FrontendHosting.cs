using Microsoft.AspNetCore.Builder;
using Microsoft.Net.Http.Headers;
using Spundee.Server.Auth;

namespace Spundee.Server.Web;

/// <summary>Where the build of the frontend is described; tests point it at their own files.</summary>
/// <param name="AssetManifest">The static asset manifest, or null for the one of the server's own build.</param>
internal sealed record FrontendFiles(string? AssetManifest = null);

/// <summary>
/// Serves the web frontend: the output of <c>pnpm build</c> in <c>frontend/</c>, written to
/// <c>wwwroot</c>. The files hold no data and need no sign-in. Without a build (tests, and
/// development with the Vite server) nothing is mapped.
/// </summary>
internal static class FrontendHosting
{
    private const string IndexFile = "index.html";

    /// <summary>Vite puts files with a content hash in their name here.</summary>
    private static readonly PathString HashedAssets = "/assets";

    /// <summary>Paths of the server: an unknown one is an error, not a page of the frontend.</summary>
    private static readonly string[] ServerPrefixes =
        [OAuthServerInfo.ApiPath, "/bff", "/connect", OAuthServerInfo.McpPath, "/.well-known"];

    /// <summary>Must run before the endpoints: sets the cache header of the hashed files.</summary>
    public static WebApplication UseFrontendCaching(this WebApplication app)
    {
        app.Use(static (context, next) =>
        {
            if (context.Request.Path.StartsWithSegments(HashedAssets))
            {
                context.Response.OnStarting(static state =>
                {
                    var response = (HttpResponse)state;
                    if (response.StatusCode is StatusCodes.Status200OK or StatusCodes.Status304NotModified)
                    {
                        response.Headers.CacheControl = "public, max-age=31536000, immutable";
                    }

                    return Task.CompletedTask;
                }, context.Response);
            }

            return next(context);
        });
        return app;
    }

    public static WebApplication MapFrontend(this WebApplication app)
    {
        if (!app.Environment.WebRootFileProvider.GetFileInfo(IndexFile).Exists)
        {
            return app;
        }

        app.MapStaticAssets(app.Services.GetRequiredService<FrontendFiles>().AssetManifest).AllowAnonymous();

        // Routes of the frontend: every other path without a file extension.
        app.MapFallbackToFile(IndexFile, new StaticFileOptions
        {
            OnPrepareResponse = static context =>
                context.Context.Response.Headers[HeaderNames.CacheControl] = "no-cache",
        }).AllowAnonymous();

        // More specific than the fallback above. The fallback authorization policy applies, so
        // these answer 401 without a session or token, as before the frontend.
        foreach (var prefix in ServerPrefixes)
        {
            app.MapFallback(prefix + "/{**rest}", static () => Results.NotFound());
        }

        return app;
    }
}
