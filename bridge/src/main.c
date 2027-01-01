// Xeneon Touch Bridge: RP2350 firmware that sits between the Xeneon Edge touch controller (27C0:0859)
// and a Mac. Core 1 runs a TinyUSB host on the PIO-USB USB-A port and enumerates the controller without
// reading string descriptors, which makes it send 10-finger reports (0x0D). Core 0 runs a TinyUSB device on
// the native USB-C port that presents the same digitizer descriptor to the Mac and forwards each report.
// A CDC serial port on the device side carries a log. A second HID interface passes known picture and position requests
// to the Xeneon Edge's Corsair device, and its replies back.

#include <stdarg.h>
#include <stdio.h>
#include <string.h>

#include "hardware/clocks.h"
#include "hardware/watchdog.h"
#include "pico/bootrom.h"
#include "pico/multicore.h"
#include "pico/stdlib.h"
#include "pico/util/queue.h"
#include "pio_usb.h"
#include "tusb.h"
#include "xeneon_desc.h"
#include "bridge_version.h"
#include "report_logic.h"
#include "control_logic.h"
#include "pio_usb_ll.h"
#include "XeneonProtocol.h"

#ifndef BRIDGE_HOST_DP_PIN
#define BRIDGE_HOST_DP_PIN 12 // Waveshare RP2350-USB-A: USB-A D+ = GPIO12, D- = GPIO13
#endif

#define CONTROLLER_MOUSE_DESC_LEN 80   // the controller's mouse-mode interface

typedef struct {
    uint8_t len;
    uint8_t data[63];
} report_msg_t;

typedef struct {
    char text[160];
} log_msg_t;

typedef struct {
    uint8_t data[XT_CTL_REPORT_LEN];
} control_msg_t;

static queue_t report_q, log_q;
static queue_t control_out_q, control_in_q;   // to and from the Corsair device

// Queues a line for the CDC log (written out by core 0).
static int vblog(const char *fmt, va_list ap)
{
    log_msg_t m;
    int n = vsnprintf(m.text, sizeof m.text, fmt, ap);
    queue_try_add(&log_q, &m);
    return n;
}

static void blog(const char *fmt, ...)
{
    va_list ap;
    va_start(ap, fmt);
    vblog(fmt, ap);
    va_end(ap);
}

// TinyUSB debug output goes to the CDC log (host side only; device logging is suppressed).
int bridge_printf(const char *fmt, ...)
{
    va_list ap;
    va_start(ap, fmt);
    int n = vblog(fmt, ap);
    va_end(ap);
    return n;
}

// Firmware update without the BOOT button. Any program on the Mac can write to the serial port, so the BOOT command
// only arms the update: it reboots into the UF2 bootloader once someone holds XT_UPDATE_FINGERS fingers still on the
// Xeneon Edge for BOOT_HOLD_MS within BOOT_ARM_MS. The bridge counts fingers from the controller's own reports, which
// nothing on the Mac can produce, so a person must be there. While armed, touch is not forwarded: the screen goes
// dead, so an unexpected arm is obvious. (A program could still show its own "hold four fingers" prompt; the docs say
// a real update only starts from Xeneon Touch's Settings.)
#define BOOT_HOLD_MS 3000
#define BOOT_ARM_MS 15000
#define BOOT_STILL_TOLERANCE 600   // raw units (of 16383 / 9599): about 90 px across, 45 px down
// Cores: core 0 (serial commands) only raises arm_request; core 1 owns all hold state and the deadline, and raises
// boot_confirmed, which core 0 acts on. Each flag is a single byte written by one core, so no torn reads.
static volatile bool arm_request;               // core 0 sets, core 1 clears
static volatile bool boot_confirmed;            // core 1 sets, core 0 acts
static bool boot_no_drive;                      // core 0 only: UPDATE enters the bootloader without the USB drive
static uint32_t boot_deadline_ms;               // core 1 only; 0 = not armed
static absolute_time_t boot_hold_start;         // core 1 only
static bool boot_holding;                       // core 1 only
static uint8_t boot_hold_report[64];            // core 1 only
static int boot_hold_logs;                      // core 1 only: a few log lines per arm, to see why a hold didn't count

