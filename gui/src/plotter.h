#pragma once

#include <QColor>
#include <QElapsedTimer>
#include <QObject>
#include <QPointF>
#include <QQuickPaintedItem>
#include <QRectF>
#include <QSet>
#include <QString>
#include <QStringList>
#include <QTimer>
#include <QVariantList>
#include <QVector>

class Theme;

struct PlotVec3 {
    double x = 0.0;
    double y = 0.0;
    double z = 0.0;
};

struct PlotQuat {
    double w = 1.0;
    double x = 0.0;
    double y = 0.0;
    double z = 0.0;
};

struct PlotChannel {
    QString name;
    QColor color;
    bool visible = true;
    QVector<double> samples; // Ring-capped to maxHistory
    double curVal = 0.0;
    double minVal = 0.0;
    double maxVal = 0.0;
    double sumVal = 0.0;
    qint64 count = 0;
};

class PlotterEngine : public QObject {
    Q_OBJECT

    Q_PROPERTY(QVariantList channels READ channelsVariant NOTIFY channelsChanged)
    Q_PROPERTY(QStringList channelNames READ channelNames NOTIFY channelsChanged)
    Q_PROPERTY(int channelCount READ channelCount NOTIFY channelsChanged)
    Q_PROPERTY(int sampleCount READ sampleCount NOTIFY dataChanged)
    Q_PROPERTY(double sampleRateHz READ sampleRateHz NOTIFY dataChanged)

    Q_PROPERTY(bool paused READ paused WRITE setPaused NOTIFY configChanged)
    Q_PROPERTY(QString viewMode READ viewMode WRITE setViewMode NOTIFY configChanged) // "waveform", "xy", "xyz"
    Q_PROPERTY(bool stackedLanes READ stackedLanes WRITE setStackedLanes NOTIFY configChanged)
    Q_PROPERTY(bool normalizeY READ normalizeY WRITE setNormalizeY NOTIFY configChanged)
    Q_PROPERTY(bool stepMode READ stepMode WRITE setStepMode NOTIFY configChanged)
    Q_PROPERTY(bool xyzBoardMode READ xyzBoardMode WRITE setXyzBoardMode NOTIFY configChanged)
    Q_PROPERTY(bool uniformTrailScale READ uniformTrailScale WRITE setUniformTrailScale NOTIFY configChanged)
    Q_PROPERTY(QString gyroScaleMode READ gyroScaleMode WRITE setGyroScaleMode NOTIFY configChanged)
    Q_PROPERTY(QString gyroScaleLabel READ gyroScaleLabel NOTIFY configChanged)
    Q_PROPERTY(int imuAxisPreset READ imuAxisPreset WRITE setImuAxisPreset NOTIFY configChanged)
    Q_PROPERTY(QString imuAxisLabel READ imuAxisLabel NOTIFY configChanged)
    Q_PROPERTY(bool gyroCalibrated READ gyroCalibrated NOTIFY configChanged)

    // Universal 2-Gesture Calibration & Axis Debug Controls
    Q_PROPERTY(int calibrationStage READ calibrationStage NOTIFY configChanged)
    Q_PROPERTY(QString calibrationHint READ calibrationHint NOTIFY configChanged)
    Q_PROPERTY(bool hasCustomCalibration READ hasCustomCalibration NOTIFY configChanged)
    Q_PROPERTY(QString calMappingSummary READ calMappingSummary NOTIFY configChanged)
    Q_PROPERTY(bool showRawOrientation READ showRawOrientation WRITE setShowRawOrientation NOTIFY configChanged)
    Q_PROPERTY(int soloAxis READ soloAxis WRITE setSoloAxis NOTIFY configChanged)
    Q_PROPERTY(bool invertRoll READ invertRoll WRITE setInvertRoll NOTIFY configChanged)
    Q_PROPERTY(bool invertPitch READ invertPitch WRITE setInvertPitch NOTIFY configChanged)
    Q_PROPERTY(bool invertYaw READ invertYaw WRITE setInvertYaw NOTIFY configChanged)
    Q_PROPERTY(double rollDeg READ fusedRollDeg NOTIFY dataChanged)
    Q_PROPERTY(double pitchDeg READ fusedPitchDeg NOTIFY dataChanged)
    Q_PROPERTY(double yawDeg READ fusedYawDeg NOTIFY dataChanged)

