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

static NSDictionary *GrabReadManifest(Partial *zip, bool isOTA, NSString **errorMessage) {
    NSString *prefix = isOTA ? @"AssetData/boot/" : @"";
    NSString *manifestPath =
        [prefix stringByAppendingPathComponent:@"BuildManifest.plist"];
    NSError *error = nil;
    NSData *data = [zip getFileForPath:manifestPath error:&error];
    if (!data) {
        if (errorMessage) {
            *errorMessage = [NSString stringWithFormat:@"BuildManifest.plist failed: %@",
                             error.localizedDescription ?: @"unknown"];
        }
        return nil;
    }

    id plist = [NSPropertyListSerialization propertyListWithData:data
                                                         options:0
                                                          format:NULL
                                                           error:&error];
    if (![plist isKindOfClass:NSDictionary.class]) {
        if (errorMessage) {
            *errorMessage = [NSString stringWithFormat:@"BuildManifest.plist parse failed: %@",
                             error.localizedDescription ?: @"unknown"];
        }
        return nil;
    }
    return plist;
}

static NSArray<NSDictionary *> *GrabCustomerIdentities(NSDictionary *manifest) {
    NSMutableArray<NSDictionary *> *identities = [NSMutableArray array];
    NSArray *raw = [manifest[@"BuildIdentities"] isKindOfClass:NSArray.class]
        ? manifest[@"BuildIdentities"] : @[];
    for (id item in raw) {
        if (![item isKindOfClass:NSDictionary.class]) continue;
        NSDictionary *identity = item;
        NSDictionary *info = identity[@"Info"];
        if (![info isKindOfClass:NSDictionary.class]) continue;
        NSString *variant =
            [info[@"Variant"] isKindOfClass:NSString.class] ? info[@"Variant"] : @"";
        if ([variant hasPrefix:@"Research"]) continue;
        NSString *deviceClass =
            [info[@"DeviceClass"] isKindOfClass:NSString.class] ? info[@"DeviceClass"] : @"";
        if (deviceClass.length) [identities addObject:identity];
    }
    return identities;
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

    NSString *manifestError = nil;
    NSDictionary *buildManifest = GrabReadManifest(zip, isOTA, &manifestError);
    if (!buildManifest) {
        ERRLOG("Failed to load BuildManifest.plist! %s\n", manifestError.UTF8String);
        return false;
    }

    NSString *kernelCachePath = nil, *securePageTableMonitorPath = nil, *trustedExecutionMonitorPath = nil;

    for (NSDictionary<NSString *, id> *identity in GrabCustomerIdentities(buildManifest)) {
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

/// Second generic metadata source, used when appledb.dev is unreachable.
static void GrabAddIPSWMeCandidates(NSMutableArray<NSDictionary *> *candidates,
                                    NSMutableSet<NSString *> *seen,
                                    NSString *machine,
                                    NSString *build) {
    NSString *apiURL = [NSString stringWithFormat:
        @"https://api.ipsw.me/v4/device/%@?type=ipsw", machine];
    NSString *error = nil;
    id json = GrabHTTPGetJSON(apiURL, &error);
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

/// Single-device metadata fallback for manifests with multiple DeviceClasses.
static NSString *GrabBoardForMachine(NSString *machine) {
    if (!machine.length) return nil;
    NSString *apiURL = [NSString stringWithFormat:
        @"https://api.appledb.dev/device/%@.json", machine];
    NSString *error = nil;
    id json = GrabHTTPGetJSON(apiURL, &error);
    if ([json isKindOfClass:NSDictionary.class]) {
        id board = ((NSDictionary *)json)[@"board"];
        NSString *value = nil;
        if ([board isKindOfClass:NSArray.class] && [(NSArray *)board count]) {
            value = [(NSArray *)board firstObject];
        } else if ([board isKindOfClass:NSString.class]) {
            value = board;
        }
        if ([value isKindOfClass:NSString.class] && value.length) {
            return value.uppercaseString;
        }
    } else {
        LOG("appledb device lookup failed: %@\n", error ?: @"invalid JSON");
    }

    apiURL = [NSString stringWithFormat:
        @"https://api.ipsw.me/v4/device/%@?type=ipsw", machine];
    error = nil;
    json = GrabHTTPGetJSON(apiURL, &error);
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

    NSDictionary *plist = GrabReadManifest(zip, isOTA, errorMessage);
    if (!plist) return nil;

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
    for (NSDictionary *identity in GrabCustomerIdentities(plist)) {
        NSString *deviceClass = identity[@"Info"][@"DeviceClass"];
        if (deviceClass.length) [classes addObject:deviceClass.lowercaseString];
    }
    if (classes.count == 0) {
        if (errorMessage) *errorMessage = @"no customer BuildIdentity in BuildManifest";
        return nil;
    }

    NSString *chosen = nil;
    NSString *metadataBoard = nil;
    if (knownBoard.length &&
        [classes containsObject:knownBoard.lowercaseString]) {
        chosen = knownBoard.uppercaseString;
    } else if (classes.count == 1) {
        chosen = [classes.anyObject uppercaseString];
        if (knownBoard.length) {
            LOG("manifest DeviceClass %@ overrides board %@\n",
                chosen, knownBoard);
        }
    } else if (!knownBoard.length) {
        metadataBoard = GrabBoardForMachine(machine);
        if (metadataBoard.length &&
            [classes containsObject:metadataBoard.lowercaseString]) {
            chosen = metadataBoard.uppercaseString;
        }
    }
    if (!chosen) {
        if (errorMessage) {
            NSString *board = knownBoard.length ? knownBoard :
                (metadataBoard.length ? metadataBoard : @"(unknown)");
            *errorMessage = [NSString stringWithFormat:
                @"ambiguous DeviceClass %@ for board %@",
                [[classes allObjects] componentsJoinedByString:@","], board];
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

NSArray<NSDictionary<NSString *, id> *> *grab_kernelcache_firmware_candidates(
    NSString *osStr, NSString *build, NSString *machine) {
    NSMutableArray<NSDictionary *> *candidates = [NSMutableArray array];
    NSMutableSet<NSString *> *seen = [NSMutableSet set];

    // 1. Terminus/libgrabkernel2's AppleDB lookup (direct + all versions).
    for (NSDictionary<NSString *, id> *link in getFirmwareLinksFor(osStr, build, machine)) {
        GrabAddCandidate(candidates, seen, link[@"url"],
                         [link[@"isOTA"] boolValue], @"appledb");
    }

    // 2. Generic second metadata source.
    GrabAddIPSWMeCandidates(candidates, seen, machine, build);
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
