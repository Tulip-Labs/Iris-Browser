#include "brave.h"
#include "host.h"
#include "iris_core.h"

#include "mainapplication.h"
#include "networkmanager.h"

#include <QDir>
#include <QFile>
#include <QFileInfo>
#include <QNetworkReply>
#include <QNetworkRequest>
#include <QThread>
#include <QWebEngineUrlRequestInfo>

// uBlock Origin's own lists, from its mirrors (the same lists Brave's
// Shields read). Falkon's AdBlock keeps EasyList and EasyPrivacy.
static const char *kMirror = "https://ublockorigin.github.io/uAssets/";
static const int kMaxAgeDays = 4;

QStringList BraveShields::listsFor(const QString &level)
{
    if (level == QLatin1String("off"))
        return {};
    QStringList l{
        QStringLiteral("filters/filters.txt"),
        QStringLiteral("filters/privacy.txt"),
        QStringLiteral("filters/badware.txt"),
        QStringLiteral("filters/quick-fixes.txt"),
        QStringLiteral("filters/unbreak.txt"),
    };
    if (level == QLatin1String("aggressive")) {
        l << QStringLiteral("filters/annoyances-cookies.txt")
          << QStringLiteral("filters/annoyances-others.txt");
    }
    return l;
}

BraveShields::BraveShields(Host *host, const QString &dir)
    : UrlInterceptor(nullptr)
    , m_host(host)
    , m_dir(dir)
{
    QDir().mkpath(m_dir + QStringLiteral("/lists"));
}

BraveShields::~BraveShields()
{
    QWriteLocker l(&m_lock);
    iris_adblock_destroy(m_engine);
    m_engine = nullptr;
}

bool BraveShields::ready() const
{
    QReadLocker l(&m_lock);
    return m_engine != nullptr;
}

QString BraveShields::listPath(const QString &url) const
{
    QString name = url;
    name.replace(QLatin1Char('/'), QLatin1Char('_'));
    return m_dir + QStringLiteral("/lists/") + name;
}

QString BraveShields::cachePath() const
{
    return m_dir + QStringLiteral("/brave-") + m_level + QStringLiteral(".dat");
}

void BraveShields::setLevel(const QString &level)
{
    if (level == m_level)
        return;
    m_level = level;
    if (level == QLatin1String("off"))
        return;
    loadCache();
    fetch();
}

void BraveShields::loadCache()
{
    QFile f(cachePath());
    if (!f.open(QIODevice::ReadOnly))
        return;
    const QByteArray bytes = f.readAll();
    IrisAdblock *e = iris_adblock_deserialize(reinterpret_cast<const uint8_t*>(bytes.constData()), size_t(bytes.size()));
    if (!e)
        return;
    QWriteLocker l(&m_lock);
    iris_adblock_destroy(m_engine);
    m_engine = e;
}

void BraveShields::fetch()
{
    const QStringList lists = listsFor(m_level);
    QStringList want;
    bool missing = false;
    for (const QString &u : lists) {
        QFileInfo fi(listPath(u));
        if (!fi.exists())
            missing = true;
        if (!fi.exists() || fi.lastModified().daysTo(QDateTime::currentDateTime()) >= kMaxAgeDays)
            want << u;
    }
    if (want.isEmpty()) {
        if (!ready() || missing)
            build();
        return;
    }
    m_fetching += int(want.size());
    for (const QString &u : std::as_const(want)) {
        QNetworkRequest req(QUrl(QString::fromLatin1(kMirror) + u));
        req.setAttribute(QNetworkRequest::RedirectPolicyAttribute, QNetworkRequest::NoLessSafeRedirectPolicy);
        QNetworkReply *r = mApp->networkManager()->get(req);
        connect(r, &QNetworkReply::finished, this, [this, r, u]() {
            r->deleteLater();
            if (r->error() == QNetworkReply::NoError) {
                const QByteArray body = r->readAll();
                if (body.size() > 64) {
                    QFile f(listPath(u));
                    if (f.open(QIODevice::WriteOnly))
                        f.write(body);
                }
            }
            if (--m_fetching == 0)
                build();
        });
    }
}

