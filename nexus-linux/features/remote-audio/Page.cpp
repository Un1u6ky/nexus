#include "Page.hpp"

#include <QLabel>
#include <QVBoxLayout>
#include <QWidget>

QWidget* makeAudioPage(QWidget* parent) {
    auto* page = new QWidget(parent);
    auto* title = new QLabel("Remote audio", page);
    auto* body = new QLabel("Remote audio is not connected on Linux yet.", page);
    body->setWordWrap(true);
    title->setAlignment(Qt::AlignCenter);
    body->setAlignment(Qt::AlignCenter);
    auto* layout = new QVBoxLayout(page);
    layout->addStretch();
    layout->addWidget(title);
    layout->addWidget(body);
    layout->addStretch();
    return page;
}
