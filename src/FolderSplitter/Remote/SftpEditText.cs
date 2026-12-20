using System.Text;

namespace QuadExplorer;

internal sealed class SftpEditText
{
    internal const int MaxBytes = 4 * 1024 * 1024;
    private const byte EolLf = 0, EolCrLf = 1, EolCr = 2;

    private static readonly UTF8Encoding Utf8NoBom = new(false, true), Utf8Bom = new(true, true);
    private static readonly UnicodeEncoding Utf16Le = new(false, true, true), Utf16Be = new(true, true, true);

    private readonly Encoding _encoding;
    private readonly byte _defaultEol;
    private readonly byte[]? _mixedEols;

    private SftpEditText(Encoding encoding, byte defaultEol, byte[]? mixedEols, string text, string format)
        => (_encoding, _defaultEol, _mixedEols, Text, Format) = (encoding, defaultEol, mixedEols, text, format);

    internal string Text { get; }
    internal string Format { get; }

    internal static SftpEditText? Decode(byte[] data)
    {
        ArgumentNullException.ThrowIfNull(data);
        if (data.Length > MaxBytes) return null;
        var (encoding, encName, bomLen) = data switch
        {
            [0xEF, 0xBB, 0xBF, ..] => ((Encoding?)Utf8Bom, "UTF-8 BOM", 3),
            [0xFF, 0xFE, 0x00, 0x00, ..] => ((Encoding?)null, "", 0),
            [0xFF, 0xFE, ..] => ((Encoding?)Utf16Le, "UTF-16 LE", 2),
            [0xFE, 0xFF, ..] => ((Encoding?)Utf16Be, "UTF-16 BE", 2),
            _ => ((Encoding?)Utf8NoBom, "UTF-8", 0),
        };
        if (encoding is null) return null;

        ReadOnlySpan<byte> payload = data.AsSpan(bomLen);
        if ((encoding is UTF8Encoding && payload.IndexOf((byte)0) >= 0) || (encoding is UnicodeEncoding && (payload.Length & 1) != 0))
            return null;

        string decoded;
        try { decoded = encoding.GetString(payload); }
        catch (DecoderFallbackException) { return null; }
        if (!TryScan(decoded, rejectControls: true, out int lf, out int crlf, out int cr)) return null;

        int kinds = (lf > 0 ? 1 : 0) + (crlf > 0 ? 1 : 0) + (cr > 0 ? 1 : 0);
        byte defaultEol = lf >= crlf && lf >= cr ? EolLf : crlf >= cr ? EolCrLf : EolCr;
        byte[]? mixed = kinds > 1 ? new byte[lf + crlf + cr] : null;
        string eolName = kinds > 1 ? "Mixed" : defaultEol switch { EolCrLf => "CRLF", EolCr => "CR", _ => "LF" };
        string text = (lf | cr) == 0 ? decoded : RewriteBreaks(decoded, decoded.Length + lf + cr, EolCrLf, mixed);
        return new SftpEditText(encoding, defaultEol, mixed, text, $"{encName} · {eolName}");
    }

    internal byte[] Encode(string text)
    {
        ArgumentNullException.ThrowIfNull(text);
        string output = _mixedEols is byte[] origEols ? RewriteMixed(text, origEols) : RewriteUniform(text);
        int byteCount = _encoding.GetByteCount(output);
        ReadOnlySpan<byte> preamble = _encoding.Preamble;
        byte[] result = new byte[checked(preamble.Length + byteCount)];
        preamble.CopyTo(result.AsSpan());
        _encoding.GetBytes(output.AsSpan(), result.AsSpan(preamble.Length));
        return result;
    }

    private string RewriteUniform(string text)
    {
        TryScan(text, rejectControls: false, out int lf, out int crlf, out int cr);
        bool unchanged = (_defaultEol == EolCrLf && (lf | cr) == 0) || (_defaultEol == EolLf && (crlf | cr) == 0) || (_defaultEol == EolCr && (crlf | lf) == 0);
        return unchanged ? text : RewriteBreaks(text, _defaultEol == EolCrLf ? checked(text.Length + lf + cr) : text.Length - crlf, _defaultEol, null);
    }

    private string RewriteMixed(string text, byte[] origEols)
    {
        var origLines = SplitLines(Text, origEols.Length + 1);
        var newLines = SplitLines(text, Math.Min(origEols.Length + 1, text.Length + 1));
        int minLines = Math.Min(origLines.Count, newLines.Count), p = 0, s = 0;
        while (p < minLines && Text.AsSpan(origLines[p].S, origLines[p].L).SequenceEqual(text.AsSpan(newLines[p].S, newLines[p].L))) p++;
        while (s < minLines - p && Text.AsSpan(origLines[^(s + 1)].S, origLines[^(s + 1)].L).SequenceEqual(text.AsSpan(newLines[^(s + 1)].S, newLines[^(s + 1)].L))) s++;

        int origBreaks = origEols.Length, newBreaks = newLines.Count - 1;
        var sb = new StringBuilder(text.Length);
        for (int i = 0; i < newLines.Count; i++)
        {
            sb.Append(text.AsSpan(newLines[i].S, newLines[i].L));
            if (i == newBreaks) break;
            byte eol = i < p && i < origBreaks ? origEols[i]
                : s > 0 && i > newBreaks - s ? origEols[origBreaks - (newBreaks - i)]
                : s > 0 && i == newBreaks - s && origBreaks - s >= p ? origEols[origBreaks - s]
                : origBreaks == newBreaks ? origEols[i]
                : _defaultEol;
            sb.Append(eol == EolCrLf ? "\r\n" : eol == EolCr ? "\r" : "\n");
        }
        return sb.ToString();
    }

    private static bool TryScan(string s, bool rejectControls, out int lf, out int crlf, out int cr)
    {
        lf = crlf = cr = 0;
        for (int i = 0; i < s.Length; i++)
            if (s[i] == '\r') { if (i + 1 < s.Length && s[i + 1] == '\n') { crlf++; i++; } else cr++; }
            else if (s[i] == '\n') lf++;
            else if (rejectControls && s[i] != '\t' && char.IsControl(s[i])) return false;
        return true;
    }

    private static string RewriteBreaks(string src, int targetLen, byte targetEol, byte[]? recordEols) =>
        string.Create(targetLen, (Src: src, Eol: targetEol, Breaks: recordEols), static (dst, st) =>
        {
            int d = 0, b = 0;
            for (int i = 0; i < st.Src.Length; i++)
            {
                char c = st.Src[i];
                if (c is not ('\r' or '\n')) { dst[d++] = c; continue; }
                byte kind = c == '\n' ? EolLf : (i + 1 < st.Src.Length && st.Src[i + 1] == '\n' ? EolCrLf : EolCr);
                if (kind == EolCrLf) i++;
                if (st.Breaks is not null) st.Breaks[b++] = kind;
                if (st.Eol == EolCrLf) { dst[d++] = '\r'; dst[d++] = '\n'; } else dst[d++] = st.Eol == EolCr ? '\r' : '\n';
            }
        });

    private static List<(int S, int L)> SplitLines(string s, int capacity)
    {
        var lines = new List<(int S, int L)>(capacity);
        int start = 0;
        for (int i = 0; i < s.Length; i++)
        {
            if (s[i] is not ('\r' or '\n')) continue;
            lines.Add((start, i - start));
            if (s[i] == '\r' && i + 1 < s.Length && s[i + 1] == '\n') i++;
            start = i + 1;
        }
        lines.Add((start, s.Length - start));
        return lines;
    }
}
