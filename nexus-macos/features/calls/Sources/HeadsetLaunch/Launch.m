#import <AppKit/AppKit.h>

extern void NexusStartPhoneHeadset(void);

// SwiftUI can launch at login without displaying any of the Calls views.
__attribute__((constructor))
static void observeLaunch(void) {
    @autoreleasepool {
        [NSNotificationCenter.defaultCenter addObserverForName:NSApplicationDidFinishLaunchingNotification
            object:nil queue:NSOperationQueue.mainQueue usingBlock:^(NSNotification *note) {
                NexusStartPhoneHeadset();
            }];
    }
}
