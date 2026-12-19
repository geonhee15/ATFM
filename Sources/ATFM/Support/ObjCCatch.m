#import <Foundation/Foundation.h>

// Swift cannot catch an Objective-C exception, and some of Apple's frameworks report an ordinary failure as one —
// AVFAudio does when a tap is asked for in a format the microphone does not deliver. Uncaught, that ends the app.
//
// Runs the block. 0 when it ran through, 1 when it raised an exception. (See ObjC.survives in ObjCCatch.swift.)
int32_t ATFMCatch(void (NS_NOESCAPE ^block)(void)) {
    @try {
        block();
        return 0;
    } @catch (NSException *exception) {
        NSLog(@"ATFM: caught %@: %@", exception.name, exception.reason);
        return 1;
    } @catch (id other) {
        NSLog(@"ATFM: caught an exception that is not an NSException");
        return 1;
    }
}
