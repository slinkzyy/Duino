#include "plotter.h"

#include <QDateTime>
#include <QDir>
#include <QFile>
#include <QFontMetricsF>
#include <QHoverEvent>
#include <QMouseEvent>
#include <QPainter>
#include <QPainterPath>
#include <QRegularExpression>
#include <QTextStream>
#include <QWheelEvent>
#include <algorithm>
#include <cmath>

namespace {

// High-contrast oscilloscope channel palette (tuned for dark & light themes)
const QColor kChannelPalette[] = {
    QColor("#00d4c4"), // Arduino / Duino Teal
    QColor("#ff5c7c"), // Dlang Crimson-Rose
    QColor("#ffb84d"), // Amber Gold
    QColor("#60a5fa"), // Sky Blue
    QColor("#a78bfa"), // Violet
    QColor("#34d399"), // Emerald
    QColor("#fb7185"), // Coral
    QColor("#38bdf8"), // Cyan
    QColor("#facc15"), // Yellow
    QColor("#f472b6"), // Pink
    QColor("#4ade80"), // Mint
    QColor("#c084fc"), // Lavender
    QColor("#fb923c"), // Orange
    QColor("#2dd4bf"), // Seafoam
    QColor("#818cf8"), // Indigo
    QColor("#e879f9"), // Magenta
};

double computeNiceStep(double span, int targetTicks) {
    if (span <= 0.0 || !std::isfinite(span)) return 1.0;
    const double raw = span / std::max(1, targetTicks);
    const double mag = std::pow(10.0, std::floor(std::log10(raw)));
    const double norm = raw / mag;
    double nice = 1.0;
    if (norm < 1.5) nice = 1.0;
    else if (norm < 3.0) nice = 2.0;
    else if (norm < 7.0) nice = 5.0;
    else nice = 10.0;
    return nice * mag;
}

QString formatAxisVal(double v) {
    if (std::abs(v) < 1e-9) return "0";
    if (std::abs(v) >= 10000.0 || (std::abs(v) > 0.0 && std::abs(v) < 0.001)) {
        return QString::number(v, 'g', 4);
    }
    if (std::abs(v - std::round(v)) < 1e-6) {
        return QString::number(static_cast<long long>(std::llround(v)));
    }
    if (std::abs(v) >= 100.0) return QString::number(v, 'f', 1);
    if (std::abs(v) >= 10.0) return QString::number(v, 'f', 2);
    return QString::number(v, 'f', 3);
}

using Vec3 = PlotVec3;
using Quat = PlotQuat;

Quat quatIdentity() { return {1.0, 0.0, 0.0, 0.0}; }

Quat quatNormalize(const Quat &q) {
    const double n = std::sqrt(q.w * q.w + q.x * q.x + q.y * q.y + q.z * q.z);
    if (n < 1e-12 || !std::isfinite(n)) return quatIdentity();
    const double inv = 1.0 / n;
    return {q.w * inv, q.x * inv, q.y * inv, q.z * inv};
}

Quat quatMul(const Quat &a, const Quat &b) {
    return {
        a.w * b.w - a.x * b.x - a.y * b.y - a.z * b.z,
        a.w * b.x + a.x * b.w + a.y * b.z - a.z * b.y,
        a.w * b.y - a.x * b.z + a.y * b.w + a.z * b.x,
        a.w * b.z + a.x * b.y - a.y * b.x + a.z * b.w
    };
}

Quat quatConj(const Quat &q) {
    return {q.w, -q.x, -q.y, -q.z};
}

Vec3 vecCross(const Vec3 &a, const Vec3 &b) {
    return {
        a.y * b.z - a.z * b.y,
        a.z * b.x - a.x * b.z,
        a.x * b.y - a.y * b.x
    };
}

double vecAngleRad(const Vec3 &a, const Vec3 &b) {
    const double dot = std::clamp(a.x * b.x + a.y * b.y + a.z * b.z, -1.0, 1.0);
    return std::acos(dot);
}

Vec3 quatRotateVec(const Quat &q, const Vec3 &v) {
    const Vec3 u{q.x, q.y, q.z};
    const Vec3 uv = vecCross(u, v);
    const Vec3 t{2.0 * uv.x, 2.0 * uv.y, 2.0 * uv.z};
    const Vec3 ut = vecCross(u, t);
    return {
        v.x + q.w * t.x + ut.x,
        v.y + q.w * t.y + ut.y,
        v.z + q.w * t.z + ut.z
    };
}

Quat quatFromAxisAngle(const Vec3 &rotVec) {
    const double angle = std::sqrt(rotVec.x * rotVec.x + rotVec.y * rotVec.y + rotVec.z * rotVec.z);
    if (angle < 1e-8) {
        return quatNormalize({1.0, 0.5 * rotVec.x, 0.5 * rotVec.y, 0.5 * rotVec.z});
    }
    const double half = 0.5 * angle;
    const double s = std::sin(half) / angle;
    return {std::cos(half), rotVec.x * s, rotVec.y * s, rotVec.z * s};
}

Quat quatFromEulerRPY(double rollRad, double pitchRad, double yawRad) {
    // Intrinsic order in right-handed PCB frame (+X nose, +Y up, +Z right):
    // 1) Roll around +X, 2) Pitch around +Z, 3) Yaw around +Y.
    const Quat qRoll = quatFromAxisAngle({rollRad, 0.0, 0.0});
    const Quat qPitch = quatFromAxisAngle({0.0, 0.0, pitchRad});
    const Quat qYaw = quatFromAxisAngle({0.0, yawRad, 0.0});
    return quatNormalize(quatMul(qYaw, quatMul(qPitch, qRoll)));
}

void quatToEulerRPY(const Quat &qin, double &rollRad, double &pitchRad, double &yawRad) {
    const Quat q = quatNormalize(qin);
    const double r10 = 2.0 * (q.x * q.y + q.w * q.z);
    const double r11 = 1.0 - 2.0 * (q.x * q.x + q.z * q.z);
    const double r12 = 2.0 * (q.y * q.z - q.w * q.x);
    const double r00 = 1.0 - 2.0 * (q.y * q.y + q.z * q.z);
    const double r20 = 2.0 * (q.x * q.z - q.w * q.y);

    pitchRad = std::asin(std::clamp(r10, -1.0, 1.0));
    if (std::abs(r10) > 0.9999) {
        rollRad = 0.0;
        const double r02 = 2.0 * (q.x * q.z + q.w * q.y);
        const double r22 = 1.0 - 2.0 * (q.x * q.x + q.y * q.y);
        yawRad = std::atan2(r02, r22);
    } else {
        rollRad = std::atan2(-r12, r11);
        yawRad = std::atan2(-r20, r00);
    }
}

Quat quatShortestArcToUp(const Vec3 &aNorm) {
    const double d = std::clamp(aNorm.y, -1.0, 1.0);
    if (d < -0.9999) {
        return {0.0, 1.0, 0.0, 0.0};
    }
    const Vec3 c{-aNorm.z, 0.0, aNorm.x}; // aNorm x (0, 1, 0)
    return quatNormalize({1.0 + d, c.x, c.y, c.z});
}

bool isPlausiblePhysical1g(double mag) {
    return (mag >= 0.80 && mag <= 1.25) || (mag >= 7.8 && mag <= 12.2);
}

Vec3 mapImuAxesToPcb(const Vec3 &raw, int preset) {
    // PCB frame: +X = nose, +Y = top normal (up), +Z = right side.
    // All presets are proper right-handed rotations (det = +1).
    switch (preset) {
    case 1:  return { raw.y,  raw.z,  raw.x}; // Z-Up +90° CW (Y:Fwd, X:Right, Z:Up)
    case 2:  return {-raw.x,  raw.z,  raw.y}; // Z-Up 180° (X:Back, Y:Right, Z:Up)
    case 3:  return {-raw.y,  raw.z, -raw.x}; // Z-Up -90° (Y:Back, X:Left, Z:Up)
    case 4:  return { raw.x, -raw.z,  raw.y}; // Z-Down (X:Fwd, Y:Right, Z:Down)
    case 5:  return { raw.x,  raw.y,  raw.z}; // Native PCB frame (X:Fwd, Y:Up, Z:Right)
    case 0:
    default: return { raw.x,  raw.z, -raw.y}; // Standard IMU Z-Up (X:Fwd, Y:Left, Z:Up)
    }
}

QString formatAxisRowLabel(double x, double y, double z) {
    const double vals[3] = {x, y, z};
    const char names[3] = {'X', 'Y', 'Z'};
    int best = 0;
    for (int i = 1; i < 3; ++i) {
        if (std::abs(vals[i]) > std::abs(vals[best])) best = i;
    }
    const double absBest = std::abs(vals[best]);
    const QString primary = QString("%1%2").arg(vals[best] >= 0.0 ? "+" : "-").arg(names[best]);
    if (absBest >= 0.90) return primary;
    int second = (best == 0) ? 1 : 0;
    for (int i = 0; i < 3; ++i) {
        if (i != best && std::abs(vals[i]) > std::abs(vals[second])) second = i;
    }
    return QString("~%1/%2%3")
        .arg(primary)
        .arg(vals[second] >= 0.0 ? "+" : "-")
        .arg(names[second]);
}

struct ParsedImuTag {
    int kind = 0; // 0=Unknown, 1=Gyro, 2=Accel, 3=Orientation
    int axis = -1; // 0=X/Roll, 1=Y/Pitch, 2=Z/Yaw
    QString group;
};

ParsedImuTag parseImuChannelTag(const QString &name) {
    ParsedImuTag res;
    QString s = name.trimmed().toLower();
    // Strip trailing unit parentheticals like " (rad/s)" or " [dps]"
    static const QRegularExpression unitParenRe(R"(\s*[\(\[][^\)\]]*[\)\]]\s*$)");
    s.remove(unitParenRe);
    s = s.trimmed();

    // Strip common unit suffixes
    for (const char *sufC : {"_rad", "-rad", " rad", "_deg", "-deg", " deg", "_dps", "-dps", " dps", "_raw", "_lsb"}) {
        const QLatin1String suf(sufC);
        if (s.endsWith(suf) && s.size() > suf.size()) {
            s.chop(suf.size());
            s = s.trimmed();
            break;
        }
    }

    // Check explicit Roll / Pitch / Yaw tokens
    if (s == "roll" || s.endsWith(".roll") || s.endsWith("_roll") || s.endsWith(" roll") || s.endsWith("-roll")) {
        res.kind = 3;
        res.axis = 0;
        res.group = s.left(std::max<qsizetype>(0, s.size() - 4)).remove(QRegularExpression(R"([._\-\s]+$)"));
        return res;
    }
    if (s == "pitch" || s.endsWith(".pitch") || s.endsWith("_pitch") || s.endsWith(" pitch") || s.endsWith("-pitch")) {
        res.kind = 3;
        res.axis = 1;
        res.group = s.left(std::max<qsizetype>(0, s.size() - 5)).remove(QRegularExpression(R"([._\-\s]+$)"));
        return res;
    }
    if (s == "yaw" || s.endsWith(".yaw") || s.endsWith("_yaw") || s.endsWith(" yaw") || s.endsWith("-yaw")) {
        res.kind = 3;
        res.axis = 2;
        res.group = s.left(std::max<qsizetype>(0, s.size() - 3)).remove(QRegularExpression(R"([._\-\s]+$)"));
        return res;
    }

    // Check shorthand gx/gy/gz, ax/ay/az (standalone or after separator)
    static const QRegularExpression shortAxisRe(R"(^(?:(.*?)[._\-\s]+)?([ga])([xyz])$)");
    const auto sm = shortAxisRe.match(s);
    if (sm.hasMatch()) {
        const QString kindCh = sm.captured(2);
        const QString axCh = sm.captured(3);
        res.kind = (kindCh == "g") ? 1 : 2;
        res.axis = (axCh == "x") ? 0 : (axCh == "y" ? 1 : 2);
        res.group = sm.captured(1);
        return res;
    }

    // Check prefix.X / prefix_X / prefixX
    int axis = -1;
    QString prefix;
    static const QRegularExpression sepAxisRe(R"(^(.+?)[._\-\s]+([xyz])$)");
    const auto sepM = sepAxisRe.match(s);
    if (sepM.hasMatch()) {
        prefix = sepM.captured(1).trimmed();
        const QString axCh = sepM.captured(2);
        axis = (axCh == "x") ? 0 : (axCh == "y" ? 1 : 2);
    } else if (s.size() >= 4 && (s.endsWith('x') || s.endsWith('y') || s.endsWith('z'))) {
        const QString cand = s.left(s.size() - 1);
        if (cand.contains("gyro") || cand.contains("gyr") || cand.contains("acc") ||
            cand.contains("orient") || cand.contains("euler") || cand.contains("attit")) {
            prefix = cand;
            const QChar axCh = s.back();
            axis = (axCh == 'x') ? 0 : (axCh == 'y' ? 1 : 2);
        }
    }

    if (axis >= 0) {
        if (prefix.contains("gyro") || prefix.contains("gyr")) {
            res.kind = 1;
        } else if (prefix.contains("acc")) {
            res.kind = 2;
        } else if (prefix.contains("orient") || prefix.contains("euler") || prefix.contains("attit") || prefix.contains("rpy")) {
            res.kind = 3;
        }
        if (res.kind != 0) {
            res.axis = axis;
            res.group = prefix;
        }
    }
    return res;
}

bool channelLooksLikeRad(const QString &name) {
    const QString l = name.trimmed().toLower();
    return l.contains("rad");
}

bool channelLooksLikeDps(const QString &name) {
    const QString l = name.trimmed().toLower();
    return l.contains("dps") || l.contains("deg");
}

bool channelLooksLikeRaw(const QString &name) {
    const QString l = name.trimmed().toLower();
    return l.contains("lsb") || l.contains("raw");
}

const QVector<QPointF> &duinoVectorPath() {
    static const QVector<QPointF> pts = []() {
        QVector<QPointF> raw;
        auto addLine = [&](double x1, double y1, double x2, double y2, int steps) {
            if (raw.isEmpty()) raw.append({x1, y1});
            for (int i = 1; i <= steps; ++i) {
                const double t = static_cast<double>(i) / steps;
                raw.append({x1 + (x2 - x1) * t, y1 + (y2 - y1) * t});
            }
        };
        auto addArc = [&](double cx, double cy, double rx, double ry, double a0, double a1, int steps) {
            for (int i = 1; i <= steps; ++i) {
                const double t = static_cast<double>(i) / steps;
                const double a = a0 + (a1 - a0) * t;
                raw.append({cx + rx * std::cos(a), cy + ry * std::sin(a)});
            }
        };

        // D (x: 0.0 .. 1.65)
        addLine(0.0, 0.0, 0.0, 3.0, 12);
        addLine(0.0, 3.0, 0.75, 3.0, 4);
        addArc(0.75, 1.5, 0.90, 1.5, M_PI * 0.5, -M_PI * 0.5, 18);
        addLine(0.75, 0.0, 0.0, 0.0, 4);

        // Baseline connector D -> U
        addLine(0.0, 0.0, 2.2, 0.0, 8);

        // U (x: 2.2 .. 3.8)
        addLine(2.2, 0.0, 2.2, 3.0, 10);
        addLine(2.2, 3.0, 2.2, 0.75, 8);
        addArc(3.0, 0.75, 0.8, 0.75, M_PI, 2.0 * M_PI, 14);
        addLine(3.8, 0.75, 3.8, 3.0, 8);
        addLine(3.8, 3.0, 3.8, 0.0, 10);

        // Baseline connector U -> I
        addLine(3.8, 0.0, 4.4, 0.0, 4);

        // I (x: 4.4 .. 5.2, center 4.8)
        addLine(4.4, 0.0, 5.2, 0.0, 4);
        addLine(5.2, 0.0, 4.8, 0.0, 2);
        addLine(4.8, 0.0, 4.8, 3.0, 12);
        addLine(4.8, 3.0, 4.4, 3.0, 2);
        addLine(4.4, 3.0, 5.2, 3.0, 4);
        addLine(5.2, 3.0, 4.8, 3.0, 2);
        addLine(4.8, 3.0, 4.8, 0.0, 10);
        addLine(4.8, 0.0, 5.2, 0.0, 2);

        // Baseline connector I -> N
        addLine(5.2, 0.0, 5.85, 0.0, 4);

        // N (x: 5.85 .. 7.55)
        addLine(5.85, 0.0, 5.85, 3.0, 12);
        addLine(5.85, 3.0, 7.55, 0.0, 14);
        addLine(7.55, 0.0, 7.55, 3.0, 12);
        addLine(7.55, 3.0, 7.55, 0.0, 10);

        // Baseline connector N -> O
        addLine(7.55, 0.0, 9.0, 0.0, 6);

        // O (x: 8.15 .. 9.85, center 9.0, 1.5)
        addArc(9.0, 1.5, 0.85, 1.5, -M_PI * 0.5, 1.5 * M_PI, 26);

        // Return glide along baseline O -> D
        addLine(9.0, 0.0, 0.0, 0.0, 20);
        return raw;
    }();
    return pts;
}

} // namespace

