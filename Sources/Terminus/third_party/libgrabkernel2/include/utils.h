#ifndef utils_h
#define utils_h

#include <Foundation/Foundation.h>
#include <stdio.h>

// Facet: libgrabkernel2/partial log lines go through a settable hook so the
// kernel console can show download diagnostics (Terminus.log) instead of
// losing them on stdout.
void GrabLogLine(NSString *line);
void GrabSetLogBlock(void (^ _Nullable block)(NSString *line));

// Shared synchronous GET helpers for firmware metadata lookups.
NSData *GrabHTTPGetData(NSString *urlString, NSString **errorMessage);
id GrabHTTPGetJSON(NSString *urlString, NSString **errorMessage);

#define LIBGRABKERNEL2_USE_LOG_PREFIX 1

#if LIBGRABKERNEL2_USE_LOG_PREFIX
#define LOG_PREFIX "libgrabkernel2: "
#else
#define LOG_PREFIX ""
#endif

#define LOG(fmt, ...) GrabLogLine([NSString stringWithFormat:@"libgrabkernel2: " fmt, ##__VA_ARGS__])

#define ERRLOG(fmt, ...) LOG("ERROR: " fmt, ##__VA_ARGS__)

#ifdef DEBUG
#define DBGLOG(fmt, ...) LOG("DEBUG: " fmt, ##__VA_ARGS__)
#else
#define DBGLOG(fmt, ...)
#endif

NSString *getOsStr(void);
NSString *getBuild(void);
NSString *getModelIdentifier(void);
NSString *getBoardconfig(void);

#endif /* utils_h */

