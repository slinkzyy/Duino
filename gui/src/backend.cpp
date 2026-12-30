#include "backend.h"
#include "completer.h"
#include "highlighter.h"
#include "plotter.h"
#include "theme.h"

#include <QClipboard>
#include <QDateTime>
#include <QDir>
#include <QDirIterator>
#include <QFile>
#include <QFileInfo>
#include <QGuiApplication>
#include <QJsonArray>
#include <QJsonDocument>
#include <QJsonObject>
#include <QRegularExpression>
#include <QSaveFile>
#include <QSet>
#include <QSettings>
#include <QStandardPaths>
#include <QVariantMap>

Backend::Backend(const QString &initialDir, QObject *parent) : QObject(parent) {
    m_plotter = new PlotterEngine(this);
    {
        QSettings prefs("Duino", "duino-gui");
        const QString savedEnding = prefs.value("serial/lineEnding", "LF").toString();
        if (savedEnding == "LF" || savedEnding == "CRLF" || savedEnding == "CR" || savedEnding == "NONE") {
            m_serialLineEnding = savedEnding;
        }
        m_serialInstantMode = prefs.value("serial/instantMode", false).toBool();
        m_serialLocalEcho = prefs.value("serial/localEcho", true).toBool();
        m_serialTimestamps = prefs.value("serial/timestamps", false).toBool();
    }

    m_duinoBin = findDuinoBin();
    QString runtimePath = QFileInfo(m_duinoBin).dir().filePath("../runtime/duino.d");
    if (!QFileInfo::exists(runtimePath)) {
        const QString envHome = qEnvironmentVariable("DUINO_HOME");
        if (!envHome.isEmpty() && QFileInfo::exists(envHome + "/runtime/duino.d")) {
            runtimePath = envHome + "/runtime/duino.d";
        } else if (QFileInfo::exists("/usr/share/duino/runtime/duino.d")) {
            runtimePath = "/usr/share/duino/runtime/duino.d";
        } else {
            runtimePath = QDir::homePath() + "/Projects/Duino/runtime/duino.d";
        }
    } else {
        runtimePath = QFileInfo(runtimePath).canonicalFilePath();
    }
    m_runtimeDir = QFileInfo(runtimePath).absolutePath();
    m_completer = new DlangCompleter(runtimePath, this);

    m_lintTimer.setInterval(550);
    m_lintTimer.setSingleShot(true);
    connect(&m_lintTimer, &QTimer::timeout, this, &Backend::runLiveLint);
    connect(&m_lintProcess, &QProcess::finished, this, [this](int, QProcess::ExitStatus) {
        if (m_inFlightLintGen != m_lintGeneration) return;
        const QString rawOut = QString::fromUtf8(m_lintProcess.readAllStandardOutput()) + "\n" +
                               QString::fromUtf8(m_lintProcess.readAllStandardError());
        QVariantList diags;
        static const QRegularExpression ldcDiagRe(R"(([^\s:(]+\.d)\((\d+)(?:,(\d+))?\)\s*:\s*(Error|Warning|Deprecation)\s*:\s*(.+))");
        const QString activeBase = QFileInfo(m_activeFile).fileName();
        QSet<QString> seen;
        for (const QString &line : rawOut.split('\n', Qt::SkipEmptyParts)) {
            const auto m = ldcDiagRe.match(line.trimmed());
            if (!m.hasMatch()) continue;
            const QString filePart = QFileInfo(m.captured(1)).fileName();
            if (filePart != "lint_active.d" && filePart != activeBase) continue;
            const int ln = m.captured(2).toInt();
            const int col = m.captured(3).isEmpty() ? 1 : m.captured(3).toInt();
            const QString sev = m.captured(4);
            const QString msg = m.captured(5).trimmed();
            const QString key = QString("%1:%2:%3").arg(ln).arg(sev, msg);
            if (seen.contains(key)) continue;
            seen.insert(key);
            QVariantMap d;
            d["line"] = ln;
            d["col"] = col;
            d["severity"] = sev.toLower();
            d["message"] = msg;
            diags.append(d);
            if (diags.size() >= 30) break;
        }
        if (diags != m_editorDiagnostics) {
            m_editorDiagnostics = diags;
            emit diagnosticsChanged();
        }
    });

    connect(&m_monitorProcess, &QProcess::readyReadStandardOutput, this, [this] {
        const QString chunk = QString::fromUtf8(m_monitorProcess.readAllStandardOutput());
        appendSerialChunk(chunk);
        if (m_plotter) m_plotter->feedSerialChunk(chunk);
    });
    connect(&m_monitorProcess, &QProcess::readyReadStandardError, this, [this] {
        appendSerialChunk(QString::fromUtf8(m_monitorProcess.readAllStandardError()));
    });
    connect(&m_monitorProcess, &QProcess::finished, this, [this](int, QProcess::ExitStatus) {
        if (m_monitorRunning) {
            m_monitorRunning = false;
            emit monitorChanged();
        }
    });

    connect(&m_pollProcess, &QProcess::finished, this, [this](int code, QProcess::ExitStatus) {
        if (m_inFlightPollGeneration != m_pollGeneration) return;
        if (code != 0 || m_pollProcess.workingDirectory() != m_projectDir || !m_projectLoaded) return;
        const QJsonObject obj = QJsonDocument::fromJson(m_pollProcess.readAllStandardOutput()).object();
        if (!obj.value("loaded").toBool(false)) return;
        applyStatusJson(obj, true);
    });

    connect(&m_libSearchProcess, &QProcess::finished, this, [this](int code, QProcess::ExitStatus status) {
        if (m_inFlightLibSearchGen != m_libSearchGeneration) return;
        m_libraryLoading = false;
        emit libraryLoadingChanged();
        if (status != QProcess::NormalExit || code != 0) return;
        const QJsonObject obj = QJsonDocument::fromJson(m_libSearchProcess.readAllStandardOutput()).object();
        const QJsonArray arr = obj.value("results").toArray();
        QVariantList list;
        list.reserve(arr.size());
        for (const QJsonValue &val : arr) {
            list.append(val.toObject().toVariantMap());
        }
        m_libraryResults = list;
        emit libraryResultsChanged();
    });

    connect(&m_libListProcess, &QProcess::finished, this, [this](int code, QProcess::ExitStatus) {
        if (code != 0) return;
        const QJsonObject obj = QJsonDocument::fromJson(m_libListProcess.readAllStandardOutput()).object();
        const QJsonArray arr = obj.value("libraries").toArray();
        QVariantList list;
        list.reserve(arr.size());
        for (const QJsonValue &val : arr) {
            list.append(val.toObject().toVariantMap());
        }
        m_installedLibraries = list;
        emit installedLibrariesChanged();
    });

    connect(&m_libInfoProcess, &QProcess::finished, this, [this](int code, QProcess::ExitStatus) {
        m_libraryLoading = false;
        emit libraryLoadingChanged();
        if (code != 0) return;
        const QJsonObject obj = QJsonDocument::fromJson(m_libInfoProcess.readAllStandardOutput()).object();
        if (!obj.value("ok").toBool(false)) return;
        m_selectedLibraryCard = obj.toVariantMap();
        emit selectedLibraryCardChanged();
    });

    m_pollTimer.setInterval(1500);
    connect(&m_pollTimer, &QTimer::timeout, this, &Backend::pollUsbConnection);
    m_pollTimer.start();

    connect(&m_fileWatcher, &QFileSystemWatcher::fileChanged, this, [this](const QString &) {
        reloadActiveFile(false);
        updateFileWatcher();
    });
    connect(&m_fileWatcher, &QFileSystemWatcher::directoryChanged, this, [this](const QString &) {
        refreshProjectFiles(false);
    });

    scanAvailableProjects();

    QString startDir = initialDir;
    if (startDir.isEmpty()) {
        if (dirHasDuinoConfig(QDir::currentPath())) {
            startDir = QDir::currentPath();
        } else if (!m_availableProjects.isEmpty()) {
            startDir = m_availableProjects.first().toMap().value("path").toString();
        } else {
            startDir = QDir::homePath();
        }
    }
    openProject(startDir);
}

Backend::~Backend() {
    saveAllDirtyTabs();
    if (m_monitorProcess.state() != QProcess::NotRunning) {
        m_monitorProcess.terminate();
        if (!m_monitorProcess.waitForFinished(500)) {
            m_monitorProcess.kill();
        }
    }
    if (m_cliProcess.state() != QProcess::NotRunning) {
        m_cliProcess.kill();
        m_cliProcess.waitForFinished(500);
    }
    if (m_pollProcess.state() != QProcess::NotRunning) {
        m_pollProcess.kill();
        m_pollProcess.waitForFinished(500);
    }
    for (QProcess *p : {&m_libSearchProcess, &m_libListProcess, &m_libInfoProcess, &m_lintProcess}) {
        if (p->state() != QProcess::NotRunning) {
            p->kill();
            p->waitForFinished(300);
        }
    }
}

void Backend::invalidatePoll() {
    ++m_pollGeneration;
    if (m_pollProcess.state() != QProcess::NotRunning) {
        m_pollProcess.kill();
    }
}

void Backend::pollUsbConnection() {
    if (!m_projectLoaded || m_busy) return;
    if (m_pollProcess.state() != QProcess::NotRunning) return;
    m_inFlightPollGeneration = m_pollGeneration;
    m_pollProcess.setWorkingDirectory(m_projectDir);
    m_pollProcess.start(m_duinoBin, {"status", "--json", "--quick"});
}

QString Backend::findDuinoBin() const {
    const QString appSib = QFileInfo(QCoreApplication::applicationFilePath()).dir().filePath("../../bin/duino");
    if (QFileInfo::exists(appSib)) return QFileInfo(appSib).canonicalFilePath();
    const QString inPath = QStandardPaths::findExecutable("duino");
    if (!inPath.isEmpty()) return inPath;
    const QString homeRepo = QDir::homePath() + "/Projects/Duino/bin/duino";
    return QFileInfo::exists(homeRepo) ? homeRepo : QStringLiteral("duino");
}

bool Backend::dirHasDuinoConfig(const QString &dirPath) {
    if (QFileInfo::exists(dirPath + "/duino.sdl") || QFileInfo::exists(dirPath + "/duino.json")) {
        return true;
    }

    auto fileHasDuinoTag = [](const QString &absPath) -> bool {
        QFile f(absPath);
        if (f.open(QIODevice::ReadOnly)) {
            const QByteArray head = f.read(65536);
            if (head.toLower().contains("@duino:")) {
                return true;
            }
        }
        return false;
    };

    static const QStringList inlineCandidates{"source/sketch.d", "source/app.d", "sketch.d", "app.d"};
    QSet<QString> checked;
    for (const QString &rel : inlineCandidates) {
        const QString abs = dirPath + "/" + rel;
        checked.insert(QFileInfo(abs).absoluteFilePath());
        if (QFileInfo::exists(abs) && fileHasDuinoTag(abs)) {
            return true;
        }
    }

    const QDir srcDir(dirPath + "/source");
    if (srcDir.exists()) {
        for (const QFileInfo &fi : srcDir.entryInfoList(QStringList{"*.d"}, QDir::Files, QDir::Name)) {
            const QString abs = fi.absoluteFilePath();
            if (checked.contains(abs)) continue;
            checked.insert(abs);
            if (fileHasDuinoTag(abs)) {
                return true;
            }
        }
    }

    const QDir rootDir(dirPath);
    if (rootDir.exists()) {
        for (const QFileInfo &fi : rootDir.entryInfoList(QStringList{"*.d"}, QDir::Files, QDir::Name)) {
            const QString abs = fi.absoluteFilePath();
            if (checked.contains(abs)) continue;
            checked.insert(abs);
            if (fileHasDuinoTag(abs)) {
                return true;
            }
        }
    }

    return false;
}

