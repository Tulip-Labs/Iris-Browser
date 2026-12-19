// iris-engine: Falkon's engine with Iris as its window (protocol.md)
#include "host.h"
#include "brave.h"

#include "adblockmanager.h"
#include "adblocksubscription.h"
#include "autofill.h"
#include "datapaths.h"
#include "loadrequest.h"
#include "mainapplication.h"
#include "networkmanager.h"
#include "passwordmanager.h"
#include "qztools.h"
#include "webpage.h"

#include <QAuthenticator>
#include <QBuffer>
#include <QClipboard>
#include <QContextMenuEvent>
#include <QDir>
#include <QEventLoop>
#include <QFileInfo>
#include <QGuiApplication>
#include <QJsonArray>
#include <QJsonDocument>
#include <QNetworkReply>
#include <QStandardPaths>
#include <QWebEngineContextMenuRequest>
#include <QWebEngineCookieStore>
#include <QWebEngineDownloadRequest>
#include <QWebEngineFindTextResult>
#include <QWebEngineHistory>
#include <QWebEngineNewWindowRequest>
#include <QWebEngineProfile>
#include <QWebEngineScript>
#include <QWebEngineScriptCollection>
#include <QWebEngineSettings>
#include <QtWebEngineCoreVersion>

static QString S(const char *s) { return QString::fromLatin1(s); }

// ---------------------------------------------------------------- the view

IrisView::IrisView(Host *host, int id, QWidget *parent)
    : WebView(parent)
    , m_host(host)
    , m_id(id)
{
    // Iris draws the menu: right clicks come here, not to Falkon's own
    setContextMenuPolicy(Qt::DefaultContextMenu);
}

void IrisView::closeView()
{
    m_host->viewWantsClose(this);
}

void IrisView::loadInNewTab(const LoadRequest &req, Qz::NewTabPositionFlags position)
{
    m_host->viewOpens(this, req.url(), !position.testFlag(Qz::NT_SelectedTab));
}

void IrisView::requestFullScreen(bool enable)
{
    m_fullScreen = enable;
    m_host->viewFullScreen(this, enable);
}

void IrisView::contextMenuEvent(QContextMenuEvent *event)
{
    event->accept();
    m_host->viewContextMenu(this);
}

// ---------------------------------------------------------------- the stage

Stage::Stage(QWidget *parent)
    : QWidget(parent)
{
    setWindowTitle(S("Iris engine"));
    setAttribute(Qt::WA_OpaquePaintEvent, false);
    setAutoFillBackground(true);
}

void Stage::setGapColor(const QColor &c)
{
    QPalette p = palette();
    p.setColor(QPalette::Window, c);
    setPalette(p);
}

// ---------------------------------------------------------------- the host

Host::Host(int fd, QObject *parent)
    : QObject(parent)
{
    m_sock = new QLocalSocket(this);
    if (!m_sock->setSocketDescriptor(fd)) {
        qCritical("iris-engine: IRIS_ENGINE_FD %d is not a socket", fd);
        QMetaObject::invokeMethod(qApp, "quit", Qt::QueuedConnection);
        return;
    }
    connect(m_sock, &QLocalSocket::readyRead, this, &Host::readSocket);
    connect(m_sock, &QLocalSocket::disconnected, qApp, &QCoreApplication::quit);

    m_blockedTimer.setSingleShot(true);
    m_blockedTimer.setInterval(350);
    connect(&m_blockedTimer, &QTimer::timeout, this, [this]() {
        const auto ids = m_blockedDirty;
        m_blockedDirty.clear();
        for (int id : ids) {
            if (Tab *t = tab(id))
                send({{S("ev"), S("blocked")}, {S("id"), id}, {S("count"), t->blockedFalkon + t->blockedBrave},
                      {S("falkon"), t->blockedFalkon}, {S("brave"), t->blockedBrave}});
        }
    });
}

Host::~Host()
{
    // the pages go before their profiles
    const auto ids = m_tabs.keys();
    for (int id : ids)
        closeTab(id);
    // the containers' profiles are this object's children: they go after the pages
}

void Host::start()
{
    m_containers.insert(QString(), Container{QString(), S("default"), mApp->webProfile()});

    m_stage = new Stage;
    m_stage->setGapColor(m_bg);
    m_stage->showFullScreen();

    // what a page copies goes to the desktop's clipboard, through Iris
    connect(QGuiApplication::clipboard(), &QClipboard::dataChanged, this, [this]() {
        const QString text = QGuiApplication::clipboard()->text();
        if (text.isEmpty() || text == m_clipFromIris)
            return;
        send({{S("ev"), S("clipboard")}, {S("text"), text}});
    });

    m_brave = new BraveShields(this, DataPaths::path(DataPaths::Cache) + S("/shields"));
    mApp->networkManager()->installUrlInterceptor(m_brave);

    send({{S("ev"), S("ready")}, {S("falkon"), QString::fromLatin1(Qz::VERSION)}, {S("qt"), S(qVersion())}});
}

