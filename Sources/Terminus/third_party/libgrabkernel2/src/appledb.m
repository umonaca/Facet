//
//  appledb.m
//  libgrabkernel2
//
//  Created by Dhinak G on 3/4/24.
//

#import <Foundation/Foundation.h>
#import <sys/utsname.h>
#if !TARGET_OS_OSX
#import <UIKit/UIKit.h>
#endif
#import <sys/sysctl.h>
#import "utils.h"

#define BASE_URL @"https://api.appledb.dev/ios/"
#define ALL_VERSIONS BASE_URL @"main.json.xz"

NSArray *hostsNeedingAuth = @[@"adcdownload.apple.com", @"download.developer.apple.com", @"developer.apple.com"];

static inline NSString *apiURLForBuild(NSString *osStr, NSString *build) {
    return [NSString stringWithFormat:@"https://api.appledb.dev/ios/%@;%@.json", osStr, build];
}

static NSData *makeSynchronousRequest(NSString *url, NSError **error) {
    NSString *message = nil;
    NSData *data = GrabHTTPGetData(url, &message);
    if (!data && error) {
        *error = [NSError errorWithDomain:NSURLErrorDomain
                                     code:NSURLErrorBadServerResponse
                                 userInfo:@{NSLocalizedDescriptionKey: message ?: @"request failed"}];
    }
    return data;
}

static NSArray<NSDictionary<NSString *, id> *> *activeLinksFromSources(
    NSArray *sources, NSString *modelIdentifier) {
    NSMutableArray<NSDictionary<NSString *, id> *> *links = [NSMutableArray array];
    if (![sources isKindOfClass:NSArray.class]) return links;
    for (id item in sources) {
        if (![item isKindOfClass:NSDictionary.class]) continue;
        NSDictionary<NSString *, id> *source = item;
        NSArray *deviceMap = source[@"deviceMap"];
        if (![deviceMap isKindOfClass:NSArray.class] ||
            ![deviceMap containsObject:modelIdentifier]) {
            continue;
        }

        NSString *type = source[@"type"];
        if (![type isKindOfClass:NSString.class] ||
            ![@[@"ota", @"ipsw"] containsObject:type]) {
            continue;
        }
        if ([type isEqualToString:@"ota"] && source[@"prerequisiteBuild"]) {
            continue;
        }

        NSArray *sourceLinks = source[@"links"];
        if (![sourceLinks isKindOfClass:NSArray.class]) continue;
        for (id linkItem in sourceLinks) {
            if (![linkItem isKindOfClass:NSDictionary.class]) continue;
            NSDictionary<NSString *, id> *link = linkItem;
            NSString *linkURL = link[@"url"];
            if (![linkURL isKindOfClass:NSString.class] || !linkURL.length) continue;
            NSURL *url = [NSURL URLWithString:linkURL];
            if (url.host && [hostsNeedingAuth containsObject:url.host]) continue;
            if (![link[@"active"] boolValue]) continue;
            [links addObject:@{
                @"url": linkURL,
                @"isOTA": @([type isEqualToString:@"ota"]),
            }];
        }
    }
    return links;
}

static NSArray<NSDictionary<NSString *, id> *> *getFirmwareLinksFromAll(
    NSString *osStr, NSString *build, NSString *modelIdentifier) {
    NSError *error = nil;
    NSData *compressed = makeSynchronousRequest(ALL_VERSIONS, &error);
    if (error || !compressed) {
        ERRLOG("Failed to fetch API data: %s\n",
               (error.localizedDescription ?: @"request failed").UTF8String);
        return nil;
    }

    NSData *decompressed = [compressed decompressedDataUsingAlgorithm:NSDataCompressionAlgorithmLZMA error:&error];
    if (error || !decompressed) {
        ERRLOG("Failed to decompress API data: %s\n",
               (error.localizedDescription ?: @"decompression failed").UTF8String);
        return nil;
    }

    NSArray *json = [NSJSONSerialization JSONObjectWithData:decompressed options:0 error:&error];
    if (error || ![json isKindOfClass:NSArray.class]) {
        ERRLOG("Failed to parse API data: %s\n",
               (error.localizedDescription ?: @"invalid JSON").UTF8String);
        return nil;
    }

    for (id item in json) {
        if (![item isKindOfClass:NSDictionary.class]) continue;
        NSDictionary<NSString *, id> *firmware = item;
        if ([firmware[@"osStr"] isEqualToString:osStr] &&
            [firmware[@"build"] isEqualToString:build]) {
            NSArray *links = activeLinksFromSources(firmware[@"sources"], modelIdentifier);
            if (links.count) return links;
        }
    }
    return nil;
}

static NSArray<NSDictionary<NSString *, id> *> *getFirmwareLinksFromDirect(
    NSString *osStr, NSString *build, NSString *modelIdentifier) {
    NSError *error = nil;
    NSData *data = makeSynchronousRequest(apiURLForBuild(osStr, build), &error);
    if (error || !data) {
        ERRLOG("Failed to fetch API data: %s\n",
               (error.localizedDescription ?: @"request failed").UTF8String);
        return nil;
    }

    NSDictionary *json = [NSJSONSerialization JSONObjectWithData:data options:0 error:&error];
    if (error || ![json isKindOfClass:NSDictionary.class]) {
        ERRLOG("Failed to parse API data: %s\n",
               (error.localizedDescription ?: @"invalid JSON").UTF8String);
        return nil;
    }
    return activeLinksFromSources(json[@"sources"], modelIdentifier);
}

NSArray<NSDictionary<NSString *, id> *> *getFirmwareLinksFor(
    NSString *osStr, NSString *build, NSString *modelIdentifier) {
    NSArray<NSDictionary<NSString *, id> *> *links =
        getFirmwareLinksFromDirect(osStr, build, modelIdentifier);
    if (!links.count) {
        DBGLOG("Failed to get firmware URLs from direct API, checking all versions...\n");
        links = getFirmwareLinksFromAll(osStr, build, modelIdentifier);
    }
    if (!links.count) {
        ERRLOG("Failed to find a firmware URL!\n");
        return @[];
    }

    // Restore IPSW links are the normal path; OTA links are only a fallback
    // when this build has no restore source for this device.
    NSMutableArray<NSDictionary<NSString *, id> *> *ipsw = [NSMutableArray array];
    NSMutableArray<NSDictionary<NSString *, id> *> *ota = [NSMutableArray array];
    for (NSDictionary<NSString *, id> *link in links) {
        NSMutableArray<NSDictionary<NSString *, id> *> *bucket =
            [link[@"isOTA"] boolValue] ? ota : ipsw;
        [bucket addObject:link];
    }
    return ipsw.count ? ipsw : ota;
}

NSString *getFirmwareURLFor(NSString *osStr, NSString *build, NSString *modelIdentifier, bool *isOTA) {
    NSDictionary<NSString *, id> *link =
        getFirmwareLinksFor(osStr, build, modelIdentifier).firstObject;
    if (!link) return nil;
    bool ota = [link[@"isOTA"] boolValue];
    if (isOTA) *isOTA = ota;
    LOG("Found firmware URL: %s (OTA: %s)\n",
        [link[@"url"] UTF8String], ota ? "yes" : "no");
    return link[@"url"];
}

NSString *getFirmwareURL(bool *isOTA) {
    NSString *osStr = getOsStr();
    NSString *build = getBuild();
    NSString *modelIdentifier = getModelIdentifier();

    if (!osStr || !build || !modelIdentifier) {
        return nil;
    }

    return getFirmwareURLFor(osStr, build, modelIdentifier, isOTA);
}
