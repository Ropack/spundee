using Microsoft.Extensions.Hosting.WindowsServices;
using Spundee.Server;
using Spundee.Server.Backups;
using Spundee.Server.Investments;
using Spundee.Server.Secrets;

// `Spundee.Server secrets set <name>`: a local command that talks to the running server.
if (SecretsCommand.Handles(args))
{
    return await SecretsCommand.RunAsync(args, Console.Out, Console.Error, CancellationToken.None);
}

// `Spundee.Server backup run|restore|keygen`: local backup commands (server/README.md, Backups).
if (BackupCommand.Handles(args))
{
    return await BackupCommand.RunAsync(args, Console.Out, Console.Error, CancellationToken.None);
}

// `Spundee.Server invest migrate|full-sync`: local commands on the Trading 212 data (server/README.md, Trading 212).
if (InvestCommand.Handles(args))
{
    return await InvestCommand.RunAsync(args, Console.Out, Console.Error, CancellationToken.None);
}

var builder = WebApplication.CreateBuilder(new WebApplicationOptions
{
    Args = args,
    // A Windows service starts in C:\Windows\System32; read appsettings.json next to the binary.
    ContentRootPath = WindowsServiceHelpers.IsWindowsService() ? AppContext.BaseDirectory : null,
});

builder.AddSpundeeServer();

var app = builder.Build();
app.UseSpundeeServer();
await app.RunAsync();
return 0;
