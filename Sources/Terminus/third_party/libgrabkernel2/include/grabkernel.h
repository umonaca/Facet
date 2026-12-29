//
//  grabkernel.h
//  libgrabkernel2
//
//  Created by Alfie on 14/02/2024.
//

#ifndef grabkernel_h
#define grabkernel_h

#include <Foundation/Foundation.h>

// Grab the kernelcache for the current device and save it to outPath
bool grab_kernelcache(NSString *outPath);
bool grab_kernelcache_for(NSString *osStr, NSString *build, NSString *modelIdentifier, NSString *boardConfig, NSString *outPath);

// Download from an explicit IPSW URL using the given OTA/non-OTA layout.
bool download_kernelcache_for(NSString *boardconfig, NSString *zipURL, bool isOTA, NSString *outPath);

// Grab the kernelcache from an explicit restore IPSW URL, bypassing the
// online firmware metadata lookup.
bool grab_kernelcache_from_url(NSString *boardConfig, NSString *firmwareURL, NSString *outPath);

// Dynamic exact-build kernelcache acquisition helpers. No per-device table:
// everything is resolved from the running machine/build and firmware metadata.
NSString * _Nullable grab_kernelcache_board_for_machine(NSString *machine);
NSArray<NSDictionary<NSString *, id> *> *grab_kernelcache_firmware_candidates(
    NSString *osStr, NSString *build, NSString *machine, NSString * _Nullable manualIPSWURL);
NSDictionary<NSString *, id> * _Nullable grab_kernelcache_inspect_ipsw(
    NSString *firmwareURL, BOOL isOTA, NSString *machine, NSString *build,
    NSString * _Nullable knownBoard, NSString * _Nullable * _Nullable errorMessage);

// Grab the kernelcache, SPTM and TXM for the current device and save them to outDir
bool grab_images(NSString *outDir);
bool grab_images_for(NSString *osStr, NSString *build, NSString *modelIdentifier, NSString *boardConfig, NSString *outDir);

// Uses details of the current device, but allows you to override the build number
bool grab_kernelcache_for_build_number(NSString *build, NSString *outPath);

// libgrabkernel compatibility shim
// Note that research kernel grabbing is not currently supported
int grabkernel(char *downloadPath, int isResearchKernel);

#endif /* grabkernel_h */

