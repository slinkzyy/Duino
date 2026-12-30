// Theme watching follows Omacut (MIT, David Heinemeier Hansson).
#include "theme.h"

#include <QColor>
#include <QDir>
#include <QFile>
#include <QFileInfo>
#include <QJsonArray>
#include <QJsonDocument>
#include <QJsonObject>
#include <QMap>
#include <QRegularExpression>
#include <QSettings>
#include <QStandardPaths>
#include <QUrl>
#include <cmath>

namespace {

QString normalizeHex(const QString &raw, const QString &fallback = {}) {
    QString s = raw.trimmed();
    if (!s.startsWith('#')) return fallback;
    const QString hex = s.mid(1);
    auto isHex = [](const QString &h) {
        for (QChar ch : h) {
            if (!ch.isDigit() && !(ch >= 'a' && ch <= 'f') && !(ch >= 'A' && ch <= 'F'))
                return false;
        }
        return true;
    };
    if (!isHex(hex)) return fallback;
    if (hex.size() == 3 || hex.size() == 4) {
        return QString("#%1%1%2%2%3%3").arg(hex[0]).arg(hex[1]).arg(hex[2]).toLower();
    }
    if (hex.size() == 6 || hex.size() == 8) {
        return ("#" + hex.left(6)).toLower();
    }
    return fallback;
}

double relativeLuminance(const QString &hex) {
    const QColor c(hex);
    if (!c.isValid()) return 0.0;
    auto linear = [](double v) { return v <= 0.04045 ? v / 12.92 : std::pow((v + 0.055) / 1.055, 2.4); };
    return 0.2126 * linear(c.redF()) + 0.7152 * linear(c.greenF()) + 0.0722 * linear(c.blueF());
}

QString blendHex(const QString &aHex, const QString &bHex, double t) {
    const QColor a(aHex);
    const QColor b(bHex);
    if (!a.isValid()) return bHex;
    if (!b.isValid()) return aHex;
    const auto lerp = [t](int x, int y) { return qBound(0, static_cast<int>(std::round(x + (y - x) * t)), 255); };
    return QColor(lerp(a.red(), b.red()), lerp(a.green(), b.green()), lerp(a.blue(), b.blue())).name(QColor::HexRgb);
}

QString shiftLuminance(const QString &hex, bool lighten, double amount) {
    return blendHex(hex, lighten ? "#ffffff" : "#000000", amount);
}

QString slugifyId(const QString &text) {
    QString out = text.toLower().trimmed();
    out.replace(QRegularExpression("[^a-z0-9]+"), "-");
    out.remove(QRegularExpression("^-+|-+$"));
    return out.isEmpty() ? "custom-theme" : out;
}

// Strip // line comments, /* block comments */, and trailing commas for VS Code JSONC files.
QByteArray stripJsonCommentsAndTrailingCommas(const QByteArray &raw) {
    QByteArray noComments;
    noComments.reserve(raw.size());
    bool inString = false;
    bool escaped = false;
    const int n = raw.size();
    for (int i = 0; i < n; ++i) {
        const char c = raw[i];
        const char next = (i + 1 < n) ? raw[i + 1] : '\0';
        if (inString) {
            noComments.append(c);
            if (escaped) {
                escaped = false;
            } else if (c == '\\') {
                escaped = true;
            } else if (c == '"') {
                inString = false;
            }
            continue;
        }
        if (c == '"') {
            inString = true;
            noComments.append(c);
        } else if (c == '/' && next == '/') {
            i += 2;
            while (i < n && raw[i] != '\n') ++i;
            if (i < n) noComments.append('\n');
        } else if (c == '/' && next == '*') {
            i += 2;
            while (i + 1 < n && !(raw[i] == '*' && raw[i + 1] == '/')) ++i;
            ++i;
        } else {
            noComments.append(c);
        }
    }

    QByteArray cleaned;
    cleaned.reserve(noComments.size());
    inString = false;
    escaped = false;
    const int m = noComments.size();
    for (int i = 0; i < m; ++i) {
        const char c = noComments[i];
        if (inString) {
            cleaned.append(c);
            if (escaped) escaped = false;
            else if (c == '\\') escaped = true;
            else if (c == '"') inString = false;
            continue;
        }
        if (c == '"') {
            inString = true;
            cleaned.append(c);
            continue;
        }
        if (c == ',') {
            int j = i + 1;
            while (j < m && (noComments[j] == ' ' || noComments[j] == '\t' || noComments[j] == '\r' || noComments[j] == '\n'))
                ++j;
            if (j < m && (noComments[j] == '}' || noComments[j] == ']')) {
                continue; // drop trailing comma
            }
        }
        cleaned.append(c);
    }
    return cleaned;
}

QString firstColor(const QJsonObject &obj, const QStringList &keys, const QString &fallback) {
    for (const auto &k : keys) {
        const auto val = obj.value(k);
        if (val.isString()) {
            const QString norm = normalizeHex(val.toString());
            if (!norm.isEmpty()) return norm;
        }
    }
    return fallback;
}

void fillDerivedColors(ThemePreset &p) {
    if (p.bgChrome.isEmpty())    p.bgChrome    = shiftLuminance(p.bgBase, !p.isDark, 0.03);
    if (p.bgSide.isEmpty())      p.bgSide      = shiftLuminance(p.bgBase, !p.isDark, 0.05);
    if (p.bgHover.isEmpty())     p.bgHover     = shiftLuminance(p.bgBase, p.isDark, 0.09);
    if (p.bgInput.isEmpty())     p.bgInput     = shiftLuminance(p.bgBase, !p.isDark, 0.06);
    if (p.bgSelection.isEmpty()) p.bgSelection = blendHex(p.bgBase, p.accent, p.isDark ? 0.28 : 0.20);
    if (p.bgSubheader.isEmpty()) p.bgSubheader = shiftLuminance(p.bgBase, p.isDark, 0.06);
    if (p.borderCol.isEmpty())   p.borderCol   = blendHex(p.bgBase, p.textPrimary, p.isDark ? 0.14 : 0.16);
    if (p.textSecondary.isEmpty()) p.textSecondary = blendHex(p.textPrimary, p.bgBase, 0.18);
    if (p.textMuted.isEmpty())   p.textMuted   = blendHex(p.textPrimary, p.bgBase, 0.42);
    if (p.gutterText.isEmpty())  p.gutterText  = blendHex(p.textPrimary, p.bgBase, 0.58);
    if (p.okColor.isEmpty())     p.okColor     = p.isDark ? "#3fb950" : "#16803c";
    if (p.warnColor.isEmpty())   p.warnColor   = p.isDark ? "#d29922" : "#b45309";
    if (p.errColor.isEmpty())    p.errColor    = p.isDark ? "#f85149" : "#dc2626";
    if (p.syntax.kwFlow.isEmpty())    p.syntax.kwFlow    = p.accent;
    if (p.syntax.kwDecl.isEmpty())    p.syntax.kwDecl    = p.syntax.kwFlow;
    if (p.syntax.type.isEmpty())      p.syntax.type      = p.isDark ? "#4ec9b0" : "#007f7f";
    if (p.syntax.func.isEmpty())      p.syntax.func      = p.isDark ? "#dcdcaa" : "#795e26";
    if (p.syntax.constant.isEmpty())  p.syntax.constant  = p.accent;
    if (p.syntax.number.isEmpty())    p.syntax.number    = p.okColor;
    if (p.syntax.stringLit.isEmpty()) p.syntax.stringLit = p.warnColor;
    if (p.syntax.comment.isEmpty())   p.syntax.comment   = p.textMuted;
}

ThemePreset parseVsCodeTheme(const QJsonObject &root, const QString &filePath) {
    ThemePreset p;
    const QFileInfo fi(filePath);
    p.name = root.value("name").toString().trimmed();
    if (p.name.isEmpty()) p.name = fi.completeBaseName();
    p.id = "vscode-" + slugifyId(p.name);
    p.source = "VS Code";
    p.filePath = filePath;
    p.followSystemAccent = false;

    const QJsonObject colors = root.value("colors").toObject();
    p.bgBase = firstColor(colors, {"editor.background", "workbench.colorCustomizations.editor.background"}, "");
    const QString typeStr = root.value("type").toString().toLower();
    if (typeStr == "light" || typeStr == "hc-light") {
        p.isDark = false;
    } else if (typeStr == "dark" || typeStr == "hc-black") {
        p.isDark = true;
    } else if (!p.bgBase.isEmpty()) {
        p.isDark = relativeLuminance(p.bgBase) < 0.42;
    } else {
        p.isDark = true;
    }

    if (p.bgBase.isEmpty()) p.bgBase = p.isDark ? "#1e1e1e" : "#ffffff";
    p.textPrimary = firstColor(colors, {"editor.foreground", "foreground"}, p.isDark ? "#d4d4d4" : "#1f2328");
    p.accent = firstColor(colors, {
        "button.background", "activityBarBadge.background", "focusBorder",
        "textLink.foreground", "statusBar.background"
    }, p.isDark ? "#569cd6" : "#0066b8");

    p.bgChrome    = firstColor(colors, {"activityBar.background", "titleBar.activeBackground"}, "");
    p.bgSide      = firstColor(colors, {"sideBar.background", "panel.background"}, "");
    p.bgHover     = firstColor(colors, {"list.hoverBackground", "toolbar.hoverBackground"}, "");
    p.bgInput     = firstColor(colors, {"input.background", "dropdown.background"}, "");
    p.bgSelection = firstColor(colors, {"editor.selectionBackground", "list.activeSelectionBackground"}, "");
    p.bgSubheader = firstColor(colors, {"sideBarSectionHeader.background", "editorGroupHeader.tabsBackground"}, "");
    p.borderCol   = firstColor(colors, {"panel.border", "sideBar.border", "editorGroup.border", "input.border"}, "");
    p.textSecondary = firstColor(colors, {"sideBar.foreground", "foreground"}, "");
    p.textMuted   = firstColor(colors, {"descriptionForeground", "tab.inactiveForeground"}, "");
    p.gutterText  = firstColor(colors, {"editorLineNumber.foreground"}, "");
    p.okColor     = firstColor(colors, {"terminal.ansiGreen", "gitDecoration.addedResourceForeground"}, "");
    p.warnColor   = firstColor(colors, {"editorWarning.foreground", "terminal.ansiYellow"}, "");
    p.errColor    = firstColor(colors, {"editorError.foreground", "terminal.ansiRed"}, "");

    // Walk VS Code TextMate tokenColors
    auto matchScope = [](const QStringList &scopes, const QStringList &prefixes) {
        for (const auto &s : scopes) {
            const QString trimmed = s.trimmed();
            for (const auto &pref : prefixes) {
                if (trimmed == pref || trimmed.startsWith(pref + ".")) return true;
            }
        }
        return false;
    };

    const QJsonArray tokens = root.value("tokenColors").toArray();
    for (const auto &item : tokens) {
        const QJsonObject obj = item.toObject();
        const QJsonObject settings = obj.value("settings").toObject();
        const QString fg = normalizeHex(settings.value("foreground").toString());
        if (fg.isEmpty()) continue;

        QStringList scopes;
        const auto scVal = obj.value("scope");
        if (scVal.isString()) {
            scopes = scVal.toString().split(',', Qt::SkipEmptyParts);
        } else if (scVal.isArray()) {
            for (const auto &v : scVal.toArray()) {
                if (v.isString()) scopes.append(v.toString());
            }
        }
        if (scopes.isEmpty()) continue;

        if (p.syntax.kwFlow.isEmpty() && matchScope(scopes, {"keyword.control", "keyword"}))
            p.syntax.kwFlow = fg;
        if (p.syntax.kwDecl.isEmpty() && matchScope(scopes, {"storage.type", "storage.modifier", "storage", "keyword"}))
            p.syntax.kwDecl = fg;
        if (p.syntax.type.isEmpty() && matchScope(scopes, {"entity.name.type", "support.type", "entity.name.class", "support.class"}))
            p.syntax.type = fg;
        if (p.syntax.func.isEmpty() && matchScope(scopes, {"entity.name.function", "support.function", "meta.function-call"}))
            p.syntax.func = fg;
        if (p.syntax.constant.isEmpty() && matchScope(scopes, {"constant.language", "variable.other.constant", "support.constant", "constant"}))
            p.syntax.constant = fg;
        if (p.syntax.number.isEmpty() && matchScope(scopes, {"constant.numeric"}))
            p.syntax.number = fg;
        if (p.syntax.stringLit.isEmpty() && matchScope(scopes, {"string", "string.quoted"}))
            p.syntax.stringLit = fg;
        if (p.syntax.comment.isEmpty() && matchScope(scopes, {"comment", "punctuation.definition.comment"}))
            p.syntax.comment = fg;
    }

    fillDerivedColors(p);
    p.description = QString("Imported VS Code %1 theme (%2)").arg(p.isDark ? "dark" : "light", fi.fileName());
    return p;
}

QVector<ThemePreset> parseZedThemes(const QJsonObject &root, const QString &filePath) {
    QVector<ThemePreset> results;
    const QFileInfo fi(filePath);
    const QJsonArray arr = root.value("themes").toArray();
    for (const auto &item : arr) {
        const QJsonObject tObj = item.toObject();
        const QJsonObject style = tObj.value("style").toObject();
        if (style.isEmpty()) continue;

        ThemePreset p;
        p.name = tObj.value("name").toString().trimmed();
        if (p.name.isEmpty()) p.name = fi.completeBaseName();
        p.id = "zed-" + slugifyId(p.name);
        p.source = "Zed";
        p.filePath = filePath;
        p.followSystemAccent = false;

        p.bgBase = firstColor(style, {"editor.background", "background"}, "");
        const QString app = tObj.value("appearance").toString().toLower();
        if (app == "light") p.isDark = false;
        else if (app == "dark") p.isDark = true;
        else p.isDark = p.bgBase.isEmpty() ? true : relativeLuminance(p.bgBase) < 0.42;

        if (p.bgBase.isEmpty()) p.bgBase = p.isDark ? "#1e1e2e" : "#ffffff";
        p.textPrimary = firstColor(style, {"editor.foreground", "text"}, p.isDark ? "#e4e4e7" : "#18181b");
        p.accent = firstColor(style, {"text.accent", "border.focused", "element.active", "info"}, p.isDark ? "#7aa2f7" : "#0066b8");

        p.bgChrome      = firstColor(style, {"title_bar.background", "toolbar.background", "background"}, "");
        p.bgSide        = firstColor(style, {"panel.background", "surface.background"}, "");
        p.bgHover       = firstColor(style, {"element.hover", "ghost_element.hover"}, "");
        p.bgInput       = firstColor(style, {"elevated_surface.background", "element.background"}, "");
        p.bgSelection   = firstColor(style, {"element.selected", "editor.active_line.background"}, "");
        p.bgSubheader   = firstColor(style, {"tab_bar.background", "surface.background"}, "");
        p.borderCol     = firstColor(style, {"border", "border.variant"}, "");
        p.textSecondary = firstColor(style, {"text", "text.muted"}, "");
        p.textMuted     = firstColor(style, {"text.muted", "text.placeholder"}, "");
        p.gutterText    = firstColor(style, {"editor.line_number"}, "");
        p.okColor       = firstColor(style, {"success", "created", "terminal.ansi.green"}, "");
        p.warnColor     = firstColor(style, {"warning", "modified", "terminal.ansi.yellow"}, "");
        p.errColor      = firstColor(style, {"error", "deleted", "terminal.ansi.red"}, "");

        const QJsonObject syn = style.value("syntax").toObject();
        auto zedSyn = [&](const QStringList &keys) -> QString {
            for (const auto &k : keys) {
                const auto sub = syn.value(k).toObject();
                const QString c = normalizeHex(sub.value("color").toString());
                if (!c.isEmpty()) return c;
            }
            return {};
        };
        p.syntax.kwFlow    = zedSyn({"keyword", "operator"});
        p.syntax.kwDecl    = zedSyn({"attribute", "keyword", "property"});
        p.syntax.type      = zedSyn({"type", "constructor", "enum"});
        p.syntax.func      = zedSyn({"function", "function.method", "method"});
        p.syntax.constant  = zedSyn({"constant", "boolean", "variant"});
        p.syntax.number    = zedSyn({"number", "float"});
        p.syntax.stringLit = zedSyn({"string", "string.special"});
        p.syntax.comment   = zedSyn({"comment", "comment.doc"});

        fillDerivedColors(p);
        p.description = QString("Imported Zed %1 theme (%2)").arg(p.isDark ? "dark" : "light", fi.fileName());
        results.append(p);
    }
    return results;
}

ThemePreset parseNativeDuinoTheme(const QJsonObject &root, const QString &filePath) {
    ThemePreset p;
    const QFileInfo fi(filePath);
    p.name = root.value("name").toString().trimmed();
    if (p.name.isEmpty()) p.name = fi.completeBaseName();
    p.id = root.value("id").toString().trimmed();
    if (p.id.isEmpty()) p.id = "custom-" + slugifyId(p.name);
    p.description = root.value("description").toString().trimmed();
    if (p.description.isEmpty()) p.description = "Custom Duino theme (" + fi.fileName() + ")";
    p.source = "Custom";
    p.filePath = filePath;
    p.followSystemAccent = false;

    p.bgBase = normalizeHex(root.value("bgBase").toString(), "#18181b");
    p.isDark = root.contains("isDark") ? root.value("isDark").toBool() : (relativeLuminance(p.bgBase) < 0.42);
    p.accent        = normalizeHex(root.value("accent").toString(), p.isDark ? "#007acc" : "#008184");
    p.bgChrome      = normalizeHex(root.value("bgChrome").toString());
    p.bgSide        = normalizeHex(root.value("bgSide").toString());
    p.bgHover       = normalizeHex(root.value("bgHover").toString());
    p.bgInput       = normalizeHex(root.value("bgInput").toString());
    p.bgSelection   = normalizeHex(root.value("bgSelection").toString());
    p.bgSubheader   = normalizeHex(root.value("bgSubheader").toString());
    p.borderCol     = normalizeHex(root.value("borderCol").toString());
    p.textPrimary   = normalizeHex(root.value("textPrimary").toString(), p.isDark ? "#e4e4e7" : "#18181b");
    p.textSecondary = normalizeHex(root.value("textSecondary").toString());
    p.textMuted     = normalizeHex(root.value("textMuted").toString());
    p.gutterText    = normalizeHex(root.value("gutterText").toString());
    p.okColor       = normalizeHex(root.value("okColor").toString());
    p.warnColor     = normalizeHex(root.value("warnColor").toString());
    p.errColor      = normalizeHex(root.value("errColor").toString());

    const QJsonObject syn = root.value("syntax").toObject();
    p.syntax.kwFlow    = normalizeHex(syn.value("kwFlow").toString());
    p.syntax.kwDecl    = normalizeHex(syn.value("kwDecl").toString());
    p.syntax.type      = normalizeHex(syn.value("type").toString());
    p.syntax.func      = normalizeHex(syn.value("func").toString());
    p.syntax.constant  = normalizeHex(syn.value("constant").toString());
    p.syntax.number    = normalizeHex(syn.value("number").toString());
    p.syntax.stringLit = normalizeHex(syn.value("stringLit").toString());
    p.syntax.comment   = normalizeHex(syn.value("comment").toString());

    fillDerivedColors(p);
    return p;
}

} // namespace