void Backend::scanAvailableProjects() {
    QVariantList found;
    auto checkDir = [&found](const QString &dirPath) {
        if (!dirHasDuinoConfig(dirPath)) return;
        QVariantMap item;
        item["name"] = QFileInfo(dirPath).fileName();
        item["path"] = dirPath;
        found.append(item);
    };

    checkDir(QDir::currentPath());
    QDir home(QDir::homePath());
    for (const QFileInfo &entry : home.entryInfoList(QDir::Dirs | QDir::NoDotAndDotDot, QDir::Time)) {
        if (entry.filePath() != QDir::currentPath()) {
            checkDir(entry.filePath());
        }
    }
    m_availableProjects = found;
    emit availableProjectsChanged();
}

void Backend::openProject(const QString &dir) {
    if (dir.isEmpty()) return;
    saveAllDirtyTabs();
    invalidatePoll();
    stopMonitor();
    if (m_plotter) m_plotter->clear();
    m_projectDir = QDir(dir).absolutePath();
    m_projectLoaded = dirHasDuinoConfig(m_projectDir);
    m_activeFile.clear();
    m_openFiles.clear();
    m_tabBuffers.clear();
    m_editorDiagnostics.clear();
    m_editorText.clear();
    m_savedEditorText.clear();
    m_editorDirty = false;
    m_flashPercent = -1;
    m_ramPercent = -1;
    m_flashBytes = -1;
    m_flashMax = -1;
    m_ramBytes = -1;
    m_ramMax = -1;
    m_locked = false;
    m_targetMatch = false;
    m_boardMismatch = false;
    m_detectedHardwareId.clear();
    m_mac.clear();
    m_configFormat.clear();
    m_installedLibraries.clear();
    if (m_partitionOverflowPending) {
        m_partitionOverflowPending = false;
        m_partitionSuggestedFqbn.clear();
        m_partitionOverflowWasFlash = false;
        emit partitionOverflowChanged();
    }

    scanProjectFiles();
    emit projectChanged();
    emit openFilesChanged();
    emit installedLibrariesChanged();
    emit editorChanged();
    emit diagnosticsChanged();
    emit buildOutputChanged();

    if (m_projectFiles.contains("source/sketch.d")) {
        openFile("source/sketch.d");
    } else if (m_projectFiles.contains("source/app.d")) {
        openFile("source/app.d");
    } else if (m_projectFiles.contains("sketch.d")) {
        openFile("sketch.d");
    } else if (!m_projectFiles.isEmpty()) {
        openFile(m_projectFiles.first());
    } else {
        updateFileWatcher();
    }

    refreshStatus(true);
    if (m_projectLoaded) {
        refreshInstalledLibraries();
    }
}

static bool isLibraryBridgeFile(const QString &relPath) {
    const QString fileName = QFileInfo(relPath).fileName();
    return fileName.startsWith("lib_") &&
           (fileName.endsWith(".d") || fileName.endsWith("_bridge.cpp") || fileName.endsWith("_bridge.c"));
}

QStringList Backend::userProjectFiles() const {
    QStringList out;
    for (const QString &f : m_projectFiles) {
        if (!isLibraryBridgeFile(f)) out << f;
    }
    return out;
}

QStringList Backend::libraryBridgeFiles() const {
    QStringList out;
    for (const QString &f : m_projectFiles) {
        if (isLibraryBridgeFile(f)) out << f;
    }
    return out;
}

void Backend::scanProjectFiles() {
    QStringList files;
    if (QFileInfo::exists(m_projectDir + "/duino.sdl")) {
        files << "duino.sdl";
    }
    if (QFileInfo::exists(m_projectDir + "/duino.json")) {
        files << "duino.json";
    }
    const QDir sourceDir(m_projectDir + "/source");
    if (sourceDir.exists()) {
        QDirIterator it(sourceDir.absolutePath(), QStringList{"*.d", "*.h", "*.c", "*.cpp"},
                        QDir::Files, QDirIterator::Subdirectories);
        while (it.hasNext()) {
            it.next();
            files << QDir(m_projectDir).relativeFilePath(it.filePath());
        }
    }
    const QDir rootDir(m_projectDir);
    for (const QFileInfo &fi : rootDir.entryInfoList(QStringList{"*.d"}, QDir::Files)) {
        const QString rel = fi.fileName();
        if (!files.contains(rel)) {
            files << rel;
        }
    }
    files.sort();
    if (files.removeOne("source/app.d")) {
        files.prepend("source/app.d");
    }
    if (files.removeOne("sketch.d")) {
        files.prepend("sketch.d");
    }
    // Put source/sketch.d first if present for quick opening
    if (files.removeOne("source/sketch.d")) {
        files.prepend("source/sketch.d");
    }
    m_projectFiles = files;
    if (m_completer && m_projectLoaded) {
        m_completer->indexProjectFiles(m_projectDir);
    }
    emit filesChanged();
}

void Backend::updateFileWatcher() {
    const QStringList oldDirs = m_fileWatcher.directories();
    if (!oldDirs.isEmpty()) m_fileWatcher.removePaths(oldDirs);
    const QStringList oldFiles = m_fileWatcher.files();
    if (!oldFiles.isEmpty()) m_fileWatcher.removePaths(oldFiles);

    if (!m_projectLoaded || m_projectDir.isEmpty()) return;
    if (QFileInfo::exists(m_projectDir)) {
        m_fileWatcher.addPath(m_projectDir);
    }
    if (QFileInfo::exists(m_projectDir + "/source")) {
        m_fileWatcher.addPath(m_projectDir + "/source");
    }
    if (!m_activeFile.isEmpty() && QFileInfo::exists(m_projectDir + "/" + m_activeFile)) {
        m_fileWatcher.addPath(m_projectDir + "/" + m_activeFile);
    }
}

void Backend::saveTabViewState(int cursorPos, double scrollY) {
    if (m_activeFile.isEmpty()) return;
    TabBufferState &st = m_tabBuffers[m_activeFile];
    st.text = m_editorText;
    st.savedText = m_savedEditorText;
    st.dirty = m_editorDirty;
    st.cursorPos = qMax(0, cursorPos);
    st.scrollY = qMax(0.0, scrollY);
}

int Backend::activeTabCursorPos() const {
    return m_tabBuffers.value(m_activeFile).cursorPos;
}

double Backend::activeTabScrollY() const {
    return m_tabBuffers.value(m_activeFile).scrollY;
}

bool Backend::isFileDirty(const QString &relPath) const {
    if (relPath == m_activeFile) return m_editorDirty;
    return m_tabBuffers.value(relPath).dirty;
}

void Backend::saveAllDirtyTabs() {
    if (m_editorDirty && !m_activeFile.isEmpty()) {
        saveActiveFile();
    }
    for (auto it = m_tabBuffers.begin(); it != m_tabBuffers.end(); ++it) {
        if (!it.value().dirty || it.key() == m_activeFile) continue;
        QSaveFile f(m_projectDir + "/" + it.key());
        if (f.open(QIODevice::WriteOnly)) {
            f.write(it.value().text.toUtf8());
            if (f.commit()) {
                it.value().savedText = it.value().text;
                it.value().dirty = false;
            }
        }
    }
}

void Backend::openFile(const QString &relPath) {
    if (relPath.isEmpty()) return;
    if (relPath == m_activeFile && !m_editorText.isEmpty()) {
        if (!m_openFiles.contains(relPath)) {
            m_openFiles.append(relPath);
            emit openFilesChanged();
        }
        return;
    }
    if (!m_activeFile.isEmpty()) {
        TabBufferState &prev = m_tabBuffers[m_activeFile];
        prev.text = m_editorText;
        prev.savedText = m_savedEditorText;
        prev.dirty = m_editorDirty;
    }

    if (m_tabBuffers.contains(relPath)) {
        const TabBufferState cached = m_tabBuffers.value(relPath);
        m_activeFile = relPath;
        if (!m_openFiles.contains(relPath)) {
            m_openFiles.append(relPath);
            emit openFilesChanged();
        }
        if (m_highlighter) {
            m_highlighter->setFileMode(m_activeFile);
        }
        m_editorText = cached.text;
        m_savedEditorText = cached.savedText;
        m_editorDirty = cached.dirty;
        updateFileWatcher();
        emit editorChanged();
        scheduleLiveLint();
        return;
    }

    QFile file(m_projectDir + "/" + relPath);
    if (!file.open(QIODevice::ReadOnly)) return;
    m_activeFile = relPath;
    if (!m_openFiles.contains(relPath)) {
        m_openFiles.append(relPath);
        emit openFilesChanged();
    }
    if (m_highlighter) {
        m_highlighter->setFileMode(m_activeFile);
    }
    m_editorText = QString::fromUtf8(file.readAll());
    m_savedEditorText = m_editorText;
    m_editorDirty = false;
    m_tabBuffers[m_activeFile] = {m_editorText, m_savedEditorText, false, 0, 0.0};
    updateFileWatcher();
    emit editorChanged();
    scheduleLiveLint();
}

void Backend::closeTab(const QString &relPath) {
    const int idx = m_openFiles.indexOf(relPath);
    if (idx < 0) return;
    if (relPath == m_activeFile && m_editorDirty) {
        saveActiveFile();
    } else if (m_tabBuffers.value(relPath).dirty) {
        QSaveFile f(m_projectDir + "/" + relPath);
        if (f.open(QIODevice::WriteOnly)) {
            f.write(m_tabBuffers.value(relPath).text.toUtf8());
            f.commit();
        }
    }
    m_tabBuffers.remove(relPath);
    m_openFiles.removeAt(idx);
    emit openFilesChanged();

    if (relPath == m_activeFile) {
        if (!m_openFiles.isEmpty()) {
            const int nextIdx = qMin(idx, static_cast<int>(m_openFiles.size()) - 1);
            m_activeFile.clear();
            m_editorText.clear();
            openFile(m_openFiles[nextIdx]);
        } else {
            m_activeFile.clear();
            m_editorText.clear();
            m_savedEditorText.clear();
            m_editorDirty = false;
            m_editorDiagnostics.clear();
            updateFileWatcher();
            emit editorChanged();
            emit diagnosticsChanged();
        }
    }
}

