//
//  TrollFoolsStub.m
//  TrollFools
//
//  Created by Lessica on 2024/7/19.
//

#import <Foundation/Foundation.h>
#import <zstd.h>

#import <dlfcn.h>
#import <errno.h>
#import <fcntl.h>
#import <signal.h>
#import <spawn.h>
#import <stdio.h>
#import <stdlib.h>
#import <string.h>
#import <sys/sysctl.h>
#import <sys/wait.h>
#import <time.h>
#import <unistd.h>

extern char **environ;

#ifndef POSIX_SPAWN_SETSID
#define POSIX_SPAWN_SETSID 0x0400
#endif

#ifndef POSIX_SPAWN_CLOEXEC_DEFAULT
#define POSIX_SPAWN_CLOEXEC_DEFAULT 0x4000
#endif

FOUNDATION_EXTERN void TFUtilKillAll(NSString *bundlePathOrExecutableName, BOOL softly);
FOUNDATION_EXTERN void TFUtilTerminateProcesses(NSString *bundlePathOrExecutableName, NSTimeInterval gracePeriod);
FOUNDATION_EXTERN NSArray<NSNumber *> * _Nonnull TFUtilFindDaemonPIDs(NSString * _Nonnull markerArgument);
FOUNDATION_EXTERN pid_t TFUtilSpawnDetachedDaemon(NSString * _Nonnull executablePath, NSArray<NSString *> * _Nonnull arguments);
FOUNDATION_EXTERN void TFUtilConfigureLowPowerDaemonMemoryLimit(int32_t highWaterMarkMB);

static size_t TFUtilMaximumArgumentSize(void) {
    static int kMaximumArgumentSize = 0;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
      size_t valSize = sizeof(kMaximumArgumentSize);
      if (sysctl((int[]){CTL_KERN, KERN_ARGMAX}, 2, &kMaximumArgumentSize, &valSize, NULL, 0) < 0 || kMaximumArgumentSize <= 0) {
          perror("sysctl argument size");
          kMaximumArgumentSize = 4096;
      }
    });
    return (size_t)kMaximumArgumentSize;
}

static NSString * _Nullable TFUtilCopyExecutablePathForPID(pid_t pid, size_t maxArgSize, char **argBufferPtr, size_t *argBufferCapacityPtr) {
    size_t argSize = maxArgSize;
    if (sysctl((int[]){CTL_KERN, KERN_PROCARGS2, pid, 0}, 3, NULL, &argSize, NULL, 0) < 0) {
        return nil;
    }
    if (argSize <= sizeof(int)) {
        return nil;
    }

    size_t neededCapacity = argSize + 1;
    if (*argBufferPtr == NULL || *argBufferCapacityPtr < neededCapacity) {
        char *resized = (char *)realloc(*argBufferPtr, neededCapacity);
        if (!resized) {
            return nil;
        }
        *argBufferPtr = resized;
        *argBufferCapacityPtr = neededCapacity;
    }

    bzero(*argBufferPtr, neededCapacity);
    if (sysctl((int[]){CTL_KERN, KERN_PROCARGS2, pid, 0}, 3, *argBufferPtr, &argSize, NULL, 0) < 0) {
        return nil;
    }
    if (argSize <= sizeof(int)) {
        return nil;
    }

    const char *execPathCString = (*argBufferPtr) + sizeof(int);
    if (execPathCString[0] == '\0') {
        return nil;
    }

    return [NSString stringWithUTF8String:execPathCString];
}

