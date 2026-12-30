#include <QtTest/QtTest>
#include <QImage>
#include <QPainter>
#include <cmath>

#include "plotter.h"

class TestPlotter : public QObject {
    Q_OBJECT

private slots:
    void testDualLinePairingAndAutoScale();
    void testStationaryBiasAndLinearShockRejection();
    void testPitchRollYawSignsAndZeroTare();
    void testNinetyDegreeGimbalLockImmunity();
    void testGyroOnlyAccelOnlyAndDirectRpy();
    void testBackFaceCullingOnThinSlab();
    void test2Dvs3DDuinoDemoAlignmentAndNoiseFloor();
    void testImuAxisRemapAndManualScales();
    void testClearResetsSessionAndCalibration();
    void testGyroBeforeAccelQmi8658cYawZero();
    void testLinearAccelerationShakeRejectionAndRealTilts();
    void testStartupAccelShockRecovery();
    void testSmooth20DpsNotCapturedAsBias();
    void testAutoScaleDpsWithMs2AndRadsCorrelation();
    void testOutOfOrderOrientationChannels();
    void testClearAndToggleDemoResetBoardMode();
    void testStationaryTiltErrorRecoveryAndTapImmunity();
    void testAccelBaselineDownwardDropAndStartupRecovery();
    void testAutoScaleShakenDpsFloatNeverFalseLocksRads();
    void testAutoScaleRadsAfterFastFlickAndDelayedTilt();
    void testUniversalTwoGestureCalibrationAndAxisDebug();
};

void TestPlotter::testDualLinePairingAndAutoScale() {
    PlotterEngine eng;
    // Non-IMU demo/signal should NOT auto-enable xyzBoardMode
    eng.feedLine(">Beam X:1.0,Beam Y:2.0,Depth Z:3.0", 0.02);
    QVERIFY(!eng.xyzBoardMode());

    eng.clear();
    // Shuffled axis order across dual lines (raw QMI8658C int16 counts)
    for (int i = 0; i < 10; ++i) {
        eng.feedLine(">Gyro.Z:0,Gyro.X:0,Gyro.Y:0", 0.02);
        eng.feedLine(">Accel.Z:4096,Accel.X:0,Accel.Y:0", 0.02);
    }
    QVERIFY(eng.xyzBoardMode());
    QCOMPARE(eng.channelCount(), 6);
    QCOMPARE(eng.resolvedGyroScaleMode(), QString("raw512"));
    QVERIFY(std::abs(eng.fusedRollDeg()) < 0.5);
    QVERIFY(std::abs(eng.fusedPitchDeg()) < 0.5);

    // Also test gx/gy/gz + ax/ay/az shorthand pairing
    eng.clear();
    eng.feedLine(">gz:0,gx:0,gy:0,az:1.0,ax:0.0,ay:0.0", 0.02);
    QVERIFY(eng.xyzBoardMode());
    QCOMPARE(eng.resolvedGyroScaleMode(), QString("dps"));
}

void TestPlotter::testStationaryBiasAndLinearShockRejection() {
    PlotterEngine eng;
    // Constant raw QMI8658C gyro bias: (256, -192, 128) LSB (= 4, -3, 2 deg/s @ 64 LSB/dps, norm 5.39 deg/s <= 10 deg/s)
    // plus small zero-mean jitter and 1g accel jitter
    for (int i = 0; i < 25; ++i) {
        const double jx = ((i % 3) - 1) * 16.0;
        const double jy = (((i + 1) % 3) - 1) * 16.0;
        const double jz = (((i + 2) % 3) - 1) * 16.0;
        eng.feedLine(QString(">Gyro.X:%1,Gyro.Y:%2,Gyro.Z:%3")
                         .arg(256.0 + jx, 0, 'f', 0)
                         .arg(-192.0 + jy, 0, 'f', 0)
                         .arg(128.0 + jz, 0, 'f', 0),
                     0.02);
        eng.feedLine(QString(">Accel.X:%1,Accel.Y:%2,Accel.Z:%3")
                         .arg(jx, 0, 'f', 0)
                         .arg(jy, 0, 'f', 0)
                         .arg(4096.0 + jz, 0, 'f', 0),
                     0.02);
    }
    QVERIFY(eng.gyroCalibrated());
    QCOMPARE(eng.resolvedGyroScaleMode(), QString("raw512"));
    QVERIFY2(std::abs(eng.fusedRollDeg()) < 0.5, qPrintable(QString("roll=%1").arg(eng.fusedRollDeg())));
    QVERIFY2(std::abs(eng.fusedPitchDeg()) < 0.5, qPrintable(QString("pitch=%1").arg(eng.fusedPitchDeg())));
    QVERIFY2(std::abs(eng.fusedYawDeg()) < 0.5, qPrintable(QString("yaw=%1").arg(eng.fusedYawDeg())));

    // Inject transient 2g+ linear acceleration shock while gyro stays stationary
    for (int i = 0; i < 8; ++i) {
        eng.feedLine(">Gyro.X:256,Gyro.Y:-192,Gyro.Z:128", 0.02);
        eng.feedLine(">Accel.X:4096,Accel.Y:4096,Accel.Z:8192", 0.02);
    }
    QVERIFY2(std::abs(eng.fusedRollDeg()) < 2.0, qPrintable(QString("shock roll=%1").arg(eng.fusedRollDeg())));
    QVERIFY2(std::abs(eng.fusedPitchDeg()) < 2.0, qPrintable(QString("shock pitch=%1").arg(eng.fusedPitchDeg())));
    QVERIFY2(std::abs(eng.fusedYawDeg()) < 2.0, qPrintable(QString("shock yaw=%1").arg(eng.fusedYawDeg())));
}

void TestPlotter::testPitchRollYawSignsAndZeroTare() {
    // 1) Positive pitch (+30 deg nose +X UP) in standard Z-Up IMU (X:Fwd, Y:Left, Z:Up)
    {
        PlotterEngine eng;
        const double th = 30.0 * M_PI / 180.0;
        const double ax = 4096.0 * std::sin(th);
        const double az = 4096.0 * std::cos(th);
        for (int i = 0; i < 10; ++i) {
            eng.feedLine(">Gyro.X:0,Gyro.Y:0,Gyro.Z:0", 0.02);
            eng.feedLine(QString(">Accel.X:%1,Accel.Y:0,Accel.Z:%2").arg(ax, 0, 'f', 1).arg(az, 0, 'f', 1), 0.02);
        }
        QVERIFY2(std::abs(eng.fusedPitchDeg() - 30.0) < 1.0,
                 qPrintable(QString("pitch=%1").arg(eng.fusedPitchDeg())));
        QVERIFY(std::abs(eng.fusedRollDeg()) < 1.0);

        // Render from Front camera (0,0) and confirm nose +X moved UP on screen (smaller screenY)
        eng.setViewMode("xyz");
        SerialPlotterView view;
        view.setSize(QSizeF(640, 480));
        view.setEngine(&eng);
        view.setCameraFront();
        QImage img(640, 480, QImage::Format_ARGB32);
        QPainter painter(&img);
        view.paint(&painter);
        QVERIFY(view.lastBoardNoseScreen().y() < 240.0);
    }

    // 2) Positive roll (+30 deg right side +Z DOWN -> left side +Y_imu goes UP -> ay > 0)
    {
        PlotterEngine eng;
        const double ph = 30.0 * M_PI / 180.0;
        const double ay = 4096.0 * std::sin(ph);
        const double az = 4096.0 * std::cos(ph);
        for (int i = 0; i < 10; ++i) {
            eng.feedLine(">Gyro.X:0,Gyro.Y:0,Gyro.Z:0", 0.02);
            eng.feedLine(QString(">Accel.X:0,Accel.Y:%1,Accel.Z:%2").arg(ay, 0, 'f', 1).arg(az, 0, 'f', 1), 0.02);
        }
        QVERIFY2(std::abs(eng.fusedRollDeg() - 30.0) < 1.0,
                 qPrintable(QString("roll=%1").arg(eng.fusedRollDeg())));
        QVERIFY(std::abs(eng.fusedPitchDeg()) < 1.0);

        eng.setViewMode("xyz");
        SerialPlotterView view;
        view.setSize(QSizeF(640, 480));
        view.setEngine(&eng);
        view.setOrbitCamera(0.65, 0.0, 1.0);
        QImage img(640, 480, QImage::Format_ARGB32);
        QPainter painter(&img);
        view.paint(&painter);
        QVERIFY(view.lastBoardRightScreen().y() > 240.0);
    }

    // 3) Positive yaw (+90 deg CCW from top) via Gyro.Z = +90 deg/s for 1.0s + Zero/Tare
    {
        PlotterEngine eng;
        for (int i = 0; i < 50; ++i) {
            eng.feedLine(">Gyro.X:0,Gyro.Y:0,Gyro.Z:90.0", 0.02);
            eng.feedLine(">Accel.X:0,Accel.Y:0,Accel.Z:1.0", 0.02);
        }
        QVERIFY2(std::abs(eng.fusedYawDeg() - 90.0) < 1.5,
                 qPrintable(QString("yaw=%1").arg(eng.fusedYawDeg())));

        eng.zeroOrientation();
        QVERIFY(std::abs(eng.fusedRollDeg()) < 0.1);
        QVERIFY(std::abs(eng.fusedPitchDeg()) < 0.1);
        QVERIFY(std::abs(eng.fusedYawDeg()) < 0.1);
    }
}

