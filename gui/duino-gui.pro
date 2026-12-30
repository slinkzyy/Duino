QT += core gui qml quick quickcontrols2

CONFIG += c++17 release
TARGET = duino-gui
TEMPLATE = app
DESTDIR = build

HEADERS += \
    src/backend.h \
    src/completer.h \
    src/highlighter.h \
    src/plotter.h \
    src/theme.h

SOURCES += \
    src/main.cpp \
    src/backend.cpp \
    src/completer.cpp \
    src/highlighter.cpp \
    src/plotter.cpp \
    src/theme.cpp

RESOURCES += src/resources.qrc