// ============================================================================
// PlotterEngine
// ============================================================================

PlotterEngine::PlotterEngine(QObject *parent) : QObject(parent) {
    m_rateTimer.start();
    m_rateTickGapTimer.start();
    resetFusionState();

    // Throttle QML/painter notifications to ~60Hz so 115200+ baud bursts stay silky smooth
    m_notifyThrottle.setInterval(16);
    m_notifyThrottle.setSingleShot(true);
    connect(&m_notifyThrottle, &QTimer::timeout, this, [this] {
        if (m_pendingChannelsEmit) {
            m_pendingChannelsEmit = false;
            emit channelsChanged();
        }
        if (m_pendingDataEmit) {
            m_pendingDataEmit = false;
            emit dataChanged();
        }
    });

    m_demoTimer.setInterval(20); // 50 Hz demo waveform
    connect(&m_demoTimer, &QTimer::timeout, this, &PlotterEngine::onDemoTick);
}

int PlotterEngine::sampleCount() const {
    int maxN = 0;
    for (const auto &ch : m_channels) {
        if (ch.samples.size() > maxN) maxN = ch.samples.size();
    }
    return maxN;
}

QStringList PlotterEngine::channelNames() const {
    QStringList names;
    names.reserve(m_channels.size());
    for (const auto &ch : m_channels) names << ch.name;
    return names;
}

QVariantList PlotterEngine::channelsVariant() const {
    QVariantList list;
    list.reserve(m_channels.size());
    for (int i = 0; i < m_channels.size(); ++i) {
        const auto &ch = m_channels[i];
        QVariantMap m;
        m["index"] = i;
        m["name"] = ch.name;
        m["color"] = ch.color.name();
        m["visible"] = ch.visible;
        m["current"] = ch.count > 0 ? formatAxisVal(ch.curVal) : "--";
        m["min"] = ch.count > 0 ? formatAxisVal(ch.minVal) : "--";
        m["max"] = ch.count > 0 ? formatAxisVal(ch.maxVal) : "--";
        m["avg"] = ch.count > 0 ? formatAxisVal(ch.sumVal / static_cast<double>(ch.count)) : "--";
        m["samples"] = ch.samples.size();
        list.append(m);
    }
    return list;
}

int PlotterEngine::ensureChannel(const QString &name) {
    for (int i = 0; i < m_channels.size(); ++i) {
        if (m_channels[i].name == name) return i;
    }
    if (m_channels.size() >= MaxChannels) return -1;

    PlotChannel ch;
    ch.name = name;
    ch.color = kChannelPalette[m_channels.size() % (sizeof(kChannelPalette) / sizeof(kChannelPalette[0]))];
    ch.samples.reserve(1024);
    m_channels.append(ch);
    m_pendingChannelsEmit = true;
    return m_channels.size() - 1;
}

void PlotterEngine::appendSample(int chIdx, double val) {
    if (chIdx < 0 || chIdx >= m_channels.size() || !std::isfinite(val)) return;
    auto &ch = m_channels[chIdx];
    if (ch.samples.size() >= MaxHistory) {
        ch.samples.remove(0, MaxHistory / 10);
    }
    ch.samples.append(val);
    ch.curVal = val;
    if (ch.count == 0) {
        ch.minVal = val;
        ch.maxVal = val;
    } else {
        if (val < ch.minVal) ch.minVal = val;
        if (val > ch.maxVal) ch.maxVal = val;
    }
    ch.sumVal += val;
    ch.count++;
}

void PlotterEngine::feedSerialChunk(const QString &chunk) {
    if (chunk.isEmpty()) return;
    if (m_demoTimer.isActive()) {
        stopDemo();
        clear();
    }

    m_lineBuffer += chunk;
    if (m_lineBuffer.size() > 65536) {
        m_lineBuffer = m_lineBuffer.right(16384);
    }

    int nlIdx = -1;
    while ((nlIdx = m_lineBuffer.indexOf('\n')) >= 0) {
        QString line = m_lineBuffer.left(nlIdx);
        m_lineBuffer.remove(0, nlIdx + 1);
        if (line.endsWith('\r')) line.chop(1);
        feedLine(line);
    }
}

void PlotterEngine::feedLine(const QString &rawLine, double dtOverrideSec) {
    if (m_paused) return;

    QString line = rawLine.trimmed();
    if (line.isEmpty()) return;

    // Ignore Duino CLI status lines, crash decoder lines, I2C scanner lines, and local echo prompts
    if (line.startsWith("[*]") || line.startsWith("[I2C]") || line.startsWith("[DUINO") ||
        line.startsWith("+---") || line.startsWith("|") || line.startsWith("DUINO SERIAL") ||
        line.startsWith("»") || line.startsWith("Press Enter")) {
        return;
    }

    // Strip optional `[HH:MM:SS.mmm]` monitor timestamp prefix
    static const QRegularExpression tsPrefixRe(R"(^\[\d{2}:\d{2}:\d{2}(?:\.\d+)?\]\s*)");
    line.remove(tsPrefixRe);

    // Format 1: Duino / Teleplot tagged format: `>Channel:value` or `>CH1:1.2,CH2:3.4`
    bool explicitTagged = false;
    if (line.startsWith('>')) {
        explicitTagged = true;
        line = line.mid(1).trimmed();
    }

    // Match named key:value or key=value pairs (supports spaces inside label before `:` when comma-separated or single pair)
    // Examples:
    //   `Volts: 3.21`
    //   `CH1: Pin 3 V:3.21`
    //   `IMU.X:0.12,IMU.Y:-0.04,IMU.Z:9.81`
    //   `temp=24.5, hum=51.2`
    static const QRegularExpression numExactRe(R"(^[+-]?(?:\d+\.?\d*|\.\d+)(?:[eE][+-]?\d+)?$)");
    static const QRegularExpression kvPairRe(
        R"(([^,;\t:=]+?)\s*[:=]\s*([+-]?(?:\d+\.?\d*|\.\d+)(?:[eE][+-]?\d+)?)(?=\s*(?:[,;\t]|$|\s+[^0-9+\-.])))");

    QVector<QPair<QString, double>> parsed;

    // Split by comma/semicolon/tab first to preserve multi-word labels like `CH1 Pin 3: 3.21`
    const QStringList commaParts = line.split(QRegularExpression(R"([,;\t]+)"), Qt::SkipEmptyParts);

    // Check if every comma/tab segment is a pure number -> standard Arduino CSV (`120, 450, 890`)
    if (!explicitTagged) {
        bool allPureNumbers = !commaParts.isEmpty();
        QVector<double> nums;
        if (commaParts.size() == 1) {
            // Also check space-separated pure numbers (`120 450 890`)
            const QStringList wsParts = commaParts[0].split(QRegularExpression(R"(\s+)"), Qt::SkipEmptyParts);
            if (!wsParts.isEmpty()) {
                allPureNumbers = true;
                for (const QString &tok : wsParts) {
                    if (!numExactRe.match(tok).hasMatch()) {
                        allPureNumbers = false;
                        break;
                    }
                    bool ok = false;
                    const double v = tok.toDouble(&ok);
                    if (!ok) { allPureNumbers = false; break; }
                    nums.append(v);
                }
            }
        } else {
            for (const QString &part : commaParts) {
                const QString t = part.trimmed();
                if (!numExactRe.match(t).hasMatch()) {
                    allPureNumbers = false;
                    break;
                }
                bool ok = false;
                const double v = t.toDouble(&ok);
                if (!ok) { allPureNumbers = false; break; }
                nums.append(v);
            }
        }
        if (allPureNumbers && !nums.isEmpty()) {
            for (int i = 0; i < nums.size() && i < MaxChannels; ++i) {
                parsed.append({QString("CH %1").arg(i + 1), nums[i]});
            }
        }
    }

    // Otherwise parse labeled `Name: value` / `Name=value` segments
    if (parsed.isEmpty()) {
        for (const QString &seg : commaParts) {
            const QString trimmed = seg.trimmed();
            // Handle single label with optional colons in name (`CH1: Pin 3:3.21`) via last `:` or `=`
            const int lastColon = trimmed.lastIndexOf(':');
            const int lastEq = trimmed.lastIndexOf('=');
            const int sep = std::max(lastColon, lastEq);
            if (sep > 0) {
                const QString rhs = trimmed.mid(sep + 1).trimmed();
                if (numExactRe.match(rhs).hasMatch()) {
                    bool ok = false;
                    const double val = rhs.toDouble(&ok);
                    const QString lbl = trimmed.left(sep).trimmed();
                    if (ok && !lbl.isEmpty()) {
                        parsed.append({lbl, val});
                        continue;
                    }
                }
            }
            // Fallback: space-separated key:val pairs within one segment (`ax:0.1 ay:0.2 az:9.8`)
            auto it = kvPairRe.globalMatch(trimmed);
            while (it.hasNext()) {
                const auto m = it.next();
                const QString lbl = m.captured(1).trimmed();
                bool ok = false;
                const double val = m.captured(2).toDouble(&ok);
                if (ok && !lbl.isEmpty()) {
                    parsed.append({lbl, val});
                }
            }
        }
    }

    if (parsed.isEmpty()) return;

    QVector<int> updatedIndices;
    updatedIndices.reserve(parsed.size());
    bool anySeenInTick = false;
    for (const auto &kv : parsed) {
        const int idx = ensureChannel(kv.first);
        if (idx >= 0) {
            appendSample(idx, kv.second);
            updatedIndices.append(idx);
            if (m_rateSeenChannels.contains(idx)) {
                anySeenInTick = true;
            }
        }
    }

    // Update live sample rate (Hz) without double-counting dual-line IMU frames (Gyro + Accel)
    if (m_rateSeenChannels.isEmpty() || anySeenInTick || m_rateTickGapTimer.elapsed() > 200) {
        m_rateFrameSamples++;
        m_rateSeenChannels.clear();
        m_rateTickGapTimer.restart();
    }
    for (int idx : updatedIndices) {
        m_rateSeenChannels.insert(idx);
    }

    const qint64 elapsedMs = m_rateTimer.elapsed();
    if (elapsedMs >= 500) {
        m_sampleRateHz = (m_rateFrameSamples * 1000.0) / static_cast<double>(elapsedMs);
        m_rateFrameSamples = 0;
        m_rateTimer.restart();
    }

    updateImuFusion(updatedIndices, dtOverrideSec);

    m_pendingDataEmit = true;
    m_pendingChannelsEmit = true;
    if (!m_notifyThrottle.isActive()) {
        m_notifyThrottle.start();
    }
}

void PlotterEngine::setPaused(bool p) {
    if (m_paused == p) return;
    m_paused = p;
    if (!m_paused) m_panOffset = 0;
    emit configChanged();
}

void PlotterEngine::setViewMode(const QString &mode) {
    if (mode != "waveform" && mode != "xy" && mode != "xyz") return;
    if (m_viewMode == mode) return;
    m_viewMode = mode;
    emit configChanged();
}

void PlotterEngine::setStackedLanes(bool v) {
    if (m_stackedLanes == v) return;
    m_stackedLanes = v;
    emit configChanged();
}

void PlotterEngine::setNormalizeY(bool v) {
    if (m_normalizeY == v) return;
    m_normalizeY = v;
    emit configChanged();
}

void PlotterEngine::setStepMode(bool v) {
    if (m_stepMode == v) return;
    m_stepMode = v;
    emit configChanged();
}

void PlotterEngine::setXyzBoardMode(bool v) {
    m_xyzBoardUserOverride = true;
    if (m_xyzBoardMode == v) return;
    m_xyzBoardMode = v;
    emit configChanged();
}

void PlotterEngine::setUniformTrailScale(bool v) {
    if (m_uniformTrailScale == v) return;
    m_uniformTrailScale = v;
    emit configChanged();
}

void PlotterEngine::setGyroScaleMode(const QString &mode) {
    if (mode != "auto" && mode != "dps" && mode != "rads" &&
        mode != "raw512" && mode != "raw250" && mode != "raw2000") {
        return;
    }
    if (m_gyroScaleMode == mode) return;
    m_gyroScaleMode = mode;
    m_accelWindow.clear();
    m_accelHoldoffSec = 0.0;
    emit configChanged();
}

QString PlotterEngine::resolvedGyroScaleMode() const {
    return (m_gyroScaleMode == "auto") ? m_autoDetectedScale : m_gyroScaleMode;
}

QString PlotterEngine::gyroScaleLabel() const {
    auto shortName = [](const QString &m) -> QString {
        if (m == "rads") return "rad/s";
        if (m == "raw512") return "±512";
        if (m == "raw250") return "±250";
        if (m == "raw2000") return "±2000";
        return "deg/s";
    };
    if (m_gyroScaleMode == "auto") {
        return QString("Scale: Auto (%1)").arg(shortName(m_autoDetectedScale));
    }
    return QString("Scale: %1").arg(shortName(m_gyroScaleMode));
}

void PlotterEngine::cycleGyroScaleMode() {
    static const QStringList modes = {"auto", "raw512", "dps", "rads", "raw250", "raw2000"};
    const int idx = modes.indexOf(m_gyroScaleMode);
    setGyroScaleMode(modes[(idx + 1) % modes.size()]);
}

void PlotterEngine::setImuAxisPreset(int preset) {
    preset = ((preset % 6) + 6) % 6;
    if (m_imuAxisPreset == preset) return;
    m_imuAxisPreset = preset;
    resetOrientationAndCalibration();
    emit configChanged();
}

QString PlotterEngine::imuAxisLabel() const {
    switch (m_imuAxisPreset) {
    case 1: return "Axes: Z-Up +90°";
    case 2: return "Axes: Z-Up 180°";
    case 3: return "Axes: Z-Up -90°";
    case 4: return "Axes: Z-Down";
    case 5: return "Axes: PCB XYZ";
    case 0:
    default: return "Axes: Z-Up";
    }
}

void PlotterEngine::cycleImuAxisPreset() {
    setImuAxisPreset((m_imuAxisPreset + 1) % 6);
}

PlotVec3 PlotterEngine::mapSensorToPcb(const PlotVec3 &raw) const {
    if (m_hasCustomMount && !m_showRawOrientation) {
        return {
            m_customMount[0][0] * raw.x + m_customMount[0][1] * raw.y + m_customMount[0][2] * raw.z,
            m_customMount[1][0] * raw.x + m_customMount[1][1] * raw.y + m_customMount[1][2] * raw.z,
            m_customMount[2][0] * raw.x + m_customMount[2][1] * raw.y + m_customMount[2][2] * raw.z
        };
    }
    return mapImuAxesToPcb(raw, m_imuAxisPreset);
}

void PlotterEngine::setShowRawOrientation(bool raw) {
    if (m_showRawOrientation == raw) return;
    m_showRawOrientation = raw;
    resetOrientationAndCalibration();
    emit configChanged();
    emit dataChanged();
}

void PlotterEngine::setSoloAxis(int axis) {
    const int clamped = (axis >= 0 && axis <= 2) ? axis : -1;
    if (m_soloAxis == clamped) return;
    m_soloAxis = clamped;
    emit configChanged();
    emit dataChanged();
}

void PlotterEngine::toggleSoloAxis(int axis) {
    if (axis < 0 || axis > 2) return;
    setSoloAxis(m_soloAxis == axis ? -1 : axis);
}

void PlotterEngine::setInvertRoll(bool v) {
    if (m_invertRoll == v) return;
    m_invertRoll = v;
    emit configChanged();
    emit dataChanged();
}

void PlotterEngine::setInvertPitch(bool v) {
    if (m_invertPitch == v) return;
    m_invertPitch = v;
    emit configChanged();
    emit dataChanged();
}

void PlotterEngine::setInvertYaw(bool v) {
    if (m_invertYaw == v) return;
    m_invertYaw = v;
    emit configChanged();
    emit dataChanged();
}