void Host::send(const QJsonObject &o)
{
    if (!m_sock)
        return;
    m_sock->write(QJsonDocument(o).toJson(QJsonDocument::Compact));
    m_sock->write("\n");
    m_sock->flush();
}

void Host::readSocket()
{
    m_in.append(m_sock->readAll());
    int nl;
    while ((nl = int(m_in.indexOf('\n'))) >= 0) {
        const QByteArray line = m_in.left(nl);
        m_in.remove(0, nl + 1);
        if (line.trimmed().isEmpty())
            continue;
        QJsonParseError err;
        const QJsonDocument d = QJsonDocument::fromJson(line, &err);
        if (!d.isObject()) {
            qWarning("iris-engine: not a message: %s", line.left(120).constData());
            continue;
        }
        handle(d.object());
    }
}

// ---------------------------------------------------------------- containers

Container *Host::container(const QString &id)
{
    auto it = m_containers.find(id);
    if (it != m_containers.end())
        return &it.value();

    // made the first time a tab asks for it
    Container c;
    c.id = id;
    if (id == S("private")) {
        c.kind = S("private");
        c.profile = new QWebEngineProfile(this); // off the record: nothing on disk
    } else if (id.startsWith(S("tmp-"))) {
        c.kind = S("temporary");
        c.profile = new QWebEngineProfile(this);
    } else {
        c.kind = S("named");
        // each named container keeps its own cookies, storage and cache
        const QString name = S("container-") + id;
        c.profile = new QWebEngineProfile(name, this);
        const QString base = DataPaths::currentProfilePath() + S("/containers/") + id;
        QDir().mkpath(base);
        c.profile->setPersistentStoragePath(base);
        c.profile->setCachePath(DataPaths::path(DataPaths::Cache) + S("/containers/") + id);
        c.profile->setPersistentCookiesPolicy(QWebEngineProfile::AllowPersistentCookies);
        c.profile->setHttpCacheType(QWebEngineProfile::DiskHttpCache);
    }
    mApp->attachProfile(c.profile);
    return &m_containers.insert(id, c).value();
}

void Host::releaseContainerIfEmpty(const QString &id)
{
    auto it = m_containers.find(id);
    if (it == m_containers.end() || !it->offTheRecord())
        return;
    for (const Tab &t : std::as_const(m_tabs)) {
        if (t.container == id)
            return;
    }
    // a temporary or the private container goes with its last tab, and
    // everything it kept with it (it was only ever in memory)
    QWebEngineProfile *p = it->profile;
    m_containers.erase(it);
    QTimer::singleShot(0, this, [p]() { delete p; });
}

// ---------------------------------------------------------------- tabs

Tab *Host::tab(int id)
{
    auto it = m_tabs.find(id);
    return it == m_tabs.end() ? nullptr : &it.value();
}

Tab *Host::tabOf(const QObject *o)
{
    for (Tab &t : m_tabs) {
        if (t.view == o || (t.view && t.view->page() == o))
            return &t;
    }
    return nullptr;
}

Tab *Host::tabOf(WebPage *page)
{
    return tabOf(static_cast<const QObject*>(page));
}

int Host::newTab(int id, const QString &containerId, const QUrl &url, bool select)
{
    if (id <= 0)
        id = m_nextEngineId++;
    if (m_tabs.contains(id))
        return id;
    Container *c = container(containerId);
    Tab t;
    t.id = id;
    t.container = containerId;
    t.view = new IrisView(this, id, m_stage);
    t.view->setPage(new WebPage(c->profile, t.view));
    t.view->page()->setBackgroundColor(m_bg);
    t.view->hide();
    m_tabs.insert(id, t);
    wire(tab(id));
    if (url.isValid() && !url.isEmpty())
        t.view->load(url);
    if (select)
        t.view->setFocus();
    return id;
}

void Host::closeTab(int id)
{
    Tab *t = tab(id);
    if (!t)
        return;
    const QString cid = t->container;
    IrisView *v = t->view;
    m_tabs.remove(id);
    m_shown.removeAll(id);
    if (v) {
        v->hide();
        // the view takes its page with it (the page is its child): a
        // profile is never left with pages when it goes
        delete v;
    }
    releaseContainerIfEmpty(cid);
}

