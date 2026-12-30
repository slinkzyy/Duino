#pragma once

#include <QFileSystemWatcher>
#include <QHash>
#include <QJsonObject>
#include <QObject>
#include <QProcess>
#include <QQuickTextDocument>
#include <QStringList>
#include <QTimer>
#include <QVariantList>
#include <QVariantMap>
#include <functional>

#include "plotter.h"

class DlangCompleter;
class DlangHighlighter;
class Theme;

struct TabBufferState {
    QString text;
    QString savedText;
    bool dirty = false;
    int cursorPos = 0;
    double scrollY = 0.0;
};

class Backend : public QObject {
    Q_OBJECT

    Q_PROPERTY(QString projectDir READ projectDir NOTIFY projectChanged)
    Q_PROPERTY(bool projectLoaded READ projectLoaded NOTIFY projectChanged)
    Q_PROPERTY(QString projectName READ projectName NOTIFY projectChanged)
    Q_PROPERTY(QString boardName READ boardName NOTIFY projectChanged)
    Q_PROPERTY(QString fqbn READ fqbn NOTIFY projectChanged)
    Q_PROPERTY(QString hardwareId READ hardwareId NOTIFY projectChanged)
    Q_PROPERTY(bool locked READ locked NOTIFY projectChanged)
    Q_PROPERTY(bool targetMatch READ targetMatch NOTIFY projectChanged)
    Q_PROPERTY(bool boardMismatch READ boardMismatch NOTIFY projectChanged)
    Q_PROPERTY(QString detectedHardwareId READ detectedHardwareId NOTIFY projectChanged)
    Q_PROPERTY(QString mac READ mac NOTIFY projectChanged)
    Q_PROPERTY(QString configFormat READ configFormat NOTIFY projectChanged)
    Q_PROPERTY(bool connected READ connected NOTIFY projectChanged)
    Q_PROPERTY(QString connectedPort READ connectedPort NOTIFY projectChanged)
    Q_PROPERTY(QString runtime READ runtime NOTIFY projectChanged)
    Q_PROPERTY(int baud READ baud NOTIFY projectChanged)

    Q_PROPERTY(QStringList projectFiles READ projectFiles NOTIFY filesChanged)
    Q_PROPERTY(QStringList userProjectFiles READ userProjectFiles NOTIFY filesChanged)
    Q_PROPERTY(QStringList libraryBridgeFiles READ libraryBridgeFiles NOTIFY filesChanged)
    Q_PROPERTY(QStringList openFiles READ openFiles NOTIFY openFilesChanged)
    Q_PROPERTY(QVariantList availableProjects READ availableProjects NOTIFY availableProjectsChanged)
    Q_PROPERTY(QString activeFile READ activeFile NOTIFY editorChanged)
    Q_PROPERTY(QString editorText READ editorText WRITE setEditorText NOTIFY editorChanged)
    Q_PROPERTY(bool editorDirty READ editorDirty NOTIFY editorChanged)

    Q_PROPERTY(QVariantList detectedBoards READ detectedBoards NOTIFY boardsChanged)
    Q_PROPERTY(QVariantList catalogBoards READ catalogBoards NOTIFY catalogChanged)
    Q_PROPERTY(QVariantList starterTemplates READ starterTemplates CONSTANT)
    Q_PROPERTY(QVariantList libraryResults READ libraryResults NOTIFY libraryResultsChanged)
    Q_PROPERTY(QVariantList installedLibraries READ installedLibraries NOTIFY installedLibrariesChanged)
    Q_PROPERTY(QVariantMap selectedLibraryCard READ selectedLibraryCard NOTIFY selectedLibraryCardChanged)
    Q_PROPERTY(bool libraryLoading READ libraryLoading NOTIFY libraryLoadingChanged)
    Q_PROPERTY(bool partitionOverflowPending READ partitionOverflowPending NOTIFY partitionOverflowChanged)
    Q_PROPERTY(QString partitionSuggestedFqbn READ partitionSuggestedFqbn NOTIFY partitionOverflowChanged)
    Q_PROPERTY(bool partitionOverflowWasFlash READ partitionOverflowWasFlash NOTIFY partitionOverflowChanged)
    Q_PROPERTY(QString homeDir READ homeDir CONSTANT)
    Q_PROPERTY(QString initError READ initError NOTIFY initErrorChanged)
    Q_PROPERTY(bool busy READ busy NOTIFY busyChanged)
    Q_PROPERTY(QString statusText READ statusText NOTIFY statusChanged)
    Q_PROPERTY(QString buildOutput READ buildOutput NOTIFY buildOutputChanged)
    Q_PROPERTY(QVariantList buildErrorLinks READ buildErrorLinks NOTIFY buildOutputChanged)
    Q_PROPERTY(bool hasGeneratedCode READ hasGeneratedCode NOTIFY buildOutputChanged)
    Q_PROPERTY(QVariantList editorDiagnostics READ editorDiagnostics NOTIFY diagnosticsChanged)
    Q_PROPERTY(int diagnosticCount READ diagnosticCount NOTIFY diagnosticsChanged)
    Q_PROPERTY(int flashPercent READ flashPercent NOTIFY buildOutputChanged)
    Q_PROPERTY(int ramPercent READ ramPercent NOTIFY buildOutputChanged)
    Q_PROPERTY(int flashBytes READ flashBytes NOTIFY buildOutputChanged)
    Q_PROPERTY(int flashMax READ flashMax NOTIFY buildOutputChanged)
    Q_PROPERTY(int ramBytes READ ramBytes NOTIFY buildOutputChanged)
    Q_PROPERTY(int ramMax READ ramMax NOTIFY buildOutputChanged)
    Q_PROPERTY(int progressPercent READ progressPercent NOTIFY progressChanged)

