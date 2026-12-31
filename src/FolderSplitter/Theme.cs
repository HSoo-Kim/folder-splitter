using System.Drawing.Drawing2D;
using System.Runtime.InteropServices;
using System.Text;

namespace QuadExplorer;

internal static class Theme
{
    private sealed record Palette(Color Canvas, Color Surface, Color Border, Color Text,
        Color Muted, Color Accent, Color Selected, Color ErrorText, Color Hover, Color Pressed, bool Dark = false,
        Color? SidebarColor = null, Color? ListColor = null, Color? SortColor = null);

    private static readonly Palette Light = new(
        Color.FromArgb(246, 247, 249), Color.White, Color.FromArgb(222, 226, 232),
        Color.FromArgb(32, 37, 44), Color.FromArgb(96, 104, 116), Color.FromArgb(0, 95, 184),
        Color.FromArgb(229, 241, 253), Color.FromArgb(150, 45, 35),
        Color.FromArgb(235, 243, 252), Color.FromArgb(212, 231, 250));
    private static readonly Palette Dark = new(
        Color.FromArgb(27, 30, 35), Color.FromArgb(35, 39, 45), Color.FromArgb(66, 73, 83),
        Color.FromArgb(237, 240, 245), Color.FromArgb(172, 181, 194), Color.FromArgb(112, 183, 255),
        Color.FromArgb(39, 65, 92), Color.FromArgb(255, 154, 143),
        Color.FromArgb(44, 53, 64), Color.FromArgb(49, 79, 110), Dark: true);
    // Softer choices for long sessions: warm beige, muted green, and a dark theme with less contrast.
    private static readonly Palette Beige = new(
        Color.FromArgb(240, 234, 222), Color.FromArgb(250, 246, 238), Color.FromArgb(222, 212, 194),
        Color.FromArgb(58, 50, 40), Color.FromArgb(118, 106, 90), Color.FromArgb(150, 92, 36),
        Color.FromArgb(238, 226, 204), Color.FromArgb(150, 45, 35),
        Color.FromArgb(244, 236, 222), Color.FromArgb(232, 220, 198));
    private static readonly Palette Green = new(
        Color.FromArgb(230, 238, 230), Color.FromArgb(242, 247, 241), Color.FromArgb(205, 220, 204),
        Color.FromArgb(36, 52, 40), Color.FromArgb(92, 112, 96), Color.FromArgb(40, 118, 74),
        Color.FromArgb(220, 236, 222), Color.FromArgb(150, 45, 35),
        Color.FromArgb(230, 242, 231), Color.FromArgb(210, 230, 212));
    // Muted, slightly grey sky blues with navy text; only the selection and accent carry real blue.
    private static readonly Palette Sky = new(
        Color.FromArgb(230, 238, 245), Color.FromArgb(255, 255, 255), Color.FromArgb(205, 221, 234),
        Color.FromArgb(29, 50, 69), Color.FromArgb(93, 116, 136), Color.FromArgb(58, 124, 184),
        Color.FromArgb(210, 227, 242), Color.FromArgb(179, 38, 30),
        Color.FromArgb(223, 233, 243), Color.FromArgb(207, 223, 238),
        SidebarColor: Color.FromArgb(219, 231, 241), ListColor: Color.FromArgb(248, 251, 253), SortColor: Color.FromArgb(238, 244, 249));
    // Soft periwinkle blue with a hint of lavender, like a chat bubble; indigo accent.
    private static readonly Palette Pastel = new(
        Color.FromArgb(233, 237, 252), Color.FromArgb(255, 255, 255), Color.FromArgb(211, 218, 246),
        Color.FromArgb(31, 36, 64), Color.FromArgb(95, 102, 136), Color.FromArgb(91, 111, 214),
        Color.FromArgb(207, 216, 251), Color.FromArgb(179, 38, 30),
        Color.FromArgb(228, 233, 252), Color.FromArgb(211, 219, 248),
        SidebarColor: Color.FromArgb(223, 229, 251), ListColor: Color.FromArgb(247, 248, 255), SortColor: Color.FromArgb(238, 241, 253));
    private static readonly Palette Dim = new(
        Color.FromArgb(40, 42, 46), Color.FromArgb(48, 51, 56), Color.FromArgb(70, 74, 80),
        Color.FromArgb(200, 203, 208), Color.FromArgb(150, 155, 162), Color.FromArgb(125, 170, 215),
        Color.FromArgb(58, 72, 88), Color.FromArgb(230, 150, 140),
        Color.FromArgb(56, 62, 70), Color.FromArgb(64, 80, 98), Dark: true);
    // Mixed palettes give the sidebar, file list and sorted column their own colors. Color values follow
    // the public Solarized, Everforest, Gruvbox, Rosé Pine, Catppuccin and Nord palettes.
    private static readonly Palette Solarized = new(
        Color.FromArgb(238, 232, 213), Color.FromArgb(253, 246, 227), Color.FromArgb(221, 214, 193),
        Color.FromArgb(88, 110, 117), Color.FromArgb(123, 138, 139), Color.FromArgb(38, 139, 210),
        Color.FromArgb(228, 220, 195), Color.FromArgb(220, 50, 47),
        Color.FromArgb(230, 223, 200), Color.FromArgb(221, 213, 188), Dark: false,
        SidebarColor: Color.FromArgb(238, 232, 213), ListColor: Color.FromArgb(253, 246, 227), SortColor: Color.FromArgb(245, 238, 216));
    private static readonly Palette Everforest = new(
        Color.FromArgb(239, 235, 212), Color.FromArgb(244, 240, 217), Color.FromArgb(224, 220, 199),
        Color.FromArgb(92, 106, 114), Color.FromArgb(130, 145, 129), Color.FromArgb(53, 167, 124),
        Color.FromArgb(223, 229, 189), Color.FromArgb(208, 62, 58),
        Color.FromArgb(232, 229, 201), Color.FromArgb(223, 229, 189), Dark: false,
        SidebarColor: Color.FromArgb(230, 233, 200), ListColor: Color.FromArgb(253, 246, 227), SortColor: Color.FromArgb(244, 240, 217));
    private static readonly Palette Gruvbox = new(
        Color.FromArgb(235, 219, 178), Color.FromArgb(249, 245, 215), Color.FromArgb(213, 196, 161),
        Color.FromArgb(60, 56, 54), Color.FromArgb(124, 111, 100), Color.FromArgb(175, 58, 3),
        Color.FromArgb(230, 213, 168), Color.FromArgb(157, 0, 6),
        Color.FromArgb(227, 210, 166), Color.FromArgb(213, 196, 161), Dark: false,
        SidebarColor: Color.FromArgb(242, 229, 188), ListColor: Color.FromArgb(251, 241, 199), SortColor: Color.FromArgb(242, 229, 188));
    private static readonly Palette RosePine = new(
        Color.FromArgb(242, 233, 225), Color.FromArgb(250, 244, 237), Color.FromArgb(223, 218, 217),
        Color.FromArgb(87, 82, 121), Color.FromArgb(121, 117, 147), Color.FromArgb(180, 99, 122),
        Color.FromArgb(235, 224, 214), Color.FromArgb(180, 99, 122),
        Color.FromArgb(235, 224, 214), Color.FromArgb(223, 212, 203), Dark: false,
        SidebarColor: Color.FromArgb(242, 233, 225), ListColor: Color.FromArgb(255, 250, 243), SortColor: Color.FromArgb(250, 244, 237));
    private static readonly Palette Latte = new(
        Color.FromArgb(230, 233, 239), Color.FromArgb(246, 247, 250), Color.FromArgb(204, 208, 218),
        Color.FromArgb(76, 79, 105), Color.FromArgb(124, 127, 147), Color.FromArgb(136, 57, 239),
        Color.FromArgb(204, 208, 218), Color.FromArgb(210, 15, 57),
        Color.FromArgb(221, 225, 234), Color.FromArgb(204, 208, 218), Dark: false,
        SidebarColor: Color.FromArgb(220, 224, 232), ListColor: Color.FromArgb(239, 241, 245), SortColor: Color.FromArgb(233, 235, 241));
    private static readonly Palette EverforestDark = new(
        Color.FromArgb(39, 46, 51), Color.FromArgb(58, 70, 76), Color.FromArgb(71, 82, 88),
        Color.FromArgb(211, 198, 170), Color.FromArgb(157, 169, 160), Color.FromArgb(167, 192, 128),
        Color.FromArgb(66, 80, 71), Color.FromArgb(230, 126, 128),
        Color.FromArgb(61, 72, 77), Color.FromArgb(71, 82, 88), Dark: true,
        SidebarColor: Color.FromArgb(52, 63, 68), ListColor: Color.FromArgb(45, 53, 59), SortColor: Color.FromArgb(52, 63, 68));
    private static readonly Palette Nord = new(
        Color.FromArgb(46, 52, 64), Color.FromArgb(59, 66, 82), Color.FromArgb(67, 76, 94),
        Color.FromArgb(216, 222, 233), Color.FromArgb(154, 165, 184), Color.FromArgb(136, 192, 208),
        Color.FromArgb(67, 76, 94), Color.FromArgb(229, 147, 155),
        Color.FromArgb(59, 66, 82), Color.FromArgb(76, 86, 106), Dark: true,
        SidebarColor: Color.FromArgb(59, 66, 82), ListColor: Color.FromArgb(46, 52, 64), SortColor: Color.FromArgb(53, 60, 74));
    private static readonly Palette Mocha = new(
        Color.FromArgb(24, 24, 37), Color.FromArgb(49, 50, 68), Color.FromArgb(69, 71, 90),
        Color.FromArgb(205, 214, 244), Color.FromArgb(166, 173, 200), Color.FromArgb(203, 166, 247),
        Color.FromArgb(49, 50, 68), Color.FromArgb(243, 139, 168),
        Color.FromArgb(49, 50, 68), Color.FromArgb(69, 71, 90), Dark: true,
        SidebarColor: Color.FromArgb(30, 30, 46), ListColor: Color.FromArgb(30, 30, 46), SortColor: Color.FromArgb(36, 36, 58));
    private static readonly Dictionary<string, Palette> Palettes = new()
    {
        ["light"] = Light, ["dark"] = Dark, ["beige"] = Beige, ["green"] = Green, ["sky"] = Sky, ["pastel"] = Pastel, ["dim"] = Dim,
        ["solarized"] = Solarized, ["everforest"] = Everforest, ["gruvbox"] = Gruvbox, ["rosepine"] = RosePine,
        ["latte"] = Latte, ["everforest-dark"] = EverforestDark, ["nord"] = Nord, ["mocha"] = Mocha
    };
    private static Palette current = Light;
    private static Palette previous = Light;
    private static readonly List<Palette> CustomPalettes = [];
    private static readonly FlatRenderer Renderer = new();
    private readonly record struct GroupSwatch(Color Fill, Color Text, Color Pill, Color Hover, Color Pressed, Color Border);
    private static readonly Color[] LightGroupColors =
    [
        Color.FromArgb(95, 99, 104), Color.FromArgb(26, 115, 232), Color.FromArgb(197, 34, 31),
        Color.FromArgb(155, 101, 0), Color.FromArgb(19, 115, 51), Color.FromArgb(181, 38, 109),
        Color.FromArgb(132, 48, 206), Color.FromArgb(0, 111, 122), Color.FromArgb(185, 78, 0)
    ];
    private static readonly Color[] DarkGroupColors =
    [
        Color.FromArgb(154, 160, 166), Color.FromArgb(138, 180, 248), Color.FromArgb(242, 139, 130),
        Color.FromArgb(253, 214, 99), Color.FromArgb(129, 201, 149), Color.FromArgb(244, 139, 193),
        Color.FromArgb(197, 138, 249), Color.FromArgb(120, 217, 236), Color.FromArgb(252, 173, 112)
    ];
    private static GroupSwatch[] groupColors = BuildGroupColors(Light);
    private const int CornerRadius = 7;
    private const int PaintInset = 2;
    private static readonly Color FolderBack = Color.FromArgb(205, 145, 36);
    private static readonly Color FolderFront = Color.FromArgb(245, 192, 66);