bool Host::eventFilter(QObject *obj, QEvent *event)
{
    if (event->type() == QEvent::CursorChange) {
        if (auto *w = qobject_cast<QWidget*>(obj)) {
            QString shape = S("default");
            switch (w->cursor().shape()) {
            case Qt::PointingHandCursor: shape = S("pointer"); break;
            case Qt::IBeamCursor: shape = S("text"); break;
            case Qt::OpenHandCursor: case Qt::ClosedHandCursor: case Qt::SizeAllCursor: shape = S("grab"); break;
            case Qt::SizeHorCursor: case Qt::SplitHCursor: shape = S("ew-resize"); break;
            case Qt::SizeVerCursor: case Qt::SplitVCursor: shape = S("ns-resize"); break;
            default: break;
            }
            if (shape != m_lastCursor) {
                m_lastCursor = shape;
                send({{S("ev"), S("cursor")}, {S("shape"), shape}});
            }
        }
    }
    return QObject::eventFilter(obj, event);
}

void Host::wire(Tab *t)
{
    IrisView *v = t->view;
    // the page's own widget gets the cursor (it appears after the first load)
    auto watchCursor = [this, v]() {
        if (QWidget *w = v->focusProxy())
            w->installEventFilter(this);
    };
    watchCursor();
    connect(v, &QWebEngineView::loadStarted, this, watchCursor);
    WebPage *p = v->page();
    const int id = t->id;
    auto changed = [this, id]() {
        if (Tab *t = tab(id))
            report(t);
    };
    connect(v, &QWebEngineView::urlChanged, this, changed);
    connect(v, &QWebEngineView::titleChanged, this, changed);
    connect(v, &QWebEngineView::loadStarted, this, [this, id]() {
        if (Tab *t = tab(id)) {
            t->blockedFalkon = t->blockedBrave = 0;
            m_blockedDirty.insert(id);
            m_blockedTimer.start();
            report(t);
        }
    });
    connect(v, &QWebEngineView::loadProgress, this, changed);
    connect(v, &QWebEngineView::loadFinished, this, [this, id](bool) {
        if (Tab *t = tab(id)) {
            report(t);
            send({{S("ev"), S("committed")}, {S("id"), id}, {S("url"), t->view->url().toString()},
                  {S("title"), t->view->title()}, {S("private"), container(t->container)->offTheRecord()}});
        }
    });
    connect(v, &QWebEngineView::iconChanged, this, [this, id]() {
        if (Tab *t = tab(id))
            reportIcon(t);
    });
    connect(p, &QWebEnginePage::recentlyAudibleChanged, this, changed);
    connect(p, &QWebEnginePage::audioMutedChanged, this, changed);
    connect(p, &QWebEnginePage::linkHovered, this, [this, id](const QString &url) {
        send({{S("ev"), S("hover")}, {S("id"), id}, {S("url"), url}});
    });
    connect(p, &QWebEnginePage::renderProcessTerminated, this, [this, id](QWebEnginePage::RenderProcessTerminationStatus s, int) {
        if (s != QWebEnginePage::NormalTerminationStatus)
            send({{S("ev"), S("crashed")}, {S("id"), id}});
    });
    connect(p, &QWebEnginePage::findTextFinished, this, [this, id](const QWebEngineFindTextResult &r) {
        send({{S("ev"), S("find")}, {S("id"), id}, {S("matches"), r.numberOfMatches()}, {S("active"), r.activeMatch()}});
    });
    // Brave's cosmetic rules: what a page should hide, before its own scripts run
    connect(p, &WebPage::navigationRequestAccepted, this, [this, p](const QUrl &url, QWebEnginePage::NavigationType, bool mainFrame) {
        if (!mainFrame)
            return;
        const auto old = p->scripts().find(S("iris-shields"));
        for (const QWebEngineScript &s : old)
            p->scripts().remove(s);
        if (!shieldsOn(url))
            return;
        const QString json = m_brave->cosmetic(url);
        if (json.isEmpty())
            return;
        const QJsonObject c = QJsonDocument::fromJson(json.toUtf8()).object();
        const QString css = c.value(S("css")).toString();
        const QString js = c.value(S("script")).toString();
        if (css.isEmpty() && js.isEmpty())
            return;
        QString src = js;
        if (!css.isEmpty()) {
            const QByteArray cssJson = QJsonDocument(QJsonArray{css}).toJson(QJsonDocument::Compact);
            src += S("\n;(function(){var c=") + QString::fromUtf8(cssJson) + S("[0];var add=function(){var s=document.createElement('style');s.id='iris-shields';s.textContent=c;(document.head||document.documentElement).appendChild(s);};if(document.documentElement)add();else document.addEventListener('readystatechange',add,{once:true});})();");
        }
        QWebEngineScript s;
        s.setName(S("iris-shields"));
        s.setInjectionPoint(QWebEngineScript::DocumentCreation);
        s.setWorldId(QWebEngineScript::MainWorld);
        s.setRunsOnSubFrames(false);
        s.setSourceCode(src);
        p->scripts().insert(s);
    });
}

