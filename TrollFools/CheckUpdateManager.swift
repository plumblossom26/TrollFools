//
//  CheckUpdateManager.swift
//  TRApp
//
//  Created by 82Flex on 2024/11/9.
//

import Combine
import DpkgVersion
import Foundation
import UIKit

private let TTAAGG = "CheckUpdateManager"

/// 统一叫做 CheckUpdate
/// 不要用 Upgrade/Updates/CheckForUpdates/UpdateCheck
final class CheckUpdateManager {
    // MARK: - Singleton

    static let shared = CheckUpdateManager()

    // MARK: - Data Models

    struct LatestVersion: Codable {
        let tagName: String // "3.5.4-3287"
        let tipaAssetURLString: String
        let versionString: String // "3.5.4"
        let buildVersionString: String // "3287"

        var compareKey: String {
            [versionString, buildVersionString].joined(separator: "-")
        }
    }

    // MARK: - Published Properties

    let latestVersionSubject = CurrentValueSubject<LatestVersion?, Never>(nil)

    // MARK: - Private Storage Properties

    @CodableStorage(key: "ApplicationLastCheckUpdateAt", defaultValue: Date(timeIntervalSince1970: 0))
    private var lastCheckUpdateAt: Date {
        didSet {
            if lastCheckUpdateAt != oldValue {
                print("\(TTAAGG) : Check update at: \(lastCheckUpdateAt)")
            }
        }
    }

    @CodableStorage(key: "ApplicationLastCheckUpdateResult", defaultValue: nil)
    private var lastCheckUpdateResult: LatestVersion? {
        didSet {
            latestVersionSubject.send(lastCheckUpdateResult)
            if let lastCheckUpdateResult {
                print("\(TTAAGG) : Latest version: \(String(describing: lastCheckUpdateResult))")
            }
        }
    }

    @CodableStorage(key: "ApplicationBlockUpgradeAlertUntil", defaultValue: Date(timeIntervalSince1970: 0))
    private var blockCheckUpdateAlertUntil: Date {
        didSet {
            if blockCheckUpdateAlertUntil != oldValue {
                print("\(TTAAGG) : Block check update alert until: \(blockCheckUpdateAlertUntil)")
            }
        }
    }

    private var lastFailedCheckAt: Date?
    private var isCheckingUpdate: Bool = false
    private var pendingCompletions: [(LatestVersion?, Error?) -> Void] = []

    // MARK: - Public Properties

    /// 是否应该弹出更新提醒
    var shouldPopCheckUpdateAlert: Bool {
        blockCheckUpdateAlertUntil < Date()
    }

    /// 是否有新版本可用
    var isNewVersionAvailable: Bool {
        guard let lastCheckUpdateResult else {
            return false
        }
        return isVersionNewer(lastCheckUpdateResult)
    }

    // MARK: - Initialization

    private init() {
        latestVersionSubject.send(lastCheckUpdateResult)
        let trollStore = checkTrollStoreAvailability()
        print("\(TTAAGG) : TrollStore availability: \(trollStore)")
    }

    // MARK: - Public Methods

    /// 延迟更新提醒一周
    func delayCheckUpdateAlert() {
        blockCheckUpdateAlertUntil = Date(timeIntervalSinceNow: Constants.updateManagerAlertDelayDuration)
    }

    /// 如果需要的话检查更新
    /// - Parameter completion: 完成回调
    func checkUpdateIfNeeded(completion: ((LatestVersion?, Error?) -> Void)? = nil) {
        let perform = { [weak self] in
            guard let self else {
                completion?(nil, nil)
                return
            }

            if self.isCheckingUpdate {
                if let completion {
                    self.pendingCompletions.append(completion)
                }
                return
            }

            guard self.isCheckUpdateNeeded else {
                print("\(TTAAGG) : Check update is not needed.")
                if self.isNewVersionAvailable {
                    completion?(self.lastCheckUpdateResult, nil)
                } else {
                    completion?(nil, nil)
                }
                return
            }

            self.isCheckingUpdate = true
            if let completion {
                self.pendingCompletions.append(completion)
            }
            self.performUpdateCheck()
        }

        if Thread.isMainThread {
            perform()
        } else {
            DispatchQueue.main.async(execute: perform)
        }
    }

