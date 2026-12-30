#include "completer.h"

#include <QDir>
#include <QDirIterator>
#include <QFile>
#include <QFileInfo>
#include <QRegularExpression>
#include <QSet>
#include <QVariantMap>
#include <algorithm>

DlangCompleter::DlangCompleter(const QString &runtimeFile, QObject *parent)
    : QObject(parent), m_runtimeFile(runtimeFile) {
    loadRuntimeIndex(runtimeFile);
}

void DlangCompleter::indexDSourceText(
    const QString &src,
    QVector<CompletionSymbol> &globalsOut,
    QHash<QString, QVector<CompletionSymbol>> &ufcsOut,
    QSet<QString> &knownTypes
) const {
    if (src.isEmpty()) return;

    // 1. Struct definitions
    static const QRegularExpression structRe(R"(^\s*struct\s+([A-Za-z_][A-Za-z0-9_]*)\s*\{)",
                                             QRegularExpression::MultilineOption);
    auto sit = structRe.globalMatch(src);
    while (sit.hasNext()) {
        const auto m = sit.next();
        const QString name = m.captured(1);
        knownTypes.insert(name);
        globalsOut.append({name, "type", name, "", "struct " + name, name, 0});
    }

    // 2. Enum constants
    static const QRegularExpression enumRe(R"(^\s*enum\s+[A-Za-z0-9_]+\s+([A-Za-z_][A-Za-z0-9_]*)\s*=)",
                                           QRegularExpression::MultilineOption);
    auto eit = enumRe.globalMatch(src);
    while (eit.hasNext()) {
        const auto m = eit.next();
        const QString name = m.captured(1);
        globalsOut.append({name, "const", "ubyte", "", "enum " + name, name, 0});
    }

    // 3. Mixin templates (`DuinoMain`)
    static const QRegularExpression mixinRe(R"(^\s*mixin\s+template\s+([A-Za-z_][A-Za-z0-9_]*)\s*\()",
                                            QRegularExpression::MultilineOption);
    auto mit = mixinRe.globalMatch(src);
    while (mit.hasNext()) {
        const auto m = mit.next();
        const QString name = m.captured(1);
        globalsOut.append({name, "mixin", "", "", "mixin " + name + ";", name + ";", 0});
    }

    // 4. Functions (`ReturnType name(ParamType p, ...)`)
    static const QRegularExpression fnRe(
        R"(^(?!\s*(?:private|if|while|for|foreach|switch|return|extern)\b)\s*([A-Za-z_][A-Za-z0-9_\*\(\)\[\]]*)\s+([A-Za-z_][A-Za-z0-9_]*)\s*\(([^)]*)\)\s*(?:@nogc\s*|nothrow\s*)*\{)",
        QRegularExpression::MultilineOption);
    auto fit = fnRe.globalMatch(src);
    while (fit.hasNext()) {
        const auto m = fit.next();
        const QString retType = m.captured(1).trimmed();
        const QString fnName  = m.captured(2).trimmed();
        const QString params  = m.captured(3).simplified();
        if (fnName == "setup" || fnName == "loop" || fnName.startsWith("duino_")) continue;

        const QStringList paramList = params.isEmpty() ? QStringList{} : params.split(',');
        QString firstType;
        if (!paramList.isEmpty()) {
            const QString firstParam = paramList.first().trimmed();
            const int eqIdx = firstParam.indexOf('=');
            const QString leftOfEq = (eqIdx >= 0 ? firstParam.left(eqIdx) : firstParam).trimmed();
            const QStringList parts = leftOfEq.split(QRegularExpression("\\s+"));
            if (parts.size() >= 2) firstType = parts.first().trimmed();
        }

        const bool isStructReceiver = !firstType.isEmpty() && knownTypes.contains(firstType) &&
                                      !paramList.first().contains('=');
        const bool isPrimitiveUfcs = !firstType.isEmpty() && (
            (firstType == "int" && (fnName == "clamp" || fnName == "log" || fnName == "plot" || fnName == "toVolts" || fnName == "mapRange")) ||
            (firstType == "uint" && (fnName == "us" || fnName == "ms" || fnName == "seconds" || fnName == "minutes" || fnName == "hours" || fnName == "log" || fnName == "plot")) ||
            (firstType == "ubyte" && (fnName == "log" || fnName == "plot")) ||
            (firstType == "float" && (fnName == "clamp" || fnName == "log" || fnName == "plot" || fnName == "mapRange")) ||
            (firstType == "bool" && (fnName == "log" || fnName == "plot"))
        );

        if (isStructReceiver || isPrimitiveUfcs) {
            QStringList restParams;
            for (int i = 1; i < paramList.size(); ++i) {
                restParams << paramList[i].trimmed();
            }
            const QString sig = fnName + (restParams.isEmpty() ? "" : "(" + restParams.join(", ") + ")") + " -> " + retType;
            const bool hasRequiredArg = !restParams.isEmpty() && !restParams.first().contains('=');
            const QString insert = hasRequiredArg ? (fnName + "()") : fnName;
            const int cursorOff = hasRequiredArg ? -1 : 0;
            ufcsOut[firstType].append({fnName, "ufcs", retType, firstType, sig, insert, cursorOff});
            if (fnName == "us" || fnName == "ms" || fnName == "seconds" || fnName == "minutes" || fnName == "hours") {
                ufcsOut["int"].append({fnName, "ufcs", retType, "int", sig, insert, cursorOff});
            }
        } else {
            const QString sig = retType + " " + fnName + "(" + params + ")";
            const bool hasRequiredParam = !paramList.isEmpty() && !paramList.first().contains('=');
            const bool isZeroArgUfcsHandle = (paramList.isEmpty() || !hasRequiredParam) && knownTypes.contains(retType);
            const QString insert = hasRequiredParam ? (fnName + "()") : (isZeroArgUfcsHandle ? fnName : (fnName + "()"));
            const int cursorOff = hasRequiredParam ? -1 : 0;
            globalsOut.append({fnName, "fn", retType, firstType, sig, insert, cursorOff});
        }
    }
}

