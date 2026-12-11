using System.Security.Cryptography;
using System.Text;

namespace PrintShop.Services;

public static class AuthCrypto
{
    public const int CurrentIterations = 210_000;
    private const string Alphabet = "0123456789ABCDEFGHJKMNPQRSTVWXYZ";      // no I, L, O or U: nothing to mix up when typing
    private const string TempAlphabet = "ABCDEFGHJKMNPQRSTUVWXYZabcdefghjkmnpqrstuvwxyz23456789";

    public static (string Hash, string Salt) HashPassword(string password, int iterations = CurrentIterations)
    {
        var salt = RandomNumberGenerator.GetBytes(16);
        var hash = Rfc2898DeriveBytes.Pbkdf2(Encoding.UTF8.GetBytes(password), salt, iterations, HashAlgorithmName.SHA256, 32);
        return (Convert.ToBase64String(hash), Convert.ToBase64String(salt));
    }

    public static bool Verify(string password, string hash, string salt, int iterations)
    {
        try
        {
            var expected = Convert.FromBase64String(hash);
            var actual = Rfc2898DeriveBytes.Pbkdf2(Encoding.UTF8.GetBytes(password), Convert.FromBase64String(salt),
                Math.Max(1, iterations), HashAlgorithmName.SHA256, expected.Length);
            return CryptographicOperations.FixedTimeEquals(expected, actual);
        }
        catch (FormatException) { return false; }
    }

    public static string Sha256Hex(string text) => Convert.ToHexString(SHA256.HashData(Encoding.UTF8.GetBytes(text)));

    public static string NewToken() =>
        Convert.ToBase64String(RandomNumberGenerator.GetBytes(32)).Replace('+', '-').Replace('/', '_').TrimEnd('=');

    /// <summary>16 characters (80 bits of randomness) shown as XXXX-XXXX-XXXX-XXXX.</summary>
    public static string NewPasskey()
    {
        var c = new char[16];
        for (var i = 0; i < c.Length; i++) c[i] = Alphabet[RandomNumberGenerator.GetInt32(Alphabet.Length)];
        return string.Join("-", new string(c, 0, 4), new string(c, 4, 4), new string(c, 8, 4), new string(c, 12, 4));
    }

    public static string NewTempPassword()
    {
        var c = new char[12];
        for (var i = 0; i < c.Length; i++) c[i] = TempAlphabet[RandomNumberGenerator.GetInt32(TempAlphabet.Length)];
        return new string(c);
    }

    /// <summary>Upper-case, no spaces or dashes, look-alike letters fixed. Returns "" when the text can't be a passkey.</summary>
    public static string NormalizePasskey(string? input)
    {
        var sb = new StringBuilder();
        foreach (var ch in (input ?? "").ToUpperInvariant())
        {
            if (ch is ' ' or '-' or '_') continue;
            var c = ch switch { 'O' => '0', 'I' => '1', 'L' => '1', _ => ch };
            if (Alphabet.IndexOf(c) < 0) return "";
            sb.Append(c);
        }
        return sb.Length == 16 ? sb.ToString() : "";
    }

    public static string CleanKey(string? text) =>
        new((text ?? "").Where(c => c is not (' ' or '-' or '\t' or '\r' or '\n')).Select(char.ToUpperInvariant).ToArray());
}