void TestPlotter::testNinetyDegreeGimbalLockImmunity() {
    PlotterEngine eng;
    // Rotate smoothly in pitch (+90 deg/s around PCB +Z => gy = -90 deg/s in Z-Up IMU)
    // from 0 deg through +90 deg to +120 deg over 1.333s (67 steps of 0.02s -> 120.6 deg).
    const double rateDps = 90.0;
    const double dt = 0.02;
    for (int i = 1; i <= 67; ++i) {
        const double theta = (rateDps * i * dt) * M_PI / 180.0;
        const double ax = std::sin(theta);
        const double az = std::cos(theta);
        eng.feedLine(QString(">Gyro.X:0,Gyro.Y:%1,Gyro.Z:0").arg(-rateDps, 0, 'f', 2), dt);
        eng.feedLine(QString(">Accel.X:%1,Accel.Y:0,Accel.Z:%2").arg(ax, 0, 'f', 4).arg(az, 0, 'f', 4), dt);

        // Verify via quaternion rotation of right-wing vector (0,0,1): no 180-deg roll flip!
        const PlotQuat q = eng.displayOrientation();
        const double qx = q.x, qy = q.y, qz = q.z, qw = q.w;
        // R * (0, 0, 1) = col 2 of rotation matrix
        const double rx = 2.0 * (qx * qz + qw * qy);
        const double ry = 2.0 * (qy * qz - qw * qx);
        const double rz = 1.0 - 2.0 * (qx * qx + qy * qy);
        QVERIFY2(std::abs(rx) < 0.05 && std::abs(ry) < 0.05 && rz > 0.99,
                 qPrintable(QString("step %1 right=(%2,%3,%4)").arg(i).arg(rx).arg(ry).arg(rz)));
    }
    // At ~120.6 deg pitch, nose vector (1,0,0) should be at (-0.51, +0.86, 0)
    const PlotQuat q = eng.displayOrientation();
    const double nx = 1.0 - 2.0 * (q.y * q.y + q.z * q.z);
    const double ny = 2.0 * (q.x * q.y + q.w * q.z);
    QVERIFY2(nx < -0.4 && ny > 0.8, qPrintable(QString("nose=(%1,%2)").arg(nx).arg(ny)));
}

void TestPlotter::testGyroOnlyAccelOnlyAndDirectRpy() {
    // Gyro-only integration (never frozen at 0,0,0)
    {
        PlotterEngine eng;
        for (int i = 0; i < 75; ++i) {
            eng.feedLine(">Gyro.X:0,Gyro.Y:0,Gyro.Z:60.0", 0.02); // 60 deg/s * 1.5s = 90 deg
        }
        QVERIFY2(std::abs(eng.fusedYawDeg() - 90.0) < 2.0,
                 qPrintable(QString("gyro-only yaw=%1").arg(eng.fusedYawDeg())));
    }

    // Accel-only low-pass fallback with jitter
    {
        PlotterEngine eng;
        const double th = 25.0 * M_PI / 180.0;
        double prevPitch = 0.0;
        double maxJump = 0.0;
        for (int i = 0; i < 40; ++i) {
            const double jitter = (i % 2 == 0) ? 0.06 : -0.06;
            const double ax = std::sin(th) + jitter;
            const double az = std::cos(th);
            eng.feedLine(QString(">Accel.X:%1,Accel.Y:%2,Accel.Z:%3")
                             .arg(ax, 0, 'f', 4)
                             .arg(jitter * 0.5, 0, 'f', 4)
                             .arg(az, 0, 'f', 4),
                         0.02);
            if (i > 20) {
                maxJump = std::max(maxJump, std::abs(eng.fusedPitchDeg() - prevPitch));
            }
            prevPitch = eng.fusedPitchDeg();
        }
        QVERIFY2(std::abs(eng.fusedPitchDeg() - 25.0) < 2.0,
                 qPrintable(QString("accel-only pitch=%1").arg(eng.fusedPitchDeg())));
        QVERIFY2(maxJump < 1.5, qPrintable(QString("accel-only maxJump=%1").arg(maxJump)));
    }

    // Direct Roll/Pitch/Yaw channels
    {
        PlotterEngine eng;
        eng.feedLine(">Roll:15.0,Pitch:30.0,Yaw:-45.0", 0.02);
        QVERIFY(std::abs(eng.fusedRollDeg() - 15.0) < 0.1);
        QVERIFY(std::abs(eng.fusedPitchDeg() - 30.0) < 0.1);
        QVERIFY(std::abs(eng.fusedYawDeg() + 45.0) < 0.1);
    }
}

void TestPlotter::testBackFaceCullingOnThinSlab() {
    PlotterEngine eng;
    eng.feedLine(">Roll:12.0,Pitch:20.0,Yaw:35.0", 0.02);
    eng.setViewMode("xyz");
    eng.setXyzBoardMode(true);

    SerialPlotterView view;
    view.setSize(QSizeF(640, 480));
    view.setEngine(&eng);

    QImage img(640, 480, QImage::Format_ARGB32);
    QPainter painter(&img);
    view.paint(&painter);

    // Convex box viewed from outside always has between 1 and 3 front-facing faces
    QVERIFY(view.lastBoardVisibleFaces() >= 1 && view.lastBoardVisibleFaces() <= 3);

    // Check straight-on Front camera sees 1-2 faces, never 6
    view.setCameraFront();
    view.paint(&painter);
    QVERIFY(view.lastBoardVisibleFaces() >= 1 && view.lastBoardVisibleFaces() <= 3);
}