bool Backend::createProjectFile(const QString &rawName) {
    if (!m_projectLoaded || m_projectDir.isEmpty()) return false;
    QString clean = rawName.trimmed();
    clean.replace('\\', '/');
    while (clean.startsWith('/')) clean.remove(0, 1);
    if (clean.isEmpty() || clean.contains("..")) {
        m_statusText = tr("Invalid file name");
        emit statusChanged();
        return false;
    }
    if (!clean.contains('/') && clean != "duino.sdl" && clean != "duino.json") {
        if (!clean.contains('.')) clean += ".d";
        clean = "source/" + clean;
    }

    const QString absPath = m_projectDir + "/" + clean;
    if (QFileInfo::exists(absPath)) {
        openFile(clean);
        m_statusText = tr("Opened existing file %1").arg(clean);
        emit statusChanged();
        return true;
    }

    QDir().mkpath(QFileInfo(absPath).absolutePath());
    QSaveFile f(absPath);
    if (!f.open(QIODevice::WriteOnly)) {
        m_statusText = tr("Could not create %1").arg(clean);
        emit statusChanged();
        return false;
    }

    if (clean.endsWith(".d", Qt::CaseInsensitive)) {
        QString modName = QFileInfo(clean).baseName();
        modName.replace(QRegularExpression("[^A-Za-z0-9_]"), "_");
        if (modName.isEmpty() || modName[0].isDigit()) modName.prepend("mod_");
        const QString starter = QString("module %1;\n\nimport duino;\n\n@nogc nothrow:\n\n").arg(modName);
        f.write(starter.toUtf8());
    }
    if (!f.commit()) {
        m_statusText = tr("Failed to save %1").arg(clean);
        emit statusChanged();
        return false;
    }

    scanProjectFiles();
    openFile(clean);
    m_statusText = tr("Created %1").arg(clean);
    emit statusChanged();
    return true;
}

bool Backend::deleteProjectFile(const QString &relPath) {
    if (!m_projectLoaded || m_projectDir.isEmpty() || relPath.isEmpty()) return false;
    if (relPath == "duino.sdl" || relPath == "duino.json" || relPath == "source/sketch.d" || relPath.contains("..")) {
        m_statusText = tr("Protected project file cannot be deleted: %1").arg(relPath);
        emit statusChanged();
        return false;
    }
    const QString absPath = m_projectDir + "/" + relPath;
    if (!QFileInfo::exists(absPath)) return false;
    if (!QFile::remove(absPath)) {
        m_statusText = tr("Failed to delete %1").arg(relPath);
        emit statusChanged();
        return false;
    }
    closeTab(relPath);
    scanProjectFiles();
    m_statusText = tr("Deleted %1").arg(relPath);
    emit statusChanged();
    return true;
}

void Backend::setProjectBaud(int newBaud) {
    if (!m_projectLoaded || m_projectDir.isEmpty() || newBaud <= 0) return;
    saveAllDirtyTabs();

    QProcess proc;
    proc.setWorkingDirectory(m_projectDir);
    proc.start(m_duinoBin, {"set-baud", QString::number(newBaud), "--json"});
    bool updated = false;
    if (proc.waitForFinished(3000) && proc.exitCode() == 0) {
        const QJsonObject obj = QJsonDocument::fromJson(proc.readAllStandardOutput()).object();
        updated = obj.value("ok").toBool(false);
    }

    if (updated) {
        m_baud = newBaud;
        emit projectChanged();
        if (m_activeFile == "duino.sdl" || m_activeFile == "duino.json" || m_configFormat.contains("inline")) {
            reloadActiveFile(true);
        }
        if (m_monitorRunning) {
            stopMonitor();
            startMonitor();
        }
        m_statusText = tr("Serial baud rate set to %1").arg(newBaud);
        emit statusChanged();
    }
}

QVariantMap Backend::parseCompilerErrorLine(const QString &lineText) const {
    QVariantMap res;
    if (lineText.isEmpty() || m_projectDir.isEmpty()) return res;

    // Match LDC Dlang errors `path/file.d(line,col): Error:` or GCC/Clang `path/file.cpp:line:col: error:`
    static const QRegularExpression ldcRe(R"(([^\s:]+\.d)\((\d+)(?:,(\d+))?\)\s*:)");
    static const QRegularExpression gccRe(R"(([^\s:]+\.(?:d|c|cpp|h|hpp)):(\d+)(?::(\d+))?\s*:)");

    QString rawPath;
    int line = 0;
    int col = 1;

    auto m = ldcRe.match(lineText);
    if (m.hasMatch()) {
        rawPath = m.captured(1);
        line = m.captured(2).toInt();
        if (!m.captured(3).isEmpty()) col = m.captured(3).toInt();
    } else {
        m = gccRe.match(lineText);
        if (m.hasMatch()) {
            rawPath = m.captured(1);
            line = m.captured(2).toInt();
            if (!m.captured(3).isEmpty()) col = m.captured(3).toInt();
        }
    }

    if (rawPath.isEmpty() || line <= 0) return res;

    QString rel;
    const QFileInfo fi(rawPath);
    if (fi.isAbsolute() && fi.exists()) {
        const QString candidate = QDir(m_projectDir).relativeFilePath(fi.canonicalFilePath());
        if (!candidate.startsWith("..")) rel = candidate;
    } else if (QFileInfo::exists(m_projectDir + "/" + rawPath)) {
        rel = rawPath;
    } else if (QFileInfo::exists(m_projectDir + "/source/" + QFileInfo(rawPath).fileName())) {
        rel = "source/" + QFileInfo(rawPath).fileName();
    }

    if (rel.isEmpty()) return res;
    res["relPath"] = rel;
    res["line"] = line;
    res["col"] = qMax(1, col);
    return res;
}

void Backend::reloadActiveFile(bool force) {
    if (m_activeFile.isEmpty() || m_projectDir.isEmpty()) return;
    if (!force && m_editorDirty) return;
    QFile file(m_projectDir + "/" + m_activeFile);
    if (!file.open(QIODevice::ReadOnly)) return;
    const QString diskText = QString::fromUtf8(file.readAll());
    if (!force && diskText == m_editorText && !m_editorDirty) return;
    m_editorText = diskText;
    m_savedEditorText = diskText;
    m_editorDirty = false;
    if (m_tabBuffers.contains(m_activeFile)) {
        m_tabBuffers[m_activeFile].text = diskText;
        m_tabBuffers[m_activeFile].savedText = diskText;
        m_tabBuffers[m_activeFile].dirty = false;
    }
    if (force) {
        m_statusText = tr("Reloaded %1 from disk").arg(m_activeFile);
        emit statusChanged();
    }
    emit editorChanged();
    scheduleLiveLint();
}

void Backend::refreshProjectFiles(bool forceReloadEditor) {
    if (!m_projectLoaded || m_projectDir.isEmpty()) return;
    if (forceReloadEditor) {
        m_tabBuffers.clear();
    }
    scanProjectFiles();
    if (m_activeFile.isEmpty() && !m_projectFiles.isEmpty()) {
        openFile(m_projectFiles.first());
    } else if (!m_activeFile.isEmpty()) {
        reloadActiveFile(forceReloadEditor);
    }
    updateFileWatcher();
}

void Backend::setEditorText(const QString &text) {
    if (text == m_editorText) return;
    m_editorText = text;
    m_editorDirty = (m_editorText != m_savedEditorText);
    if (!m_activeFile.isEmpty()) {
        TabBufferState &st = m_tabBuffers[m_activeFile];
        st.text = m_editorText;
        st.savedText = m_savedEditorText;
        st.dirty = m_editorDirty;
    }
    emit editorChanged();
    scheduleLiveLint();
}

bool Backend::saveActiveFile() {
    if (m_activeFile.isEmpty() || m_projectDir.isEmpty()) return false;
    QSaveFile file(m_projectDir + "/" + m_activeFile);
    if (!file.open(QIODevice::WriteOnly)) {
        m_statusText = tr("Failed to save %1").arg(m_activeFile);
        emit statusChanged();
        return false;
    }
    file.write(m_editorText.toUtf8());
    if (!file.commit()) {
        m_statusText = tr("Failed to commit %1").arg(m_activeFile);
        emit statusChanged();
        return false;
    }
    m_savedEditorText = m_editorText;
    m_editorDirty = false;
    if (!m_activeFile.isEmpty()) {
        TabBufferState &st = m_tabBuffers[m_activeFile];
        st.text = m_editorText;
        st.savedText = m_savedEditorText;
        st.dirty = false;
    }
    if (m_completer && m_projectLoaded) {
        m_completer->indexProjectFiles(m_projectDir);
    }
    m_statusText = tr("Saved %1").arg(m_activeFile);
    updateFileWatcher();
    emit editorChanged();
    emit statusChanged();
    scheduleLiveLint();
    if (!m_busy && (m_activeFile == "duino.sdl" || m_activeFile == "duino.json")) {
        refreshStatus(true);
    }
    return true;
}

void Backend::scheduleLiveLint() {
    if (!m_projectLoaded || m_activeFile.isEmpty() || !m_activeFile.endsWith(".d", Qt::CaseInsensitive)) {
        if (!m_editorDiagnostics.isEmpty()) {
            m_editorDiagnostics.clear();
            emit diagnosticsChanged();
        }
        return;
    }
    m_lintTimer.start();
}

void Backend::runLiveLint() {
    if (!m_projectLoaded || m_projectDir.isEmpty() || !m_activeFile.endsWith(".d", Qt::CaseInsensitive)) {
        return;
    }
    const QString ldcBin = QStandardPaths::findExecutable("ldc2");
    if (ldcBin.isEmpty()) return;

    ++m_lintGeneration;
    if (m_lintProcess.state() != QProcess::NotRunning) {
        m_lintProcess.kill();
        m_lintProcess.waitForFinished(100);
    }

    const QString lintDir = m_projectDir + "/.build";
    QDir().mkpath(lintDir);
    const QString lintActivePath = lintDir + "/lint_active.d";
    QFile lf(lintActivePath);
    if (!lf.open(QIODevice::WriteOnly | QIODevice::Truncate)) return;
    lf.write(m_editorText.toUtf8());
    lf.close();

    QStringList args{"-betterC", "-o-", "-I=" + m_projectDir + "/source"};
    if (!m_runtimeDir.isEmpty()) {
        args << ("-I=" + m_runtimeDir);
    }
    args << lintActivePath;

    const QString activeAbs = QFileInfo(m_projectDir + "/" + m_activeFile).canonicalFilePath();
    for (const QString &rel : m_projectFiles) {
        if (!rel.endsWith(".d", Qt::CaseInsensitive) || rel == m_activeFile) continue;
        const QString abs = m_projectDir + "/" + rel;
        if (QFileInfo(abs).canonicalFilePath() != activeAbs && QFileInfo::exists(abs)) {
            args << abs;
        }
    }
    if (!m_runtimeDir.isEmpty() && QFileInfo::exists(m_runtimeDir + "/duino.d")) {
        args << (m_runtimeDir + "/duino.d");
    }

    m_inFlightLintGen = m_lintGeneration;
    m_lintProcess.setWorkingDirectory(m_projectDir);
    m_lintProcess.start(ldcBin, args);
}

QString Backend::diagnosticMessageForLine(int lineNum) const {
    if (lineNum <= 0 || m_editorDiagnostics.isEmpty()) return {};
    QStringList msgs;
    for (const QVariant &v : m_editorDiagnostics) {
        const QVariantMap m = v.toMap();
        if (m.value("line").toInt() == lineNum) {
            msgs << QString("[%1] %2").arg(m.value("severity").toString().toUpper(), m.value("message").toString());
        }
    }
    return msgs.join("\n");
}

