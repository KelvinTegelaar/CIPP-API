using System;
using System.Collections.Generic;
using System.Text;
using System.Threading;
using OfficeIMO;
using OfficeIMO.Drawing;
using OfficeIMO.Pdf;
using static OfficeIMO.OfficeLength;

namespace CIPP.Reporting
{
    /// <summary>
    /// An uploaded font family as the component kit draws and measures with it: the family OfficeIMO embeds,
    /// and per-face advance tables shaped like the kit's Helvetica ones. Immutable, so one instance serves
    /// every render. A null face anywhere in the kit means the built-in Helvetica.
    /// </summary>
    internal sealed class ReportFace
    {
        // The hhea ascender a cell's first baseline is seated by. Capped so the callout and table pads worked
        // out from it stay positive; a font with a taller ascender sits a little low in its cells.
        private const double MaxAscent = 1.3;

        public ReportFace(string family, PdfEmbeddedFontFamily embedded, double ascent, double[] regular, double[] bold, bool[] has)
        {
            Family = family; Embedded = embedded; Ascent = Math.Min(ascent, MaxAscent); Regular = regular; Bold = bold; this.has = has;
        }

        /// <summary>The name the family is registered under in a document and selected by on a run.</summary>
        public string Family { get; }
        public PdfEmbeddedFontFamily Embedded { get; }
        public double Ascent { get; }
        /// <summary>Advance widths per 1000 em for the WinAnsi codes ' '..0xFF; a missing glyph carries the '?' drawn for it.</summary>
        public double[] Regular { get; }
        /// <summary>The bold face's widths, or the regular ones when bold is synthesised.</summary>
        public double[] Bold { get; }
        private readonly bool[] has;

        /// <summary>
        /// `s` with every WinAnsi character a face of the family lacks replaced by '?', as Sanitize replaces
        /// what the standard fonts lack: OfficeIMO fails the whole document on a glyph it cannot find. Line
        /// breaks and tabs pass, and so does an emoji, which the fallback font draws.
        /// </summary>
        public string Drawable(string s)
        {
            StringBuilder? sb = null;
            for (var i = 0; i < s.Length; i++)
            {
                var code = ReportComponents.WinAnsiCode(s[i]);
                if (code < ' ' || has[code - ' ']) continue;
                sb ??= new StringBuilder(s);
                sb[i] = s[i] == ' ' ? ' ' : '?';
            }
            return sb?.ToString() ?? s;
        }
    }

    /// <summary>
    /// The process-wide registry of uploaded report fonts. PowerShell validates an upload with
    /// <see cref="Validate"/>, registers a family's files under a key with <see cref="Register"/>, and names
    /// that key in the branding's headingFont / bodyFont; a key that is not registered renders in Helvetica.
    /// </summary>
    public static class ReportFonts
    {
        // ponytail: oldest-out, not LRU. A family holds its font files, so the count bounds the memory;
        // an evicted key reads as unregistered and the caller registers it again.
        private const int MaxFamilies = 16;
        private const int First = ' ', Count = 0x100 - First;
        private const string Incomplete = "The font file is incomplete or corrupt.";
        private const string Unreadable = "The file could not be read as a font.";

        private static readonly object Gate = new();
        private static readonly Dictionary<string, ReportFace> Families = new(StringComparer.Ordinal);
        private static readonly Queue<string> Order = new();
        private static int familyNumber;

        /// <summary>Null when the file is a font the reports can embed, otherwise why it is not. Never throws.</summary>
        public static string? Validate(byte[] fontBytes)
        {
            try { return Load(fontBytes, out _, out _, out _); }
            catch { return Unreadable; }
        }

        /// <summary>
        /// Registers a family under <paramref name="key"/>. Bold, italic and bold italic are optional (null
        /// or empty): OfficeIMO synthesises a missing face from the regular one. A key already registered is
        /// kept as it is. Throws <see cref="ArgumentException"/> naming the face <see cref="Validate"/> refuses.
        /// </summary>
        public static void Register(string key, byte[] regular, byte[]? bold, byte[]? italic, byte[]? boldItalic)
        {
            if (string.IsNullOrEmpty(key)) throw new ArgumentException("A font key is required.", nameof(key));
            if (IsRegistered(key)) return;

            double[]? regularWidths = null, boldWidths = null;
            var has = new bool[Count];
            Array.Fill(has, true);
            var ascent = 0.0;
            byte[]? Face(string label, byte[]? bytes, bool required)
            {
                if (bytes is not { Length: > 0 } && !required) return null;
                string? reason;
                double[] widths; bool[] faceHas; double faceAscent;
                try { reason = Load(bytes!, out widths, out faceHas, out faceAscent); }
                catch { reason = Unreadable; widths = Array.Empty<double>(); faceHas = Array.Empty<bool>(); faceAscent = 0; }
                if (reason is not null) throw new ArgumentException($"{label} font: {reason}");
                for (var i = 0; i < Count; i++) has[i] &= faceHas[i];
                if (label == "Regular") { regularWidths = widths; ascent = faceAscent; }
                if (label == "Bold") boldWidths = widths;
                return bytes;
            }
            regular = Face("Regular", regular, required: true)!;
            bold = Face("Bold", bold, required: false);
            italic = Face("Italic", italic, required: false);
            boldItalic = Face("Bold italic", boldItalic, required: false);

            var family = "CippFont" + Interlocked.Increment(ref familyNumber).ToString(System.Globalization.CultureInfo.InvariantCulture);
            // ponytail: italic text is measured with the upright face's widths, as the Helvetica obliques are.
            var face = new ReportFace(family, new PdfEmbeddedFontFamily(family, regular, bold, italic, boldItalic), ascent, regularWidths!, boldWidths ?? regularWidths!, has);
            lock (Gate)
            {
                if (!Families.TryAdd(key, face)) return;
                Order.Enqueue(key);
                while (Order.Count > MaxFamilies) Families.Remove(Order.Dequeue());
            }
        }

