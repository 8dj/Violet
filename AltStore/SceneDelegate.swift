//
//  SceneDelegate.swift
//  AltStore
//
//  Created by Riley Testut on 7/6/20.
//  Copyright © 2020 Riley Testut. All rights reserved.
//

@preconcurrency import UIKit
import LocalAuthentication


final class SceneDelegate: UIResponder, UIWindowSceneDelegate
{
    var window: UIWindow?
    private var shield: UIWindow?
    private var unlocking = false
    private var prompted = false

    private func protect() {
        guard UserDefaults.standard.bool(forKey: "violet.lock"), shield == nil,
              let scene = window?.windowScene else { return }
        let overlay = UIWindow(windowScene: scene)
        overlay.windowLevel = .alert + 1
        let controller = UIViewController()
        controller.view.backgroundColor = .systemBackground
        let button = UIButton(configuration: .filled(), primaryAction: UIAction(title: "Unlock Violet") { [weak self] _ in self?.unlock() })
        button.translatesAutoresizingMaskIntoConstraints = false
        controller.view.addSubview(button)
        NSLayoutConstraint.activate([button.centerXAnchor.constraint(equalTo: controller.view.centerXAnchor),
                                     button.centerYAnchor.constraint(equalTo: controller.view.centerYAnchor)])
        overlay.rootViewController = controller
        shield = overlay
        prompted = false
        window?.endEditing(true)
        overlay.makeKeyAndVisible()
    }

    private func unlock() {
        guard !unlocking, shield != nil else { return }
        let context = LAContext()
        var problem: NSError?
        if !context.canEvaluatePolicy(.deviceOwnerAuthentication, error: &problem), problem?.code == LAError.passcodeNotSet.rawValue {
            // Without a device passcode nothing can unlock Violet. Removing one already requires knowing it.
            UserDefaults.standard.set(false, forKey: "violet.lock")
            removeShield()
            return
        }
        unlocking = true
        Task { @MainActor in
            defer { unlocking = false }
            guard (try? await context.evaluatePolicy(.deviceOwnerAuthentication, localizedReason: "Unlock Violet")) == true,
                  window?.windowScene?.activationState != .background else { return }
            removeShield()
        }
    }

    private func removeShield() {
        shield?.isHidden = true
        shield = nil
        window?.makeKey()
    }

    func scene(_ scene: UIScene, willConnectTo session: UISceneSession, options connectionOptions: UIScene.ConnectionOptions)
    {
        debugLog("[SceneDelegate] scene(willConnectTo:) invoked")
        // Use this method to optionally configure and attach the UIWindow `window` to the provided UIWindowScene `scene`.
        // If using a storyboard, the `window` property will automatically be initialized and attached to the scene.
        // This delegate does not imply the connecting scene or session are new (see `application:configurationForConnectingSceneSession` instead).
        guard let _ = (scene as? UIWindowScene) else { return }
        
        #if os(iOS)
        VioletBrand.apply()
        #endif
        protect()
        if let context = connectionOptions.urlContexts.first
        {
            URLHandler.shared.handle(context.url)
        }
    }

    func sceneWillEnterForeground(_ scene: UIScene)
    {
        // Called as the scene transitions from the foreground to the background.
        // Use this method to undo the changes made on entering the background.
        
        // applicationWillEnterForeground is _not_ called when launching app,
        // whereas sceneWillEnterForeground _is_ called when launching.
        // As a result, DatabaseManager might not be started yet, so just return if it isn't
        // (since all these methods are called separately during app startup).
        guard DatabaseManager.shared.isStarted else { return }
        
        Task {
            await AppManager.shared.reconcileInstalledApps()
            await WidgetDataManager.publishCurrentInstalledAppsIfNeeded(in: DatabaseManager.shared.viewContext)
        }
    }

    func sceneDidBecomeActive(_ scene: UIScene)
    {
        // Ask once. Cancelling leaves the Unlock button instead of asking again.
        if !prompted { prompted = true; unlock() }
        debugLog("[SceneDelegate] sceneDidBecomeActive() invoked")
        defer {
            // dump sidebackup logs if any
            Task.detached { await AppDelegate.dumpSideBackupLogsIfNeeded() }
        }
        
        if DatabaseManager.shared.isStarted {
            Task {
                await WidgetDataManager.publishCurrentInstalledAppsIfNeeded(in: DatabaseManager.shared.viewContext)
            }
        }
    }

    func sceneDidEnterBackground(_ scene: UIScene)
    {
        // Called as the scene transitions from the foreground to the background.
        // Use this method to save data, release shared resources, and store enough scene-specific state information
        // to restore the scene back to its current state.
        
        protect()
        guard UIApplication.shared.applicationState == .background else { return }
        
        // Make sure to update AppDelegate.applicationDidEnterBackground() as well.

        guard let oneMonthAgo = Calendar.current.date(byAdding: .month, value: -1, to: Date()) else { return }
        
        let midnightOneMonthAgo = Calendar.current.startOfDay(for: oneMonthAgo)
        Task.detached(priority: .background) {
            do
            {
                try await DatabaseManager.shared.purgeLoggedErrors(before: midnightOneMonthAgo)
            }
            catch
            {
                debugLog("[SideStore] Failed to purge logged errors before \(midnightOneMonthAgo). \(error)")
            }
        }
        
    }
    
    func scene(_ scene: UIScene, openURLContexts URLContexts: Set<UIOpenURLContext>)
    {
        guard let context = URLContexts.first else { return }
        debugLog("[SceneDelegate] scene(_:openURLContexts:) called with URL: \(context.url)")
        URLHandler.shared.handle(context.url)
    }
}