const QVector<ThemePreset> &Theme::builtinPresets() {
    static const QVector<ThemePreset> kPresets = {
        // ====================================================================
        // DARK THEMES (20 total: Duino Dark + 19 Popular Dark Themes)
        // ====================================================================

        // 1. Duino Dark (Signature flagship dark theme — Obsidian Silicon, Arduino Teal & Dlang Crimson)
        {
            "duino-dark",
            "Duino Dark",
            "Signature obsidian silicon with Arduino-teal glow & Dlang-crimson syntax",
            true, false, "#00b4b8",
            "#111419", "#0c0f13", "#151920", "#1f2630", "#0e1217",
            "#16383e", "#191f28", "#232b36",
            "#e6edf3", "#b4c0ce", "#7c8b9e", "#4c5868",
            "#3dd68c", "#e5b567", "#e0524a",
            { "#e0524a", "#e87a6a", "#2dd4bf", "#e5b567", "#67c9f5", "#c49bff", "#7ee09b", "#5f6e82" }
        },
        // 2. Catppuccin Mocha
        {
            "catppuccin-mocha",
            "Catppuccin Mocha",
            "Soothing pastel dark theme with lavender & mauve highlights",
            true, false, "#cba6f7",
            "#1e1e2e", "#11111b", "#181825", "#313244", "#181825",
            "#45475a", "#242436", "#313244",
            "#cdd6f4", "#bac2de", "#a6adc8", "#6c7086",
            "#a6e3a1", "#f9e2af", "#f38ba8",
            { "#cba6f7", "#f38ba8", "#f9e2af", "#89b4fa", "#fab387", "#fab387", "#a6e3a1", "#6c7086" }
        },
        // 3. Catppuccin Macchiato
        {
            "catppuccin-macchiato",
            "Catppuccin Macchiato",
            "Medium-contrast warm pastel dark palette",
            true, false, "#8aadf4",
            "#24273a", "#181926", "#1e2030", "#363a4f", "#1e2030",
            "#494d64", "#2a2e43", "#363a4f",
            "#cad3f5", "#b8c0e0", "#a5adcb", "#6e738d",
            "#a6da95", "#eed49f", "#ed8796",
            { "#c6a0f6", "#ed8796", "#eed49f", "#8aadf4", "#f5a97f", "#f5a97f", "#a6da95", "#6e738d" }
        },
        // 4. Tokyo Night
        {
            "tokyo-night",
            "Tokyo Night",
            "Clean midnight blue inspired by Tokyo city lights",
            true, false, "#7aa2f7",
            "#1a1b26", "#16161e", "#16161e", "#292e42", "#13141c",
            "#283457", "#1f2335", "#292e42",
            "#c0caf5", "#a9b1d6", "#787c99", "#565f89",
            "#9ece6a", "#e0af68", "#f7768e",
            { "#bb9af7", "#7dcfff", "#2ac3de", "#7aa2f7", "#ff9e64", "#ff9e64", "#9ece6a", "#565f89" }
        },
        // 5. Tokyo Night Storm
        {
            "tokyo-night-storm",
            "Tokyo Night Storm",
            "Deeper indigo slate variant of Tokyo Night",
            true, false, "#7aa2f7",
            "#24283b", "#1f2335", "#1f2335", "#2f3549", "#1b1e2e",
            "#2e3c64", "#292e42", "#3b4261",
            "#c0caf5", "#a9b1d6", "#7982a9", "#565f89",
            "#9ece6a", "#e0af68", "#f7768e",
            { "#bb9af7", "#7dcfff", "#2ac3de", "#7aa2f7", "#ff9e64", "#ff9e64", "#9ece6a", "#565f89" }
        },
        // 6. Gruvbox Dark
        {
            "gruvbox-dark",
            "Gruvbox Dark",
            "Retro warm earth-tone groove for long embedded sessions",
            true, false, "#fe8019",
            "#282828", "#1d2021", "#202020", "#3c3836", "#1d2021",
            "#504945", "#32302f", "#3c3836",
            "#ebdbb2", "#d5c4a1", "#a89984", "#665c54",
            "#b8bb26", "#fabd2f", "#fb4934",
            { "#fb4934", "#fe8019", "#fabd2f", "#b8bb26", "#d3869b", "#d3869b", "#b8bb26", "#928374" }
        },
        // 7. Rosé Pine
        {
            "rose-pine",
            "Rosé Pine",
            "All natural pine, faux fur, and a bit of soho vibes",
            true, false, "#ebbcba",
            "#191724", "#13111c", "#1f1d2e", "#26233a", "#161420",
            "#403d52", "#232035", "#2a273f",
            "#e0def4", "#c4c1dc", "#908caa", "#6e6a86",
            "#9ccfd8", "#f6c177", "#eb6f92",
            { "#31748f", "#c4a7e7", "#9ccfd8", "#ebbcba", "#f6c177", "#eb6f92", "#f6c177", "#6e6a86" }
        },
        // 8. Rosé Pine Moon
        {
            "rose-pine-moon",
            "Rosé Pine Moon",
            "Luminous muted violet dusk variant of Rosé Pine",
            true, false, "#ea9a97",
            "#232136", "#1d1b2e", "#2a273f", "#393552", "#1e1c30",
            "#44415a", "#2e2b45", "#393552",
            "#e0def4", "#c4c1dc", "#908caa", "#6e6a86",
            "#9ccfd8", "#f6c177", "#eb6f92",
            { "#3e8fb0", "#c4a7e7", "#9ccfd8", "#ea9a97", "#f6c177", "#eb6f92", "#f6c177", "#6e6a86" }
        },
        // 9. Kanagawa Wave
        {
            "kanagawa-wave",
            "Kanagawa Wave",
            "Sumi ink surfaces & wave blues inspired by Hokusai",
            true, false, "#7e9cd8",
            "#1f1f28", "#16161d", "#181820", "#2a2a37", "#16161d",
            "#2d4f67", "#252535", "#363646",
            "#dcd7ba", "#c8c093", "#938aa9", "#727169",
            "#98bb6c", "#e6c384", "#e82424",
            { "#957fb8", "#e46876", "#7aa89f", "#7e9cd8", "#ffa066", "#d27e99", "#98bb6c", "#727169" }
        },
        // 10. Nord
        {
            "nord",
            "Nord",
            "Arctic, north-bluish color palette with frost highlights",
            true, false, "#88c0d0",
            "#2e3440", "#242933", "#292e39", "#3b4252", "#252a34",
            "#434c5e", "#333a47", "#3b4252",
            "#eceff4", "#d8dee9", "#9aa5b8", "#616e88",
            "#a3be8c", "#ebcb8b", "#bf616a",
            { "#81a1c1", "#81a1c1", "#8fbcbb", "#88c0d0", "#d08770", "#b48ead", "#a3be8c", "#616e88" }
        },
        // 11. Dracula
        {
            "dracula",
            "Dracula",
            "Iconic dark purple canvas with vibrant neon syntax",
            true, false, "#bd93f9",
            "#282a36", "#1e1f29", "#21222c", "#343746", "#1d1e28",
            "#44475a", "#2e303e", "#383a4d",
            "#f8f8f2", "#d6d6e0", "#9599b5", "#6272a4",
            "#50fa7b", "#f1fa8c", "#ff5555",
            { "#ff79c6", "#ff79c6", "#8be9fd", "#50fa7b", "#bd93f9", "#bd93f9", "#f1fa8c", "#6272a4" }
        },
        // 12. One Dark Pro
        {
            "one-dark-pro",
            "One Dark Pro",
            "Atom & VS Code's beloved balanced dark theme",
            true, false, "#61afef",
            "#282c34", "#21252b", "#21252b", "#2c313c", "#1d2026",
            "#3e4451", "#2c313a", "#353b45",
            "#abb2bf", "#9da5b4", "#7f848e", "#5c6370",
            "#98c379", "#e5c07b", "#e06c75",
            { "#c678dd", "#c678dd", "#e5c07b", "#61afef", "#d19a66", "#d19a66", "#98c379", "#5c6370" }
        },
        // 13. Monokai Cyberpunk
        {
            "monokai-cyberpunk",
            "Monokai Cyberpunk",
            "Neon magenta & electric cyan accents on deep obsidian",
            true, false, "#ff2a85",
            "#181622", "#13111c", "#1e1b2b", "#2c2840", "#110f19",
            "#3b224c", "#242034", "#322d47",
            "#f8f8f2", "#d8d5e5", "#938ca8", "#5d5773",
            "#a6e22e", "#e6db74", "#ff477e",
            { "#f92672", "#66d9ef", "#a6e22e", "#fd971f", "#ae81ff", "#ae81ff", "#e6db74", "#75715e" }
        },
        // 14. Solarized Dark
        {
            "solarized-dark",
            "Solarized Dark",
            "Low-glare Ethan Schoonover dark palette for long sessions",
            true, false, "#268bd2",
            "#002b36", "#073642", "#04303b", "#0d4352", "#00232c",
            "#0b4f62", "#093e4c", "#154957",
            "#eee8d5", "#93a1a1", "#657b83", "#586e75",
            "#859900", "#b58900", "#dc322f",
            { "#859900", "#268bd2", "#b58900", "#2aa198", "#cb4b16", "#d33682", "#2aa198", "#586e75" }
        },
        // 15. Everforest Dark
        {
            "everforest-dark",
            "Everforest Dark",
            "Warm green-tinted dark forest palette designed for eye comfort",
            true, false, "#a7c080",
            "#2d353b", "#232a2e", "#272e33", "#343f44", "#232a2e",
            "#425047", "#323c41", "#414b50",
            "#d3c6aa", "#bfb399", "#859289", "#7a8478",
            "#a7c080", "#dbbc7f", "#e67e80",
            { "#e67e80", "#e69875", "#dbbc7f", "#a7c080", "#d699b6", "#d699b6", "#83c092", "#859289" }
        },
        // 16. Night Owl
        {
            "night-owl",
            "Night Owl",
            "Fine-tuned midnight ocean palette for late-night coding",
            true, false, "#7e57c2",
            "#011627", "#01111d", "#01121f", "#0b2942", "#010e1a",
            "#1d3b53", "#072034", "#122d42",
            "#d6deeb", "#b8c7dc", "#7e97ac", "#4b6479",
            "#addb67", "#ecc48d", "#ef5350",
            { "#c792ea", "#c792ea", "#ffcb8b", "#82aaff", "#f78c6c", "#f78c6c", "#ecc48d", "#637777" }
        },
        // 17. Ayu Dark
        {
            "ayu-dark",
            "Ayu Dark",
            "Deep carbon ink with crisp warm amber & cyan highlights",
            true, false, "#e6b450",
            "#0b0e14", "#080a0e", "#0d1017", "#151a24", "#07090d",
            "#1b3a5b", "#11151e", "#1c222e",
            "#bfbdb6", "#a3a19b", "#6c7380", "#495162",
            "#aad94c", "#ffb454", "#f07178",
            { "#ff8f40", "#ff8f40", "#59c2ff", "#ffb454", "#d2a6ff", "#d2a6ff", "#aad94c", "#626a73" }
        },
        // 18. GitHub Dark Default
        {
            "github-dark",
            "GitHub Dark",
            "Clean high-legibility GitHub dark canvas",
            true, false, "#58a6ff",
            "#0d1117", "#010409", "#161b22", "#21262d", "#0d1117",
            "#1f3a5f", "#161b22", "#30363d",
            "#e6edf3", "#c9d1d9", "#8b949e", "#6e7681",
            "#3fb950", "#d29922", "#f85149",
            { "#ff7b72", "#ff7b72", "#ffa657", "#d2a8ff", "#79c0ff", "#79c0ff", "#a5d6ff", "#8b949e" }
        },
        // 19. Material Palenight
        {
            "palenight",
            "Palenight",
            "Elegant purple-slate Material dark theme",
            true, false, "#c792ea",
            "#292d3e", "#202331", "#242838", "#34394f", "#1f2230",
            "#3c435e", "#2f3447", "#3b4058",
            "#bfc7d5", "#a6accd", "#7982a9", "#676e95",
            "#c3e88d", "#ffcb6b", "#f07178",
            { "#c792ea", "#89ddff", "#ffcb6b", "#82aaff", "#f78c6c", "#f78c6c", "#c3e88d", "#676e95" }
        },
        // 20. SynthWave '84
        {
            "synthwave-84",
            "SynthWave '84",
            "Retro 1980s neon sunset violet, hot pink, and electric cyan",
            true, false, "#ff7edb",
            "#262335", "#1c1929", "#211d30", "#342f4b", "#1a1726",
            "#463465", "#2d2842", "#3e3759",
            "#ffffff", "#e2dff0", "#9e94b8", "#746b8e",
            "#72f1b8", "#fede5d", "#fe4450",
            { "#fede5d", "#ff7edb", "#fe4450", "#36f9f6", "#f97e72", "#f97e72", "#ff8b39", "#848bbd" }
        },

        // ====================================================================
        // LIGHT THEMES (5 total: Duino Light [Arduino IDE] + 4 Popular Light)
        // ====================================================================

        // 1. Duino Light (Arduino IDE 2 Light)
        {
            "duino-light",
            "Duino Light (Arduino IDE)",
            "Faithful Arduino IDE 2 daylight theme with signature teal accents",
            false, false, "#008184",
            "#ffffff", "#ecf1f1", "#f4f7f7", "#dae3e3", "#ffffff",
            "#cce8e8", "#e5eded", "#c9d2d2",
            "#2c2c2c", "#434f54", "#66747a", "#95a5a6",
            "#377f3c", "#d35400", "#c0392b",
            { "#5e6d03", "#00979c", "#00979c", "#d35400", "#00979c", "#434f54", "#005c5f", "#95a5a6" }
        },
        // 2. Catppuccin Latte
        {
            "catppuccin-latte",
            "Catppuccin Latte",
            "Soft, glare-free warm pastel daylight theme",
            false, false, "#1e66f5",
            "#eff1f5", "#dce0e8", "#e6e9ef", "#ccd0da", "#ffffff",
            "#c6d5f5", "#dfe3ec", "#bcc0cc",
            "#4c4f69", "#5c5f77", "#6c6f85", "#8c8fa1",
            "#40a02b", "#df8e1d", "#d20f39",
            { "#8839ef", "#d20f39", "#df8e1d", "#1e66f5", "#fe640b", "#fe640b", "#40a02b", "#8c8fa1" }
        },
        // 3. Solarized Light
        {
            "solarized-light",
            "Solarized Light",
            "Warm parchment light palette tuned for bright workbenches",
            false, false, "#268bd2",
            "#fdf6e3", "#eee8d5", "#f5eedc", "#e4ddc8", "#f7f0dd",
            "#d3e5f0", "#e9e2ce", "#d5ceb9",
            "#073642", "#586e75", "#657b83", "#93a1a1",
            "#718200", "#a67c00", "#cb2d2a",
            { "#859900", "#268bd2", "#b58900", "#2aa198", "#cb4b16", "#d33682", "#2aa198", "#93a1a1" }
        },
        // 4. GitHub Light Default
        {
            "github-light",
            "GitHub Light",
            "Crisp high-contrast GitHub daylight workspace",
            false, false, "#0969da",
            "#ffffff", "#f6f8fa", "#f6f8fa", "#eaeef2", "#ffffff",
            "#d8ebff", "#eff2f5", "#d0d7de",
            "#1f2328", "#424a53", "#656d76", "#8c959f",
            "#1a7f37", "#9a6700", "#cf222e",
            { "#cf222e", "#cf222e", "#953800", "#8250df", "#0550ae", "#0550ae", "#0a3069", "#6e7781" }
        },
        // 5. Rosé Pine Dawn
        {
            "rose-pine-dawn",
            "Rosé Pine Dawn",
            "Soft cream paper & muted rose daylight aesthetic",
            false, false, "#d7827e",
            "#faf4ed", "#f2e9e1", "#fffaf3", "#eae0d6", "#fffaf3",
            "#dfdad9", "#f4ede8", "#dfdad9",
            "#575279", "#6e6a86", "#797593", "#9893a5",
            "#286983", "#ea9d34", "#b4637a",
            { "#286983", "#907aa9", "#56949f", "#d7827e", "#ea9d34", "#b4637a", "#ea9d34", "#9893a5" }
        }
    };
    return kPresets;
}

