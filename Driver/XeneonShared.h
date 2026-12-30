// State and helpers shared by all services of this driver. Every personality sets IOUserServerOneProcess, so they
// run in one process and see the same globals.
//
// The app (XeneonTouch.app, a login item) tells the driver which display the Xeneon Edge is (its CoreGraphics UUID)
// and how to scale touch, through the XeneonConfig user client. WindowServer reads a digitizer's displayUUID only
// when the service is first registered, so touch services that start before the UUID is known wait in a pending
// list and register as soon as it arrives.
#pragma once
#include <DriverKit/DriverKit.h>
#include <DriverKit/OSCollections.h>
#include <HIDDriverKit/IOHIDEventService.h>

// Values read from a touch service's personality (Info.plist).
struct XeneonPersonality {
    OSString *displayUUID;     // optional fixed UUID (development); retained, release with XeneonReleasePersonality
    uint32_t scaleX, scaleY;   // fallback per-mille scale until the app sends one
    bool skipModeSwitch;       // XeneonSkipModeSwitch: the bridge already switched the controller
};
void XeneonReadPersonality(IOService *service, XeneonPersonality *out);
void XeneonReleasePersonality(XeneonPersonality *p);

// Sets the properties every touch service needs before registering (direct touch, panel size). advertiseTouchscreen
// also sets the digitizer usage, for the mouse-mode interface whose descriptor says "mouse".
kern_return_t XeneonSetCommonProperties(IOService *service, bool advertiseTouchscreen);

// Creates the per-device config service (XeneonConfig) as a child of a touch service, from the personality's
// XeneonConfigNubProperties. It goes away with the device, so an old driver never lingers after an upgrade.
void XeneonCreateConfigNub(IOService *touchService);

// Registers a touch service with the display UUID now if known (app-supplied first, then the personality's
// fallback), else queues it until the app supplies one.
void XeneonRegisterWhenKnown(IOService *service, OSString *fallbackUUID);
// Call from Stop: drops the service from the pending and registered lists.
void XeneonServiceStopped(IOService *service);

// Sets the UUID and registers every pending service with it. Returns true if a service already registered with a
// different UUID: it keeps the old one until the device reconnects (the app then re-enumerates it).
bool XeneonSetDisplayUUID(OSString *uuid);

// Pushes the pointer down, `steps` small moves about 15 ms apart, through a registered touch service. Lets the app bring
// the Dock back to the main display without Accessibility permission (the app first puts the pointer on the edge).
kern_return_t XeneonPushPointerDown(uint32_t steps);
// The push itself, run by a touch service on its own queue.
kern_return_t XeneonPushPointerSteps(IOHIDEventService *service, uint32_t steps);

// Touch scale in per-mille set by the app (0 = not set; use the personality's value).
void XeneonSetScale(uint32_t x, uint32_t y);
void XeneonCurrentScale(const XeneonPersonality &p, uint32_t *x, uint32_t *y);