QVariantList Backend::buildErrorLinks() const {
    QVariantList links;
    if (m_buildOutput.isEmpty()) return links;
    QSet<QString> seen;
    for (const QString &line : m_buildOutput.split('\n', Qt::SkipEmptyParts)) {
        const QVariantMap loc = parseCompilerErrorLine(line);
        if (loc.isEmpty() || !loc.contains("relPath")) continue;
        const QString rel = loc.value("relPath").toString();
        const int ln = loc.value("line").toInt();
        const int col = loc.value("col").toInt();
        const QString key = QString("%1:%2:%3").arg(rel).arg(ln).arg(col);
        if (seen.contains(key)) continue;
        seen.insert(key);

        QString summary = line.trimmed();
        const int errIdx = summary.indexOf("Error:", Qt::CaseInsensitive);
        if (errIdx >= 0) summary = summary.mid(errIdx);
        if (summary.size() > 80) summary = summary.left(77) + "...";

        QVariantMap item = loc;
        item["label"] = QString("%1:%2").arg(QFileInfo(rel).fileName()).arg(ln);
        item["summary"] = summary;
        links.append(item);
        if (links.size() >= 10) break;
    }
    return links;
}

bool Backend::hasGeneratedCode() const {
    if (!m_projectLoaded || m_projectDir.isEmpty()) return false;
    return QFileInfo::exists(m_projectDir + "/.build/sketch/duino_app.c") ||
           QFileInfo::exists(m_projectDir + "/.build/sketch/duino_app.S");
}

void Backend::openGeneratedCode() {
    if (!m_projectLoaded || m_projectDir.isEmpty()) return;
    QString rel;
    if (QFileInfo::exists(m_projectDir + "/.build/sketch/duino_app.c")) {
        rel = ".build/sketch/duino_app.c";
    } else if (QFileInfo::exists(m_projectDir + "/.build/sketch/duino_app.S")) {
        rel = ".build/sketch/duino_app.S";
    }
    if (rel.isEmpty()) {
        m_statusText = tr("Run Build (Ctrl+Shift+B) first to generate assembly / C99 output");
        emit statusChanged();
        return;
    }
    m_tabBuffers.remove(rel); // Always load fresh generated output from disk
    openFile(rel);
    m_statusText = tr("Inspecting generated output: %1").arg(rel);
    emit statusChanged();
}

void Backend::openDocs(const QString &anchor) {
    const QString themeMode = (m_theme && !m_theme->isDark()) ? "light" : "dark";
    QProcess proc;
    proc.setWorkingDirectory(m_projectDir.isEmpty() ? QDir::homePath() : m_projectDir);
    QStringList args{"docs", "--no-open", "--theme", themeMode, "--json"};
    if (!anchor.trimmed().isEmpty()) {
        args << anchor.trimmed();
    }
    proc.start(m_duinoBin, args);
    if (proc.waitForFinished(4000) && proc.exitCode() == 0) {
        const QJsonObject obj = QJsonDocument::fromJson(proc.readAllStandardOutput()).object();
        const QString url = obj.value("url").toString();
        if (!url.isEmpty()) {
            QProcess::startDetached("xdg-open", {url});
            m_statusText = tr("Opened Duino HTML Docs (%1)").arg(anchor.isEmpty() ? tr("Home") : ("#" + anchor));
            emit statusChanged();
            return;
        }
    }
    m_statusText = tr("Failed to open Duino HTML Docs");
    emit statusChanged();
}

QVariantMap Backend::symbolInfoAt(const QString &bufferText, int cursorPos) const {
    if (!m_completer) return {};
    return m_completer->symbolInfoAt(bufferText, cursorPos);
}

QVariantMap Backend::findDefinition(const QString &bufferText, int cursorPos) const {
    if (!m_completer) return {};
    return m_completer->findDefinition(m_projectDir, m_activeFile, bufferText, cursorPos);
}

QVariantList Backend::documentOutline(const QString &bufferText) const {
    if (!m_completer) return {};
    return m_completer->documentOutline(bufferText);
}

void Backend::cancelOperation() {
    if (m_cliProcess.state() != QProcess::NotRunning) {
        m_cliProcess.terminate();
        if (!m_cliProcess.waitForFinished(250)) {
            m_cliProcess.kill();
            m_cliProcess.waitForFinished(200);
        }
    }
    m_streamStderrToBuild = false;
    m_inUploadStage = false;
    if (m_progressPercent != -1) {
        m_progressPercent = -1;
        emit progressChanged();
    }
    if (m_busy) {
        m_busy = false;
        emit busyChanged();
    }
    m_buildOutput += tr("\n[CANCELLED] Operation aborted by user.\n");
    m_statusText = tr("Operation cancelled");
    emit buildOutputChanged();
    emit statusChanged();
}

void Backend::runHostTests() {
    if (!m_projectLoaded) return;
    saveAllDirtyTabs();

    m_buildOutput = tr("[TESTING] Running host-side Dlang unittest blocks & setup()/loop() smoke test for %1...\n").arg(m_projectName);
    emit buildOutputChanged();

    runCliJson(tr("Testing %1...").arg(m_projectName), {"test", "--json"},
               [this](int code, const QByteArray &out, const QByteArray &err) {
                   const QJsonObject obj = QJsonDocument::fromJson(out).object();
                   const bool ok = obj.value("ok").toBool(false) && code == 0;
                   const QString msg = obj.value("message").toString(obj.value("error").toString());
                   const QString log = obj.value("log").toString();

                   m_buildOutput = QString("[%1] %2\n\n%3")
                                       .arg(ok ? "TESTS PASSED" : "TESTS FAILED", msg,
                                            log.isEmpty() ? QString::fromUtf8(err) : log);
                   m_statusText = ok ? tr("Host tests passed (%1 ms)").arg(obj.value("duration_ms").toInt())
                                     : tr("Host tests failed");
                   emit buildOutputChanged();
                   emit statusChanged();
               });
}

void Backend::runSizeAnalysis() {
    if (!m_projectLoaded) return;
    saveAllDirtyTabs();

    m_buildOutput = tr("[SIZE REPORT] Analyzing ELF symbol sizes for %1...\n").arg(m_projectName);
    emit buildOutputChanged();

    runCliJson(tr("Analyzing symbol sizes..."), {"size", "--json"},
               [this](int code, const QByteArray &out, const QByteArray &err) {
                   const QJsonObject obj = QJsonDocument::fromJson(out).object();
                   const bool ok = obj.value("ok").toBool(false) && code == 0;
                   if (!ok) {
                       m_buildOutput = QString("[SIZE FAILED] %1\n%2")
                                           .arg(obj.value("error").toString(), QString::fromUtf8(err));
                       m_statusText = tr("Symbol size analysis failed");
                       emit buildOutputChanged();
                       emit statusChanged();
                       return;
                   }
                   QString report = QString("[SYMBOL SIZE REPORT] %1 (%2)\nArtifact: %3\n\n")
                                        .arg(obj.value("project").toString(),
                                             obj.value("fqbn").toString(),
                                             obj.value("artifact").toString());
                   report += QString("SECTION     BYTES  SYMBOL\n");
                   report += QString("------------------------------------------------------------\n");
                   const QJsonArray syms = obj.value("symbols").toArray();
                   for (const QJsonValue &sv : syms) {
                       const QJsonObject s = sv.toObject();
                       report += QString("%1  %2  %3\n")
                                     .arg(s.value("section").toString(), -8)
                                     .arg(s.value("bytes").toInt(), 8)
                                     .arg(s.value("name").toString());
                   }
                   if (syms.isEmpty()) {
                       report += tr("(no sized symbols found in artifact)\n");
                   }
                   m_buildOutput = report;
                   m_statusText = tr("Symbol size report ready (%1 symbols)").arg(syms.size());
                   emit buildOutputChanged();
                   emit statusChanged();
               });
}

void Backend::runHostSimulation(int steps) {
    if (!m_projectLoaded) return;
    saveAllDirtyTabs();

    m_buildOutput = tr("[SIMULATING] Running setup() + %1 loop() pass(es) on host CPU for %2...\n").arg(steps).arg(m_projectName);
    emit buildOutputChanged();

    runCliJson(tr("Simulating %1...").arg(m_projectName), {"sim", "--steps", QString::number(qMax(1, steps)), "--json"},
               [this, steps](int code, const QByteArray &out, const QByteArray &err) {
                   const QJsonObject obj = QJsonDocument::fromJson(out).object();
                   const bool ok = obj.value("ok").toBool(false) && code == 0;
                   const QString simOut = obj.value("output").toString();
                   const QString errMsg = obj.value("error").toString(QString::fromUtf8(err));

                   if (ok) {
                       m_buildOutput = QString("[SIMULATOR OK] %1 — setup() + %2 loop() pass(es)\n"
                                               "------------------------------------------------------------\n%3")
                                           .arg(m_projectName)
                                           .arg(steps)
                                           .arg(simOut.trimmed().isEmpty() ? tr("(no Serial output emitted)") : simOut);
                       m_statusText = tr("Host simulation finished (%1 steps)").arg(steps);
                   } else {
                       m_buildOutput = QString("[SIMULATOR FAILED] %1\n\n%2")
                                           .arg(errMsg, obj.value("log").toString());
                       m_statusText = tr("Host simulation failed");
                   }
                   emit buildOutputChanged();
                   emit statusChanged();
               });
}

void Backend::formatActiveFile() {
    if (!m_projectLoaded) return;
    saveAllDirtyTabs();

    runCliJson(tr("Formatting Dlang source..."), {"fmt", "--json"},
               [this](int code, const QByteArray &out, const QByteArray &) {
                   const QJsonObject obj = QJsonDocument::fromJson(out).object();
                   const bool ok = obj.value("ok").toBool(false) && code == 0;
                   if (ok) {
                       const int count = obj.value("changed_count").toInt();
                       m_tabBuffers.remove(m_activeFile);
                       reloadActiveFile(true);
                       m_statusText = count > 0 ? tr("Formatted Dlang source (%1 file(s) updated)").arg(count)
                                                : tr("Dlang source already formatted");
                   } else {
                       m_statusText = tr("Format failed");
                   }
                   emit statusChanged();
               });
}

void Backend::exportProject() {
    if (!m_projectLoaded) return;
    saveAllDirtyTabs();

    m_buildOutput = tr("[EXPORTING] Packaging standalone Arduino sketch & binaries for %1...\n").arg(m_projectName);
    emit buildOutputChanged();

    runCliJson(tr("Exporting %1...").arg(m_projectName), {"export", "--json"},
               [this](int code, const QByteArray &out, const QByteArray &err) {
                   const QJsonObject obj = QJsonDocument::fromJson(out).object();
                   const bool ok = obj.value("ok").toBool(false) && code == 0;
                   if (ok) {
                       const QString exportDir = obj.value("export_dir").toString();
                       const QJsonArray files = obj.value("files").toArray();
                       QStringList fList;
                       for (const QJsonValue &v : files) fList << ("  • " + v.toString());
                       m_buildOutput = QString("[EXPORT OK] Exported standalone sketch to:\n  %1\n\nFiles:\n%2\n")
                                           .arg(exportDir, fList.join("\n"));
                       m_statusText = tr("Exported sketch to %1").arg(exportDir);
                   } else {
                       m_buildOutput = QString("[EXPORT FAILED] %1\n%2")
                                           .arg(obj.value("error").toString(), QString::fromUtf8(err));
                       m_statusText = tr("Export failed");
                   }
                   emit buildOutputChanged();
                   emit statusChanged();
               });
}