QVector<ThemePreset> Theme::parseThemeJsonFile(const QString &filePath, QString *errorOut) {
    QFile f(filePath);
    if (!f.open(QIODevice::ReadOnly)) {
        if (errorOut) *errorOut = "Could not open file: " + filePath;
        return {};
    }
    const QByteArray raw = f.readAll();
    const QByteArray cleaned = stripJsonCommentsAndTrailingCommas(raw);

    QJsonParseError parseErr;
    const QJsonDocument doc = QJsonDocument::fromJson(cleaned, &parseErr);
    if (parseErr.error != QJsonParseError::NoError || !doc.isObject()) {
        if (errorOut) *errorOut = "Invalid JSON: " + parseErr.errorString();
        return {};
    }

    const QJsonObject root = doc.object();
    // 1. Zed theme format: { "themes": [ { "name": ..., "style": { ... } } ] }
    if (root.value("themes").isArray()) {
        const auto zedList = parseZedThemes(root, filePath);
        if (!zedList.isEmpty()) return zedList;
    }
    // 2. VS Code theme format: { "colors": {...}, "tokenColors": [...] }
    if (root.value("colors").isObject() || root.value("tokenColors").isArray()) {
        return { parseVsCodeTheme(root, filePath) };
    }
    // 3. Native Duino theme format: { "bgBase": "...", "syntax": {...} }
    if (root.value("bgBase").isString()) {
        return { parseNativeDuinoTheme(root, filePath) };
    }

    if (errorOut) *errorOut = "Unrecognized theme JSON (expected VS Code, Zed, or Duino theme format).";
    return {};
}