static void TFUtilEnumerateProcessesUsingBlock(void (^enumerator)(pid_t pid, NSString *executablePath, BOOL *stop)) {
    size_t maxArgSize = TFUtilMaximumArgumentSize();

    size_t procInfoLength = 0;
    if (sysctl((int[]){CTL_KERN, KERN_PROC, KERN_PROC_ALL, 0}, 3, NULL, &procInfoLength, NULL, 0) < 0 || procInfoLength == 0) {
        return;
    }

    size_t allocLength = procInfoLength + (procInfoLength / 8) + sizeof(struct kinfo_proc) * 16;
    struct kinfo_proc *procInfo = (struct kinfo_proc *)calloc(1, allocLength);
    if (!procInfo) {
        return;
    }

    size_t actualLength = allocLength;
    if (sysctl((int[]){CTL_KERN, KERN_PROC, KERN_PROC_ALL, 0}, 3, procInfo, &actualLength, NULL, 0) < 0) {
        free(procInfo);
        return;
    }

    char *argBuffer = NULL;
    size_t argBufferCapacity = 0;
    int procInfoCnt = (int)(actualLength / sizeof(struct kinfo_proc));

    for (int i = 0; i < procInfoCnt; i++) {
        pid_t pid = procInfo[i].kp_proc.p_pid;
        if (pid <= 1) {
            continue;
        }

        BOOL stop = NO;
        @autoreleasepool {
            NSString *executablePath = TFUtilCopyExecutablePathForPID(pid, maxArgSize, &argBuffer, &argBufferCapacity);
            if (executablePath.length > 0) {
                enumerator(pid, executablePath, &stop);
            }
        }

        if (stop) {
            break;
        }
    }

    free(argBuffer);
    free(procInfo);
}

static NSString *TFUtilNormalizePrivateVarPrefix(NSString *path) {
    NSString *standardized = [path stringByStandardizingPath];
    if ([standardized hasPrefix:@"/private/var/"]) {
        return [standardized substringFromIndex:8];
    }
    if ([standardized isEqualToString:@"/private/var"]) {
        return @"/var";
    }
    return standardized;
}

static NSString *TFUtilCanonicalPath(NSString *path) {
    if (path.length == 0) {
        return @"";
    }
    return TFUtilNormalizePrivateVarPrefix([path stringByResolvingSymlinksInPath]);
}

static NSString * _Nullable TFUtilCanonicalBundlePrefix(NSString *bundlePath) {
    NSString *canonical = TFUtilCanonicalPath(bundlePath);
    if (canonical.length <= 1) {
        return nil;
    }
    return [canonical hasSuffix:@"/"] ? canonical : [canonical stringByAppendingString:@"/"];
}

static BOOL TFUtilExecutableMatchesTarget(
    NSString *executablePath,
    NSString * _Nullable canonicalBundlePrefix,
    NSString * _Nullable canonicalBundleName,
    NSString * _Nullable legacyNeedle
) {
    if (executablePath.length == 0) {
        return NO;
    }

    if (canonicalBundlePrefix != nil) {
        NSString *normalizedExec = TFUtilNormalizePrivateVarPrefix(executablePath);
        if ([normalizedExec hasPrefix:canonicalBundlePrefix]) {
            return YES;
        }

        // Only resolve symlinks on the executable path if it could plausibly refer to the same bundle.
        if (canonicalBundleName.length > 0 && [normalizedExec containsString:canonicalBundleName]) {
            NSString *resolvedExec = TFUtilCanonicalPath(executablePath);
            if ([resolvedExec hasPrefix:canonicalBundlePrefix]) {
                return YES;
            }
        }

        return NO;
    }

    if (legacyNeedle.length > 0) {
        NSString *normalizedExec = TFUtilNormalizePrivateVarPrefix(executablePath);
        return [normalizedExec containsString:legacyNeedle];
    }

    return NO;
}

static void TFUtilPrepareTargetMatcher(
    NSString *bundlePathOrExecutableName,
    NSString * __autoreleasing *canonicalBundlePrefixOut,
    NSString * __autoreleasing *canonicalBundleNameOut,
    NSString * __autoreleasing *legacyNeedleOut
) {
    *canonicalBundlePrefixOut = nil;
    *canonicalBundleNameOut = nil;
    *legacyNeedleOut = nil;

    if (bundlePathOrExecutableName.length == 0) {
        return;
    }

    if ([bundlePathOrExecutableName containsString:@"/"]) {
        NSString *prefix = TFUtilCanonicalBundlePrefix(bundlePathOrExecutableName);
        if (prefix != nil) {
            *canonicalBundlePrefixOut = prefix;
            *canonicalBundleNameOut = [prefix lastPathComponent];
        }
    } else {
        *legacyNeedleOut = [NSString stringWithFormat:@"/%@.app/%@", bundlePathOrExecutableName, bundlePathOrExecutableName];
    }
}