void PlotterEngine::startCalibration() {
    m_calStage = 1;
    m_calHint = "Step 1/2: Hold board LEVEL & STILL, then click Capture Level";
    m_calAccelSum = {0.0, 0.0, 0.0};
    m_calAccelSamples = 0;
    m_calGyroSum = {0.0, 0.0, 0.0};
    m_calGyroSamples = 0;
    m_calHasGyroBias = false;
    emit configChanged();
}

void PlotterEngine::cancelCalibration() {
    if (m_calStage == 0) return;
    m_calStage = 0;
    m_calHint.clear();
    m_calAccelSamples = 0;
    m_calGyroSamples = 0;
    emit configChanged();
}

void PlotterEngine::clearCustomCalibration() {
    m_calStage = 0;
    m_calHint.clear();
    m_hasCustomMount = false;
    m_calMappingSummary.clear();
    m_showRawOrientation = false;
    m_soloAxis = -1;
    m_invertRoll = false;
    m_invertPitch = false;
    m_invertYaw = false;
    resetOrientationAndCalibration();
    emit configChanged();
    emit dataChanged();
}

bool PlotterEngine::captureCalibrationStep() {
    if (m_calStage != 1 && m_calStage != 2) return false;
    const ImuBinding b = resolveImuBinding();
    if (!b.hasAccel) {
        m_calHint = "Accel X/Y/Z channels required for 2-gesture calibration";
        emit configChanged();
        return false;
    }

    Vec3 avgAccel{0.0, 0.0, 0.0};
    if (m_calAccelSamples > 0) {
        avgAccel = {
            m_calAccelSum.x / m_calAccelSamples,
            m_calAccelSum.y / m_calAccelSamples,
            m_calAccelSum.z / m_calAccelSamples
        };
    } else if (m_channels[b.accelIdx[0]].count > 0 &&
               m_channels[b.accelIdx[1]].count > 0 &&
               m_channels[b.accelIdx[2]].count > 0) {
        avgAccel = {
            m_channels[b.accelIdx[0]].curVal,
            m_channels[b.accelIdx[1]].curVal,
            m_channels[b.accelIdx[2]].curVal
        };
    } else {
        m_calHint = "Waiting for Accel samples from board...";
        emit configChanged();
        return false;
    }

    const double aMag = std::sqrt(avgAccel.x * avgAccel.x + avgAccel.y * avgAccel.y + avgAccel.z * avgAccel.z);
    if (aMag < 1e-6 || !std::isfinite(aMag)) {
        m_calHint = "Accel vector too small — check sensor output";
        emit configChanged();
        return false;
    }
    const Vec3 aNorm{avgAccel.x / aMag, avgAccel.y / aMag, avgAccel.z / aMag};

    if (m_calStage == 1) {
        m_calLevelUpRaw = aNorm;
        if (m_calGyroSamples > 0) {
            m_calLevelGyroBias = {
                m_calGyroSum.x / m_calGyroSamples,
                m_calGyroSum.y / m_calGyroSamples,
                m_calGyroSum.z / m_calGyroSamples
            };
            m_calHasGyroBias = true;
        } else if (b.hasGyro && m_channels[b.gyroIdx[0]].count > 0) {
            m_calLevelGyroBias = {
                m_channels[b.gyroIdx[0]].curVal,
                m_channels[b.gyroIdx[1]].curVal,
                m_channels[b.gyroIdx[2]].curVal
            };
            m_calHasGyroBias = true;
        }
        m_calStage = 2;
        m_calHint = "Step 2/2: Tilt FRONT edge UP (~30-60°), then click Capture Tilt";
        m_calAccelSum = {0.0, 0.0, 0.0};
        m_calAccelSamples = 0;
        emit configChanged();
        return true;
    }

    // Stage 2: Extract Forward (+X PCB) from nose-up gravity shift perpendicular to Level Up (+Y PCB)
    const Vec3 u = m_calLevelUpRaw;
    const double dotGU = aNorm.x * u.x + aNorm.y * u.y + aNorm.z * u.z;
    const Vec3 fPerp{
        aNorm.x - dotGU * u.x,
        aNorm.y - dotGU * u.y,
        aNorm.z - dotGU * u.z
    };
    const double fMag = std::sqrt(fPerp.x * fPerp.x + fPerp.y * fPerp.y + fPerp.z * fPerp.z);
    if (fMag < 0.15 || !std::isfinite(fMag)) {
        m_calHint = "Tilt front edge UP more (>15°) so Duino can detect Forward";
        m_calAccelSum = {0.0, 0.0, 0.0};
        m_calAccelSamples = 0;
        emit configChanged();
        return false;
    }

    const Vec3 f{fPerp.x / fMag, fPerp.y / fMag, fPerp.z / fMag};
    Vec3 r = vecCross(f, u); // Right-handed PCB frame: +X(Fwd) x +Y(Up) = +Z(Right)
    const double rMag = std::sqrt(r.x * r.x + r.y * r.y + r.z * r.z);
    if (rMag < 1e-6) return false;
    r = {r.x / rMag, r.y / rMag, r.z / rMag};

    m_customMount[0][0] = f.x; m_customMount[0][1] = f.y; m_customMount[0][2] = f.z;
    m_customMount[1][0] = u.x; m_customMount[1][1] = u.y; m_customMount[1][2] = u.z;
    m_customMount[2][0] = r.x; m_customMount[2][1] = r.y; m_customMount[2][2] = r.z;

    m_hasCustomMount = true;
    m_showRawOrientation = false;
    m_calStage = 0;
    m_calHint.clear();
    m_calMappingSummary = QString("Fwd:%1 Up:%2 R:%3")
                              .arg(formatAxisRowLabel(f.x, f.y, f.z),
                                   formatAxisRowLabel(u.x, u.y, u.z),
                                   formatAxisRowLabel(r.x, r.y, r.z));

    resetOrientationAndCalibration();
    if (m_calHasGyroBias) {
        m_gyroBiasRaw = m_calLevelGyroBias;
        m_gyroCalibrated = true;
        m_calibCount = 20;
    }
    emit configChanged();
    emit dataChanged();
    return true;
}

PlotQuat PlotterEngine::displayOrientation() const {
    const Quat q = quatNormalize(quatMul(m_tareQuat, m_fusedQuat));
    if (m_showRawOrientation || (m_soloAxis < 0 && !m_invertRoll && !m_invertPitch && !m_invertYaw)) {
        return q;
    }
    double r = 0.0, p = 0.0, y = 0.0;
    quatToEulerRPY(q, r, p, y);
    if (m_invertRoll) r = -r;
    if (m_invertPitch) p = -p;
    if (m_invertYaw) y = -y;
    if (m_soloAxis == 0) {
        p = 0.0;
        y = 0.0;
    } else if (m_soloAxis == 1) {
        r = 0.0;
        y = 0.0;
    } else if (m_soloAxis == 2) {
        r = 0.0;
        p = 0.0;
    }
    return quatFromEulerRPY(r, p, y);
}

double PlotterEngine::fusedRollDeg() const {
    double r = 0.0, p = 0.0, y = 0.0;
    quatToEulerRPY(displayOrientation(), r, p, y);
    return r * (180.0 / M_PI);
}

double PlotterEngine::fusedPitchDeg() const {
    double r = 0.0, p = 0.0, y = 0.0;
    quatToEulerRPY(displayOrientation(), r, p, y);
    return p * (180.0 / M_PI);
}

double PlotterEngine::fusedYawDeg() const {
    double r = 0.0, p = 0.0, y = 0.0;
    quatToEulerRPY(displayOrientation(), r, p, y);
    return y * (180.0 / M_PI);
}

void PlotterEngine::resetOrientationAndCalibration() {
    m_fusedQuat = quatIdentity();
    m_odomQuat = quatIdentity();
    m_tareQuat = quatIdentity();
    m_integralErr = {0.0, 0.0, 0.0};
    m_gyroBiasRaw = {0.0, 0.0, 0.0};
    m_calibSum = {0.0, 0.0, 0.0};
    m_calibMin = {0.0, 0.0, 0.0};
    m_calibMax = {0.0, 0.0, 0.0};
    m_calibCount = 0;
    m_calibAccelMin = {0.0, 0.0, 0.0};
    m_calibAccelMax = {0.0, 0.0, 0.0};
    m_calibAccelCount = 0;
    m_gyroCalibrated = false;
    m_orientationInitialized = false;
    m_hasIntegratedGyro = false;
    m_lastGyroSpeedRad = 0.0;
    m_hasPrevAccel = false;
    m_accelHoldoffSec = 0.0;
    m_accelWindow.clear();
    m_accelWindowTimeSec = 0.0;
    m_steadyAccelPrevMag = 0.0;
    m_steadyAccelSum = 0.0;
    m_steadyAccelDurSec = 0.0;
    m_steadyAccelCount = 0;
    m_corrWindowActive = false;
    m_corrWaitForSettle = false;
    m_corrStartAccelNorm = {0.0, 1.0, 0.0};
    m_corrPrevAccelNorm = {0.0, 1.0, 0.0};
    m_corrQuatDps = quatIdentity();
    m_corrQuatRads = quatIdentity();
    m_corrStepQuatRads = quatIdentity();
    m_corrStepRotVec = {0.0, 0.0, 0.0};
    m_corrStepDt = 0.0;
    m_corrDurSec = 0.0;
    m_corrMaxGyro = 0.0;
    m_corrMaxStepErrRads = 0.0;
    m_corrMaxIntErrRads = 0.0;
    m_corrWinAccelMagMin = 0.0;
    m_corrWinAccelMagMax = 0.0;
    m_corrSampleCount = 0;
    m_corrTiltActiveSamples = 0;
    m_corrConsistentSteps = 0;
    m_accelLp = {0.0, 1.0, 0.0};
    m_accelLpValid = false;
}

void PlotterEngine::resetFusionState() {
    m_gyroTimerValid = false;
    m_accelTimerValid = false;
    resetOrientationAndCalibration();
    m_gyroUsesRadName = false;
    m_gyroUsesDpsName = false;
    m_gyroUsesRawName = false;
    m_gyroAllIntObserved = true;
    m_gyroScaleLockedRads = false;
    m_gyroMaxAbsObserved = 0.0;
    m_gyroPacketCount = 0;
    m_autoDetectedScale = "dps";
    m_accelMagBaseline = 0.0;
    m_accelBaselineValid = false;
    m_accelBaselineConfirmed = false;
    m_imuModeLabel.clear();
    m_calStage = 0;
    m_calHint.clear();
    m_calAccelSamples = 0;
    m_calGyroSamples = 0;
    m_hasCustomMount = false;
    m_calMappingSummary.clear();
    m_showRawOrientation = false;
    m_soloAxis = -1;
    m_invertRoll = false;
    m_invertPitch = false;
    m_invertYaw = false;
}

void PlotterEngine::zeroOrientation() {
    const ImuBinding b = resolveImuBinding();
    if (b.hasGyro) {
        const Vec3 rawG{
            m_channels[b.gyroIdx[0]].curVal,
            m_channels[b.gyroIdx[1]].curVal,
            m_channels[b.gyroIdx[2]].curVal
        };
        const Vec3 *accPtr = nullptr;
        Vec3 rawA;
        if (b.hasAccel) {
            rawA = {
                m_channels[b.accelIdx[0]].curVal,
                m_channels[b.accelIdx[1]].curVal,
                m_channels[b.accelIdx[2]].curVal
            };
            accPtr = &rawA;
        }
        const double sc = gyroUnitToRadPerSec(rawG, accPtr);
        const double speedRad = std::sqrt(rawG.x * rawG.x + rawG.y * rawG.y + rawG.z * rawG.z) * sc;
        // Accept manual zero bias only when board is genuinely still (< 15 deg/s)
        if (speedRad < (15.0 * M_PI / 180.0)) {
            const double diffRad = std::sqrt(
                (rawG.x - m_gyroBiasRaw.x) * (rawG.x - m_gyroBiasRaw.x) +
                (rawG.y - m_gyroBiasRaw.y) * (rawG.y - m_gyroBiasRaw.y) +
                (rawG.z - m_gyroBiasRaw.z) * (rawG.z - m_gyroBiasRaw.z)) * sc;
            if (!m_gyroCalibrated || diffRad >= (1.5 * M_PI / 180.0)) {
                m_gyroBiasRaw = rawG;
            }
            m_gyroCalibrated = true;
            m_calibCount = 20;
        } else if (!m_gyroCalibrated) {
            m_calibCount = 0;
            m_calibAccelCount = 0;
            m_calibSum = {0.0, 0.0, 0.0};
            m_calibMin = {0.0, 0.0, 0.0};
            m_calibMax = {0.0, 0.0, 0.0};
            m_calibAccelMin = {0.0, 0.0, 0.0};
            m_calibAccelMax = {0.0, 0.0, 0.0};
            m_gyroBiasRaw = {0.0, 0.0, 0.0};
        }
    }
    m_integralErr = {0.0, 0.0, 0.0};
    m_tareQuat = quatConj(m_fusedQuat);
    emit configChanged();
    emit dataChanged();
}

PlotterEngine::ImuBinding PlotterEngine::resolveImuBinding() const {
    ImuBinding res;
    struct GroupSlots {
        int idx[3] = {-1, -1, -1};
        int count = 0;
        QString group;
    };
    QVector<GroupSlots> gyroGroups, accelGroups, orientGroups;

    auto addSlot = [](QVector<GroupSlots> &list, const QString &grp, int axis, int chIdx) {
        if (axis < 0 || axis > 2) return;
        for (auto &g : list) {
            if (g.group == grp) {
                if (g.idx[axis] < 0) {
                    g.idx[axis] = chIdx;
                    g.count++;
                }
                return;
            }
        }
        GroupSlots gs;
        gs.group = grp;
        gs.idx[axis] = chIdx;
        gs.count = 1;
        list.append(gs);
    };

    for (int i = 0; i < m_channels.size(); ++i) {
        const ParsedImuTag tag = parseImuChannelTag(m_channels[i].name);
        if (tag.kind == 1) addSlot(gyroGroups, tag.group, tag.axis, i);
        else if (tag.kind == 2) addSlot(accelGroups, tag.group, tag.axis, i);
        else if (tag.kind == 3) addSlot(orientGroups, tag.group, tag.axis, i);
    }

    auto pickFirstComplete = [](const QVector<GroupSlots> &list, int out[3]) -> bool {
        for (const auto &g : list) {
            if (g.idx[0] >= 0 && g.idx[1] >= 0 && g.idx[2] >= 0) {
                out[0] = g.idx[0];
                out[1] = g.idx[1];
                out[2] = g.idx[2];
                return true;
            }
        }
        return false;
    };

    // Check if user explicitly bound X/Y/Z channels to Orientation (Roll/Pitch/Yaw)
    if (m_xChannel < m_channels.size() && m_yChannel < m_channels.size() && m_zChannel < m_channels.size()) {
        const ParsedImuTag tx = parseImuChannelTag(m_channels[m_xChannel].name);
        const ParsedImuTag ty = parseImuChannelTag(m_channels[m_yChannel].name);
        const ParsedImuTag tz = parseImuChannelTag(m_channels[m_zChannel].name);
        if (tx.kind == 3 && ty.kind == 3 && tz.kind == 3) {
            res.hasOrientation = true;
            res.boundIsOrientation = true;
            if (tx.axis >= 0 && ty.axis >= 0 && tz.axis >= 0 &&
                ((1 << tx.axis) | (1 << ty.axis) | (1 << tz.axis)) == 0b111) {
                res.orientIdx[tx.axis] = m_xChannel;
                res.orientIdx[ty.axis] = m_yChannel;
                res.orientIdx[tz.axis] = m_zChannel;
            } else {
                res.orientIdx[0] = m_xChannel;
                res.orientIdx[1] = m_yChannel;
                res.orientIdx[2] = m_zChannel;
            }
        }
    }
    if (!res.hasOrientation) {
        res.hasOrientation = pickFirstComplete(orientGroups, res.orientIdx);
    }

    // Prefer group matching bound X channel when Gyro/Accel are bound
    QString preferredGyroGrp, preferredAccelGrp;
    if (m_xChannel < m_channels.size()) {
        const ParsedImuTag tx = parseImuChannelTag(m_channels[m_xChannel].name);
        if (tx.kind == 1) preferredGyroGrp = tx.group;
        else if (tx.kind == 2) preferredAccelGrp = tx.group;
    }

    if (!preferredGyroGrp.isEmpty()) {
        for (const auto &g : gyroGroups) {
            if (g.group == preferredGyroGrp && g.idx[0] >= 0 && g.idx[1] >= 0 && g.idx[2] >= 0) {
                res.hasGyro = true;
                std::copy(std::begin(g.idx), std::end(g.idx), std::begin(res.gyroIdx));
                break;
            }
        }
    }
    if (!res.hasGyro) {
        res.hasGyro = pickFirstComplete(gyroGroups, res.gyroIdx);
    }

    if (!preferredAccelGrp.isEmpty()) {
        for (const auto &g : accelGroups) {
            if (g.group == preferredAccelGrp && g.idx[0] >= 0 && g.idx[1] >= 0 && g.idx[2] >= 0) {
                res.hasAccel = true;
                std::copy(std::begin(g.idx), std::end(g.idx), std::begin(res.accelIdx));
                break;
            }
        }
    }
    if (!res.hasAccel) {
        res.hasAccel = pickFirstComplete(accelGroups, res.accelIdx);
    }

    return res;
}