void BraveShields::build()
{
    const QStringList lists = listsFor(m_level);
    const QString level = m_level;
    QStringList paths;
    for (const QString &u : lists) {
        const QString p = listPath(u);
        if (QFileInfo::exists(p))
            paths << p;
    }
    if (paths.isEmpty())
        return;
    const QString cache = cachePath();
    // the rules are made off the main thread: tens of thousands of them
    QThread *t = QThread::create([paths, cache]() -> void {
        IrisAdblockBuilder *b = iris_adblock_builder_create();
        for (const QString &p : paths) {
            QFile f(p);
            if (!f.open(QIODevice::ReadOnly))
                continue;
            const QByteArray text = f.readAll();
            iris_adblock_builder_add_list(b, reinterpret_cast<const uint8_t*>(text.constData()), size_t(text.size()));
        }
        IrisAdblock *e = iris_adblock_build(b);
        iris_adblock_builder_destroy(b);
        if (!e)
            return;
        size_t len = 0;
        if (uint8_t *bytes = iris_adblock_serialize(e, &len)) {
            QFile f(cache);
            if (f.open(QIODevice::WriteOnly))
                f.write(reinterpret_cast<const char*>(bytes), qint64(len));
            iris_bytes_free(bytes, len);
        }
        iris_adblock_destroy(e);
    });
    connect(t, &QThread::finished, this, [this, t, level]() {
        t->deleteLater();
        if (level == m_level)
            loadCache();
    });
    t->start(QThread::LowPriority);
}

static const char *requestType(QWebEngineUrlRequestInfo::ResourceType t)
{
    switch (t) {
    case QWebEngineUrlRequestInfo::ResourceTypeMainFrame: return "document";
    case QWebEngineUrlRequestInfo::ResourceTypeSubFrame: return "subdocument";
    case QWebEngineUrlRequestInfo::ResourceTypeStylesheet: return "stylesheet";
    case QWebEngineUrlRequestInfo::ResourceTypeScript: return "script";
    case QWebEngineUrlRequestInfo::ResourceTypeImage:
    case QWebEngineUrlRequestInfo::ResourceTypeFavicon: return "image";
    case QWebEngineUrlRequestInfo::ResourceTypeFontResource: return "font";
    case QWebEngineUrlRequestInfo::ResourceTypeMedia: return "media";
    case QWebEngineUrlRequestInfo::ResourceTypeXhr: return "xhr";
    case QWebEngineUrlRequestInfo::ResourceTypePing:
    case QWebEngineUrlRequestInfo::ResourceTypeCspReport: return "ping";
    case QWebEngineUrlRequestInfo::ResourceTypeObject:
    case QWebEngineUrlRequestInfo::ResourceTypePluginResource: return "object";
    case QWebEngineUrlRequestInfo::ResourceTypeWebSocket: return "websocket";
    default: return "other";
    }
}

void BraveShields::interceptRequest(QWebEngineUrlRequestInfo &info)
{
    const QString scheme = info.requestUrl().scheme();
    if (scheme != QLatin1String("http") && scheme != QLatin1String("https")
        && scheme != QLatin1String("ws") && scheme != QLatin1String("wss"))
        return;
    // the page itself is never blocked: a site the user opened opens
    if (info.resourceType() == QWebEngineUrlRequestInfo::ResourceTypeMainFrame)
        return;
    const QUrl first = info.firstPartyUrl();
    if (m_level == QLatin1String("off") || !m_host->shieldsOn(first))
        return;

    QReadLocker l(&m_lock);
    if (!m_engine)
        return;
    const QByteArray url = info.requestUrl().toEncoded();
    const QByteArray src = first.toEncoded();
    IrisVerdict v{IRIS_ALLOW, nullptr};
    if (!iris_adblock_check(m_engine, url.constData(), src.constData(), requestType(info.resourceType()), &v))
        return;
    switch (v.action) {
    case IRIS_BLOCK:
        info.block(true);
        break;
    case IRIS_REDIRECT:
        // a stand-in resource (a data: address) where the real one was
        if (v.payload)
            info.redirect(QUrl(QString::fromUtf8(v.payload)));
        else
            info.block(true);
        break;
    case IRIS_REWRITE:
        if (v.payload)
            info.redirect(QUrl(QString::fromUtf8(v.payload)));
        break;
    default:
        break;
    }
    const bool hit = v.action == IRIS_BLOCK || v.action == IRIS_REDIRECT;
    iris_verdict_free(&v);
    if (hit)
        m_host->blocked(first, info.requestUrl(), "brave");
}

QString BraveShields::cosmetic(const QUrl &url) const
{
    if (m_level == QLatin1String("off"))
        return {};
    QReadLocker l(&m_lock);
    if (!m_engine)
        return {};
    const QByteArray u = url.toEncoded();
    char *json = iris_adblock_cosmetic(m_engine, u.constData());
    if (!json)
        return {};
    const QString out = QString::fromUtf8(json);
    iris_string_free(json);
    return out;
}