static bool boot_armed(void)
{
    return boot_deadline_ms && to_ms_since_boot(get_absolute_time()) <= boot_deadline_ms;
}

// Core 1: takes an arm request, and disarms when the window passes.
static void update_boot_arming(void)
{
    if (arm_request) {
        arm_request = false;
        boot_holding = false;   // a hold left over from an earlier window must not count
        boot_hold_logs = 0;
        boot_deadline_ms = to_ms_since_boot(get_absolute_time()) + BOOT_ARM_MS;
        blog("update armed (touch paused): hold %d fingers still on the Xeneon Edge for %d s within %d s\r\n",
             XT_UPDATE_FINGERS, BOOT_HOLD_MS / 1000, BOOT_ARM_MS / 1000);
    }
    if (boot_deadline_ms && !boot_armed()) {
        boot_deadline_ms = 0;
        boot_holding = false;
        blog("update not confirmed in time: disarmed, touch resumed\r\n");
    }
}

static void check_boot_confirmation(const uint8_t *r, uint8_t len)
{
    if (!boot_armed()) { boot_holding = false; return; }
    if (report_tip_count(r, len) < XT_UPDATE_FINGERS) { boot_holding = false; return; }
    if (boot_holding && !report_fingers_still(boot_hold_report, r, len, BOOT_STILL_TOLERANCE)) {
        boot_holding = false;
        if (boot_hold_logs++ < 6) blog("update hold restarted: fingers moved\r\n");
    }
    if (!boot_holding) {
        if (boot_hold_logs++ < 6) blog("update hold started: %d fingers\r\n", report_tip_count(r, len));
        boot_holding = true;
        boot_hold_start = get_absolute_time();
        memcpy(boot_hold_report, r, len > sizeof boot_hold_report ? sizeof boot_hold_report : len);
        return;
    }
    if (absolute_time_diff_us(boot_hold_start, get_absolute_time()) >= BOOT_HOLD_MS * 1000) boot_confirmed = true;
}

//--------------------------------------------------------------------+
// Host side (core 1)
//--------------------------------------------------------------------+

static uint8_t mode_buf[3] = {XT_FEATURE_INPUT_MODE, 0x02, 0x00};
static int mode_sets;
static uint8_t dig_addr, dig_idx = 0xff;
static uint8_t mouse_addr, mouse_idx = 0xff;
static uint8_t control_addr, control_idx = 0xff;   // the Corsair device
// Requests from the computer, sent to the device, acknowledged by it; reports from the device, passed to the computer.
static volatile uint32_t count_control_asked, count_control_out, count_control_acked, count_control_in, count_control_back;
static int control_step = -1;   // find_answer()'s next step, or -1 when it has ended
static uint32_t control_in_before;
static absolute_time_t control_step_at;
static bool control_by_set_report;
static volatile bool reswitch_requested;
static absolute_time_t last_reswitch;
static volatile uint32_t count_mouse, count_reswitch;
static bool mode_set_retry;   // a SET could not be queued (the control pipe was busy): retry from the loop

// Queues SET feature 0x21 = 21 02 00. TinyUSB allows one control transfer per device at a time, so this can fail
// while another is in flight; the core 1 loop then retries.
static void queue_mode_set(void)
{
    if (dig_idx == 0xff) { mode_set_retry = false; return; }
    mode_set_retry = !tuh_hid_set_report(dig_addr, dig_idx, XT_FEATURE_INPUT_MODE, HID_REPORT_TYPE_FEATURE, mode_buf, sizeof mode_buf);
}

// Re-sends the multi-touch switch (twice, 7 ms apart) after the controller fell back to mouse mode. It skips the
// initial GET 0x0A: the contact maximum is already known, and the SETs alone switch it back.
static void send_mode_switch(void)
{
    if (dig_idx == 0xff) return;
    mode_sets = 0;
    queue_mode_set();
    last_reswitch = get_absolute_time();
    count_reswitch++;
}

static bool send_to_screen(const uint8_t *request);
static void find_answer(void);

// Sends the next picture or position request. Without the Corsair device they are dropped, so none arrives late.
static void send_control_request(void)
{
    control_msg_t m;
    if (control_idx != 0xff && control_step >= 0) { find_answer(); return; }
    if (control_idx != 0xff && !control_by_set_report && !tuh_hid_send_ready(control_addr, control_idx)) return;
    if (!queue_try_remove(&control_out_q, &m) || control_idx == 0xff) return;
    if (!send_to_screen(m.data)) blog("screen control request 0x%02x not sent\r\n", m.data[1]);
}