    // Segoe Fluent Icons ships only with Windows 11; Windows 10 has the same glyphs in Segoe MDL2 Assets.
    private static readonly HashSet<string> Installed = InstalledFontNames();
    private static HashSet<string> InstalledFontNames()
    {
        using var collection = new System.Drawing.Text.InstalledFontCollection();
        var names = new HashSet<string>(StringComparer.OrdinalIgnoreCase);
        foreach (var family in collection.Families)
            using (family) names.Add(family.Name);
        return names;
    }
    public static readonly string IconFont = Installed.Contains("Segoe Fluent Icons") ? "Segoe Fluent Icons" : "Segoe MDL2 Assets";
    // Windows 11's UI typeface; Windows 10 keeps Segoe UI. Section titles use the semibold cut instead of bold.
    public static readonly string UiFace = Installed.Contains("Segoe UI Variable Text") ? "Segoe UI Variable Text" : "Segoe UI";
    public static readonly string TitleFace = Installed.Contains("Segoe UI Variable Text Semibold") ? "Segoe UI Variable Text Semibold"
        : Installed.Contains("Segoe UI Semibold") ? "Segoe UI Semibold" : UiFace;

    public static Color Canvas => current.Canvas;
    public static Color Surface => current.Surface;
    public static Color Border => current.Border;
    public static Color Text => current.Text;
    public static Color Muted => current.Muted;
    public static Color Accent => current.Accent;
    public static Color Selected => current.Selected;
    public static Color Hover => current.Hover;
    public static Color ErrorText => current.ErrorText;
    public static bool IsDark => current.Dark;
    // Font for the Shell file lists; null keeps Windows' own list font.
    public static (string Face, float Points)? ListFont { get; set; }
    internal static (string Face, float Points) SystemListFont()
    {
        using var font = SystemFonts.IconTitleFont!;
        return (font.Name, font.SizeInPoints);
    }

    internal static (string Face, float Points)? ListFontChoice(string? family, string size)
    {
        if (family is null && size == "normal") return null;
        var (face, points) = SystemListFont();
        return (family ?? face, points + (size switch { "small" => -0.75f, "large" => 1.5f, _ => 0f }));
    }

    public static Color Sidebar => current.SidebarColor ?? Canvas;
    public static Color ListBack => current.ListColor ?? Surface;
    public static Color SortColumn => current.SortColor ?? Canvas;
    // Strips tagged with this draw each run of adjacent buttons inside one quiet rounded group, so commands stay
    // easy to find without an outline around every single button.
    public static readonly object OutlineItems = new();
    // A ToolStripTextBox tagged with this is drawn as a rounded search field with a magnifier.
    public static readonly object SearchField = new();
    internal static readonly object GroupNameField = new();

    internal static Color GroupColor(TabGroupColor color) => groupColors[GroupColorIndex(color)].Fill;
    internal static Color GroupTextColor(TabGroupColor color) => groupColors[GroupColorIndex(color)].Text;
    internal static Color GroupPillColor(TabGroupColor color, bool hover = false, bool pressed = false)
    {
        var swatch = groupColors[GroupColorIndex(color)];
        return pressed ? swatch.Pressed : hover ? swatch.Hover : swatch.Pill;
    }
    internal static Color GroupBorderColor(TabGroupColor color) => groupColors[GroupColorIndex(color)].Border;
    internal static void PaintGroupPill(Graphics graphics, Rectangle bounds, TabGroupColor color,
        bool hover = false, bool pressed = false)
    {
        var smoothing = graphics.SmoothingMode;
        graphics.SmoothingMode = SmoothingMode.AntiAlias;
        using var path = Rounded(bounds, bounds.Height / 2);
        using var fill = new SolidBrush(GroupPillColor(color, hover, pressed));
        using var border = new Pen(GroupBorderColor(color));
        graphics.FillPath(fill, path);
        graphics.DrawPath(border, path);
        graphics.SmoothingMode = smoothing;
    }

    private static Color Mix(Color background, Color foreground, double amount) => Color.FromArgb(
        (int)Math.Round(background.R + (foreground.R - background.R) * amount),
        (int)Math.Round(background.G + (foreground.G - background.G) * amount),
        (int)Math.Round(background.B + (foreground.B - background.B) * amount));