void TestPlotter::test2Dvs3DDuinoDemoAlignmentAndNoiseFloor() {
    PlotterEngine eng;
    // Generate 250 demo points (DUINO vector path)
    for (int i = 0; i < 125; ++i) {
        eng.onDemoTick();
    }
    QVERIFY(!eng.xyzBoardMode());
    QCOMPARE(eng.channelCount(), 4);

    SerialPlotterView view;
    view.setSize(QSizeF(800, 480));
    view.setEngine(&eng);

    QImage imgXY(800, 480, QImage::Format_ARGB32);
    {
        eng.setViewMode("xy");
        QPainter p(&imgXY);
        view.paint(&p);
    }
    const QRectF xyBounds = view.lastXYScreenBounds();
    const double xyAspect = xyBounds.width() / std::max(1.0, xyBounds.height());

    QImage imgXYZ(800, 480, QImage::Format_ARGB32);
    {
        eng.setViewMode("xyz");
        view.setCameraFront();
        QPainter p(&imgXYZ);
        view.paint(&p);
    }
    const QRectF xyzBounds = view.lastTrailScreenBounds();
    const double xyzAspect = xyzBounds.width() / std::max(1.0, xyzBounds.height());

    // DUINO path is 9.85 x 3.0 (aspect ~3.28); verify 2D XY and 3D Front trail preserve matching wide aspect
    QVERIFY2(xyzAspect > 2.8 && xyzAspect < 3.8,
             qPrintable(QString("xyzAspect=%1 xyAspect=%2").arg(xyzAspect).arg(xyAspect)));
    QVERIFY2(std::abs(xyAspect - xyzAspect) < 0.25,
             qPrintable(QString("xyAspect=%1 xyzAspect=%2").arg(xyAspect).arg(xyzAspect)));
    QVERIFY(std::abs(xyzBounds.center().x() - 400.0) < 15.0);
    QVERIFY(std::abs(xyzBounds.center().y() - 240.0) < 15.0);

    // Noise-floor guard: tiny resting noise (±0.02) must NOT blow up to fill the [-0.9, +0.9] cube
    PlotterEngine noiseEng;
    for (int i = 0; i < 40; ++i) {
        const double d = (i % 2 == 0) ? 0.02 : -0.02;
        noiseEng.feedLine(QString(">S1:%1,S2:%2,S3:%3").arg(d).arg(-d).arg(d * 0.5), 0.02);
    }
    noiseEng.setViewMode("xyz");
    noiseEng.setXyzBoardMode(false);
    view.setEngine(&noiseEng);
    view.setCameraFront();
    QImage imgNoise(800, 480, QImage::Format_ARGB32);
    {
        QPainter p(&imgNoise);
        view.paint(&p);
    }
    const QRectF noiseBounds = view.lastTrailScreenBounds();
    // Cube half-width at 800x480 is 480 * 0.31 = 148.8 px (full cube width ~297 px).
    // With kMinTrailSpan=1.0, ±0.02 noise spans ~4% of cube (~12 px), nowhere near 250+ px!
    QVERIFY2(noiseBounds.width() < 30.0 && noiseBounds.height() < 30.0,
             qPrintable(QString("noiseBounds=%1x%2").arg(noiseBounds.width()).arg(noiseBounds.height())));
}

void TestPlotter::testImuAxisRemapAndManualScales() {
    // Test raw250 (131 LSB/dps) and rad/s manual scales + axis preset 5 (PCB native frame)
    {
        PlotterEngine eng;
        eng.setGyroScaleMode("raw250");
        eng.setImuAxisPreset(5); // Native PCB frame: X=Roll, Y=Yaw, Z=Pitch
        // 90 deg/s around +Y (yaw in PCB frame) = 90 * 131 = 11790 LSB for 1.0s
        for (int i = 0; i < 50; ++i) {
            eng.feedLine(">Gyro.X:0,Gyro.Y:11790,Gyro.Z:0", 0.02);
        }
        QVERIFY2(std::abs(eng.fusedYawDeg() - 90.0) < 2.0,
                 qPrintable(QString("raw250 yaw=%1").arg(eng.fusedYawDeg())));
    }

    // Test rad/s via explicit unit keyword in channel name ("_rad") + m/s^2 accel
    {
        PlotterEngine eng;
        for (int i = 0; i < 50; ++i) {
            eng.feedLine(">Gyro.X_rad:0.0,Gyro.Y_rad:0.0,Gyro.Z_rad:1.570796", 0.02); // pi/2 rad/s * 1s = 90 deg
            eng.feedLine(">Accel.X:0.0,Accel.Y:0.0,Accel.Z:9.81", 0.02);
        }
        QCOMPARE(eng.resolvedGyroScaleMode(), QString("rads"));
        QVERIFY2(std::abs(eng.fusedYawDeg() - 90.0) < 2.0,
                 qPrintable(QString("rads name yaw=%1").arg(eng.fusedYawDeg())));
    }
}

void TestPlotter::testClearResetsSessionAndCalibration() {
    PlotterEngine eng;
    // Calibrate on stationary bias < 10 deg/s, then rotate
    for (int i = 0; i < 22; ++i) {
        eng.feedLine(">Gyro.X:4,Gyro.Y:-3,Gyro.Z:2", 0.02);
        eng.feedLine(">Accel.X:0,Accel.Y:0,Accel.Z:1", 0.02);
    }
    QVERIFY(eng.gyroCalibrated());
    for (int i = 0; i < 15; ++i) {
        eng.feedLine(">Gyro.X:4,Gyro.Y:-3,Gyro.Z:47", 0.02);
        eng.feedLine(">Accel.X:0,Accel.Y:0,Accel.Z:1", 0.02);
    }
    QVERIFY(std::abs(eng.fusedYawDeg()) > 5.0);

    eng.clear();
    QCOMPARE(eng.channelCount(), 0);
    QVERIFY(!eng.gyroCalibrated());
    QVERIFY(!eng.xyzBoardMode());
    QVERIFY(std::abs(eng.fusedYawDeg()) < 0.01);
}

void TestPlotter::testGyroBeforeAccelQmi8658cYawZero() {
    // 1) Realistic QMI8658C bias (+180, -95, +60) LSB <= 250 with >Gyro before >Accel at 10 Hz and 50 Hz
    for (double dt : {0.1, 0.02}) {
        PlotterEngine eng;
        const int frames = (dt > 0.05) ? 25 : 50;
        for (int i = 0; i < frames; ++i) {
            const double jg = ((i % 3) - 1) * 12.0;
            const double ja = ((i % 3) - 1) * 20.0;
            eng.feedLine(QString(">Gyro.X:%1,Gyro.Y:%2,Gyro.Z:%3")
                             .arg(180.0 + jg, 0, 'f', 0)
                             .arg(-95.0 - jg, 0, 'f', 0)
                             .arg(60.0 + jg, 0, 'f', 0),
                         dt);
            eng.feedLine(QString(">Accel.X:%1,Accel.Y:%2,Accel.Z:%3")
                             .arg(ja, 0, 'f', 0)
                             .arg(-ja, 0, 'f', 0)
                             .arg(4096.0 + ja, 0, 'f', 0),
                         dt);
        }
        QCOMPARE(eng.resolvedGyroScaleMode(), QString("raw512"));
        QVERIFY2(std::abs(eng.fusedRollDeg()) < 0.5, qPrintable(QString("dt=%1 roll=%2").arg(dt).arg(eng.fusedRollDeg())));
        QVERIFY2(std::abs(eng.fusedPitchDeg()) < 0.5, qPrintable(QString("dt=%1 pitch=%2").arg(dt).arg(eng.fusedPitchDeg())));
        QVERIFY2(std::abs(eng.fusedYawDeg()) < 0.5, qPrintable(QString("dt=%1 yaw=%2").arg(dt).arg(eng.fusedYawDeg())));
    }

    // 2) 30 Gyro-only frames before Accel arrives at 10 Hz and 50 Hz -> zero yaw corruption once Accel arrives
    for (double dt : {0.1, 0.02}) {
        PlotterEngine eng;
        for (int i = 0; i < 30; ++i) {
            eng.feedLine(">Gyro.X:180,Gyro.Y:-95,Gyro.Z:60", dt);
        }
        for (int i = 0; i < 25; ++i) {
            eng.feedLine(">Gyro.X:180,Gyro.Y:-95,Gyro.Z:60", dt);
            eng.feedLine(">Accel.X:0,Accel.Y:0,Accel.Z:4096", dt);
        }
        QCOMPARE(eng.resolvedGyroScaleMode(), QString("raw512"));
        QVERIFY2(std::abs(eng.fusedYawDeg()) < 0.5, qPrintable(QString("30-gyro-first dt=%1 yaw=%2").arg(dt).arg(eng.fusedYawDeg())));
    }

    // 3) Fast startup rotation (12000 LSB = 187.5 deg/s) integrates smoothly from frame 1
    {
        PlotterEngine eng;
        for (int i = 0; i < 25; ++i) {
            eng.feedLine(">Gyro.X:0,Gyro.Y:0,Gyro.Z:12000", 0.02); // 187.5 * 0.5s = 93.75 deg
        }
        QCOMPARE(eng.resolvedGyroScaleMode(), QString("raw512"));
        QVERIFY2(std::abs(eng.fusedYawDeg() - 93.75) < 2.0, qPrintable(QString("fast startup yaw=%1").arg(eng.fusedYawDeg())));
    }
}