QString PlotterEngine::detectAutoScale(const PlotVec3 *rawAccelOpt) const {
    if (m_gyroUsesRadName) return "rads";
    if (m_gyroUsesDpsName) return "dps";
    if (m_gyroUsesRawName) return "raw512";

    if (rawAccelOpt != nullptr) {
        const double aMag = std::sqrt(rawAccelOpt->x * rawAccelOpt->x +
                                      rawAccelOpt->y * rawAccelOpt->y +
                                      rawAccelOpt->z * rawAccelOpt->z);
        if (aMag > 100.0 || (m_gyroAllIntObserved && m_gyroMaxAbsObserved > 250.0)) {
            return "raw512";
        }
        if (m_gyroScaleLockedRads) {
            return "rads";
        }
        return "dps";
    }

    if (m_gyroAllIntObserved && m_gyroMaxAbsObserved > 250.0) {
        return "raw512";
    }
    if (m_gyroScaleLockedRads) {
        return "rads";
    }
    return "dps";
}

double PlotterEngine::gyroUnitToRadPerSec(const PlotVec3 &rawGyro, const PlotVec3 *rawAccelOpt) const {
    auto factorFor = [](const QString &mode) -> double {
        if (mode == "rads") return 1.0;
        if (mode == "raw512") return (M_PI / 180.0) / 64.0;
        if (mode == "raw250") return (M_PI / 180.0) / 131.0;
        if (mode == "raw2000") return (M_PI / 180.0) / 16.4;
        return M_PI / 180.0; // "dps"
    };

    if (m_gyroScaleMode != "auto") {
        return factorFor(m_gyroScaleMode);
    }

    const QString detected = detectAutoScale(rawAccelOpt);
    if (detected == "dps" && rawAccelOpt == nullptr) {
        const double curMax = std::max({std::abs(rawGyro.x), std::abs(rawGyro.y), std::abs(rawGyro.z)});
        if (m_gyroAllIntObserved && curMax > 250.0) {
            return factorFor("raw512");
        }
    }
    return factorFor(detected);
}