QString Backend::saveSerialLogToFile() {
    if (m_serialLog.isEmpty()) {
        m_statusText = tr("Serial Monitor transcript is empty");
        emit statusChanged();
        return {};
    }
    const QString targetDir = m_projectDir.isEmpty() ? QDir::homePath() : m_projectDir;
    const QString stamp = QDateTime::currentDateTime().toString("yyyyMMdd_HHmmss");
    const QString outPath = targetDir + "/serial_" + stamp + ".log";
    QSaveFile f(outPath);
    if (f.open(QIODevice::WriteOnly)) {
        f.write(m_serialLog.toUtf8());
        if (f.commit()) {
            m_statusText = tr("Saved serial transcript to %1").arg(outPath);
            emit statusChanged();
            return outPath;
        }
    }
    m_statusText = tr("Failed to save serial transcript");
    emit statusChanged();
    return {};
}

void Backend::handleCliStderrChunk(const QString &chunk) {
    if (chunk.isEmpty()) return;
    QString clean = chunk;
    clean.replace("\r\n", "\n");
    clean.replace('\r', '\n');

    m_buildOutput += clean;
    if (m_buildOutput.size() > 200000) {
        m_buildOutput = m_buildOutput.right(180000);
    }

    if (clean.contains("[3/3] Flashing") || clean.contains("Writing at 0x") ||
        clean.contains("avrdude:") || clean.contains("esptool")) {
        m_inUploadStage = true;
    }

    // Update Flash/RAM stats early if arduino-cli compile summary has already printed
    if (clean.contains("Global variables") || m_buildOutput.contains("Global variables")) {
        parseUsageStats(m_buildOutput);
    }

    if (m_inUploadStage) {
        int nextPct = -1;
        // esptool: "Writing at 0x00010000... (14 %)" or avrdude: "Writing | ### | 50%"
        static const QRegularExpression esptoolPctRe(R"(\((\d{1,3})\s*%\))");
        static const QRegularExpression avrdudePctRe(R"((?:Writing|Reading|Verifying)[^%\n]*?\b(\d{1,3})\s*%)");

        const auto lines = clean.split('\n', Qt::SkipEmptyParts);
        for (const QString &line : lines) {
            if (line.contains("Sketch uses") || line.contains("Global variables") || line.contains("Maximum is")) {
                continue;
            }
            auto em = esptoolPctRe.match(line);
            if (em.hasMatch()) {
                nextPct = qBound(0, em.captured(1).toInt(), 100);
                continue;
            }
            auto am = avrdudePctRe.match(line);
            if (am.hasMatch()) {
                nextPct = qBound(0, am.captured(1).toInt(), 100);
            }
        }

        // Also support streaming avrdude ASCII '#' bar ("Writing | ######") before final '%' arrives
        if (nextPct < 0) {
            const int lastNl = m_buildOutput.lastIndexOf('\n');
            const QString lastLine = (lastNl >= 0) ? m_buildOutput.mid(lastNl + 1) : m_buildOutput;
            if (lastLine.contains("Writing |") && !lastLine.contains('%')) {
                const int barStart = lastLine.indexOf('|');
                if (barStart >= 0) {
                    const int hashes = lastLine.mid(barStart + 1).count('#');
                    if (hashes > 0) {
                        nextPct = qBound(0, hashes * 2, 99);
                    }
                }
            }
        }

        if (nextPct >= 0 && nextPct != m_progressPercent) {
            m_progressPercent = nextPct;
            emit progressChanged();
        }
    }

    emit buildOutputChanged();
}

void Backend::runCliJson(
    const QString &opName, const QStringList &args,
    std::function<void(int, const QByteArray &, const QByteArray &)> onDone,
    bool streamStderrToBuild) {
    if (m_cliProcess.state() != QProcess::NotRunning) {
        m_statusText = tr("Busy with another operation");
        emit statusChanged();
        return;
    }

    m_busy = true;
    m_statusText = opName;
    m_streamStderrToBuild = streamStderrToBuild;
    m_inUploadStage = false;
    if (m_progressPercent != -1) {
        m_progressPercent = -1;
        emit progressChanged();
    }
    emit busyChanged();
    emit statusChanged();

    auto *errConn = new QMetaObject::Connection;
    *errConn = connect(&m_cliProcess, &QProcess::readyReadStandardError, this, [this]() {
        const QByteArray data = m_cliProcess.readAllStandardError();
        if (m_streamStderrToBuild && !data.isEmpty()) {
            handleCliStderrChunk(QString::fromUtf8(data));
        }
    });

    auto *conn = new QMetaObject::Connection;
    auto *errOccConn = new QMetaObject::Connection;
    *errOccConn = connect(&m_cliProcess, &QProcess::errorOccurred, this,
                          [this, conn, errConn, errOccConn, onDone](QProcess::ProcessError err) {
                              if (err != QProcess::FailedToStart) return;
                              QObject::disconnect(*conn);
                              QObject::disconnect(*errConn);
                              QObject::disconnect(*errOccConn);
                              delete conn;
                              delete errConn;
                              delete errOccConn;
                              m_streamStderrToBuild = false;
                              m_inUploadStage = false;
                              if (m_progressPercent != -1) {
                                  m_progressPercent = -1;
                                  emit progressChanged();
                              }
                              m_busy = false;
                              m_statusText = tr("Failed to launch %1").arg(m_duinoBin);
                              emit busyChanged();
                              emit statusChanged();
                              onDone(-1, {}, m_cliProcess.errorString().toUtf8());
                          });

    *conn = connect(&m_cliProcess, &QProcess::finished, this,
                    [this, conn, errConn, errOccConn, onDone](int code, QProcess::ExitStatus) {
                        QObject::disconnect(*conn);
                        QObject::disconnect(*errConn);
                        QObject::disconnect(*errOccConn);
                        delete conn;
                        delete errConn;
                        delete errOccConn;
                        const QByteArray remErr = m_cliProcess.readAllStandardError();
                        if (m_streamStderrToBuild && !remErr.isEmpty()) {
                            handleCliStderrChunk(QString::fromUtf8(remErr));
                        }
                        m_streamStderrToBuild = false;
                        m_inUploadStage = false;
                        if (m_progressPercent != -1) {
                            m_progressPercent = -1;
                            emit progressChanged();
                        }
                        m_busy = false;
                        emit busyChanged();
                        onDone(code, m_cliProcess.readAllStandardOutput(), remErr);
                    });

    m_cliProcess.setWorkingDirectory(m_projectDir.isEmpty() ? QDir::homePath() : m_projectDir);
    m_cliProcess.start(m_duinoBin, args);
}

void Backend::applyStatusJson(const QJsonObject &obj, bool fromPoll) {
    const bool prevLoaded = m_projectLoaded;
    const QString prevProjectName = m_projectName;
    const QString prevBoardName = m_boardName;
    const QString prevFqbn = m_fqbn;
    const QString prevHwId = m_hardwareId;
    const bool prevLocked = m_locked;
    const bool prevTargetMatch = m_targetMatch;
    const bool prevMismatch = m_boardMismatch;
    const QString prevDetectedHwId = m_detectedHardwareId;
    const QString prevMac = m_mac;
    const QString prevConfigFormat = m_configFormat;
    const bool prevConnected = m_connected;
    const QString prevPort = m_connectedPort;
    const QString prevRuntime = m_runtime;
    const int prevBaud = m_baud;

    const bool loaded = obj.value("loaded").toBool(false);
    m_projectLoaded = loaded;

    QString configuredSource;
    if (loaded) {
        const QJsonObject proj = obj.value("project").toObject();
        m_projectName = proj.value("name").toString(m_projectName);
        m_boardName = proj.value("board_name").toString(m_boardName);
        m_fqbn = obj.value("fqbn").toString(proj.value("fqbn").toString());
        m_hardwareId = obj.value("hardware_id").toString(proj.value("hardware_id").toString());
        m_baud = proj.value("baud").toInt(115200);
        m_configFormat = obj.value("config_format").toString(proj.value("config_format").toString());
        configuredSource = proj.value("source").toString();

        m_locked = obj.contains("locked")
                       ? obj.value("locked").toBool(false)
                       : (!m_hardwareId.isEmpty() && m_hardwareId.compare("any", Qt::CaseInsensitive) != 0);
        m_connected = obj.value("connected").toBool(false);
        m_targetMatch = obj.contains("target_match") ? obj.value("target_match").toBool(m_connected) : m_connected;
        m_detectedHardwareId = obj.value("detected_hardware_id").toString();
        m_boardMismatch = obj.contains("board_mismatch")
                              ? obj.value("board_mismatch").toBool(false)
                              : (m_locked && !m_connected && !m_detectedHardwareId.isEmpty());
        m_mac = obj.value("mac").toString();

        if (m_connected) {
            const QJsonObject brd = obj.value("board").toObject();
            m_connectedPort = obj.value("port").toString(brd.value("port").toString());
            m_runtime = brd.value("runtime").toString();
            if (m_mac.isEmpty()) {
                m_mac = brd.value("mac").toString();
            }
        } else {
            m_connectedPort.clear();
            m_runtime.clear();
        }

        if (obj.contains("resources") && obj.value("resources").isObject() && m_flashPercent < 0 && m_ramPercent < 0) {
            applyResourcesJson(obj);
        }

        if (!fromPoll && !configuredSource.isEmpty() && m_activeFile.isEmpty()) {
            openFile(configuredSource);
        }
        if (!prevLoaded && m_projectLoaded) {
            updateFileWatcher();
        }
    } else if (!fromPoll) {
        m_projectName.clear();
        m_boardName.clear();
        m_fqbn.clear();
        m_hardwareId.clear();
        m_locked = false;
        m_targetMatch = false;
        m_boardMismatch = false;
        m_detectedHardwareId.clear();
        m_mac.clear();
        m_configFormat.clear();
        m_connected = false;
        m_connectedPort.clear();
        m_runtime.clear();
    }

    const bool changed = (prevLoaded != m_projectLoaded) || (prevProjectName != m_projectName) ||
                         (prevBoardName != m_boardName) || (prevFqbn != m_fqbn) ||
                         (prevHwId != m_hardwareId) || (prevLocked != m_locked) ||
                         (prevTargetMatch != m_targetMatch) || (prevMismatch != m_boardMismatch) ||
                         (prevDetectedHwId != m_detectedHardwareId) || (prevMac != m_mac) ||
                         (prevConfigFormat != m_configFormat) || (prevConnected != m_connected) ||
                         (prevPort != m_connectedPort) || (prevRuntime != m_runtime) ||
                         (prevBaud != m_baud);

    if (changed || !fromPoll) {
        emit projectChanged();
        if (!m_busy) {
            if (!m_projectLoaded) {
                m_statusText = tr("No active Duino project in %1").arg(m_projectDir);
            } else if (m_boardMismatch) {
                m_statusText = tr("Board mismatch! Expected %1, found %2").arg(m_hardwareId, m_detectedHardwareId);
            } else if (m_connected && m_locked) {
                m_statusText = tr("Locked & connected: %1 on %2").arg(m_boardName, m_connectedPort);
            } else if (m_connected) {
                m_statusText = tr("Connected (unlocked): %1 on %2").arg(m_boardName, m_connectedPort);
            } else if (m_locked) {
                m_statusText = tr("Locked target disconnected (%1)").arg(m_hardwareId);
            } else {
                m_statusText = tr("Unlocked — no board connected");
            }
            emit statusChanged();
        }
    }
}

