//
//  grabkernel.c
//  libgrabkernel2
//
//  Created by Alfie on 14/02/2024.
//

#include "grabkernel.h"
#include <Foundation/Foundation.h>
#include "partial.h"
#include <string.h>
#include <sys/sysctl.h>
#include "appledb.h"
#include "utils.h"

static bool ensureWritableDirectory(NSString *dir) {
    if (dir.length == 0) {
        dir = @".";
    }
    NSFileManager *fm = [NSFileManager defaultManager];
    NSError *error = nil;
    if (![fm createDirectoryAtPath:dir withIntermediateDirectories:YES attributes:nil error:&error]) {
        ERRLOG("Failed to create output directory %s! %s\n", dir.UTF8String, error.localizedDescription.UTF8String);
        return false;
    }
    if (![fm isWritableFileAtPath:dir]) {
        ERRLOG("Output directory %s is not writable!\n", dir.UTF8String);
        return false;
    }
    return true;
}

static bool fetchAndWrite(Partial *zip, NSString *name, NSString *zipPath, NSString *outPath) {
    NSError *error = nil;

    LOG("Downloading %s to %s...\n", zipPath.UTF8String, outPath.UTF8String);

    NSData *data = [zip getFileForPath:zipPath error:&error];
    if (!data) {
        ERRLOG("Failed to download %s! %s\n", name.UTF8String, error.localizedDescription.UTF8String);
        return false;
    }

    if (![data writeToFile:outPath options:NSDataWritingAtomic error:&error]) {
        ERRLOG("Failed to write %s to %s! %s\n", name.UTF8String, outPath.UTF8String, error.localizedDescription.UTF8String);
        return false;
    }

    LOG("Downloaded %s!\n", name.UTF8String);
    return true;
}

static bool downloadImages(NSString *boardconfig, NSString *zipURL, bool isOTA, NSString *kernelOutPath, NSString *extrasOutDir) {
    NSError *error = nil;
    NSString *pathPrefix = isOTA ? @"AssetData/boot" : @"";

    if (!boardconfig) {
        ERRLOG("Missing boardconfig!\n");
        return false;
    }

    if (!zipURL) {
        ERRLOG("Missing firmware URL!\n");
        return false;
    }

    if (!kernelOutPath) {
        ERRLOG("Missing output path!\n");
        return false;
    }

    if (!ensureWritableDirectory([kernelOutPath stringByDeletingLastPathComponent])) {
        return false;
    }

    if (extrasOutDir && !ensureWritableDirectory(extrasOutDir)) {
        return false;
    }

    Partial *zip = [Partial partialZipWithURL:[NSURL URLWithString:zipURL] error:&error];
    if (!zip) {
        ERRLOG("Failed to open zip file! %s\n", error.localizedDescription.UTF8String);
        return false;
    }

    LOG("Downloading BuildManifest.plist...\n");

    NSData *buildManifestData = [zip getFileForPath:[pathPrefix stringByAppendingPathComponent:@"BuildManifest.plist"] error:&error];
    if (!buildManifestData) {
        ERRLOG("Failed to download BuildManifest.plist! %s\n", error.localizedDescription.UTF8String);
        return false;
    }

    NSDictionary *buildManifest = [NSPropertyListSerialization propertyListWithData:buildManifestData options:0 format:NULL error:&error];
    if (!buildManifest) {
        ERRLOG("Failed to parse BuildManifest.plist! %s\n", error.localizedDescription.UTF8String);
        return false;
    }

    NSString *kernelCachePath = nil, *securePageTableMonitorPath = nil, *trustedExecutionMonitorPath = nil;

    for (NSDictionary<NSString *, id> *identity in buildManifest[@"BuildIdentities"]) {
        if ([identity[@"Info"][@"Variant"] hasPrefix:@"Research"]) {
            continue;
        }
        if ([identity[@"Info"][@"DeviceClass"] isEqualToString:boardconfig.lowercaseString]) {
            NSDictionary *manifest = identity[@"Manifest"];
            kernelCachePath = [pathPrefix stringByAppendingPathComponent:manifest[@"KernelCache"][@"Info"][@"Path"]];

            if (extrasOutDir) {
                if (manifest[@"Ap,SecurePageTableMonitor"]) {
                    securePageTableMonitorPath = [pathPrefix stringByAppendingPathComponent:manifest[@"Ap,SecurePageTableMonitor"][@"Info"][@"Path"]];
                }

                if (manifest[@"Ap,TrustedExecutionMonitor"]) {
                    trustedExecutionMonitorPath = [pathPrefix stringByAppendingPathComponent:manifest[@"Ap,TrustedExecutionMonitor"][@"Info"][@"Path"]];
                }
            }
            break;
        }
    }

    if (!kernelCachePath) {
        ERRLOG("Failed to find kernelcache path in BuildManifest.plist!\n");
        return false;
    }

    if (!fetchAndWrite(zip, @"kernelcache", kernelCachePath, kernelOutPath)) {
        return false;
    }

    if (securePageTableMonitorPath &&
        !fetchAndWrite(zip, @"SecurePageTableMonitor", securePageTableMonitorPath, [extrasOutDir stringByAppendingPathComponent:@"sptm.im4p"])) {
        return false;
    }

    if (trustedExecutionMonitorPath &&
        !fetchAndWrite(zip, @"TrustedExecutionMonitor", trustedExecutionMonitorPath, [extrasOutDir stringByAppendingPathComponent:@"txm.im4p"])) {
        return false;
    }

    return true;
}