    Q_PROPERTY(int windowSize READ windowSize WRITE setWindowSize NOTIFY configChanged)
    Q_PROPERTY(int panOffset READ panOffset WRITE setPanOffset NOTIFY configChanged)
    Q_PROPERTY(double yStep READ yStep WRITE setYStep NOTIFY configChanged) // 0 = auto
    Q_PROPERTY(bool yAutoScale READ yAutoScale WRITE setYAutoScale NOTIFY configChanged)
    Q_PROPERTY(double yMin READ yMin WRITE setYMin NOTIFY configChanged)
    Q_PROPERTY(double yMax READ yMax WRITE setYMax NOTIFY configChanged)

    Q_PROPERTY(int xChannel READ xChannel WRITE setXChannel NOTIFY configChanged)
    Q_PROPERTY(int yChannel READ yChannel WRITE setYChannel NOTIFY configChanged)
    Q_PROPERTY(int zChannel READ zChannel WRITE setZChannel NOTIFY configChanged)
    Q_PROPERTY(bool demoRunning READ demoRunning NOTIFY demoChanged)

public:
    static constexpr int MaxHistory = 10000;
    static constexpr int MaxChannels = 16;

    explicit PlotterEngine(QObject *parent = nullptr);

    void feedSerialChunk(const QString &chunk);
    void feedLine(const QString &line, double dtOverrideSec = -1.0);

    const QVector<PlotChannel> &channels() const { return m_channels; }
    QVariantList channelsVariant() const;
    QStringList channelNames() const;
    int channelCount() const { return m_channels.size(); }
    int sampleCount() const;
    double sampleRateHz() const { return m_sampleRateHz; }

    bool paused() const { return m_paused; }
    void setPaused(bool p);

    QString viewMode() const { return m_viewMode; }
    void setViewMode(const QString &mode);

    bool stackedLanes() const { return m_stackedLanes; }
    void setStackedLanes(bool v);

    bool normalizeY() const { return m_normalizeY; }
    void setNormalizeY(bool v);

    bool stepMode() const { return m_stepMode; }
    void setStepMode(bool v);

    bool xyzBoardMode() const { return m_xyzBoardMode; }
    void setXyzBoardMode(bool v);

    bool uniformTrailScale() const { return m_uniformTrailScale; }
    void setUniformTrailScale(bool v);

    QString gyroScaleMode() const { return m_gyroScaleMode; }
    void setGyroScaleMode(const QString &mode);
    QString gyroScaleLabel() const;
    QString resolvedGyroScaleMode() const;

    int imuAxisPreset() const { return m_imuAxisPreset; }
    void setImuAxisPreset(int preset);
    QString imuAxisLabel() const;

    bool gyroCalibrated() const { return m_gyroCalibrated; }
    int calibrationStage() const { return m_calStage; }
    QString calibrationHint() const { return m_calHint; }
    bool hasCustomCalibration() const { return m_hasCustomMount; }
    QString calMappingSummary() const { return m_calMappingSummary; }
    bool showRawOrientation() const { return m_showRawOrientation; }
    void setShowRawOrientation(bool raw);
    int soloAxis() const { return m_soloAxis; }
    void setSoloAxis(int axis);
    bool invertRoll() const { return m_invertRoll; }
    void setInvertRoll(bool v);
    bool invertPitch() const { return m_invertPitch; }
    void setInvertPitch(bool v);
    bool invertYaw() const { return m_invertYaw; }
    void setInvertYaw(bool v);
    QString imuModeText() const { return m_imuModeLabel; }
    PlotQuat displayOrientation() const;
    double fusedRollDeg() const;
    double fusedPitchDeg() const;
    double fusedYawDeg() const;
    PlotVec3 gyroBiasRaw() const { return m_gyroBiasRaw; }

    int windowSize() const { return m_windowSize; }
    void setWindowSize(int w);

    int panOffset() const { return m_panOffset; }
    void setPanOffset(int offset);

    double yStep() const { return m_yStep; }
    void setYStep(double step);

