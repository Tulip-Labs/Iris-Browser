// Brave's Shields engine (adblock-rust, through Iris's Rust core) beside
// Falkon's own AdBlock: a URL interceptor of Falkon's network layer, and the
// cosmetic rules (hidden elements, scriptlets) put into each page before its
// own scripts.
#ifndef IRIS_BRAVE_H
#define IRIS_BRAVE_H

#include "urlinterceptor.h"

#include <QReadWriteLock>
#include <QDateTime>
#include <QStringList>

struct IrisAdblock;
class Host;
class QNetworkReply;

class BraveShields : public UrlInterceptor
{
    Q_OBJECT
public:
    BraveShields(Host *host, const QString &dir);
    ~BraveShields() override;

    void interceptRequest(QWebEngineUrlRequestInfo &info) override;

    // the level changed: the lists for it (fetched now when missing or old)
    void setLevel(const QString &level);
    // JSON as iris_adblock_cosmetic gives it, or empty
    QString cosmetic(const QUrl &url) const;
    bool ready() const;

    static QStringList listsFor(const QString &level);

private:
    void loadCache();
    void fetch();
    void build();
    QString listPath(const QString &url) const;
    QString cachePath() const;

    Host *m_host;
    QString m_dir;
    QString m_level;
    // asked from the network layer's thread, swapped when the lists change
    mutable QReadWriteLock m_lock;
    IrisAdblock *m_engine = nullptr;
    int m_fetching = 0;
};

#endif