    internal static void PaintGroupFolder(Graphics graphics, Rectangle bounds, TabGroupColor color)
    {
        var smoothing = graphics.SmoothingMode;
        graphics.SmoothingMode = SmoothingMode.AntiAlias;
        float x = bounds.X, y = bounds.Y, w = bounds.Width - 1, h = bounds.Height - 1;
        using var folder = new GraphicsPath();
        folder.AddLines([new PointF(x, y + h * .2f), new PointF(x + w * .36f, y + h * .2f),
            new PointF(x + w * .48f, y + h * .38f), new PointF(x + w, y + h * .38f),
            new PointF(x + w, y + h), new PointF(x, y + h)]);
        folder.CloseFigure();
        using var fill = new SolidBrush(GroupPillColor(color, hover: true));
        using var pen = new Pen(GroupColor(color), Math.Max(1, bounds.Width / 16f));
        graphics.FillPath(fill, folder);
        graphics.DrawPath(pen, folder);
        graphics.DrawLine(pen, x, y + h * .48f, x + w, y + h * .48f);
        graphics.SmoothingMode = smoothing;
    }

    private static int GroupColorIndex(TabGroupColor color) =>
        color is >= TabGroupColor.Grey and <= TabGroupColor.Orange ? (int)color : 0;

    private static GroupSwatch[] BuildGroupColors(Palette palette)
    {
        var seeds = palette.Dark ? DarkGroupColors : LightGroupColors;
        var result = new GroupSwatch[seeds.Length];
        for (int i = 0; i < seeds.Length; i++)
        {
            Color seed = seeds[i], fill = seed;
            if (!Readable(fill))
            {
                // Keep the nine hues recognizable, including on a user-selected strip background.
                // Quantized RGB is checked against every tab state, not just the empty strip.
                Color endpoint = palette.Dark ? Color.White : Color.Black;
                double failing = 0, passing = 1;
                fill = endpoint;
                for (int step = 0; step < 24; step++)
                {
                    double middle = (failing + passing) / 2;
                    var candidate = Color.FromArgb(
                        (int)Math.Round(seed.R + (endpoint.R - seed.R) * middle),
                        (int)Math.Round(seed.G + (endpoint.G - seed.G) * middle),
                        (int)Math.Round(seed.B + (endpoint.B - seed.B) * middle));
                    if (Readable(candidate)) { passing = middle; fill = candidate; }
                    else failing = middle;
                }
            }
            Color pill = Mix(palette.Canvas, seed, palette.Dark ? .23 : .14);
            Color hover = Mix(palette.Canvas, seed, palette.Dark ? .26 : .17);
            Color pressed = Mix(palette.Canvas, seed, palette.Dark ? .29 : .20);
            // Move toward a same-hue endpoint, never complementary black-on-vivid text.
            Color endpointText = Math.Min(PaletteGenerator.Contrast(Color.White, pill), PaletteGenerator.Contrast(Color.White, pressed))
                >= Math.Min(PaletteGenerator.Contrast(Color.Black, pill), PaletteGenerator.Contrast(Color.Black, pressed))
                ? Color.White : Color.Black;
            Color text = seed;
            for (int step = 0; step <= 100; step++)
            {
                text = Mix(seed, endpointText, step / 100d);
                if (PaletteGenerator.Contrast(text, pill) >= 4.5
                    && PaletteGenerator.Contrast(text, hover) >= 4.5
                    && PaletteGenerator.Contrast(text, pressed) >= 4.5) break;
            }
            Color border = Mix(palette.Canvas, fill, .5);
            for (int step = 50; step <= 100 && PaletteGenerator.Contrast(border, palette.Canvas) < 1.5; step++)
                border = Mix(palette.Canvas, fill, step / 100d);
            result[i] = new GroupSwatch(fill, text, pill, hover, pressed, border);
        }
        return result;

        bool Readable(Color color) => PaletteGenerator.Contrast(color, palette.Canvas) >= 3
            && PaletteGenerator.Contrast(color, palette.Surface) >= 3
            && PaletteGenerator.Contrast(color, palette.Hover) >= 3
            && PaletteGenerator.Contrast(color, palette.Selected) >= 3
            && PaletteGenerator.Contrast(color, palette.Pressed) >= 3;
    }

    public static void Set(string mode)
    {
        var next = Palettes.TryGetValue(mode?.Trim().ToLowerInvariant() ?? "", out var palette) ? palette
            : throw new ArgumentException("Unknown color theme.", nameof(mode));
        previous = current;
        current = next;
        groupColors = BuildGroupColors(next);
    }

    public static void SetCustom(Color accent, Color background)
    {
        var colors = PaletteGenerator.Generate(accent, background);
        var next = new Palette(colors.Canvas, colors.Surface, colors.Border, colors.Text, colors.Muted,
            colors.Accent, colors.Selected, colors.ErrorText, colors.Hover, colors.Pressed, colors.Dark);
        previous = current;
        current = next;
        groupColors = BuildGroupColors(next);
        if (!CustomPalettes.Contains(next)) CustomPalettes.Add(next);
    }

    // Recolor looks up the previous palette first so a switch maps every role correctly. Once the whole
    // window has been recolored that lookup must stop: two palettes can share an RGB value for different
    // roles, and a later Apply (a layout or font change) would otherwise map the shared color to the old role.
    public static void EndTransition() => previous = current;

    // Does not create handles, activate a control, or change any system theme setting.
    public static void Apply(Control root)
    {
        ArgumentNullException.ThrowIfNull(root);
        if (root.IsDisposed) return;
        ApplyControl(root);
        if (root.IsHandleCreated) ApplyNative(root.Handle);
    }

    private static void ApplyControl(Control control)
    {
        control.BackColor = Recolor(control.BackColor, false,
            control is Form or ToolStrip ? Canvas : Surface);
        control.ForeColor = Recolor(control.ForeColor, true, Text);
        control.HandleCreated -= HandleCreated;
        control.HandleCreated += HandleCreated;
        control.ControlAdded -= ControlAdded;
        control.ControlAdded += ControlAdded;
        if (control is Button button)
        {
            button.UseVisualStyleBackColor = false;
            button.FlatAppearance.MouseOverBackColor = current.Hover;
            button.FlatAppearance.MouseDownBackColor = current.Pressed;
        }
        if (control is ToolStrip strip) ApplyStrip(strip);
        if (control.ContextMenuStrip is { } menu)
        {
            ApplyStrip(menu);
            menu.Opening -= MenuOpening;
            menu.Opening += MenuOpening;
        }
        // A strip's child controls are the ones its items host; ApplyStrip has already recolored them once.
        if (control is not ToolStrip)
            foreach (Control child in control.Controls) ApplyControl(child);
        control.Invalidate();
    }

    private static void HandleCreated(object? sender, EventArgs e)
    {
        if (sender is Control { IsHandleCreated: true, IsDisposed: false } control)
            ApplyNative(control.Handle);
    }

    private static void ControlAdded(object? sender, ControlEventArgs e)
    {
        if (e.Control is { } child) Apply(child);
    }

    private static void MenuOpening(object? sender, System.ComponentModel.CancelEventArgs e)
    {
        if (sender is ToolStrip menu) ApplyStrip(menu);
    }

    private static void ApplyStrip(ToolStrip strip)
    {
        strip.Renderer = Renderer;
        strip.BackColor = strip is ToolStripDropDown || strip.AccessibleName?.EndsWith(" commands") == true
            || strip.AccessibleName?.EndsWith(" breadcrumb") == true ? Surface : Canvas;
        strip.ForeColor = Text;
        if (strip is ToolStripDropDown popup)
        {
            popup.DropShadowEnabled = true;
            popup.Opened -= RoundMenu;
            popup.Opened += RoundMenu;
        }
        foreach (ToolStripItem item in strip.Items)
        {
            if (item is ToolStripSeparator && ReferenceEquals(strip.Tag, OutlineItems)) item.Margin = new Padding(3, 0, 3, 0);
            if (item is ToolStripControlHost host)
            {
                // The hosted control shares the item's colors. Recolor them once, from the control's own
                // colors: recoloring the strip's already-current color again could read it as another role
                // of the previous palette when the two palettes share that RGB value.
                ApplyControl(host.Control);
                host.BackColor = strip.BackColor;
            }
            else
            {
                item.BackColor = strip.BackColor;
                item.ForeColor = Recolor(item.ForeColor, true, Text);
            }
            if (item is ToolStripDropDownItem { HasDropDownItems: true } dropDown)
                ApplyStrip(dropDown.DropDown);
            item.Invalidate();
        }
        strip.Invalidate();
    }
    private static void RoundMenu(object? sender, EventArgs e)
    {
        if (sender is ToolStripDropDown { IsHandleCreated: true } popup) RoundPopup(popup);
    }

