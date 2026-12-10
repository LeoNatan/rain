//
//  SettingsView.swift
//  rain
//
//  The app's options: the photo scenes' switches, heavy rain and sound (the same settings as
//  the Mac's Options sheet; the camera is always still here, and there is no clock).
//  Every change is stored at once and passed on, so the city behind takes it up live.
//  On tvOS it is the split view's sidebar, hidden with Menu: no Done button.
//

import SwiftUI

struct SettingsView: View {

    /// The city on screen: "Increased wind" is for the cities with trees.
    let city: RainScene
    let onChange: (String) -> Void
    let onDone: () -> Void

    @State private var traffic = RainOptions.increasedTraffic
    @State private var patrol = RainOptions.increasedPatrol
    @State private var wind = RainOptions.increasedWind
    @State private var film = RainOptions.filmColours
    @State private var heavyRain = RainOptions.heavyRain
    @State private var sound = RainOptions.sound

    var body: some View {
        #if os(tvOS)
        // the split view's sidebar, titled by its navigation bar; the column itself is transparent
        // and clips at its edge, so the focused row needs room on the trailing side
        options
            .scrollClipDisabled()
            .padding(.trailing, 40)
            .background(.regularMaterial)
        #else
        NavigationStack {
            options
                .navigationTitle(city.title)
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .confirmationAction) {
                        Button(RainStrings.done, action: onDone)
                    }
                }
        }
        #endif
    }

    private var options: some View {
        Form {
            Section {
				Toggle(RainStrings.sound, isOn: $sound)
                Toggle(RainStrings.increasedTraffic, isOn: $traffic)
                Toggle(RainStrings.increasedPatrol, isOn: $patrol)
				Toggle(RainStrings.heavyRain, isOn: $heavyRain)
                Toggle(RainStrings.increasedWind, isOn: $wind)
                Toggle(RainStrings.filmColours, isOn: $film)
            }
        }
        .onChange(of: traffic) { _, on in RainOptions.increasedTraffic = on; onChange(RainOptionKey.increasedTraffic) }
        .onChange(of: patrol) { _, on in RainOptions.increasedPatrol = on; onChange(RainOptionKey.increasedPatrol) }
        .onChange(of: wind) { _, on in RainOptions.increasedWind = on; onChange(RainOptionKey.increasedWind) }
        .onChange(of: film) { _, on in RainOptions.filmColours = on; onChange(RainOptionKey.filmColours) }
        .onChange(of: heavyRain) { _, on in RainOptions.heavyRain = on; onChange(RainOptionKey.heavyRain) }
        .onChange(of: sound) { _, on in RainOptions.sound = on; onChange(RainOptionKey.sound) }
    }
}
