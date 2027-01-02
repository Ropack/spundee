using System.Reflection;
using System.Runtime.Versioning;
using System.Text.Json.Serialization;
using Microsoft.EntityFrameworkCore;
using Microsoft.Extensions.DependencyInjection.Extensions;
using Microsoft.Extensions.Logging.EventLog;
using Spundee.Server.Auth;
using Spundee.Server.Backups;
using Spundee.Server.Blobs;
using Spundee.Server.Configuration;
using Spundee.Server.Data;
using Spundee.Server.Exposure;
using Spundee.Server.Features.Account;
using Spundee.Server.Features.Health;
using Spundee.Server.Features.Investments;
using Spundee.Server.Investments;
using Spundee.Server.Jobs;
using Spundee.Server.Mcp;
using Spundee.Server.Secrets;
using Spundee.Server.Web;

namespace Spundee.Server;

/// <summary>Service registration and the HTTP pipeline of the server.</summary>
public static class ServerSetup
{
    /// <summary>Name of the Windows service and of its event log source.</summary>
    public const string ServiceName = "SpundeeServer";

    public static WebApplicationBuilder AddSpundeeServer(this WebApplicationBuilder builder)
    {
        var services = builder.Services;

        // No-op unless the process runs as a Windows service.
        services.AddWindowsService(options => options.ServiceName = ServiceName);
        if (OperatingSystem.IsWindows())
        {
            UseServiceNameAsEventLogSource(services);
        }

        var paths = ServerPaths.Resolve(builder.Configuration, builder.Environment);
        services.AddSingleton(paths);

        services.AddDbContext<SpundeeDbContext>(options => options.UseSqlite(paths.ConnectionString));
        services.AddScoped<ISecretStore, SecretStore>();
        services.TryAddSingleton(TimeProvider.System);
        if (!IsGeneratingOpenApiDocument())
        {
            services.AddSpundeeDataProtection(builder.Configuration, builder.Environment, paths);

            // Runs before the job scheduler starts: hosted services start in registration order.
            services.AddHostedService<DatabaseInitializer>();
            services.AddSpundeeJobs(paths);
            services.AddSpundeeBackups(builder.Configuration);
            services.AddTrading212Sync(builder.Configuration);

            var pipeSettings = new SecretPipeSettings();
            builder.Configuration.GetSection(SecretPipeSettings.SectionName).Bind(pipeSettings);
            services.AddSingleton(pipeSettings);
            services.AddSingleton<SecretPipeListener>();
            services.AddHostedService(sp => sp.GetRequiredService<SecretPipeListener>());
        }

        // After the database initializer: the auth initializer reads the secret store at start.
        services.AddSpundeeAuth(builder.Configuration, builder.Environment, IsGeneratingOpenApiDocument());

        services.AddSpundeeWebAuth(builder.Configuration);
        services.TryAddSingleton(new FrontendFiles());

        services.AddSingleton<IBlobStore>(new FolderBlobStore(paths.BlobDirectory));

        services.AddSpundeeExposure(builder.Configuration);
        services.AddHealthFeature();
        services.AddSpundeeMcp();
        // Numbers are JSON numbers only, so the OpenAPI document and the generated clients type
        // them as numbers, not as "number or text".
        services.ConfigureHttpJsonOptions(options => options.SerializerOptions.NumberHandling = JsonNumberHandling.Strict);
        services.AddOpenApi(options => options.AddDocumentTransformer((document, _, _) =>
        {
            document.Info.Title = "Spundee server";
            return Task.CompletedTask;
        }));

        return builder;
    }

    // The build-time OpenAPI generator (Microsoft.Extensions.ApiDescription.Server) starts the host,
    // hosted services included. It must not create or migrate a database in the default data folder.
    private static bool IsGeneratingOpenApiDocument() =>
        Assembly.GetEntryAssembly()?.GetName().Name == "GetDocument.Insider";

    // The install script registers this event log source (server/deploy/).
    [SupportedOSPlatform("windows")]
    private static void UseServiceNameAsEventLogSource(IServiceCollection services) =>
        services.Configure<EventLogSettings>(settings => settings.SourceName = ServiceName);

    public static WebApplication UseSpundeeServer(this WebApplication app)
    {
        // The order matters:
        // 1. forwarded headers, so everything after them sees the client's address and scheme;
        // 2. rate limits per client address, before anything answers a sign-in request;
        // 3. authentication, which itself answers token, revocation, discovery and Google
        //    callback requests, and authorization, which sets the user from the access token;
        // 4. the rate limit per signed-in client, which needs that user;
        // 5. the endpoints.

        // Forwarded headers from the tunnel, HSTS, security headers, request log.
        app.UseSpundeeExposure();

        if (app.Environment.IsDevelopment())
        {
            // The OpenAPI document and Swagger UI are off in production (ADR-0021). The
            // document is also written at build time to server/openapi/.
            app.MapOpenApi().AllowAnonymous();
            app.UseSwaggerUI(options => options.SwaggerEndpoint("/openapi/v1.json", "Spundee server"));
        }

        app.UseFrontendCaching();
        app.UseSpundeeAddressRateLimiting();

        // From here on every endpoint requires a token or a web session unless it allows anonymous access.
        app.UseSpundeeAuth();
        app.UseSpundeeClientRateLimiting();
        app.MapHealthEndpoints();
        app.MapAccountEndpoints();
        app.MapTradeEndpoints();
        app.MapBffEndpoints();
        app.MapSpundeeMcp();
        app.MapFrontend();

        return app;
    }
}