void Backend::refreshStatus(bool quick) {
    invalidatePoll();
    QStringList args{"status", "--json"};
    if (quick) args << "--quick";

    runCliJson(tr("Checking project status..."), args, [this](int, const QByteArray &out, const QByteArray &) {
        const QJsonObject obj = QJsonDocument::fromJson(out).object();
        applyStatusJson(obj, false);
    });
}

void Backend::detectBoards(bool quick) {
    if (!quick && m_monitorRunning) {
        stopMonitor();
    }
    QStringList args{"detect", "--json"};
    if (quick) args << "--quick";

    runCliJson(tr("Scanning USB boards..."), args, [this](int, const QByteArray &out, const QByteArray &) {
        const QJsonObject obj = QJsonDocument::fromJson(out).object();
        const QJsonArray arr = obj.value("boards").toArray();
        QVariantList list;
        for (const QJsonValue &val : arr) {
            list.append(val.toObject().toVariantMap());
        }
        m_detectedBoards = list;
        m_statusText = tr("Found %1 board(s)").arg(list.size());
        emit boardsChanged();
        emit statusChanged();
    });
}

QString Backend::homeDir() const {
    return QDir::homePath();
}

void Backend::clearInitError() {
    if (!m_initError.isEmpty()) {
        m_initError.clear();
        emit initErrorChanged();
    }
}

void Backend::searchBoardCatalog(const QString &query) {
    QStringList args{"catalog", "--json"};
    if (!query.trimmed().isEmpty()) {
        args << "--search" << query.trimmed();
    }

    runCliJson(tr("Searching board catalog..."), args, [this](int, const QByteArray &out, const QByteArray &) {
        const QJsonObject obj = QJsonDocument::fromJson(out).object();
        const QJsonArray arr = obj.value("boards").toArray();
        QVariantList list;
        for (const QJsonValue &val : arr) {
            list.append(val.toObject().toVariantMap());
        }
        m_catalogBoards = list;
        m_statusText = tr("Catalog: %1 matching board(s)").arg(list.size());
        emit catalogChanged();
        emit statusChanged();
    });
}

QVariantList Backend::starterTemplates() const {
    return {
        QVariantMap{{"slug", "blink"},       {"title", "Blink & Non-Blocking Timer"},       {"badge", "UFCS · every(500.ms)"},   {"desc", "Classic non-blocking LED blink and Serial heartbeat"}},
        QVariantMap{{"slug", "multitask"},   {"title", "Multi-Rate Scheduler + Plotter"},   {"badge", "Multiple every() · .plot"}, {"desc", "Blink LED, sample ADC at 10Hz, and stream to Serial Plotter"}},
        QVariantMap{{"slug", "ctfe_lut"},    {"title", "Compile-Time Lookup Table (CTFE)"}, {"badge", "CTFE · Zero RAM Table"},   {"desc", "Precompute a 64-step breathing PWM gamma table at compile time"}},
        QVariantMap{{"slug", "struct_dbg"},  {"title", "Zero-Overhead Struct Reflection"},  {"badge", ".tupleof · val.dbg()"},   {"desc", "Print any custom Dlang struct's fields without printf format strings"}},
        QVariantMap{{"slug", "scope_guard"}, {"title", "Deterministic Bus Guard"},          {"badge", "scope(exit) · SPI & I2C"},{"desc", "Guarantee SPI/I2C buses and CS pins unlock on any return path"}},
        QVariantMap{{"slug", "espnow_safe"}, {"title", "Compile-Time Safe ESP-NOW"},        {"badge", "static assert <=250B"},    {"desc", "Peer-to-peer ESP-NOW struct packets checked at compile time"}},
        QVariantMap{{"slug", "buzzer"},      {"title", "Pokemon Theme Song (Buzzer)"},      {"badge", "Curated · lib_buzzer"},   {"desc", "Play the Pokemon Theme Song melody on a passive piezo buzzer"}},
        QVariantMap{{"slug", "ssd1306"},     {"title", "128x64 I2C OLED Display"},          {"badge", "Curated · lib_ssd1306"},  {"desc", "Draw text and live telemetry on an SSD1306 I2C OLED screen"}},
    };
}

void Backend::createProject(const QString &dirPath, const QString &name,
                            const QString &port, const QString &hardwareId,
                            const QString &fqbn, const QString &boardName,
                            const QString &exampleSlug, bool tldrMode) {
    clearInitError();
    if (m_monitorRunning) {
        stopMonitor();
    }

    QString resolvedDir = dirPath.trimmed();
    if (resolvedDir.startsWith("~/")) {
        resolvedDir = QDir::homePath() + resolvedDir.mid(1);
    }
    if (resolvedDir.isEmpty()) {
        m_initError = tr("Project folder path is required.");
        emit initErrorChanged();
        return;
    }

    QStringList args{"init", resolvedDir, "--json"};
    if (!name.trimmed().isEmpty()) {
        args << "--name" << name.trimmed();
    }
    if (!port.trimmed().isEmpty()) {
        args << "--port" << port.trimmed();
    }
    if (!hardwareId.trimmed().isEmpty()) {
        args << "--hardware-id" << hardwareId.trimmed();
    }
    if (!fqbn.trimmed().isEmpty()) {
        args << "--fqbn" << fqbn.trimmed();
    }
    if (!boardName.trimmed().isEmpty()) {
        args << "--board-name" << boardName.trimmed();
    }
    if (!exampleSlug.trimmed().isEmpty() && exampleSlug.trimmed() != "blink") {
        args << "--example" << exampleSlug.trimmed();
    }
    if (tldrMode) {
        args << "--tldr";
    }

    runCliJson(tr("Creating project %1...").arg(name.trimmed().isEmpty() ? resolvedDir : name.trimmed()), args,
               [this](int code, const QByteArray &out, const QByteArray &err) {
                   const QJsonObject obj = QJsonDocument::fromJson(out).object();
                   const bool ok = obj.value("ok").toBool(false) && code == 0;
                   if (!ok) {
                       m_initError = obj.value("error").toString(QString::fromUtf8(err).trimmed());
                       if (m_initError.isEmpty()) m_initError = tr("Failed to create project.");
                       m_statusText = tr("Project creation failed");
                       emit initErrorChanged();
                       emit statusChanged();
                       return;
                   }

                   const QString createdDir = obj.value("project_dir").toString();
                   scanAvailableProjects();
                   openProject(createdDir);
                   m_statusText = tr("Created project %1").arg(obj.value("project").toObject().value("name").toString());
                   emit statusChanged();
                   emit projectCreated(createdDir);
               });
}

static int parseCommaInt(const QString &s) {
    QString cleaned = s;
    cleaned.remove(',');
    bool ok = false;
    const long long val = cleaned.trimmed().toLongLong(&ok);
    if (!ok || val < 0) return -1;
    if (val > 2147483647LL) return 2147483647;
    return static_cast<int>(val);
}

void Backend::applyResourcesJson(const QJsonObject &obj) {
    if (obj.contains("resources") && obj.value("resources").isObject()) {
        const QJsonObject r = obj.value("resources").toObject();
        const int fb = r.value("flash_bytes").toInt(-1);
        const int fm = r.value("flash_max").toInt(-1);
        const int fp = r.value("flash_percent").toInt(-1);
        const int rb = r.value("ram_bytes").toInt(-1);
        const int rm = r.value("ram_max").toInt(-1);
        const int rp = r.value("ram_percent").toInt(-1);

        const bool hasFlash = (fb > 0 || fm > 0 || fp > 0);
        const bool hasRam = (rb > 0 || rm > 0 || rp > 0);

        if (hasFlash || hasRam) {
            if (hasFlash) {
                m_flashBytes = fb;
                m_flashMax = fm;
                m_flashPercent = fp;
            } else {
                m_flashBytes = -1;
                m_flashMax = -1;
                m_flashPercent = -1;
            }

            if (hasRam) {
                m_ramBytes = rb;
                m_ramMax = rm;
                m_ramPercent = rp;
            } else {
                m_ramBytes = -1;
                m_ramMax = -1;
                m_ramPercent = -1;
            }

            emit buildOutputChanged();
            return;
        }
    }
    const QString log = obj.value("log").toString();
    if (!log.isEmpty()) {
        parseUsageStats(log);
    }
}

void Backend::parseUsageStats(const QString &log) {
    static const QRegularExpression flashRe(R"(Sketch uses\s+([0-9,]+)\s+bytes(?:\s*\((\d+)%\))?)");
    static const QRegularExpression ramRe(R"(Global variables use\s+([0-9,]+)\s+bytes(?:\s*\((\d+)%\))?)");
    static const QRegularExpression maxRe(R"(Maximum is\s+([0-9,]+)\s+bytes)");

    const auto fm = flashRe.match(log);
    if (fm.hasMatch()) {
        m_flashBytes = parseCommaInt(fm.captured(1));
        QString tail = log.mid(fm.capturedEnd(), 300);
        const int stopIdx = tail.indexOf("Global variables use");
        if (stopIdx >= 0) tail = tail.left(stopIdx);
        const auto mm = maxRe.match(tail);
        m_flashMax = mm.hasMatch() ? parseCommaInt(mm.captured(1)) : -1;
        if (!fm.captured(2).isEmpty()) {
            m_flashPercent = fm.captured(2).toInt();
        } else if (m_flashBytes >= 0 && m_flashMax > 0) {
            m_flashPercent = static_cast<int>((static_cast<long long>(m_flashBytes) * 100LL) / m_flashMax);
        } else {
            m_flashPercent = -1;
        }
    }

    const auto rm = ramRe.match(log);
    if (rm.hasMatch()) {
        m_ramBytes = parseCommaInt(rm.captured(1));
        QString tail = log.mid(rm.capturedEnd(), 300);
        const int stopIdx = tail.indexOf("Sketch uses");
        if (stopIdx >= 0) tail = tail.left(stopIdx);
        const auto mm = maxRe.match(tail);
        m_ramMax = mm.hasMatch() ? parseCommaInt(mm.captured(1)) : -1;
        if (!rm.captured(2).isEmpty()) {
            m_ramPercent = rm.captured(2).toInt();
        } else if (m_ramBytes >= 0 && m_ramMax > 0) {
            m_ramPercent = static_cast<int>((static_cast<long long>(m_ramBytes) * 100LL) / m_ramMax);
        } else {
            m_ramPercent = -1;
        }
    }
}

void Backend::buildProject() {
    saveAllDirtyTabs();

    m_buildOutput = tr("[BUILDING] Compiling %1 (%2)...\n").arg(m_projectName, m_fqbn.isEmpty() ? tr("auto") : m_fqbn);
    emit buildOutputChanged();

    runCliJson(tr("Building %1...").arg(m_projectName), {"build", "--json"},
               [this](int code, const QByteArray &out, const QByteArray &err) {
                   const QJsonObject obj = QJsonDocument::fromJson(out).object();
                   const bool ok = obj.value("ok").toBool(false) && code == 0;
                   QString msg = obj.value("message").toString(obj.value("error").toString());
                   if (msg.isEmpty() && obj.value("errors").isArray()) {
                       QStringList errs;
                       for (const QJsonValue &v : obj.value("errors").toArray()) {
                           if (!v.toString().isEmpty()) errs << v.toString();
                       }
                       msg = errs.join("; ");
                   }
                   const QString log = obj.value("log").toString();

                   m_buildOutput = QString("[%1] %2\n\n%3")
                                       .arg(ok ? "BUILD OK" : "BUILD FAILED", msg,
                                            log.isEmpty() ? QString::fromUtf8(err) : log);
                   applyResourcesJson(obj);
                   m_statusText = ok ? tr("Build succeeded") : tr("Build failed (%1)").arg(obj.value("stage").toString());
                   emit buildOutputChanged();
                   emit statusChanged();

                   if (!ok && obj.value("partition_overflow").toBool(false)) {
                       const QString suggested = obj.value("suggested_fqbn").toString();
                       if (!suggested.isEmpty()) {
                           m_partitionOverflowPending = true;
                           m_partitionSuggestedFqbn = suggested;
                           m_partitionOverflowWasFlash = false;
                           emit partitionOverflowChanged();
                       }
                   }
               },
               true);
}