void Host::report(Tab *t)
{
    IrisView *v = t->view;
    WebPage *p = v->page();
    if (!p)
        return;
    const QUrl url = v->url();
    send({
        {S("ev"), S("tab")}, {S("id"), t->id},
        {S("url"), url.toString()},
        {S("title"), v->title(true)},
        {S("loading"), v->isLoading()},
        {S("progress"), v->loadingProgress()},
        {S("back"), v->history()->canGoBack()},
        {S("fwd"), v->history()->canGoForward()},
        {S("secure"), url.scheme() == S("https")},
        {S("audio"), p->recentlyAudible()},
        {S("muted"), p->isAudioMuted()},
        {S("zoom"), int(qRound(v->zoomFactor() * 100))},
    });
}

void Host::reportIcon(Tab *t)
{
    const QIcon icon = t->view->icon(true);
    if (icon.isNull())
        return;
    QImage img = icon.pixmap(32, 32).toImage().convertToFormat(QImage::Format_RGBA8888_Premultiplied);
    if (img.isNull())
        return;
    if (img.width() != 32 || img.height() != 32)
        img = img.scaled(32, 32, Qt::KeepAspectRatio, Qt::SmoothTransformation).convertToFormat(QImage::Format_RGBA8888_Premultiplied);
    QByteArray px(reinterpret_cast<const char*>(img.constBits()), int(img.sizeInBytes()));
    // tightly packed rows
    if (img.bytesPerLine() != img.width() * 4) {
        px.clear();
        for (int y = 0; y < img.height(); ++y)
            px.append(reinterpret_cast<const char*>(img.constScanLine(y)), img.width() * 4);
    }
    const QString key = QString::fromLatin1(px.toBase64());
    if (key == t->lastIconKey)
        return;
    t->lastIconKey = key;
    send({{S("ev"), S("icon")}, {S("id"), t->id}, {S("w"), img.width()}, {S("h"), img.height()}, {S("rgba"), key}});
}

void Host::layout(const QJsonObject &m)
{
    if (m.contains(S("gap_color")))
        m_stage->setGapColor(QColor(m.value(S("gap_color")).toString()));
    QList<int> shown;
    const QJsonArray panes = m.value(S("panes")).toArray();
    for (const QJsonValue &pv : panes) {
        const QJsonObject pane = pv.toObject();
        Tab *t = tab(pane.value(S("id")).toInt());
        if (!t)
            continue;
        t->view->setGeometry(pane.value(S("x")).toInt(), pane.value(S("y")).toInt(),
                             qMax(1, pane.value(S("w")).toInt()), qMax(1, pane.value(S("h")).toInt()));
        t->view->show();
        shown << t->id;
    }
    // the others are hidden (and their pages told so: timers slow down)
    for (int id : std::as_const(m_shown)) {
        if (!shown.contains(id))
            if (Tab *t = tab(id))
                t->view->hide();
    }
    for (Tab &t : m_tabs) {
        if (!shown.contains(t.id) && t.view->isVisible())
            t.view->hide();
    }
    m_shown = shown;
    if (Tab *f = tab(m.value(S("focus")).toInt())) {
        f->view->setFocus();
        if (QWidget *w = f->view->inputWidget())
            w->setFocus();
    }
}

// ---------------------------------------------------------------- messages