bool download_kernelcache_for(NSString *boardconfig, NSString *zipURL, bool isOTA, NSString *outPath) {
    return downloadImages(boardconfig, zipURL, isOTA, outPath, nil);
}

bool grab_kernelcache_from_url(NSString *boardConfig, NSString *firmwareURL, NSString *outPath) {
    if (!firmwareURL.length) {
        ERRLOG("Missing firmware URL!\n");
        return false;
    }
    if (!outPath.length) {
        ERRLOG("Missing output path!\n");
        return false;
    }
    return download_kernelcache_for(boardConfig, firmwareURL, false, outPath);
}

bool download_images_for(NSString *boardconfig, NSString *zipURL, bool isOTA, NSString *outDir) {
    if (!outDir) {
        ERRLOG("Missing output directory!\n");
        return false;
    }
    return downloadImages(boardconfig, zipURL, isOTA, [outDir stringByAppendingPathComponent:@"kernelcache"], outDir);
}

bool download_kernelcache(NSString *zipURL, bool isOTA, NSString *outPath) {
    NSString *boardconfig = getBoardconfig();

    if (!boardconfig) {
        ERRLOG("Failed to get boardconfig!\n");
        return false;
    }

    return download_kernelcache_for(boardconfig, zipURL, isOTA, outPath);
}

bool download_images(NSString *zipURL, bool isOTA, NSString *outDir) {
    NSString *boardconfig = getBoardconfig();

    if (!boardconfig) {
        ERRLOG("Failed to get boardconfig!\n");
        return false;
    }

    return download_images_for(boardconfig, zipURL, isOTA, outDir);
}

// TODO: Only require one of model identifier/boardconfig and use API to get the other?
bool grab_kernelcache_for(NSString *osStr, NSString *build, NSString *modelIdentifier, NSString *boardconfig, NSString *outPath) {
    bool isOTA = NO;
    NSString *firmwareURL = getFirmwareURLFor(osStr, build, modelIdentifier, &isOTA);
    if (!firmwareURL) {
        ERRLOG("Failed to get firmware URL!\n");
        return false;
    }

    return download_kernelcache_for(boardconfig, firmwareURL, isOTA, outPath);
}

bool grab_kernelcache(NSString *outPath) {
    bool isOTA = NO;
    NSString *firmwareURL = getFirmwareURL(&isOTA);
    if (!firmwareURL) {
        ERRLOG("Failed to get firmware URL!\n");
        return false;
    }

    return download_kernelcache(firmwareURL, isOTA, outPath);
}

bool grab_kernelcache_for_build_number(NSString *build, NSString *outPath) {
    bool isOTA = NO;
    NSString *firmwareURL = getFirmwareURLFor(getOsStr(), build, getModelIdentifier(), &isOTA);
    if (!firmwareURL) {
        ERRLOG("Failed to get firmware URL for build number!\n");
        return false;
    }

    return download_kernelcache(firmwareURL, isOTA, outPath);
}