static NSArray<NSNumber *> *TFUtilCollectMatchingPIDs(
    NSString * _Nullable canonicalBundlePrefix,
    NSString * _Nullable canonicalBundleName,
    NSString * _Nullable legacyNeedle
) {
    if (canonicalBundlePrefix == nil && legacyNeedle.length == 0) {
        return @[];
    }

    pid_t selfPID = getpid();
    NSMutableArray<NSNumber *> *matchedPIDs = [NSMutableArray array];

    TFUtilEnumerateProcessesUsingBlock(^(pid_t pid, NSString *executablePath, BOOL *stop) {
      (void)stop;
      if (pid == selfPID) {
          return;
      }

      if (TFUtilExecutableMatchesTarget(executablePath, canonicalBundlePrefix, canonicalBundleName, legacyNeedle)) {
          [matchedPIDs addObject:@(pid)];
      }
    });

    return matchedPIDs;
}

void TFUtilKillAll(NSString *bundlePathOrExecutableName, BOOL softly) {
    NSString *canonicalBundlePrefix = nil;
    NSString *canonicalBundleName = nil;
    NSString *legacyNeedle = nil;
    TFUtilPrepareTargetMatcher(bundlePathOrExecutableName, &canonicalBundlePrefix, &canonicalBundleName, &legacyNeedle);

    NSArray<NSNumber *> *matchedPIDs = TFUtilCollectMatchingPIDs(canonicalBundlePrefix, canonicalBundleName, legacyNeedle);
    int sig = softly ? SIGTERM : SIGKILL;
    for (NSNumber *pidNumber in matchedPIDs) {
        kill((pid_t)pidNumber.intValue, sig);
    }
}

void TFUtilTerminateProcesses(NSString *bundlePathOrExecutableName, NSTimeInterval gracePeriod) {
    NSString *canonicalBundlePrefix = nil;
    NSString *canonicalBundleName = nil;
    NSString *legacyNeedle = nil;
    TFUtilPrepareTargetMatcher(bundlePathOrExecutableName, &canonicalBundlePrefix, &canonicalBundleName, &legacyNeedle);

    NSArray<NSNumber *> *matchedPIDs = TFUtilCollectMatchingPIDs(canonicalBundlePrefix, canonicalBundleName, legacyNeedle);
    if (matchedPIDs.count == 0) {
        return;
    }

    if (gracePeriod <= 0) {
        for (NSNumber *pidNumber in matchedPIDs) {
            kill((pid_t)pidNumber.intValue, SIGKILL);
        }
        return;
    }

    NSMutableArray<NSNumber *> *pendingPIDs = [NSMutableArray arrayWithCapacity:matchedPIDs.count];
    for (NSNumber *pidNumber in matchedPIDs) {
        pid_t pid = (pid_t)pidNumber.intValue;
        if (kill(pid, SIGTERM) == 0) {
            [pendingPIDs addObject:pidNumber];
        }
    }

    if (pendingPIDs.count == 0) {
        return;
    }

    const uint64_t graceNsec = (uint64_t)(gracePeriod * (double)NSEC_PER_SEC);
    const uint64_t startNsec = clock_gettime_nsec_np(CLOCK_UPTIME_RAW);
    const useconds_t pollIntervalUsec = 30 * 1000;

    while (pendingPIDs.count > 0) {
        NSMutableArray<NSNumber *> *stillAlive = [NSMutableArray arrayWithCapacity:pendingPIDs.count];
        for (NSNumber *pidNumber in pendingPIDs) {
            pid_t pid = (pid_t)pidNumber.intValue;
            if (kill(pid, 0) == 0 || errno != ESRCH) {
                [stillAlive addObject:pidNumber];
            }
        }
        pendingPIDs = stillAlive;

        if (pendingPIDs.count == 0) {
            return;
        }

        uint64_t elapsedNsec = clock_gettime_nsec_np(CLOCK_UPTIME_RAW) - startNsec;
        if (elapsedNsec >= graceNsec) {
            break;
        }

        uint64_t remainingUsec = (graceNsec - elapsedNsec) / 1000;
        if (remainingUsec == 0) {
            break;
        }
        usleep(remainingUsec < pollIntervalUsec ? (useconds_t)remainingUsec : pollIntervalUsec);
    }

    size_t maxArgSize = TFUtilMaximumArgumentSize();
    char *argBuffer = NULL;
    size_t argBufferCapacity = 0;

    for (NSNumber *pidNumber in pendingPIDs) {
        pid_t pid = (pid_t)pidNumber.intValue;
        @autoreleasepool {
            NSString *executablePath = TFUtilCopyExecutablePathForPID(pid, maxArgSize, &argBuffer, &argBufferCapacity);
            if (executablePath.length > 0 &&
                TFUtilExecutableMatchesTarget(executablePath, canonicalBundlePrefix, canonicalBundleName, legacyNeedle)) {
                kill(pid, SIGKILL);
            }
        }
    }

    free(argBuffer);
}