        public static bool IsRegistered(string key) => Find(key) is not null;

        internal static ReportFace? Find(string? key)
        {
            if (string.IsNullOrEmpty(key)) return null;
            lock (Gate) return Families.TryGetValue(key, out var face) ? face : null;
        }

        // Checks one font file and reads what the kit needs from it. The sfnt checks give a refusal its reason;
        // the trial render is the judge of everything else, since only a render agrees with a render.
        private static string? Load(byte[] f, out double[] widths, out bool[] has, out double ascent)
        {
            widths = Array.Empty<double>(); has = Array.Empty<bool>(); ascent = 0;
            if (f is not { Length: > 0 }) return "The file is empty.";
            if (f.Length < 12) return Unreadable;
            switch (U32(f, 0))
            {
                case 0x774F4646: case 0x774F4632:
                    return "WOFF and WOFF2 web fonts are not supported. Upload the TTF or OTF file instead.";
                case 0x74746366:
                    return "Font collections (.ttc) are not supported. Upload a single TTF or OTF file.";
                case 0x00010000: case 0x4F54544F: case 0x74727565:
                    break;
                default:
                    return "The file is not a TrueType or OpenType font.";
            }

            var tables = new Dictionary<string, (int offset, int length)>(StringComparer.Ordinal);
            var numTables = U16(f, 4);
            for (var i = 0; i < numTables; i++)
            {
                var rec = 12 + i * 16;
                if (rec + 16 > f.Length) return Incomplete;
                long offset = U32(f, rec + 8), length = U32(f, rec + 12);
                if (offset + length > f.Length) return Incomplete;
                tables[Encoding.Latin1.GetString(f, rec, 4)] = ((int)offset, (int)length);
            }
            if (tables.ContainsKey("fvar")) return "Variable fonts are not supported. Upload a static TTF or OTF file for each weight.";
            if (tables.TryGetValue("OS/2", out var os2) && os2.length >= 10)
            {
                var fsType = U16(f, os2.offset + 8);
                if ((fsType & 0x0002) != 0) return "The font's licence does not allow it to be embedded in documents.";
                if ((fsType & 0x0100) != 0) return "The font's licence does not allow it to be subsetted, which embedding in a PDF needs.";
                if ((fsType & 0x0200) != 0) return "The font's licence only allows bitmap embedding.";
            }
            if (!tables.TryGetValue("head", out var head) || head.length < 20 || !tables.TryGetValue("hhea", out var hhea) || hhea.length < 6) return Incomplete;
            var unitsPerEm = U16(f, head.offset + 18);
            if (unitsPerEm == 0) return Incomplete;
            ascent = (short)U16(f, hhea.offset + 4) / (double)unitsPerEm;

            // Per-character advances are what the kit sums: OfficeIMO lays the reports out unkerned.
            var faces = new OfficeFontFaceCollection();
            if (!faces.TryAdd("f", f, OfficeFontStyle.Regular) || faces.Faces.Count == 0) return Unreadable;
            if (!faces.Faces[0].CanEmbedAsStaticPdfFont) return "The font cannot be embedded as a static font. Upload a static TTF or OTF file.";
            widths = new double[Count]; has = new bool[Count];
            for (var code = First; code <= 0xFF; code++)
            {
                var ch = code is >= 0x80 and < 0xA0 ? ReportComponents.WinAnsiSpecials[code - 0x80] : (char)code;
                has[code - First] = faces.TryMeasureText(ch.ToString(), 1000, "f", OfficeFontStyle.Regular, out var w);
                widths[code - First] = w;
            }
            var ascii = new StringBuilder();
            for (var code = First; code < 0x7F; code++)
            {
                if (!has[code - First]) return "The font has no glyphs for basic Latin text.";
                ascii.Append((char)code);
            }
            for (var i = 0; i < Count; i++) if (!has[i]) widths[i] = widths['?' - First];

            try
            {
                var options = new PdfCreateOptions { EmbedDefaultFonts = false, TextKerning = false };
                options.RegisterNamedFontFamily(new PdfEmbeddedFontFamily("CippFontTrial", f, null, null, null));
                var text = ascii.ToString();
                PdfDocument.Create(compose => compose.Page(p =>
                {
                    p.Size(PdfPageSizes.A4);
                    p.Margin(Points(ReportStyles.PagePadding));
                    p.Content(cc => cc.Item(i => i.AddParagraph(b => { b.RunDefaults.FontFamily = "CippFontTrial"; b.AddText(text); }, OfficeAlignment.Left, null, new PdfParagraphStyle())));
                }), options).ToBytes(new PdfSaveOptions { AllowLoss = true });
            }
            catch { return "The font could not be embedded in a PDF."; }
            return null;
        }

        private static int U16(byte[] f, int o) => (f[o] << 8) | f[o + 1];
        private static uint U32(byte[] f, int o) => ((uint)f[o] << 24) | ((uint)f[o + 1] << 16) | ((uint)f[o + 2] << 8) | f[o + 3];
    }
}