void DlangCompleter::loadRuntimeIndex(const QString &runtimeFile) {
    m_runtimeGlobals.clear();
    m_runtimeUfcsByType.clear();
    m_runtimeTypes.clear();

    const QStringList keywords = {
        "module", "import", "void", "auto", "if", "else", "for", "foreach",
        "while", "switch", "case", "default", "break", "continue", "return",
        "struct", "enum", "alias", "mixin", "const", "immutable", "ref",
        "scope", "static", "assert", "true", "false", "null", "cast",
        "@nogc", "nothrow", "setup", "loop"
    };
    for (const QString &kw : keywords) {
        m_runtimeGlobals.append({kw, "kw", "", "", kw, kw, 0});
    }

    const QStringList types = {
        "ubyte", "byte", "ushort", "short", "uint", "int", "ulong", "long",
        "size_t", "bool", "char", "string", "float", "double"
    };
    for (const QString &t : types) {
        m_runtimeGlobals.append({t, "type", t, "", t, t, 0});
    }

    QFile file(runtimeFile);
    if (file.open(QIODevice::ReadOnly)) {
        const QString src = QString::fromUtf8(file.readAll());
        indexDSourceText(src, m_runtimeGlobals, m_runtimeUfcsByType, m_runtimeTypes);
    }

    // Templated UFCS helpers (`every`, `readBytes`, `dbg`, `broadcast`, `sendTo`, `recv`, `recvFrom`, `save`, `load`, `debounced`, `strBuf`, `crc8`, `crc16`, `duino_yield`)
    m_runtimeGlobals.append({"every", "fn", "bool", "DurationMs", "bool every(DurationMs d)", "every()", -1});
    m_runtimeGlobals.append({"strBuf", "fn", "TextBuf", "", "StrBuf!64 strBuf()", "strBuf", 0});
    m_runtimeGlobals.append({"duino_yield", "fn", "void", "", "void duino_yield()", "duino_yield()", 0});
    m_runtimeUfcsByType["Pin"].append({"debounced", "ufcs", "bool", "Pin", "debounced(settle = 25.ms, activeLow = true) -> bool", "debounced(25.ms)", 0});
    m_runtimeUfcsByType["I2CDevice"].append({"readBytes", "ufcs", "ubyte[]", "I2CDevice", "readBytes!N(reg) -> ubyte[N]", "readBytes!2()", -1});
    m_runtimeUfcsByType["EspNow"].append({"recv", "ufcs", "bool", "EspNow", "recv(ref T outPacket) -> bool", "recv()", -1});
    m_runtimeUfcsByType["EspNow"].append({"recvFrom", "ufcs", "bool", "EspNow", "recvFrom(ref T outPacket, ref ubyte[6] mac) -> bool", "recvFrom()", -1});
    m_runtimeUfcsByType["Timer"].append({"every", "ufcs", "bool", "Timer", "every(DurationMs d) -> bool", "every()", -1});
    m_runtimeUfcsByType["Timer"].append({"reset", "ufcs", "Timer", "Timer", "reset -> Timer", "reset", 0});
    m_runtimeUfcsByType["Pid"].append({"compute", "ufcs", "float", "Pid", "compute(float setpoint, float measured) -> float", "compute()", -1});
    m_runtimeUfcsByType["Pid"].append({"reset", "ufcs", "Pid", "Pid", "reset -> Pid", "reset", 0});
    m_runtimeUfcsByType["TextBuf"].append({"put", "ufcs", "TextBuf", "TextBuf", "put(val) -> TextBuf", "put()", -1});
    m_runtimeUfcsByType["TextBuf"].append({"clear", "ufcs", "TextBuf", "TextBuf", "clear -> TextBuf", "clear", 0});
    m_runtimeUfcsByType["TextBuf"].append({"cstr", "ufcs", "const(char)*", "TextBuf", "cstr -> const(char)*", "cstr", 0});
    for (const char *tLit : {"int", "uint", "ubyte", "float", "bool"}) {
        const QString t = QString::fromLatin1(tLit);
        m_runtimeUfcsByType[t].append({"dbg", "ufcs", t, t, "dbg(label = null) -> " + t, "dbg", 0});
        m_runtimeUfcsByType[t].append({"broadcast", "ufcs", t, t, "broadcast -> " + t, "broadcast", 0});
        m_runtimeUfcsByType[t].append({"sendTo", "ufcs", t, t, "sendTo(ubyte[6] mac) -> " + t, "sendTo()", -1});
        m_runtimeUfcsByType[t].append({"save", "ufcs", t, t, "save(key = \"data\") -> " + t, "save()", -1});
        m_runtimeUfcsByType[t].append({"load", "ufcs", t, t, "load(key = \"data\") -> " + t, "load()", -1});
        m_runtimeUfcsByType[t].append({"crc8", "ufcs", "ubyte", t, "crc8 -> ubyte", "crc8", 0});
        m_runtimeUfcsByType[t].append({"crc16", "ufcs", "ushort", t, "crc16 -> ushort", "crc16", 0});
    }
}