    Q_PROPERTY(bool monitorRunning READ monitorRunning NOTIFY monitorChanged)
    Q_PROPERTY(QString serialLog READ serialLog NOTIFY serialLogChanged)
    Q_PROPERTY(QString serialLineEnding READ serialLineEnding WRITE setSerialLineEnding NOTIFY serialPrefsChanged)
    Q_PROPERTY(bool serialInstantMode READ serialInstantMode WRITE setSerialInstantMode NOTIFY serialPrefsChanged)
    Q_PROPERTY(bool serialLocalEcho READ serialLocalEcho WRITE setSerialLocalEcho NOTIFY serialPrefsChanged)
    Q_PROPERTY(bool serialTimestamps READ serialTimestamps WRITE setSerialTimestamps NOTIFY serialPrefsChanged)
    Q_PROPERTY(PlotterEngine *plotter READ plotter CONSTANT)

public:
    explicit Backend(const QString &initialDir = {}, QObject *parent = nullptr);
    ~Backend() override;

    QString projectDir() const { return m_projectDir; }
    bool projectLoaded() const { return m_projectLoaded; }
    QString projectName() const { return m_projectName; }
    QString boardName() const { return m_boardName; }
    QString fqbn() const { return m_fqbn; }
    QString hardwareId() const { return m_hardwareId; }
    bool locked() const { return m_locked; }
    bool targetMatch() const { return m_targetMatch; }
    bool boardMismatch() const { return m_boardMismatch; }
    QString detectedHardwareId() const { return m_detectedHardwareId; }
    QString mac() const { return m_mac; }
    QString configFormat() const { return m_configFormat; }
    bool connected() const { return m_connected; }
    QString connectedPort() const { return m_connectedPort; }
    QString runtime() const { return m_runtime; }
    int baud() const { return m_baud; }

    QStringList projectFiles() const { return m_projectFiles; }
    QStringList userProjectFiles() const;
    QStringList libraryBridgeFiles() const;
    QStringList openFiles() const { return m_openFiles; }
    QVariantList availableProjects() const { return m_availableProjects; }
    QString activeFile() const { return m_activeFile; }
    QString editorText() const { return m_editorText; }
    bool editorDirty() const { return m_editorDirty; }

    QVariantList detectedBoards() const { return m_detectedBoards; }
    QVariantList catalogBoards() const { return m_catalogBoards; }
    QVariantList starterTemplates() const;
    QVariantList libraryResults() const { return m_libraryResults; }
    QVariantList installedLibraries() const { return m_installedLibraries; }
    QVariantMap selectedLibraryCard() const { return m_selectedLibraryCard; }
    bool libraryLoading() const { return m_libraryLoading; }
    bool partitionOverflowPending() const { return m_partitionOverflowPending; }
    QString partitionSuggestedFqbn() const { return m_partitionSuggestedFqbn; }
    bool partitionOverflowWasFlash() const { return m_partitionOverflowWasFlash; }
    QString homeDir() const;
    QString initError() const { return m_initError; }
    bool busy() const { return m_busy; }
    QString statusText() const { return m_statusText; }
    QString buildOutput() const { return m_buildOutput; }
    QVariantList buildErrorLinks() const;
    bool hasGeneratedCode() const;
    QVariantList editorDiagnostics() const { return m_editorDiagnostics; }
    int diagnosticCount() const { return m_editorDiagnostics.size(); }
    int flashPercent() const { return m_flashPercent; }
    int ramPercent() const { return m_ramPercent; }
    int flashBytes() const { return m_flashBytes; }
    int flashMax() const { return m_flashMax; }
    int ramBytes() const { return m_ramBytes; }
    int ramMax() const { return m_ramMax; }
    int progressPercent() const { return m_progressPercent; }

