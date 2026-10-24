#include "Page.hpp"

#include <QLabel>
#include <QVBoxLayout>
#include <QWidget>

QWidget* makeRemoteDesktopPage(QWidget* parent) {
    auto* page = new QWidget(parent);
    auto* title = new QLabel("Remote desktop", page);
    auto* body = new QLabel("Remote desktop is not connected on Linux yet.", page);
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
