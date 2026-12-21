using Microsoft.Extensions.Hosting.WindowsServices;
using Spundee.Server;

var builder = WebApplication.CreateBuilder(new WebApplicationOptions
{
    Args = args,
    // A Windows service starts in C:\Windows\System32; read appsettings.json next to the binary.
    ContentRootPath = WindowsServiceHelpers.IsWindowsService() ? AppContext.BaseDirectory : null,
});

builder.AddSpundeeServer();

var app = builder.Build();
app.UseSpundeeServer();
app.Run();