    bool yAutoScale() const { return m_yAutoScale; }
    void setYAutoScale(bool v);

    double yMin() const { return m_yMin; }
    void setYMin(double v);

    double yMax() const { return m_yMax; }
    void setYMax(double v);

    int xChannel() const { return m_xChannel; }
    void setXChannel(int idx);

    int yChannel() const { return m_yChannel; }
    void setYChannel(int idx);

    int zChannel() const { return m_zChannel; }
    void setZChannel(int idx);

    bool demoRunning() const { return m_demoTimer.isActive(); }

    Q_INVOKABLE void clear();
    Q_INVOKABLE void zeroOrientation();
    Q_INVOKABLE void startCalibration();
    Q_INVOKABLE bool captureCalibrationStep();
    Q_INVOKABLE void cancelCalibration();
    Q_INVOKABLE void clearCustomCalibration();
    Q_INVOKABLE void toggleSoloAxis(int axis);
    Q_INVOKABLE void cycleGyroScaleMode();
    Q_INVOKABLE void cycleImuAxisPreset();
    Q_INVOKABLE void toggleChannel(int index);
    Q_INVOKABLE void setAllChannelsVisible(bool visible);
    Q_INVOKABLE void zoomX(double factor);
    Q_INVOKABLE void panBy(int deltaSamples);
    Q_INVOKABLE void resetView();
    Q_INVOKABLE void toggleDemo();
    Q_INVOKABLE void stopDemo();
    Q_INVOKABLE QString exportCsv(const QString &directory) const;

signals:
    void channelsChanged();
    void dataChanged();
    void configChanged();
    void demoChanged();

private:
    friend class TestPlotter;
    enum class ImuKind { Unknown, Gyro, Accel, Orientation };
    struct ImuBinding {
        bool hasGyro = false;
        int gyroIdx[3] = {-1, -1, -1};
        bool hasAccel = false;
        int accelIdx[3] = {-1, -1, -1};
        bool hasOrientation = false;
        int orientIdx[3] = {-1, -1, -1};
        bool boundIsOrientation = false;
    };
    struct AccelWindowSample {
        double tSec = 0.0;
        PlotVec3 uOdom;
    };

    int ensureChannel(const QString &name);
    void appendSample(int chIdx, double val);
    void onDemoTick();
    ImuBinding resolveImuBinding() const;
    PlotVec3 mapSensorToPcb(const PlotVec3 &raw) const;
    void updateImuFusion(const QVector<int> &updatedIndices, double dtOverrideSec);
    QString detectAutoScale(const PlotVec3 *rawAccelOpt) const;
    double gyroUnitToRadPerSec(const PlotVec3 &rawGyro, const PlotVec3 *rawAccelOpt) const;
    void resetOrientationAndCalibration();
    void resetFusionState();

    QVector<PlotChannel> m_channels;
    QString m_lineBuffer;

    bool m_paused = false;
    QString m_viewMode = "waveform";
    bool m_stackedLanes = false;
    bool m_normalizeY = false;
    bool m_stepMode = false;
    bool m_xyzBoardMode = false;
    bool m_xyzBoardUserOverride = false;
    bool m_uniformTrailScale = true;
    QString m_gyroScaleMode = "auto"; // "auto", "dps", "rads", "raw512", "raw250", "raw2000"
    QString m_autoDetectedScale = "dps";
    int m_imuAxisPreset = 0; // 0: Z-Up (X:Fwd,Y:Left,Z:Up)

    int m_windowSize = 250;
    int m_panOffset = 0;
    double m_yStep = 0.0; // 0 = auto nice step
    bool m_yAutoScale = true;
    double m_yMin = -1.0;
    double m_yMax = 5.0;

    int m_xChannel = 0;
    int m_yChannel = 1;
    int m_zChannel = 2;

    QElapsedTimer m_rateTimer;
    QElapsedTimer m_rateTickGapTimer;
    QSet<int> m_rateSeenChannels;
    int m_rateFrameSamples = 0;
    double m_sampleRateHz = 0.0;

    // Monotonic IMU fusion state
    QElapsedTimer m_gyroTimer;
    bool m_gyroTimerValid = false;
    QElapsedTimer m_accelTimer;
    bool m_accelTimerValid = false;