Theme::Theme(const QString &directory, QObject *parent, const QString &hyprctl)
    : QObject(parent),
      m_directory(directory.isEmpty() ? QDir::homePath() + "/.local/state/omarchy/current" : directory),
      m_customThemesDir(QDir::homePath() + "/.config/Duino/themes") {
    rebuildThemeList();
    loadSavedTheme();

    m_debounce.setSingleShot(true);
    m_debounce.setInterval(80);
    connect(&m_watcher, &QFileSystemWatcher::directoryChanged, this, [this] { m_debounce.start(); });
    connect(&m_watcher, &QFileSystemWatcher::fileChanged, this, [this] { m_debounce.start(); });
    connect(&m_debounce, &QTimer::timeout, this, &Theme::reload);

    m_hyprctl = !hyprctl.isEmpty() ? hyprctl
              : directory.isEmpty() && !qEnvironmentVariableIsEmpty("HYPRLAND_INSTANCE_SIGNATURE")
                  ? QStandardPaths::findExecutable("hyprctl") : QString();
    m_roundingTimeout.setSingleShot(true);
    m_roundingTimeout.setInterval(500);
    connect(&m_roundingTimeout, &QTimer::timeout, &m_roundingProcess, &QProcess::kill);
    connect(&m_roundingProcess, &QProcess::errorOccurred, this, [this] { m_roundingTimeout.stop(); });
    connect(&m_roundingProcess, &QProcess::finished, this, [this](int code, QProcess::ExitStatus status) {
        m_roundingTimeout.stop();
        const auto value = QJsonDocument::fromJson(m_roundingProcess.readAllStandardOutput()).object().value("int");
        if (code != 0 || status != QProcess::NormalExit || !value.isDouble() || value.toInt(-1) < 0)
            return;
        if (value.toInt() != m_radius) {
            m_radius = value.toInt();
            emit changed();
        }
    });
    m_roundingPoll.setInterval(2000);
    connect(&m_roundingPoll, &QTimer::timeout, this, &Theme::refreshRounding);
    if (!m_hyprctl.isEmpty())
        m_roundingPoll.start();
    reload();
}

