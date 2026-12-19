// iris-engine: Falkon's engine for Iris. Iris starts it inside its private
// compositor with IRIS_ENGINE_FD, one end of a socket pair; it never shows a
// window of Falkon's.
#include "host.h"
#include "mainapplication.h"

#include <QByteArray>
#include <cstdio>
#include <cstdlib>

int main(int argc, char *argv[])
{
    const QByteArray fd = qgetenv("IRIS_ENGINE_FD");
    if (fd.isEmpty()) {
        std::fprintf(stderr, "iris-engine is started by Iris (IRIS_ENGINE_FD is not set)\n");
        return 2;
    }
    // Wayland only: the private compositor Iris made
    if (qEnvironmentVariableIsEmpty("QT_QPA_PLATFORM"))
        qputenv("QT_QPA_PLATFORM", "wayland");
    // the window has no decorations of its own: Iris draws the frame
    qputenv("QT_WAYLAND_DISABLE_WINDOWDECORATION", "1");
    qputenv("QT_WAYLAND_SHELL_INTEGRATION", "xdg-shell");

    MainApplication::setEngineMode(true);

    // Falkon reads its arguments: none of Iris's are for it
    int fargc = 1;
    char *fargv[] = {argv[0], nullptr};
    Q_UNUSED(argc)
    MainApplication app(fargc, fargv);
    if (app.isClosing())
        return 0;
    Host *host = new Host(fd.toInt());
    EngineHooks::install(host);
    host->start();
    const int code = app.exec();
    EngineHooks::install(nullptr);
    delete host;
    return code;
}
