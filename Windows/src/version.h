#pragma once
// One place for the Windows version. app.rc, setup.rc, the application and the installer all read it.
// A fixture build may override the three numbers with /p:DmVersion=major.minor.patch (see tools/build.ps1).
#ifndef DM_MAJOR
#define DM_MAJOR 1
#endif
#ifndef DM_MINOR
#define DM_MINOR 10
#endif
#ifndef DM_PATCH
#define DM_PATCH 0
#endif
#define DM_STR2(x) #x
#define DM_STR(x) DM_STR2(x)
#define DM_VERSION_STRING DM_STR(DM_MAJOR) "." DM_STR(DM_MINOR) "." DM_STR(DM_PATCH)
#define DM_VERSION_NUMBERS DM_MAJOR,DM_MINOR,DM_PATCH,0
#define DM_DESCRIPTION "Easily switch between different display configurations"
#define DM_WIDEN2(x) L##x
#define DM_WIDEN(x) DM_WIDEN2(x)
#define DM_VERSION_WIDE DM_WIDEN(DM_VERSION_STRING)
