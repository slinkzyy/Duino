#pragma once

#include <QFileSystemWatcher>
#include <QObject>
#include <QProcess>
#include <QTimer>
#include <QVariantList>
#include <QVariantMap>
#include <QVector>

struct SyntaxPalette {
    QString kwFlow;
    QString kwDecl;
    QString type;
    QString func;
    QString constant;
    QString number;
    QString stringLit;
    QString comment;
};

struct ThemePreset {
    QString id;
    QString name;
    QString description;
    bool isDark;
    bool followSystemAccent;
    QString accent;
    QString bgBase;
    QString bgChrome;
    QString bgSide;
    QString bgHover;
    QString bgInput;
    QString bgSelection;
    QString bgSubheader;
    QString borderCol;
    QString textPrimary;
    QString textSecondary;
    QString textMuted;
    QString gutterText;
    QString okColor;
    QString warnColor;
    QString errColor;
    SyntaxPalette syntax;
    QString source = "Built-in"; // "Built-in", "Omarchy", "VS Code", "Zed", "Custom"
    QString filePath = {};       // Non-empty for user-imported themes in ~/.config/Duino/themes/
};

class Theme : public QObject {
    Q_OBJECT
    Q_PROPERTY(QString currentThemeId READ currentThemeId NOTIFY changed)
    Q_PROPERTY(QString currentThemeName READ currentThemeName NOTIFY changed)
    Q_PROPERTY(bool isDark READ isDark NOTIFY changed)
    Q_PROPERTY(QVariantList availableThemes READ availableThemes NOTIFY themesChanged)
    Q_PROPERTY(QString customThemesDir READ customThemesDir CONSTANT)
    Q_PROPERTY(QString lastImportError READ lastImportError NOTIFY importStatusChanged)

    Q_PROPERTY(QString accent READ accent NOTIFY changed)
    Q_PROPERTY(QString accentForeground READ accentForeground NOTIFY changed)
    Q_PROPERTY(int radius READ radius NOTIFY changed)

    Q_PROPERTY(QString bgBase READ bgBase NOTIFY changed)
    Q_PROPERTY(QString bgChrome READ bgChrome NOTIFY changed)
    Q_PROPERTY(QString bgSide READ bgSide NOTIFY changed)
    Q_PROPERTY(QString bgHover READ bgHover NOTIFY changed)
    Q_PROPERTY(QString bgInput READ bgInput NOTIFY changed)
    Q_PROPERTY(QString bgSelection READ bgSelection NOTIFY changed)
    Q_PROPERTY(QString bgSubheader READ bgSubheader NOTIFY changed)
    Q_PROPERTY(QString borderCol READ borderCol NOTIFY changed)
    Q_PROPERTY(QString textPrimary READ textPrimary NOTIFY changed)
    Q_PROPERTY(QString textSecondary READ textSecondary NOTIFY changed)
    Q_PROPERTY(QString textMuted READ textMuted NOTIFY changed)
    Q_PROPERTY(QString gutterText READ gutterText NOTIFY changed)
    Q_PROPERTY(QString okColor READ okColor NOTIFY changed)
    Q_PROPERTY(QString warnColor READ warnColor NOTIFY changed)
    Q_PROPERTY(QString errColor READ errColor NOTIFY changed)

    Q_PROPERTY(QString syntaxKwFlow READ syntaxKwFlow NOTIFY changed)
    Q_PROPERTY(QString syntaxKwDecl READ syntaxKwDecl NOTIFY changed)
    Q_PROPERTY(QString syntaxType READ syntaxType NOTIFY changed)
    Q_PROPERTY(QString syntaxFunc READ syntaxFunc NOTIFY changed)
    Q_PROPERTY(QString syntaxConst READ syntaxConst NOTIFY changed)
    Q_PROPERTY(QString syntaxNumber READ syntaxNumber NOTIFY changed)
    Q_PROPERTY(QString syntaxString READ syntaxString NOTIFY changed)
    Q_PROPERTY(QString syntaxComment READ syntaxComment NOTIFY changed)

public:
    explicit Theme(const QString &currentDirectory = {}, QObject *parent = nullptr, const QString &hyprctl = {});
    ~Theme() override;

    QString currentThemeId() const { return currentPreset().id; }
    QString currentThemeName() const { return currentPreset().name; }
    bool isDark() const { return currentPreset().isDark; }
    QVariantList availableThemes() const;
    QString customThemesDir() const { return m_customThemesDir; }
    QString lastImportError() const { return m_lastImportError; }

    QString accent() const;
    QString accentForeground() const;
    int radius() const { return m_radius; }

    QString bgBase() const { return currentPreset().bgBase; }
    QString bgChrome() const { return currentPreset().bgChrome; }
    QString bgSide() const { return currentPreset().bgSide; }
    QString bgHover() const { return currentPreset().bgHover; }
    QString bgInput() const { return currentPreset().bgInput; }
    QString bgSelection() const { return currentPreset().bgSelection; }
    QString bgSubheader() const { return currentPreset().bgSubheader; }
    QString borderCol() const { return currentPreset().borderCol; }
    QString textPrimary() const { return currentPreset().textPrimary; }
    QString textSecondary() const { return currentPreset().textSecondary; }
    QString textMuted() const { return currentPreset().textMuted; }
    QString gutterText() const { return currentPreset().gutterText; }
    QString okColor() const { return currentPreset().okColor; }
    QString warnColor() const { return currentPreset().warnColor; }
    QString errColor() const { return currentPreset().errColor; }

    QString syntaxKwFlow() const { return currentPreset().syntax.kwFlow; }
    QString syntaxKwDecl() const { return currentPreset().syntax.kwDecl; }
    QString syntaxType() const { return currentPreset().syntax.type; }
    QString syntaxFunc() const { return currentPreset().syntax.func; }
    QString syntaxConst() const { return currentPreset().syntax.constant; }
    QString syntaxNumber() const { return currentPreset().syntax.number; }
    QString syntaxString() const { return currentPreset().syntax.stringLit; }
    QString syntaxComment() const { return currentPreset().syntax.comment; }
    SyntaxPalette syntaxPalette() const { return currentPreset().syntax; }

    Q_INVOKABLE bool selectTheme(const QString &themeIdOrName);
    Q_INVOKABLE void cycleTheme();
    Q_INVOKABLE QString importThemeFile(const QString &filePathOrUrl);
    Q_INVOKABLE bool removeCustomTheme(const QString &themeId);
    Q_INVOKABLE void reloadThemes();

    static QString readAccent(const QString &path);
    static const QVector<ThemePreset> &builtinPresets();
    static QVector<ThemePreset> parseThemeJsonFile(const QString &filePath, QString *errorOut = nullptr);

signals:
    void changed();
    void themesChanged();
    void importStatusChanged();

private:
    const ThemePreset &currentPreset() const;
    void rebuildThemeList();
    bool buildOmarchyLivePreset(const QString &colorsTomlPath, ThemePreset *out) const;
    void reload();
    void refreshRounding();
    void loadSavedTheme();
    void saveTheme() const;
    void setImportError(const QString &err);

    QString m_directory;
    QString m_customThemesDir;
    QString m_omarchyAccent = "#007ACC";
    QString m_selectedThemeId = "duino-dark";
    QString m_lastImportError;
    QVector<ThemePreset> m_allThemes;
    int m_themeIndex = 0;

    QFileSystemWatcher m_watcher;
    QTimer m_debounce;
    QString m_hyprctl;
    int m_radius = 0;
    QProcess m_roundingProcess;
    QTimer m_roundingPoll;
    QTimer m_roundingTimeout;
};