    internal static void RoundPopup(Control popup)
    {
        // DWM owns the shadow and corner clipping on Windows 11; older systems keep native shadows.
        if (OperatingSystem.IsWindowsVersionAtLeast(10, 0, 22000))
        {
            int round = 2;
            Native.DwmSetWindowAttribute(popup.Handle, 33, ref round, sizeof(int));
            int border = ColorRef(Border);
            Native.DwmSetWindowAttribute(popup.Handle, 34, ref border, sizeof(int));
        }
    }


    private static Color Recolor(Color value, bool foreground, Color fallback)
    {
        if (Match(previous) is { } old) return old;
        if (Match(current) is { } active) return active;
        foreach (Palette palette in Palettes.Values)
            if (Match(palette) is { } preset) return preset;
        foreach (Palette palette in CustomPalettes)
            if (Match(palette) is { } custom) return custom;
        return value.IsSystemColor || value.IsEmpty ? fallback : value;

        Color? Match(Palette palette)
        {
            int argb = value.ToArgb();
            if (foreground)
            {
                if (argb == palette.Muted.ToArgb()) return Muted;
                if (argb == palette.ErrorText.ToArgb()) return ErrorText;
                if (argb == palette.Accent.ToArgb()) return Accent;
                if (argb == palette.Text.ToArgb()) return Text;
            }
            else
            {
                if (argb == palette.Canvas.ToArgb()) return Canvas;
                if (argb == palette.Surface.ToArgb()) return Surface;
                if (argb == palette.Border.ToArgb()) return Border;
                if (argb == palette.Accent.ToArgb()) return Accent;
                if (argb == palette.Selected.ToArgb()) return Selected;
                if (argb == palette.Hover.ToArgb()) return Hover;
                if (argb == palette.Pressed.ToArgb()) return current.Pressed;
                if (argb == (palette.SidebarColor ?? palette.Canvas).ToArgb()) return Sidebar;
                if (argb == (palette.ListColor ?? palette.Surface).ToArgb()) return ListBack;
                if (argb == (palette.SortColor ?? palette.Canvas).ToArgb()) return SortColumn;
            }
            return null;
        }
    }

    // Only this process's supplied HWND and its children are touched. ExplorerBrowser
    // can use DirectUI rather than SysListView32: its private painting, scrollbars and
    // Shell-owned popup menus are OS-dependent and need native capture verification.
    // DarkMode_Explorer/ItemsView are best-effort window theme classes, not a promise
    // that the OS implements dark painting for every hosted Shell extension.
    public static void ApplyNative(nint root)
    {
        if (!OwnsWindow(root)) return;
        ApplyWindow(root);
        Native.EnumChildWindows(root, (window, _) =>
        {
            if (Native.IsChild(root, window) && OwnsWindow(window)) ApplyWindow(window);
            return true;
        }, 0);
        Native.RedrawWindow(root, 0, 0, 0x0001 | 0x0004 | 0x0080 | 0x0400);
    }

    private static bool OwnsWindow(nint window) =>
        window != 0 && Native.GetWindowThreadProcessId(window, out uint process) != 0
        && process == (uint)Environment.ProcessId;

    private static void ApplyWindow(nint window)
    {
        var name = new StringBuilder(256);
        Native.GetClassName(window, name, name.Capacity);
        string className = name.ToString();
        string theme = IsDark ? "DarkMode_Explorer" : "Explorer";
        // Shell folder lists and their headers use the ItemsView class, whose dark variant also
        // darkens the sorted-column highlight; DarkMode_Explorer leaves that column white.
        if (className.Equals("SysHeader32", StringComparison.OrdinalIgnoreCase) ||
            className.Equals("SysListView32", StringComparison.OrdinalIgnoreCase))
            theme = IsDark ? "DarkMode_ItemsView" : "ItemsView";
        Native.SetWindowTheme(window, theme, null);
        if (className.Equals("SysListView32", StringComparison.OrdinalIgnoreCase))
        {
            Native.SendMessage(window, 0x1001, 0, ColorRef(ListBack)); // LVM_SETBKCOLOR
            Native.SendMessage(window, 0x1024, 0, ColorRef(Text)); // LVM_SETTEXTCOLOR
            Native.SendMessage(window, 0x1026, 0, ColorRef(ListBack)); // LVM_SETTEXTBKCOLOR
        }
        else if (className.Equals("SysTreeView32", StringComparison.OrdinalIgnoreCase))
        {
            Native.SendMessage(window, 0x111D, 0, ColorRef(Sidebar)); // TVM_SETBKCOLOR: the folder tree sits in the sidebar
            Native.SendMessage(window, 0x111E, 0, ColorRef(Text)); // TVM_SETTEXTCOLOR
        }
        if (Native.GetAncestor(window, 2) != window) return; // GA_ROOT, never an ancestor.
        if (OperatingSystem.IsWindowsVersionAtLeast(10, 0, 22000))
        {
            int dark = IsDark ? 1 : 0;
            Native.DwmSetWindowAttribute(window, 20, ref dark, sizeof(int));
            int caption = ColorRef(Canvas), text = ColorRef(Text), border = ColorRef(Border);
            Native.DwmSetWindowAttribute(window, 35, ref caption, sizeof(int));
            Native.DwmSetWindowAttribute(window, 36, ref text, sizeof(int));
            Native.DwmSetWindowAttribute(window, 34, ref border, sizeof(int));
        }
    }

    private static Color Blend(Color a, Color b) => Color.FromArgb((a.R + b.R) / 2, (a.G + b.G) / 2, (a.B + b.B) / 2);
    private static int ColorRef(Color color) => color.R | color.G << 8 | color.B << 16;
    private static int Scale(int value, int dpi) => Math.Max(1, (int)Math.Round(value * dpi / 96d));

    // A drop-down list box keeps its system frame and arrow, which stay white in dark themes. This paints the
    // app's own rounded field and chevron over them after every system paint; the owner-drawn text stays.
    internal static void ThemeComboBox(ComboBox box)
    {
        box.DrawMode = DrawMode.OwnerDrawFixed;
        box.DrawItem += (_, e) =>
        {
            if (e.Index < 0) return;
            bool highlighted = e.State.HasFlag(DrawItemState.Selected) && !e.State.HasFlag(DrawItemState.ComboBoxEdit);
            using var back = new SolidBrush(highlighted ? Selected : Surface);
            e.Graphics.FillRectangle(back, e.Bounds);
            TextRenderer.DrawText(e.Graphics, box.Items[e.Index]?.ToString(), e.Font ?? box.Font, e.Bounds, Text,
                TextFormatFlags.Left | TextFormatFlags.VerticalCenter | TextFormatFlags.NoPrefix | TextFormatFlags.EndEllipsis);
        };
        var frame = new ComboFrame(box);
        if (box.IsHandleCreated) frame.AssignHandle(box.Handle);
        box.HandleCreated += (_, _) => frame.AssignHandle(box.Handle);
        box.HandleDestroyed += (_, _) => frame.ReleaseHandle();
    }

    private sealed class ComboFrame(ComboBox box) : NativeWindow
    {
        protected override void WndProc(ref Message m)
        {
            base.WndProc(ref m);
            if (box.IsDisposed || !box.IsHandleCreated) return;
            if (m.Msg is 0x000F or 0x0007 or 0x0008 or 0x02A3) // paint, focus changes, mouse leave
            {
                using var g = Graphics.FromHwnd(box.Handle);
                Paint(g);
            }
            else if (m.Msg is 0x0317 or 0x0318 && m.WParam != 0) // WM_PRINT / WM_PRINTCLIENT, e.g. DrawToBitmap
            {
                using var g = Graphics.FromHdc(m.WParam);
                Paint(g);
            }
        }