static bool send_to_screen(const uint8_t *request)
{
    static uint8_t buffer[XT_CTL_REPORT_LEN];   // a control transfer reads it after this returns
    memcpy(buffer, request, sizeof buffer);
    bool sent = control_by_set_report
        ? tuh_hid_set_report(control_addr, control_idx, buffer[0], HID_REPORT_TYPE_OUTPUT, buffer, sizeof buffer)
        : tuh_hid_send_report(control_addr, control_idx, 0, buffer, sizeof buffer);   // 0: the data has the report ID
    if (sent) count_control_out++;
    return sent;
}

// Starts both of the Corsair device's endpoints again from DATA0.
static void restart_control_endpoints(void)
{
    static const uint8_t endpoints[] = {0x01, 0x82};
    for (size_t i = 0; i < sizeof endpoints; i++) {
        tusb_control_request_t clear = {.bmRequestType = 0x02, .bRequest = TUSB_REQ_CLEAR_FEATURE,
                                        .wValue = TUSB_REQ_FEATURE_EDPT_HALT, .wIndex = endpoints[i], .wLength = 0};
        tuh_xfer_t x = {.daddr = control_addr, .ep_addr = 0, .setup = &clear};
        bool ok = tuh_control_xfer(&x) && x.result == XFER_RESULT_SUCCESS;
        for (int n = 0; ok && n < PIO_USB_EP_POOL_CNT; n++) {
            endpoint_t *ep = PIO_USB_ENDPOINT(n);
            if (ep->size && ep->dev_addr == control_addr && ep->ep_num == endpoints[i]) ep->data_id = 0;
        }
        blog("screen controls: endpoint 0x%02x restarted: %s\r\n", endpoints[i], ok ? "ok" : "failed");
    }
}

// The Corsair device can acknowledge requests without ever answering. After it appears, ask for the position, and while
// no answer comes, add what Windows and iCUE do before their first request, one step at a time. The log says which step
// worked. Requests from the computer wait until this ends.
static void find_answer(void)
{
    static const char *const steps[] = {"as is", "version first", "strings read", "endpoints restarted", "by SET_REPORT"};
    if (count_control_in != control_in_before) {
        blog("screen controls answer: %s\r\n", steps[control_step - 1]);
        control_step = -1;
        return;
    }
    if (!time_reached(control_step_at)) return;
    if (control_step > 0)
        blog("screen controls: no answer, %s (0x82: %lu NAKs, %lu wrong toggles)\r\n", steps[control_step - 1],
             (unsigned long)pio_usb_in_naks, (unsigned long)pio_usb_in_mismatches);
    if (control_step == (int)(sizeof steps / sizeof *steps)) { control_by_set_report = false; control_step = -1; return; }

    uint8_t version[XT_CTL_REPORT_LEN] = {XT_CTL_REPORT_ID, XT_CTL_VERSION}, position[XT_CTL_REPORT_LEN] = {XT_CTL_REPORT_ID, XT_CTL_POSITION};
    switch (control_step) {
    case 2: {
        // Whole strings, never length first. 5 isn't in any descriptor: iCUE reads it just before its first request.
        static const uint8_t strings[] = {0, 2, 1, 3, 5};
        static uint8_t text[255];
        for (size_t i = 0; i < sizeof strings && control_idx != 0xff; i++) {
            uint8_t result = tuh_descriptor_get_string_sync(control_addr, strings[i], strings[i] ? 0x0409 : 0, text, sizeof text);
            blog("screen controls: string %u result %u\r\n", strings[i], result);
        }
        break;
    }
    case 3: restart_control_endpoints(); break;
    case 4: control_by_set_report = true; break;
    }
    if (control_idx == 0xff) return;   // it went while the bridge waited for it
    bool sent = send_to_screen(control_step == 1 ? version : position);
    if (!sent) blog("screen controls: request not sent at step %d\r\n", control_step);
    control_step++;
    control_step_at = make_timeout_time_ms(2000);   // it took up to 1 s for iCUE
}