void Host::handle(const QJsonObject &m)
{
    const QString op = m.value(S("op")).toString();
    const int id = m.value(S("id")).toInt();

    if (op == S("hello")) {
        m_dark = m.value(S("dark")).toBool();
        if (m.contains(S("bg")))
            m_bg = QColor(m.value(S("bg")).toString());
        m_dataDir = m.value(S("data")).toString();
        if (m_stage)
            m_stage->setGapColor(m_bg);
    } else if (op == S("containers")) {
        // the named ones are made when a tab first needs them; nothing to do
        // but make sure none of them is mistaken for a temporary one
    } else if (op == S("tab_new")) {
        newTab(id, m.value(S("container")).toString(), QUrl::fromUserInput(m.value(S("url")).toString()), m.value(S("select")).toBool());
    } else if (op == S("tab_close")) {
        closeTab(id);
    } else if (op == S("load")) {
        if (Tab *t = tab(id))
            t->view->load(QUrl::fromUserInput(m.value(S("url")).toString()));
    } else if (op == S("nav")) {
        Tab *t = tab(id);
        if (!t)
            return;
        const QString d = m.value(S("do")).toString();
        if (d == S("back")) t->view->back();
        else if (d == S("forward")) t->view->forward();
        else if (d == S("reload")) t->view->reload();
        else if (d == S("reload_bypass")) t->view->reloadBypassCache();
        else if (d == S("stop")) t->view->stop();
    } else if (op == S("zoom")) {
        if (Tab *t = tab(id)) {
            const int s = m.value(S("step")).toInt();
            if (s > 0) t->view->zoomIn();
            else if (s < 0) t->view->zoomOut();
            else t->view->zoomReset();
            report(t);
        }
    } else if (op == S("mute")) {
        if (Tab *t = tab(id))
            t->view->page()->setAudioMuted(m.value(S("on")).toBool());
    } else if (op == S("find")) {
        if (Tab *t = tab(id)) {
            QWebEnginePage::FindFlags f;
            if (m.value(S("back")).toBool())
                f |= QWebEnginePage::FindBackward;
            t->view->page()->findText(m.value(S("text")).toString(), f);
        }
    } else if (op == S("find_stop")) {
        if (Tab *t = tab(id))
            t->view->page()->findText(QString());
    } else if (op == S("edit")) {
        if (Tab *t = tab(id)) {
            const QString d = m.value(S("do")).toString();
            static const QHash<QString, QWebEnginePage::WebAction> acts{
                {S("cut"), QWebEnginePage::Cut}, {S("copy"), QWebEnginePage::Copy},
                {S("paste"), QWebEnginePage::Paste}, {S("select_all"), QWebEnginePage::SelectAll},
                {S("undo"), QWebEnginePage::Undo}, {S("redo"), QWebEnginePage::Redo},
            };
            if (acts.contains(d))
                t->view->triggerPageAction(acts.value(d));
        }
    } else if (op == S("context_do")) {
        if (Tab *t = tab(id)) {
            const QString d = m.value(S("do")).toString();
            static const QHash<QString, QWebEnginePage::WebAction> acts{
                {S("copy_link"), QWebEnginePage::CopyLinkToClipboard},
                {S("save_link"), QWebEnginePage::DownloadLinkToDisk},
                {S("copy_image"), QWebEnginePage::CopyImageToClipboard},
                {S("copy_image_url"), QWebEnginePage::CopyImageUrlToClipboard},
                {S("save_image"), QWebEnginePage::DownloadImageToDisk},
                {S("copy_media"), QWebEnginePage::CopyMediaUrlToClipboard},
                {S("save_media"), QWebEnginePage::DownloadMediaToDisk},
                {S("save_page"), QWebEnginePage::SavePage},
                {S("view_source"), QWebEnginePage::ViewSource},
            };
            if (acts.contains(d))
                t->view->triggerPageAction(acts.value(d));
        }
    } else if (op == S("layout")) {
        layout(m);
    } else if (op == S("answer")) {
        const int req = m.value(S("req")).toInt();
        if (m_pending.contains(req)) {
            auto f = m_pending.take(req);
            f(m);
        } else {
            m_answers.insert(req, m);
            if (auto loop = m_waiting.value(req))
                loop->quit();
        }
    } else if (op == S("shields")) {
        applyShields(m);
    } else if (op == S("download_cancel")) {
        if (auto d = m_downloads.value(id))
            d->cancel();
    } else if (op == S("forget_container")) {
        const QString cid = m.value(S("container")).toString();
        Container *c = container(cid);
        c->profile->clearHttpCache();
        c->profile->cookieStore()->deleteAllCookies();
        c->profile->clearAllVisitedLinks();
    } else if (op == S("clear")) {
        QWebEngineProfile *p = mApp->webProfile();
        for (const QJsonValue &w : m.value(S("what")).toArray()) {
            if (w.toString() == S("cache")) p->clearHttpCache();
            else if (w.toString() == S("cookies")) p->cookieStore()->deleteAllCookies();
        }
    } else if (op == S("clipboard")) {
        // the desktop copied: the pages paste it (the engine has no desktop of its own)
        m_clipFromIris = m.value(S("text")).toString();
        QGuiApplication::clipboard()->setText(m_clipFromIris);
    } else if (op == S("check_update")) {
        checkUpdate(m.value(S("repo")).toString());
    } else if (op == S("quit")) {
        qApp->quit();
    }
}

