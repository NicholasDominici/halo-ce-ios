/* Compatibility host services for upstream OpenCE imports on iOS/tvOS. */
#import <Foundation/Foundation.h>
#include "ios_host.h"
#include "guest_host.h"
#include <errno.h>
#include <string.h>

/* ---------- Android / MCC / Steam stubs (not used for Xbox Halo CE on iOS) */

int host_android_chip_family(void) { return 0; }

void host_gesture_insets(int *insets) {
    if (insets) memset(insets, 0, sizeof(int) * 4);
}

/* iOS uses its native UIKit touch + Duo DS-mode deck feeding SDL's virtual gamepad.
   Returning 0 from host_touch_devices keeps upstream's Android overlay inactive so
   inputs are never double-applied. */
void host_touch_read(int *state) {
    if (state) memset(state, 0, sizeof(int) * 7);
}
void host_touch_look_read(float *delta) {
    if (delta) memset(delta, 0, sizeof(float) * 4);
}
void host_touch_rumble(unsigned int low, unsigned int high) { (void)low; (void)high; }
void host_touch_scene(int scene) { (void)scene; }
void host_touch_bindings(const int *controls) { (void)controls; }
int host_touch_devices(void) { return 0; }

long long host_mcc_memory_reserve(unsigned int address, unsigned int size) {
    (void)address; (void)size;
    return -ENOSYS;
}
int host_mcc_memory_release(unsigned int address, unsigned int size) {
    (void)address; (void)size;
    return 0;
}

int host_mcc_hash_start(unsigned int request) { (void)request; return -1; }
int host_mcc_hash_wait(int id, int milliseconds, unsigned int result) { (void)id; (void)milliseconds; (void)result; return -1; }
void host_mcc_hash_cancel(int id) { (void)id; }

int host_sha256_start(unsigned int path) { (void)path; return -1; }
int host_sha256_poll(int id, unsigned int digest, unsigned int size) { (void)id; (void)digest; (void)size; return -1; }
void host_sha256_cancel(int id) { (void)id; }

void host_steam_open(unsigned int data_root) { (void)data_root; }
void host_steam_close(void) {}
int host_steam_poll(void) { return 0; }
int host_steam_count(void) { return 0; }
int host_steam_view(void) { return 0; }
int host_steam_first(void) { return 0; }
void host_steam_set_first(int first) { (void)first; }
int host_steam_chosen(void) { return -1; }
void host_steam_set_chosen(int chosen) { (void)chosen; }
void host_steam_row(int place, unsigned int name, int name_size, unsigned int state, int state_size) {
    (void)place;
    char *n = host_pointer(name); if (n && name_size > 0) n[0] = 0;
    char *s = host_pointer(state); if (s && state_size > 0) s[0] = 0;
}
void host_steam_details(int place, unsigned int title, int title_size, unsigned int text, int text_size,
                        unsigned int author, int author_size) {
    (void)place;
    char *t = host_pointer(title); if (t && title_size > 0) t[0] = 0;
    char *x = host_pointer(text); if (x && text_size > 0) x[0] = 0;
    char *a = host_pointer(author); if (a && author_size > 0) a[0] = 0;
}
void host_steam_choose(int place) { (void)place; }
int host_steam_back(void) { return 0; }
int host_steam_picture(unsigned int key, unsigned int pixels) { (void)key; (void)pixels; return 0; }
int host_steam_text_wanted(unsigned int initial, int initial_size, unsigned int secret) {
    (void)initial; (void)initial_size; (void)secret; return 0;
}
void host_steam_text_caption(int kind, unsigned int text, int text_size) {
    (void)kind; char *t = host_pointer(text); if (t && text_size > 0) t[0] = 0;
}
void host_steam_text_typed(int kind, unsigned int text, int saved) { (void)kind; (void)text; (void)saved; }
int host_steam_shared_fetch(unsigned int data_root) { (void)data_root; return 0; }
int host_steam_shared_state(void) { return 0; }
int host_steam_install_start(unsigned int data_root, unsigned int id_low, unsigned int id_high) {
    (void)data_root; (void)id_low; (void)id_high; return 0;
}
int host_steam_install_status(void) { return 0; }
void host_steam_install_progress(unsigned int progress) { (void)progress; }
int host_steam_take_rescan(void) { return 0; }
int host_steam_author(unsigned int item_id, unsigned int name, int name_size) {
    (void)item_id; char *n = host_pointer(name); if (n && name_size > 0) n[0] = 0; return 0;
}

/* ---------- HTTPS GET for online server browser master list (NSURLSession) */

int host_https_get(const char *url, int *status, char *headers, int headers_size,
                   char *body, int body_capacity, int *body_size, char *error, int error_size) {
    @autoreleasepool {
        if (status) *status = 0;
        if (headers && headers_size > 0) headers[0] = 0;
        if (body_size) *body_size = 0;
        if (error && error_size > 0) error[0] = 0;
        if (!url || !*url) {
            if (error && error_size > 0) snprintf(error, (size_t)error_size, "empty url");
            return 0;
        }
        NSURL *nsurl = [NSURL URLWithString:@(url)];
        if (!nsurl) {
            if (error && error_size > 0) snprintf(error, (size_t)error_size, "invalid url");
            return 0;
        }
        NSMutableURLRequest *req = [NSMutableURLRequest requestWithURL:nsurl];
        req.timeoutInterval = 10.0;
        __block NSData *respData = nil;
        __block NSHTTPURLResponse *httpResp = nil;
        __block NSError *reqErr = nil;
        dispatch_semaphore_t sem = dispatch_semaphore_create(0);
        NSURLSessionDataTask *task = [NSURLSession.sharedSession dataTaskWithRequest:req
            completionHandler:^(NSData *data, NSURLResponse *response, NSError *err) {
                respData = data;
                if ([response isKindOfClass:NSHTTPURLResponse.class]) httpResp = (NSHTTPURLResponse *)response;
                reqErr = err;
                dispatch_semaphore_signal(sem);
            }];
        [task resume];
        if (dispatch_semaphore_wait(sem, dispatch_time(DISPATCH_TIME_NOW, 12 * NSEC_PER_SEC)) != 0) {
            [task cancel];
            if (error && error_size > 0) snprintf(error, (size_t)error_size, "timeout");
            return 0;
        }
        if (reqErr || !httpResp) {
            if (error && error_size > 0) snprintf(error, (size_t)error_size, "%s", reqErr ? reqErr.localizedDescription.UTF8String : "no response");
            return 0;
        }
        if (status) *status = (int)httpResp.statusCode;
        if (headers && headers_size > 0) {
            NSMutableString *hdr = [NSMutableString string];
            [httpResp.allHeaderFields enumerateKeysAndObjectsUsingBlock:^(id k, id v, BOOL *stop) {
                (void)stop;
                [hdr appendFormat:@"%@: %@\n", k, v];
            }];
            snprintf(headers, (size_t)headers_size, "%s", hdr.UTF8String);
        }
        if (respData && body && body_capacity > 0) {
            int n = (int)MIN((NSUInteger)body_capacity, respData.length);
            memcpy(body, respData.bytes, (size_t)n);
            if (body_size) *body_size = n;
        }
        return 1;
    }
}