void PlotterEngine::updateImuFusion(const QVector<int> &updatedIndices, double dtOverrideSec) {
    if (updatedIndices.isEmpty()) return;

    const ImuBinding b = resolveImuBinding();
    if (!b.hasGyro && !b.hasAccel && !b.hasOrientation) return;

    if (!m_xyzBoardUserOverride && !m_xyzBoardMode) {
        m_xyzBoardMode = true;
        emit configChanged();
    }

    auto hasAnyUpdated = [&](const int idx[3]) -> bool {
        for (int k = 0; k < 3; ++k) {
            if (updatedIndices.contains(idx[k])) return true;
        }
        return false;
    };

    if (b.boundIsOrientation && hasAnyUpdated(b.orientIdx)) {
        const auto &c0 = m_channels[b.orientIdx[0]];
        const auto &c1 = m_channels[b.orientIdx[1]];
        const auto &c2 = m_channels[b.orientIdx[2]];
        const bool isRad = channelLooksLikeRad(c0.name) || channelLooksLikeRad(c1.name) || channelLooksLikeRad(c2.name);
        const double toRad = isRad ? 1.0 : (M_PI / 180.0);
        m_fusedQuat = quatFromEulerRPY(c0.curVal * toRad, c1.curVal * toRad, c2.curVal * toRad);
        m_orientationInitialized = true;
        m_imuModeLabel = isRad ? "Euler (rad)" : "Euler (deg)";
        return;
    }

    const bool gyroUpdated = b.hasGyro && hasAnyUpdated(b.gyroIdx);
    const bool accelUpdated = b.hasAccel && hasAnyUpdated(b.accelIdx);
    if (!gyroUpdated && !accelUpdated) return;

    Vec3 rawAccel{0.0, 0.0, 0.0};
    const Vec3 *rawAccelPtr = nullptr;
    if (b.hasAccel && m_channels[b.accelIdx[0]].count > 0 &&
        m_channels[b.accelIdx[1]].count > 0 && m_channels[b.accelIdx[2]].count > 0) {
        rawAccel = {
            m_channels[b.accelIdx[0]].curVal,
            m_channels[b.accelIdx[1]].curVal,
            m_channels[b.accelIdx[2]].curVal
        };
        rawAccelPtr = &rawAccel;
    }

    // Accumulate raw sensor vectors while 2-gesture Universal Calibration is active
    if (m_calStage == 1 || m_calStage == 2) {
        if (accelUpdated && rawAccelPtr != nullptr) {
            m_calAccelSum.x += rawAccelPtr->x;
            m_calAccelSum.y += rawAccelPtr->y;
            m_calAccelSum.z += rawAccelPtr->z;
            m_calAccelSamples++;
        }
        if (m_calStage == 1 && gyroUpdated && b.hasGyro) {
            m_calGyroSum.x += m_channels[b.gyroIdx[0]].curVal;
            m_calGyroSum.y += m_channels[b.gyroIdx[1]].curVal;
            m_calGyroSum.z += m_channels[b.gyroIdx[2]].curVal;
            m_calGyroSamples++;
        }
    }

    auto refreshAutoScale = [&]() {
        if (!b.hasGyro) return;
        const QString prevAuto = m_autoDetectedScale;
        m_autoDetectedScale = detectAutoScale(rawAccelPtr);
        if (prevAuto != m_autoDetectedScale && m_gyroScaleMode == "auto") {
            resetOrientationAndCalibration();
            emit configChanged();
        }
    };

    double dtGyro = 0.0;
    if (gyroUpdated) {
        m_gyroPacketCount++;
        for (int k = 0; k < 3; ++k) {
            const QString &nm = m_channels[b.gyroIdx[k]].name;
            if (channelLooksLikeRad(nm)) m_gyroUsesRadName = true;
            if (channelLooksLikeDps(nm)) m_gyroUsesDpsName = true;
            if (channelLooksLikeRaw(nm)) m_gyroUsesRawName = true;
        }

        const Vec3 rawGyro{
            m_channels[b.gyroIdx[0]].curVal,
            m_channels[b.gyroIdx[1]].curVal,
            m_channels[b.gyroIdx[2]].curVal
        };

        double curMax = 0.0;
        for (double v : {rawGyro.x, rawGyro.y, rawGyro.z}) {
            const double av = std::abs(v);
            curMax = std::max(curMax, av);
            m_gyroMaxAbsObserved = std::max(m_gyroMaxAbsObserved, av);
            if (std::abs(v - std::round(v)) > 1e-5) {
                m_gyroAllIntObserved = false;
            }
        }

        if (m_gyroScaleLockedRads && m_gyroScaleMode == "auto" && !m_gyroUsesRadName && curMax > 36.0) {
            m_gyroScaleLockedRads = false;
        }

        refreshAutoScale();

        const double scale = gyroUnitToRadPerSec(rawGyro, rawAccelPtr);

        if (dtOverrideSec > 0.0) {
            dtGyro = std::clamp(dtOverrideSec, 0.0001, 0.25);
        } else if (!m_gyroTimerValid) {
            m_gyroTimer.start();
            m_gyroTimerValid = true;
            dtGyro = 0.0;
        } else {
            dtGyro = std::clamp(static_cast<double>(m_gyroTimer.nsecsElapsed()) * 1e-9, 0.001, 0.25);
            m_gyroTimer.restart();
        }

        // Auto gyro zero-rate bias calibration over initial stationary low-variance frames
        const double rawSpeedRad = std::sqrt(rawGyro.x * rawGyro.x + rawGyro.y * rawGyro.y + rawGyro.z * rawGyro.z) * scale;
        constexpr double kMaxBiasSpeedRad = 10.0 * (M_PI / 180.0);
        constexpr double kMaxCalibSpreadRad = 4.0 * (M_PI / 180.0);

        bool accelSteadyForCalib = true;
        Vec3 curAPcb{0.0, 0.0, 0.0};
        if (rawAccelPtr != nullptr) {
            curAPcb = mapSensorToPcb(*rawAccelPtr);
            if (m_accelBaselineValid) {
                const double curAMag = std::sqrt(curAPcb.x * curAPcb.x + curAPcb.y * curAPcb.y + curAPcb.z * curAPcb.z);
                const double gDevNow = std::abs(curAMag - m_accelMagBaseline) / std::max(1e-6, m_accelMagBaseline);
                if (gDevNow >= 0.08) {
                    accelSteadyForCalib = false;
                } else if (m_calibAccelCount > 0) {
                    const Vec3 candAMin{
                        std::min(m_calibAccelMin.x, curAPcb.x),
                        std::min(m_calibAccelMin.y, curAPcb.y),
                        std::min(m_calibAccelMin.z, curAPcb.z)
                    };
                    const Vec3 candAMax{
                        std::max(m_calibAccelMax.x, curAPcb.x),
                        std::max(m_calibAccelMax.y, curAPcb.y),
                        std::max(m_calibAccelMax.z, curAPcb.z)
                    };
                    const double accelSpread = std::max({
                        candAMax.x - candAMin.x,
                        candAMax.y - candAMin.y,
                        candAMax.z - candAMin.z
                    });
                    if (accelSpread >= 0.08 * std::max(1e-6, m_accelMagBaseline)) {
                        accelSteadyForCalib = false;
                    }
                }
            }
        }

        if (!m_gyroCalibrated) {
            if (rawSpeedRad < kMaxBiasSpeedRad && accelSteadyForCalib) {
                if (m_calibCount == 0) {
                    m_calibSum = rawGyro;
                    m_calibMin = rawGyro;
                    m_calibMax = rawGyro;
                    m_calibCount = 1;
                    m_gyroBiasRaw = rawGyro;
                    if (rawAccelPtr != nullptr) {
                        m_calibAccelMin = curAPcb;
                        m_calibAccelMax = curAPcb;
                        m_calibAccelCount = 1;
                    } else {
                        m_calibAccelCount = 0;
                    }
                } else {
                    const Vec3 candMin{
                        std::min(m_calibMin.x, rawGyro.x),
                        std::min(m_calibMin.y, rawGyro.y),
                        std::min(m_calibMin.z, rawGyro.z)
                    };
                    const Vec3 candMax{
                        std::max(m_calibMax.x, rawGyro.x),
                        std::max(m_calibMax.y, rawGyro.y),
                        std::max(m_calibMax.z, rawGyro.z)
                    };
                    const double spreadRad = std::max({
                        candMax.x - candMin.x,
                        candMax.y - candMin.y,
                        candMax.z - candMin.z
                    }) * scale;

                    if (spreadRad < kMaxCalibSpreadRad) {
                        m_calibMin = candMin;
                        m_calibMax = candMax;
                        m_calibSum.x += rawGyro.x;
                        m_calibSum.y += rawGyro.y;
                        m_calibSum.z += rawGyro.z;
                        m_calibCount++;
                        m_gyroBiasRaw = {
                            m_calibSum.x / m_calibCount,
                            m_calibSum.y / m_calibCount,
                            m_calibSum.z / m_calibCount
                        };
                        if (rawAccelPtr != nullptr) {
                            if (m_calibAccelCount == 0) {
                                m_calibAccelMin = curAPcb;
                                m_calibAccelMax = curAPcb;
                                m_calibAccelCount = 1;
                            } else {
                                m_calibAccelMin.x = std::min(m_calibAccelMin.x, curAPcb.x);
                                m_calibAccelMin.y = std::min(m_calibAccelMin.y, curAPcb.y);
                                m_calibAccelMin.z = std::min(m_calibAccelMin.z, curAPcb.z);
                                m_calibAccelMax.x = std::max(m_calibAccelMax.x, curAPcb.x);
                                m_calibAccelMax.y = std::max(m_calibAccelMax.y, curAPcb.y);
                                m_calibAccelMax.z = std::max(m_calibAccelMax.z, curAPcb.z);
                                m_calibAccelCount++;
                            }
                        }
                        if (m_calibCount >= 20) {
                            m_gyroCalibrated = true;
                            emit configChanged();
                        }
                    } else if (m_calibCount >= 16) {
                        m_gyroCalibrated = true;
                        emit configChanged();
                    } else {
                        m_calibCount = 0;
                        m_calibAccelCount = 0;
                        m_calibSum = {0.0, 0.0, 0.0};
                        m_gyroBiasRaw = {0.0, 0.0, 0.0};
                    }
                }
            } else {
                if (m_calibCount >= 16) {
                    m_gyroCalibrated = true;
                    emit configChanged();
                } else {
                    m_calibCount = 0;
                    m_calibAccelCount = 0;
                    m_calibSum = {0.0, 0.0, 0.0};
                    m_gyroBiasRaw = {0.0, 0.0, 0.0};
                }
            }
        }

        const Vec3 biasToSub = (m_gyroCalibrated || m_calibCount > 0) ? m_gyroBiasRaw : Vec3{0.0, 0.0, 0.0};
        const Vec3 unbiasedScaled{
            (rawGyro.x - biasToSub.x) * scale,
            (rawGyro.y - biasToSub.y) * scale,
            (rawGyro.z - biasToSub.z) * scale
        };
        Vec3 omegaPcb = mapSensorToPcb(unbiasedScaled);
        const double omegaMag = std::sqrt(omegaPcb.x * omegaPcb.x + omegaPcb.y * omegaPcb.y + omegaPcb.z * omegaPcb.z);
        constexpr double kDeadbandRad = 0.35 * (M_PI / 180.0);
        if (omegaMag < kDeadbandRad) {
            omegaPcb = {0.0, 0.0, 0.0};
            m_lastGyroSpeedRad = 0.0;
        } else {
            m_lastGyroSpeedRad = omegaMag;
        }

        // Hold integration during the first 3 stationary calibration samples to avoid initial yaw jump
        const bool holdForWarmup = (!m_gyroCalibrated && m_calibCount > 0 && m_calibCount < 3 && rawSpeedRad < kMaxBiasSpeedRad);
        if (!holdForWarmup && dtGyro > 0.0 && omegaMag >= kDeadbandRad) {
            m_hasIntegratedGyro = true;
            const Quat dq = quatFromAxisAngle({
                omegaPcb.x * dtGyro,
                omegaPcb.y * dtGyro,
                omegaPcb.z * dtGyro
            });
            m_fusedQuat = quatNormalize(quatMul(m_fusedQuat, dq));
            m_odomQuat = quatNormalize(quatMul(m_odomQuat, dq));
        }

        if (m_corrWindowActive && m_gyroScaleMode == "auto" &&
            m_autoDetectedScale == "dps" && !m_gyroUsesRadName && !m_gyroUsesDpsName && !m_gyroUsesRawName &&
            dtGyro > 0.0) {
            const Vec3 corrRaw = m_gyroCalibrated
                                     ? Vec3{rawGyro.x - m_gyroBiasRaw.x, rawGyro.y - m_gyroBiasRaw.y, rawGyro.z - m_gyroBiasRaw.z}
                                     : rawGyro;
            const double stepMax = std::max({std::abs(corrRaw.x), std::abs(corrRaw.y), std::abs(corrRaw.z)});
            m_corrMaxGyro = std::max(m_corrMaxGyro, stepMax);
            const Vec3 omegaPcbUnit = mapSensorToPcb(corrRaw);
            const double kDps = M_PI / 180.0;
            m_corrQuatDps = quatNormalize(quatMul(m_corrQuatDps, quatFromAxisAngle({
                omegaPcbUnit.x * kDps * dtGyro,
                omegaPcbUnit.y * kDps * dtGyro,
                omegaPcbUnit.z * kDps * dtGyro
            })));
            const Vec3 rotVecRads{
                omegaPcbUnit.x * dtGyro,
                omegaPcbUnit.y * dtGyro,
                omegaPcbUnit.z * dtGyro
            };
            const Quat stepDqRads = quatFromAxisAngle(rotVecRads);
            m_corrQuatRads = quatNormalize(quatMul(m_corrQuatRads, stepDqRads));
            m_corrStepQuatRads = quatNormalize(quatMul(m_corrStepQuatRads, stepDqRads));
            m_corrStepRotVec.x += rotVecRads.x;
            m_corrStepRotVec.y += rotVecRads.y;
            m_corrStepRotVec.z += rotVecRads.z;
            m_corrStepDt += dtGyro;
            m_corrDurSec += dtGyro;
            m_corrSampleCount++;
        }
    }

    if (accelUpdated && rawAccelPtr != nullptr) {
        if (!gyroUpdated) {
            refreshAutoScale();
        }
        const Vec3 aPcb = mapSensorToPcb(*rawAccelPtr);
        const double aMag = std::sqrt(aPcb.x * aPcb.x + aPcb.y * aPcb.y + aPcb.z * aPcb.z);
        if (aMag > 1e-6) {
            const Vec3 aNorm{aPcb.x / aMag, aPcb.y / aMag, aPcb.z / aMag};

            double dtA = 0.02;
            if (dtOverrideSec > 0.0) {
                dtA = std::clamp(dtOverrideSec, 0.0001, 0.25);
            } else if (!m_accelTimerValid) {
                m_accelTimer.start();
                m_accelTimerValid = true;
                dtA = 0.02;
            } else {
                dtA = std::clamp(static_cast<double>(m_accelTimer.nsecsElapsed()) * 1e-9, 0.001, 0.25);
                m_accelTimer.restart();
            }

            m_accelHoldoffSec = std::max(0.0, m_accelHoldoffSec - dtA);

            if (!m_accelBaselineValid) {
                m_accelMagBaseline = aMag;
                m_accelBaselineValid = true;
                m_accelBaselineConfirmed = false;
                m_steadyAccelPrevMag = aMag;
                m_steadyAccelSum = aMag;
                m_steadyAccelDurSec = dtA;
                m_steadyAccelCount = 1;
            } else {
                const double runMean = m_steadyAccelSum / std::max(1, m_steadyAccelCount);
                const bool steadySample = (!b.hasGyro || m_lastGyroSpeedRad < (5.0 * M_PI / 180.0)) &&
                                          runMean > 1e-6 &&
                                          (std::abs(aMag - runMean) / runMean) < 0.06 &&
                                          (!m_hasPrevAccel || vecAngleRad(aNorm, m_prevAccelNorm) < (5.0 * M_PI / 180.0));
                if (steadySample) {
                    m_steadyAccelCount++;
                    m_steadyAccelSum += aMag;
                    m_steadyAccelDurSec += dtA;
                } else {
                    m_steadyAccelCount = 1;
                    m_steadyAccelSum = aMag;
                    m_steadyAccelDurSec = dtA;
                }
                m_steadyAccelPrevMag = aMag;

                if (m_steadyAccelCount >= 5 && m_steadyAccelDurSec >= 0.18) {
                    const double sustainedMag = m_steadyAccelSum / m_steadyAccelCount;
                    const double baseShift = std::abs(sustainedMag - m_accelMagBaseline) / std::max(1e-6, m_accelMagBaseline);
                    if (baseShift < 0.12) {
                        if (m_steadyAccelDurSec >= 0.45) {
                            m_accelBaselineConfirmed = true;
                        }
                    } else if (!m_accelBaselineConfirmed) {
                        m_accelMagBaseline = sustainedMag;
                        if (m_steadyAccelDurSec >= 0.45) {
                            m_accelBaselineConfirmed = true;
                        }
                        m_accelHoldoffSec = 0.0;
                        m_integralErr = {0.0, 0.0, 0.0};
                        m_orientationInitialized = false;
                        m_accelWindow.clear();
                    } else if ((m_steadyAccelCount >= 8 && m_steadyAccelDurSec >= 0.75) ||
                               (!isPlausiblePhysical1g(m_accelMagBaseline) && isPlausiblePhysical1g(sustainedMag) &&
                                m_steadyAccelCount >= 5 && m_steadyAccelDurSec >= 0.30)) {
                        m_accelMagBaseline = sustainedMag;
                        m_accelBaselineConfirmed = true;
                        m_accelHoldoffSec = 0.0;
                        m_integralErr = {0.0, 0.0, 0.0};
                        m_orientationInitialized = false;
                        m_accelWindow.clear();
                    }
                }
            }

            const double gDev = std::abs(aMag - m_accelMagBaseline) / std::max(1e-6, m_accelMagBaseline);

            auto computeWAccel = [&](double dev) -> double {
                if (dev <= 0.08) return 1.0;
                if (dev < 0.25) return 1.0 - (dev - 0.08) / (0.25 - 0.08);
                return 0.0;
            };
            double wAccel = computeWAccel(gDev);

            double wWin = 1.0;
            if (b.hasGyro) {
                const double baseDenom = std::max(1e-6, m_accelMagBaseline);
                const Vec3 uBody{aPcb.x / baseDenom, aPcb.y / baseDenom, aPcb.z / baseDenom};
                const Vec3 uOdom = quatRotateVec(m_odomQuat, uBody);
                m_accelWindowTimeSec += dtA;
                m_accelWindow.append({m_accelWindowTimeSec, uOdom});
                while (m_accelWindow.size() > 1 &&
                       ((m_accelWindowTimeSec - m_accelWindow.first().tSec) > (0.85 + 1e-9) ||
                        m_accelWindow.size() > 256)) {
                    m_accelWindow.removeFirst();
                }

                const int m = m_accelWindow.size();
                QVector<double> xs, ys, zs;
                xs.reserve(m);
                ys.reserve(m);
                zs.reserve(m);
                for (const auto &s : m_accelWindow) {
                    xs.append(s.uOdom.x);
                    ys.append(s.uOdom.y);
                    zs.append(s.uOdom.z);
                }
                const int mid = m / 2;
                std::nth_element(xs.begin(), xs.begin() + mid, xs.end());
                std::nth_element(ys.begin(), ys.begin() + mid, ys.end());
                std::nth_element(zs.begin(), zs.begin() + mid, zs.end());
                const Vec3 uMed{xs[mid], ys[mid], zs[mid]};

                QVector<double> dists;
                dists.reserve(m);
                for (const auto &s : m_accelWindow) {
                    const double dx = s.uOdom.x - uMed.x;
                    const double dy = s.uOdom.y - uMed.y;
                    const double dz = s.uOdom.z - uMed.z;
                    dists.append(std::sqrt(dx * dx + dy * dy + dz * dz));
                }
                const int p65Idx = std::clamp(static_cast<int>(std::floor(0.65 * (m - 1))), 0, m - 1);
                std::nth_element(dists.begin(), dists.begin() + p65Idx, dists.end());
                const double d65 = dists[p65Idx];
                const double dCur = std::sqrt(
                    (uOdom.x - uMed.x) * (uOdom.x - uMed.x) +
                    (uOdom.y - uMed.y) * (uOdom.y - uMed.y) +
                    (uOdom.z - uMed.z) * (uOdom.z - uMed.z));

                double w65 = 1.0;
                if (d65 >= 0.048) w65 = 0.0;
                else if (d65 > 0.028) w65 = (0.048 - d65) / (0.048 - 0.028);

                double wCur = 1.0;
                if (dCur >= 0.065) wCur = 0.0;
                else if (dCur > 0.035) wCur = (0.065 - dCur) / (0.065 - 0.035);

                wWin = std::min(w65, wCur);

                if (m_hasPrevAccel) {
                    const double stepAngleExcess = std::max(0.0, vecAngleRad(aNorm, m_prevAccelNorm) - m_lastGyroSpeedRad * dtA);
                    if (gDev > 0.15 || stepAngleExcess > 0.08) {
                        m_accelHoldoffSec = std::max(m_accelHoldoffSec, 0.15);
                    }
                }
            }

            if (gDev < 0.03 && (!b.hasGyro || wWin > 0.5) && m_accelHoldoffSec <= 0.0) {
                m_accelMagBaseline = 0.99 * m_accelMagBaseline + 0.01 * aMag;
            }

            m_prevAccelPcb = aPcb;
            m_prevAccelNorm = aNorm;
            m_hasPrevAccel = true;

            if (b.hasGyro) {
                wAccel *= wWin;
                if (m_accelHoldoffSec > 0.0) {
                    wAccel = 0.0;
                }
            }

            // Tilt-correlation auto-upgrade from "dps" -> "rads" for unitless fractional rad/s streams
            bool didScaleUpgrade = false;
            if (b.hasGyro && m_gyroScaleMode == "auto" && m_autoDetectedScale == "dps" &&
                !m_gyroUsesRadName && !m_gyroUsesDpsName && !m_gyroUsesRawName) {
                if (!m_corrWindowActive) {
                    const bool canStartAfterAbort = !m_corrWaitForSettle || (m_accelHoldoffSec <= 0.0 && wWin > 0.5);
                    if (gDev <= 0.025 && canStartAfterAbort) {
                        m_corrWaitForSettle = false;
                        m_corrWindowActive = true;
                        m_corrStartAccelNorm = aNorm;
                        m_corrPrevAccelNorm = aNorm;
                        m_corrQuatDps = quatIdentity();
                        m_corrQuatRads = quatIdentity();
                        m_corrStepQuatRads = quatIdentity();
                        m_corrStepRotVec = {0.0, 0.0, 0.0};
                        m_corrStepDt = 0.0;
                        m_corrDurSec = 0.0;
                        m_corrMaxGyro = 0.0;
                        m_corrMaxStepErrRads = 0.0;
                        m_corrMaxIntErrRads = 0.0;
                        m_corrWinAccelMagMin = aMag;
                        m_corrWinAccelMagMax = aMag;
                        m_corrSampleCount = 0;
                        m_corrTiltActiveSamples = 0;
                        m_corrConsistentSteps = 0;
                    }
                } else {
                    m_corrWinAccelMagMin = std::min(m_corrWinAccelMagMin, aMag);
                    m_corrWinAccelMagMax = std::max(m_corrWinAccelMagMax, aMag);

                    if (m_corrStepDt > 0.0) {
                        const Vec3 stepPred = quatRotateVec(quatConj(m_corrStepQuatRads), m_corrPrevAccelNorm);
                        const double stepErr = vecAngleRad(aNorm, stepPred);
                        m_corrMaxStepErrRads = std::max(m_corrMaxStepErrRads, stepErr);

                        const Vec3 expectedDelta = vecCross(m_corrPrevAccelNorm, m_corrStepRotVec);
                        const double expNorm = std::sqrt(expectedDelta.x * expectedDelta.x +
                                                         expectedDelta.y * expectedDelta.y +
                                                         expectedDelta.z * expectedDelta.z);
                        if (expNorm > 0.25 * m_corrStepDt) {
                            m_corrTiltActiveSamples++;
                            const Vec3 actualDelta{
                                aNorm.x - m_corrPrevAccelNorm.x,
                                aNorm.y - m_corrPrevAccelNorm.y,
                                aNorm.z - m_corrPrevAccelNorm.z
                            };
                            const double dotDelta = expectedDelta.x * actualDelta.x +
                                                    expectedDelta.y * actualDelta.y +
                                                    expectedDelta.z * actualDelta.z;
                            if (dotDelta > 0.0) {
                                m_corrConsistentSteps++;
                            }
                        }
                        m_corrStepQuatRads = quatIdentity();
                        m_corrStepRotVec = {0.0, 0.0, 0.0};
                        m_corrStepDt = 0.0;
                    }

                    const double accelTiltRad = vecAngleRad(aNorm, m_corrStartAccelNorm);
                    const Vec3 gPredDps = quatRotateVec(quatConj(m_corrQuatDps), m_corrStartAccelNorm);
                    const Vec3 gPredRads = quatRotateVec(quatConj(m_corrQuatRads), m_corrStartAccelNorm);
                    const double errIfDps = vecAngleRad(aNorm, gPredDps);
                    const double errIfRads = vecAngleRad(aNorm, gPredRads);
                    m_corrMaxIntErrRads = std::max(m_corrMaxIntErrRads, errIfRads);

                    const double aMagSpread = (m_corrWinAccelMagMax - m_corrWinAccelMagMin) / std::max(1e-6, m_accelMagBaseline);
                    const double accelStepRate = vecAngleRad(aNorm, m_corrPrevAccelNorm) / std::max(0.005, dtA);

                    if (gDev > 0.07 || m_corrMaxGyro > 36.0 || m_corrMaxStepErrRads > (15.0 * M_PI / 180.0)) {
                        m_corrWindowActive = false;
                        m_corrWaitForSettle = true;
                    } else if (accelTiltRad > (25.0 * M_PI / 180.0) &&
                               m_corrSampleCount >= 5 && m_corrDurSec >= 0.30 &&
                               m_corrTiltActiveSamples >= 4 &&
                               m_corrConsistentSteps >= static_cast<int>(0.80 * m_corrTiltActiveSamples) &&
                               gDev <= 0.06 && aMagSpread <= 0.05 &&
                               !m_gyroAllIntObserved && m_corrMaxGyro <= 36.0 &&
                               errIfRads < 0.15 * accelTiltRad &&
                               m_corrMaxIntErrRads < 0.20 * accelTiltRad + (3.0 * M_PI / 180.0) &&
                               errIfRads < 0.25 * errIfDps) {
                        m_gyroScaleLockedRads = true;
                        refreshAutoScale();
                        wAccel = computeWAccel(gDev);
                        didScaleUpgrade = true;
                    } else {
                        const Vec3 rawGyroCur{
                            m_channels[b.gyroIdx[0]].curVal,
                            m_channels[b.gyroIdx[1]].curVal,
                            m_channels[b.gyroIdx[2]].curVal
                        };
                        const Vec3 corrRawCur = m_gyroCalibrated
                                                    ? Vec3{rawGyroCur.x - m_gyroBiasRaw.x, rawGyroCur.y - m_gyroBiasRaw.y, rawGyroCur.z - m_gyroBiasRaw.z}
                                                    : rawGyroCur;
                        const double curCorrMax = std::max({std::abs(corrRawCur.x), std::abs(corrRawCur.y), std::abs(corrRawCur.z)});
                        const bool settledQuiet = (gDev <= 0.025 && accelStepRate < 0.25);
                        const bool smallReset = (accelTiltRad < (3.0 * M_PI / 180.0) && m_corrSampleCount > 50) ||
                                                (accelTiltRad < (5.0 * M_PI / 180.0) && m_corrSampleCount >= 10 && curCorrMax < 0.15);
                        if (settledQuiet && smallReset) {
                            m_corrStartAccelNorm = aNorm;
                            m_corrPrevAccelNorm = aNorm;
                            m_corrQuatDps = quatIdentity();
                            m_corrQuatRads = quatIdentity();
                            m_corrStepQuatRads = quatIdentity();
                            m_corrStepRotVec = {0.0, 0.0, 0.0};
                            m_corrStepDt = 0.0;
                            m_corrDurSec = 0.0;
                            m_corrMaxGyro = 0.0;
                            m_corrMaxStepErrRads = 0.0;
                            m_corrMaxIntErrRads = 0.0;
                            m_corrWinAccelMagMin = aMag;
                            m_corrWinAccelMagMax = aMag;
                            m_corrSampleCount = 0;
                            m_corrTiltActiveSamples = 0;
                            m_corrConsistentSteps = 0;
                        }
                    }
                    if (!didScaleUpgrade) {
                        m_corrPrevAccelNorm = aNorm;
                    }
                }
            }

            if (b.hasGyro) {
                if (!m_orientationInitialized) {
                    const double winSpanSec = m_accelWindow.isEmpty() ? 0.0 : (m_accelWindowTimeSec - m_accelWindow.first().tSec);
                    if (wAccel > 0.5 && m_accelWindow.size() >= 3 && winSpanSec >= (0.16 - 1e-9) &&
                        wWin > 0.5 && m_accelHoldoffSec <= 0.0) {
                        const Quat qTilt = quatShortestArcToUp(aNorm);
                        if (m_hasIntegratedGyro) {
                            double r0 = 0.0, p0 = 0.0, y0 = 0.0;
                            quatToEulerRPY(m_fusedQuat, r0, p0, y0);
                            m_fusedQuat = quatNormalize(quatMul(quatFromAxisAngle({0.0, y0, 0.0}), qTilt));
                        } else {
                            m_fusedQuat = qTilt;
                        }
                        m_orientationInitialized = true;
                    }
                } else if (wAccel > 0.0) {
                    const Quat &q = m_fusedQuat;
                    // World UP (0,1,0) expressed in body frame (row 1 of R)
                    const Vec3 gEst{
                        2.0 * (q.x * q.y + q.w * q.z),
                        1.0 - 2.0 * (q.x * q.x + q.z * q.z),
                        2.0 * (q.y * q.z - q.w * q.x)
                    };
                    const Vec3 err = vecCross(aNorm, gEst);
                    const double errAngle = vecAngleRad(aNorm, gEst);
                    const double wEff = wAccel;
                    const double kp = std::min(1.8 * wEff, 0.25 / std::max(1e-4, dtA));
                    const double ki = (errAngle < (6.0 * M_PI / 180.0)) ? (0.20 * wEff) : 0.0;
                    m_integralErr.x = std::clamp(m_integralErr.x + err.x * ki * dtA, -0.08, 0.08);
                    m_integralErr.y = std::clamp(m_integralErr.y + err.y * ki * dtA, -0.08, 0.08);
                    m_integralErr.z = std::clamp(m_integralErr.z + err.z * ki * dtA, -0.08, 0.08);

                    const Vec3 corr{
                        kp * err.x + m_integralErr.x,
                        kp * err.y + m_integralErr.y,
                        kp * err.z + m_integralErr.z
                    };
                    m_fusedQuat = quatNormalize(quatMul(m_fusedQuat, quatFromAxisAngle({
                        corr.x * dtA,
                        corr.y * dtA,
                        corr.z * dtA
                    })));
                }
            } else {
                // Accel-only fallback: exponential low-pass filter on gravity vector
                if (!m_accelLpValid || !m_orientationInitialized) {
                    m_accelLp = aNorm;
                    m_accelLpValid = true;
                    m_orientationInitialized = true;
                } else if (wAccel > 0.0) {
                    const double alpha = std::exp(-(dtA * wAccel) / 0.14);
                    Vec3 blended{
                        alpha * m_accelLp.x + (1.0 - alpha) * aNorm.x,
                        alpha * m_accelLp.y + (1.0 - alpha) * aNorm.y,
                        alpha * m_accelLp.z + (1.0 - alpha) * aNorm.z
                    };
                    const double bn = std::sqrt(blended.x * blended.x + blended.y * blended.y + blended.z * blended.z);
                    if (bn > 1e-6) {
                        m_accelLp = {blended.x / bn, blended.y / bn, blended.z / bn};
                    }
                }
                m_fusedQuat = quatShortestArcToUp(m_accelLp);
            }
        }
    }

    if (b.hasGyro && b.hasAccel) {
        m_imuModeLabel = "6-DOF Fusion";
    } else if (b.hasGyro) {
        m_imuModeLabel = "Gyro-Only";
    } else if (b.hasAccel) {
        m_imuModeLabel = "Accel-LP";
    }
}