void Host::applyShields(const QJsonObject &m)
{
    m_level = m.value(S("level")).toString(S("standard"));
    {
        QWriteLocker l(&m_offLock);
        m_offSites.clear();
        for (const QJsonValue &v : m.value(S("off_sites")).toArray())
            m_offSites.insert(v.toString().toLower());
    }
    // Falkon's AdBlock: EasyList and EasyPrivacy, and at "aggressive" the
    // annoyance lists too
    AdBlockManager *ab = AdBlockManager::instance();
    ab->setEnabled(m_level != S("off"));
    struct Sub { const char *title; const char *url; bool aggressiveOnly; };
    static const Sub subs[] = {
        {"EasyList", "https://easylist.to/easylist/easylist.txt", false},
        {"EasyPrivacy", "https://easylist.to/easylist/easyprivacy.txt", false},
        {"Fanboy's Annoyance List", "https://secure.fanboy.co.nz/fanboy-annoyance.txt", true},
    };
    for (const Sub &s : subs) {
        AdBlockSubscription *have = nullptr;
        for (AdBlockSubscription *x : ab->subscriptions()) {
            if (x->url() == QUrl(S(s.url)))
                have = x;
        }
        const bool want = m_level != S("off") && (!s.aggressiveOnly || m_level == S("aggressive"));
        if (want && !have)
            ab->addSubscription(S(s.title), S(s.url));
        else if (!want && have && have->canBeRemoved())
            ab->removeSubscription(have);
    }
    m_brave->setLevel(m_level);
}

bool Host::shieldsOn(const QUrl &firstParty)
{
    if (m_level == S("off"))
        return false;
    QString host = firstParty.host().toLower();
    QReadLocker l(&m_offLock);
    if (m_offSites.isEmpty())
        return true;
    // the site and every domain above it
    while (!host.isEmpty()) {
        if (m_offSites.contains(host))
            return false;
        const int dot = int(host.indexOf(QLatin1Char('.')));
        if (dot < 0)
            break;
        host = host.mid(dot + 1);
    }
    return true;
}

void Host::blocked(const QUrl &firstParty, const QUrl &request, const char *engine)
{
    Q_UNUSED(request)
    const bool brave = qstrcmp(engine, "brave") == 0;
    const QString host = firstParty.host();
    QMetaObject::invokeMethod(this, [this, host, brave]() {
        for (Tab &t : m_tabs) {
            if (t.view && t.view->url().host() == host) {
                (brave ? t.blockedBrave : t.blockedFalkon)++;
                m_blockedDirty.insert(t.id);
            }
        }
        if (!m_blockedTimer.isActive())
            m_blockedTimer.start();
    }, Qt::QueuedConnection);
}

void Host::checkUpdate(const QString &repo)
{
    if (repo.isEmpty())
        return;
    // Iris's releases are never marked latest (the old Android app reads
    // releases/latest): the newest cef-v* release in the list is Iris's
    QNetworkRequest req(QUrl(S("https://api.github.com/repos/") + repo + S("/releases?per_page=30")));
    req.setRawHeader("Accept", "application/vnd.github+json");
    QNetworkReply *r = mApp->networkManager()->get(req);
    connect(r, &QNetworkReply::finished, this, [this, r]() {
        r->deleteLater();
        const QJsonArray list = QJsonDocument::fromJson(r->readAll()).array();
        for (const QJsonValue &v : list) {
            const QJsonObject o = v.toObject();
            const QString tag = o.value(S("tag_name")).toString();
            if (!tag.startsWith(S("cef-v")) || o.value(S("draft")).toBool() || o.value(S("prerelease")).toBool())
                continue;
            send({{S("ev"), S("update")}, {S("tag"), tag}, {S("url"), o.value(S("html_url")).toString()}});
            return;
        }
    });
}

// ---------------------------------------------------------------- questions

QJsonObject Host::ask(QJsonObject q)
{
    const int req = m_nextReq++;
    q.insert(S("ev"), S("dialog"));
    q.insert(S("req"), req);
    send(q);
    QEventLoop loop;
    m_waiting.insert(req, &loop);
    // a page that is closed meanwhile ends the wait with no
    if (!m_answers.contains(req))
        loop.exec();
    m_waiting.remove(req);
    return m_answers.take(req);
}

void Host::jsAlert(WebPage *page, const QUrl &origin, const QString &msg)
{
    Tab *t = tabOf(page);
    const QJsonObject a = ask({{S("kind"), S("alert")}, {S("id"), t ? t->id : 0}, {S("origin"), origin.host()}, {S("text"), msg}});
    if (a.value(S("always")).toBool())
        page->setBlockDialogs(true);
}

bool Host::jsConfirm(WebPage *page, const QUrl &origin, const QString &msg)
{
    Tab *t = tabOf(page);
    const QJsonObject a = ask({{S("kind"), S("confirm")}, {S("id"), t ? t->id : 0}, {S("origin"), origin.host()}, {S("text"), msg}});
    if (a.value(S("always")).toBool())
        page->setBlockDialogs(true);
    return a.value(S("ok")).toBool();
}

