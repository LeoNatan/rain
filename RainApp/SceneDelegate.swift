//
//  SceneDelegate.swift
//  rain
//
//  One window: the cities, in a navigation controller whose bar stays hidden until the
//  scene is tapped. On tvOS, the cities are the secondary column of a split view whose
//  sidebar, hidden until a click, holds the settings. The screen stays on while the app is
//  in front, like a screen saver. A cityrain://city/<scene> link (the top shelf's, on Apple TV)
//  opens the app on that city.
//

import UIKit

final class SceneDelegate: UIResponder, UIWindowSceneDelegate {

    var window: UIWindow?
    private var cities: CitiesViewController?

    func scene(_ scene: UIScene, willConnectTo session: UISceneSession, options connectionOptions: UIScene.ConnectionOptions) {
        guard let windowScene = scene as? UIWindowScene else { return }
        // opened from a link: start on its city (the app opens on the scene last shown)
        if let city = connectionOptions.urlContexts.lazy.compactMap({ Self.city(in: $0.url) }).first {
            RainOptions.scene = city
        }
        let cities = CitiesViewController()
        self.cities = cities
        let window = UIWindow(windowScene: windowScene)
        window.overrideUserInterfaceStyle = .dark
        window.backgroundColor = .black
        #if os(tvOS)
        let split = UISplitViewController(style: .doubleColumn)
        split.setViewController(cities.settings, for: .primary)
        split.setViewController(cities, for: .secondary)
        split.preferredSplitBehavior = .overlay     // over the city, which keeps the whole screen
        split.preferredDisplayMode = .secondaryOnly
        split.delegate = cities
        window.rootViewController = split
        #else
        let navigation = UINavigationController(rootViewController: cities)
        navigation.setNavigationBarHidden(true, animated: false)
        window.rootViewController = navigation
        #endif
        window.makeKeyAndVisible()
        self.window = window
    }

    func scene(_ scene: UIScene, openURLContexts URLContexts: Set<UIOpenURLContext>) {
        if let city = URLContexts.lazy.compactMap({ Self.city(in: $0.url) }).first {
            cities?.open(city)
        }
    }

    /// The city a cityrain://city/<scene> link names, if it is one of the photo cities.
    private static func city(in url: URL) -> RainScene? {
        guard url.scheme == "cityrain", url.host() == "city",
              let city = RainScene(rawValue: url.lastPathComponent),
              CitiesViewController.cities.contains(city) else { return nil }
        return city
    }

    func sceneDidBecomeActive(_ scene: UIScene) {
        UIApplication.shared.isIdleTimerDisabled = true
    }

    func sceneWillResignActive(_ scene: UIScene) {
        UIApplication.shared.isIdleTimerDisabled = false
    }
}
