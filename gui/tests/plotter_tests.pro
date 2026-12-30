QT += core gui qml quick testlib

CONFIG += c++17 console
CONFIG -= app_bundle

TARGET = plotter_tests
TEMPLATE = app
DESTDIR = build
OBJECTS_DIR = build
MOC_DIR = build

INCLUDEPATH += ../src

HEADERS += \
    ../src/plotter.h

SOURCES += \
    ../src/plotter.cpp \
    test_plotter.cpp