void TestPlotter::testLinearAccelerationShakeRejectionAndRealTilts() {
    auto quatAngleDeg = [](const PlotQuat &q) -> double {
        const double w = std::clamp(std::abs(q.w), 0.0, 1.0);
        return 2.0 * std::acos(w) * (180.0 / M_PI);
    };

    // 1) Sinusoidal ±1.5g @ 2.5Hz and low-freq ±0.24g @ 0.5Hz shakes at 10 Hz and 50 Hz -> < 2.0 deg wobble
    for (double dt : {0.1, 0.02}) {
        for (const auto &cfg : QVector<QPair<double, double>>{{1.5, 2.5}, {0.24, 0.5}}) {
            const double ampG = cfg.first;
            const double freqHz = cfg.second;
            PlotterEngine eng;
            eng.setGyroScaleMode("raw512");

            const int calSteps = static_cast<int>(std::round(4.0 / dt));
            for (int i = 0; i < calSteps; ++i) {
                eng.feedLine(">Gyro.X:180,Gyro.Y:-95,Gyro.Z:60", dt);
                eng.feedLine(">Accel.X:0,Accel.Y:0,Accel.Z:4096", dt);
            }
            eng.zeroOrientation();

            double maxWobble = 0.0;
            const int shakeSteps = static_cast<int>(std::round(4.0 / dt));
            for (int i = 1; i <= shakeSteps; ++i) {
                const double t = i * dt;
                const double ax = ampG * 4096.0 * std::sin(2.0 * M_PI * freqHz * t);
                eng.feedLine(">Gyro.X:180,Gyro.Y:-95,Gyro.Z:60", dt);
                eng.feedLine(QString(">Accel.X:%1,Accel.Y:0,Accel.Z:4096").arg(ax, 0, 'f', 2), dt);
                maxWobble = std::max(maxWobble, quatAngleDeg(eng.displayOrientation()));
            }
            QVERIFY2(maxWobble < 2.0,
                     qPrintable(QString("dt=%1 amp=%2g freq=%3Hz maxWobble=%4")
                                    .arg(dt).arg(ampG).arg(freqHz).arg(maxWobble)));
        }
    }

    // 2) Real 30 deg & 45 deg board tilts (gyro rotates + accel rotates) still track accurately
    for (double targetDeg : {30.0, 45.0}) {
        PlotterEngine eng;
        for (int i = 0; i < 25; ++i) {
            eng.feedLine(">Gyro.X:180,Gyro.Y:-95,Gyro.Z:60", 0.02);
            eng.feedLine(">Accel.X:0,Accel.Y:0,Accel.Z:4096", 0.02);
        }
        eng.zeroOrientation();

        const double dt = 0.02;
        const int moveSteps = 25; // 0.5s
        const double rateDps = targetDeg / (moveSteps * dt);
        const double rateLsb = rateDps * 64.0;
        for (int i = 1; i <= moveSteps; ++i) {
            const double th = (targetDeg * i / moveSteps) * (M_PI / 180.0);
            const double ax = 4096.0 * std::sin(th);
            const double az = 4096.0 * std::cos(th);
            // +Pitch around PCB +Z corresponds to -Gyro.Y in Z-Up IMU
            eng.feedLine(QString(">Gyro.X:180,Gyro.Y:%1,Gyro.Z:60").arg(-95.0 - rateLsb, 0, 'f', 2), dt);
            eng.feedLine(QString(">Accel.X:%1,Accel.Y:0,Accel.Z:%2").arg(ax, 0, 'f', 2).arg(az, 0, 'f', 2), dt);
        }
        for (int i = 0; i < 25; ++i) {
            const double th = targetDeg * (M_PI / 180.0);
            eng.feedLine(">Gyro.X:180,Gyro.Y:-95,Gyro.Z:60", dt);
            eng.feedLine(QString(">Accel.X:%1,Accel.Y:0,Accel.Z:%2")
                             .arg(4096.0 * std::sin(th), 0, 'f', 2)
                             .arg(4096.0 * std::cos(th), 0, 'f', 2),
                         dt);
        }
        QVERIFY2(std::abs(eng.fusedPitchDeg() - targetDeg) < 2.0,
                 qPrintable(QString("target=%1 pitch=%2").arg(targetDeg).arg(eng.fusedPitchDeg())));
    }
}

void TestPlotter::testStartupAccelShockRecovery() {
    PlotterEngine eng;
    // 5 frames of 1.80g linear shock (1.5g X, 1.0g Z -> 56.31 deg)
    for (int i = 0; i < 5; ++i) {
        eng.feedLine(">Gyro.X:0,Gyro.Y:0,Gyro.Z:0", 0.02);
        eng.feedLine(">Accel.X:6144,Accel.Y:0,Accel.Z:4096", 0.02);
    }
    // Followed by 100 frames resting 1.0g tilted at +30 deg pitch
    const double th = 30.0 * (M_PI / 180.0);
    const double ax = 4096.0 * std::sin(th);
    const double az = 4096.0 * std::cos(th);
    for (int i = 0; i < 100; ++i) {
        eng.feedLine(">Gyro.X:0,Gyro.Y:0,Gyro.Z:0", 0.02);
        eng.feedLine(QString(">Accel.X:%1,Accel.Y:0,Accel.Z:%2").arg(ax, 0, 'f', 2).arg(az, 0, 'f', 2), 0.02);
    }
    QVERIFY2(std::abs(eng.fusedPitchDeg() - 30.0) < 1.5,
             qPrintable(QString("recovered pitch=%1").arg(eng.fusedPitchDeg())));
}

void TestPlotter::testSmooth20DpsNotCapturedAsBias() {
    // 1) Steady 20 deg/s rotation from frame 1 (raw512: 1280 LSB for 1.0s = 20 deg)
    {
        PlotterEngine eng;
        for (int i = 0; i < 50; ++i) {
            eng.feedLine(">Gyro.X:0,Gyro.Y:0,Gyro.Z:1280", 0.02);
            eng.feedLine(">Accel.X:0,Accel.Y:0,Accel.Z:4096", 0.02);
        }
        QVERIFY(!eng.gyroCalibrated());
        QVERIFY2(std::abs(eng.fusedYawDeg() - 20.0) < 2.0,
                 qPrintable(QString("20dps startup yaw=%1").arg(eng.fusedYawDeg())));
    }

    // 2) 5 Gyro-only frames at 20 deg/s (1280 LSB), then 50 frames with Accel arriving
    {
        PlotterEngine eng;
        for (int i = 0; i < 5; ++i) {
            eng.feedLine(">Gyro.X:0,Gyro.Y:0,Gyro.Z:1280", 0.02);
        }
        for (int i = 0; i < 50; ++i) {
            eng.feedLine(">Gyro.X:0,Gyro.Y:0,Gyro.Z:1280", 0.02);
            eng.feedLine(">Accel.X:0,Accel.Y:0,Accel.Z:4096", 0.02);
        }
        QVERIFY2(std::abs(eng.fusedYawDeg() - 22.0) < 2.0,
                 qPrintable(QString("20dps gyro-first yaw=%1").arg(eng.fusedYawDeg())));
    }
}