NSData * _Nullable TFZStdDecompressData(NSData * _Nonnull data) {
    if (data.length == 0) {
        return nil;
    }

    ZSTD_DStream *stream = ZSTD_createDStream();
    if (!stream) {
        return nil;
    }

    size_t initResult = ZSTD_initDStream(stream);
    if (ZSTD_isError(initResult)) {
        ZSTD_freeDStream(stream);
        return nil;
    }

    size_t chunkSize = ZSTD_DStreamOutSize();
    if (chunkSize == 0) {
        chunkSize = 1;
    }

    void *chunk = malloc(chunkSize);
    if (!chunk) {
        ZSTD_freeDStream(stream);
        return nil;
    }

    static const size_t kMaxZStdDecompressedSize = 512UL * 1024UL * 1024UL; // 512 MB

    NSMutableData *output = [NSMutableData data];
    ZSTD_inBuffer input = { .src = data.bytes, .size = data.length, .pos = 0 };
    size_t streamResult = 1;
    BOOL succeeded = YES;

    while (input.pos < input.size || streamResult != 0) {
        size_t previousPos = input.pos;
        ZSTD_outBuffer outBuffer = { .dst = chunk, .size = chunkSize, .pos = 0 };
        streamResult = ZSTD_decompressStream(stream, &outBuffer, &input);
        if (ZSTD_isError(streamResult)) {
            succeeded = NO;
            break;
        }

        if (outBuffer.pos > 0) {
            if (outBuffer.pos > kMaxZStdDecompressedSize || output.length > kMaxZStdDecompressedSize - outBuffer.pos) {
                succeeded = NO;
                break;
            }
            [output appendBytes:chunk length:outBuffer.pos];
        } else if (input.pos == previousPos) {
            if (streamResult != 0 || input.pos < input.size) {
                succeeded = NO;
            }
            break;
        }
    }

    free(chunk);
    ZSTD_freeDStream(stream);

    if (!succeeded) {
        return nil;
    }

    return output;
}

static NSString *TFGetMarketingVersion(void) {
    return @MARKETING_VERSION;
}

static NSString *TFGetCurrentProjectVersion(void) {
    return @CURRENT_PROJECT_VERSION;
}

NSString *TFGetDisplayVersion(void) {
    static NSString *displayVersion = nil;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        displayVersion = [NSString stringWithFormat:@"%@ (%@)", TFGetMarketingVersion(), TFGetCurrentProjectVersion()];
    });
    return displayVersion;
}

static BOOL TFUtilProcessHasArgument(pid_t pid, const char *markerUTF8, size_t maxArgSize, char **argBufferPtr, size_t *argBufferCapacityPtr) {
    if (!markerUTF8 || markerUTF8[0] == '\0') {
        return NO;
    }

    size_t argSize = maxArgSize;
    if (sysctl((int[]){CTL_KERN, KERN_PROCARGS2, pid, 0}, 3, NULL, &argSize, NULL, 0) < 0) {
        return NO;
    }
    if (argSize <= sizeof(int)) {
        return NO;
    }

    size_t neededCapacity = argSize + 1;
    if (*argBufferPtr == NULL || *argBufferCapacityPtr < neededCapacity) {
        char *resized = (char *)realloc(*argBufferPtr, neededCapacity);
        if (!resized) {
            return NO;
        }
        *argBufferPtr = resized;
        *argBufferCapacityPtr = neededCapacity;
    }

    bzero(*argBufferPtr, neededCapacity);
    if (sysctl((int[]){CTL_KERN, KERN_PROCARGS2, pid, 0}, 3, *argBufferPtr, &argSize, NULL, 0) < 0) {
        return NO;
    }
    if (argSize <= sizeof(int)) {
        return NO;
    }

    int argc = 0;
    memcpy(&argc, *argBufferPtr, sizeof(int));
    if (argc <= 0 || argc > 1024) {
        return NO;
    }

    char *cursor = (*argBufferPtr) + sizeof(int);
    char *end = (*argBufferPtr) + argSize;

    // Skip exec_path C string
    while (cursor < end && *cursor != '\0') {
        cursor++;
    }
    // Skip trailing NUL padding between exec_path and argv[0]
    while (cursor < end && *cursor == '\0') {
        cursor++;
    }

    for (int i = 0; i < argc && cursor < end; i++) {
        if (strcmp(cursor, markerUTF8) == 0) {
            return YES;
        }
        while (cursor < end && *cursor != '\0') {
            cursor++;
        }
        cursor++;
    }

    return NO;
}