void Backend::requestFlash() {
    saveAllDirtyTabs();

    m_resumeMonitorAfterFlash = m_monitorRunning;
    if (m_monitorRunning) {
        stopMonitor();
    }

    const QString portHint = m_connectedPort.isEmpty() ? m_hardwareId : m_connectedPort;
    m_buildOutput = tr("[FLASHING] Compiling & uploading %1 -> %2 (%3)...\n")
                        .arg(m_projectName, portHint, m_fqbn.isEmpty() ? tr("auto") : m_fqbn);
    emit buildOutputChanged();

    runCliJson(tr("Compiling & flashing %1...").arg(portHint), {"flash", "--json", "--yes"},
               [this](int code, const QByteArray &out, const QByteArray &err) {
                   const QJsonObject obj = QJsonDocument::fromJson(out).object();
                   const bool ok = obj.value("ok").toBool(false) && code == 0;
                   QString msg = obj.value("error").toString();
                   if (msg.isEmpty()) msg = obj.value("message").toString();
                   if (msg.isEmpty() && obj.value("errors").isArray()) {
                       QStringList errs;
                       for (const QJsonValue &v : obj.value("errors").toArray()) {
                           if (!v.toString().isEmpty()) errs << v.toString();
                       }
                       msg = errs.join("; ");
                   }
                   const QString log = obj.value("log").toString();
                   const QString flashedPort = obj.value("port").toString(m_connectedPort);
                   const QString stage = obj.value("stage").toString();
                   const QString detected = obj.value("detected_hardware_id").toString();

                   if (!ok && stage == "verify") {
                       m_boardMismatch = true;
                       if (!detected.isEmpty()) m_detectedHardwareId = detected;
                       emit projectChanged();
                   }

                   m_buildOutput = QString("[%1] %2\n\n%3")
                                       .arg(ok ? "FLASH OK" : "FLASH FAILED", msg,
                                            log.isEmpty() ? QString::fromUtf8(err) : log);
                   applyResourcesJson(obj);
                   m_statusText = ok ? tr("Flashed %1").arg(flashedPort) : msg;
                   emit buildOutputChanged();
                   emit statusChanged();

                   if (!ok && obj.value("partition_overflow").toBool(false)) {
                       const QString suggested = obj.value("suggested_fqbn").toString();
                       if (!suggested.isEmpty()) {
                           m_partitionOverflowPending = true;
                           m_partitionSuggestedFqbn = suggested;
                           m_partitionOverflowWasFlash = true;
                           emit partitionOverflowChanged();
                       }
                   }

                   if (m_resumeMonitorAfterFlash) {
                       m_resumeMonitorAfterFlash = false;
                       startMonitor();
                   }
                   refreshStatus(true);
               },
               true);
}

void Backend::confirmSwitchHugeAppPartition() {
    if (!m_partitionOverflowPending || m_partitionSuggestedFqbn.isEmpty() || !m_projectLoaded) {
        dismissPartitionOverflow();
        return;
    }
    const QString targetFqbn = m_partitionSuggestedFqbn;
    const bool retryFlash = m_partitionOverflowWasFlash;
    dismissPartitionOverflow();

    runCliJson(tr("Switching partition to huge_app..."), {"set-fqbn", targetFqbn, "--json"},
               [this, retryFlash](int code, const QByteArray &out, const QByteArray &err) {
                   const QJsonObject obj = QJsonDocument::fromJson(out).object();
                   const bool ok = obj.value("ok").toBool(false) && code == 0;
                   if (!ok) {
                       QString msg = obj.value("error").toString(QString::fromUtf8(err).trimmed());
                       if (msg.isEmpty()) msg = tr("Failed to update partition scheme.");
                       m_statusText = msg;
                       emit statusChanged();
                       return;
                   }
                   m_fqbn = obj.value("fqbn").toString(m_fqbn);
                   m_statusText = tr("Updated FQBN to %1 — retrying...").arg(m_fqbn);
                   emit projectChanged();
                   emit statusChanged();
                   reloadActiveFile(false);
                   QTimer::singleShot(0, this, [this, retryFlash]() {
                       if (retryFlash) requestFlash();
                       else buildProject();
                   });
               });
}

void Backend::dismissPartitionOverflow() {
    if (!m_partitionOverflowPending && m_partitionSuggestedFqbn.isEmpty()) return;
    m_partitionOverflowPending = false;
    m_partitionSuggestedFqbn.clear();
    m_partitionOverflowWasFlash = false;
    emit partitionOverflowChanged();
}

void Backend::searchLibraries(const QString &query, const QString &category) {
    ++m_libSearchGeneration;
    if (m_libSearchProcess.state() != QProcess::NotRunning) {
        m_libSearchProcess.kill();
        m_libSearchProcess.waitForFinished(200);
    }
    m_inFlightLibSearchGen = m_libSearchGeneration;
    QStringList args{"lib", "search"};
    if (!query.trimmed().isEmpty()) {
        args << query.trimmed();
    }
    const QString cat = category.trimmed();
    if (!cat.isEmpty() && cat.compare("All", Qt::CaseInsensitive) != 0 &&
        cat.compare("Installed", Qt::CaseInsensitive) != 0) {
        args << "--category" << cat;
    }
    args << "--json";

    m_libraryLoading = true;
    emit libraryLoadingChanged();

    m_libSearchProcess.setWorkingDirectory(m_projectDir.isEmpty() ? QDir::homePath() : m_projectDir);
    m_libSearchProcess.start(m_duinoBin, args);
}

void Backend::refreshInstalledLibraries() {
    if (!m_projectLoaded) {
        if (!m_installedLibraries.isEmpty()) {
            m_installedLibraries.clear();
            emit installedLibrariesChanged();
        }
        return;
    }
    if (m_libListProcess.state() != QProcess::NotRunning) {
        m_libListProcess.kill();
        m_libListProcess.waitForFinished(200);
    }
    m_libListProcess.setWorkingDirectory(m_projectDir);
    m_libListProcess.start(m_duinoBin, {"lib", "list", "--json"});
}

void Backend::openLibraryCard(const QString &nameOrSlug) {
    const QString key = nameOrSlug.trimmed();
    if (key.isEmpty()) return;

    // Pre-populate card immediately from cached search/installed list to avoid visual flicker
    auto findCached = [&](const QVariantList &list) -> bool {
        for (const QVariant &v : list) {
            const QVariantMap m = v.toMap();
            if (m.value("slug").toString().compare(key, Qt::CaseInsensitive) == 0 ||
                m.value("name").toString().compare(key, Qt::CaseInsensitive) == 0) {
                m_selectedLibraryCard = m;
                emit selectedLibraryCardChanged();
                return true;
            }
        }
        return false;
    };
    if (!findCached(m_libraryResults)) {
        findCached(m_installedLibraries);
    }

    if (m_libInfoProcess.state() != QProcess::NotRunning) {
        m_libInfoProcess.kill();
        m_libInfoProcess.waitForFinished(200);
    }
    m_libraryLoading = true;
    emit libraryLoadingChanged();

    m_libInfoProcess.setWorkingDirectory(m_projectDir.isEmpty() ? QDir::homePath() : m_projectDir);
    m_libInfoProcess.start(m_duinoBin, {"lib", "info", key, "--json"});
}

void Backend::closeLibraryCard() {
    if (m_selectedLibraryCard.isEmpty()) return;
    m_selectedLibraryCard.clear();
    emit selectedLibraryCardChanged();
}

void Backend::addLibrary(const QString &nameOrSlug, bool loadExample, bool tldrMode) {
    const QString key = nameOrSlug.trimmed();
    if (!m_projectLoaded || key.isEmpty()) return;
    if (!loadExample && m_editorDirty) saveActiveFile();

    QStringList args{"lib", "add", key, "--json"};
    if (loadExample) args << "--example";
    if (tldrMode) args << "--tldr";

    runCliJson(tr("Adding library %1...").arg(key), args,
               [this, key, loadExample](int code, const QByteArray &out, const QByteArray &err) {
                   const QJsonObject obj = QJsonDocument::fromJson(out).object();
                   const bool ok = obj.value("ok").toBool(false) && code == 0;
                   if (!ok) {
                       QString msg = obj.value("error").toString(QString::fromUtf8(err).trimmed());
                       if (msg.isEmpty()) msg = tr("Failed to add library %1.").arg(key);
                       m_statusText = msg;
                       emit statusChanged();
                       return;
                   }

                   const QString addedSlug = obj.value("slug").toString(key);
                   const QString addedName = obj.value("name").toString(key);
                   const QString cleanName = obj.value("clean_name").toString(addedName);

                   // Reflect installed state immediately in search results and active Hardware Card
                   for (int i = 0; i < m_libraryResults.size(); ++i) {
                       QVariantMap m = m_libraryResults[i].toMap();
                       if (m.value("slug").toString().compare(addedSlug, Qt::CaseInsensitive) == 0 ||
                           m.value("name").toString().compare(addedName, Qt::CaseInsensitive) == 0) {
                           m["installed"] = true;
                           m["in_project"] = true;
                           m_libraryResults[i] = m;
                       }
                   }
                   emit libraryResultsChanged();

                   if (!m_selectedLibraryCard.isEmpty()) {
                       const QString cardSlug = m_selectedLibraryCard.value("slug").toString();
                       const QString cardName = m_selectedLibraryCard.value("name").toString();
                       if (cardSlug.compare(addedSlug, Qt::CaseInsensitive) == 0 ||
                           cardName.compare(addedName, Qt::CaseInsensitive) == 0) {
                           m_selectedLibraryCard["installed"] = true;
                           emit selectedLibraryCardChanged();
                       }
                   }

                   refreshProjectFiles(loadExample);
                   refreshInstalledLibraries();

                   if (loadExample) {
                       const QString srcFile = obj.value("project").toObject().value("source").toString();
                       if (!srcFile.isEmpty()) {
                           openFile(srcFile);
                       } else if (m_projectFiles.contains("source/sketch.d")) {
                           openFile("source/sketch.d");
                       }
                       closeLibraryCard();
                       m_statusText = tr("Added %1 & loaded example sketch").arg(cleanName);
                   } else {
                       m_statusText = tr("Added %1 (import lib_%2;)").arg(cleanName, addedSlug);
                   }
                   emit statusChanged();
               });
}

