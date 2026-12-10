//
//  CitiesViewController.swift
//  rain
//
//  The photo scenes as pages: swipe between the cities (on tvOS, swipe on the remote).
//  The app opens on the city last shown. A tap shows the navigation bar, with the city's
//  name and the Settings button; another tap hides it. On tvOS, the settings are the sidebar
//  of the split view this sits in (see SceneDelegate): a click shows it over the city, which
//  goes on raining behind it, and Menu hides it.
//

import UIKit
import SwiftUI

final class CitiesViewController: UIViewController {

    static let cities = RainScene.allCases.filter { $0.photoCity != nil }

    private let pages = UIPageViewController(transitionStyle: .scroll, navigationOrientation: .horizontal)
    private var current: RainScene
    #if os(tvOS)
    private var selectPress: UITapGestureRecognizer?
    private var swipes: [UISwipeGestureRecognizer] = []
    private var isSidebarShown = false

    /// The split view's sidebar, titled with the city.
    private(set) lazy var settings: UIHostingController<SettingsView> = {
        let settings = UIHostingController(rootView: settingsView())
        settings.title = current.title
        // Menu hides the sidebar: it only gets the press while the focus is on its rows; with the
        // sidebar hidden, Menu leaves the app as usual
        let menu = UITapGestureRecognizer(target: self, action: #selector(hideSettings))
        menu.allowedPressTypes = [NSNumber(value: UIPress.PressType.menu.rawValue)]
        settings.view.addGestureRecognizer(menu)
        return settings
    }()
    #endif

    init() {
        // the last city shown is kept as the scene (on the Mac, it is the one chosen in Options)
        let last = RainOptions.scene
        current = Self.cities.contains(last) ? last : Self.cities[0]
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .black
        title = current.title
        #if os(iOS)
        navigationItem.rightBarButtonItem = UIBarButtonItem(image: UIImage(systemName: "gearshape"), style: .plain,
                                                            target: self, action: #selector(showSettings))
        #endif

        pages.dataSource = self
        pages.delegate = self
        pages.setViewControllers([CityViewController(scene: current)], direction: .forward, animated: false)
        addChild(pages)
        pages.view.frame = view.bounds
        pages.view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        view.addSubview(pages.view)
        pages.didMove(toParent: self)

        #if os(tvOS)
        let tap = UITapGestureRecognizer(target: self, action: #selector(showSettings))
        tap.allowedPressTypes = [NSNumber(value: UIPress.PressType.select.rawValue)]
        // the remote's swipes turn the pages (the page controller's own scrolling is for touch)
        for direction in [UISwipeGestureRecognizer.Direction.left, .right] {
            let swipe = UISwipeGestureRecognizer(target: self, action: #selector(swiped(_:)))
            swipe.direction = direction
            view.addGestureRecognizer(swipe)
            swipes.append(swipe)
        }
        selectPress = tap
        #else
        let tap = UITapGestureRecognizer(target: self, action: #selector(toggleBar))
        #endif
        view.addGestureRecognizer(tap)

        NotificationCenter.default.addObserver(self, selector: #selector(updateSound), name: UIScene.didActivateNotification, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(updateSound), name: UIScene.didEnterBackgroundNotification, object: nil)
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        updateSound()
    }

    #if os(tvOS)
    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        // the split view puts the city in a navigation controller: its bar stays hidden (the title is the sidebar's)
        navigationController?.setNavigationBarHidden(true, animated: false)
    }
    #endif

    #if os(iOS)
    override var prefersStatusBarHidden: Bool { navigationController?.isNavigationBarHidden ?? true }
    override var prefersHomeIndicatorAutoHidden: Bool { navigationController?.isNavigationBarHidden ?? true }
    override var preferredStatusBarUpdateAnimation: UIStatusBarAnimation { .fade }
    #endif

    #if os(iOS)
    @objc private func toggleBar() {
        guard let navigation = navigationController else { return }
        navigation.setNavigationBarHidden(!navigation.isNavigationBarHidden, animated: true)
        UIView.animate(withDuration: 0.25) {
            self.setNeedsStatusBarAppearanceUpdate()
            self.setNeedsUpdateOfHomeIndicatorAutoHidden()
        }
    }
    #endif

    #if os(tvOS)
    @objc private func swiped(_ swipe: UISwipeGestureRecognizer) {
        turnPage(forward: swipe.direction == .left)
    }

    /// A click on the remote's left or right edge turns the page too (not while the sidebar is
    /// open: there the arrows move between the settings).
    override func pressesEnded(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
        if !isSidebarShown, let press = presses.first(where: { $0.type == .leftArrow || $0.type == .rightArrow }) {
            turnPage(forward: press.type == .rightArrow)
        } else {
            super.pressesEnded(presses, with: event)
        }
    }

    private func turnPage(forward: Bool) {
        let index = Self.cities.firstIndex(of: current)!
        let next = forward ? index + 1 : index - 1
        guard Self.cities.indices.contains(next) else { return }
        pages.setViewControllers([CityViewController(scene: Self.cities[next])],
                                 direction: forward ? .forward : .reverse, animated: true)
        show(Self.cities[next])
    }
    #endif

    /// Goes straight to a city (from a link), closing the settings.
    func open(_ city: RainScene) {
        #if os(tvOS)
        if isSidebarShown { hideSettings() }
        #else
        if presentedViewController != nil { dismiss(animated: false) }
        #endif
        guard city != current, let from = Self.cities.firstIndex(of: current), let to = Self.cities.firstIndex(of: city) else { return }
        pages.setViewControllers([CityViewController(scene: city)], direction: to > from ? .forward : .reverse, animated: false)
        show(city)
    }

    private func show(_ city: RainScene) {
        current = city
        title = city.title
        RainOptions.scene = city
        #if os(tvOS)
        // a page turn can finish after the sidebar opened (a click mid-swipe): keep it in step
        settings.rootView = settingsView()
        settings.title = city.title
        #endif
    }

    // MARK: - Settings

    @objc private func showSettings() {
        #if os(iOS)
        let settings = UIHostingController(rootView: settingsView())
        settings.modalPresentationStyle = .formSheet
        present(settings, animated: true)
        #else
        setSidebarShown(true)
        splitViewController?.show(.primary)
        #endif
    }

    private func settingsView() -> SettingsView {
        SettingsView(city: current,
                     onChange: { [weak self] key in self?.optionChanged(key) },
                     onDone: { [weak self] in self?.dismiss(animated: true) })
    }

    #if os(tvOS)
    @objc private func hideSettings() {
        setSidebarShown(false)
        splitViewController?.hide(.primary)
    }
    #endif

    private func optionChanged(_ key: String) {
        for case let page as CityViewController in pages.viewControllers ?? [] { page.applyOptions() }
        if key == RainOptionKey.heavyRain || key == RainOptionKey.sound { updateSound() }
    }

    /// The rain is heard while the app is in the foreground and "Sound" is on.
    @objc private func updateSound() {
        let foreground = view.window?.windowScene.map { $0.activationState != .background } ?? false
        RainSound.shared.update(playing: RainOptions.sound && foreground, heavy: RainOptions.heavyRain)
    }
}

extension CitiesViewController: UIPageViewControllerDataSource, UIPageViewControllerDelegate {

    private func city(_ page: UIViewController, by offset: Int) -> UIViewController? {
        guard let page = page as? CityViewController, let index = Self.cities.firstIndex(of: page.scene),
              Self.cities.indices.contains(index + offset) else { return nil }
        return CityViewController(scene: Self.cities[index + offset])
    }

    func pageViewController(_ pageViewController: UIPageViewController, viewControllerBefore viewController: UIViewController) -> UIViewController? {
        city(viewController, by: -1)
    }

    func pageViewController(_ pageViewController: UIPageViewController, viewControllerAfter viewController: UIViewController) -> UIViewController? {
        city(viewController, by: 1)
    }

    func pageViewController(_ pageViewController: UIPageViewController, didFinishAnimating finished: Bool,
                            previousViewControllers: [UIViewController], transitionCompleted completed: Bool) {
        guard completed, let page = pageViewController.viewControllers?.first as? CityViewController else { return }
        show(page.scene)
    }
}

#if os(tvOS)
extension CitiesViewController: UISplitViewControllerDelegate {

    /// While the sidebar is shown, Select and the arrows are its own (the city behind takes no
    /// focus, and turns no pages). Also told directly by show/hideSettings.
    func splitViewController(_ svc: UISplitViewController, willShow column: UISplitViewController.Column) {
        if column == .primary { setSidebarShown(true) }
    }

    func splitViewController(_ svc: UISplitViewController, willHide column: UISplitViewController.Column) {
        if column == .primary { setSidebarShown(false) }
    }

    fileprivate func setSidebarShown(_ shown: Bool) {
        isSidebarShown = shown
        pages.view.isUserInteractionEnabled = !shown
        selectPress?.isEnabled = !shown
        swipes.forEach { $0.isEnabled = !shown }
    }
}
#endif