void TestPlotter::testAutoScaleDpsWithMs2AndRadsCorrelation() {
    // 1) 1..5 deg/s + 9.81 m/s^2 accel must stay "dps" (NOT 57.3x "rads")
    {
        PlotterEngine eng;
        for (int i = 0; i < 25; ++i) {
            eng.feedLine(">Gyro.X:0.0,Gyro.Y:0.0,Gyro.Z:0.0", 0.02);
            eng.feedLine(">Accel.X:0.0,Accel.Y:0.0,Accel.Z:9.81", 0.02);
        }
        for (int i = 0; i < 50; ++i) {
            eng.feedLine(">Gyro.X:0.0,Gyro.Y:0.0,Gyro.Z:3.5", 0.02); // 3.5 deg/s * 1s = 3.5 deg
            eng.feedLine(">Accel.X:0.0,Accel.Y:0.0,Accel.Z:9.81", 0.02);
        }
        QCOMPARE(eng.resolvedGyroScaleMode(), QString("dps"));
        QVERIFY2(std::abs(eng.fusedYawDeg() - 3.5) < 1.0,
                 qPrintable(QString("3.5dps+ms2 yaw=%1").arg(eng.fusedYawDeg())));
    }

    // 2) Unitless pure-yaw rad/s + 1g accel handled cleanly via explicit "rads" scale mode
    {
        PlotterEngine eng;
        eng.setGyroScaleMode("rads");
        for (int i = 0; i < 50; ++i) {
            eng.feedLine(">Gyro.X:0.0,Gyro.Y:0.0,Gyro.Z:0.523599", 0.02); // 30 deg/s * 1s = 30 deg
            eng.feedLine(">Accel.X:0.0,Accel.Y:0.0,Accel.Z:1.0", 0.02);
        }
        QCOMPARE(eng.resolvedGyroScaleMode(), QString("rads"));
        QVERIFY2(std::abs(eng.fusedYawDeg() - 30.0) < 1.5,
                 qPrintable(QString("explicit rads yaw=%1").arg(eng.fusedYawDeg())));
    }

    // 3) Unitless fractional rad/s + tilting m/s^2 Accel auto-upgrades "dps" -> "rads" via tilt correlation
    {
        PlotterEngine eng;
        const double rateRad = 0.8; // rad/s (~45.84 deg/s)
        const double dt = 0.02;
        for (int i = 1; i <= 50; ++i) { // 1.0s -> 0.8 rad = 45.84 deg pitch
            const double th = rateRad * i * dt;
            const double ax = 9.81 * std::sin(th);
            const double az = 9.81 * std::cos(th);
            eng.feedLine(QString(">Gyro.X:0.0,Gyro.Y:%1,Gyro.Z:0.0").arg(-rateRad, 0, 'f', 4), dt);
            eng.feedLine(QString(">Accel.X:%1,Accel.Y:0.0,Accel.Z:%2").arg(ax, 0, 'f', 4).arg(az, 0, 'f', 4), dt);
        }
        QCOMPARE(eng.resolvedGyroScaleMode(), QString("rads"));
        const double expectedDeg = 0.8 * (180.0 / M_PI);
        QVERIFY2(std::abs(eng.fusedPitchDeg() - expectedDeg) < 2.5,
                 qPrintable(QString("tilt-corr rads pitch=%1 expected=%2").arg(eng.fusedPitchDeg()).arg(expectedDeg)));
    }
}

void TestPlotter::testOutOfOrderOrientationChannels() {
    PlotterEngine eng;
    eng.feedLine(">Pitch:10.0,Roll:20.0,Yaw:30.0", 0.02);
    QVERIFY(eng.xyzBoardMode());
    QVERIFY2(std::abs(eng.fusedRollDeg() - 20.0) < 0.1, qPrintable(QString("roll=%1").arg(eng.fusedRollDeg())));
    QVERIFY2(std::abs(eng.fusedPitchDeg() - 10.0) < 0.1, qPrintable(QString("pitch=%1").arg(eng.fusedPitchDeg())));
    QVERIFY2(std::abs(eng.fusedYawDeg() - 30.0) < 0.1, qPrintable(QString("yaw=%1").arg(eng.fusedYawDeg())));
}

void TestPlotter::testClearAndToggleDemoResetBoardMode() {
    // 1) IMU -> toggleDemo() restores xyzBoardMode() == false
    {
        PlotterEngine eng;
        eng.feedLine(">Gyro.X:0,Gyro.Y:0,Gyro.Z:0", 0.02);
        eng.feedLine(">Accel.X:0,Accel.Y:0,Accel.Z:4096", 0.02);
        QVERIFY(eng.xyzBoardMode());

        eng.toggleDemo();
        QVERIFY(eng.demoRunning());
        QVERIFY(!eng.xyzBoardMode());
        eng.onDemoTick();
        QVERIFY(!eng.xyzBoardMode());
        eng.stopDemo();
    }

    // 2) IMU -> clear() -> non-IMU channels keeps xyzBoardMode() == false
    {
        PlotterEngine eng;
        eng.feedLine(">Gyro.X:0,Gyro.Y:0,Gyro.Z:0", 0.02);
        eng.feedLine(">Accel.X:0,Accel.Y:0,Accel.Z:4096", 0.02);
        QVERIFY(eng.xyzBoardMode());

        eng.clear();
        QVERIFY(!eng.xyzBoardMode());
        eng.feedLine(">Temp:22.5,Hum:50.1,Pres:1013.2", 0.02);
        QVERIFY(!eng.xyzBoardMode());
    }
}