bool grab_images_for(NSString *osStr, NSString *build, NSString *modelIdentifier, NSString *boardconfig, NSString *outDir) {
    bool isOTA = NO;
    NSString *firmwareURL = getFirmwareURLFor(osStr, build, modelIdentifier, &isOTA);
    if (!firmwareURL) {
        ERRLOG("Failed to get firmware URL!\n");
        return false;
    }

    return download_images_for(boardconfig, firmwareURL, isOTA, outDir);
}

bool grab_images(NSString *outDir) {
    bool isOTA = NO;
    NSString *firmwareURL = getFirmwareURL(&isOTA);
    if (!firmwareURL) {
        ERRLOG("Failed to get firmware URL!\n");
        return false;
    }

    return download_images(firmwareURL, isOTA, outDir);
}

static NSData *GrabDataFromURL(NSString *urlString, NSString **errorMessage) {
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

static id GrabJSONFromURL(NSString *urlString, NSString **errorMessage) {
    NSData *data = GrabDataFromURL(urlString, errorMessage);
    if (!data) return nil;
    NSError *error = nil;
    id json = [NSJSONSerialization JSONObjectWithData:data options:0 error:&error];
    if (!json) {
        if (errorMessage) *errorMessage = error.localizedDescription ?: @"invalid JSON";
        return nil;
    }
    return json;
}

static void GrabAddCandidate(NSMutableArray<NSDictionary *> *candidates,
                             NSMutableSet<NSString *> *seen,
                             NSString *urlString,
                             BOOL isOTA,
                             NSString *source) {
    if (![urlString isKindOfClass:NSString.class] || urlString.length == 0) return;
    NSMutableArray<NSString *> *variants = [NSMutableArray arrayWithObject:urlString];
    if ([urlString containsString:@","]) {
        [variants addObject:[urlString stringByReplacingOccurrencesOfString:@","
                                                                  withString:@"%2C"]];
    } else if ([urlString containsString:@"%2C"]) {
        [variants addObject:[urlString stringByReplacingOccurrencesOfString:@"%2C"
                                                                  withString:@","]];
    }
    for (NSString *variant in variants) {
        if ([seen containsObject:variant]) continue;
        [seen addObject:variant];
        [candidates addObject:@{
            @"url": variant,
            @"isOTA": @(isOTA),
            @"source": source ?: @"unknown",
        }];
    }
}

/// Generic AppleDB lookup. No device list: the running machine/build selects
/// the source entries. All active links are kept (https + http + mirrors).
static void GrabAddAppleDBCandidates(NSMutableArray<NSDictionary *> *candidates,
                                     NSMutableSet<NSString *> *seen,
                                     NSString *osStr,
                                     NSString *build,
                                     NSString *machine) {
    NSString *apiURL = [NSString stringWithFormat:
        @"https://api.appledb.dev/ios/%@;%@.json", osStr, build];
    NSString *error = nil;
    id json = GrabJSONFromURL(apiURL, &error);
    if (![json isKindOfClass:NSDictionary.class]) {
        LOG("appledb direct JSON unavailable: %@\n", error ?: @"invalid JSON");
        return;
    }
    NSArray *sources = ((NSDictionary *)json)[@"sources"];
    if (![sources isKindOfClass:NSArray.class]) {
        LOG("appledb direct JSON has no sources array\n");
        return;
    }

    NSArray<NSString *> *authHosts = @[
        @"adcdownload.apple.com",
        @"download.developer.apple.com",
        @"developer.apple.com",
    ];
    NSMutableArray<NSDictionary *> *ipsw = [NSMutableArray array];
    NSMutableArray<NSDictionary *> *ota = [NSMutableArray array];
    NSUInteger matchingSources = 0;
    for (id item in sources) {
        if (![item isKindOfClass:NSDictionary.class]) continue;
        NSDictionary *source = item;
        NSString *type = source[@"type"];
        BOOL isOTA = [type isEqualToString:@"ota"];
        if (!isOTA && ![type isEqualToString:@"ipsw"]) continue;
        if (isOTA && source[@"prerequisiteBuild"] != nil) continue;
        NSArray *deviceMap = source[@"deviceMap"];
        if (![deviceMap isKindOfClass:NSArray.class] ||
            ![deviceMap containsObject:machine]) {
            continue;
        }
        NSArray *links = source[@"links"];
        if (![links isKindOfClass:NSArray.class]) continue;
        matchingSources++;
        for (id linkItem in links) {
            if (![linkItem isKindOfClass:NSDictionary.class]) continue;
            NSDictionary *link = linkItem;
            if (![link[@"active"] boolValue]) continue;
            id urlValue = link[@"url"];
            if (![urlValue isKindOfClass:NSString.class] ||
                ![(NSString *)urlValue length]) continue;
            NSString *urlString = urlValue;
            NSURL *parsed = [NSURL URLWithString:urlString];
            if (parsed.host && [authHosts containsObject:parsed.host]) continue;
            NSMutableArray<NSDictionary *> *bucket = isOTA ? ota : ipsw;
            [bucket addObject:@{
                @"url": urlString,
                @"isOTA": @(isOTA),
                @"source": [NSString stringWithFormat:@"appledb:%@", type ?: @"?"],
            }];
        }
    }
    LOG("appledb: %lu matching source(s), %lu ipsw link(s), %lu ota link(s)\n",
        (unsigned long)matchingSources, (unsigned long)ipsw.count,
        (unsigned long)ota.count);

    // Restore IPSW links are the normal path; OTA links are only a fallback
    // when this build has no restore source for this device.
    NSArray<NSDictionary *> *ordered = ipsw.count ? ipsw : ota;
    for (NSDictionary *candidate in ordered) {
        GrabAddCandidate(candidates, seen, candidate[@"url"],
                         [candidate[@"isOTA"] boolValue], candidate[@"source"]);
    }
}

/// Second generic metadata source, used when appledb.dev is unreachable.
static void GrabAddIPSWMeCandidates(NSMutableArray<NSDictionary *> *candidates,
                                    NSMutableSet<NSString *> *seen,
                                    NSString *machine,
                                    NSString *build) {
    NSString *apiURL = [NSString stringWithFormat:
        @"https://api.ipsw.me/v4/device/%@?type=ipsw", machine];
    NSString *error = nil;
    id json = GrabJSONFromURL(apiURL, &error);
    if (![json isKindOfClass:NSDictionary.class]) {
        LOG("ipsw.me metadata unavailable: %@\n", error ?: @"invalid JSON");
        return;
    }
    NSArray *firmwares = ((NSDictionary *)json)[@"firmwares"];
    if (![firmwares isKindOfClass:NSArray.class]) return;
    NSUInteger matched = 0;
    for (id item in firmwares) {
        if (![item isKindOfClass:NSDictionary.class]) continue;
        NSDictionary *firmware = item;
        NSString *firmwareBuild = firmware[@"buildid"];
        if (![firmwareBuild isKindOfClass:NSString.class] ||
            ![firmwareBuild isEqualToString:build]) {
            continue;
        }
        NSString *urlString = firmware[@"url"];
        if (![urlString isKindOfClass:NSString.class] || !urlString.length) continue;
        matched++;
        if (matched == 1) {
            LOG("ipsw.me: found firmware %@ (%@) for %@\n",
                firmware[@"version"] ?: @"?", build, machine);
        }
        GrabAddCandidate(candidates, seen, urlString, NO, @"ipsw.me");
    }
    if (matched == 0) {
        LOG("ipsw.me: no firmware entry for %@/%@\n", machine, build);
    }
}

/// Single-device AppleDB record: board list -> first board.
static NSString *GrabBoardFromAppleDB(NSString *machine) {
    NSString *apiURL = [NSString stringWithFormat:
        @"https://api.appledb.dev/device/%@.json", machine];
    NSString *error = nil;
    id json = GrabJSONFromURL(apiURL, &error);
    if (![json isKindOfClass:NSDictionary.class]) {
        LOG("appledb device lookup failed: %@\n", error ?: @"invalid JSON");
        return nil;
    }
    id board = ((NSDictionary *)json)[@"board"];
    NSString *value = nil;
    if ([board isKindOfClass:NSArray.class] && [(NSArray *)board count]) {
        value = [(NSArray *)board firstObject];
    } else if ([board isKindOfClass:NSString.class]) {
        value = board;
    }
    if (![value isKindOfClass:NSString.class] || !value.length) return nil;
    return value.uppercaseString;
}

static NSString *GrabBoardFromIPSWMe(NSString *machine) {
    NSString *apiURL = [NSString stringWithFormat:
        @"https://api.ipsw.me/v4/device/%@?type=ipsw", machine];
    NSString *error = nil;
    id json = GrabJSONFromURL(apiURL, &error);
    if (![json isKindOfClass:NSDictionary.class]) {
        LOG("ipsw.me device lookup failed: %@\n", error ?: @"invalid JSON");
        return nil;
    }
    id board = ((NSDictionary *)json)[@"boardconfig"];
    if (![board isKindOfClass:NSString.class] || ![(NSString *)board length]) return nil;
    return ((NSString *)board).uppercaseString;
}

/// Open the IPSW with partial and check BuildManifest.plist before touching
/// the kernelcache: exact build number, device support and DeviceClass/board.
/// When hw.target is hidden and no metadata board was found, DeviceClass is
/// derived purely from the manifest (supported product type -> identity).
static NSDictionary *GrabResolveManifest(NSString *urlString,
                                         BOOL isOTA,
                                         NSString *machine,
                                         NSString *build,
                                         NSString *knownBoard,
                                         NSString **errorMessage) {
    NSURL *url = [NSURL URLWithString:urlString];
    if (!url) {
        if (errorMessage) *errorMessage = @"invalid IPSW URL";
        return nil;
    }
    NSError *error = nil;
    Partial *zip = [Partial partialZipWithURL:url error:&error];
    if (!zip) {
        if (errorMessage) {
            *errorMessage = [NSString stringWithFormat:@"partial zip open failed: %@",
                             error.localizedDescription ?: @"unknown"];
        }
        return nil;
    }

    NSString *prefix = isOTA ? @"AssetData/boot/" : @"";
    NSString *manifestPath =
        [prefix stringByAppendingPathComponent:@"BuildManifest.plist"];
    NSData *manifestData = [zip getFileForPath:manifestPath error:&error];
    if (!manifestData) {
        if (errorMessage) {
            *errorMessage = [NSString stringWithFormat:@"BuildManifest.plist failed: %@",
                             error.localizedDescription ?: @"unknown"];
        }
        return nil;
    }

    NSError *plistError = nil;
    id plistObject = [NSPropertyListSerialization propertyListWithData:manifestData
                                                              options:0
                                                               format:NULL
                                                                error:&plistError];
    if (![plistObject isKindOfClass:NSDictionary.class]) {
        if (errorMessage) {
            *errorMessage = [NSString stringWithFormat:@"BuildManifest.plist parse failed: %@",
                             plistError.localizedDescription ?: @"unknown"];
        }
        return nil;
    }
    NSDictionary *plist = plistObject;

    NSString *manifestBuild =
        [plist[@"ProductBuildVersion"] isKindOfClass:NSString.class]
            ? plist[@"ProductBuildVersion"] : @"";
    if (manifestBuild.length && ![manifestBuild isEqualToString:build]) {
        if (errorMessage) {
            *errorMessage = [NSString stringWithFormat:
                @"not exact build: IPSW is %@, device is %@", manifestBuild, build];
        }
        return nil;
    }

    NSArray *supported =
        [plist[@"SupportedProductTypes"] isKindOfClass:NSArray.class]
            ? plist[@"SupportedProductTypes"] : nil;
    if (supported.count && ![supported containsObject:machine]) {
        if (errorMessage) {
            *errorMessage = [NSString stringWithFormat:
                @"device mismatch: IPSW supports %@, device is %@",
                [supported componentsJoinedByString:@", "], machine];
        }
        return nil;
    }

    NSMutableSet<NSString *> *classes = [NSMutableSet set];
    NSArray *identities =
        [plist[@"BuildIdentities"] isKindOfClass:NSArray.class]
            ? plist[@"BuildIdentities"] : @[];
    for (id item in identities) {
        if (![item isKindOfClass:NSDictionary.class]) continue;
        NSDictionary *identity = item;
        NSDictionary *info = identity[@"Info"];
        if (![info isKindOfClass:NSDictionary.class]) continue;
        NSString *variant =
            [info[@"Variant"] isKindOfClass:NSString.class] ? info[@"Variant"] : @"";
        if ([variant hasPrefix:@"Research"]) continue;
        NSString *deviceClass =
            [info[@"DeviceClass"] isKindOfClass:NSString.class] ? info[@"DeviceClass"] : @"";
        if (deviceClass.length) [classes addObject:deviceClass.lowercaseString];
    }
    if (classes.count == 0) {
        if (errorMessage) *errorMessage = @"no customer BuildIdentity in BuildManifest";
        return nil;
    }

    NSString *chosen = nil;
    if (knownBoard.length &&
        [classes containsObject:knownBoard.lowercaseString]) {
        chosen = knownBoard.uppercaseString;
    } else if (classes.count == 1) {
        chosen = [classes.anyObject uppercaseString];
        if (knownBoard.length) {
            LOG("manifest DeviceClass %@ overrides board %@\n",
                chosen, knownBoard);
        }
    } else {
        if (errorMessage) {
            *errorMessage = [NSString stringWithFormat:
                @"ambiguous DeviceClass %@ for board %@",
                [[classes allObjects] componentsJoinedByString:@","],
                knownBoard.length ? knownBoard : @"(unknown)"];
        }
        return nil;
    }

    return @{
        @"board": chosen,
        @"manifestBuild": manifestBuild,
        @"productVersion":
            [plist[@"ProductVersion"] isKindOfClass:NSString.class]
                ? plist[@"ProductVersion"] : @"",
    };
}

NSString * _Nullable grab_kernelcache_board_for_machine(NSString *machine) {
    if (!machine.length) return nil;
    NSString *board = GrabBoardFromAppleDB(machine);
    if (!board.length) board = GrabBoardFromIPSWMe(machine);
    return board.length ? board : nil;
}

NSArray<NSDictionary<NSString *, id> *> *grab_kernelcache_firmware_candidates(
    NSString *osStr, NSString *build, NSString *machine,
    NSString * _Nullable manualIPSWURL) {
    NSMutableArray<NSDictionary *> *candidates = [NSMutableArray array];
    NSMutableSet<NSString *> *seen = [NSMutableSet set];

    // 1. Terminus/libgrabkernel2's own lookup (appledb direct + all-versions).
    bool standardIsOTA = false;
    NSString *standardURL = getFirmwareURLFor(osStr, build, machine, &standardIsOTA);
    if (standardURL.length) {
        LOG("Terminus getFirmwareURLFor -> %@ (OTA=%@)\n",
            standardURL, standardIsOTA ? @"yes" : @"no");
        GrabAddCandidate(candidates, seen, standardURL, standardIsOTA,
                         @"Terminus getFirmwareURLFor");
    } else {
        LOG("Terminus getFirmwareURLFor returned no URL\n");
    }

    // 2. Every active AppleDB link for this device/build (https + http mirrors).
    GrabAddAppleDBCandidates(candidates, seen, osStr, build, machine);

    // 3. Generic second metadata source.
    GrabAddIPSWMeCandidates(candidates, seen, machine, build);

    // 4. Optional manual IPSW URL as the last resort.
    NSString *manual = [manualIPSWURL stringByTrimmingCharactersInSet:
        NSCharacterSet.whitespaceAndNewlineCharacterSet];
    if (manual.length) {
        GrabAddCandidate(candidates, seen, manual, NO, @"manual");
    }
    return candidates;
}

NSDictionary<NSString *, id> * _Nullable grab_kernelcache_inspect_ipsw(
    NSString *firmwareURL, BOOL isOTA, NSString *machine, NSString *build,
    NSString * _Nullable knownBoard,
    NSString * _Nullable * _Nullable errorMessage) {
    return GrabResolveManifest(firmwareURL, isOTA != NO, machine, build,
                               knownBoard, errorMessage);
}

// libgrabkernel compatibility shim
// Note that research kernel grabbing is not currently supported
int grabkernel(char *downloadPath, int isResearchKernel __unused) {
    NSString *outPath = [NSString stringWithCString:downloadPath encoding:NSUTF8StringEncoding];
    return grab_kernelcache(outPath) ? 0 : -1;
}