static uint8_t contact_max = 15;
static uint8_t feat_buf[8];

static absolute_time_t second_set_at;
static bool second_set_pending;
static volatile uint32_t count_0d, count_other, count_forwarded, count_dropped, count_ghost;
static report_msg_t last_report;
static bool last_had_tip;
static absolute_time_t last_report_at;

static void core1_main(void)
{
    sleep_ms(10);
    pio_usb_configuration_t cfg = PIO_USB_DEFAULT_CONFIG;
    cfg.pin_dp = BRIDGE_HOST_DP_PIN;
#if defined(BRIDGE_HOST_DMDP) && BRIDGE_HOST_DMDP
    cfg.pinout = PIO_USB_PINOUT_DMDP; // D- = D+ - 1
#endif
    tuh_configure(BOARD_TUH_RHPORT, TUH_CFGID_RPI_PIO_USB_CONFIGURATION, &cfg);
    tuh_init(BOARD_TUH_RHPORT);
    blog("Xeneon Touch Bridge %s, host stack up on PIO-USB, D+ GPIO%d\r\n", BRIDGE_VERSION, BRIDGE_HOST_DP_PIN);

    while (true) {
        tuh_task();
        // Ghost-touch guard: the controller reports every ~8 ms while touched. If reports stop with fingers
        // still down (lost lift report), send a lift so macOS doesn't keep phantom touches.
        if (last_had_tip && absolute_time_diff_us(last_report_at, get_absolute_time()) > 150000) {
            report_msg_t up = last_report;
            report_clear_tips(up.data, up.len);
            queue_try_add(&report_q, &up);
            last_had_tip = false;
            count_ghost++;
        }
        if (reswitch_requested) { reswitch_requested = false; send_mode_switch(); }
        update_boot_arming();
        if (second_set_pending && time_reached(second_set_at)) {
            second_set_pending = false;
            queue_mode_set();
        }
        if (mode_set_retry) queue_mode_set();
        send_control_request();
    }
}

void tuh_enum_descriptor_device_cb(uint8_t daddr, const tusb_desc_device_t *d)
{
    blog("enum: device descriptor from addr %u: %04x:%04x\r\n", daddr, d->idVendor, d->idProduct);
}

void tuh_mount_cb(uint8_t daddr)
{
    uint16_t vid = 0, pid = 0;
    tuh_vid_pid_get(daddr, &vid, &pid);
    blog("device %u mounted %04x:%04x\r\n", daddr, vid, pid);
}

void tuh_umount_cb(uint8_t daddr)
{
    blog("device %u unmounted\r\n", daddr);
    if (daddr == dig_addr) { dig_idx = 0xff; mode_set_retry = false; }
    if (daddr == mouse_addr) mouse_idx = 0xff;
    if (daddr == control_addr) control_idx = 0xff;
}

void tuh_hid_mount_cb(uint8_t daddr, uint8_t idx, const uint8_t *desc, uint16_t len)
{
    tuh_itf_info_t info;
    uint8_t itf = tuh_hid_itf_get_info(daddr, idx, &info) ? info.desc.bInterfaceNumber : 0xff;
    blog("hid idx %u itf %u report desc %u bytes\r\n", idx, itf, len);

    uint16_t vid = 0, pid = 0;
    tuh_vid_pid_get(daddr, &vid, &pid);
    bool controller = vid == XT_CONTROLLER_VID && pid == XT_CONTROLLER_PID;
    // The Mac is given a copy of the digitizer descriptor, so only forward from an interface that matches it.
    bool is_digitizer = controller && len == XENEON_DIGITIZER_DESC_LEN && memcmp(desc, xeneon_digitizer_desc, len) == 0;
    if (controller && len == XENEON_DIGITIZER_DESC_LEN && !is_digitizer)
        blog("digitizer descriptor DIFFERS from the one the Mac was given: not forwarding\r\n");
    if (is_digitizer) {
        blog("digitizer found\r\n");
        dig_addr = daddr;
        dig_idx = idx;
        mode_sets = 0;
        // Windows' sequence: GET feature 0x0A (contact count max), SET feature 0x21 = 21 02 00 twice, 7 ms apart.
        if (!tuh_hid_get_report(daddr, idx, XT_FEATURE_CONTACT_MAX, HID_REPORT_TYPE_FEATURE, feat_buf, 2)) {
            blog("get 0x0A failed to queue, switching without it\r\n");
            queue_mode_set();
        }
    }
    // The Corsair device behind the same hub. Its position report comes unasked when the Xeneon Edge is turned, but not
    // when it starts, so ask for it: the computer can't tell that it has restarted.
    bool is_control = vid == XT_CORSAIR_VID && pid == XT_CORSAIR_PID && control_idx == 0xff;
    if (is_control) {
        blog("screen controls found\r\n");
        control_addr = daddr;
        control_idx = idx;
        control_step = 0;
        control_step_at = make_timeout_time_ms(500);
        control_in_before = count_control_in;
        control_by_set_report = false;
        pio_usb_watch_addr = daddr;
    }
    // Poll the digitizer, the Corsair device, and the controller's mouse interface (80-byte descriptor) to notice if
    // the controller falls back to mouse mode. Skip the vendor interface: it would only add traffic on the PIO bus.
    bool is_mouse = controller && len == CONTROLLER_MOUSE_DESC_LEN;
    if (is_mouse) { mouse_addr = daddr; mouse_idx = idx; }
    if ((is_digitizer || is_mouse || is_control) && !tuh_hid_receive_report(daddr, idx))
        blog("receive idx %u failed\r\n", idx);
}