        private void Paint(Graphics g)
        {
            int dpi = box.DeviceDpi;
            var client = box.ClientRectangle;
            int arrow = Scale(20, dpi), edge = Scale(2, dpi);
            using (var surface = new SolidBrush(Surface))
            {
                g.FillRectangle(surface, client.Left, client.Top, client.Width, edge);
                g.FillRectangle(surface, client.Left, client.Bottom - edge, client.Width, edge);
                g.FillRectangle(surface, client.Left, client.Top, edge, client.Height);
                g.FillRectangle(surface, client.Right - arrow - edge, client.Top, arrow + edge, client.Height);
            }
            using (var parent = new SolidBrush(box.Parent?.BackColor ?? Canvas))
            using (var outside = new Region(client))
            using (var path = Rounded(new Rectangle(0, 0, client.Width - 1, client.Height - 1), Scale(CornerRadius - 2, dpi)))
            {
                outside.Exclude(path);
                g.FillRegion(parent, outside);
                g.SmoothingMode = SmoothingMode.AntiAlias;
                using var pen = new Pen(box.Focused ? Accent : Blend(Border, Muted));
                g.DrawPath(pen, path);
            }
            using var glyph = new Font(IconFont, 8);
            TextRenderer.DrawText(g, "\uE70D", glyph, new Rectangle(client.Right - arrow - edge, client.Top, arrow, client.Height), Muted,
                TextFormatFlags.HorizontalCenter | TextFormatFlags.VerticalCenter | TextFormatFlags.NoPadding);
        }
    }

    // A pane is a rounded card resting on the window canvas: a soft shadow below gives it depth instead of a
    // hard frame, and the active pane's edge takes the accent color so it is clear where you are.
    internal static void PaintCard(Graphics g, Rectangle card, bool active, int dpi, int chromeBottom)
    {
        var smoothing = g.SmoothingMode;
        g.SmoothingMode = SmoothingMode.AntiAlias;
        int radius = Scale(CornerRadius + 1, dpi);
        int[] alphas = IsDark ? [46, 28, 14] : [20, 12, 6];
        for (int i = 0; i < alphas.Length; i++)
        {
            // Each layer drops a little lower, so the shadow shows only beneath the card, as from overhead light.
            var layer = new Rectangle(card.Left, card.Top + 1 + i, card.Width, card.Height);
            using var shadowPath = Rounded(layer, radius);
            using var shadow = new Pen(Color.FromArgb(alphas[i], 0, 0, 0));
            g.DrawPath(shadow, shadowPath);
        }
        using var path = Rounded(card, radius);
        // The top of the card behind the tab row is the chrome color; the rest is the content surface.
        using (var fill = new SolidBrush(Surface)) g.FillPath(fill, path);
        var clip = g.Clip;
        g.SetClip(Rectangle.FromLTRB(card.Left, card.Top, card.Right + 1, chromeBottom));
        using (var chrome = new SolidBrush(Canvas)) g.FillPath(chrome, path);
        g.Clip = clip;
        using var pen = new Pen(active ? Accent : Border, active ? Math.Max(1f, dpi / 96f) : 1f);
        g.DrawPath(pen, path);
        g.SmoothingMode = smoothing;
    }

    // The card's content is clipped to the same rounded shape, inset inside its edge.
    internal static Region CardRegion(Size size, int dpi)
    {
        using var path = Rounded(new Rectangle(0, 0, size.Width, size.Height), Scale(CornerRadius, dpi));
        return new Region(path);
    }

    // Placeholder text in the theme's secondary color; the system cue banner stays faint grey in dark themes.
    internal static void ThemeCue(TextBox box, Func<string> cue)
    {
        var overlay = new CueOverlay(box, cue);
        if (box.IsHandleCreated) overlay.AssignHandle(box.Handle);
        box.HandleCreated += (_, _) => overlay.AssignHandle(box.Handle);
        box.HandleDestroyed += (_, _) => overlay.ReleaseHandle();
        box.TextChanged += (_, _) => box.Invalidate();
        box.GotFocus += (_, _) => box.Invalidate();
        box.LostFocus += (_, _) => box.Invalidate();
    }

    private sealed class CueOverlay(TextBox box, Func<string> cue) : NativeWindow
    {
        protected override void WndProc(ref Message m)
        {
            base.WndProc(ref m);
            // Only paint messages are inspected: reading the text length itself sends a window message.
            if (m.Msg is not (0x000F or 0x0317 or 0x0318) || box.IsDisposed || box.Focused || box.TextLength > 0) return;
            if (m.Msg == 0x000F)
            {
                using var g = Graphics.FromHwnd(box.Handle);
                Draw(g);
            }
            else if (m.Msg is 0x0317 or 0x0318 && m.WParam != 0)
            {
                using var g = Graphics.FromHdc(m.WParam);
                Draw(g);
            }
        }

        private void Draw(Graphics g) => TextRenderer.DrawText(g, cue(), box.Font, box.ClientRectangle, Muted,
            TextFormatFlags.TextBoxControl | TextFormatFlags.VerticalCenter | TextFormatFlags.EndEllipsis | TextFormatFlags.NoPrefix);
    }

    // Draws a rounded input field (address or search box) on its parent; the text box itself has no border.
    internal static void PaintField(Graphics g, Rectangle bounds, bool focused, int dpi)
    {
        var smoothing = g.SmoothingMode;
        g.SmoothingMode = SmoothingMode.AntiAlias;
        using var path = Rounded(bounds, Scale(CornerRadius, dpi));
        using var fill = new SolidBrush(Surface);
        using var pen = new Pen(focused ? Accent : Blend(Border, Muted));
        g.FillPath(fill, path);
        g.DrawPath(pen, path);
        g.SmoothingMode = smoothing;
    }

    internal static void PaintClose(Graphics g, Rectangle bounds, Color color, int dpi)
    {
        float scale = dpi / 96f;
        using var pen = new Pen(color, 1.2f * scale);
        float x = bounds.Left + bounds.Width / 2f;
        int y = bounds.Top + bounds.Height / 2;
        float radius = 3.5f * scale;
        var smoothing = g.SmoothingMode;
        g.SmoothingMode = SmoothingMode.AntiAlias;
        g.DrawLine(pen, x - radius, y - radius, x + radius, y + radius);
        g.DrawLine(pen, x + radius, y - radius, x - radius, y + radius);
        g.SmoothingMode = smoothing;
    }

    // The rounded field drawn around a search box, with room for the magnifier on its left.
    internal static Rectangle SearchFieldBounds(ToolStripItem item)
    {
        int dpi = item.Owner?.DeviceDpi ?? 96;
        var b = item.Bounds;
        return new Rectangle(b.Left - Scale(28, dpi), b.Top - Scale(4, dpi), b.Width + Scale(34, dpi), b.Height + Scale(7, dpi));
    }

    // Fills a rounded selection wash, for owner-drawn lists.
    internal static void FillRounded(Graphics g, Rectangle bounds, Color color, int dpi)
    {
        var smoothing = g.SmoothingMode;
        g.SmoothingMode = SmoothingMode.AntiAlias;
        using var path = Rounded(bounds, Scale(CornerRadius - 2, dpi));
        using var brush = new SolidBrush(color);
        g.FillPath(brush, path);
        g.SmoothingMode = smoothing;
    }

    // Outlines an item that will receive a drop, just inside its bounds.
    internal static void OutlineDropTarget(Graphics g, Rectangle bounds, int dpi)
    {
        int width = Scale(2, dpi), inset = Scale(PaintInset, dpi) + width / 2;
        var smoothing = g.SmoothingMode;
        g.SmoothingMode = SmoothingMode.AntiAlias;
        using var path = Rounded(Rectangle.Inflate(bounds, -inset, -inset), Scale(CornerRadius - 2, dpi));
        using var pen = new Pen(Accent, width);
        g.DrawPath(pen, path);
        g.SmoothingMode = smoothing;
    }

