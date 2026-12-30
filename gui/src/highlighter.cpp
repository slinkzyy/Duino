#include "highlighter.h"

#include <QFont>

DlangHighlighter::DlangHighlighter(QTextDocument *parent) : QSyntaxHighlighter(parent) {
    setupRules();
}

void DlangHighlighter::setFileMode(const QString &fileName) {
    const bool sdl = fileName.endsWith(".sdl", Qt::CaseInsensitive);
    if (sdl != m_sdlMode) {
        m_sdlMode = sdl;
        rehighlight();
    }
}

void DlangHighlighter::applyTheme(const SyntaxPalette &palette) {
    m_palette = palette;
    setupRules();
    rehighlight();
}

void DlangHighlighter::setupRules() {
    auto makeFmt = [](const QString &hex, bool bold = false, bool italic = false) {
        QTextCharFormat fmt;
        fmt.setForeground(QColor(hex));
        if (bold) fmt.setFontWeight(QFont::Bold);
        if (italic) fmt.setFontItalic(true);
        return fmt;
    };

    const auto kwFlowFmt    = makeFmt(m_palette.kwFlow);
    const auto kwDeclFmt    = makeFmt(m_palette.kwDecl);
    const auto typeFmt      = makeFmt(m_palette.type);
    const auto funcFmt      = makeFmt(m_palette.func);
    const auto constFmt     = makeFmt(m_palette.constant);
    const auto numFmt       = makeFmt(m_palette.number);
    const auto strFmt       = makeFmt(m_palette.stringLit);
    m_commentFormat         = makeFmt(m_palette.comment, false, true);

    // Order matters: later rules override earlier ones on overlapping tokens.
    m_dRules.clear();

    const QStringList flowWords = {
        "module", "import", "if", "else", "for", "foreach", "foreach_reverse",
        "while", "do", "switch", "case", "default", "break", "continue",
        "return", "mixin", "assert", "static", "unittest"
    };
    m_dRules.append({QRegularExpression("\\b(" + flowWords.join("|") + ")\\b"), kwFlowFmt});

    const QStringList declWords = {
        "void", "auto", "struct", "enum", "union", "alias", "template",
        "const", "immutable", "inout", "shared", "ref", "in", "out",
        "scope", "private", "public", "extern", "cast", "true", "false",
        "null", "is", "this", "typeof", "sizeof", "nothrow", "pure", "nogc"
    };
    m_dRules.append({QRegularExpression("\\b(" + declWords.join("|") + ")\\b"), kwDeclFmt});
    m_dRules.append({QRegularExpression("@(nogc|safe|trusted|system|property)\\b"), kwDeclFmt});

    const QStringList typeWords = {
        "ubyte", "byte", "ushort", "short", "uint", "int", "ulong", "long",
        "size_t", "bool", "char", "string", "float", "double",
        "Pin", "Pwm", "Adc", "SerialPort", "I2CBus", "I2CDevice",
        "SpiBus", "WifiManager", "EspNow", "DurationMs", "DurationUs",
        "Timer", "NvsStorage", "Watchdog", "PowerManager", "SystemInfo",
        "RingBuffer", "MovingAverage", "Debounce", "Pid", "StrBuf", "TextBuf"
    };
    m_dRules.append({QRegularExpression("\\b(" + typeWords.join("|") + ")\\b"), typeFmt});

    const QStringList constWords = {
        "OUTPUT", "INPUT", "INPUT_PULLUP", "INPUT_PULLDOWN", "OUTPUT_OPEN_DRAIN",
        "HIGH", "LOW", "RISING", "FALLING", "CHANGE", "__FILE__", "__LINE__"
    };
    m_dRules.append({QRegularExpression("\\b(" + constWords.join("|") + ")\\b"), constFmt});

    const QStringList duinoFuncs = {
        "setup", "loop", "pin", "pwm", "adc", "serial", "i2c", "spi", "wifi", "espNow",
        "nvs", "watchdog", "power", "sys", "pid", "strBuf",
        "every", "reset", "us", "ms", "seconds", "minutes", "hours", "DuinoMain", "output", "input", "pullup", "pulldown", "openDrain",
        "high", "low", "on", "write", "toggle", "pwmPercent", "pwmConfig", "pwmReadPercent",
        "pwmReadHz", "tone", "noTone", "servoAngle", "servoUs", "touchRead", "shiftOut",
        "onRise", "onFall", "onChange", "detachInterrupt", "wait", "waitUs", "waitForHost",
        "isHigh", "isLow", "pressed", "debounced", "pulseUs", "distanceCm", "rgb", "red", "green",
        "blue", "purple", "cyan", "yellow", "off", "read", "analogRead", "readMv",
        "readVolts", "toVolts", "mapRange", "clamp", "log", "plot", "plotXY", "plotXYZ", "dbg", "available", "readByte",
        "print", "println", "begin", "device", "ping", "scan", "writeReg", "readReg", "readBytes",
        "lock", "unlock", "transfer", "connect", "isConnected", "rssi", "showInfo",
        "init", "broadcast", "sendTo", "recv", "recvFrom",
        "putInt", "getInt", "putFloat", "getFloat", "save", "load",
        "enable", "feed", "disable", "deepSleep", "freeHeap", "uptimeMs", "uptimeSeconds",
        "compute", "put", "cstr", "crc8", "crc16", "push", "pop", "len", "empty", "full", "value",
        "duino_yield"
    };
    m_dRules.append({QRegularExpression("\\b(" + duinoFuncs.join("|") + ")\\b"), funcFmt});
    // Also highlight general function calls `foo(`
    m_dRules.append({QRegularExpression("\\b[A-Za-z_][A-Za-z0-9_]*(?=\\s*\\()"), funcFmt});

    m_dRules.append({QRegularExpression("\\b(0x[0-9A-Fa-f_]+|0b[01_]+|[0-9][0-9_]*(\\.[0-9_]+)?)\\b"), numFmt});
    m_dRules.append({QRegularExpression(R"re("([^"\\]|\\.)*"|`[^`]*`|'([^'\\]|\\.)*')re"), strFmt});
    m_dRules.append({QRegularExpression("//[^\n]*"), m_commentFormat});

    m_blockCommentStart = QRegularExpression("/\\*");
    m_blockCommentEnd   = QRegularExpression("\\*/");
    m_nestCommentStart  = QRegularExpression("/\\+");
    m_nestCommentEnd    = QRegularExpression("\\+/");

    // SDL rules
    m_sdlRules.clear();
    m_sdlRules.append({QRegularExpression("^\\s*(name|board_name|board|fqbn|hardware_id|port|source|baud|lib|lib_git|lib_path|target)\\b"), kwDeclFmt});
    m_sdlRules.append({QRegularExpression("\\b[0-9]+\\b"), numFmt});
    m_sdlRules.append({QRegularExpression(R"re("([^"\\]|\\.)*")re"), strFmt});
    m_sdlRules.append({QRegularExpression("(//|#)[^\n]*"), m_commentFormat});
}

void DlangHighlighter::highlightBlock(const QString &text) {
    const auto &rules = m_sdlMode ? m_sdlRules : m_dRules;
    for (const auto &rule : rules) {
        auto it = rule.pattern.globalMatch(text);
        while (it.hasNext()) {
            const auto match = it.next();
            setFormat(match.capturedStart(), match.capturedLength(), rule.format);
        }
    }

    if (m_sdlMode) {
        setCurrentBlockState(0);
        return;
    }

    // Multi-line /* ... */ (state 1) and /+ ... +/ (state 2)
    setCurrentBlockState(0);

    auto applyMultiline = [&](int stateVal, const QRegularExpression &startRe, const QRegularExpression &endRe) {
        int startIndex = 0;
        if (previousBlockState() != stateVal) {
            startIndex = text.indexOf(startRe);
        }
        while (startIndex >= 0) {
            const auto endMatch = endRe.match(text, startIndex + (previousBlockState() == stateVal && startIndex == 0 ? 0 : 2));
            const int endIndex = endMatch.hasMatch() ? endMatch.capturedStart() : -1;
            int commentLen = 0;
            if (endIndex == -1) {
                setCurrentBlockState(stateVal);
                commentLen = text.length() - startIndex;
            } else {
                commentLen = endIndex - startIndex + endMatch.capturedLength();
            }
            setFormat(startIndex, commentLen, m_commentFormat);
            startIndex = text.indexOf(startRe, startIndex + commentLen);
        }
    };

    applyMultiline(1, m_blockCommentStart, m_blockCommentEnd);
    if (currentBlockState() == 0) {
        applyMultiline(2, m_nestCommentStart, m_nestCommentEnd);
    }
}