Theme::~Theme() {
    if (m_roundingProcess.state() != QProcess::NotRunning) {
        m_roundingProcess.kill();
        m_roundingProcess.waitForFinished(1000);
    }
}

bool Theme::buildOmarchyLivePreset(const QString &colorsTomlPath, ThemePreset *out) const {
    QFile file(colorsTomlPath);
    if (!file.open(QIODevice::ReadOnly)) return false;

    QMap<QString, QString> kv;
    const QRegularExpression re(R"re(^\s*([a-zA-Z0-9_]+)\s*=\s*["']([^"']+)["'])re",
                                QRegularExpression::MultilineOption);
    const QString content = QString::fromUtf8(file.readAll());
    auto it = re.globalMatch(content);
    while (it.hasNext()) {
        const auto m = it.next();
        kv.insert(m.captured(1).toLower(), m.captured(2).trimmed());
    }

    auto col = [&](const QStringList &keys, const QString &fallback = {}) -> QString {
        for (const auto &k : keys) {
            const QString norm = normalizeHex(kv.value(k));
            if (!norm.isEmpty()) return norm;
        }
        return fallback;
    };

    const QString bg = col({"background", "color0"});
    if (bg.isEmpty()) return false;

    ThemePreset p;
    p.id = "omarchy-live";
    p.name = "Omarchy Live";
    p.description = "Live-synced with your active Omarchy desktop theme";
    p.source = "Omarchy";
    p.followSystemAccent = false;

    const QString modeStr = kv.value("mode").toLower();
    if (modeStr == "light") p.isDark = false;
    else if (modeStr == "dark") p.isDark = true;
    else p.isDark = relativeLuminance(bg) < 0.42;

    p.bgBase        = bg;
    p.accent        = col({"accent", "blue", "color4"}, "#007acc");
    p.bgChrome      = col({"darker_background", "dark_background"});
    p.bgSide        = col({"dark_background", "darker_background"});
    p.bgHover       = col({"lighter_background", "color8"});
    p.bgInput       = col({"darker_background", "dark_background"});
    p.bgSelection   = col({"selection", "lighter_background"});
    p.bgSubheader   = col({"dark_background", "lighter_background"});
    p.borderCol     = col({"muted", "lighter_background"});
    p.textPrimary   = col({"foreground", "bright_foreground", "color7"}, p.isDark ? "#e4e4e7" : "#18181b");
    p.textSecondary = col({"light_foreground", "foreground"});
    p.textMuted     = col({"dark_foreground", "muted"});
    p.gutterText    = col({"muted", "dark_foreground"});
    p.okColor       = col({"green", "bright_green", "color2"});
    p.warnColor     = col({"yellow", "orange", "color3"});
    p.errColor      = col({"red", "bright_red", "color1"});

    p.syntax.kwFlow    = col({"magenta", "bright_magenta", "color5"}, p.accent);
    p.syntax.kwDecl    = col({"red", "bright_red", "color1"}, p.accent);
    p.syntax.type      = col({"yellow", "cyan", "color3"});
    p.syntax.func      = col({"blue", "bright_blue", "color4"}, p.accent);
    p.syntax.constant  = col({"orange", "cyan", "color6"});
    p.syntax.number    = col({"orange", "bright_yellow", "color3"});
    p.syntax.stringLit = col({"green", "bright_green", "color2"});
    p.syntax.comment   = col({"dark_foreground", "muted", "color8"});

    fillDerivedColors(p);
    *out = p;
    return true;
}