    PlotQuat m_fusedQuat;
    PlotQuat m_odomQuat;
    PlotQuat m_tareQuat;
    PlotVec3 m_integralErr;
    PlotVec3 m_gyroBiasRaw;
    PlotVec3 m_calibSum;
    PlotVec3 m_calibMin;
    PlotVec3 m_calibMax;
    int m_calibCount = 0;
    PlotVec3 m_calibAccelMin;
    PlotVec3 m_calibAccelMax;
    int m_calibAccelCount = 0;
    bool m_gyroCalibrated = false;
    bool m_orientationInitialized = false;
    bool m_hasIntegratedGyro = false;
    bool m_gyroUsesRadName = false;
    bool m_gyroUsesDpsName = false;
    bool m_gyroUsesRawName = false;
    bool m_gyroAllIntObserved = true;
    bool m_gyroScaleLockedRads = false;
    double m_gyroMaxAbsObserved = 0.0;
    int m_gyroPacketCount = 0;
    double m_lastGyroSpeedRad = 0.0;
    double m_accelMagBaseline = 0.0;
    bool m_accelBaselineValid = false;
    bool m_accelBaselineConfirmed = false;
    PlotVec3 m_prevAccelPcb{0.0, 1.0, 0.0};
    PlotVec3 m_prevAccelNorm{0.0, 1.0, 0.0};
    bool m_hasPrevAccel = false;
    double m_accelHoldoffSec = 0.0;
    QVector<AccelWindowSample> m_accelWindow;
    double m_accelWindowTimeSec = 0.0;
    double m_steadyAccelPrevMag = 0.0;
    double m_steadyAccelSum = 0.0;
    double m_steadyAccelDurSec = 0.0;
    int m_steadyAccelCount = 0;
    bool m_corrWindowActive = false;
    bool m_corrWaitForSettle = false;
    PlotVec3 m_corrStartAccelNorm{0.0, 1.0, 0.0};
    PlotVec3 m_corrPrevAccelNorm{0.0, 1.0, 0.0};
    PlotQuat m_corrQuatDps;
    PlotQuat m_corrQuatRads;
    PlotQuat m_corrStepQuatRads;
    PlotVec3 m_corrStepRotVec{0.0, 0.0, 0.0};
    double m_corrStepDt = 0.0;
    double m_corrDurSec = 0.0;
    double m_corrMaxGyro = 0.0;
    double m_corrMaxStepErrRads = 0.0;
    double m_corrMaxIntErrRads = 0.0;
    double m_corrWinAccelMagMin = 0.0;
    double m_corrWinAccelMagMax = 0.0;
    int m_corrSampleCount = 0;
    int m_corrTiltActiveSamples = 0;
    int m_corrConsistentSteps = 0;
    PlotVec3 m_accelLp{0.0, 1.0, 0.0};
    bool m_accelLpValid = false;
    QString m_imuModeLabel;

    // Universal 2-Gesture Calibration & Axis Debug state
    int m_calStage = 0; // 0=idle, 1=hold level, 2=tilt front up
    QString m_calHint;
    PlotVec3 m_calAccelSum{0.0, 0.0, 0.0};
    int m_calAccelSamples = 0;
    PlotVec3 m_calGyroSum{0.0, 0.0, 0.0};
    int m_calGyroSamples = 0;
    PlotVec3 m_calLevelUpRaw{0.0, 0.0, 1.0};
    PlotVec3 m_calLevelGyroBias{0.0, 0.0, 0.0};
    bool m_calHasGyroBias = false;
    bool m_hasCustomMount = false;
    double m_customMount[3][3] = {
        {1.0, 0.0, 0.0},
        {0.0, 0.0, 1.0},
        {0.0, -1.0, 0.0}
    };
    QString m_calMappingSummary;
    bool m_showRawOrientation = false;
    int m_soloAxis = -1; // -1=all, 0=roll, 1=pitch, 2=yaw
    bool m_invertRoll = false;
    bool m_invertPitch = false;
    bool m_invertYaw = false;

    QTimer m_demoTimer;
    double m_demoPhase = 0.0;
    QTimer m_notifyThrottle;
    bool m_pendingDataEmit = false;
    bool m_pendingChannelsEmit = false;
};