void DlangCompleter::indexProjectFiles(const QString &projectDir) {
    m_projectGlobals.clear();
    m_projectUfcsByType.clear();
    m_projectTypes = m_runtimeTypes;

    if (projectDir.isEmpty() || !QFileInfo::exists(projectDir)) return;

    QStringList dFiles;
    const QDir srcDir(projectDir + "/source");
    if (srcDir.exists()) {
        QDirIterator it(srcDir.absolutePath(), QStringList{"*.d"}, QDir::Files, QDirIterator::Subdirectories);
        while (it.hasNext()) {
            it.next();
            dFiles << it.filePath();
        }
    }
    const QDir rootDir(projectDir);
    for (const QFileInfo &fi : rootDir.entryInfoList(QStringList{"*.d"}, QDir::Files)) {
        if (!dFiles.contains(fi.absoluteFilePath())) {
            dFiles << fi.absoluteFilePath();
        }
    }

    // Two-pass over project files: first collect all struct types across all modules, then functions
    QStringList fileContents;
    static const QRegularExpression structRe(R"(^\s*struct\s+([A-Za-z_][A-Za-z0-9_]*)\s*\{)",
                                             QRegularExpression::MultilineOption);
    for (const QString &path : dFiles) {
        QFile f(path);
        if (!f.open(QIODevice::ReadOnly)) continue;
        const QString text = QString::fromUtf8(f.readAll());
        fileContents << text;
        auto sit = structRe.globalMatch(text);
        while (sit.hasNext()) {
            m_projectTypes.insert(sit.next().captured(1));
        }
    }

    for (const QString &text : fileContents) {
        indexDSourceText(text, m_projectGlobals, m_projectUfcsByType, m_projectTypes);
    }
}

