// remotedisplay: macOS confirms the Mac's owner before `rdmcd --set-lan-password --forgot`
// replaces the permanent password without the current one (decision 0042). Touch ID, or the
// login password, in macOS's own dialog: rdmcd never sees what is typed. Same shape and flags
// as macos.mm: an extern "C" function named Mac…, -std=c++17, no ARC.

#import <Foundation/Foundation.h>
#import <LocalAuthentication/LocalAuthentication.h>

// 1 once the owner is confirmed; 0 when they cancel, fail, the Mac can't ask, or nobody answers
// within `timeout_secs` (the dialog is then taken down).
extern "C" int MacConfirmOwner(const char *reason, int timeout_secs) {
    @autoreleasepool {
        LAContext *context = [[LAContext alloc] init];
        NSError *error = nil;
        if (![context canEvaluatePolicy:LAPolicyDeviceOwnerAuthentication error:&error]) {
            [context release];
            return 0;
        }
        __block BOOL confirmed = NO;
        dispatch_semaphore_t done = dispatch_semaphore_create(0);
        [context evaluatePolicy:LAPolicyDeviceOwnerAuthentication
                localizedReason:[NSString stringWithUTF8String:reason]
                          reply:^(BOOL success, NSError *e) {
                              (void)e;
                              confirmed = success;
                              dispatch_semaphore_signal(done);
                          }];
        long timedOut = dispatch_semaphore_wait(
            done, dispatch_time(DISPATCH_TIME_NOW, (int64_t)timeout_secs * NSEC_PER_SEC));
        if (timedOut) {
            [context invalidate];
            dispatch_semaphore_wait(done, dispatch_time(DISPATCH_TIME_NOW, 5 * NSEC_PER_SEC));
            confirmed = NO;
        }
        BOOL result = confirmed;
        dispatch_release(done);
        [context release];
        return result ? 1 : 0;
    }
}