bool Host::jsPrompt(WebPage *page, const QUrl &origin, const QString &msg, const QString &def, QString *result)
{
    Tab *t = tabOf(page);
    const QJsonObject a = ask({{S("kind"), S("prompt")}, {S("id"), t ? t->id : 0}, {S("origin"), origin.host()}, {S("text"), msg}, {S("default"), def}});
    if (a.value(S("always")).toBool())
        page->setBlockDialogs(true);
    if (result)
        *result = a.value(S("text")).toString();
    return a.value(S("ok")).toBool();
}

bool Host::authenticate(WebPage *page, const QUrl &url, QAuthenticator *auth, bool proxy)
{
    Tab *t = tabOf(page);
    const QJsonObject a = ask({{S("kind"), S("auth")}, {S("id"), t ? t->id : 0}, {S("host"), url.host()},
                               {S("text"), auth->realm()}, {S("proxy"), proxy}});
    if (!a.value(S("ok")).toBool())
        return false;
    auth->setUser(a.value(S("user")).toString());
    auth->setPassword(a.value(S("pass")).toString());
    return true;
}

static QString featureName(QWebEnginePage::Feature f)
{
    switch (f) {
    case QWebEnginePage::Notifications: return S("notifications");
    case QWebEnginePage::Geolocation: return S("location");
    case QWebEnginePage::MediaAudioCapture: return S("microphone");
    case QWebEnginePage::MediaVideoCapture: return S("camera");
    case QWebEnginePage::MediaAudioVideoCapture: return S("camera and microphone");
    case QWebEnginePage::MouseLock: return S("pointer lock");
    case QWebEnginePage::DesktopVideoCapture: return S("screen");
    case QWebEnginePage::DesktopAudioVideoCapture: return S("screen and sound");
    default: return S("something");
    }
}

void Host::permission(WebPage *page, const QUrl &origin, QWebEnginePage::Feature feature)
{
    Tab *t = tabOf(page);
    if (feature == QWebEnginePage::MouseLock && t && t->view->isFullScreen()) {
        page->setFeaturePermission(origin, feature, QWebEnginePage::PermissionGrantedByUser);
        return;
    }
    const int req = m_nextReq++;
    QPointer<WebPage> pp = page;
    m_pending.insert(req, [pp, origin, feature](const QJsonObject &a) {
        if (pp)
            pp->setFeaturePermission(origin, feature, a.value(S("ok")).toBool() ? QWebEnginePage::PermissionGrantedByUser : QWebEnginePage::PermissionDeniedByUser);
    });
    send({{S("ev"), S("dialog")}, {S("req"), req}, {S("kind"), S("permission")}, {S("id"), t ? t->id : 0},
          {S("origin"), origin.host()}, {S("feature"), featureName(feature)}});
}

void Host::certificateError(WebPage *page, QWebEngineCertificateError &error)
{
    Tab *t = tabOf(page);
    if (!error.isOverridable()) {
        error.rejectCertificate();
        return;
    }
    error.defer();
    const int req = m_nextReq++;
    QWebEngineCertificateError e = error;
    m_pending.insert(req, [e](const QJsonObject &a) mutable {
        if (a.value(S("ok")).toBool())
            e.acceptCertificate();
        else
            e.rejectCertificate();
    });
    send({{S("ev"), S("dialog")}, {S("req"), req}, {S("kind"), S("cert")}, {S("id"), t ? t->id : 0},
          {S("host"), error.url().host()}, {S("text"), error.description()}});
}

void Host::savePassword(WebPage *page, const QUrl &frameUrl, const PageFormData &data, const PasswordEntry *update)
{
    Tab *t = tabOf(page);
    // only the default and named containers keep passwords
    if (!t || container(t->container)->offTheRecord())
        return;
    const int req = m_nextReq++;
    const PasswordEntry upd = update ? *update : PasswordEntry();
    const bool isUpdate = update != nullptr;
    m_pending.insert(req, [frameUrl, data, upd, isUpdate](const QJsonObject &a) {
        if (a.value(S("never")).toBool()) {
            mApp->autoFill()->blockStoringforUrl(frameUrl);
            return;
        }
        if (!a.value(S("ok")).toBool())
            return;
        if (isUpdate)
            mApp->autoFill()->updateEntry(upd);
        else
            mApp->autoFill()->addEntry(frameUrl, data);
    });
    send({{S("ev"), S("dialog")}, {S("req"), req}, {S("kind"), S("password")}, {S("id"), t->id},
          {S("host"), frameUrl.host()}, {S("text"), data.username}, {S("update"), isUpdate}});
}

// ---------------------------------------------------------------- windows the pages open