void PlotterEngine::setWindowSize(int w) {
    w = std::clamp(w, 20, MaxHistory);
    if (m_windowSize == w) return;
    m_windowSize = w;
    const int maxPan = std::max(0, sampleCount() - m_windowSize);
    if (m_panOffset > maxPan) m_panOffset = maxPan;
    emit configChanged();
}

void PlotterEngine::setPanOffset(int offset) {
    const int maxPan = std::max(0, sampleCount() - m_windowSize);
    offset = std::clamp(offset, 0, maxPan);
    if (m_panOffset == offset) return;
    m_panOffset = offset;
    emit configChanged();
}

void PlotterEngine::setYStep(double step) {
    if (step < 0.0 || !std::isfinite(step)) step = 0.0;
    if (qFuzzyCompare(m_yStep + 1.0, step + 1.0)) return;
    m_yStep = step;
    emit configChanged();
}

void PlotterEngine::setYAutoScale(bool v) {
    if (m_yAutoScale == v) return;
    m_yAutoScale = v;
    emit configChanged();
}

void PlotterEngine::setYMin(double v) {
    if (!std::isfinite(v) || qFuzzyCompare(m_yMin + 1.0, v + 1.0)) return;
    m_yMin = v;
    if (m_yMax <= m_yMin) m_yMax = m_yMin + 1.0;
    emit configChanged();
}

void PlotterEngine::setYMax(double v) {
    if (!std::isfinite(v) || qFuzzyCompare(m_yMax + 1.0, v + 1.0)) return;
    m_yMax = v;
    if (m_yMax <= m_yMin) m_yMin = m_yMax - 1.0;
    emit configChanged();
}

void PlotterEngine::setXChannel(int idx) {
    if (idx < 0) idx = 0;
    if (m_xChannel == idx) return;
    m_xChannel = idx;
    emit configChanged();
}

void PlotterEngine::setYChannel(int idx) {
    if (idx < 0) idx = 0;
    if (m_yChannel == idx) return;
    m_yChannel = idx;
    emit configChanged();
}

void PlotterEngine::setZChannel(int idx) {
    if (idx < 0) idx = 0;
    if (m_zChannel == idx) return;
    m_zChannel = idx;
    emit configChanged();
}

void PlotterEngine::clear() {
    stopDemo();
    m_channels.clear();
    m_lineBuffer.clear();
    m_panOffset = 0;
    m_sampleRateHz = 0.0;
    m_rateFrameSamples = 0;
    m_rateSeenChannels.clear();
    m_rateTimer.restart();
    m_rateTickGapTimer.restart();
    m_xyzBoardMode = false;
    m_xyzBoardUserOverride = false;
    resetFusionState();
    emit channelsChanged();
    emit dataChanged();
    emit configChanged();
}

void PlotterEngine::toggleChannel(int index) {
    if (index < 0 || index >= m_channels.size()) return;
    m_channels[index].visible = !m_channels[index].visible;
    emit channelsChanged();
    emit dataChanged();
}

void PlotterEngine::setAllChannelsVisible(bool visible) {
    for (auto &ch : m_channels) ch.visible = visible;
    emit channelsChanged();
    emit dataChanged();
}

void PlotterEngine::zoomX(double factor) {
    if (factor <= 0.0) return;
    const int next = static_cast<int>(std::round(m_windowSize * factor));
    setWindowSize(next);
}

void PlotterEngine::panBy(int deltaSamples) {
    setPanOffset(m_panOffset + deltaSamples);
}

void PlotterEngine::resetView() {
    m_panOffset = 0;
    m_windowSize = 250;
    m_yAutoScale = true;
    m_yStep = 0.0;
    emit configChanged();
}

void PlotterEngine::toggleDemo() {
    if (m_demoTimer.isActive()) {
        stopDemo();
    } else {
        clear();
        m_xyzBoardMode = false;
        m_xyzBoardUserOverride = false;
        m_paused = false;
        m_demoPhase = 0.0;
        m_demoTimer.start();
        emit demoChanged();
        emit configChanged();
    }
}

void PlotterEngine::stopDemo() {
    if (!m_demoTimer.isActive()) return;
    m_demoTimer.stop();
    emit demoChanged();
}

void PlotterEngine::onDemoTick() {
    if (m_paused) return;
    const auto &path = duinoVectorPath();
    const int n = path.size();
    // Emit 2 points per 20ms tick (~100 Hz) so the full DUINO vector logo stays crisp in the 250-pt window
    for (int step = 0; step < 2; ++step) {
        const int idx = static_cast<int>(m_demoPhase) % n;
        const QPointF pt = path[idx];
        const double z = 1.5 + 0.35 * std::sin((m_demoPhase / n) * 2.0 * M_PI);
        const double pwm = ((idx % 24) < 10) ? 3.0 : 0.0;

        feedLine(QString(">Beam X:%1,Beam Y:%2,Depth Z:%3,Clock PWM:%4")
                     .arg(pt.x(), 0, 'f', 3)
                     .arg(pt.y(), 0, 'f', 3)
                     .arg(z, 0, 'f', 3)
                     .arg(pwm, 0, 'f', 2),
                 0.01);
        m_demoPhase += 1.0;
    }
}

QString PlotterEngine::exportCsv(const QString &directory) const {
    if (m_channels.isEmpty()) return {};
    const QString targetDir = directory.isEmpty() ? QDir::homePath() : directory;
    const QString stamp = QDateTime::currentDateTime().toString("yyyyMMdd_HHmmss");
    const QString outPath = targetDir + "/duino_plot_" + stamp + ".csv";

    QFile f(outPath);
    if (!f.open(QIODevice::WriteOnly | QIODevice::Truncate | QIODevice::Text)) {
        return {};
    }
    QTextStream ts(&f);
    ts << "sample";
    for (const auto &ch : m_channels) {
        QString safeName = ch.name;
        safeName.replace('"', "\"\"");
        ts << ",\"" << safeName << "\"";
    }
    ts << "\n";

    const int rows = sampleCount();
    for (int r = 0; r < rows; ++r) {
        ts << r;
        for (const auto &ch : m_channels) {
            ts << ",";
            if (r < ch.samples.size()) {
                ts << QString::number(ch.samples[r], 'g', 8);
            }
        }
        ts << "\n";
    }
    return outPath;
}

// ============================================================================
// SerialPlotterView (Native C++ QQuickPaintedItem Renderer)
// ============================================================================

SerialPlotterView::SerialPlotterView(QQuickItem *parent) : QQuickPaintedItem(parent) {
    setAcceptHoverEvents(true);
    setAcceptedMouseButtons(Qt::LeftButton | Qt::RightButton);
    setAntialiasing(true);
    setOpaquePainting(true);
}

void SerialPlotterView::setEngine(PlotterEngine *eng) {
    if (m_engine == eng) return;
    if (m_engine) {
        disconnect(m_engine, nullptr, this, nullptr);
    }
    m_engine = eng;
    if (m_engine) {
        connect(m_engine, &PlotterEngine::dataChanged, this, [this] { update(); });
        connect(m_engine, &PlotterEngine::configChanged, this, [this] { update(); });
        connect(m_engine, &PlotterEngine::channelsChanged, this, [this] { update(); });
    }
    emit engineChanged();
    update();
}

void SerialPlotterView::setBgColor(const QColor &c) {
    if (m_bgColor == c) return;
    m_bgColor = c;
    emit styleChanged();
    update();
}

void SerialPlotterView::setGridColor(const QColor &c) {
    if (m_gridColor == c) return;
    m_gridColor = c;
    emit styleChanged();
    update();
}

void SerialPlotterView::setTextColor(const QColor &c) {
    if (m_textColor == c) return;
    m_textColor = c;
    emit styleChanged();
    update();
}

void SerialPlotterView::setMutedColor(const QColor &c) {
    if (m_mutedColor == c) return;
    m_mutedColor = c;
    emit styleChanged();
    update();
}

void SerialPlotterView::setAccentColor(const QColor &c) {
    if (m_accentColor == c) return;
    m_accentColor = c;
    emit styleChanged();
    update();
}

void SerialPlotterView::setCameraFront() {
    m_orbitYaw = 0.0;
    m_orbitPitch = 0.0;
    m_orbitZoom = 1.0;
    update();
}

void SerialPlotterView::setCameraTop() {
    m_orbitYaw = 0.0;
    m_orbitPitch = 1.45;
    m_orbitZoom = 1.0;
    update();
}

void SerialPlotterView::resetCamera() {
    m_orbitYaw = 0.65;
    m_orbitPitch = 0.42;
    m_orbitZoom = 1.0;
    update();
}

void SerialPlotterView::setOrbitCamera(double yawRad, double pitchRad, double zoom) {
    m_orbitYaw = yawRad;
    m_orbitPitch = std::clamp(pitchRad, -1.45, 1.45);
    m_orbitZoom = std::clamp(zoom, 0.45, 2.8);
    update();
}

void SerialPlotterView::hoverMoveEvent(QHoverEvent *event) {
    m_hovering = true;
    m_hoverPos = event->position();
    update();
}

void SerialPlotterView::hoverLeaveEvent(QHoverEvent *) {
    m_hovering = false;
    update();
}

void SerialPlotterView::mousePressEvent(QMouseEvent *event) {
    if (event->button() == Qt::LeftButton) {
        m_dragging = true;
        m_lastDragPos = event->position();
        m_dragAccumX = 0.0;
        event->accept();
    }
}

void SerialPlotterView::mouseMoveEvent(QMouseEvent *event) {
    m_hovering = true;
    m_hoverPos = event->position();
    if (!m_dragging || !m_engine) {
        update();
        return;
    }

    const QPointF delta = event->position() - m_lastDragPos;
    m_lastDragPos = event->position();

    if (m_engine->viewMode() == "xyz") {
        m_orbitYaw += delta.x() * 0.012;
        m_orbitPitch = std::clamp(m_orbitPitch + delta.y() * 0.012, -1.45, 1.45);
        update();
    } else if (m_engine->viewMode() == "waveform") {
        const double plotW = std::max(40.0, width() - 68.0);
        const double samplesPerPx = static_cast<double>(m_engine->windowSize()) / plotW;
        m_dragAccumX += delta.x() * samplesPerPx;
        const int step = static_cast<int>(std::trunc(m_dragAccumX));
        if (step != 0) {
            m_dragAccumX -= step;
            if (!m_engine->paused() && step > 0) {
                m_engine->setPaused(true);
            }
            m_engine->panBy(step);
        }
    }
}

void SerialPlotterView::mouseReleaseEvent(QMouseEvent *) {
    m_dragging = false;
}

void SerialPlotterView::mouseDoubleClickEvent(QMouseEvent *) {
    if (!m_engine) return;
    if (m_engine->viewMode() == "xyz") {
        m_orbitYaw = 0.65;
        m_orbitPitch = 0.42;
        m_orbitZoom = 1.0;
        update();
    } else {
        m_engine->resetView();
    }
}

void SerialPlotterView::wheelEvent(QWheelEvent *event) {
    if (!m_engine) return;
    const double dy = event->angleDelta().y();
    if (dy == 0.0) return;

    if (m_engine->viewMode() == "xyz") {
        m_orbitZoom = std::clamp(m_orbitZoom * (dy > 0 ? 1.12 : 0.89), 0.45, 2.8);
        update();
    } else if (event->modifiers() & Qt::ShiftModifier) {
        // Shift + Scroll adjusts manual Y step size
        double step = m_engine->yStep();
        if (step <= 0.0) step = 1.0;
        step = (dy > 0) ? (step * 0.5) : (step * 2.0);
        if (step < 0.01) step = 0.01;
        if (step > 10000.0) step = 10000.0;
        m_engine->setYStep(step);
    } else {
        m_engine->zoomX(dy > 0 ? 0.8 : 1.25);
    }
    event->accept();
}

void SerialPlotterView::paint(QPainter *p) {
    const QRectF full(0, 0, width(), height());
    p->fillRect(full, m_bgColor);
    p->setRenderHint(QPainter::Antialiasing, true);

    if (!m_engine || m_engine->channels().isEmpty()) {
        paintEmptyState(p, full);
        return;
    }

    const QString mode = m_engine->viewMode();
    if (mode == "xy") {
        paintXY(p, full);
    } else if (mode == "xyz") {
        paintXYZ(p, full);
    } else if (m_engine->stackedLanes()) {
        paintStackedLanes(p, full);
    } else {
        paintWaveform(p, full);
    }
}

void SerialPlotterView::paintEmptyState(QPainter *p, const QRectF &area) {
    // Subtle oscilloscope background grid
    QPen gridPen(m_gridColor);
    gridPen.setWidthF(1.0);
    gridPen.setStyle(Qt::DotLine);
    p->setPen(gridPen);
    const double step = 36.0;
    for (double x = step; x < area.width(); x += step) {
        p->drawLine(QPointF(x, 0), QPointF(x, area.height()));
    }
    for (double y = step; y < area.height(); y += step) {
        p->drawLine(QPointF(0, y), QPointF(area.width(), y));
    }

    QFont titleFont("monospace", 11, QFont::DemiBold);
    p->setFont(titleFont);
    p->setPen(m_textColor);
    p->drawText(area.adjusted(16, -22, -16, 0), Qt::AlignCenter,
                "Waiting for serial data — stream values with  pin(3).readVolts.plot(\"Pin 3 V\");");

    QFont subFont("monospace", 9);
    p->setFont(subFont);
    p->setPen(m_mutedColor);
    p->drawText(area.adjusted(16, 22, -16, 0), Qt::AlignCenter,
                "Supports  >Name:Val  ·  Label: 3.21  ·  CSV (120, 450)  ·  Click 'Demo' above to preview Wave / XY / 3D XYZ");
}