NSArray<NSNumber *> * _Nonnull TFUtilFindDaemonPIDs(NSString * _Nonnull markerArgument) {
    const char *markerUTF8 = markerArgument.UTF8String;
    if (!markerUTF8 || markerUTF8[0] == '\0') {
        return @[];
    }

    size_t maxArgSize = TFUtilMaximumArgumentSize();
    size_t procInfoLength = 0;
    if (sysctl((int[]){CTL_KERN, KERN_PROC, KERN_PROC_ALL, 0}, 3, NULL, &procInfoLength, NULL, 0) < 0 || procInfoLength == 0) {
        return @[];
    }

    size_t allocLength = procInfoLength + (procInfoLength / 8) + sizeof(struct kinfo_proc) * 16;
    struct kinfo_proc *procInfo = (struct kinfo_proc *)calloc(1, allocLength);
    if (!procInfo) {
        return @[];
    }

    size_t actualLength = allocLength;
    if (sysctl((int[]){CTL_KERN, KERN_PROC, KERN_PROC_ALL, 0}, 3, procInfo, &actualLength, NULL, 0) < 0) {
        free(procInfo);
        return @[];
    }

    pid_t selfPID = getpid();
    NSMutableArray<NSNumber *> *matched = [NSMutableArray array];
    char *argBuffer = NULL;
    size_t argBufferCapacity = 0;
    int procCount = (int)(actualLength / sizeof(struct kinfo_proc));

    for (int i = 0; i < procCount; i++) {
        pid_t pid = procInfo[i].kp_proc.p_pid;
        if (pid <= 1 || pid == selfPID) {
            continue;
        }
        // Ignore zombie processes
        if (procInfo[i].kp_proc.p_stat == SZOMB) {
            continue;
        }
        if (TFUtilProcessHasArgument(pid, markerUTF8, maxArgSize, &argBuffer, &argBufferCapacity)) {
            [matched addObject:@(pid)];
        }
    }

    free(argBuffer);
    free(procInfo);
    return matched;
}

static void TFUtilReapDetachedChildAsync(pid_t childPID) {
    if (childPID <= 0) {
        return;
    }

    static dispatch_queue_t reaperQueue = nil;
    static NSMutableSet *activeSources = nil;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        reaperQueue = dispatch_queue_create("wiki.qaq.TrollFools.daemonReaper", DISPATCH_QUEUE_SERIAL);
        activeSources = [NSMutableSet set];
    });

    dispatch_async(reaperQueue, ^{
        int status = 0;
        pid_t reaped = waitpid(childPID, &status, WNOHANG);
        if (reaped == childPID || (reaped == -1 && errno == ECHILD)) {
            return;
        }

        dispatch_source_t source = dispatch_source_create(
            DISPATCH_SOURCE_TYPE_PROC,
            (uintptr_t)childPID,
            DISPATCH_PROC_EXIT,
            reaperQueue
        );
        if (!source) {
            return;
        }

        [activeSources addObject:source];

        dispatch_source_set_event_handler(source, ^{
            int exitStatus = 0;
            while (waitpid(childPID, &exitStatus, WNOHANG) == -1 && errno == EINTR) {
            }
            dispatch_source_cancel(source);
        });
        dispatch_source_set_cancel_handler(source, ^{
            [activeSources removeObject:source];
        });

        dispatch_resume(source);

        pid_t postReaped = waitpid(childPID, &status, WNOHANG);
        if (postReaped == childPID || (postReaped == -1 && errno == ECHILD)) {
            dispatch_source_cancel(source);
        }
    });
}