void TestPlotter::testStationaryTiltErrorRecoveryAndTapImmunity() {
    // 1) R2-1a: 20 deg stationary error recovery (< 2.0 deg by t=2.5s, < 0.5 deg by t=4.0s)
    {
        PlotterEngine eng;
        const double dt = 0.02;
        for (int i = 0; i < 25; ++i) {
            eng.feedLine(">Gyro.X:0,Gyro.Y:0,Gyro.Z:0", dt);
            eng.feedLine(">Accel.X:0,Accel.Y:0,Accel.Z:4096", dt);
        }
        // Inject 20 deg pitch error (10 frames * 0.02s * 100 deg/s) while accel stays flat
        for (int i = 0; i < 10; ++i) {
            eng.feedLine(">Gyro.X:0,Gyro.Y:-6400,Gyro.Z:0", dt);
            eng.feedLine(">Accel.X:0,Accel.Y:0,Accel.Z:4096", dt);
        }
        QVERIFY(std::abs(eng.fusedPitchDeg()) > 15.0);

        for (int i = 0; i < 125; ++i) { // 2.5s
            eng.feedLine(">Gyro.X:0,Gyro.Y:0,Gyro.Z:0", dt);
            eng.feedLine(">Accel.X:0,Accel.Y:0,Accel.Z:4096", dt);
        }
        QVERIFY2(std::abs(eng.fusedPitchDeg()) < 2.0,
                 qPrintable(QString("R2-1a t=2.5s pitch=%1").arg(eng.fusedPitchDeg())));

        for (int i = 0; i < 75; ++i) { // up to 4.0s
            eng.feedLine(">Gyro.X:0,Gyro.Y:0,Gyro.Z:0", dt);
            eng.feedLine(">Accel.X:0,Accel.Y:0,Accel.Z:4096", dt);
        }
        QVERIFY2(std::abs(eng.fusedPitchDeg()) < 0.5,
                 qPrintable(QString("R2-1a t=4.0s pitch=%1").arg(eng.fusedPitchDeg())));
    }

    // 2) R2-1a saturated wrist snap (700 deg/s real turn saturating +-512 dps -> 18.8 deg discrepancy)
    {
        PlotterEngine eng;
        const double dt = 0.02;
        for (int i = 0; i < 25; ++i) {
            eng.feedLine(">Gyro.X:0,Gyro.Y:0,Gyro.Z:0", dt);
            eng.feedLine(">Accel.X:0,Accel.Y:0,Accel.Z:4096", dt);
        }
        for (int i = 1; i <= 5; ++i) {
            const double th = (70.0 * i / 5.0) * (M_PI / 180.0);
            eng.feedLine(">Gyro.X:0,Gyro.Y:-32768,Gyro.Z:0", dt);
            eng.feedLine(QString(">Accel.X:%1,Accel.Y:0,Accel.Z:%2")
                             .arg(4096.0 * std::sin(th), 0, 'f', 1)
                             .arg(4096.0 * std::cos(th), 0, 'f', 1),
                         dt);
        }
        const double th70 = 70.0 * (M_PI / 180.0);
        for (int i = 0; i < 150; ++i) { // 3.0s rest at 70 deg
            eng.feedLine(">Gyro.X:0,Gyro.Y:0,Gyro.Z:0", dt);
            eng.feedLine(QString(">Accel.X:%1,Accel.Y:0,Accel.Z:%2")
                             .arg(4096.0 * std::sin(th70), 0, 'f', 1)
                             .arg(4096.0 * std::cos(th70), 0, 'f', 1),
                         dt);
        }
        QVERIFY2(std::abs(eng.fusedPitchDeg() - 70.0) < 1.5,
                 qPrintable(QString("R2-1a snap t=3.0s pitch=%1").arg(eng.fusedPitchDeg())));
    }

    // 3) R2-1d: 2.0 deg/s uncompensated gyro bias flat over 30s -> peak < 2.0 deg, end < 0.5 deg
    {
        PlotterEngine eng;
        const double dt = 0.02;
        for (int i = 0; i < 25; ++i) {
            eng.feedLine(">Gyro.X:0,Gyro.Y:0,Gyro.Z:0", dt);
            eng.feedLine(">Accel.X:0,Accel.Y:0,Accel.Z:4096", dt);
        }
        double maxAbsPitch = 0.0;
        for (int i = 0; i < 1500; ++i) { // 30s with -128 LSB (2.0 deg/s) drift
            eng.feedLine(">Gyro.X:0,Gyro.Y:-128,Gyro.Z:0", dt);
            eng.feedLine(">Accel.X:0,Accel.Y:0,Accel.Z:4096", dt);
            maxAbsPitch = std::max(maxAbsPitch, std::abs(eng.fusedPitchDeg()));
        }
        QVERIFY2(maxAbsPitch < 2.0, qPrintable(QString("R2-1d maxPitch=%1").arg(maxAbsPitch)));
        QVERIFY2(std::abs(eng.fusedPitchDeg()) < 0.5,
                 qPrintable(QString("R2-1d endPitch=%1").arg(eng.fusedPitchDeg())));
    }

    // 4) R2-1b: slow 2.5 deg/s tilt to 45 deg with 50% gyro under-read
    {
        PlotterEngine eng;
        const double dt = 0.02;
        for (int i = 0; i < 25; ++i) {
            eng.feedLine(">Gyro.X:0,Gyro.Y:0,Gyro.Z:0", dt);
            eng.feedLine(">Accel.X:0,Accel.Y:0,Accel.Z:4096", dt);
        }
        const int steps = 900; // 18s * 2.5 deg/s = 45 deg
        for (int i = 1; i <= steps; ++i) {
            const double th = (45.0 * i / steps) * (M_PI / 180.0);
            eng.feedLine(">Gyro.X:0,Gyro.Y:-80,Gyro.Z:0", dt); // 1.25 deg/s = 50% under-read
            eng.feedLine(QString(">Accel.X:%1,Accel.Y:0,Accel.Z:%2")
                             .arg(4096.0 * std::sin(th), 0, 'f', 1)
                             .arg(4096.0 * std::cos(th), 0, 'f', 1),
                         dt);
        }
        QVERIFY2(std::abs(eng.fusedPitchDeg() - 45.0) < 2.0,
                 qPrintable(QString("R2-1b pitch=%1").arg(eng.fusedPitchDeg())));
    }

    // 5) R2-1e: 15 deg error recovery with 0.11g lateral and axial taps every 0.40s (50 Hz & 10 Hz)
    for (double dt : {0.02, 0.10}) {
        for (bool axial : {false, true}) {
            PlotterEngine eng;
            const int calSteps = (dt < 0.05) ? 25 : 6;
            for (int i = 0; i < calSteps; ++i) {
                eng.feedLine(">Gyro.X:0,Gyro.Y:0,Gyro.Z:0", dt);
                eng.feedLine(">Accel.X:0,Accel.Y:0,Accel.Z:4096", dt);
            }
            // Inject ~15 deg error
            const int errSteps = (dt < 0.05) ? 10 : 3;
            const double errLsb = (dt < 0.05) ? -4800.0 : -3200.0;
            for (int i = 0; i < errSteps; ++i) {
                eng.feedLine(QString(">Gyro.X:0,Gyro.Y:%1,Gyro.Z:0").arg(errLsb, 0, 'f', 0), dt);
                eng.feedLine(">Accel.X:0,Accel.Y:0,Accel.Z:4096", dt);
            }
            QVERIFY(std::abs(eng.fusedPitchDeg()) > 10.0);

            const int tapPeriod = static_cast<int>(std::round(0.40 / dt));
            const int totalSteps = static_cast<int>(std::round(5.0 / dt));
            for (int i = 0; i < totalSteps; ++i) {
                const bool tap = (i % tapPeriod) == 0;
                const double ax = (tap && !axial) ? (0.11 * 4096.0) : 0.0;
                const double az = (tap && axial) ? (1.11 * 4096.0) : 4096.0;
                eng.feedLine(">Gyro.X:0,Gyro.Y:0,Gyro.Z:0", dt);
                eng.feedLine(QString(">Accel.X:%1,Accel.Y:0,Accel.Z:%2").arg(ax, 0, 'f', 1).arg(az, 0, 'f', 1), dt);
            }
            const double limit5s = (dt < 0.05) ? 1.5 : 2.0;
            QVERIFY2(std::abs(eng.fusedPitchDeg()) < limit5s,
                     qPrintable(QString("R2-1e dt=%1 axial=%2 pitch5s=%3").arg(dt).arg(axial).arg(eng.fusedPitchDeg())));

            const int extraSteps = static_cast<int>(std::round(1.0 / dt));
            for (int i = 0; i < extraSteps; ++i) {
                const int idx = totalSteps + i;
                const bool tap = (idx % tapPeriod) == 0;
                const double ax = (tap && !axial) ? (0.11 * 4096.0) : 0.0;
                const double az = (tap && axial) ? (1.11 * 4096.0) : 4096.0;
                eng.feedLine(">Gyro.X:0,Gyro.Y:0,Gyro.Z:0", dt);
                eng.feedLine(QString(">Accel.X:%1,Accel.Y:0,Accel.Z:%2").arg(ax, 0, 'f', 1).arg(az, 0, 'f', 1), dt);
            }
            QVERIFY2(std::abs(eng.fusedPitchDeg()) < 1.0,
                     qPrintable(QString("R2-1e dt=%1 axial=%2 pitch6s=%3").arg(dt).arg(axial).arg(eng.fusedPitchDeg())));
        }
    }
}