    /// 执行升级
    func executeUpgrade() {
        guard isNewVersionAvailable else { return }

        guard let upstreamProductURLString = lastCheckUpdateResult?.tipaAssetURLString,
              let upstreamProductURL = URL(string: upstreamProductURLString)
        else {
            return
        }

        var installComponents = URLComponents(string: Constants.trollStoreInstallURLScheme)
        installComponents?.queryItems = [
            URLQueryItem(name: "url", value: upstreamProductURLString),
        ]
        let installURL = installComponents?.url

        if let installURL,
           UIApplication.shared.canOpenURL(installURL),
           checkTrollStoreAvailability()
        {
            UIApplication.shared.open(installURL)
        } else {
            UIApplication.shared.open(upstreamProductURL)
        }
    }

    // MARK: - Private Properties

    /// 是否需要检查更新
    private var isCheckUpdateNeeded: Bool {
        let now = Date()

        // Short backoff after a failed request so transient offline errors do not lock out retries for 2 hours.
        if let lastFailedCheckAt,
           abs(now.timeIntervalSince(lastFailedCheckAt)) <= Constants.updateManagerRetryInterval
        {
            return false
        }

        let intervalSinceLastSuccess = now.timeIntervalSince(lastCheckUpdateAt)

        // 允许检查：自上次成功检查以来已经过去了 2 小时
        if abs(intervalSinceLastSuccess) > Constants.updateManagerCheckInterval {
            return true
        }

        // 允许检查：若尚无缓存版本信息，且距离上次检查已过重试间隔
        if abs(intervalSinceLastSuccess) > Constants.updateManagerRetryInterval, lastCheckUpdateResult == nil {
            return true
        }

        return false
    }

    /// 当前版本比较键
    private var currentVersionCompareKey: String {
        // eg: "1.0-1"
        [Constants.gAppVersion, Constants.gAppBuildVersion].joined(separator: "-")
    }

    private func isVersionNewer(_ version: LatestVersion) -> Bool {
        Version.compare(version.compareKey, currentVersionCompareKey) > 0
    }

    // MARK: - Private Methods

    /// 执行更新检查
    private func performUpdateCheck() {
        let request = URLRequest(
            url: Constants.gUpdateCheckEndpoint,
            cachePolicy: .reloadIgnoringLocalAndRemoteCacheData
        )

        URLSession.shared.dataTask(with: request) { [weak self] jsonData, response, error in
            self?.handleUpdateCheckResponse(jsonData: jsonData, response: response, error: error)
        }.resume()
    }

    /// 处理更新检查响应
    private func handleUpdateCheckResponse(jsonData: Data?, response: URLResponse?, error: Error?) {
        if let error {
            print("\(TTAAGG) : Check update failed: \(error)")
            finishUpdateCheck(latestVersion: nil, succeeded: false, error: error)
            return
        }

        guard let httpResponse = response as? HTTPURLResponse, httpResponse.statusCode == 200 else {
            let statusCode = (response as? HTTPURLResponse)?.statusCode ?? -1
            print("\(TTAAGG) : Check update failed: HTTP status \(statusCode).")
            let statusError = NSError(
                domain: Constants.gErrorDomain,
                code: statusCode,
                userInfo: [NSLocalizedDescriptionKey: "HTTP \(statusCode)"]
            )
            finishUpdateCheck(latestVersion: nil, succeeded: false, error: statusError)
            return
        }

        guard let jsonData else {
            print("\(TTAAGG) : Check update failed: No response data.")
            finishUpdateCheck(latestVersion: nil, succeeded: false, error: nil)
            return
        }

        guard let versionList = try? JSONSerialization.jsonObject(with: jsonData) as? [[String: Any]] else {
            print("\(TTAAGG) : Check update failed: Invalid response data.")
            finishUpdateCheck(latestVersion: nil, succeeded: false, error: nil)
            return
        }

        let latestVersion = parseLatestVersion(from: versionList)
        finishUpdateCheck(latestVersion: latestVersion, succeeded: true, error: nil)
    }

