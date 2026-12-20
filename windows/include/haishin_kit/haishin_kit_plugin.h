#pragma once
#include <flutter_plugin_registrar.h>

#ifdef FLUTTER_PLUGIN_IMPL
#define HK_EXPORT __declspec(dllexport)
#else
#define HK_EXPORT __declspec(dllimport)
#endif

extern "C" HK_EXPORT void HaishinKitPluginRegisterWithRegistrar(
    FlutterDesktopPluginRegistrarRef registrar);