QHash<QString, QString> DlangCompleter::parseBufferVariables(
    const QString &bufferText,
    const QVector<CompletionSymbol> &allGlobals,
    const QHash<QString, QVector<CompletionSymbol>> &allUfcs
) const {
    QHash<QString, QString> vars;
    static const QRegularExpression declRe(
        R"(\b([A-Za-z_][A-Za-z0-9_]*)\s+([A-Za-z_][A-Za-z0-9_]*)\s*(?:=\s*([^;]+))?;)");
    auto it = declRe.globalMatch(bufferText);
    while (it.hasNext()) {
        const auto m = it.next();
        const QString declaredType = m.captured(1);
        const QString varName = m.captured(2);
        const QString initExpr = m.captured(3).trimmed();
        if (declaredType == "return" || declaredType == "import" || declaredType == "module" ||
            declaredType == "case" || declaredType == "goto" || declaredType == "mixin") continue;

        if ((declaredType == "auto" || declaredType == "const" || declaredType == "immutable") && !initExpr.isEmpty()) {
            const QString inferred = inferExprType(initExpr, vars, allGlobals, allUfcs);
            if (!inferred.isEmpty()) vars[varName] = inferred;
        } else if (declaredType != "auto") {
            vars[varName] = declaredType;
        }
    }
    return vars;
}

QString DlangCompleter::lookupReturnType(
    const QString &fnName,
    const QString &receiverType,
    const QVector<CompletionSymbol> &allGlobals,
    const QHash<QString, QVector<CompletionSymbol>> &allUfcs
) const {
    if (!receiverType.isEmpty() && allUfcs.contains(receiverType)) {
        for (const auto &sym : allUfcs.value(receiverType)) {
            if (sym.name == fnName) return sym.returnType;
        }
    }
    for (const auto &sym : allGlobals) {
        if (sym.name == fnName && sym.kind == "fn") return sym.returnType;
    }
    return {};
}

QString DlangCompleter::inferExprType(
    const QString &expr,
    const QHash<QString, QString> &vars,
    const QVector<CompletionSymbol> &allGlobals,
    const QHash<QString, QVector<CompletionSymbol>> &allUfcs
) const {
    QStringList parts;
    int depth = 0;
    int start = 0;
    for (int i = 0; i < expr.size(); ++i) {
        const QChar ch = expr[i];
        if (ch == '(') depth++;
        else if (ch == ')' && depth > 0) depth--;
        else if (ch == '.' && depth == 0) {
            parts << expr.mid(start, i - start).trimmed();
            start = i + 1;
        }
    }
    parts << expr.mid(start).trimmed();
    if (parts.isEmpty()) return {};

    static const QRegularExpression identRe(R"(^([A-Za-z_][A-Za-z0-9_]*)\s*(?:\(.*\))?$)");
    static const QRegularExpression intRe(R"(^[0-9][0-9_]*$)");
    static const QRegularExpression floatRe(R"(^[0-9][0-9_]*\.[0-9_]+f?$)");

    // Check if the entire expression is a floating-point literal (e.g. `3.3` or `3.3f`)
    if (parts.size() == 2 && intRe.match(parts[0]).hasMatch() && QRegularExpression(R"(^[0-9_]+f?$)").match(parts[1]).hasMatch()) {
        return "float";
    }

    QString curType;
    for (int i = 0; i < parts.size(); ++i) {
        const QString seg = parts[i];
        if (i == 0) {
            if (intRe.match(seg).hasMatch()) {
                curType = "int";
                continue;
            }
            if (floatRe.match(seg).hasMatch()) {
                curType = "float";
                continue;
            }
            const auto im = identRe.match(seg);
            if (!im.hasMatch()) return {};
            const QString name = im.captured(1);
            if (seg.contains('(')) {
                curType = lookupReturnType(name, {}, allGlobals, allUfcs);
            } else if (vars.contains(name)) {
                curType = vars.value(name);
            } else {
                curType = lookupReturnType(name, {}, allGlobals, allUfcs);
            }
        } else {
            if (curType == "int" && QRegularExpression(R"(^[0-9_]+f?$)").match(seg).hasMatch()) {
                curType = "float";
                continue;
            }
            const auto im = identRe.match(seg);
            if (!im.hasMatch()) return {};
            curType = lookupReturnType(im.captured(1), curType, allGlobals, allUfcs);
        }
        if (curType.isEmpty()) return {};
    }
    return curType;
}

