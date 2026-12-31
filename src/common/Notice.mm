#import "common/Notice.h"
#import <AppKit/AppKit.h>
#include <os/log.h>

void BG3MFXFail(NSString *message, NSString *title, NSString *text) {
    static os_log_t log = os_log_create("com.bg3mfx", "failure");
    os_log_error(log, "%{public}@", message);
    if (!title) return;
    dispatch_async(dispatch_get_main_queue(),^{
        [NSApplication sharedApplication];
        NSAlert *alert=[NSAlert new]; alert.messageText=title; alert.informativeText=text;
        [alert addButtonWithTitle:@"OK"]; [alert runModal];
    });
}