class SerialPlotterView : public QQuickPaintedItem {
    Q_OBJECT

    Q_PROPERTY(PlotterEngine *engine READ engine WRITE setEngine NOTIFY engineChanged)
    Q_PROPERTY(QColor bgColor READ bgColor WRITE setBgColor NOTIFY styleChanged)
    Q_PROPERTY(QColor gridColor READ gridColor WRITE setGridColor NOTIFY styleChanged)
    Q_PROPERTY(QColor textColor READ textColor WRITE setTextColor NOTIFY styleChanged)
    Q_PROPERTY(QColor mutedColor READ mutedColor WRITE setMutedColor NOTIFY styleChanged)
    Q_PROPERTY(QColor accentColor READ accentColor WRITE setAccentColor NOTIFY styleChanged)

public:
    explicit SerialPlotterView(QQuickItem *parent = nullptr);

    PlotterEngine *engine() const { return m_engine; }
    void setEngine(PlotterEngine *eng);

    QColor bgColor() const { return m_bgColor; }
    void setBgColor(const QColor &c);

    QColor gridColor() const { return m_gridColor; }
    void setGridColor(const QColor &c);

    QColor textColor() const { return m_textColor; }
    void setTextColor(const QColor &c);

    QColor mutedColor() const { return m_mutedColor; }
    void setMutedColor(const QColor &c);

    QColor accentColor() const { return m_accentColor; }
    void setAccentColor(const QColor &c);

    Q_INVOKABLE void setCameraFront();
    Q_INVOKABLE void setCameraTop();
    Q_INVOKABLE void resetCamera();

    double orbitYaw() const { return m_orbitYaw; }
    double orbitPitch() const { return m_orbitPitch; }
    double orbitZoom() const { return m_orbitZoom; }
    void setOrbitCamera(double yawRad, double pitchRad, double zoom = 1.0);

    QRectF lastTrailScreenBounds() const { return m_lastTrailScreenBounds; }
    QRectF lastXYScreenBounds() const { return m_lastXYScreenBounds; }
    int lastBoardVisibleFaces() const { return m_lastBoardVisibleFaces; }
    QPointF lastBoardNoseScreen() const { return m_lastBoardNoseScreen; }
    QPointF lastBoardRightScreen() const { return m_lastBoardRightScreen; }

    void paint(QPainter *painter) override;

signals:
    void engineChanged();
    void styleChanged();

protected:
    void hoverMoveEvent(QHoverEvent *event) override;
    void hoverLeaveEvent(QHoverEvent *event) override;
    void mousePressEvent(QMouseEvent *event) override;
    void mouseMoveEvent(QMouseEvent *event) override;
    void mouseReleaseEvent(QMouseEvent *event) override;
    void mouseDoubleClickEvent(QMouseEvent *event) override;
    void wheelEvent(QWheelEvent *event) override;

private:
    void paintWaveform(QPainter *p, const QRectF &area);
    void paintStackedLanes(QPainter *p, const QRectF &area);
    void paintXY(QPainter *p, const QRectF &area);
    void paintXYZ(QPainter *p, const QRectF &area);
    void paintEmptyState(QPainter *p, const QRectF &area);

    PlotterEngine *m_engine = nullptr;
    QColor m_bgColor{"#0f1116"};
    QColor m_gridColor{"#262b36"};
    QColor m_textColor{"#e4e4eb"};
    QColor m_mutedColor{"#858b99"};
    QColor m_accentColor{"#00b4a6"};

    bool m_hovering = false;
    QPointF m_hoverPos;

    bool m_dragging = false;
    QPointF m_lastDragPos;
    double m_dragAccumX = 0.0;

    // 3D Orbit camera state (radians)
    double m_orbitYaw = 0.65;
    double m_orbitPitch = 0.42;
    double m_orbitZoom = 1.0;

    // Geometry inspection metrics for headless testing
    QRectF m_lastTrailScreenBounds;
    QRectF m_lastXYScreenBounds;
    int m_lastBoardVisibleFaces = 0;
    QPointF m_lastBoardNoseScreen;
    QPointF m_lastBoardRightScreen;
};