    private static GraphicsPath Rounded(Rectangle bounds, int radius)
    {
        var path = new GraphicsPath();
        int diameter = Math.Min(radius * 2, Math.Min(bounds.Width, bounds.Height));
        if (diameter <= 0) return path;
        path.AddArc(bounds.Left, bounds.Top, diameter, diameter, 180, 90);
        path.AddArc(bounds.Right - diameter, bounds.Top, diameter, diameter, 270, 90);
        path.AddArc(bounds.Right - diameter, bounds.Bottom - diameter, diameter, diameter, 0, 90);
        path.AddArc(bounds.Left, bounds.Bottom - diameter, diameter, diameter, 90, 90);
        path.CloseFigure();
        return path;
    }

    // Quiet buttons show no outline until they are hovered or focused, like toolbar and sidebar controls.
    public static Button Button(string text, string accessibleName, Action action, int width = 34, bool quiet = false)
    {
        var button = new RoundedButton
        {
            Quiet = quiet,
            Text = text, AccessibleName = accessibleName, Width = width, Height = 30,
            Dock = DockStyle.Fill, FlatStyle = FlatStyle.Flat,
            Margin = new Padding(2), BackColor = Surface, ForeColor = Text,
            UseVisualStyleBackColor = false, TabStop = true
        };
        button.FlatAppearance.BorderSize = 0;
        button.FlatAppearance.MouseOverBackColor = Selected;
        button.Click += (_, _) => action();
        return button;
    }

    public static ToolStrip Strip(bool outlineItems = false, ToolStrip? strip = null)
    {
        strip ??= new ToolStrip();
        strip.Tag = outlineItems ? OutlineItems : null;
        strip.GripStyle = ToolStripGripStyle.Hidden;
        strip.BackColor = Canvas;
        strip.ForeColor = Text;
        strip.Renderer = Renderer;
        strip.Padding = new Padding(6, 3, 6, 3);
        strip.AutoSize = true;
        strip.Stretch = true;
        strip.CanOverflow = true;
        return strip;
    }

    // A stable visual cue across tabs, the sidebar and search. The alias remains
    // the identifier: a palette can repeat, and its order must not depend on login.
    internal sealed class ServerIcons : IDisposable
    {
        private static readonly Color[] colors = [Color.FromArgb(34, 105, 200), Color.FromArgb(29, 128, 157),
            Color.FromArgb(27, 133, 99), Color.FromArgb(131, 89, 190), Color.FromArgb(169, 91, 42), Color.FromArgb(175, 65, 119)];
        private readonly Bitmap?[] images = new Bitmap?[colors.Length];

        internal Bitmap this[string alias]
        {
            get
            {
                uint hash = 0;
                foreach (char c in alias) hash = unchecked(hash * 31 + char.ToUpperInvariant(c));
                int slot = (int)(hash % (uint)colors.Length);
                return images[slot] ??= ServerIcon(colors[slot]);
            }
        }

        public void Dispose()
        {
            foreach (var image in images) image?.Dispose();
        }
    }

    private static Bitmap ServerIcon(Color color)
    {
        var image = new Bitmap(20, 20);
        using var g = Graphics.FromImage(image);
        g.SmoothingMode = SmoothingMode.AntiAlias;
        using var fill = new SolidBrush(color);
        foreach (int y in new[] { 3, 11 })
        {
            using var shape = Rounded(new Rectangle(1, y, 18, 6), 2);
            g.FillPath(fill, shape);
            g.FillEllipse(Brushes.White, 4, y + 2, 2, 2);
            g.DrawLine(Pens.White, 11, y + 3, 16, y + 3);
        }
        return image;
    }

    public static Image FolderIcon()
    {
        var image = new Bitmap(20, 20);
        using var g = Graphics.FromImage(image);
        g.SmoothingMode = SmoothingMode.AntiAlias;
        using var back = new SolidBrush(FolderBack);
        using var front = new SolidBrush(FolderFront);
        g.FillRectangle(back, 2, 4, 8, 5);
        g.FillRectangle(back, 2, 7, 16, 10);
        g.FillRectangle(front, 2, 8, 16, 9);
        return image;
    }

    private sealed class RoundedButton : Button
    {
        private bool hovered;
        private bool pressed;
        [System.ComponentModel.DesignerSerializationVisibility(System.ComponentModel.DesignerSerializationVisibility.Hidden)]
        public bool Quiet { get; init; }

        public RoundedButton()
        {
            SetStyle(ControlStyles.UserPaint | ControlStyles.AllPaintingInWmPaint
                | ControlStyles.OptimizedDoubleBuffer | ControlStyles.ResizeRedraw, true);
        }

        public override Size GetPreferredSize(Size proposedSize)
        {
            Size preferred = base.GetPreferredSize(proposedSize);
            Size text = TextRenderer.MeasureText(Text, Font, Size.Empty, TextFormatFlags.SingleLine);
            int inset = Theme.Scale(PaintInset, DeviceDpi) * 2;
            return new Size(Math.Max(preferred.Width, text.Width + Padding.Horizontal + inset),
                Math.Max(preferred.Height, text.Height + Padding.Vertical + inset));
        }

        protected override void OnMouseEnter(EventArgs e)
        { base.OnMouseEnter(e); hovered = true; Invalidate(); }
        protected override void OnMouseLeave(EventArgs e)
        { base.OnMouseLeave(e); hovered = false; Invalidate(); }
        protected override void OnMouseDown(MouseEventArgs e)
        { base.OnMouseDown(e); if (e.Button == MouseButtons.Left) pressed = true; Invalidate(); }
        protected override void OnMouseUp(MouseEventArgs e)
        { base.OnMouseUp(e); pressed = false; Invalidate(); }
        protected override void OnMouseCaptureChanged(EventArgs e)
        { base.OnMouseCaptureChanged(e); if (!Capture) pressed = false; Invalidate(); }
        protected override void OnKeyDown(KeyEventArgs e)
        { base.OnKeyDown(e); if (e.KeyCode == Keys.Space) pressed = true; Invalidate(); }
        protected override void OnKeyUp(KeyEventArgs e)
        { base.OnKeyUp(e); if (e.KeyCode == Keys.Space) pressed = false; Invalidate(); }
        protected override void OnGotFocus(EventArgs e)
        { base.OnGotFocus(e); Invalidate(); }
        protected override void OnLostFocus(EventArgs e)
        { base.OnLostFocus(e); pressed = false; Invalidate(); }
        protected override void OnEnabledChanged(EventArgs e)
        { base.OnEnabledChanged(e); pressed = false; Invalidate(); }

        // ButtonBase is an opaque control, so WinForms skips OnPaintBackground; OnPaint fills the
        // corners outside the rounded shape itself, using the nearest opaque ancestor's color.
        private Color CornerColor()
        {
            for (Control? parent = Parent; parent is not null; parent = parent.Parent)
                if (parent.BackColor.A == 255) return parent.BackColor;
            return Canvas;
        }