    private func finishUpdateCheck(latestVersion: LatestVersion?, succeeded: Bool, error: Error?) {
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.isCheckingUpdate = false
            let completions = self.pendingCompletions
            self.pendingCompletions.removeAll()

            guard succeeded else {
                self.lastFailedCheckAt = Date()
                completions.forEach { $0(nil, error) }
                return
            }

            self.lastFailedCheckAt = nil
            self.lastCheckUpdateAt = Date()

            if let latestVersion {
                self.lastCheckUpdateResult = latestVersion
                if self.isVersionNewer(latestVersion) {
                    completions.forEach { $0(latestVersion, nil) }
                } else {
                    print("\(TTAAGG) : No new version available. Current version is up to date.")
                    completions.forEach { $0(nil, nil) }
                }
            } else {
                print("\(TTAAGG) : Check update failed: No available version.")
                completions.forEach { $0(nil, nil) }
            }
        }
    }

    /// 解析最新版本信息
    /// - Parameter versionList: 版本列表
    /// - Returns: 最新版本信息
    private func parseLatestVersion(from versionList: [[String: Any]]) -> LatestVersion? {
        var bestVersion: LatestVersion?

        for versionDict in versionList {
            // 跳过预发布版本
            if let prerelease = versionDict["prerelease"] as? Bool, prerelease {
                continue
            }

            guard var tagName = versionDict["tag_name"] as? String else {
                continue
            }

            // 移除版本号前缀 "v"
            if tagName.hasPrefix("v") {
                tagName.removeFirst()
            }

            // 查找 .tipa 文件
            guard let packageURLString = findTipaAssetURL(in: versionDict),
                  let candidate = createLatestVersion(tagName: tagName, packageURLString: packageURLString)
            else {
                continue
            }

            if let currentBest = bestVersion {
                if Version.compare(candidate.compareKey, currentBest.compareKey) > 0 {
                    bestVersion = candidate
                }
            } else {
                bestVersion = candidate
            }
        }

        return bestVersion
    }

    /// 在版本字典中查找 .tipa 文件的下载链接
    /// - Parameter versionDict: 版本字典
    /// - Returns: .tipa 文件的下载链接
    private func findTipaAssetURL(in versionDict: [String: Any]) -> String? {
        guard let assetList = versionDict["assets"] as? [[String: Any]] else {
            return nil
        }

        for assetDict in assetList {
            guard let assetName = assetDict["name"] as? String,
                  assetName.hasSuffix("tipa"),
                  let downloadURLString = assetDict["browser_download_url"] as? String
            else {
                continue
            }
            return downloadURLString
        }

        return nil
    }

    /// 创建最新版本对象
    /// - Parameters:
    ///   - tagName: 标签名
    ///   - packageURLString: 包下载链接
    /// - Returns: 最新版本对象
    private func createLatestVersion(tagName: String, packageURLString: String) -> LatestVersion? {
        var latestTagComponents = tagName.components(separatedBy: "-")
        if latestTagComponents.count == 1 {
            latestTagComponents.append("1")
        }

        guard let latestVersionString = latestTagComponents.first,
              let latestVersionBuild = latestTagComponents.last,
              !latestVersionString.isEmpty,
              !latestVersionBuild.isEmpty
        else {
            print("\(TTAAGG) : Check update failed: Invalid version.")
            return nil
        }

        return LatestVersion(
            tagName: tagName,
            tipaAssetURLString: packageURLString,
            versionString: latestVersionString,
            buildVersionString: latestVersionBuild
        )
    }

    /// 检查 TrollStore 可用性
    /// - Returns: TrollStore 是否可用
    private func checkTrollStoreAvailability() -> Bool {
        guard let applicationProxy = LSApplicationProxy(forIdentifier: Constants.trollStoreIdentifier),
              applicationProxy.isInstalled(),
              let bundleURL = applicationProxy.bundleURL(),
              let appBundle = Bundle(url: bundleURL),
              let urlTypes = appBundle.object(forInfoDictionaryKey: "CFBundleURLTypes") as? [[String: Any]],
              !urlTypes.isEmpty
        else {
            return false
        }

        return true
    }
}
