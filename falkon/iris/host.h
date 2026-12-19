// iris-engine: Falkon as Iris's page engine (protocol.md says what goes over the socket)
#ifndef IRIS_HOST_H
#define IRIS_HOST_H

#include "enginehooks.h"
#include "webview.h"

#include <QHash>
#include <QJsonObject>
#include <QLocalSocket>
#include <QPointer>
#include <QReadWriteLock>
#include <QSet>
#include <QTimer>
#include <QWebEngineCertificateError>
#include <QWebEngineFullScreenRequest>
#include <QWidget>

class Host;
class BraveShields;
class QEventLoop;
class QWebEngineProfile;
class QWebEngineDownloadRequest;

// a page as Iris shows it: Falkon's WebView with its menus, notifications and
// window calls sent to Iris instead
class IrisView : public WebView
{
    Q_OBJECT
public:
    IrisView(Host *host, int id, QWidget *parent);

    int id() const { return m_id; }
    QWidget *overlayWidget() override { return this; }
    void closeView() override;
    void loadInNewTab(const LoadRequest &req, Qz::NewTabPositionFlags position) override;
    bool isFullScreen() override { return m_fullScreen; }
    void requestFullScreen(bool enable) override;
    void setFullScreenFlag(bool on) { m_fullScreen = on; }

protected:
    void contextMenuEvent(QContextMenuEvent *event) override;

private:
    Host *m_host;
    int m_id;
    bool m_fullScreen = false;
};

// the one window the engine has: the pages Iris shows, where it says
class Stage : public QWidget
{
    Q_OBJECT
public:
    explicit Stage(QWidget *parent = nullptr);
    void setGapColor(const QColor &c);
};

struct Container {
    QString id;
    QString kind; // default, named, private, temporary
    QWebEngineProfile *profile = nullptr;
    bool offTheRecord() const { return kind == QLatin1String("private") || kind == QLatin1String("temporary"); }
};

struct Tab {
    int id = 0;
    QString container;
    IrisView *view = nullptr;
    int blockedFalkon = 0;
    int blockedBrave = 0;
    QString lastIconKey;
};

class Host : public QObject, public EngineHooks
{
    Q_OBJECT
public:
    explicit Host(int fd, QObject *parent = nullptr);
    ~Host() override;

    void start();
    void send(const QJsonObject &o);

    // EngineHooks
    void jsAlert(WebPage *page, const QUrl &origin, const QString &msg) override;
    bool jsConfirm(WebPage *page, const QUrl &origin, const QString &msg) override;
    bool jsPrompt(WebPage *page, const QUrl &origin, const QString &msg, const QString &def, QString *result) override;
    void newWindow(WebPage *page, QWebEngineNewWindowRequest &request) override;
    void permission(WebPage *page, const QUrl &origin, QWebEnginePage::Feature feature) override;
    void certificateError(WebPage *page, QWebEngineCertificateError &error) override;
    void fullScreen(WebPage *page, QWebEngineFullScreenRequest &request) override;
    void closeRequested(WebPage *page) override;
    bool authenticate(WebPage *page, const QUrl &url, QAuthenticator *auth, bool proxy) override;
    void savePassword(WebPage *page, const QUrl &frameUrl, const PageFormData &data, const PasswordEntry *update) override;
    void download(QWebEngineDownloadRequest *download) override;
    bool shieldsOn(const QUrl &firstParty) override;
    void blocked(const QUrl &firstParty, const QUrl &request, const char *engine) override;

    // from the views
    void viewWantsClose(IrisView *v);
    void viewOpens(IrisView *v, const QUrl &url, bool background);
    void viewFullScreen(IrisView *v, bool on);
    void viewContextMenu(IrisView *v);

    QString shieldsLevel() const { return m_level; }
    bool eventFilter(QObject *obj, QEvent *event) override;
    QString dataDir() const { return m_dataDir; }

private:
    void readSocket();
    void handle(const QJsonObject &m);

    Tab *tab(int id);
    Tab *tabOf(WebPage *page);
    Tab *tabOf(const QObject *viewOrPage);
    Container *container(const QString &id);
    int newTab(int id, const QString &containerId, const QUrl &url, bool select);
    void closeTab(int id);
    void wire(Tab *t);
    void report(Tab *t);
    void reportIcon(Tab *t);
    void layout(const QJsonObject &m);
    void releaseContainerIfEmpty(const QString &id);
    void applyShields(const QJsonObject &m);
    void checkUpdate(const QString &repo);

    // a question for the user: Iris asks, the answer comes back as `answer`
    QJsonObject ask(QJsonObject question);

    QLocalSocket *m_sock = nullptr;
    QByteArray m_in;
    Stage *m_stage = nullptr;
    QString m_dataDir;
    QColor m_bg = QColor(QStringLiteral("#f6f6f7"));
    bool m_dark = false;

    QHash<QString, Container> m_containers;
    QHash<int, Tab> m_tabs;
    QList<int> m_shown;
    int m_nextEngineId = 1 << 20;

    int m_nextReq = 1;
    QHash<int, QJsonObject> m_answers;
    QHash<int, QPointer<QEventLoop>> m_waiting;
    // asked without waiting (permissions, certificates): the answer finishes them
    QHash<int, std::function<void(const QJsonObject &)>> m_pending;

    // Shields: the level, and the sites where they are off
    QString m_level = QStringLiteral("standard");
    mutable QReadWriteLock m_offLock;
    QSet<QString> m_offSites;
    BraveShields *m_brave = nullptr;
    QTimer m_blockedTimer;
    QSet<int> m_blockedDirty;

    QString m_clipFromIris;
    QString m_lastCursor;
    int m_nextDownload = 1;
    QHash<int, QPointer<QWebEngineDownloadRequest>> m_downloads;
};

#endif