        protected override void OnPaint(PaintEventArgs e)
        {
            if (ClientSize.Width < 2 || ClientSize.Height < 2) return;
            e.Graphics.Clear(CornerColor());
            int inset = Theme.Scale(PaintInset, DeviceDpi);
            var bounds = new Rectangle(0, 0, ClientSize.Width - 1, ClientSize.Height - 1);
            using var shape = Rounded(bounds, Theme.Scale(CornerRadius, DeviceDpi));
            Color fill = !Enabled ? BackColor : pressed && (hovered || Focused)
                ? current.Pressed : hovered ? current.Hover : BackColor;
            var smoothing = e.Graphics.SmoothingMode;
            e.Graphics.SmoothingMode = SmoothingMode.AntiAlias;
            using (var brush = new SolidBrush(fill)) e.Graphics.FillPath(brush, shape);
            if (!Quiet || hovered || Focused)
                using (var pen = new Pen(Enabled && (Focused || IsDefault) ? Accent : Border))
                    e.Graphics.DrawPath(pen, shape);
            if (Focused && ShowFocusCues)
            {
                var focus = Rectangle.Inflate(bounds, -inset, -inset);
                using var focusShape = Rounded(focus, Theme.Scale(CornerRadius - PaintInset, DeviceDpi));
                using var focusPen = new Pen(Accent) { DashStyle = DashStyle.Dot };
                e.Graphics.DrawPath(focusPen, focusShape);
            }
            e.Graphics.SmoothingMode = smoothing;
            // Retain Button's preferred-size contract, padding, mnemonics and RTL.
            // No Region is assigned: the full rectangular hit target stays intact.
            var content = new Rectangle(Padding.Left + inset, Padding.Top + inset,
                Math.Max(0, Width - Padding.Horizontal - inset * 2),
                Math.Max(0, Height - Padding.Vertical - inset * 2));
            if (Image is { } image)
            {
                var imageBounds = new Rectangle(content.Left + (content.Width - image.Width) / 2,
                    content.Top + (content.Height - image.Height) / 2, image.Width, image.Height);
                if (TextImageRelation == TextImageRelation.ImageBeforeText && ImageAlign == ContentAlignment.MiddleLeft)
                {
                    int size = Theme.Scale(18, DeviceDpi);
                    imageBounds = new Rectangle(content.X, content.Y + (content.Height - size) / 2, size, size);
                    int offset = size + Theme.Scale(9, DeviceDpi);
                    content.X += offset;
                    content.Width = Math.Max(0, content.Width - offset);
                }
                if (Enabled) e.Graphics.DrawImage(image, imageBounds);
                else ControlPaint.DrawImageDisabled(e.Graphics, image, imageBounds.X, imageBounds.Y, fill);
            }
            var flags = TextFormatFlags.SingleLine | TextFormatFlags.PreserveGraphicsClipping;
            flags |= TextAlign switch
            {
                ContentAlignment.TopLeft or ContentAlignment.MiddleLeft or ContentAlignment.BottomLeft => TextFormatFlags.Left,
                ContentAlignment.TopRight or ContentAlignment.MiddleRight or ContentAlignment.BottomRight => TextFormatFlags.Right,
                _ => TextFormatFlags.HorizontalCenter
            };
            flags |= TextAlign switch
            {
                ContentAlignment.TopLeft or ContentAlignment.TopCenter or ContentAlignment.TopRight => TextFormatFlags.Top,
                ContentAlignment.BottomLeft or ContentAlignment.BottomCenter or ContentAlignment.BottomRight => TextFormatFlags.Bottom,
                _ => TextFormatFlags.VerticalCenter
            };
            if (!UseMnemonic) flags |= TextFormatFlags.NoPrefix;
            else if (!ShowKeyboardCues) flags |= TextFormatFlags.HidePrefix;
            if (AutoEllipsis) flags |= TextFormatFlags.EndEllipsis;
            if (RightToLeft == RightToLeft.Yes) flags |= TextFormatFlags.RightToLeft;
            TextRenderer.DrawText(e.Graphics, Text, Font, content, Enabled ? ForeColor : Muted, flags);
        }
    }

    private sealed class FlatRenderer : ToolStripProfessionalRenderer
    {
        public FlatRenderer() : base(new Colors()) { RoundedEdges = false; }
        protected override void OnRenderToolStripBorder(ToolStripRenderEventArgs e) { }

        protected override void OnRenderToolStripBackground(ToolStripRenderEventArgs e)
        {
            base.OnRenderToolStripBackground(e);
            var strip = e.ToolStrip;
            if (strip is ToolStripDropDown)
            {
                foreach (ToolStripItem item in strip.Items)
                {
                    if (!ReferenceEquals(item.Tag, GroupNameField)) continue;
                    var field = Rectangle.Inflate(item.Bounds, Scale(7, strip.DeviceDpi), Scale(5, strip.DeviceDpi));
                    using var shape = Rounded(field, field.Height / 2);
                    using var fill = new SolidBrush(Hover);
                    e.Graphics.FillPath(fill, shape);
                }
                return;
            }
            int dpi = strip.DeviceDpi;
            var smoothing = e.Graphics.SmoothingMode;
            e.Graphics.SmoothingMode = SmoothingMode.AntiAlias;
            if (ReferenceEquals(strip.Tag, OutlineItems))
                foreach (var group in Groups(strip))
                {
                    using var path = Rounded(group, Scale(CornerRadius, dpi));
                    using var fill = new SolidBrush(Surface);
                    using var pen = new Pen(Border);
                    e.Graphics.FillPath(fill, path);
                    e.Graphics.DrawPath(pen, path);
                }
            foreach (ToolStripItem item in strip.Items)
            {
                if (!item.Available || !ReferenceEquals(item.Tag, SearchField)) continue;
                var field = SearchFieldBounds(item);
                using var path = Rounded(field, Scale(CornerRadius, dpi));
                using var fill = new SolidBrush(Surface);
                bool focused = item is ToolStripControlHost { Control.Focused: true };
                using var pen = new Pen(focused ? Accent : Blend(Border, Muted));
                e.Graphics.FillPath(fill, path);
                e.Graphics.DrawPath(pen, path);
                using var glyph = new Font(IconFont, 9);
                var icon = new Rectangle(field.Left + Scale(6, dpi), field.Top, Scale(18, dpi), field.Height);
                TextRenderer.DrawText(e.Graphics, "\uE721", glyph, icon, Muted,
                    TextFormatFlags.HorizontalCenter | TextFormatFlags.VerticalCenter | TextFormatFlags.NoPadding);
            }
            e.Graphics.SmoothingMode = smoothing;
        }

        // Runs of adjacent buttons; separators, labels, boxes and gaps end a run.
        private static IEnumerable<Rectangle> Groups(ToolStrip strip)
        {
            int gap = Scale(4, strip.DeviceDpi);
            Rectangle? group = null;
            foreach (var item in strip.Items.Cast<ToolStripItem>()
                .Where(item => item.Available && item.Placement == ToolStripItemPlacement.Main).OrderBy(item => item.Bounds.Left))
            {
                bool button = item is ToolStripButton or ToolStripDropDownButton or ToolStripSplitButton
                    && item is not FolderTabButton and not TabGroupChip;
                if (button && group is { } open && item.Bounds.Left - open.Right <= gap)
                {
                    group = Rectangle.Union(open, item.Bounds);
                    continue;
                }
                if (group is { } done) yield return Shrink(done);
                group = button ? item.Bounds : null;
            }
            if (group is { } last) yield return Shrink(last);
            Rectangle Shrink(Rectangle r) => new(r.Left, r.Top + 1, r.Width - 1, r.Height - 3);
        }
        protected override void OnRenderButtonBackground(ToolStripItemRenderEventArgs e) => PaintItem(e);
        protected override void OnRenderDropDownButtonBackground(ToolStripItemRenderEventArgs e) => PaintItem(e);
        protected override void OnRenderSplitButtonBackground(ToolStripItemRenderEventArgs e)
        {
            PaintItem(e);
            var split = (ToolStripSplitButton)e.Item;
            var arrow = split.DropDownButtonBounds;
            using var divider = new Pen(Border);
            e.Graphics.DrawLine(divider, arrow.Left, 5, arrow.Left, arrow.Bottom - 6);
            DrawArrow(new ToolStripArrowRenderEventArgs(e.Graphics, split, arrow, Text, ArrowDirection.Down));
        }
        protected override void OnRenderMenuItemBackground(ToolStripItemRenderEventArgs e) => PaintItem(e);

        private static void PaintItem(ToolStripItemRenderEventArgs e)
        {
            // Group chips paint their own pill; no default button wash or border belongs behind it.
            if (e.Item is TabGroupChip) return;
            bool isChecked = e.Item is ToolStripButton { Checked: true } or ToolStripMenuItem { Checked: true };
            bool active = e.Item.Enabled && (e.Item.Selected || e.Item.Pressed);
            int dpi = e.ToolStrip?.DeviceDpi ?? 96;
            var smoothing = e.Graphics.SmoothingMode;
            e.Graphics.SmoothingMode = SmoothingMode.AntiAlias;
            if (e.Item is FolderTabButton tab) PaintTab(e.Graphics, tab, active, dpi);
            else if (isChecked || active)
            {
                // A soft wash marks hover, press and the checked state; only hover adds a faint edge.
                var bounds = new Rectangle(2, 2, e.Item.Width - 5, e.Item.Height - 5);
                if (bounds.Width > 0 && bounds.Height > 0)
                {
                    using var path = Rounded(bounds, Scale(CornerRadius - 2, dpi));
                    using var brush = new SolidBrush(!e.Item.Enabled ? Surface
                        : e.Item.Pressed ? current.Pressed : isChecked ? Selected : current.Hover);
                    e.Graphics.FillPath(brush, path);
                    if (active && !e.Item.Pressed)
                    {
                        using var pen = new Pen(Border);
                        e.Graphics.DrawPath(pen, path);
                    }
                }
            }
            e.Graphics.SmoothingMode = smoothing;
        }