QVariantList DlangCompleter::complete(const QString &bufferText, int cursorPos, bool manualTrigger) const {
    if (cursorPos < 0 || cursorPos > bufferText.size()) return {};

    // Combine runtime symbols + project file symbols + live active buffer symbols
    QVector<CompletionSymbol> allGlobals = m_runtimeGlobals;
    allGlobals += m_projectGlobals;
    QHash<QString, QVector<CompletionSymbol>> allUfcs = m_runtimeUfcsByType;
    for (auto it = m_projectUfcsByType.cbegin(); it != m_projectUfcsByType.cend(); ++it) {
        allUfcs[it.key()] += it.value();
    }
    QSet<QString> allTypes = m_projectTypes.isEmpty() ? m_runtimeTypes : m_projectTypes;
    indexDSourceText(bufferText, allGlobals, allUfcs, allTypes);

    int prefixStart = cursorPos;
    while (prefixStart > 0 && (bufferText[prefixStart - 1].isLetterOrNumber() || bufferText[prefixStart - 1] == '_' || bufferText[prefixStart - 1] == '@')) {
        prefixStart--;
    }
    const QString prefix = bufferText.mid(prefixStart, cursorPos - prefixStart);

    bool isDot = (prefixStart > 0 && bufferText[prefixStart - 1] == '.');
    QVector<CompletionSymbol> candidates;

    if (isDot) {
        int exprEnd = prefixStart - 1;
        int i = exprEnd;
        int depth = 0;
        while (i > 0) {
            const QChar ch = bufferText[i - 1];
            if (ch == ')') {
                depth++;
                i--;
            } else if (ch == '(') {
                if (depth > 0) {
                    depth--;
                    i--;
                } else {
                    break;
                }
            } else if (depth > 0 || ch.isLetterOrNumber() || ch == '_' || ch == '.') {
                i--;
            } else {
                break;
            }
        }
        const QString receiverExpr = bufferText.mid(i, exprEnd - i).trimmed();
        const auto vars = parseBufferVariables(bufferText, allGlobals, allUfcs);
        const QString receiverType = inferExprType(receiverExpr, vars, allGlobals, allUfcs);

        if (!receiverType.isEmpty()) {
            candidates = allUfcs.value(receiverType);
            // Every struct / primitive value also supports `.dbg`, `.broadcast`, `.sendTo`, `.save`, `.load`
            candidates.append({"dbg", "ufcs", receiverType, receiverType, "dbg(label = null) -> " + receiverType, "dbg", 0});
            candidates.append({"broadcast", "ufcs", receiverType, receiverType, "broadcast -> " + receiverType, "broadcast", 0});
            candidates.append({"sendTo", "ufcs", receiverType, receiverType, "sendTo(ubyte[6] mac) -> " + receiverType, "sendTo()", -1});
            candidates.append({"save", "ufcs", receiverType, receiverType, "save(key = \"data\") -> " + receiverType, "save()", -1});
            candidates.append({"load", "ufcs", receiverType, receiverType, "load(key = \"data\") -> " + receiverType, "load()", -1});
        } else if (manualTrigger) {
            for (auto it = allUfcs.cbegin(); it != allUfcs.cend(); ++it) {
                candidates += it.value();
            }
        }
    } else {
        if (!manualTrigger && prefix.size() < 2) {
            return {};
        }
        candidates = allGlobals;
        const auto vars = parseBufferVariables(bufferText, allGlobals, allUfcs);
        for (auto it = vars.cbegin(); it != vars.cend(); ++it) {
            candidates.append({it.key(), "var", it.value(), "", it.value() + " " + it.key(), it.key(), 0});
        }
    }

    QVariantList results;
    QSet<QString> seen;
    const QString lowerPrefix = prefix.toLower();

    for (const auto &sym : candidates) {
        if (!lowerPrefix.isEmpty() && !sym.name.toLower().startsWith(lowerPrefix)) {
            continue;
        }
        const QString dedupKey = sym.name + "|" + sym.kind;
        if (seen.contains(dedupKey)) continue;
        seen.insert(dedupKey);

        QVariantMap item;
        item["label"] = sym.name;
        item["kind"] = sym.kind;
        item["detail"] = sym.signature;
        item["insertText"] = sym.insertText;
        item["cursorOffset"] = sym.cursorOffset;
        item["prefixLen"] = prefix.size();
        results.append(item);
    }

    std::sort(results.begin(), results.end(), [](const QVariant &a, const QVariant &b) {
        return a.toMap().value("label").toString() < b.toMap().value("label").toString();
    });

    if (results.size() > 28) {
        results = results.mid(0, 28);
    }
    return results;
}

