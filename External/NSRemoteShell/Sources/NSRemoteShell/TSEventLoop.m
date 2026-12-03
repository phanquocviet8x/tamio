//
//  NSRemoteEvent.m
//  
//
//  Created by Lakr Aream on 2022/2/5.
//

// TS: Thread Safe

#import "TSEventLoop.h"
#import "Constructor.h"

@interface TSEventLoop ()

@property (nonatomic, nullable, strong) NSThread *associatedThread;
@property (nonatomic, nullable, strong) NSRunLoop *associatedRunLoop;
@property (nonatomic, nullable, strong) NSTimer *associatedTimer;
@property (nonatomic, nullable, strong) NSPort *associatedPort;
@property (nonatomic, nullable, weak) NSRemoteShell *parent;
@property (nonatomic, assign) BOOL loopDestroyed;
@property (nonatomic, assign) CFRunLoopRef associatedCFRunLoop;

@end

@implementation TSEventLoop

- (instancetype)initWithParent:(__weak NSRemoteShell*)parent {
    if (self = [super init]) {
        _parent = parent;
        _loopDestroyed = NO;
        _associatedCFRunLoop = NULL;
        nsremoteshell_activity_begin();
        _associatedThread = [[NSThread alloc] initWithTarget:self
                                                    selector:@selector(associatedThreadHandler)
                                                      object:NULL];
        NSString *threadName = [[NSString alloc] initWithFormat:@"sb.moe.tamio.shell.%p", parent];
        [_associatedThread setName:threadName];
        NSRLog(@"opening thread %@", threadName);
        [_associatedThread start];
    }
    return self;
}

- (void)dealloc {
    NSRLog(@"TSEventLoop object at %p deallocating", self);
    [self destroyLoop];
    @synchronized (self) {
        if (_associatedCFRunLoop != NULL) {
            CFRelease(_associatedCFRunLoop);
            _associatedCFRunLoop = NULL;
        }
    }
}

- (BOOL)isLoopDestroyed {
    @synchronized (self) {
        return _loopDestroyed;
    }
}

- (void)explicitRequestHandle {
    NSPort *port = nil;
    @synchronized (self) {
        if (_loopDestroyed) { return; }
        port = self.associatedPort;
    }
    if (!port) { return; }
    [port sendBeforeDate:[[NSDate alloc] init]
              components:NULL
                    from:NULL
                reserved:NO];
}

- (void)associatedThreadHandler {
    @autoreleasepool {
        if ([self isLoopDestroyed]) {
            @synchronized (self) {
                self.associatedThread = nil;
            }
            return;
        }

        NSRunLoop *runLoop = [NSRunLoop currentRunLoop];
        CFRunLoopRef cfRunLoop = [runLoop getCFRunLoop];

        NSPort *port = [[NSPort alloc] init];
        port.delegate = self;
        [runLoop addPort:port forMode:NSRunLoopCommonModes];

        NSTimer *timer = [[NSTimer alloc] initWithFireDate:[[NSDate alloc] init]
                                                  interval:0.1
                                                    target:self
                                                  selector:@selector(associatedLoopHandler)
                                                  userInfo:NULL
                                                   repeats:YES];
        [runLoop addTimer:timer forMode:NSRunLoopCommonModes];

        BOOL destroyedBeforeRun = NO;
        @synchronized (self) {
            if (_loopDestroyed) {
                destroyedBeforeRun = YES;
            } else {
                self.associatedRunLoop = runLoop;
                self.associatedPort = port;
                self.associatedTimer = timer;
                if (cfRunLoop != NULL) {
                    _associatedCFRunLoop = (CFRunLoopRef)CFRetain(cfRunLoop);
                }
            }
        }

        if (!destroyedBeforeRun) {
            // Bound each pass instead of calling -[NSRunLoop run], which loops
            // forever even after CFRunLoopStop if any source or timer remains.
            while (![self isLoopDestroyed]) {
                @autoreleasepool {
                    CFRunLoopRunInMode(kCFRunLoopDefaultMode, 0.25, false);
                }
            }
        }

        // Invalidate the timer and port on the owning thread so CoreFoundation
        // removes both input sources cleanly before this thread exits.
        [timer invalidate];
        port.delegate = nil;
        [runLoop removePort:port forMode:NSRunLoopCommonModes];
        [port invalidate];

        BOOL shouldEndActivity = NO;
        @synchronized (self) {
            if (!_loopDestroyed) {
                _loopDestroyed = YES;
                shouldEndActivity = YES;
            }
            self.associatedTimer = nil;
            self.associatedPort = nil;
            self.associatedRunLoop = nil;
            self.associatedThread = nil;
            if (_associatedCFRunLoop != NULL) {
                CFRelease(_associatedCFRunLoop);
                _associatedCFRunLoop = NULL;
            }
        }
        if (shouldEndActivity) {
            nsremoteshell_activity_end();
        }
        NSRLog(@"thread %@ exiting", [[NSThread currentThread] name]);
    }
}

- (void)handleMachMessage:(void *)msg {
    // we don't care about the message, if received any, call handler
    [self associatedLoopHandler];
}

- (void)associatedLoopHandler {
    if ([self isLoopDestroyed]) {
        return;
    }
    NSRemoteShell *parent = self.parent;
    if (!parent) {
        [self destroyLoop];
        return;
    }
#if DEBUG
    NSString *name = [[NSThread currentThread] name];
    NSString *want = [[NSString alloc] initWithFormat:@"sb.moe.tamio.shell.%p", parent];
    if (![name isEqualToString:want]) {
        NSRLog(@"\n\n");
        NSRLog(@"[E] shell name mismatch");
        NSRLog(@"expect: %@", want);
        NSRLog(@" found: %@", name);
        NSRLog(@"\n\n");
    }
#endif
    [parent handleRequestsIfNeeded];
    if ([self isLoopDestroyed]) {
        return;
    }
    // the timer above wakes this handler about 10 times a second and
    // port messages add extra runs on top; the nap throttles back to
    // back housekeeping so a busy session can not spin a whole core
    usleep(20000);
}

- (void)destroyLoop {
    BOOL shouldEndActivity = NO;
    CFRunLoopRef cfRunLoop = NULL;
    @synchronized (self) {
        if (!_loopDestroyed) {
            _loopDestroyed = YES;
            shouldEndActivity = YES;
        }
        if (_associatedCFRunLoop != NULL) {
            cfRunLoop = (CFRunLoopRef)CFRetain(_associatedCFRunLoop);
        }
    }
    if (shouldEndActivity) {
        nsremoteshell_activity_end();
    }
    if (cfRunLoop != NULL) {
        CFRunLoopStop(cfRunLoop);
        CFRunLoopWakeUp(cfRunLoop);
        CFRelease(cfRunLoop);
    }
}

@end