void SerialPlotterView::paintWaveform(QPainter *p, const QRectF &area) {
    const double leftM = 54.0;
    const double rightM = 14.0;
    const double topM = 10.0;
    const double bottomM = 24.0;
    const QRectF plot(area.left() + leftM, area.top() + topM,
                      std::max(40.0, area.width() - leftM - rightM),
                      std::max(30.0, area.height() - topM - bottomM));

    const auto &channels = m_engine->channels();
    const int win = m_engine->windowSize();
    const int pan = m_engine->panOffset();
    const bool norm = m_engine->normalizeY();
    const bool stepDraw = m_engine->stepMode();

    // Compute visible Y range
    double yLo = 0.0, yHi = 1.0;
    if (norm) {
        yLo = 0.0;
        yHi = 100.0;
    } else if (!m_engine->yAutoScale()) {
        yLo = m_engine->yMin();
        yHi = m_engine->yMax();
    } else {
        bool any = false;
        double mn = 0.0, mx = 0.0;
        for (const auto &ch : channels) {
            if (!ch.visible || ch.samples.isEmpty()) continue;
            const int endIdx = std::max(0, static_cast<int>(ch.samples.size()) - pan);
            const int startIdx = std::max(0, endIdx - win);
            for (int i = startIdx; i < endIdx; ++i) {
                const double v = ch.samples[i];
                if (!any) { mn = mx = v; any = true; }
                else {
                    if (v < mn) mn = v;
                    if (v > mx) mx = v;
                }
            }
        }
        if (!any) { yLo = 0.0; yHi = 1.0; }
        else {
            double pad = (mx - mn) * 0.12;
            if (pad < 1e-6) pad = std::max(0.5, std::abs(mn) * 0.1);
            yLo = mn - pad;
            yHi = mx + pad;
        }
    }

    const double span = std::max(1e-9, yHi - yLo);
    const double yStepVal = (m_engine->yStep() > 0.0 && !norm)
                                ? m_engine->yStep()
                                : computeNiceStep(span, std::max(3, static_cast<int>(plot.height() / 38.0)));

    // Snap auto grid bounds slightly to clean ticks when auto-scaling
    if (m_engine->yAutoScale() && !norm && m_engine->yStep() > 0.0) {
        yLo = std::floor(yLo / yStepVal) * yStepVal;
        yHi = std::ceil(yHi / yStepVal) * yStepVal;
    }
    const double finalSpan = std::max(1e-9, yHi - yLo);

    // Draw horizontal grid & Y-axis labels
    QFont axisFont("monospace", 9);
    p->setFont(axisFont);

    const double firstTick = std::ceil(yLo / yStepVal) * yStepVal;
    int safetyTicks = 0;
    for (double yv = firstTick; yv <= yHi + yStepVal * 1e-6 && safetyTicks < 60; yv += yStepVal, ++safetyTicks) {
        const double py = plot.bottom() - ((yv - yLo) / finalSpan) * plot.height();
        if (py < plot.top() - 2 || py > plot.bottom() + 2) continue;

        const bool isZero = (std::abs(yv) < yStepVal * 1e-4);
        QPen gp(isZero ? m_mutedColor : m_gridColor);
        gp.setWidthF(isZero ? 1.2 : 1.0);
        gp.setStyle(isZero ? Qt::DashLine : Qt::SolidLine);
        p->setPen(gp);
        p->drawLine(QPointF(plot.left(), py), QPointF(plot.right(), py));

        p->setPen(m_mutedColor);
        const QString lbl = norm ? (QString::number(static_cast<int>(std::round(yv))) + "%") : formatAxisVal(yv);
        p->drawText(QRectF(2, py - 8, leftM - 8, 16), Qt::AlignRight | Qt::AlignVCenter, lbl);
    }

    // Draw vertical grid & X-axis sample labels
    const int xDivs = std::clamp(static_cast<int>(plot.width() / 110.0), 3, 10);
    const int totalSamples = m_engine->sampleCount();
    const int rightSample = std::max(0, totalSamples - pan);
    const int leftSample = std::max(0, rightSample - win);

    for (int d = 0; d <= xDivs; ++d) {
        const double frac = static_cast<double>(d) / xDivs;
        const double px = plot.left() + frac * plot.width();
        QPen gp(m_gridColor);
        gp.setStyle(Qt::DotLine);
        p->setPen(gp);
        p->drawLine(QPointF(px, plot.top()), QPointF(px, plot.bottom()));

        p->setPen(m_mutedColor);
        const int sNum = leftSample + static_cast<int>(std::round(frac * win));
        p->drawText(QRectF(px - 28, plot.bottom() + 2, 56, 18), Qt::AlignCenter, QString::number(sNum));
    }

    // Plot border
    p->setBrush(Qt::NoBrush);
    p->setPen(QPen(m_gridColor, 1.0));
    p->drawRect(plot);

    // Draw channel waveforms
    p->save();
    p->setClipRect(plot.adjusted(0, -1, 0, 1));

    for (const auto &ch : channels) {
        if (!ch.visible || ch.samples.isEmpty()) continue;
        const int n = ch.samples.size();
        const int endIdx = std::max(0, n - pan);
        const int startIdx = std::max(0, endIdx - win);
        const int count = endIdx - startIdx;
        if (count < 1) continue;

        double chLo = ch.minVal, chHi = ch.maxVal;
        if (norm) {
            chLo = ch.samples[startIdx];
            chHi = chLo;
            for (int i = startIdx; i < endIdx; ++i) {
                chLo = std::min(chLo, ch.samples[i]);
                chHi = std::max(chHi, ch.samples[i]);
            }
            if (chHi - chLo < 1e-9) { chLo -= 0.5; chHi += 0.5; }
        }

        QPainterPath path;
        const double denomX = std::max(1, win - 1);
        const int xOffset = std::max(0, win - count);
        QPointF prevPt;
        for (int k = 0; k < count; ++k) {
            const double rawV = ch.samples[startIdx + k];
            const double mappedV = norm ? (((rawV - chLo) / (chHi - chLo)) * 100.0) : rawV;
            const double px = plot.left() + (static_cast<double>(xOffset + k) / denomX) * plot.width();
            const double py = plot.bottom() - ((mappedV - yLo) / finalSpan) * plot.height();
            if (k == 0) {
                path.moveTo(px, py);
            } else {
                if (stepDraw) {
                    path.lineTo(px, prevPt.y());
                }
                path.lineTo(px, py);
            }
            prevPt = QPointF(px, py);
        }

        // Subtle glow under-stroke + crisp main waveform
        p->setBrush(Qt::NoBrush);
        QColor glow = ch.color;
        glow.setAlpha(45);
        p->setPen(QPen(glow, 4.5, Qt::SolidLine, Qt::RoundCap, Qt::RoundJoin));
        p->drawPath(path);

        p->setPen(QPen(ch.color, 1.8, Qt::SolidLine, Qt::RoundCap, Qt::RoundJoin));
        p->drawPath(path);

        // Live head dot
        p->setBrush(ch.color);
        p->setPen(Qt::NoPen);
        p->drawEllipse(prevPt, 3.0, 3.0);
        p->setBrush(Qt::NoBrush);
    }
    p->restore();

    // Hover crosshair + live HUD tooltip
    if (m_hovering && plot.contains(m_hoverPos)) {
        const double hx = m_hoverPos.x();
        QPen crossPen(m_accentColor);
        crossPen.setStyle(Qt::DashLine);
        crossPen.setWidthF(1.0);
        p->setPen(crossPen);
        p->drawLine(QPointF(hx, plot.top()), QPointF(hx, plot.bottom()));

        const double frac = (hx - plot.left()) / plot.width();
        const int slot = std::clamp(static_cast<int>(std::round(frac * std::max(1, win - 1))), 0, win - 1);

        QStringList rows;
        QVector<QColor> rowColors;
        rows << QString("Sample #%1").arg(leftSample + slot);
        rowColors << m_mutedColor;

        for (const auto &ch : channels) {
            if (!ch.visible || ch.samples.isEmpty()) continue;
            const int endIdx = std::max(0, static_cast<int>(ch.samples.size()) - pan);
            const int startIdx = std::max(0, endIdx - win);
            const int count = endIdx - startIdx;
            const int xOffset = std::max(0, win - count);
            const int idxInWin = slot - xOffset;
            if (idxInWin >= 0 && idxInWin < count) {
                const double val = ch.samples[startIdx + idxInWin];
                rows << QString("%1: %2").arg(ch.name, formatAxisVal(val));
                rowColors << ch.color;

                // Highlight point on curve
                if (!norm) {
                    const double py = plot.bottom() - ((val - yLo) / finalSpan) * plot.height();
                    if (py >= plot.top() && py <= plot.bottom()) {
                        p->setBrush(ch.color);
                        p->setPen(QPen(m_bgColor, 1.5));
                        p->drawEllipse(QPointF(hx, py), 4.0, 4.0);
                    }
                }
            }
        }

        if (rows.size() > 1) {
            QFont tipFont("monospace", 9);
            p->setFont(tipFont);
            QFontMetricsF fm(tipFont);
            double maxW = 0.0;
            for (const auto &r : rows) maxW = std::max(maxW, fm.horizontalAdvance(r));
            const double boxW = maxW + 18.0;
            const double boxH = rows.size() * 15.0 + 10.0;
            double bx = hx + 12.0;
            if (bx + boxW > plot.right() - 4.0) bx = hx - boxW - 12.0;
            const double by = plot.top() + 8.0;

            QColor boxBg = m_bgColor;
            boxBg.setAlpha(232);
            p->setBrush(boxBg);
            p->setPen(QPen(m_gridColor, 1.0));
            p->drawRoundedRect(QRectF(bx, by, boxW, boxH), 4.0, 4.0);

            for (int i = 0; i < rows.size(); ++i) {
                p->setPen(rowColors[i]);
                p->drawText(QRectF(bx + 9.0, by + 5.0 + i * 15.0, boxW - 14.0, 15.0),
                            Qt::AlignLeft | Qt::AlignVCenter, rows[i]);
            }
        }
    }
}

void SerialPlotterView::paintStackedLanes(QPainter *p, const QRectF &area) {
    const auto &channels = m_engine->channels();
    QVector<int> vis;
    for (int i = 0; i < channels.size(); ++i) {
        if (channels[i].visible) vis.append(i);
    }
    if (vis.isEmpty()) {
        paintEmptyState(p, area);
        return;
    }

    const double leftM = 58.0;
    const double rightM = 14.0;
    const double topM = 8.0;
    const double bottomM = 8.0;
    const double gap = 6.0;
    const double availH = std::max(40.0, area.height() - topM - bottomM - gap * (vis.size() - 1));
    const double laneH = availH / vis.size();
    const int win = m_engine->windowSize();
    const int pan = m_engine->panOffset();
    const bool stepDraw = m_engine->stepMode();

    QFont lblFont("monospace", 8);
    p->setFont(lblFont);

    for (int row = 0; row < vis.size(); ++row) {
        const auto &ch = channels[vis[row]];
        const QRectF lane(area.left() + leftM, topM + row * (laneH + gap),
                          std::max(40.0, area.width() - leftM - rightM), laneH);

        p->setPen(QPen(m_gridColor, 1.0));
        p->drawRect(lane);

        const int n = ch.samples.size();
        const int endIdx = std::max(0, n - pan);
        const int startIdx = std::max(0, endIdx - win);
        const int count = endIdx - startIdx;
        if (count < 1) continue;

        double mn = ch.samples[startIdx], mx = mn;
        for (int i = startIdx; i < endIdx; ++i) {
            mn = std::min(mn, ch.samples[i]);
            mx = std::max(mx, ch.samples[i]);
        }
        double pad = (mx - mn) * 0.15;
        if (pad < 1e-6) pad = 0.5;
        const double yLo = mn - pad;
        const double yHi = mx + pad;
        const double span = std::max(1e-9, yHi - yLo);

        // Midline
        QPen midPen(m_gridColor);
        midPen.setStyle(Qt::DotLine);
        p->setPen(midPen);
        p->drawLine(QPointF(lane.left(), lane.center().y()), QPointF(lane.right(), lane.center().y()));

        // Lane Y-axis labels
        p->setPen(m_mutedColor);
        p->drawText(QRectF(2, lane.top(), leftM - 6, 13), Qt::AlignRight | Qt::AlignTop, formatAxisVal(mx));
        p->drawText(QRectF(2, lane.bottom() - 13, leftM - 6, 13), Qt::AlignRight | Qt::AlignBottom, formatAxisVal(mn));

        // Channel badge inside top-left of lane
        p->setPen(ch.color);
        p->drawText(lane.adjusted(6, 2, -6, -2), Qt::AlignLeft | Qt::AlignTop,
                    QString("%1  [%2]").arg(ch.name, formatAxisVal(ch.curVal)));

        QPainterPath path;
        const double denomX = std::max(1, win - 1);
        const int xOffset = std::max(0, win - count);
        QPointF prevPt;
        for (int k = 0; k < count; ++k) {
            const double px = lane.left() + (static_cast<double>(xOffset + k) / denomX) * lane.width();
            const double py = lane.bottom() - ((ch.samples[startIdx + k] - yLo) / span) * lane.height();
            if (k == 0) path.moveTo(px, py);
            else {
                if (stepDraw) path.lineTo(px, prevPt.y());
                path.lineTo(px, py);
            }
            prevPt = QPointF(px, py);
        }

        p->save();
        p->setClipRect(lane);
        p->setBrush(Qt::NoBrush);
        QColor glow = ch.color;
        glow.setAlpha(40);
        p->setPen(QPen(glow, 4.0));
        p->drawPath(path);
        p->setPen(QPen(ch.color, 1.7));
        p->drawPath(path);
        p->restore();
    }
}

void SerialPlotterView::paintXY(QPainter *p, const QRectF &area) {
    const auto &channels = m_engine->channels();
    const int xi = m_engine->xChannel();
    const int yi = m_engine->yChannel();
    if (xi >= channels.size() || yi >= channels.size()) {
        p->setPen(m_mutedColor);
        p->setFont(QFont("monospace", 10));
        p->drawText(area, Qt::AlignCenter, "2D XY Mode needs at least 2 channels (e.g. X and Y). Click 'Demo' to preview.");
        return;
    }

    const auto &chX = channels[xi];
    const auto &chY = channels[yi];
    const int n = std::min(chX.samples.size(), chY.samples.size());
    const int win = m_engine->windowSize();
    const int pan = m_engine->panOffset();
    const int endIdx = std::max(0, n - pan);
    const int startIdx = std::max(0, endIdx - win);
    const int count = endIdx - startIdx;
    if (count < 2) return;

    // Use overall observed channel bounds so the XY oscilloscope frame stays rock-solid
    // while `pts` acts cleanly as phosphor persistence / trail length (never jumping or resizing!)
    double xLo = chX.minVal, xHi = chX.maxVal;
    double yLo = chY.minVal, yHi = chY.maxVal;
    const double xPad = std::max(0.25, (xHi - xLo) * 0.10);
    const double yPad = std::max(0.25, (yHi - yLo) * 0.10);
    xLo -= xPad; xHi += xPad;
    yLo -= yPad; yHi += yPad;

    // Adapt XY viewport aspect ratio smoothly from full signal bounds (square for circles, wide for sweeps)
    const double dataAspect = std::clamp((xHi - xLo) / std::max(1e-6, yHi - yLo), 0.85, 3.5);
    const double maxW = std::max(80.0, area.width() - 150.0);
    const double maxH = std::max(60.0, area.height() - 44.0);
    double boxH = maxH;
    double boxW = boxH * dataAspect;
    if (boxW > maxW) {
        boxW = maxW;
        boxH = boxW / dataAspect;
    }
    const QRectF sq((area.width() - boxW) * 0.5, (area.height() - boxH) * 0.5 - 6.0, boxW, boxH);

    // Grid
    p->setBrush(Qt::NoBrush);
    p->setPen(QPen(m_gridColor, 1.0));
    p->drawRect(sq);
    QPen dotPen(m_gridColor);
    dotPen.setStyle(Qt::DotLine);
    p->setPen(dotPen);
    for (int d = 1; d < 4; ++d) {
        const double fx = sq.left() + (sq.width() * d) / 4.0;
        const double fy = sq.top() + (sq.height() * d) / 4.0;
        p->drawLine(QPointF(fx, sq.top()), QPointF(fx, sq.bottom()));
        p->drawLine(QPointF(sq.left(), fy), QPointF(sq.right(), fy));
    }

    // Fading trail segments (phosphor oscilloscope look!)
    auto toPt = [&](int idx) -> QPointF {
        const double px = sq.left() + ((chX.samples[idx] - xLo) / std::max(1e-9, xHi - xLo)) * sq.width();
        const double py = sq.bottom() - ((chY.samples[idx] - yLo) / std::max(1e-9, yHi - yLo)) * sq.height();
        return {px, py};
    };

    p->save();
    p->setClipRect(sq);
    QPointF prev = toPt(startIdx);
    double minPx = prev.x(), maxPx = prev.x(), minPy = prev.y(), maxPy = prev.y();
    for (int i = startIdx + 1; i < endIdx; ++i) {
        const QPointF cur = toPt(i);
        minPx = std::min(minPx, cur.x());
        maxPx = std::max(maxPx, cur.x());
        minPy = std::min(minPy, cur.y());
        maxPy = std::max(maxPy, cur.y());
        const double age = static_cast<double>(i - startIdx) / std::max(1, count - 1);
        QColor c = m_accentColor;
        c.setAlpha(static_cast<int>(35 + age * 220));
        p->setPen(QPen(c, 1.2 + age * 1.4, Qt::SolidLine, Qt::RoundCap));
        p->drawLine(prev, cur);
        prev = cur;
    }
    m_lastXYScreenBounds = QRectF(QPointF(minPx, minPy), QPointF(maxPx, maxPy));
    // Bright head dot
    p->setBrush(m_accentColor);
    p->setPen(QPen(m_textColor, 1.5));
    p->drawEllipse(prev, 4.5, 4.5);
    p->restore();

    // Axis labels (full-width centered X label so it never clips on narrow boxes)
    p->setFont(QFont("monospace", 9));
    p->setPen(chX.color);
    p->drawText(QRectF(area.left() + 8, sq.bottom() + 4, area.width() - 16, 16), Qt::AlignCenter,
                QString("X: %1 (%2)").arg(chX.name, formatAxisVal(chX.curVal)));
    p->setPen(chY.color);
    p->drawText(QRectF(4, sq.top(), std::max(40.0, sq.left() - 10), 32), Qt::AlignRight | Qt::AlignTop,
                QString("Y: %1\n%2").arg(chY.name, formatAxisVal(chY.curVal)));
}