    bool monitorRunning() const { return m_monitorRunning; }
    QString serialLog() const { return m_serialLog; }
    QString serialLineEnding() const { return m_serialLineEnding; }
    void setSerialLineEnding(const QString &mode);
    bool serialInstantMode() const { return m_serialInstantMode; }
    void setSerialInstantMode(bool enabled);
    bool serialLocalEcho() const { return m_serialLocalEcho; }
    void setSerialLocalEcho(bool enabled);
    bool serialTimestamps() const { return m_serialTimestamps; }
    void setSerialTimestamps(bool enabled);
    PlotterEngine *plotter() const { return m_plotter; }

    Q_INVOKABLE void openProject(const QString &dir);
    Q_INVOKABLE void refreshStatus(bool quick = true);
    Q_INVOKABLE void detectBoards(bool quick = false);
    Q_INVOKABLE void searchBoardCatalog(const QString &query);
    Q_INVOKABLE void createProject(const QString &dirPath, const QString &name,
                                   const QString &port, const QString &hardwareId,
                                   const QString &fqbn, const QString &boardName,
                                   const QString &exampleSlug = {}, bool tldrMode = false);
    Q_INVOKABLE void clearInitError();
    Q_INVOKABLE void openFile(const QString &relPath);
    Q_INVOKABLE void closeTab(const QString &relPath);
    Q_INVOKABLE void saveTabViewState(int cursorPos, double scrollY);
    Q_INVOKABLE int activeTabCursorPos() const;
    Q_INVOKABLE double activeTabScrollY() const;
    Q_INVOKABLE bool isFileDirty(const QString &relPath) const;
    Q_INVOKABLE bool createProjectFile(const QString &relPath);
    Q_INVOKABLE bool deleteProjectFile(const QString &relPath);
    Q_INVOKABLE void setProjectBaud(int baud);
    Q_INVOKABLE QVariantMap parseCompilerErrorLine(const QString &lineText) const;
    Q_INVOKABLE QString diagnosticMessageForLine(int lineNum) const;
    Q_INVOKABLE void openGeneratedCode();
    Q_INVOKABLE void openDocs(const QString &anchor = {});
    Q_INVOKABLE QVariantMap symbolInfoAt(const QString &bufferText, int cursorPos) const;
    Q_INVOKABLE QVariantMap findDefinition(const QString &bufferText, int cursorPos) const;
    Q_INVOKABLE QVariantList documentOutline(const QString &bufferText) const;
    Q_INVOKABLE QString saveSerialLogToFile();
    Q_INVOKABLE void reloadActiveFile(bool force = true);
    Q_INVOKABLE void refreshProjectFiles(bool forceReloadEditor = false);
    Q_INVOKABLE void setEditorText(const QString &text);
    Q_INVOKABLE bool saveActiveFile();
    Q_INVOKABLE void saveAllDirtyTabs();

    Q_INVOKABLE void buildProject();
    Q_INVOKABLE void runHostTests();
    Q_INVOKABLE void runHostSimulation(int steps = 5);
    Q_INVOKABLE void runSizeAnalysis();
    Q_INVOKABLE void formatActiveFile();
    Q_INVOKABLE void exportProject();
    Q_INVOKABLE void cancelOperation();
    Q_INVOKABLE void requestFlash();
    Q_INVOKABLE void confirmSwitchHugeAppPartition();
    Q_INVOKABLE void dismissPartitionOverflow();
    Q_INVOKABLE void lockBoard(const QString &idOrPort = {});
    Q_INVOKABLE void unlockBoard();

    Q_INVOKABLE void searchLibraries(const QString &query = {}, const QString &category = {});
    Q_INVOKABLE void refreshInstalledLibraries();
    Q_INVOKABLE void openLibraryCard(const QString &nameOrSlug);
    Q_INVOKABLE void closeLibraryCard();
    Q_INVOKABLE void addLibrary(const QString &nameOrSlug, bool loadExample = false, bool tldrMode = false);
    Q_INVOKABLE void removeLibrary(const QString &nameOrSlug);
    Q_INVOKABLE void copyToClipboard(const QString &text);