void tuh_hid_umount_cb(uint8_t daddr, uint8_t idx)
{
    blog("hid idx %u unmounted\r\n", idx);
    if (daddr == dig_addr && idx == dig_idx) dig_idx = 0xff;
    if (daddr == mouse_addr && idx == mouse_idx) mouse_idx = 0xff;
    if (daddr == control_addr && idx == control_idx) control_idx = 0xff;
}

void tuh_hid_get_report_complete_cb(uint8_t daddr, uint8_t idx, uint8_t report_id, uint8_t report_type, uint16_t len)
{
    (void)daddr; (void)idx; (void)report_type;
    blog("get feature 0x%02x: len %u data %02x %02x\r\n", report_id, len, feat_buf[0], feat_buf[1]);
    if (report_id == XT_FEATURE_CONTACT_MAX) {
        if (len >= 2 && feat_buf[0] == XT_FEATURE_CONTACT_MAX) contact_max = feat_buf[1];
        queue_mode_set();
    }
}

void tuh_hid_set_report_complete_cb(uint8_t daddr, uint8_t idx, uint8_t report_id, uint8_t report_type, uint16_t len)
{
    (void)daddr; (void)idx; (void)report_type;
    blog("set feature 0x%02x: len %u\r\n", report_id, len);
    if (report_id == XT_FEATURE_INPUT_MODE && ++mode_sets == 1) {
        second_set_at = make_timeout_time_ms(7);
        second_set_pending = true;
    }
}

void tuh_hid_report_received_cb(uint8_t daddr, uint8_t idx, const uint8_t *report, uint16_t len)
{
    if (daddr == control_addr && idx == control_idx) {
        control_msg_t m = {{0}};
        if (count_control_in++ < 5) blog("screen control reply 0x%02x, %u bytes\r\n", len > 1 ? report[1] : 0, len);
        if (len > XT_CTL_DATA && len <= sizeof m.data && report[0] == XT_CTL_REPORT_ID) {
            memcpy(m.data, report, len);
            queue_try_add(&control_in_q, &m);
        }
    } else if (len > 0 && report[0] == XT_REPORT_MULTITOUCH && idx == dig_idx) {
        if (count_0d++ < 3) blog("first 0x0D reports arriving (%u bytes, %u contacts)\r\n", len, report[len - 1]);
        report_msg_t m = {.len = (uint8_t)(len > sizeof m.data ? sizeof m.data : len)};
        memcpy(m.data, report, m.len);
        if (boot_armed()) {
            // Update armed: count the fingers here, but don't pass touch to the Mac.
            check_boot_confirmation(m.data, m.len);
            tuh_hid_receive_report(daddr, idx);
            return;
        }
        if (!queue_try_add(&report_q, &m)) count_dropped++;
        last_report = m;
        last_had_tip = report_any_tip(m.data, m.len);
        last_report_at = get_absolute_time();
    } else if (idx == mouse_idx && daddr == mouse_addr) {
        // Mouse-mode report: the controller has dropped out of multi-touch (e.g. the monitor reset it).
        if (count_mouse++ < 3) blog("mouse-mode report seen\r\n");
        if (absolute_time_diff_us(last_reswitch, get_absolute_time()) > 500000) {
            blog("controller in mouse mode, re-sending multi-touch switch\r\n");
            reswitch_requested = true;
        }
    } else {
        if (count_other++ < 3) blog("other report: idx %u id 0x%02x len %u\r\n", idx, len ? report[0] : 0, len);
    }
    tuh_hid_receive_report(daddr, idx);
}

