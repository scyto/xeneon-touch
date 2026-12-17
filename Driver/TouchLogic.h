// Report parsing and coordinate scaling for both touch services. Plain C++ with no DriverKit types, so the
// tests in tests/ build it on any host.
#pragma once
#include <stdint.h>
#include <string.h>
#include "XeneonProtocol.h"

namespace xt {

// One touch as the driver dispatches it (x, y are IOFixed: 0..1 is 0..65536).
struct Touch {
    uint32_t identifier;
    int32_t x, y;
    bool down, touchChanged, positionChanged;
};

// Raw controller coordinate (0..max) to IOFixed 0..1, multiplied by a per-mille scale. WindowServer maps 0..1
// onto the display's native mode, so when that isn't 2560x720 the app sends a correcting scale.
inline int32_t scale(uint32_t raw, uint32_t max, uint32_t permille)
{
    if (raw > max) raw = max;
    return (int32_t)(((uint64_t)raw << 16) * permille / 1000 / max);
}

// Multi-touch (report 0x0D)

struct Contact { bool down; int32_t x, y; uint32_t ident; };
struct MultiTouchState { Contact contacts[XT_CONTACT_IDS]; uint32_t nextIdent; };

// WindowServer indexes touch paths by identifier and rejects identifiers above XT_MAX_TOUCH_IDENTIFIER. Hand
// them out round-robin, skipping any still in use, so a quick lift and retouch gets a new identifier without
// ever passing the limit.
inline uint32_t newIdentifier(MultiTouchState &s)
{
    for (uint32_t tries = 0; tries < XT_MAX_TOUCH_IDENTIFIER; tries++) {
        s.nextIdent = s.nextIdent % XT_MAX_TOUCH_IDENTIFIER + 1;
        bool used = false;
        for (uint32_t i = 0; i < XT_CONTACT_IDS; i++)
            if (s.contacts[i].down && s.contacts[i].ident == s.nextIdent) used = true;
        if (!used) return s.nextIdent;
    }
    return s.nextIdent;
}

// Parses one 0x0D report into out (room for XT_CONTACT_IDS). Returns how many touches to dispatch (0 for an
// invalid report or one with nothing to say).
inline uint32_t parseMultiTouch(MultiTouchState &s, const uint8_t *r, uint32_t len, uint32_t sx, uint32_t sy,
                                Touch *out)
{
    if (len < XT_MULTITOUCH_REPORT_LEN || r[0] != XT_REPORT_MULTITOUCH) return 0;
    uint32_t count = r[XT_CONTACT_COUNT_OFFSET];
    if (count > XT_CONTACT_SLOTS) count = XT_CONTACT_SLOTS;
    uint32_t n = 0;
    bool seen[XT_CONTACT_IDS] = {};
    for (uint32_t i = 0; i < count; i++) {
        const uint8_t *c = r + 1 + i * XT_CONTACT_SIZE;
        bool down = c[0] & 1;
        uint32_t id = c[0] >> 4;
        if (seen[id]) continue;                       // duplicate slot for the same finger
        seen[id] = true;
        Contact &st = s.contacts[id];
        if (!down && !st.down) continue;              // repeated lift for a finger already up
        if (down && !st.down) st.ident = newIdentifier(s);
        int32_t x = down ? scale(c[1] | (c[2] << 8), XT_MAX_X, sx) : st.x;
        int32_t y = down ? scale(c[3] | (c[4] << 8), XT_MAX_Y, sy) : st.y;
        out[n++] = {st.ident, x, y, down, down != st.down, x != st.x || y != st.y};
        st.down = down; st.x = x; st.y = y;
    }
    // A finger that was down but is missing from this report lifted without a lift entry: lift it, or macOS
    // keeps a stuck touch.
    for (uint32_t id = 0; id < XT_CONTACT_IDS && n < XT_CONTACT_IDS; id++) {
        Contact &st = s.contacts[id];
        if (!st.down || seen[id]) continue;
        out[n++] = {st.ident, st.x, st.y, false, true, false};
        st.down = false;
    }
    return n;
}

// Single touch (mouse-mode report 7, direct cable): [0]=7 [1]=buttons (bit0 finger) [2..3]=X [4..5]=Y

struct SingleTouchState { bool down; int32_t x, y; };

// Returns true and fills out when there is a change to dispatch.
inline bool parseSingleTouch(SingleTouchState &s, const uint8_t *r, uint32_t len, uint32_t sx, uint32_t sy, Touch &out)
{
    if (len < 6 || r[0] != XT_REPORT_MOUSE) return false;
    bool down = r[1] & 1;
    // On lift the controller may report 0,0: keep the last position.
    int32_t x = down ? scale(r[2] | (r[3] << 8), XT_MAX_X, sx) : s.x;
    int32_t y = down ? scale(r[4] | (r[5] << 8), XT_MAX_Y, sy) : s.y;
    out = {1, x, y, down, down != s.down, x != s.x || y != s.y};
    if (!out.touchChanged && !out.positionChanged) return false;
    s.down = down; s.x = x; s.y = y;
    return true;
}

} // namespace xt