void TestPlotter::testAccelBaselineDownwardDropAndStartupRecovery() {
    const double th = 30.0 * (M_PI / 180.0);

    // 1) R2-2a: 0.50g for 0.26s at startup -> 1.0g tilted 30 deg (both float and raw512)
    for (bool raw : {false, true}) {
        PlotterEngine eng;
        const double g1 = raw ? 4096.0 : 1.0;
        if (raw) eng.setGyroScaleMode("raw512");
        for (int i = 0; i < 13; ++i) { // 0.26s
            eng.feedLine(">Gyro.X:0,Gyro.Y:0,Gyro.Z:0", 0.02);
            eng.feedLine(QString(">Accel.X:0,Accel.Y:0,Accel.Z:%1").arg(0.50 * g1, 0, 'f', 3), 0.02);
        }
        for (int i = 0; i < 150; ++i) {
            eng.feedLine(">Gyro.X:0,Gyro.Y:0,Gyro.Z:0", 0.02);
            eng.feedLine(QString(">Accel.X:%1,Accel.Y:0,Accel.Z:%2")
                             .arg(g1 * std::sin(th), 0, 'f', 3)
                             .arg(g1 * std::cos(th), 0, 'f', 3),
                         0.02);
        }
        QVERIFY2(std::abs(eng.fusedPitchDeg() - 30.0) < 1.5,
                 qPrintable(QString("R2-2a raw=%1 pitch=%2").arg(raw).arg(eng.fusedPitchDeg())));
    }

    // 2) R2-2d: 0.50s at 1.0g -> 0.40s at 0.25g -> 1.0g tilted 30 deg (both float and raw512)
    for (bool raw : {false, true}) {
        PlotterEngine eng;
        const double g1 = raw ? 4096.0 : 1.0;
        if (raw) eng.setGyroScaleMode("raw512");
        for (int i = 0; i < 25; ++i) {
            eng.feedLine(">Gyro.X:0,Gyro.Y:0,Gyro.Z:0", 0.02);
            eng.feedLine(QString(">Accel.X:0,Accel.Y:0,Accel.Z:%1").arg(g1, 0, 'f', 3), 0.02);
        }
        for (int i = 0; i < 20; ++i) { // 0.40s at 0.25g
            eng.feedLine(">Gyro.X:0,Gyro.Y:0,Gyro.Z:0", 0.02);
            eng.feedLine(QString(">Accel.X:0,Accel.Y:0,Accel.Z:%1").arg(0.25 * g1, 0, 'f', 3), 0.02);
        }
        for (int i = 0; i < 150; ++i) {
            eng.feedLine(">Gyro.X:0,Gyro.Y:0,Gyro.Z:0", 0.02);
            eng.feedLine(QString(">Accel.X:%1,Accel.Y:0,Accel.Z:%2")
                             .arg(g1 * std::sin(th), 0, 'f', 3)
                             .arg(g1 * std::cos(th), 0, 'f', 3),
                         0.02);
        }
        QVERIFY2(std::abs(eng.fusedPitchDeg() - 30.0) < 1.5,
                 qPrintable(QString("R2-2d raw=%1 pitch=%2").arg(raw).arg(eng.fusedPitchDeg())));
    }

    // 3) R2-2b: 1.80g for 0.26s startup -> 1.0g tilted 30 deg
    {
        PlotterEngine eng;
        for (int i = 0; i < 13; ++i) {
            eng.feedLine(">Gyro.X:0,Gyro.Y:0,Gyro.Z:0", 0.02);
            eng.feedLine(">Accel.X:0,Accel.Y:0,Accel.Z:7373", 0.02);
        }
        for (int i = 0; i < 150; ++i) {
            eng.feedLine(">Gyro.X:0,Gyro.Y:0,Gyro.Z:0", 0.02);
            eng.feedLine(QString(">Accel.X:%1,Accel.Y:0,Accel.Z:%2")
                             .arg(4096.0 * std::sin(th), 0, 'f', 1)
                             .arg(4096.0 * std::cos(th), 0, 'f', 1),
                         0.02);
        }
        QVERIFY2(std::abs(eng.fusedPitchDeg() - 30.0) < 1.5,
                 qPrintable(QString("R2-2b pitch=%1").arg(eng.fusedPitchDeg())));
    }

    // 4) R2-2c: 1.30g centrifuge @ 180 deg/s -> < 1.0 deg pitch/roll wobble
    {
        PlotterEngine eng;
        for (int i = 0; i < 25; ++i) {
            eng.feedLine(">Gyro.X:0,Gyro.Y:0,Gyro.Z:0", 0.02);
            eng.feedLine(">Accel.X:0,Accel.Y:0,Accel.Z:4096", 0.02);
        }
        double maxWobble = 0.0;
        for (int i = 0; i < 100; ++i) {
            eng.feedLine(">Gyro.X:0,Gyro.Y:0,Gyro.Z:11520", 0.02); // 180 deg/s
            eng.feedLine(">Accel.X:0,Accel.Y:0,Accel.Z:5325", 0.02);  // 1.30g
            maxWobble = std::max({maxWobble, std::abs(eng.fusedPitchDeg()), std::abs(eng.fusedRollDeg())});
        }
        QVERIFY2(maxWobble < 1.0, qPrintable(QString("R2-2c wobble=%1").arg(maxWobble)));
    }
}

void TestPlotter::testAutoScaleShakenDpsFloatNeverFalseLocksRads() {
    auto runShakeCase = [](double gBias, double ampG, double freqHz, double dt) {
        PlotterEngine eng;
        const int steps = static_cast<int>(std::round(4.0 / dt));
        for (int i = 1; i <= steps; ++i) {
            const double t = i * dt;
            const double jit = ((i % 3) - 1) * 0.03;
            const double ax = ampG * std::sin(2.0 * M_PI * freqHz * t);
            eng.feedLine(QString(">Gyro.X:%1,Gyro.Y:%2,Gyro.Z:%3")
                             .arg(0.01 + jit, 0, 'f', 4)
                             .arg(-gBias - jit, 0, 'f', 4)
                             .arg(0.02 + jit * 0.5, 0, 'f', 4),
                         dt);
            eng.feedLine(QString(">Accel.X:%1,Accel.Y:0.0,Accel.Z:1.0").arg(ax, 0, 'f', 4), dt);
        }
        QVERIFY2(eng.resolvedGyroScaleMode() == "dps",
                 qPrintable(QString("false-locked rads: bias=%1 amp=%2 freq=%3 dt=%4")
                                .arg(gBias).arg(ampG).arg(freqHz).arg(dt)));

        // Verify subsequent 10 deg/s yaw for 1.0s does not explode 57.3x
        const double yawBefore = eng.fusedYawDeg();
        const int yawSteps = static_cast<int>(std::round(1.0 / dt));
        for (int i = 0; i < yawSteps; ++i) {
            eng.feedLine(">Gyro.X:0.0,Gyro.Y:0.0,Gyro.Z:10.0", dt);
            eng.feedLine(">Accel.X:0.0,Accel.Y:0.0,Accel.Z:1.0", dt);
        }
        QCOMPARE(eng.resolvedGyroScaleMode(), QString("dps"));
        const double dYaw = std::abs(eng.fusedYawDeg() - yawBefore);
        QVERIFY2(std::abs(dYaw - 10.0) < 2.0,
                 qPrintable(QString("dYaw=%1 bias=%2 amp=%3 freq=%4 dt=%5")
                                .arg(dYaw).arg(gBias).arg(ampG).arg(freqHz).arg(dt)));
    };

    // Full 45-case matrix at 50 Hz (dt = 0.02)
    for (double gBias : {0.1, 0.25, 0.5, 1.0, 2.0}) {
        for (double ampG : {0.22, 0.30, 0.40}) {
            for (double freqHz : {0.3, 0.5, 1.0}) {
                runShakeCase(gBias, ampG, freqHz, 0.02);
            }
        }
    }
    // 10 Hz (dt = 0.10) spot checks
    runShakeCase(0.25, 0.30, 0.5, 0.10);
    runShakeCase(0.50, 0.30, 1.0, 0.10);
    runShakeCase(2.00, 0.40, 1.0, 0.10);
}

