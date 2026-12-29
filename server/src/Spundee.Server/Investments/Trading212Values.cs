using System.Globalization;
using System.Text.Json;
using System.Text.RegularExpressions;

namespace Spundee.Server.Investments;

/// <summary>
/// Value normalisation of ADR-0020: exact decimal text for numbers and fixed-width UTC text for
/// times. It must give the same text as <c>values.dart</c> of the CLI, because rows migrated from
/// the CLI store and rows synced by the server are compared and matched by these texts.
/// </summary>
internal static partial class Trading212Values
{
    private const string UtcFormat = "yyyy-MM-dd'T'HH:mm:ss.fff'Z'";

    /// <summary>
    /// Canonical decimal text of a JSON number: no exponent, no leading or trailing zeros, no
    /// negative zero. Like the CLI, a number that is not an integer goes through a double and its
    /// shortest round-trip text; the raw item keeps the original digits.
    /// </summary>
    public static string DecimalText(JsonElement number)
    {
        if (number.TryGetInt64(out var integer))
        {
            return integer.ToString(CultureInfo.InvariantCulture);
        }

        var value = number.GetDouble();
        if (!double.IsFinite(value))
        {
            throw new Trading212Exception(Trading212Exception.InvalidNumber, "A number is out of range.");
        }

        return ExpandExponent(value.ToString("R", CultureInfo.InvariantCulture));
    }

    /// <summary>Canonical decimal text without its sign.</summary>
    public static string WithoutSign(string decimalText) => decimalText.TrimStart('-');

    /// <summary>
    /// An API time (ISO 8601 with <c>Z</c> or an offset) as UTC text. Anything else fails, so a
    /// changed format is noticed.
    /// </summary>
    public static string ParseTime(string text)
    {
        // Digits after the milliseconds are cut off, not rounded, as in the CLI.
        var match = IsoTime().Match(text.Trim());
        if (match.Success
            && DateTimeOffset.TryParseExact(
                match.Groups["time"].Value.Replace(' ', 'T')
                    + "." + match.Groups["fraction"].Value.PadRight(3, '0')[..3]
                    + (match.Groups["zone"].Value is "Z" ? "+00:00" : match.Groups["zone"].Value.Replace(":", string.Empty).Insert(3, ":")),
                "yyyy-MM-dd'T'HH:mm:ss.fffzzz",
                CultureInfo.InvariantCulture,
                DateTimeStyles.None,
                out var time))
        {
            return UtcText(time);
        }

        throw new Trading212Exception(Trading212Exception.InvalidTime, "Not an ISO 8601 time with a zone.");
    }

    /// <summary>Fixed-width UTC text with milliseconds (<c>2030-01-31T14:05:00.000Z</c>): text order is time order.</summary>
    public static string UtcText(DateTimeOffset time) => time.UtcDateTime.ToString(UtcFormat, CultureInfo.InvariantCulture);

    /// <summary>UTC text cut to the second, the time part of match keys.</summary>
    public static string ToSecond(string utcText) => utcText[..19];

    /// <summary>UTC text cut to the day.</summary>
    public static string ToDay(string utcText) => utcText[..10];

    // "-1.5E-07" to "-0.00000015": the digits are shifted as text, so no binary noise appears.
    private static string ExpandExponent(string text)
    {
        var sign = text.StartsWith('-') ? "-" : string.Empty;
        var parts = text.TrimStart('-').Split('E');
        var exponent = parts.Length > 1 ? int.Parse(parts[1], CultureInfo.InvariantCulture) : 0;
        var point = parts[0].IndexOf('.', StringComparison.Ordinal);
        var digits = parts[0].Replace(".", string.Empty, StringComparison.Ordinal);
        point = (point < 0 ? digits.Length : point) + exponent;
        if (point < 0)
        {
            digits = new string('0', -point) + digits;
            point = 0;
        }

        digits = digits.PadRight(point, '0');
        var whole = digits[..point].TrimStart('0');
        var fraction = digits[point..].TrimEnd('0');
        if (whole.Length == 0 && fraction.Length == 0)
        {
            return "0";
        }

        whole = whole.Length == 0 ? "0" : whole;
        return fraction.Length == 0 ? sign + whole : $"{sign}{whole}.{fraction}";
    }

    [GeneratedRegex(@"^(?<time>\d{4}-\d\d-\d\d[T ]\d\d:\d\d:\d\d)(?:\.(?<fraction>\d+))?(?<zone>Z|[+-]\d\d:?\d\d)$", RegexOptions.CultureInvariant)]
    private static partial Regex IsoTime();
}
