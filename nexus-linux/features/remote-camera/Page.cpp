#include "Page.hpp"

#include <QLabel>
#include <QVBoxLayout>
#include <QWidget>

QWidget* makeCameraPage(QWidget* parent) {
    auto* page = new QWidget(parent);
    auto* title = new QLabel("Remote camera", page);
    auto* body = new QLabel("Remote camera is not connected on Linux yet.", page);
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