QVariantMap DlangCompleter::symbolInfoAt(const QString &bufferText, int cursorPos) const {
    QVariantMap out;
    if (bufferText.isEmpty() || cursorPos < 0 || cursorPos > bufferText.size()) return out;

    int s = cursorPos;
    while (s > 0 && (bufferText[s - 1].isLetterOrNumber() || bufferText[s - 1] == '_')) s--;
    int e = cursorPos;
    while (e < bufferText.size() && (bufferText[e].isLetterOrNumber() || bufferText[e] == '_')) e++;
    const QString word = bufferText.mid(s, e - s).trimmed();
    if (word.isEmpty()) return out;

    out["name"] = word;
    if (word.startsWith("lib_") && word.size() > 4) {
        out["kind"] = "library";
        out["signature"] = "import " + word + ";";
        out["anchor"] = "lib-" + word.mid(4);
        return out;
    }

    for (auto it = m_runtimeUfcsByType.cbegin(); it != m_runtimeUfcsByType.cend(); ++it) {
        for (const auto &sym : it.value()) {
            if (sym.name == word) {
                out["kind"] = sym.kind;
                out["signature"] = sym.signature;
                out["returnType"] = sym.returnType;
                out["anchor"] = "api-" + word;
                return out;
            }
        }
    }
    for (const auto &sym : m_runtimeGlobals) {
        if (sym.name == word) {
            out["kind"] = sym.kind;
            out["signature"] = sym.signature;
            out["returnType"] = sym.returnType;
            out["anchor"] = (sym.kind == "fn" || sym.kind == "ufcs") ? ("api-" + word) : "dlang-types";
            return out;
        }
    }
    for (auto it = m_projectUfcsByType.cbegin(); it != m_projectUfcsByType.cend(); ++it) {
        for (const auto &sym : it.value()) {
            if (sym.name == word) {
                out["kind"] = sym.kind;
                out["signature"] = sym.signature;
                out["returnType"] = sym.returnType;
                out["anchor"] = "library-catalog";
                return out;
            }
        }
    }
    out["anchor"] = "api-reference";
    return out;
}

QVariantMap DlangCompleter::findDefinition(
    const QString &projectDir,
    const QString &activeFile,
    const QString &bufferText,
    int cursorPos
) const {
    QVariantMap out;
    if (bufferText.isEmpty() || cursorPos < 0 || cursorPos > bufferText.size()) return out;

    int s = cursorPos;
    while (s > 0 && (bufferText[s - 1].isLetterOrNumber() || bufferText[s - 1] == '_')) s--;
    int e = cursorPos;
    while (e < bufferText.size() && (bufferText[e].isLetterOrNumber() || bufferText[e] == '_')) e++;
    const QString word = bufferText.mid(s, e - s).trimmed();
    if (word.isEmpty()) return out;
    out["symbol"] = word;

    // If word is `lib_<slug>`, jump directly to `source/lib_<slug>.d` line 1 if present
    if (word.startsWith("lib_") && !projectDir.isEmpty()) {
        const QString libRel = "source/" + word + ".d";
        if (QFileInfo::exists(projectDir + "/" + libRel)) {
            out["found"] = true;
            out["relPath"] = libRel;
            out["line"] = 1;
            out["col"] = 1;
            return out;
        }
    }

    const QString esc = QRegularExpression::escape(word);
    const QRegularExpression defRe(
        QString(R"(^\s*(?:(?:struct|enum|alias|mixin\s+template)\s+(%1)\b|(?:[A-Za-z_][A-Za-z0-9_\*\(\)\[\]]*)\s+(%1)\s*\(|(?:auto|const|immutable|[A-Za-z_][A-Za-z0-9_]*)\s+(%1)\s*=))").arg(esc),
        QRegularExpression::MultilineOption
    );

    auto searchInText = [&](const QString &text, const QString &relPath) -> bool {
        const auto m = defRe.match(text);
        if (!m.hasMatch()) return false;
        int matchOffset = m.capturedStart(1);
        if (matchOffset < 0) matchOffset = m.capturedStart(2);
        if (matchOffset < 0) matchOffset = m.capturedStart(3);
        if (matchOffset < 0) matchOffset = m.capturedStart(0);
        const QString before = text.left(matchOffset);
        const int lineNum = before.count('\n') + 1;
        const int lastNl = before.lastIndexOf('\n');
        const int colNum = (lastNl < 0) ? (matchOffset + 1) : (matchOffset - lastNl);
        out["found"] = true;
        out["relPath"] = relPath;
        out["line"] = lineNum;
        out["col"] = qMax(1, colNum);
        return true;
    };

    if (!activeFile.isEmpty() && searchInText(bufferText, activeFile)) {
        return out;
    }

    if (!projectDir.isEmpty() && QFileInfo::exists(projectDir)) {
        const QDir srcDir(projectDir + "/source");
        if (srcDir.exists()) {
            QDirIterator it(srcDir.absolutePath(), QStringList{"*.d"}, QDir::Files, QDirIterator::Subdirectories);
            while (it.hasNext()) {
                it.next();
                const QString rel = QDir(projectDir).relativeFilePath(it.filePath());
                if (rel == activeFile) continue;
                QFile f(it.filePath());
                if (!f.open(QIODevice::ReadOnly)) continue;
                if (searchInText(QString::fromUtf8(f.readAll()), rel)) {
                    return out;
                }
            }
        }
    }

    // Fallback to runtime / library documentation anchor
    const QVariantMap info = symbolInfoAt(bufferText, cursorPos);
    out["found"] = false;
    out["anchor"] = info.value("anchor", "api-reference").toString();
    return out;
}