static volatile uint32_t count_failed;

// Also called when sending failed, then with nothing sent.
void tuh_hid_report_sent_cb(uint8_t daddr, uint8_t idx, const uint8_t *report, uint16_t len)
{
    if (daddr != control_addr || idx != control_idx) return;
    if (len) count_control_acked++;
    else blog("screen control request 0x%02x failed\r\n", report[1]);
}


void tuh_hid_report_failed_cb(uint8_t daddr, uint8_t idx, xfer_result_t result)
{
    if (count_failed++ < 10) blog("report failed idx %u result %d, re-arming\r\n", idx, result);
    // Keep polling: without this a single transient error stops all touch input.
    if (result != XFER_RESULT_ABORTED) tuh_hid_receive_report(daddr, idx);
}

//--------------------------------------------------------------------+
// Device side (core 0)
//--------------------------------------------------------------------+

uint16_t tud_hid_get_report_cb(uint8_t instance, uint8_t report_id, hid_report_type_t report_type, uint8_t *buffer,
                               uint16_t reqlen)
{
    if (instance != 0) return 0;
    if (report_type == HID_REPORT_TYPE_FEATURE && report_id == XT_FEATURE_CONTACT_MAX && reqlen >= 1) {
        buffer[0] = contact_max;
        return 1;
    }
    if (report_type == HID_REPORT_TYPE_FEATURE && report_id == XT_FEATURE_INPUT_MODE && reqlen >= 2) {
        buffer[0] = 0x02;
        buffer[1] = 0x00;
        return 2;
    }
    return 0;
}

void tud_hid_set_report_cb(uint8_t instance, uint8_t report_id, hid_report_type_t report_type, const uint8_t *buffer,
                           uint16_t bufsize)
{
    if (instance == 1) {
        // Over the OUT endpoint the report ID is in the data. In a control request TinyUSB has taken it out.
        control_msg_t in = {{report_id}}, out;
        uint16_t at = report_id ? 1 : 0;
        if (report_type != HID_REPORT_TYPE_OUTPUT || bufsize + at > sizeof in.data) return;
        memcpy(in.data + at, buffer, bufsize);
        if (control_request(in.data, (uint16_t)(bufsize + at), out.data)) { count_control_asked++; queue_try_add(&control_out_q, &out); }
        else blog("screen control request 0x%02x refused\r\n", in.data[1]);
        return;
    }
    blog("mac set report type %u id 0x%02x len %u (ignored)\r\n", report_type, report_id, bufsize);
}

// Serial commands, one per line. Whole lines only, so stray bytes from something probing the port don't match.
//   BOOT    arms a firmware update (see check_boot_confirmation); the bootloader shows the RP2350 drive.
//   UPDATE  the same, but the bootloader shows only its PICOBOOT interface, for the app to install over: no drive.
//   MODE    resends the multi-touch switch.
static void run_command(const char *line)
{
    if (strcmp(line, "BOOT") == 0 || strcmp(line, "UPDATE") == 0) {
        boot_no_drive = strcmp(line, "UPDATE") == 0;
        boot_confirmed = false;
        arm_request = true;   // core 1 arms, resets its hold state and logs
    } else if (strcmp(line, "MODE") == 0) {
        reswitch_requested = true;   // handled on core 1
    }
}

void tud_cdc_rx_cb(uint8_t itf)
{
    (void)itf;
    static char line[16];
    static uint8_t used;
    static bool overflow;
    char c[16];
    uint32_t n = tud_cdc_read(c, sizeof c);
    for (uint32_t i = 0; i < n; i++) {
        if (c[i] == '\r' || c[i] == '\n') {
            line[used] = 0;
            if (used && !overflow) run_command(line);
            used = 0; overflow = false;
        } else if (used < sizeof line - 1) {
            line[used++] = c[i];
        } else {
            overflow = true;
        }
    }
}

