//
//  Use this file to import your target's public headers that you would like to expose to Swift.
//

#import "LSApplicationProxy.h"
#import "LSApplicationWorkspace.h"
#import "StripedTextTableViewController.h"

#import <UIKit/UIKit.h>

FOUNDATION_EXTERN NSString *TFGetDisplayVersion(void);
/// Pass the target `.app` bundle path, or a legacy executable name (`WeChat` → `/WeChat.app/WeChat`).
FOUNDATION_EXTERN void TFUtilKillAll(NSString *bundlePathOrExecutableName, BOOL softly);
/// Sends SIGTERM to matching processes, polls until they exit (up to `gracePeriod`), then sends SIGKILL to survivors.
FOUNDATION_EXTERN void TFUtilTerminateProcesses(NSString *bundlePathOrExecutableName, NSTimeInterval gracePeriod);
FOUNDATION_EXTERN NSData * _Nullable TFZStdDecompressData(NSData * _Nonnull data);

/// Returns PIDs of running processes whose argv contains `markerArgument` (excluding current process).
FOUNDATION_EXTERN NSArray<NSNumber *> * _Nonnull TFUtilFindDaemonPIDs(NSString * _Nonnull markerArgument);
/// Spawns a detached background daemon running as the current user (mobile) with stdio redirected to `/dev/null`.
/// Returns the spawned child PID (> 0) on success, or `-1` on failure.
FOUNDATION_EXTERN pid_t TFUtilSpawnDetachedDaemon(NSString * _Nonnull executablePath, NSArray<NSString *> * _Nonnull arguments);
/// Best-effort Jetsam high-water mark adjustment (in MB) for the lightweight background daemon.
FOUNDATION_EXTERN void TFUtilConfigureLowPowerDaemonMemoryLimit(int32_t highWaterMarkMB);

@interface UIImage (Private)
+ (instancetype)_applicationIconImageForBundleIdentifier:(NSString *)bundleIdentifier 
                                                  format:(int)format
                                                   scale:(CGFloat)scale;
@end
