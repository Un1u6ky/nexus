#pragma once

#include <QProcess>

#include <csignal>
#include <sys/prctl.h>

namespace nexus {

// A helper that runs as long as Nexus does (gsettings monitor, the layout watch): it ends with
// Nexus, also when Nexus is killed or crashes. Left behind, such a helper kept files of Nexus
// open, among them Nexus Camera, so the next Nexus could not take the camera.
inline void endWithNexus(QProcess* process) {
    process->setChildProcessModifier([] { prctl(PR_SET_PDEATHSIG, SIGTERM); });
}

}
