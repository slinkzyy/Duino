// duino-gui — VS Code-inspired Qt Quick wrapper around `duino --json`.

#include <QGuiApplication>
#include <QIcon>
#include <QQmlApplicationEngine>
#include <QQmlContext>
#include <QQmlEngine>
#include <QQuickStyle>
#include <QUrl>

#include "backend.h"
#include "plotter.h"
#include "theme.h"

int main(int argc, char *argv[]) {
    QGuiApplication app(argc, argv);
    app.setApplicationName("duino-gui");
    app.setApplicationVersion("0.1.0");
    app.setDesktopFileName("duino-gui");
    app.setWindowIcon(QIcon(":/assets/duino-icon.png"));

    QQuickStyle::setStyle("Material");

    qmlRegisterType<SerialPlotterView>("Duino", 1, 0, "SerialPlotter");
    qmlRegisterUncreatableType<PlotterEngine>("Duino", 1, 0, "PlotterEngine",
                                              "Access via backend.plotter");

    const QString initialDir = argc > 1 ? QString::fromLocal8Bit(argv[1]) : QString();
    Theme theme;
    Backend backend(initialDir);
    backend.bindTheme(&theme);

    QQmlApplicationEngine engine;
    engine.rootContext()->setContextProperty("theme", &theme);
    engine.rootContext()->setContextProperty("backend", &backend);
    engine.load(QUrl("qrc:/Main.qml"));
    if (engine.rootObjects().isEmpty())
        return 1;

    return app.exec();
}
