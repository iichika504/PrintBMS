using System.Globalization;
using System.IO.Compression;
using System.Text;
using System.Xml;

namespace PrintShop.Services;

/// <summary>
/// Minimal streaming .xlsx reader. It reads rows one at a time and the caller stops when it has enough,
/// so a sheet saved with a million empty formatted rows costs nothing.
/// </summary>
public sealed class XlsxWorkbook : IDisposable
{
    private const string RelNs = "http://schemas.openxmlformats.org/officeDocument/2006/relationships";
    private readonly ZipArchive _zip;
    private readonly Dictionary<string, string> _sheets = new(StringComparer.OrdinalIgnoreCase);
    private List<string>? _shared;

    public XlsxWorkbook(Stream stream)
    {
        _zip = new ZipArchive(stream, ZipArchiveMode.Read, leaveOpen: true);

        var rels = new Dictionary<string, string>();
        var relEntry = _zip.GetEntry("xl/_rels/workbook.xml.rels");
        if (relEntry is not null)
        {
            using var rs = relEntry.Open();
            using var rr = XmlReader.Create(rs, Settings());
            while (rr.Read())
            {
                if (rr.NodeType != XmlNodeType.Element || rr.LocalName != "Relationship") continue;
                var id = rr.GetAttribute("Id");
                var target = rr.GetAttribute("Target");
                if (id is not null && target is not null) rels[id] = target;
            }
        }

        var wb = _zip.GetEntry("xl/workbook.xml") ?? throw new InvalidDataException("This is not an Excel (.xlsx) file.");
        using var ws = wb.Open();
        using var wr = XmlReader.Create(ws, Settings());
        while (wr.Read())
        {
            if (wr.NodeType != XmlNodeType.Element || wr.LocalName != "sheet") continue;
            var name = wr.GetAttribute("name");
            var rid = wr.GetAttribute("id", RelNs);
            if (name is null || rid is null || !rels.TryGetValue(rid, out var target)) continue;
            _sheets[name.Trim()] = target.StartsWith('/') ? target.TrimStart('/') : "xl/" + target;
        }
    }

    public bool HasSheet(string name) => _sheets.ContainsKey(name.Trim());

    public IEnumerable<string> SheetNames => _sheets.Keys;

    private static XmlReaderSettings Settings() => new() { DtdProcessing = DtdProcessing.Prohibit };

    private static string ColumnOf(string? cellRef)
    {
        if (string.IsNullOrEmpty(cellRef)) return "";
        var i = 0;
        while (i < cellRef.Length && char.IsLetter(cellRef[i])) i++;
        return cellRef[..i].ToUpperInvariant();
    }

    private static List<string> LoadShared(ZipArchive zip)
    {
        var list = new List<string>();
        var entry = zip.GetEntry("xl/sharedStrings.xml");
        if (entry is null) return list;

        using var s = entry.Open();
        using var r = XmlReader.Create(s, Settings());
        StringBuilder? sb = null;
        r.Read();
        while (!r.EOF)
        {
            if (r.NodeType == XmlNodeType.Element)
            {
                if (r.LocalName == "si")
                {
                    if (r.IsEmptyElement) list.Add("");
                    else sb = new StringBuilder();
                    r.Read();
                    continue;
                }
                if (r.LocalName == "rPh") { r.Skip(); continue; }          // phonetic helper text
                if (r.LocalName == "t" && sb is not null) { sb.Append(r.ReadElementContentAsString()); continue; }
            }
            else if (r.NodeType == XmlNodeType.EndElement && r.LocalName == "si" && sb is not null)
            {
                list.Add(sb.ToString());
                sb = null;
            }
            r.Read();
        }
        return list;
    }

    private object? ToValue(string type, string text)
    {
        switch (type)
        {
            case "s": return int.TryParse(text, out var idx) && idx >= 0 && idx < _shared!.Count ? _shared[idx] : null;
            case "str": return text;
            case "e": return null;
            case "b": return text == "1";
            default: return double.TryParse(text, NumberStyles.Float, CultureInfo.InvariantCulture, out var d) ? d : text;
        }
    }

    /// <summary>Rows of one sheet as column-letter to value. Dates arrive as Excel serial numbers (double).</summary>
    public IEnumerable<Dictionary<string, object?>> ReadRows(string sheetName)
    {
        if (!_sheets.TryGetValue(sheetName.Trim(), out var path)) yield break;
        var entry = _zip.GetEntry(path);
        if (entry is null) yield break;
        _shared ??= LoadShared(_zip);

        using var stream = entry.Open();
        using var r = XmlReader.Create(stream, Settings());

        Dictionary<string, object?>? row = null;
        var col = "";
        var type = "";
        object? value = null;
        var hasValue = false;
        var inCell = false;
        var inline = new StringBuilder();

        r.Read();
        while (!r.EOF)
        {
            if (r.NodeType == XmlNodeType.Element)
            {
                var name = r.LocalName;
                if (name == "row")
                {
                    row = new Dictionary<string, object?>();
                    if (r.IsEmptyElement) { yield return row; row = null; }
                }
                else if (name == "c" && row is not null)
                {
                    col = ColumnOf(r.GetAttribute("r"));
                    type = r.GetAttribute("t") ?? "";
                    inline.Clear();
                    value = null;
                    hasValue = false;
                    inCell = !r.IsEmptyElement;
                }
                else if (name == "f") { r.Skip(); continue; }              // formula text is not a value
                else if (name == "v" && inCell)
                {
                    value = ToValue(type, r.ReadElementContentAsString());
                    hasValue = true;
                    continue;
                }
                else if (name == "t" && inCell && type == "inlineStr")
                {
                    inline.Append(r.ReadElementContentAsString());
                    hasValue = true;
                    continue;
                }
            }
            else if (r.NodeType == XmlNodeType.EndElement)
            {
                if (r.LocalName == "c" && inCell)
                {
                    if (type == "inlineStr") value = inline.ToString();
                    if (hasValue && row is not null && col.Length > 0 && !(value is string s && s.Length == 0)) row[col] = value;
                    inCell = false;
                }
                else if (r.LocalName == "row" && row is not null)
                {
                    yield return row;
                    row = null;
                }
            }
            r.Read();
        }
    }

    public void Dispose() => _zip.Dispose();
}