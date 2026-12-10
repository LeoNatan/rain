//
//  ContentProvider.swift
//  RainTopShelf
//
//  The top shelf on Apple TV: a full-screen carousel with a page per city, its photograph
//  behind the home screen. Play opens the app on that city, through the app's
//  cityrain://city/<scene> link (see SceneDelegate). There is no More Info: the app has no page
//  about a city to show. The static top shelf image in the app's assets is only shown when this
//  gives nothing.
//

import TVServices

final class ContentProvider: TVTopShelfContentProvider {

    /// The photo cities, in the app's order: RainScene's raw value and the city's name (the
    /// same in every language). Each has <scene>.jpg and <scene>@2x.jpg in this extension.
    private static let cities = [("plovdiv", "Plovdiv"), ("sanFrancisco", "San Francisco"), ("goldenGate", "Golden Gate")]

    override func loadTopShelfContent() async -> (any TVTopShelfContent)? {
        let bundle = Bundle(for: Self.self)
        let items = Self.cities.compactMap { scene, name -> TVTopShelfCarouselItem? in
            guard let link = URL(string: "cityrain://city/\(scene)") else { return nil }
            let item = TVTopShelfCarouselItem(identifier: scene)
            item.title = name
            item.contextTitle = "Rain"
            item.setImageURL(bundle.url(forResource: scene, withExtension: "jpg"), for: .screenScale1x)
            item.setImageURL(bundle.url(forResource: "\(scene)@2x", withExtension: "jpg"), for: .screenScale2x)
            item.playAction = TVTopShelfAction(url: link)
            return item
        }
        return TVTopShelfCarouselContent(style: .actions, items: items)
    }
}