void SerialPlotterView::paintXYZ(QPainter *p, const QRectF &area) {
    const auto &channels = m_engine->channels();
    const int xi = m_engine->xChannel();
    const int yi = m_engine->yChannel();
    const int zi = m_engine->zChannel();
    if (xi >= channels.size() || yi >= channels.size() || zi >= channels.size()) {
        p->setPen(m_mutedColor);
        p->setFont(QFont("monospace", 10));
        p->drawText(area, Qt::AlignCenter, "3D XYZ Mode needs at least 3 channels (X, Y, Z). Click 'Demo' to preview 3D orbit!");
        return;
    }

    const auto &chX = channels[xi];
    const auto &chY = channels[yi];
    const auto &chZ = channels[zi];
    const int n = std::min({chX.samples.size(), chY.samples.size(), chZ.samples.size()});
    const int win = m_engine->windowSize();
    const int pan = m_engine->panOffset();
    const int endIdx = std::max(0, n - pan);
    const int startIdx = std::max(0, endIdx - win);
    const int count = endIdx - startIdx;
    if (count < 1) return;

    const QPointF center = area.center();
    const double scale = std::min(area.width(), area.height()) * 0.31 * m_orbitZoom;

    auto toCamera = [&](Vec3 v) -> Vec3 {
        // Apply user orbit camera (yaw around Y, pitch around X)
        const double cy = std::cos(m_orbitYaw), sy = std::sin(m_orbitYaw);
        const double rx = v.x * cy + v.z * sy;
        const double rz1 = -v.x * sy + v.z * cy;
        const double cp = std::cos(m_orbitPitch), sp = std::sin(m_orbitPitch);
        const double ry = v.y * cp - rz1 * sp;
        const double rz = v.y * sp + rz1 * cp;
        return {rx, ry, rz};
    };

    auto projectCam = [&](Vec3 c) -> QPointF {
        const double persp = 3.6 / (3.6 - c.z * 0.85);
        return {center.x() + c.x * scale * persp, center.y() - c.y * scale * persp};
    };

    auto project = [&](Vec3 v) -> QPointF {
        return projectCam(toCamera(v));
    };

    // Draw 3D wireframe bounding cube (-1..1)
    static const Vec3 verts[8] = {
        {-1, -1, -1}, {1, -1, -1}, {1, 1, -1}, {-1, 1, -1},
        {-1, -1,  1}, {1, -1,  1}, {1, 1,  1}, {-1, 1,  1}
    };
    static const int edges[12][2] = {
        {0,1},{1,2},{2,3},{3,0},
        {4,5},{5,6},{6,7},{7,4},
        {0,4},{1,5},{2,6},{3,7}
    };
    QPen cubePen(m_gridColor, 1.0);
    p->setPen(cubePen);
    for (const auto &e : edges) {
        p->drawLine(project(verts[e[0]]), project(verts[e[1]]));
    }

    // Draw RGB origin axes
    const QPointF o2d = project({0, 0, 0});
    const QPointF ax2d = project({1.15, 0, 0});
    const QPointF ay2d = project({0, 1.15, 0});
    const QPointF az2d = project({0, 0, 1.15});

    p->setFont(QFont("monospace", 9, QFont::Bold));
    p->setPen(QPen(QColor("#ff5c7c"), 1.6));
    p->drawLine(o2d, ax2d);
    p->drawText(ax2d + QPointF(4, 3), "X");

    p->setPen(QPen(QColor("#34d399"), 1.6));
    p->drawLine(o2d, ay2d);
    p->drawText(ay2d + QPointF(4, 3), "Y");

    p->setPen(QPen(QColor("#60a5fa"), 1.6));
    p->drawLine(o2d, az2d);
    p->drawText(az2d + QPointF(4, 3), "Z");

    QString boardHudLine;
    if (m_engine->xyzBoardMode()) {
        Quat boardQuat = quatIdentity();
        double rollRad = 0.0, pitchRad = 0.0, yawRad = 0.0;
        const QString imuMode = m_engine->imuModeText();
        if (!imuMode.isEmpty()) {
            boardQuat = m_engine->displayOrientation();
            quatToEulerRPY(boardQuat, rollRad, pitchRad, yawRad);
            boardHudLine = QString("Mode: %1 · %2 · %3 · Roll %4° · Pitch %5° · Yaw %6°")
                               .arg(imuMode, m_engine->gyroScaleLabel(), m_engine->imuAxisLabel())
                               .arg(rollRad * (180.0 / M_PI), 0, 'f', 1)
                               .arg(pitchRad * (180.0 / M_PI), 0, 'f', 1)
                               .arg(yawRad * (180.0 / M_PI), 0, 'f', 1);
        } else {
            const bool isRad = channelLooksLikeRad(chX.name) || channelLooksLikeRad(chY.name) || channelLooksLikeRad(chZ.name);
            const double toRad = isRad ? 1.0 : (M_PI / 180.0);
            rollRad  = chX.curVal * toRad;
            pitchRad = chY.curVal * toRad;
            yawRad   = chZ.curVal * toRad;
            boardQuat = quatFromEulerRPY(rollRad, pitchRad, yawRad);
            boardHudLine = QString("Mode: Euler (%1) · Roll %2° · Pitch %3° · Yaw %4°")
                               .arg(isRad ? "rad" : "deg")
                               .arg(rollRad * (180.0 / M_PI), 0, 'f', 1)
                               .arg(pitchRad * (180.0 / M_PI), 0, 'f', 1)
                               .arg(yawRad * (180.0 / M_PI), 0, 'f', 1);
        }

        static const Vec3 pcb[8] = {
            {-0.85, -0.09, -0.52}, {0.85, -0.09, -0.52}, {0.85, 0.09, -0.52}, {-0.85, 0.09, -0.52},
            {-0.85, -0.09,  0.52}, {0.85, -0.09,  0.52}, {0.85, 0.09,  0.52}, {-0.85, 0.09,  0.52}
        };
        Vec3 camVerts[8];
        QPointF pt[8];
        for (int i = 0; i < 8; ++i) {
            const Vec3 worldV = quatRotateVec(boardQuat, pcb[i]);
            camVerts[i] = toCamera(worldV);
            pt[i] = projectCam(camVerts[i]);
        }

        m_lastBoardNoseScreen = project(quatRotateVec(boardQuat, {0.85, 0.0, 0.0}));
        m_lastBoardRightScreen = project(quatRotateVec(boardQuat, {0.0, 0.0, 0.52}));

        // Outward-CCW face winding for proper screen-space back-face culling
        struct FaceSpec {
            int idx[4];
            QColor fill;
            bool isTop;
        };
        QColor topCol = m_accentColor;
        topCol.setAlpha(215);
        QColor botCol("#1e293b");
        botCol.setAlpha(230);
        QColor frontCol("#ffb84d");
        frontCol.setAlpha(235);
        QColor sideCol = m_accentColor.darker(150);
        sideCol.setAlpha(205);

        const FaceSpec faces[6] = {
            {{3, 7, 6, 2}, topCol,   true},  // Top (+Y)
            {{0, 1, 5, 4}, botCol,   false}, // Bottom (-Y)
            {{1, 2, 6, 5}, frontCol, false}, // Front USB nose (+X)
            {{0, 4, 7, 3}, sideCol,  false}, // Tail (-X)
            {{0, 3, 2, 1}, sideCol,  false}, // Left (-Z)
            {{4, 5, 6, 7}, sideCol,  false}, // Right (+Z)
        };

        QVector<int> visibleFaces;
        visibleFaces.reserve(6);
        double depth[6];
        for (int f = 0; f < 6; ++f) {
            const QPointF p0 = pt[faces[f].idx[0]];
            const QPointF p1 = pt[faces[f].idx[1]];
            const QPointF p2 = pt[faces[f].idx[2]];
            const double area2 = (p1.x() - p0.x()) * (p2.y() - p0.y()) -
                                 (p1.y() - p0.y()) * (p2.x() - p0.x());
            if (area2 < -1e-3) {
                visibleFaces.append(f);
            }
            depth[f] = 0.25 * (camVerts[faces[f].idx[0]].z + camVerts[faces[f].idx[1]].z +
                               camVerts[faces[f].idx[2]].z + camVerts[faces[f].idx[3]].z);
        }
        std::sort(visibleFaces.begin(), visibleFaces.end(), [&](int a, int b) { return depth[a] < depth[b]; });
        m_lastBoardVisibleFaces = visibleFaces.size();

        for (int fIdx : visibleFaces) {
            const auto &f = faces[fIdx];
            QPolygonF poly;
            poly << pt[f.idx[0]] << pt[f.idx[1]] << pt[f.idx[2]] << pt[f.idx[3]];
            p->setBrush(f.fill);
            p->setPen(QPen(f.isTop ? m_accentColor.lighter(120) : m_accentColor, 1.5));
            p->drawPolygon(poly);

            if (f.isTop) {
                // Draw onboard MCU square + forward nose arrow on top PCB face
                auto topPt = [&](double x, double z) {
                    return project(quatRotateVec(boardQuat, {x, 0.095, z}));
                };
                QPolygonF mcu;
                mcu << topPt(-0.22, -0.22) << topPt(0.22, -0.22) << topPt(0.22, 0.22) << topPt(-0.22, 0.22);
                p->setBrush(QColor(15, 23, 42, 215));
                p->setPen(QPen(m_textColor, 1.0));
                p->drawPolygon(mcu);

                p->setPen(QPen(QColor("#ffb84d"), 2.2, Qt::SolidLine, Qt::RoundCap, Qt::RoundJoin));
                const QPointF arrTail = topPt(0.30, 0.0);
                const QPointF arrTip  = topPt(0.76, 0.0);
                const QPointF arrL    = topPt(0.58, -0.14);
                const QPointF arrR    = topPt(0.58,  0.14);
                p->drawLine(arrTail, arrTip);
                p->drawLine(arrTip, arrL);
                p->drawLine(arrTip, arrR);
            }
        }
        p->setBrush(Qt::NoBrush);
    } else {
        // 3D XYZ Trajectory Trail Mode
        constexpr double kMinTrailSpan = 1.0;
        const bool uniform = m_engine->uniformTrailScale();

        auto to3D = [&](int idx) -> Vec3 {
            if (uniform) {
                const double xMid = 0.5 * (chX.minVal + chX.maxVal);
                const double yMid = 0.5 * (chY.minVal + chY.maxVal);
                const double zMid = 0.5 * (chZ.minVal + chZ.maxVal);
                const double xSpan = std::max(0.0, chX.maxVal - chX.minVal);
                const double ySpan = std::max(0.0, chY.maxVal - chY.minVal);
                const double zSpan = std::max(0.0, chZ.maxVal - chZ.minVal);
                const double sharedSpan = std::max({xSpan, ySpan, zSpan, kMinTrailSpan});
                const double invScale = 1.76 / sharedSpan;
                return {
                    (chX.samples[idx] - xMid) * invScale,
                    (chY.samples[idx] - yMid) * invScale,
                    (chZ.samples[idx] - zMid) * invScale
                };
            }
            auto normAxis = [&](const PlotChannel &c) -> QPair<double, double> {
                double lo = c.minVal, hi = c.maxVal;
                if (hi - lo < kMinTrailSpan) {
                    const double mid = 0.5 * (lo + hi);
                    lo = mid - 0.5 * kMinTrailSpan;
                    hi = mid + 0.5 * kMinTrailSpan;
                }
                return {lo, hi};
            };
            const auto [xLo, xHi] = normAxis(chX);
            const auto [yLo, yHi] = normAxis(chY);
            const auto [zLo, zHi] = normAxis(chZ);
            return {
                ((chX.samples[idx] - xLo) / (xHi - xLo)) * 1.76 - 0.88,
                ((chY.samples[idx] - yLo) / (yHi - yLo)) * 1.76 - 0.88,
                ((chZ.samples[idx] - zLo) / (zHi - zLo)) * 1.76 - 0.88
            };
        };

        QPointF prev = project(to3D(startIdx));
        double minPx = prev.x(), maxPx = prev.x(), minPy = prev.y(), maxPy = prev.y();
        for (int i = startIdx + 1; i < endIdx; ++i) {
            const QPointF cur = project(to3D(i));
            minPx = std::min(minPx, cur.x());
            maxPx = std::max(maxPx, cur.x());
            minPy = std::min(minPy, cur.y());
            maxPy = std::max(maxPy, cur.y());
            const double age = static_cast<double>(i - startIdx) / std::max(1, count - 1);
            QColor c = m_accentColor;
            c.setAlpha(static_cast<int>(30 + age * 225));
            p->setPen(QPen(c, 1.2 + age * 1.8, Qt::SolidLine, Qt::RoundCap));
            p->drawLine(prev, cur);
            prev = cur;
        }
        m_lastTrailScreenBounds = QRectF(QPointF(minPx, minPy), QPointF(maxPx, maxPy));

        // Vector from origin to live head point
        QPen vecPen(QColor("#ffb84d"), 1.5, Qt::DashLine);
        p->setPen(vecPen);
        p->drawLine(o2d, prev);

        p->setBrush(m_accentColor);
        p->setPen(QPen(m_textColor, 1.5));
        p->drawEllipse(prev, 5.0, 5.0);
    }

    // HUD readout in top-left corner + orbit hint in bottom-left
    p->setFont(QFont("monospace", 9));
    p->setPen(QColor("#ff5c7c"));
    p->drawText(10, 18, QString("X: %1 = %2").arg(chX.name, formatAxisVal(chX.curVal)));
    p->setPen(QColor("#34d399"));
    p->drawText(10, 34, QString("Y: %1 = %2").arg(chY.name, formatAxisVal(chY.curVal)));
    p->setPen(QColor("#60a5fa"));
    p->drawText(10, 50, QString("Z: %1 = %2").arg(chZ.name, formatAxisVal(chZ.curVal)));

    if (!boardHudLine.isEmpty()) {
        p->setPen(QColor("#ffb84d"));
        p->drawText(10, 68, boardHudLine);
    }

    p->setPen(m_mutedColor);
    p->drawText(10, area.height() - 10, "Drag to orbit · Scroll to zoom · Double-click to reset");
}