void Theme::rebuildThemeList() {
    QVector<ThemePreset> next;
    ThemePreset omarchyPreset;
    if (buildOmarchyLivePreset(m_directory + "/theme/colors.toml", &omarchyPreset)) {
        next.append(omarchyPreset);
    }

    for (const auto &bp : builtinPresets()) {
        next.append(bp);
    }

    // Load user-imported VS Code / Zed / Custom JSON themes from ~/.config/Duino/themes/
    QDir customDir(m_customThemesDir);
    if (customDir.exists()) {
        const QStringList files = customDir.entryList({"*.json"}, QDir::Files, QDir::Name);
        QMap<QString, int> seenIds;
        for (const auto &p : next) seenIds.insert(p.id, 1);

        for (const auto &fileName : files) {
            const auto parsed = parseThemeJsonFile(customDir.filePath(fileName));
            for (ThemePreset tp : parsed) {
                if (seenIds.contains(tp.id)) {
                    int suffix = seenIds.value(tp.id) + 1;
                    seenIds[tp.id] = suffix;
                    tp.id = QString("%1-%2").arg(tp.id).arg(suffix);
                } else {
                    seenIds.insert(tp.id, 1);
                }
                next.append(tp);
            }
        }
    }

    m_allThemes = next;
    m_themeIndex = 0;
    for (int i = 0; i < m_allThemes.size(); ++i) {
        if (m_allThemes[i].id.compare(m_selectedThemeId, Qt::CaseInsensitive) == 0 ||
            m_allThemes[i].name.compare(m_selectedThemeId, Qt::CaseInsensitive) == 0) {
            m_themeIndex = i;
            return;
        }
    }
    // Fallback to duino-dark if saved theme (e.g. omarchy-live on KDE/XFCE or deleted custom theme) isn't present
    for (int i = 0; i < m_allThemes.size(); ++i) {
        if (m_allThemes[i].id == "duino-dark") {
            m_themeIndex = i;
            return;
        }
    }
}

