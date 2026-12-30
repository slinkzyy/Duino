#pragma once

#include <QHash>
#include <QObject>
#include <QString>
#include <QVariantList>
#include <QVariantMap>
#include <QVector>

struct CompletionSymbol {
    QString name;
    QString kind;       // "ufcs", "fn", "type", "kw", "var", "const", "mixin"
    QString returnType;
    QString firstParamType;
    QString signature;
    QString insertText;
    int cursorOffset = 0; // relative from end of insertText (e.g. -1 places cursor inside "()")
};

class DlangCompleter : public QObject {
    Q_OBJECT

public:
    explicit DlangCompleter(const QString &runtimeFile = QString(),
                            QObject *parent = nullptr);

    void indexProjectFiles(const QString &projectDir);
    QVariantList complete(const QString &bufferText, int cursorPos, bool manualTrigger = false) const;
    QVariantMap symbolInfoAt(const QString &bufferText, int cursorPos) const;
    QVariantMap findDefinition(const QString &projectDir, const QString &activeFile,
                               const QString &bufferText, int cursorPos) const;
    QVariantList documentOutline(const QString &bufferText) const;

private:
    void loadRuntimeIndex(const QString &runtimeFile);
    void indexDSourceText(const QString &src,
                          QVector<CompletionSymbol> &globalsOut,
                          QHash<QString, QVector<CompletionSymbol>> &ufcsOut,
                          QSet<QString> &knownTypes) const;
    QHash<QString, QString> parseBufferVariables(const QString &bufferText,
                                                 const QVector<CompletionSymbol> &allGlobals,
                                                 const QHash<QString, QVector<CompletionSymbol>> &allUfcs) const;
    QString inferExprType(const QString &expr,
                          const QHash<QString, QString> &vars,
                          const QVector<CompletionSymbol> &allGlobals,
                          const QHash<QString, QVector<CompletionSymbol>> &allUfcs) const;
    QString lookupReturnType(const QString &fnName,
                             const QString &receiverType,
                             const QVector<CompletionSymbol> &allGlobals,
                             const QHash<QString, QVector<CompletionSymbol>> &allUfcs) const;

    QString m_runtimeFile;
    QVector<CompletionSymbol> m_runtimeGlobals;
    QHash<QString, QVector<CompletionSymbol>> m_runtimeUfcsByType;
    QSet<QString> m_runtimeTypes;

    QVector<CompletionSymbol> m_projectGlobals;
    QHash<QString, QVector<CompletionSymbol>> m_projectUfcsByType;
    QSet<QString> m_projectTypes;
};
