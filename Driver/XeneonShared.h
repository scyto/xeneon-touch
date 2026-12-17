// State shared by all services of this driver. Every personality sets IOUserServerOneProcess, so they run in
// one process and see the same globals.
//
// The app (XeneonTouch.app, a login item) tells the driver which display the Xeneon is (its CoreGraphics UUID)
// and how to scale touch, through the XeneonConfig user client. WindowServer reads a digitizer's displayUUID
// only when the service is first registered, so touch services that start before the UUID is known wait in a
// pending list and register as soon as it arrives.
#pragma once
#include <DriverKit/DriverKit.h>
#include <DriverKit/OSCollections.h>

typedef void (*XeneonApplyUUID)(IOService *service, OSString *uuid);

void XeneonSharedInit(void);
// Returns the known display UUID (retained) or nullptr.
OSString *XeneonCopyDisplayUUID(void);
// Sets the UUID; registers every pending service with it.
void XeneonSetDisplayUUID(OSString *uuid);
// Queues a service until the UUID is known. Returns false if the UUID was already known (caller applies it).
bool XeneonAddPending(IOService *service, XeneonApplyUUID apply);
void XeneonRemovePending(IOService *service);
// Touch scale in per-mille (0 = not set by the app; use the personality's value).
void XeneonSetScale(uint32_t x, uint32_t y);
void XeneonGetScale(uint32_t *x, uint32_t *y);

// Registers a touch service with the display UUID now if known (app-supplied first, then the personality's
// fallback), else queues it until the app supplies one. apply sets displayUUID and calls RegisterService().
void XeneonRegisterWhenKnown(IOService *service, OSString *fallbackUUID, XeneonApplyUUID apply);

// Creates the per-device config service (XeneonConfig) as a child of a touch service, from the personality's
// XeneonConfigNubProperties. It goes away with the device, so an old driver never lingers after an upgrade.
void XeneonCreateConfigNub(IOService *touchService);