const ThemePreset &Theme::currentPreset() const {
    if (m_allThemes.isEmpty()) return builtinPresets().first();
    const int idx = (m_themeIndex >= 0 && m_themeIndex < m_allThemes.size()) ? m_themeIndex : 0;
    return m_allThemes[idx];
}

QVariantList Theme::availableThemes() const {
    QVariantList out;
    for (const auto &p : m_allThemes) {
        QVariantMap m;
        m["id"] = p.id;
        m["name"] = p.name;
        m["description"] = p.description;
        m["isDark"] = p.isDark;
        m["source"] = p.source;
        m["removable"] = !p.filePath.isEmpty();
        m["accent"] = p.followSystemAccent ? m_omarchyAccent : p.accent;
        m["bgBase"] = p.bgBase;
        m["bgSide"] = p.bgSide;
        m["textPrimary"] = p.textPrimary;
        m["kwFlow"] = p.syntax.kwFlow;
        m["func"] = p.syntax.func;
        out.append(m);
    }
    return out;
}

QString Theme::accent() const {
    const auto &p = currentPreset();
    return p.followSystemAccent ? m_omarchyAccent : p.accent;
}

void Theme::loadSavedTheme() {
    QSettings settings("Duino", "duino-gui");
    m_selectedThemeId = settings.value("ui/theme", "duino-dark").toString().trimmed();
    if (m_selectedThemeId.isEmpty()) m_selectedThemeId = "duino-dark";
    rebuildThemeList();
}