void Host::newWindow(WebPage *page, QWebEngineNewWindowRequest &request)
{
    Tab *from = tabOf(page);
    const QString cid = from ? from->container : QString();
    const bool background = request.destination() == QWebEngineNewWindowRequest::InNewBackgroundTab;
    const int id = newTab(0, cid, QUrl(), !background);
    Tab *t = tab(id);
    request.openIn(t->view->page());
    send({{S("ev"), S("tab_opened")}, {S("id"), id}, {S("from"), from ? from->id : 0}, {S("container"), cid},
          {S("url"), request.requestedUrl().toString()}, {S("background"), background}});
}

void Host::viewOpens(IrisView *v, const QUrl &url, bool background)
{
    Tab *from = tabOf(v);
    const QString cid = from ? from->container : QString();
    const int id = newTab(0, cid, url, !background);
    send({{S("ev"), S("tab_opened")}, {S("id"), id}, {S("from"), from ? from->id : 0}, {S("container"), cid},
          {S("url"), url.toString()}, {S("background"), background}});
}

void Host::closeRequested(WebPage *page)
{
    if (Tab *t = tabOf(page))
        send({{S("ev"), S("close")}, {S("id"), t->id}});
}

void Host::viewWantsClose(IrisView *v)
{
    send({{S("ev"), S("close")}, {S("id"), v->id()}});
}

void Host::fullScreen(WebPage *page, QWebEngineFullScreenRequest &request)
{
    Tab *t = tabOf(page);
    if (!t) {
        request.reject();
        return;
    }
    t->view->setFullScreenFlag(request.toggleOn());
    request.accept();
    send({{S("ev"), S("fullscreen")}, {S("id"), t->id}, {S("on"), request.toggleOn()}});
}

void Host::viewFullScreen(IrisView *v, bool on)
{
    send({{S("ev"), S("fullscreen")}, {S("id"), v->id()}, {S("on"), on}});
}

void Host::viewContextMenu(IrisView *v)
{
    const QWebEngineContextMenuRequest *r = v->lastContextMenuRequest();
    if (!r)
        return;
    QString media;
    switch (r->mediaType()) {
    case QWebEngineContextMenuRequest::MediaTypeImage: media = S("image"); break;
    case QWebEngineContextMenuRequest::MediaTypeVideo: media = S("video"); break;
    case QWebEngineContextMenuRequest::MediaTypeAudio: media = S("audio"); break;
    default: break;
    }
    send({
        {S("ev"), S("context")}, {S("id"), v->id()},
        {S("x"), r->position().x()}, {S("y"), r->position().y()},
        {S("link"), r->linkUrl().toString()}, {S("link_text"), r->linkText()},
        {S("image"), media == S("image") ? r->mediaUrl().toString() : QString()},
        {S("media"), media}, {S("media_url"), r->mediaUrl().toString()},
        {S("selection"), r->selectedText()},
        {S("editable"), r->isContentEditable()},
        {S("can_paste"), bool(r->editFlags() & QWebEngineContextMenuRequest::CanPaste)},
    });
}

// ---------------------------------------------------------------- downloads

void Host::download(QWebEngineDownloadRequest *d)
{
    const int id = m_nextDownload++;
    m_downloads.insert(id, d);
    QString dir = QStandardPaths::writableLocation(QStandardPaths::DownloadLocation);
    if (dir.isEmpty())
        dir = QDir::homePath();
    QDir().mkpath(dir);
    // a name of its own: report.pdf, report (1).pdf, ...
    QString name = d->downloadFileName();
    if (QFileInfo::exists(dir + QLatin1Char('/') + name))
        name = QzTools::ensureUniqueFilename(dir + QLatin1Char('/') + name).section(QLatin1Char('/'), -1);
    d->setDownloadDirectory(dir);
    d->setDownloadFileName(name);
    auto tell = [this, id, d]() {
        QString state = S("progress");
        switch (d->state()) {
        case QWebEngineDownloadRequest::DownloadCompleted: state = S("done"); break;
        case QWebEngineDownloadRequest::DownloadCancelled: state = S("cancelled"); break;
        case QWebEngineDownloadRequest::DownloadInterrupted: state = S("failed"); break;
        default: break;
        }
        send({{S("ev"), S("download")}, {S("id"), id}, {S("name"), d->downloadFileName()},
              {S("path"), QString(d->downloadDirectory() + QLatin1Char('/') + d->downloadFileName())},
              {S("received"), double(d->receivedBytes())}, {S("total"), double(d->totalBytes())}, {S("state"), state}});
        if (state != S("progress"))
            m_downloads.remove(id);
    };
    connect(d, &QWebEngineDownloadRequest::receivedBytesChanged, this, tell);
    connect(d, &QWebEngineDownloadRequest::stateChanged, this, tell);
    d->accept();
    tell();
}
