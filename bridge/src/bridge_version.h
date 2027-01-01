#pragma once
#include "XeneonProtocol.h"
#ifndef BRIDGE_VERSION
#define BRIDGE_VERSION "dev-local"   // v1.2.3 or dev-<sha>, set by build.sh
#endif
#ifndef BRIDGE_BUILD
#define BRIDGE_BUILD XT_BRIDGE_REVISION   // the real one is set by build.sh
#endif