QVariantList DlangCompleter::documentOutline(const QString &bufferText) const {
    QVariantList list;
    if (bufferText.isEmpty()) return list;

    static const QRegularExpression structLineRe(R"(^\s*struct\s+([A-Za-z_][A-Za-z0-9_]*)\b)");
    static const QRegularExpression enumLineRe(R"(^\s*enum\s+(?:[A-Za-z0-9_]+\s+)?([A-Za-z_][A-Za-z0-9_]*)\b)");
    static const QRegularExpression utLineRe(R"(^\s*unittest\b)");
    static const QRegularExpression fnLineRe(
        R"(^(?!\s*(?:private|if|while|for|foreach|switch|return|extern)\b)\s*([A-Za-z_][A-Za-z0-9_\*\(\)\[\]]*)\s+([A-Za-z_][A-Za-z0-9_]*)\s*\(([^)]*)\)\s*(?:@nogc\s*|nothrow\s*)*\{)"
    );
    static const QRegularExpression autoVarLineRe(R"(^([A-Za-z_][A-Za-z0-9_]*)\s+([A-Za-z_][A-Za-z0-9_]*)\s*=\s*([^;]+);)");

    const QStringList lines = bufferText.split('\n');
    int utIdx = 0;
    for (int i = 0; i < lines.size(); ++i) {
        const QString line = lines[i];
        const int lineNum = i + 1;

        auto sm = structLineRe.match(line);
        if (sm.hasMatch()) {
            list.append(QVariantMap{
                {"name", sm.captured(1)},
                {"kind", "struct"},
                {"detail", "struct " + sm.captured(1)},
                {"line", lineNum}
            });
            continue;
        }
        auto fm = fnLineRe.match(line);
        if (fm.hasMatch()) {
            const QString ret = fm.captured(1).trimmed();
            const QString fn = fm.captured(2).trimmed();
            const QString params = fm.captured(3).simplified();
            list.append(QVariantMap{
                {"name", fn + "()"},
                {"kind", "fn"},
                {"detail", ret + " " + fn + "(" + params + ")"},
                {"line", lineNum}
            });
            continue;
        }
        if (utLineRe.match(line).hasMatch()) {
            ++utIdx;
            list.append(QVariantMap{
                {"name", QString("unittest #%1").arg(utIdx)},
                {"kind", "test"},
                {"detail", QString("Line %1").arg(lineNum)},
                {"line", lineNum}
            });
            continue;
        }
        auto em = enumLineRe.match(line);
        if (em.hasMatch()) {
            list.append(QVariantMap{
                {"name", em.captured(1)},
                {"kind", "const"},
                {"detail", "enum " + em.captured(1)},
                {"line", lineNum}
            });
            continue;
        }
        auto vm = autoVarLineRe.match(line);
        if (vm.hasMatch() && vm.captured(1) != "return" && vm.captured(1) != "import" && vm.captured(1) != "module") {
            list.append(QVariantMap{
                {"name", vm.captured(2)},
                {"kind", "var"},
                {"detail", vm.captured(1) + " " + vm.captured(2)},
                {"line", lineNum}
            });
        }
    }
    return list;
}
