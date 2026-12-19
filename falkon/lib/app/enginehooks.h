/* ============================================================
* Iris: Falkon as a page engine
* Copyright (C) 2026 Tulip Labs
*
* This program is free software: you can redistribute it and/or modify
* it under the terms of the GNU General Public License as published by
* the Free Software Foundation, either version 3 of the License, or
* (at your option) any later version.
* ============================================================ */
#ifndef ENGINEHOOKS_H
#define ENGINEHOOKS_H

#include "qzcommon.h"

#include <QUrl>
#include <QWebEnginePage>

class WebPage;
class QAuthenticator;
class QWebEngineNewWindowRequest;
class QWebEngineCertificateError;
class QWebEngineFullScreenRequest;
class QWebEngineDownloadRequest;
class QWebEngineProfile;
struct PageFormData;
struct PasswordEntry;

// What Falkon would show in a window of its own goes to the host instead.
// Falkon runs as an engine only (MainApplication::setEngineMode): there is no
// BrowserWindow, no tab bar, no dialog of Falkon's. The host (iris-engine)
// installs one of these before MainApplication is made; every place in
// Falkon that would open a widget asks it first.
class FALKON_EXPORT EngineHooks
{
public:
    virtual ~EngineHooks() = default;

    // script dialogs: the answer may take a while (the host asks the user);
    // these run a local event loop until it comes
    virtual void jsAlert(WebPage *page, const QUrl &origin, const QString &msg) = 0;
    virtual bool jsConfirm(WebPage *page, const QUrl &origin, const QString &msg) = 0;
    virtual bool jsPrompt(WebPage *page, const QUrl &origin, const QString &msg, const QString &def, QString *result) = 0;

    // pop-ups, target=_blank, window.open: the host decides where they go
    virtual void newWindow(WebPage *page, QWebEngineNewWindowRequest &request) = 0;
    virtual void permission(WebPage *page, const QUrl &origin, QWebEnginePage::Feature feature) = 0;
    // the error is deferred by the host and answered later
    virtual void certificateError(WebPage *page, QWebEngineCertificateError &error) = 0;
    virtual void fullScreen(WebPage *page, QWebEngineFullScreenRequest &request) = 0;
    virtual void closeRequested(WebPage *page) = 0;
    virtual bool authenticate(WebPage *page, const QUrl &url, QAuthenticator *auth, bool proxy) = 0;
    virtual void savePassword(WebPage *page, const QUrl &frameUrl, const PageFormData &data, const PasswordEntry *update) = 0;
    virtual void download(QWebEngineDownloadRequest *download) = 0;

    // Shields: whether blocking runs for pages of this first-party URL, and
    // what was blocked (by which engine: "falkon" or "brave")
    virtual bool shieldsOn(const QUrl &firstParty) = 0;
    virtual void blocked(const QUrl &firstParty, const QUrl &request, const char *engine) = 0;

    static EngineHooks *instance() { return s_instance; }
    static void install(EngineHooks *hooks) { s_instance = hooks; }

private:
    static inline EngineHooks *s_instance = nullptr;
};

#endif // ENGINEHOOKS_H