    Q_INVOKABLE void toggleMonitor();
    Q_INVOKABLE void startMonitor();
    Q_INVOKABLE void stopMonitor();
    Q_INVOKABLE void sendSerialLine(const QString &text);
    Q_INVOKABLE void sendSerialChar(const QString &text);
    Q_INVOKABLE void cycleSerialLineEnding();
    Q_INVOKABLE void exportPlotCsv();
    Q_INVOKABLE void clearSerialLog();
    Q_INVOKABLE void clearBuildOutput();
    Q_INVOKABLE void scanAvailableProjects();
    Q_INVOKABLE void openInExternalEditor();
    Q_INVOKABLE void attachHighlighter(QQuickTextDocument *doc);
    Q_INVOKABLE void attachExampleHighlighter(QQuickTextDocument *doc);
    Q_INVOKABLE void bindTheme(Theme *theme);
    Q_INVOKABLE QVariantList requestCompletions(const QString &bufferText, int cursorPos, bool manual = false);

signals:
    void projectChanged();
    void filesChanged();
    void openFilesChanged();
    void availableProjectsChanged();
    void editorChanged();
    void boardsChanged();
    void catalogChanged();
    void libraryResultsChanged();
    void installedLibrariesChanged();
    void selectedLibraryCardChanged();
    void libraryLoadingChanged();
    void partitionOverflowChanged();
    void initErrorChanged();
    void projectCreated(const QString &dirPath);
    void busyChanged();
    void statusChanged();
    void buildOutputChanged();
    void diagnosticsChanged();
    void progressChanged();
    void monitorChanged();
    void serialPrefsChanged();
    void serialLogChanged();
    void serialChunkAppended(const QString &chunk);
    void serialLogTrimmed(int charsRemoved);
    void serialLogCleared();

private:
    QString findDuinoBin() const;
    static bool dirHasDuinoConfig(const QString &dirPath);
    void appendSerialChunk(const QString &chunk);
    void scanProjectFiles();
    void updateFileWatcher();
    void applyStatusJson(const QJsonObject &obj, bool fromPoll);
    void applyResourcesJson(const QJsonObject &obj);
    void parseUsageStats(const QString &log);
    void handleCliStderrChunk(const QString &chunk);
    void pollUsbConnection();
    void invalidatePoll();
    void scheduleLiveLint();
    void runLiveLint();
    void runCliJson(const QString &opName, const QStringList &args,
                    std::function<void(int exitCode, const QByteArray &stdoutData, const QByteArray &stderrData)> onDone,
                    bool streamStderrToBuild = false);

    QString m_duinoBin;
    QString m_projectDir;
    bool m_projectLoaded = false;
    QString m_projectName;
    QString m_boardName;
    QString m_fqbn;
    QString m_hardwareId;
    bool m_locked = false;
    bool m_targetMatch = false;
    bool m_boardMismatch = false;
    QString m_detectedHardwareId;
    QString m_mac;
    QString m_configFormat;
    bool m_connected = false;
    QString m_connectedPort;
    QString m_runtime;
    int m_baud = 115200;

    QStringList m_projectFiles;
    QStringList m_openFiles;
    QHash<QString, TabBufferState> m_tabBuffers;
    QVariantList m_availableProjects;
    QString m_activeFile;
    QString m_editorText;
    QString m_savedEditorText;
    bool m_editorDirty = false;
    QString m_runtimeDir;
    QVariantList m_editorDiagnostics;
    QProcess m_lintProcess;
    QTimer m_lintTimer;
    quint64 m_lintGeneration = 0;
    quint64 m_inFlightLintGen = 0;

    QVariantList m_detectedBoards;
    QVariantList m_catalogBoards;
    QVariantList m_libraryResults;
    QVariantList m_installedLibraries;
    QVariantMap m_selectedLibraryCard;
    bool m_libraryLoading = false;
    QProcess m_libSearchProcess;
    QProcess m_libListProcess;
    QProcess m_libInfoProcess;
    bool m_partitionOverflowPending = false;
    QString m_partitionSuggestedFqbn;
    bool m_partitionOverflowWasFlash = false;
    QString m_initError;
    bool m_busy = false;
    QString m_statusText = "Ready";
    QString m_buildOutput;
    int m_flashPercent = -1;
    int m_ramPercent = -1;
    int m_flashBytes = -1;
    int m_flashMax = -1;
    int m_ramBytes = -1;
    int m_ramMax = -1;
    int m_progressPercent = -1;
    bool m_streamStderrToBuild = false;
    bool m_inUploadStage = false;

    QProcess m_cliProcess;
    QProcess m_pollProcess;
    QProcess m_monitorProcess;
    QTimer m_pollTimer;
    QFileSystemWatcher m_fileWatcher;
    quint64 m_pollGeneration = 0;
    quint64 m_inFlightPollGeneration = 0;
    quint64 m_libSearchGeneration = 0;
    quint64 m_inFlightLibSearchGen = 0;
    bool m_monitorRunning = false;
    bool m_resumeMonitorAfterFlash = false;
    QString m_serialLog;
    QString m_serialLineEnding = "LF";
    bool m_serialInstantMode = false;
    bool m_serialLocalEcho = true;
    bool m_serialTimestamps = false;
    PlotterEngine *m_plotter = nullptr;

    DlangHighlighter *m_highlighter = nullptr;
    DlangHighlighter *m_exampleHighlighter = nullptr;
    Theme *m_theme = nullptr;
    DlangCompleter *m_completer = nullptr;
};