pid_t TFUtilSpawnDetachedDaemon(NSString * _Nonnull executablePath, NSArray<NSString *> * _Nonnull arguments) {
    const char *execCString = executablePath.fileSystemRepresentation;
    if (!execCString || execCString[0] == '\0') {
        return -1;
    }

    NSUInteger argCount = arguments.count;
    char **argv = (char **)calloc(argCount + 2, sizeof(char *));
    if (!argv) {
        return -1;
    }
    argv[0] = strdup(execCString);
    for (NSUInteger i = 0; i < argCount; i++) {
        argv[i + 1] = strdup(arguments[i].UTF8String ?: "");
    }
    argv[argCount + 1] = NULL;

    // Build clean environment inheriting parent env + DISABLE_TWEAKS=1
    NSMutableDictionary<NSString *, NSString *> *envDict = [NSMutableDictionary dictionary];
    if (environ != NULL) {
        for (char **e = environ; *e != NULL; e++) {
            NSString *entry = [NSString stringWithUTF8String:*e];
            NSRange eq = [entry rangeOfString:@"="];
            if (eq.location != NSNotFound && eq.location > 0) {
                NSString *key = [entry substringToIndex:eq.location];
                NSString *val = [entry substringFromIndex:eq.location + 1];
                envDict[key] = val;
            }
        }
    }
    envDict[@"DISABLE_TWEAKS"] = @"1";

    NSUInteger envCount = envDict.count;
    char **envp = (char **)calloc(envCount + 1, sizeof(char *));
    if (!envp) {
        for (NSUInteger i = 0; i <= argCount; i++) {
            free(argv[i]);
        }
        free(argv);
        return -1;
    }
    NSUInteger envIdx = 0;
    for (NSString *key in envDict) {
        NSString *pair = [NSString stringWithFormat:@"%@=%@", key, envDict[key]];
        envp[envIdx++] = strdup(pair.UTF8String ?: "");
    }
    envp[envCount] = NULL;

    posix_spawn_file_actions_t fileActions;
    posix_spawn_file_actions_init(&fileActions);
    posix_spawn_file_actions_addopen(&fileActions, STDIN_FILENO, "/dev/null", O_RDONLY, 0);
    posix_spawn_file_actions_addopen(&fileActions, STDOUT_FILENO, "/dev/null", O_WRONLY, 0);
    posix_spawn_file_actions_addopen(&fileActions, STDERR_FILENO, "/dev/null", O_WRONLY, 0);

    posix_spawnattr_t attrs;
    posix_spawnattr_init(&attrs);
    short flags = POSIX_SPAWN_SETSID | POSIX_SPAWN_CLOEXEC_DEFAULT;
    posix_spawnattr_setflags(&attrs, flags);

    pid_t childPID = -1;
    int rc = posix_spawn(&childPID, execCString, &fileActions, &attrs, argv, envp);
    if (rc != 0) {
        // Retry without POSIX_SPAWN_SETSID if kernel/entitlement rejects the flag; daemon also calls setsid() itself.
        posix_spawnattr_setflags(&attrs, POSIX_SPAWN_CLOEXEC_DEFAULT);
        rc = posix_spawn(&childPID, execCString, &fileActions, &attrs, argv, envp);
        if (rc != 0) {
            childPID = -1;
        }
    }

    posix_spawnattr_destroy(&attrs);
    posix_spawn_file_actions_destroy(&fileActions);

    for (NSUInteger i = 0; i <= argCount; i++) {
        free(argv[i]);
    }
    free(argv);

    for (NSUInteger i = 0; i < envCount; i++) {
        free(envp[i]);
    }
    free(envp);

    if (childPID > 0) {
        TFUtilReapDetachedChildAsync(childPID);
    }

    return childPID;
}

void TFUtilConfigureLowPowerDaemonMemoryLimit(int32_t highWaterMarkMB) {
    typedef int (*memorystatus_control_fn)(uint32_t command, int32_t pid, uint32_t flags, void *buffer, size_t buffersize);
    static const uint32_t kMemoryStatusCmdSetJetsamHighWaterMark = 5;
    if (highWaterMarkMB <= 0) {
        return;
    }
    memorystatus_control_fn fn = (memorystatus_control_fn)dlsym(RTLD_DEFAULT, "memorystatus_control");
    if (fn != NULL) {
        (void)fn(kMemoryStatusCmdSetJetsamHighWaterMark, getpid(), (uint32_t)highWaterMarkMB, NULL, 0);
    }
}