void Backend::removeLibrary(const QString &nameOrSlug) {
    const QString key = nameOrSlug.trimmed();
    if (!m_projectLoaded || key.isEmpty()) return;

    runCliJson(tr("Removing library %1...").arg(key), {"lib", "remove", key, "--json"},
               [this, key](int code, const QByteArray &out, const QByteArray &err) {
                   const QJsonObject obj = QJsonDocument::fromJson(out).object();
                   const bool ok = obj.value("ok").toBool(false) && code == 0;
                   if (!ok) {
                       QString msg = obj.value("error").toString(QString::fromUtf8(err).trimmed());
                       if (msg.isEmpty()) msg = tr("Failed to remove library %1.").arg(key);
                       m_statusText = msg;
                       emit statusChanged();
                       return;
                   }

                   const QString removedName = obj.value("name").toString(key);
                   const QString removedSlug = obj.value("slug").toString(key);

                   for (int i = 0; i < m_libraryResults.size(); ++i) {
                       QVariantMap m = m_libraryResults[i].toMap();
                       if (m.value("slug").toString().compare(removedSlug, Qt::CaseInsensitive) == 0 ||
                           m.value("name").toString().compare(removedName, Qt::CaseInsensitive) == 0) {
                           m["installed"] = false;
                           m["in_project"] = false;
                           m_libraryResults[i] = m;
                       }
                   }
                   emit libraryResultsChanged();

                   if (!m_selectedLibraryCard.isEmpty()) {
                       const QString cardSlug = m_selectedLibraryCard.value("slug").toString();
                       const QString cardName = m_selectedLibraryCard.value("name").toString();
                       if (cardSlug.compare(removedSlug, Qt::CaseInsensitive) == 0 ||
                           cardName.compare(removedName, Qt::CaseInsensitive) == 0) {
                           m_selectedLibraryCard["installed"] = false;
                           emit selectedLibraryCardChanged();
                       }
                   }

                   refreshProjectFiles(false);
                   refreshInstalledLibraries();
                   m_statusText = tr("Removed %1 from project").arg(removedName);
                   emit statusChanged();
               });
}

void Backend::copyToClipboard(const QString &text) {
    if (QClipboard *cb = QGuiApplication::clipboard()) {
        cb->setText(text);
        m_statusText = tr("Copied example code to clipboard");
        emit statusChanged();
    }
}

void Backend::lockBoard(const QString &idOrPort) {
    if (!m_projectLoaded) return;
    invalidatePoll();
    QStringList args{"lock", "--json"};
    if (!idOrPort.trimmed().isEmpty()) {
        args << idOrPort.trimmed();
    }

    runCliJson(tr("Locking project board..."), args,
               [this](int code, const QByteArray &out, const QByteArray &err) {
                   const QJsonObject obj = QJsonDocument::fromJson(out).object();
                   const bool ok = obj.value("ok").toBool(false) && code == 0;
                   if (ok) {
                       m_hardwareId = obj.value("hardware_id").toString(m_hardwareId);
                       m_locked = obj.value("locked").toBool(true);
                       m_statusText = tr("Locked board to %1").arg(m_hardwareId);
                       emit projectChanged();
                       emit statusChanged();
                       refreshStatus(true);
                   } else {
                       QString msg = obj.value("error").toString(QString::fromUtf8(err).trimmed());
                       if (msg.isEmpty()) msg = tr("Failed to lock board.");
                       m_statusText = msg;
                       emit statusChanged();
                   }
               });
}

void Backend::unlockBoard() {
    if (!m_projectLoaded) return;
    invalidatePoll();
    runCliJson(tr("Unlocking project board..."), {"unlock", "--json"},
               [this](int code, const QByteArray &out, const QByteArray &err) {
                   const QJsonObject obj = QJsonDocument::fromJson(out).object();
                   const bool ok = obj.value("ok").toBool(false) && code == 0;
                   if (ok) {
                       m_hardwareId = "any";
                       m_locked = false;
                       m_boardMismatch = false;
                       m_statusText = tr("Unlocked project hardware lock (any board)");
                       emit projectChanged();
                       emit statusChanged();
                       refreshStatus(true);
                   } else {
                       QString msg = obj.value("error").toString(QString::fromUtf8(err).trimmed());
                       if (msg.isEmpty()) msg = tr("Failed to unlock board.");
                       m_statusText = msg;
                       emit statusChanged();
                   }
               });
}

void Backend::toggleMonitor() {
    if (m_monitorRunning) stopMonitor();
    else startMonitor();
}

void Backend::startMonitor() {
    if (m_monitorRunning || !m_projectLoaded) return;
    m_monitorProcess.setWorkingDirectory(m_projectDir);
    QStringList monArgs{"monitor"};
    if (m_serialTimestamps) {
        monArgs << "--timestamp";
    }
    m_monitorProcess.start(m_duinoBin, monArgs);
    if (m_monitorProcess.waitForStarted(1000)) {
        if (m_plotter) m_plotter->clear();
        m_monitorRunning = true;
        m_statusText = tr("Serial Monitor connected");
        emit monitorChanged();
        emit statusChanged();
    } else {
        m_statusText = tr("Failed to start Serial Monitor");
        emit statusChanged();
    }
}

void Backend::stopMonitor() {
    if (!m_monitorRunning && m_monitorProcess.state() == QProcess::NotRunning) return;
    m_monitorRunning = false;
    m_monitorProcess.terminate();
    if (!m_monitorProcess.waitForFinished(400)) {
        m_monitorProcess.kill();
    }
    emit monitorChanged();
}

void Backend::setSerialLineEnding(const QString &mode) {
    if (mode != "LF" && mode != "CRLF" && mode != "CR" && mode != "NONE") return;
    if (m_serialLineEnding == mode) return;
    m_serialLineEnding = mode;
    QSettings("Duino", "duino-gui").setValue("serial/lineEnding", m_serialLineEnding);
    emit serialPrefsChanged();
}

void Backend::cycleSerialLineEnding() {
    if (m_serialLineEnding == "LF") setSerialLineEnding("CRLF");
    else if (m_serialLineEnding == "CRLF") setSerialLineEnding("CR");
    else if (m_serialLineEnding == "CR") setSerialLineEnding("NONE");
    else setSerialLineEnding("LF");
}

void Backend::setSerialInstantMode(bool enabled) {
    if (m_serialInstantMode == enabled) return;
    m_serialInstantMode = enabled;
    QSettings("Duino", "duino-gui").setValue("serial/instantMode", m_serialInstantMode);
    emit serialPrefsChanged();
}

void Backend::setSerialLocalEcho(bool enabled) {
    if (m_serialLocalEcho == enabled) return;
    m_serialLocalEcho = enabled;
    QSettings("Duino", "duino-gui").setValue("serial/localEcho", m_serialLocalEcho);
    emit serialPrefsChanged();
}

void Backend::setSerialTimestamps(bool enabled) {
    if (m_serialTimestamps == enabled) return;
    m_serialTimestamps = enabled;
    QSettings("Duino", "duino-gui").setValue("serial/timestamps", m_serialTimestamps);
    emit serialPrefsChanged();
    if (m_monitorRunning) {
        stopMonitor();
        startMonitor();
    }
}

void Backend::sendSerialLine(const QString &text) {
    if (!m_monitorRunning || m_monitorProcess.state() != QProcess::Running) {
        if (m_projectLoaded && m_connected && !m_busy) {
            startMonitor();
        }
        if (!m_monitorRunning || m_monitorProcess.state() != QProcess::Running) {
            m_statusText = tr("Start Serial Monitor to send input to board");
            emit statusChanged();
            return;
        }
    }

    QByteArray payload = text.toUtf8();
    if (m_serialLineEnding == "LF") payload.append('\n');
    else if (m_serialLineEnding == "CRLF") payload.append("\r\n");
    else if (m_serialLineEnding == "CR") payload.append('\r');

    if (!payload.isEmpty()) {
        m_monitorProcess.write(payload);
    }
    if (m_serialLocalEcho) {
        appendSerialChunk(QString("» %1\n").arg(text));
    }
}

void Backend::sendSerialChar(const QString &text) {
    if (text.isEmpty()) return;
    if (!m_monitorRunning || m_monitorProcess.state() != QProcess::Running) return;
    m_monitorProcess.write(text.toUtf8());
    if (m_serialLocalEcho) {
        appendSerialChunk(text);
    }
}

void Backend::exportPlotCsv() {
    if (!m_plotter) return;
    const QString path = m_plotter->exportCsv(m_projectDir);
    if (path.isEmpty()) {
        m_statusText = tr("No plot data to export");
    } else {
        m_statusText = tr("Exported plot CSV to %1").arg(path);
    }
    emit statusChanged();
}

void Backend::appendSerialChunk(const QString &chunk) {
    if (chunk.isEmpty()) return;
    m_serialLog += chunk;
    emit serialChunkAppended(chunk);
    if (m_serialLog.size() > 40000) {
        int cut = m_serialLog.size() - 32000;
        const int nl = m_serialLog.indexOf('\n', cut);
        if (nl >= 0 && nl < cut + 256)
            cut = nl + 1;
        m_serialLog.remove(0, cut);
        emit serialLogTrimmed(cut);
    }
    emit serialLogChanged();
}

void Backend::clearSerialLog() {
    m_serialLog.clear();
    emit serialLogCleared();
    emit serialLogChanged();
}

void Backend::clearBuildOutput() {
    m_buildOutput.clear();
    emit buildOutputChanged();
}

void Backend::openInExternalEditor() {
    if (m_projectDir.isEmpty()) return;
    QProcess::startDetached("xdg-open", {m_projectDir + "/" + (m_activeFile.isEmpty() ? "source/sketch.d" : m_activeFile)});
}

void Backend::bindTheme(Theme *theme) {
    if (m_theme == theme) return;
    if (m_theme) {
        disconnect(m_theme, &Theme::changed, this, nullptr);
    }
    m_theme = theme;
    if (!m_theme) return;
    auto applyAll = [this] {
        if (!m_theme) return;
        const auto pal = m_theme->syntaxPalette();
        if (m_highlighter) m_highlighter->applyTheme(pal);
        if (m_exampleHighlighter) m_exampleHighlighter->applyTheme(pal);
    };
    connect(m_theme, &Theme::changed, this, applyAll);
    applyAll();
}

void Backend::attachHighlighter(QQuickTextDocument *doc) {
    if (!doc || !doc->textDocument()) return;
    if (m_highlighter) {
        m_highlighter->deleteLater();
        m_highlighter = nullptr;
    }
    m_highlighter = new DlangHighlighter(doc->textDocument());
    m_highlighter->setFileMode(m_activeFile);
    if (m_theme) {
        m_highlighter->applyTheme(m_theme->syntaxPalette());
    }
}

void Backend::attachExampleHighlighter(QQuickTextDocument *doc) {
    if (!doc || !doc->textDocument()) return;
    if (m_exampleHighlighter) {
        m_exampleHighlighter->deleteLater();
        m_exampleHighlighter = nullptr;
    }
    m_exampleHighlighter = new DlangHighlighter(doc->textDocument());
    m_exampleHighlighter->setFileMode("example.d");
    if (m_theme) {
        m_exampleHighlighter->applyTheme(m_theme->syntaxPalette());
    }
}

QVariantList Backend::requestCompletions(const QString &bufferText, int cursorPos, bool manual) {
    if (!m_completer || m_activeFile.endsWith(".sdl", Qt::CaseInsensitive) ||
        m_activeFile.endsWith(".json", Qt::CaseInsensitive)) {
        return {};
    }
    return m_completer->complete(bufferText, cursorPos, manual);
}