        // The viewed tab is a raised piece of the content surface; other tabs are plain text with a thin divider.
        private static void PaintTab(Graphics g, FolderTabButton tab, bool active, int dpi)
        {
            int radius = Scale(CornerRadius, dpi);
            if (tab.Checked)
            {
                var body = new Rectangle(0, 0, tab.Width - 1, tab.Height + radius);
                using var path = Rounded(body, radius);
                using var fill = new SolidBrush(Surface);
                using var pen = new Pen(Border);
                var clip = g.Clip;
                g.SetClip(new Rectangle(0, 0, tab.Width, tab.Height));
                g.FillPath(fill, path);
                g.DrawPath(pen, path);
                g.Clip = clip;
                return;
            }
            if (tab.MultiSelected)
            {
                var selected = new Rectangle(1, Scale(3, dpi), tab.Width - 3, tab.Height - Scale(6, dpi));
                using var path = Rounded(selected, Scale(CornerRadius - 2, dpi));
                using var fill = new SolidBrush(Blend(Selected, Canvas));
                using var edge = new Pen(Blend(Accent, Border));
                g.FillPath(fill, path);
                g.DrawPath(edge, path);
                return;
            }
            if (active)
            {
                var hover = new Rectangle(1, Scale(3, dpi), tab.Width - 3, tab.Height - Scale(6, dpi));
                using var path = Rounded(hover, Scale(CornerRadius - 2, dpi));
                using var fill = new SolidBrush(tab.Pressed ? current.Pressed : current.Hover);
                g.FillPath(fill, path);
                return;
            }
            if (tab.Owner is { } owner && owner.Items.IndexOf(tab) is int index && index + 1 < owner.Items.Count
                && owner.Items[index + 1] is FolderTabButton { Checked: true }) return;
            using var divider = new Pen(Border);
            int inset = tab.Height / 4;
            g.DrawLine(divider, tab.Width - 1, inset, tab.Width - 1, tab.Height - inset);
        }

        protected override void OnRenderItemText(ToolStripItemTextRenderEventArgs e)
        {
            bool isChecked = e.Item is ToolStripButton { Checked: true } && e.Item is not FolderTabButton;
            if (e.Item is ToolStripSplitButton { Enabled: false })
            {
                TextRenderer.DrawText(e.Graphics, e.Text, e.TextFont, e.TextRectangle, Muted, e.TextFormat);
                return;
            }
            e.TextColor = !e.Item.Enabled ? Muted
                : e.Item is ToolStripMenuItem menu && e.Text == menu.ShortcutKeyDisplayString ? Muted
                : isChecked ? Accent : Recolor(e.Item.ForeColor, true, Text);
            base.OnRenderItemText(e);
        }

        // Drop-down arrows use the icon font's chevron, matching the other glyphs.
        protected override void OnRenderArrow(ToolStripArrowRenderEventArgs e)
        {
            if (e.Direction != ArrowDirection.Down)
            {
                e.ArrowColor = e.Item?.Enabled == false ? Muted : Text;
                base.OnRenderArrow(e);
                return;
            }
            using var glyph = new Font(IconFont, 6.5f);
            TextRenderer.DrawText(e.Graphics, "\uE70D", glyph, e.ArrowRectangle, e.Item?.Enabled == false ? Muted : Text,
                TextFormatFlags.HorizontalCenter | TextFormatFlags.VerticalCenter | TextFormatFlags.NoPadding);
        }

        protected override void OnRenderSeparator(ToolStripSeparatorRenderEventArgs e)
        {
            if (ReferenceEquals(e.ToolStrip?.Tag, OutlineItems)) return; // grouped strips use the gap itself
            using var pen = new Pen(Border);
            if (e.Vertical) e.Graphics.DrawLine(pen, e.Item.Width / 2, 3, e.Item.Width / 2, e.Item.Height - 4);
            else e.Graphics.DrawLine(pen, 4, e.Item.Height / 2, e.Item.Width - 5, e.Item.Height / 2);
        }
    }

    private sealed class Colors : ProfessionalColorTable
    {
        public override Color ToolStripGradientBegin => Canvas;
        public override Color ToolStripGradientMiddle => Canvas;
        public override Color ToolStripGradientEnd => Canvas;
        public override Color ButtonSelectedHighlight => Selected;
        public override Color ButtonSelectedGradientBegin => Selected;
        public override Color ButtonSelectedGradientMiddle => Selected;
        public override Color ButtonSelectedGradientEnd => Selected;
        public override Color ButtonCheckedGradientBegin => Selected;
        public override Color ButtonCheckedGradientMiddle => Selected;
        public override Color ButtonCheckedGradientEnd => Selected;
        public override Color ButtonCheckedHighlight => Selected;
        public override Color ButtonPressedGradientBegin => Selected;
        public override Color ButtonPressedGradientMiddle => Selected;
        public override Color ButtonPressedGradientEnd => Selected;
        public override Color ButtonSelectedBorder => Border;
        public override Color ButtonPressedBorder => Accent;
        public override Color ButtonCheckedHighlightBorder => Border;
        public override Color ToolStripDropDownBackground => Surface;
        public override Color ImageMarginGradientBegin => Surface;
        public override Color ImageMarginGradientMiddle => Surface;
        public override Color ImageMarginGradientEnd => Surface;
        public override Color MenuItemSelected => Selected;
        public override Color MenuItemBorder => Border;
        public override Color MenuBorder => Border;
        public override Color MenuItemSelectedGradientBegin => Selected;
        public override Color MenuItemSelectedGradientEnd => Selected;
        public override Color MenuItemPressedGradientBegin => current.Pressed;
        public override Color MenuItemPressedGradientMiddle => current.Pressed;
        public override Color MenuItemPressedGradientEnd => current.Pressed;
        public override Color CheckBackground => Selected;
        public override Color CheckSelectedBackground => Selected;
        public override Color CheckPressedBackground => current.Pressed;
        public override Color SeparatorDark => Border;
        public override Color SeparatorLight => Border;
    }

    private static class Native
    {
        public delegate bool EnumWindow(nint window, nint parameter);
        [DllImport("user32.dll")]
        [return: MarshalAs(UnmanagedType.Bool)]
        public static extern bool EnumChildWindows(nint parent, EnumWindow callback, nint parameter);
        [DllImport("user32.dll")]
        [return: MarshalAs(UnmanagedType.Bool)]
        public static extern bool IsChild(nint parent, nint window);
        [DllImport("user32.dll")]
        public static extern uint GetWindowThreadProcessId(nint window, out uint process);
        [DllImport("user32.dll", CharSet = CharSet.Unicode)]
        public static extern int GetClassName(nint window, StringBuilder name, int count);
        [DllImport("user32.dll")]
        public static extern nint GetAncestor(nint window, uint flags);
        [DllImport("user32.dll", CharSet = CharSet.Unicode)]
        public static extern nint SendMessage(nint window, uint message, nint wParam, nint lParam);
        [DllImport("user32.dll")]
        [return: MarshalAs(UnmanagedType.Bool)]
        public static extern bool RedrawWindow(nint window, nint rectangle, nint region, uint flags);
        [DllImport("uxtheme.dll", CharSet = CharSet.Unicode)]
        public static extern int SetWindowTheme(nint window, string subAppName, string? subIdList);
        [DllImport("dwmapi.dll")]
        public static extern int DwmSetWindowAttribute(nint window, uint attribute, ref int value, int size);
    }
}
