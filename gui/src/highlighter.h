#pragma once

#include <QRegularExpression>
#include <QSyntaxHighlighter>
#include <QTextCharFormat>
#include <QVector>

#include "theme.h"

class DlangHighlighter : public QSyntaxHighlighter {
    Q_OBJECT

public:
    explicit DlangHighlighter(QTextDocument *parent = nullptr);
    void setFileMode(const QString &fileName);
    void applyTheme(const SyntaxPalette &palette);

protected:
    void highlightBlock(const QString &text) override;

private:
    struct Rule {
        QRegularExpression pattern;
        QTextCharFormat format;
    };

    void setupRules();

    bool m_sdlMode = false;
    SyntaxPalette m_palette{
        "#c586c0", "#569cd6", "#4ec9b0", "#dcdcaa",
        "#4fc1ff", "#b5cea8", "#ce9178", "#6a9955"
    };
    QVector<Rule> m_dRules;
    QVector<Rule> m_sdlRules;
    QTextCharFormat m_commentFormat;
    QRegularExpression m_blockCommentStart;
    QRegularExpression m_blockCommentEnd;
    QRegularExpression m_nestCommentStart;
    QRegularExpression m_nestCommentEnd;
};