void TestPlotter::testAutoScaleRadsAfterFastFlickAndDelayedTilt() {
    // 1) R2-3c: 7.0 rad/s yaw flick (10 frames) -> 0.8 rad/s tilt (9.81 m/s^2)
    {
        PlotterEngine eng;
        const double dt = 0.02;
        for (int i = 0; i < 10; ++i) {
            eng.feedLine(">Gyro.X:0.001,Gyro.Y:0.001,Gyro.Z:7.0", dt);
            eng.feedLine(">Accel.X:0.0,Accel.Y:0.0,Accel.Z:9.81", dt);
        }
        const double rateRad = 0.8;
        for (int i = 1; i <= 50; ++i) {
            const double th = rateRad * i * dt;
            eng.feedLine(QString(">Gyro.X:0.001,Gyro.Y:%1,Gyro.Z:0.001").arg(-rateRad, 0, 'f', 4), dt);
            eng.feedLine(QString(">Accel.X:%1,Accel.Y:0.0,Accel.Z:%2")
                             .arg(9.81 * std::sin(th), 0, 'f', 4)
                             .arg(9.81 * std::cos(th), 0, 'f', 4),
                         dt);
        }
        QCOMPARE(eng.resolvedGyroScaleMode(), QString("rads"));
        const double expectedDeg = 0.8 * (180.0 / M_PI);
        QVERIFY2(std::abs(eng.fusedPitchDeg() - expectedDeg) < 2.5,
                 qPrintable(QString("R2-3c pitch=%1 expected=%2").arg(eng.fusedPitchDeg()).arg(expectedDeg)));
    }

    // 2) 7.0 rad/s pitch flick + return -> 0.6 rad/s tilt
    {
        PlotterEngine eng;
        const double dt = 0.02;
        for (int i = 1; i <= 5; ++i) {
            const double th = 7.0 * i * dt;
            eng.feedLine(">Gyro.X:0.001,Gyro.Y:-7.0,Gyro.Z:0.001", dt);
            eng.feedLine(QString(">Accel.X:%1,Accel.Y:0.0,Accel.Z:%2")
                             .arg(9.81 * std::sin(th), 0, 'f', 4)
                             .arg(9.81 * std::cos(th), 0, 'f', 4),
                         dt);
        }
        for (int i = 1; i <= 5; ++i) {
            const double th = 7.0 * (5 - i) * dt;
            eng.feedLine(">Gyro.X:0.001,Gyro.Y:7.0,Gyro.Z:0.001", dt);
            eng.feedLine(QString(">Accel.X:%1,Accel.Y:0.0,Accel.Z:%2")
                             .arg(9.81 * std::sin(th), 0, 'f', 4)
                             .arg(9.81 * std::cos(th), 0, 'f', 4),
                         dt);
        }
        for (int i = 1; i <= 50; ++i) {
            const double th = 0.6 * i * dt;
            eng.feedLine(">Gyro.X:0.001,Gyro.Y:-0.6,Gyro.Z:0.001", dt);
            eng.feedLine(QString(">Accel.X:%1,Accel.Y:0.0,Accel.Z:%2")
                             .arg(9.81 * std::sin(th), 0, 'f', 4)
                             .arg(9.81 * std::cos(th), 0, 'f', 4),
                         dt);
        }
        QCOMPARE(eng.resolvedGyroScaleMode(), QString("rads"));
    }

    // 3) 100 stationary frames with 0.03 rad/s bias -> 0.6 rad/s tilt
    {
        PlotterEngine eng;
        const double dt = 0.02;
        for (int i = 0; i < 100; ++i) {
            eng.feedLine(">Gyro.X:0.001,Gyro.Y:-0.03,Gyro.Z:0.001", dt);
            eng.feedLine(">Accel.X:0.0,Accel.Y:0.0,Accel.Z:1.0", dt);
        }
        for (int i = 1; i <= 50; ++i) {
            const double th = 0.6 * i * dt;
            eng.feedLine(">Gyro.X:0.001,Gyro.Y:-0.63,Gyro.Z:0.001", dt);
            eng.feedLine(QString(">Accel.X:%1,Accel.Y:0.0,Accel.Z:%2")
                             .arg(std::sin(th), 0, 'f', 4)
                             .arg(std::cos(th), 0, 'f', 4),
                         dt);
        }
        QCOMPARE(eng.resolvedGyroScaleMode(), QString("rads"));
    }

    // 4) 0.8 rad/s tilt upgrades to "rads", then 45.0 float spike -> safe auto-unlock back to "dps"
    {
        PlotterEngine eng;
        const double dt = 0.02;
        for (int i = 1; i <= 50; ++i) {
            const double th = 0.8 * i * dt;
            eng.feedLine(">Gyro.X:0.001,Gyro.Y:-0.8,Gyro.Z:0.001", dt);
            eng.feedLine(QString(">Accel.X:%1,Accel.Y:0.0,Accel.Z:%2")
                             .arg(std::sin(th), 0, 'f', 4)
                             .arg(std::cos(th), 0, 'f', 4),
                         dt);
        }
        QCOMPARE(eng.resolvedGyroScaleMode(), QString("rads"));

        eng.feedLine(">Gyro.X:0.001,Gyro.Y:0.001,Gyro.Z:45.01", dt);
        eng.feedLine(">Accel.X:0.0,Accel.Y:0.0,Accel.Z:1.0", dt);
        QCOMPARE(eng.resolvedGyroScaleMode(), QString("dps"));
    }
}

void TestPlotter::testUniversalTwoGestureCalibrationAndAxisDebug() {
    PlotterEngine eng;
    const double dt = 0.02;

    // Simulate a loose breakout IMU mounted sideways & upside-down:
    // Sensor's -X points UP (gravity at rest = (-9.81, 0, 0)),
    // Sensor's +Y points FORWARD (tilting nose UP by 45 deg gives accel = (-6.937, +6.937, 0)),
    // so right-handed Right = Fwd x Up = (0,1,0) x (-1,0,0) = (0,0,+1).
    eng.startCalibration();
    QCOMPARE(eng.calibrationStage(), 1);
    for (int i = 0; i < 10; ++i) {
        eng.feedLine(">Gyro.X:1.5,Gyro.Y:-0.5,Gyro.Z:0.25", dt);
        eng.feedLine(">Accel.X:-9.81,Accel.Y:0.0,Accel.Z:0.0", dt);
    }
    QVERIFY(eng.captureCalibrationStep());
    QCOMPARE(eng.calibrationStage(), 2);

    // Reject insufficient tilt (< 9 deg) cleanly and stay in Stage 2
    eng.feedLine(">Accel.X:-9.81,Accel.Y:0.1,Accel.Z:0.0", dt);
    QVERIFY(!eng.captureCalibrationStep());
    QCOMPARE(eng.calibrationStage(), 2);

    // Tilt front edge UP by 45 deg
    for (int i = 0; i < 10; ++i) {
        eng.feedLine(">Gyro.X:1.5,Gyro.Y:-0.5,Gyro.Z:0.25", dt);
        eng.feedLine(">Accel.X:-6.9367,Accel.Y:6.9367,Accel.Z:0.0", dt);
    }
    QVERIFY(eng.captureCalibrationStep());
    QCOMPARE(eng.calibrationStage(), 0);
    QVERIFY(eng.hasCustomCalibration());
    QVERIFY(eng.calMappingSummary().contains("Fwd:+Y"));
    QVERIFY(eng.calMappingSummary().contains("Up:-X"));

    // After calibration, holding level should report ~0 deg roll/pitch
    for (int i = 0; i < 15; ++i) {
        eng.feedLine(">Gyro.X:1.5,Gyro.Y:-0.5,Gyro.Z:0.25", dt);
        eng.feedLine(">Accel.X:-9.81,Accel.Y:0.0,Accel.Z:0.0", dt);
    }
    QVERIFY(std::abs(eng.fusedRollDeg()) < 1.5);
    QVERIFY(std::abs(eng.fusedPitchDeg()) < 1.5);

    // Pitching front edge UP smoothly to +30 deg over 1.0s (gyro +30 deg/s about +Z_pcb = +Z_raw,
    // matching accel shift toward +Y_raw) should produce ~+30 deg pitch and ~0 deg roll
    const double targetRad = 30.0 * M_PI / 180.0;
    for (int i = 1; i <= 50; ++i) {
        const double th = targetRad * (static_cast<double>(i) / 50.0);
        eng.feedLine(">Gyro.X:1.5,Gyro.Y:-0.5,Gyro.Z:30.25", dt);
        eng.feedLine(QString(">Accel.X:%1,Accel.Y:%2,Accel.Z:0.0")
                         .arg(-9.81 * std::cos(th), 0, 'f', 4)
                         .arg(9.81 * std::sin(th), 0, 'f', 4),
                     dt);
    }
    QVERIFY(eng.fusedPitchDeg() > 25.0 && eng.fusedPitchDeg() < 35.0);
    QVERIFY(std::abs(eng.fusedRollDeg()) < 3.0);

    // Test Pitch invert & Solo axis locking
    const double pPos = eng.fusedPitchDeg();
    eng.setInvertPitch(true);
    QVERIFY(std::abs(eng.fusedPitchDeg() + pPos) < 0.5);
    eng.setInvertPitch(false);

    eng.toggleSoloAxis(0); // Solo Roll -> Pitch & Yaw locked to 0
    QCOMPARE(eng.soloAxis(), 0);
    QVERIFY(std::abs(eng.fusedPitchDeg()) < 1e-6);
    QVERIFY(std::abs(eng.fusedYawDeg()) < 1e-6);
    eng.toggleSoloAxis(0); // Toggle off
    QCOMPARE(eng.soloAxis(), -1);
    QVERIFY(eng.fusedPitchDeg() > 20.0);

    // Raw orientation toggle bypasses custom mount
    eng.setShowRawOrientation(true);
    QVERIFY(eng.showRawOrientation());
    eng.setShowRawOrientation(false);
    QVERIFY(!eng.showRawOrientation());
}

QTEST_MAIN(TestPlotter)
#include "test_plotter.moc"