int main(void)
{
    // PIO-USB needs a system clock that is a multiple of 12 MHz.
    set_sys_clock_khz(120000, true);

    queue_init(&report_q, sizeof(report_msg_t), 32);
    queue_init(&log_q, sizeof(log_msg_t), 160);
    queue_init(&control_out_q, sizeof(control_msg_t), 8);
    queue_init(&control_in_q, sizeof(control_msg_t), 8);

    multicore_reset_core1();
    multicore_launch_core1(core1_main);

    tud_init(BOARD_TUD_RHPORT);

    report_msg_t pending;
    bool have_pending = false;
    absolute_time_t next_status = make_timeout_time_ms(5000);

    while (true) {
        tud_task();

        if (boot_confirmed) {
            blog("update confirmed: rebooting into the UF2 bootloader\r\n");
            sleep_ms(50);
            reset_usb_boot(0, boot_no_drive ? 1 : 0);   // 1: disable the mass storage interface
        }

        if (!have_pending) have_pending = queue_try_remove(&report_q, &pending);
        if (have_pending && tud_mounted() && tud_hid_ready()) {
            // TinyUSB prepends the report ID itself.
            if (tud_hid_report(pending.data[0], pending.data + 1, (uint16_t)(pending.len - 1))) count_forwarded++;
            have_pending = false;
        } else if (have_pending && !tud_mounted()) {
            have_pending = false;
        }

        control_msg_t reply;
        if (tud_hid_n_ready(1) && queue_try_remove(&control_in_q, &reply))
            count_control_back += tud_hid_n_report(1, reply.data[0], reply.data + 1, sizeof reply.data - 1);

        log_msg_t m;
        bool wrote = false;
        while (tud_cdc_connected() && tud_cdc_write_available() >= sizeof m.text && queue_try_remove(&log_q, &m)) {
            tud_cdc_write_str(m.text);
            wrote = true;
        }

        if (time_reached(next_status)) {
            next_status = make_timeout_time_ms(5000);
            // Self-heal: if the host port gets stuck (seen after the touch controller was replugged while the bridge
            // was running), every transfer fails at once, in a tight loop. Restart the bridge; its USB-A port stays
            // powered, so the Xeneon Edge doesn't power-cycle.
            static uint32_t failed_before;
            uint32_t failed_now = count_failed;
            if (failed_now - failed_before > 10000) {
                blog("host port stuck (%lu failed transfers in 5 s): restarting the bridge\r\n",
                     (unsigned long)(failed_now - failed_before));
                sleep_ms(100);
                watchdog_reboot(0, 0, 10);
                while (true) tight_loop_contents();
            }
            failed_before = failed_now;
            if (!tud_cdc_connected()) continue;   // nobody reads it: keep the log's room for what happened
            blog("status %s: digitizer %s, lines GP%d/%d=%d%d, 0x0D %lu, other %lu, fwd %lu, drop %lu, failed %lu, ghost-lifts %lu, mouse %lu, re-switch %lu\r\n",
                 BRIDGE_VERSION, dig_idx != 0xff ? "up" : "down", BRIDGE_HOST_DP_PIN, BRIDGE_HOST_DP_PIN + 1,
                 gpio_get(BRIDGE_HOST_DP_PIN), gpio_get(BRIDGE_HOST_DP_PIN + 1), (unsigned long)count_0d, (unsigned long)count_other,
                 (unsigned long)count_forwarded, (unsigned long)count_dropped,
                 (unsigned long)count_failed, (unsigned long)count_ghost,
                 (unsigned long)count_mouse, (unsigned long)count_reswitch);
            blog("screen controls %s: asked %lu, sent %lu, acked %lu, replies %lu, returned %lu\r\n",
                 control_idx != 0xff ? "up" : "down", (unsigned long)count_control_asked, (unsigned long)count_control_out,
                 (unsigned long)count_control_acked, (unsigned long)count_control_in, (unsigned long)count_control_back);
        }
        if (wrote) tud_cdc_write_flush();
    }
}
