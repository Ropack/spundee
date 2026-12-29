namespace Spundee.Server.Web;

/// <summary>Session limits of the web frontend. Section <c>Spundee:Web</c>.</summary>
public sealed class WebSettings
{
    public const string SectionName = "Spundee:Web";

    /// <summary>A session ends when it was not used for this long.</summary>
    public TimeSpan IdleTimeout { get; set; } = TimeSpan.FromHours(12);

    /// <summary>A session ends this long after the sign-in, however much it is used.</summary>
    public TimeSpan MaxLifetime { get; set; } = TimeSpan.FromDays(7);
}
