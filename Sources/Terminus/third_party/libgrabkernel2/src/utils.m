#import "utils.h"
#import <Foundation/Foundation.h>
#import <sys/sysctl.h>
#if !(TARGET_OS_MACCATALYST || TARGET_OS_OSX)
#import <UIKit/UIKit.h>
#endif

static NSLock *GrabLogLock(void) {
    static NSLock *lock = nil;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ lock = [NSLock new]; });
    return lock;
}

static void (^gGrabLogBlock)(NSString *line);

void GrabLogLine(NSString *line) {
    if (!line) return;
    NSString *trimmed = line;
    while (trimmed.length && ([trimmed hasSuffix:@"\n"] ||
                              [trimmed hasSuffix:@"\r"])) {
        trimmed = [trimmed substringToIndex:trimmed.length - 1];
    }
    NSLock *lock = GrabLogLock();
    [lock lock];
    void (^block)(NSString *) = gGrabLogBlock;
    [lock unlock];
    if (block) {
        block(trimmed);
    } else if (trimmed.length) {
        printf("%s\n", trimmed.UTF8String);
    }
}

void GrabSetLogBlock(void (^block)(NSString *line)) {
    NSLock *lock = GrabLogLock();
    [lock lock];
    gGrabLogBlock = [block copy];
    [lock unlock];
}

NSData *GrabHTTPGetData(NSString *urlString, NSString **errorMessage) {
    NSURL *url = [NSURL URLWithString:urlString];
    if (!url) {
        if (errorMessage) *errorMessage = @"invalid URL";
        return nil;
    }
    NSURLSessionConfiguration *config =
        [NSURLSessionConfiguration ephemeralSessionConfiguration];
    config.timeoutIntervalForRequest = 30;
    config.timeoutIntervalForResource = 90;
    NSURLSession *session = [NSURLSession sessionWithConfiguration:config];

    dispatch_semaphore_t semaphore = dispatch_semaphore_create(0);
    __block NSData *data = nil;
    __block NSString *failure = nil;
    NSURLSessionDataTask *task =
        [session dataTaskWithURL:url
               completionHandler:^(NSData *taskData, NSURLResponse *response,
                                   NSError *error) {
                   if (error) {
                       failure = error.localizedDescription;
                   } else if ([response isKindOfClass:NSHTTPURLResponse.class]) {
                       NSInteger status = ((NSHTTPURLResponse *)response).statusCode;
                       if (status < 200 || status >= 300) {
                           failure = [NSString stringWithFormat:@"HTTP %ld", (long)status];
                       } else {
                           data = taskData;
                       }
                   } else {
                       data = taskData;
                   }
                   dispatch_semaphore_signal(semaphore);
               }];
    [task resume];
    if (dispatch_semaphore_wait(semaphore,
            dispatch_time(DISPATCH_TIME_NOW, 95 * NSEC_PER_SEC)) != 0) {
        [task cancel];
        failure = @"timed out";
        data = nil;
    }
    [session finishTasksAndInvalidate];
    if (!data && errorMessage) *errorMessage = failure ?: @"empty response";
    return data;
}

id GrabHTTPGetJSON(NSString *urlString, NSString **errorMessage) {
    NSData *data = GrabHTTPGetData(urlString, errorMessage);
    if (!data) return nil;
    NSError *error = nil;
    id json = [NSJSONSerialization JSONObjectWithData:data options:0 error:&error];
    if (!json) {
        if (errorMessage) *errorMessage = error.localizedDescription ?: @"invalid JSON";
        return nil;
    }
    return json;
}

NSString *fetchSysctlString(const char *name) {
    char buffer[256];
    size_t size = sizeof(buffer);
    if (sysctlbyname(name, buffer, &size, NULL, 0) != 0) {
        return nil;
    }
    return [NSString stringWithCString:buffer encoding:NSUTF8StringEncoding];
}

NSString *getOsStr(void) {
#if TARGET_OS_MACCATALYST || TARGET_OS_OSX
    return @"macOS";
#else
    if (NSProcessInfo.processInfo.iOSAppOnMac) {
        return @"macOS";
    } else {
        switch (UIDevice.currentDevice.userInterfaceIdiom) {
            case UIUserInterfaceIdiomPad:
                if (@available(iOS 13.0, *)) {
                    return @"iPadOS";
                }
            case UIUserInterfaceIdiomPhone:
                return @"iOS";
            case UIUserInterfaceIdiomTV:
                return @"tvOS";
            case UIUserInterfaceIdiomMac:
                return @"macOS";
            default:
                ERRLOG("Unrecognized device type %d!\n", (int)UIDevice.currentDevice.userInterfaceIdiom);
                return nil;
        }
    }
#endif

    ERRLOG("Unsupported platform!\n");
    return nil;
}

NSString* getBuild(void) {
    NSString* build = fetchSysctlString("kern.osversion");
    if (!build) {
        ERRLOG("Failed to get build!\n");
        return nil;
    }

    return build;
}

NSString* getModelIdentifier(void) {
    NSString* modelIdentifier = fetchSysctlString("hw.product");
    if (!modelIdentifier) {
        ERRLOG("Failed to get model identifier!\n");
        return nil;
    }

    return modelIdentifier;
}

NSString *getBoardconfig(void) {
    NSString *boardconfig = fetchSysctlString("hw.target");
    if (!boardconfig) {
        ERRLOG("Failed to get boardconfig!\n");
        return nil;
    }

    return boardconfig;
}

