namespace Spundee.Server.Auth;

/// <summary>
/// A row of the <c>users</c> table: an allow-listed Google account that signed in at least once.
/// <see cref="Id"/> is the <c>sub</c> of every token the server issues, so a Google subject never
/// leaves the server and sync data (TREK-27) refers to this id.
/// </summary>
public sealed class SpundeeUser
{
    public Guid Id { get; set; }

    /// <summary>The Google <c>sub</c> claim (stable, unlike the e-mail address).</summary>
    public required string GoogleSubject { get; set; }

    /// <summary>The verified Google e-mail address at the last sign-in (display only, never matched).</summary>
    public string? Email { get; set; }

    /// <summary>The Google display name at the last sign-in.</summary>
    public string? DisplayName { get; set; }

    public DateTime CreatedAtUtc { get; set; }

    public DateTime LastSignInAtUtc { get; set; }
}