void Theme::saveTheme() const {
    QSettings settings("Duino", "duino-gui");
    settings.setValue("ui/theme", currentPreset().id);
    settings.sync();
}

void Theme::setImportError(const QString &err) {
    if (m_lastImportError != err) {
        m_lastImportError = err;
        emit importStatusChanged();
    }
}

bool Theme::selectTheme(const QString &themeIdOrName) {
    const QString target = themeIdOrName.trimmed();
    if (target.isEmpty()) return false;
    for (int i = 0; i < m_allThemes.size(); ++i) {
        if (m_allThemes[i].id.compare(target, Qt::CaseInsensitive) == 0 ||
            m_allThemes[i].name.compare(target, Qt::CaseInsensitive) == 0) {
            m_selectedThemeId = m_allThemes[i].id;
            if (m_themeIndex != i) {
                m_themeIndex = i;
                saveTheme();
                emit changed();
            } else {
                saveTheme();
            }
            return true;
        }
    }
    return false;
}

void Theme::cycleTheme() {
    const int count = m_allThemes.size();
    if (count <= 0) return;
    m_themeIndex = (m_themeIndex + 1) % count;
    m_selectedThemeId = m_allThemes[m_themeIndex].id;
    saveTheme();
    emit changed();
}

QString Theme::importThemeFile(const QString &filePathOrUrl) {
    setImportError({});
    QString localPath = filePathOrUrl.trimmed();
    if (localPath.startsWith("file://")) {
        localPath = QUrl(localPath).toLocalFile();
    }
    if (localPath.isEmpty() || !QFileInfo::exists(localPath)) {
        setImportError("Theme file not found.");
        return {};
    }

    QString parseErr;
    const auto parsed = parseThemeJsonFile(localPath, &parseErr);
    if (parsed.isEmpty()) {
        setImportError(parseErr.isEmpty() ? "Could not parse theme JSON." : parseErr);
        return {};
    }

    QDir dir(m_customThemesDir);
    if (!dir.exists() && !dir.mkpath(".")) {
        setImportError("Could not create themes directory: " + m_customThemesDir);
        return {};
    }

    const QFileInfo srcInfo(localPath);
    QString destPath = dir.filePath(srcInfo.fileName());
    if (QFileInfo(destPath).canonicalFilePath() != srcInfo.canonicalFilePath()) {
        if (QFile::exists(destPath)) QFile::remove(destPath);
        if (!QFile::copy(localPath, destPath)) {
            setImportError("Failed to copy theme into " + m_customThemesDir);
            return {};
        }
    }

    m_selectedThemeId = parsed.first().id;
    rebuildThemeList();
    saveTheme();
    emit themesChanged();
    emit changed();
    return parsed.first().name;
}

bool Theme::removeCustomTheme(const QString &themeId) {
    QString fileToDelete;
    for (const auto &p : m_allThemes) {
        if (p.id == themeId && !p.filePath.isEmpty()) {
            fileToDelete = p.filePath;
            break;
        }
    }
    if (fileToDelete.isEmpty()) return false;
    if (!QFile::remove(fileToDelete)) return false;

    if (m_selectedThemeId == themeId) {
        m_selectedThemeId = "duino-dark";
    }
    rebuildThemeList();
    saveTheme();
    emit themesChanged();
    emit changed();
    return true;
}

void Theme::reloadThemes() {
    reload();
}

void Theme::refreshRounding() {
    if (m_hyprctl.isEmpty() || m_roundingProcess.state() != QProcess::NotRunning)
        return;
    m_roundingProcess.start(m_hyprctl, {"-j", "getoption", "decoration:rounding"});
    m_roundingTimeout.start();
}

QString Theme::readAccent(const QString &path) {
    QFile file(path);
    if (file.open(QIODevice::ReadOnly)) {
        const QRegularExpression expression(R"re(^\s*accent\s*=\s*["'](#[0-9a-fA-F]{6})["'])re",
                                            QRegularExpression::MultilineOption);
        const auto match = expression.match(QString::fromUtf8(file.readAll()));
        if (match.hasMatch())
            return match.captured(1);
    }
    return "#007ACC";
}

QString Theme::accentForeground() const {
    const QColor c(accent());
    return relativeLuminance(c.name(QColor::HexRgb)) > 0.179 ? "black" : "white";
}

void Theme::reload() {
    refreshRounding();
    const auto paths = m_watcher.files() + m_watcher.directories();
    if (!paths.isEmpty())
        m_watcher.removePaths(paths);

    QString ancestor = m_directory;
    while (!QFileInfo::exists(ancestor) && ancestor != "/")
        ancestor = QFileInfo(ancestor).absolutePath();
    QStringList candidates{ancestor, QFileInfo(ancestor).absolutePath(), m_directory,
                           m_directory + "/theme", m_directory + "/theme/colors.toml",
                           m_customThemesDir};
    candidates.removeDuplicates();
    for (const auto &path : candidates)
        if (QFileInfo::exists(path))
            m_watcher.addPath(path);

    m_omarchyAccent = readAccent(m_directory + "/theme/colors.toml");
    rebuildThemeList();
    emit themesChanged();
    emit changed();
}
