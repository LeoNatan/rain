//
//  RainOptions.swift
//  rain
//
//  User options (stored with ScreenSaverDefaults on macOS, in the app's own defaults on
//  iOS and tvOS) and the Options sheet (macOS; the app has its own, in RainApp).
//
//  Strings are translated in code rather than in a string catalog: the saver
//  runs inside Apple's legacyScreenSaver host, and a built-in table is the most
//  dependable way to follow the user's language there.
//

#if os(macOS)
import AppKit
import ScreenSaver
#else
import Foundation
#endif
import notify
import os

/// Option keys are shared with the cross-process notification handler in `RainView`.
enum RainOptionKey {
    static let showClock = "ShowClock"
    static let scene = "Scene"
    static let heavyRain = "HeavyRain"
    static let differentViews = "DifferentViews"
    static let powerSaving = "PowerSaving"
    static let stillCamera = "StillCamera"
    static let increasedTraffic = "IncreasedTraffic"
    static let increasedPatrol = "IncreasedPatrol"
    static let increasedWind = "IncreasedWind"
    static let filmColours = "FilmColours"
    static let sound = "Sound"
}

/// System Settings may host the options sheet in a different `legacyScreenSaver`
/// process from the preview. Preferences written by one process are cached by the
/// other, and sandboxed apps cannot post distributed notifications, so changes are
/// announced with Darwin notifications and the receiver reloads the preferences.
enum RainOptionNotification {
    static let prefix = "com.mariuszostrowski.Rain.options."
    static let keys = [RainOptionKey.showClock, RainOptionKey.scene, RainOptionKey.heavyRain,
                       RainOptionKey.differentViews, RainOptionKey.powerSaving, RainOptionKey.stillCamera,
                       RainOptionKey.increasedTraffic, RainOptionKey.increasedPatrol, RainOptionKey.increasedWind,
                       RainOptionKey.filmColours, RainOptionKey.sound]
    static func name(for key: String) -> String { prefix + key }
}

enum RainOptions {
    private static let showClockKey = RainOptionKey.showClock
    private static let sceneKey = RainOptionKey.scene
    private static let heavyRainKey = RainOptionKey.heavyRain
    private static let differentViewsKey = RainOptionKey.differentViews
    private static let powerSavingKey = RainOptionKey.powerSaving
    private static let stillCameraKey = RainOptionKey.stillCamera
    private static let increasedTrafficKey = RainOptionKey.increasedTraffic
    private static let increasedPatrolKey = RainOptionKey.increasedPatrol
    private static let increasedWindKey = RainOptionKey.increasedWind
    private static let filmColoursKey = RainOptionKey.filmColours
    private static let soundKey = RainOptionKey.sound

    #if os(macOS)
    private static var defaults: ScreenSaverDefaults? {
        let id = Bundle(for: RainView.self).bundleIdentifier ?? "Rain"
        let d = ScreenSaverDefaults(forModuleWithName: id)
        register(d)
        return d
    }
    #else
    private static var defaults: UserDefaults? {
        let d = UserDefaults.standard
        register(d)
        return d
    }
    #endif

    private static func register(_ d: UserDefaults?) {
        d?.register(defaults: [showClockKey: false, sceneKey: RainScene.street.rawValue, heavyRainKey: false,
                                differentViewsKey: false, powerSavingKey: true, stillCameraKey: false,
                                increasedTrafficKey: false, increasedPatrolKey: false, increasedWindKey: false,
                                filmColoursKey: true, soundKey: true])
    }

    /// Drops this process's cached copy of the preferences and reloads them from
    /// disk. `ScreenSaverDefaults` otherwise keeps the values it first read, even
    /// after the options sheet in another process has written new ones.
    static func refresh() {
        _ = defaults?.synchronize()
    }

    private static func broadcast(_ key: String) {
        notify_post(RainOptionNotification.name(for: key))
    }

    static var showClock: Bool {
        get { defaults?.bool(forKey: showClockKey) ?? false }
        set {
            guard let d = defaults else { return }
            d.set(newValue, forKey: showClockKey)
            d.synchronize()
            broadcast(showClockKey)
        }
    }

    static var heavyRain: Bool {
        get { defaults?.bool(forKey: heavyRainKey) ?? false }
        set {
            guard let d = defaults else { return }
            d.set(newValue, forKey: heavyRainKey)
            d.synchronize()
            broadcast(heavyRainKey)
        }
    }

    /// The rain is heard while the screen saver runs (on by default).
    static var sound: Bool {
        get { defaults?.bool(forKey: soundKey) ?? true }
        set {
            guard let d = defaults else { return }
            d.set(newValue, forKey: soundKey)
            d.synchronize()
            broadcast(soundKey)
        }
    }

    /// Each display builds its own random take on the scene (off: all displays show the same one).
    static var differentViews: Bool {
        get { defaults?.bool(forKey: differentViewsKey) ?? false }
        set {
            guard let d = defaults else { return }
            d.set(newValue, forKey: differentViewsKey)
            d.synchronize()
            broadcast(differentViewsKey)
        }
    }

    /// On battery or in Low Power Mode: 30 fps and 75 % resolution (see PowerState). On by default.
    static var powerSaving: Bool {
        get { defaults?.bool(forKey: powerSavingKey) ?? true }
        set {
            guard let d = defaults else { return }
            d.set(newValue, forKey: powerSavingKey)
            d.synchronize()
            broadcast(powerSavingKey)
        }
    }

    /// No camera drift: the street, the lights and the pane stay put (off by default).
    static var stillCamera: Bool {
        get { defaults?.bool(forKey: stillCameraKey) ?? false }
        set {
            guard let d = defaults else { return }
            d.set(newValue, forKey: stillCameraKey)
            d.synchronize()
            broadcast(stillCameraKey)
        }
    }

    /// Photo scenes, for testing: many more cars on the streets and the highways (off by default).
    static var increasedTraffic: Bool {
        get { defaults?.bool(forKey: increasedTrafficKey) ?? false }
        set {
            guard let d = defaults else { return }
            d.set(newValue, forKey: increasedTrafficKey)
            d.synchronize()
            broadcast(increasedTrafficKey)
        }
    }

    /// Photo scenes, for testing: police far more often, on the highways and in the city (off by default).
    static var increasedPatrol: Bool {
        get { defaults?.bool(forKey: increasedPatrolKey) ?? false }
        set {
            guard let d = defaults else { return }
            d.set(newValue, forKey: increasedPatrolKey)
            d.synchronize()
            broadcast(increasedPatrolKey)
        }
    }

    /// Photo scenes with trees: stronger wind, more and stronger gusts (off by default).
    static var increasedWind: Bool {
        get { defaults?.bool(forKey: increasedWindKey) ?? false }
        set {
            guard let d = defaults else { return }
            d.set(newValue, forKey: increasedWindKey)
            d.synchronize()
            broadcast(increasedWindKey)
        }
    }

    /// Photo scenes: the film tone curve (ACES) on, or the photo's colours as shot (on by default).
    static var filmColours: Bool {
        get { defaults?.bool(forKey: filmColoursKey) ?? true }
        set {
            guard let d = defaults else { return }
            d.set(newValue, forKey: filmColoursKey)
            d.synchronize()
            broadcast(filmColoursKey)
        }
    }

    static var scene: RainScene {
        get { RainScene(rawValue: defaults?.string(forKey: sceneKey) ?? "") ?? .street }
        set {
            guard let d = defaults else { return }
            d.set(newValue.rawValue, forKey: sceneKey)
            d.synchronize()
            broadcast(sceneKey)
        }
    }
}

// MARK: - Localisation

enum RainStrings {
    /// [language: (show clock, done, scene, heavy rain, different view on each display, save energy on battery, still camera)] — every language macOS can be set to.
    private static let table: [String: (String, String, String, String, String, String, String)] = [
        "en": ("Show clock", "Done", "Scene", "Heavy rain", "Different view on each display", "Save energy on battery", "Still camera"),
        "ar": ("إظهار الساعة", "تم", "المشهد", "مطر غزير", "منظر مختلف على كل شاشة", "توفير الطاقة عند العمل بالبطارية", "كاميرا ثابتة"),
        "bg": ("Показвай часовник", "Готово", "Сцена", "Силен дъжд", "Различен изглед на всеки екран", "Пести енергия на батерия", "Неподвижна камера"),
        "bn": ("ঘড়ি দেখান", "সম্পন্ন", "দৃশ্য", "ভারী বৃষ্টি", "প্রতিটি ডিসপ্লেতে আলাদা দৃশ্য", "ব্যাটারিতে শক্তি সাশ্রয়", "স্থির ক্যামেরা"),
        "ca": ("Mostra el rellotge", "Fet", "Escena", "Pluja intensa", "Vista diferent a cada pantalla", "Estalvia energia amb bateria", "Càmera fixa"),
        "cs": ("Zobrazovat hodiny", "Hotovo", "Scéna", "Silný déšť", "Jiný pohled na každém displeji", "Šetřit energii na baterii", "Nehybná kamera"),
        "da": ("Vis ur", "Færdig", "Scene", "Kraftig regn", "Forskellig visning på hver skærm", "Spar energi på batteri", "Stillestående kamera"),
        "de": ("Uhr anzeigen", "Fertig", "Szene", "Starker Regen", "Unterschiedliche Ansicht auf jedem Display", "Energie sparen im Akkubetrieb", "Feststehende Kamera"),
        "el": ("Εμφάνιση ρολογιού", "Τέλος", "Σκηνή", "Έντονη βροχή", "Διαφορετική όψη σε κάθε οθόνη", "Εξοικονόμηση ενέργειας με μπαταρία", "Σταθερή κάμερα"),
        "es": ("Mostrar reloj", "OK", "Escena", "Lluvia intensa", "Vista distinta en cada pantalla", "Ahorrar energía con batería", "Cámara fija"),
        "et": ("Kuva kell", "Valmis", "Stseen", "Tugev vihm", "Igal kuvaril erinev vaade", "Säästa akutoitel energiat", "Liikumatu kaamera"),
        "fi": ("Näytä kello", "Valmis", "Näkymä", "Rankkasade", "Eri näkymä jokaisella näytöllä", "Säästä virtaa akkukäytössä", "Liikkumaton kamera"),
        "fr": ("Afficher l’horloge", "OK", "Scène", "Pluie intense", "Vue différente sur chaque écran", "Économiser l’énergie sur batterie", "Caméra fixe"),
        "gu": ("ઘડિયાળ બતાવો", "થઈ ગયું", "દૃશ્ય", "ભારે વરસાદ", "દરેક ડિસ્પ્લે પર અલગ દૃશ્ય", "બેટરી પર ઊર્જા બચાવો", "સ્થિર કૅમેરા"),
        "he": ("הצגת שעון", "סיום", "סצנה", "גשם כבד", "תצוגה שונה בכל מסך", "חיסכון באנרגיה בסוללה", "מצלמה נייחת"),
        "hi": ("घड़ी दिखाएँ", "पूर्ण", "दृश्य", "तेज़ बारिश", "हर डिस्प्ले पर अलग दृश्य", "बैटरी पर ऊर्जा बचाएँ", "स्थिर कैमरा"),
        "hr": ("Prikaži sat", "Gotovo", "Scena", "Jaka kiša", "Drugačiji prikaz na svakom zaslonu", "Štedi energiju na bateriji", "Nepomična kamera"),
        "hu": ("Óra megjelenítése", "Kész", "Jelenet", "Erős eső", "Eltérő nézet minden kijelzőn", "Energiatakarékosság akkumulátoron", "Mozdulatlan kamera"),
        "id": ("Tampilkan jam", "Selesai", "Adegan", "Hujan lebat", "Tampilan berbeda di setiap layar", "Hemat energi saat pakai baterai", "Kamera diam"),
        "it": ("Mostra orologio", "Fine", "Scena", "Pioggia intensa", "Vista diversa su ogni schermo", "Risparmia energia a batteria", "Telecamera fissa"),
        "ja": ("時計を表示", "完了", "シーン", "強い雨", "ディスプレイごとに異なる景色", "バッテリー使用時に省電力", "カメラを固定"),
        "kk": ("Сағатты көрсету", "Дайын", "Көрініс", "Нөсер жаңбыр", "Әр дисплейде әртүрлі көрініс", "Батареяда қуатты үнемдеу", "Қозғалмайтын камера"),
        "kn": ("ಗಡಿಯಾರ ತೋರಿಸಿ", "ಮುಗಿದಿದೆ", "ದೃಶ್ಯ", "ಭಾರೀ ಮಳೆ", "ಪ್ರತಿ ಡಿಸ್‌ಪ್ಲೇಯಲ್ಲಿ ವಿಭಿನ್ನ ನೋಟ", "ಬ್ಯಾಟರಿಯಲ್ಲಿ ಶಕ್ತಿ ಉಳಿಸಿ", "ಸ್ಥಿರ ಕ್ಯಾಮೆರಾ"),
        "ko": ("시계 표시", "완료", "장면", "강한 비", "디스플레이마다 다른 풍경", "배터리 사용 시 절전", "카메라 고정"),
        "lt": ("Rodyti laikrodį", "Atlikta", "Scena", "Smarkus lietus", "Skirtingas vaizdas kiekviename ekrane", "Taupyti energiją naudojant akumuliatorių", "Nejudanti kamera"),
        "lv": ("Rādīt pulksteni", "Gatavs", "Aina", "Stiprs lietus", "Atšķirīgs skats katrā displejā", "Taupīt enerģiju, darbojoties ar akumulatoru", "Nekustīga kamera"),
        "ml": ("ക്ലോക്ക് കാണിക്കുക", "പൂർത്തിയായി", "ദൃശ്യം", "കനത്ത മഴ", "ഓരോ ഡിസ്‌പ്ലേയിലും വ്യത്യസ്ത കാഴ്ച", "ബാറ്ററിയിൽ ഊർജം ലാഭിക്കുക", "സ്ഥിരമായ ക്യാമറ"),
        "mr": ("घड्याळ दाखवा", "पूर्ण झाले", "दृश्य", "मुसळधार पाऊस", "प्रत्येक डिस्प्लेवर वेगळे दृश्य", "बॅटरीवर ऊर्जा वाचवा", "स्थिर कॅमेरा"),
        "ms": ("Tunjukkan jam", "Selesai", "Adegan", "Hujan lebat", "Pandangan berbeza pada setiap paparan", "Jimat tenaga semasa guna bateri", "Kamera pegun"),
        "nb": ("Vis klokke", "Ferdig", "Scene", "Kraftig regn", "Ulik visning på hver skjerm", "Spar energi på batteri", "Stillestående kamera"),
        "nl": ("Toon klok", "Gereed", "Scène", "Hevige regen", "Ander beeld op elk scherm", "Energie besparen op batterij", "Stilstaande camera"),
        "or": ("ଘଣ୍ଟା ଦେଖାନ୍ତୁ", "ହୋଇଗଲା", "ଦୃଶ୍ୟ", "ପ୍ରବଳ ବର୍ଷା", "ପ୍ରତ୍ୟେକ ଡିସପ୍ଲେରେ ଭିନ୍ନ ଦୃଶ୍ୟ", "ବ୍ୟାଟେରୀରେ ଶକ୍ତି ସଞ୍ଚୟ", "ସ୍ଥିର କ୍ୟାମେରା"),
        "pa": ("ਘੜੀ ਦਿਖਾਓ", "ਹੋ ਗਿਆ", "ਦ੍ਰਿਸ਼", "ਭਾਰੀ ਮੀਂਹ", "ਹਰ ਡਿਸਪਲੇ ਉੱਤੇ ਵੱਖਰਾ ਦ੍ਰਿਸ਼", "ਬੈਟਰੀ ਉੱਤੇ ਊਰਜਾ ਬਚਾਓ", "ਸਥਿਰ ਕੈਮਰਾ"),
        "pl": ("Wyświetlaj zegar", "Gotowe", "Scena", "Intensywny deszcz", "Różne ujęcia na każdym ekranie", "Oszczędzaj energię na baterii", "Nieruchoma kamera"),
        "pt": ("Mostrar relógio", "OK", "Cena", "Chuva intensa", "Vista diferente em cada tela", "Economizar energia na bateria", "Câmera fixa"),
        "ro": ("Afișează ceasul", "Gata", "Scenă", "Ploaie torențială", "Imagine diferită pe fiecare ecran", "Economisește energie pe baterie", "Cameră fixă"),
        "ru": ("Показывать часы", "Готово", "Сцена", "Сильный дождь", "Разный вид на каждом дисплее", "Экономить энергию от аккумулятора", "Неподвижная камера"),
        "sk": ("Zobrazovať hodiny", "Hotovo", "Scéna", "Silný dážď", "Iný pohľad na každom displeji", "Šetriť energiu na batérii", "Nehybná kamera"),
        "sl": ("Prikaži uro", "Končano", "Prizor", "Močan dež", "Drugačen pogled na vsakem zaslonu", "Varčuj z energijo na bateriji", "Mirujoča kamera"),
        "sr": ("Прикажи сат", "Готово", "Сцена", "Јака киша", "Различит приказ на сваком екрану", "Штеди енергију на батерији", "Непомична камера"),
        "sv": ("Visa klocka", "Klar", "Scen", "Kraftigt regn", "Olika vy på varje skärm", "Spara energi på batteri", "Stillastående kamera"),
        "ta": ("கடிகாரத்தைக் காட்டு", "முடிந்தது", "காட்சி", "கனமழை", "ஒவ்வொரு திரையிலும் வேறு காட்சி", "பேட்டரியில் ஆற்றலைச் சேமி", "நிலையான கேமரா"),
        "te": ("గడియారం చూపించు", "పూర్తయింది", "దృశ్యం", "భారీ వర్షం", "ప్రతి డిస్‌ప్లేలో వేరే దృశ్యం", "బ్యాటరీపై శక్తిని ఆదా చేయి", "స్థిర కెమెరా"),
        "th": ("แสดงนาฬิกา", "เสร็จสิ้น", "ฉาก", "ฝนตกหนัก", "มุมมองต่างกันในแต่ละจอ", "ประหยัดพลังงานเมื่อใช้แบตเตอรี่", "กล้องนิ่ง"),
        "tr": ("Saati göster", "Bitti", "Sahne", "Şiddetli yağmur", "Her ekranda farklı görünüm", "Pilde enerji tasarrufu", "Sabit kamera"),
        "uk": ("Показувати годинник", "Готово", "Сцена", "Сильний дощ", "Різний вигляд на кожному дисплеї", "Заощаджувати енергію від акумулятора", "Нерухома камера"),
        "ur": ("گھڑی دکھائیں", "ہو گیا", "منظر", "تیز بارش", "ہر ڈسپلے پر مختلف منظر", "بیٹری پر توانائی بچائیں", "ساکن کیمرا"),
        "vi": ("Hiển thị đồng hồ", "Xong", "Cảnh", "Mưa lớn", "Cảnh khác nhau trên mỗi màn hình", "Tiết kiệm năng lượng khi dùng pin", "Camera cố định"),
        "zh-Hans": ("显示时钟", "完成", "场景", "大雨", "每个显示器显示不同画面", "使用电池时节能", "固定镜头"),
        "zh-Hant": ("顯示時鐘", "完成", "場景", "大雨", "每部顯示器顯示不同畫面", "使用電池時節能", "固定鏡頭"),
    ]

    private static var entry: (String, String, String, String, String, String, String) {
        for id in Locale.preferredLanguages {
            let locale = Locale(identifier: id)
            let language = locale.language.languageCode?.identifier ?? id
            if language == "zh" {
                let script = locale.language.script?.identifier
                let region = locale.region?.identifier
                let traditional = script == "Hant" || (script == nil && ["TW", "HK", "MO"].contains(region ?? ""))
                return table[traditional ? "zh-Hant" : "zh-Hans"]!
            }
            if language == "no" || language == "nn" { return table["nb"]! }
            if let e = table[language] { return e }
        }
        return table["en"]!
    }

    /// [language: (Street, River, Skyscrapers, Landing, Airport, Traffic)] — "Tokyo" stays the same everywhere.
    private static let sceneNames: [String: (String, String, String, String, String, String)] = [
        "ar": ("الشارع", "النهر", "ناطحات السحاب", "الهبوط", "المطار", "الازدحام"),
        "bg": ("Улица", "Река", "Небостъргачи", "Кацане", "Летище", "Задръстване"),
        "bn": ("রাস্তা", "নদী", "গগনচুম্বী", "অবতরণ", "বিমানবন্দর", "যানজট"),
        "ca": ("Carrer", "Riu", "Gratacels", "Aterratge", "Aeroport", "Embús"),
        "cs": ("Ulice", "Řeka", "Mrakodrapy", "Přistání", "Letiště", "Zácpa"),
        "da": ("Gade", "Flod", "Skyskrabere", "Landing", "Lufthavn", "Kø"),
        "de": ("Straße", "Fluss", "Wolkenkratzer", "Landung", "Flughafen", "Stau"),
        "el": ("Δρόμος", "Ποτάμι", "Ουρανοξύστες", "Προσγείωση", "Αεροδρόμιο", "Μποτιλιάρισμα"),
        "en": ("Street", "River", "Skyscrapers", "Landing", "Airport", "Traffic"),
        "es": ("Calle", "Río", "Rascacielos", "Aterrizaje", "Aeropuerto", "Atasco"),
        "et": ("Tänav", "Jõgi", "Pilvelõhkujad", "Maandumine", "Lennujaam", "Ummik"),
        "fi": ("Katu", "Joki", "Pilvenpiirtäjät", "Laskeutuminen", "Lentokenttä", "Ruuhka"),
        "fr": ("Rue", "Rivière", "Gratte-ciel", "Atterrissage", "Aéroport", "Embouteillage"),
        "gu": ("શેરી", "નદી", "ગગનચુંબી ઇમારતો", "ઉતરાણ", "હવાઈ મથક", "ટ્રાફિક જામ"),
        "he": ("רחוב", "נהר", "גורדי שחקים", "נחיתה", "שדה תעופה", "פקק"),
        "hi": ("सड़क", "नदी", "गगनचुंबी इमारतें", "लैंडिंग", "हवाई अड्डा", "ट्रैफ़िक जाम"),
        "hr": ("Ulica", "Rijeka", "Neboderi", "Slijetanje", "Zračna luka", "Gužva"),
        "hu": ("Utca", "Folyó", "Felhőkarcolók", "Leszállás", "Repülőtér", "Dugó"),
        "id": ("Jalan", "Sungai", "Gedung pencakar langit", "Pendaratan", "Bandara", "Kemacetan"),
        "it": ("Strada", "Fiume", "Grattacieli", "Atterraggio", "Aeroporto", "Ingorgo"),
        "ja": ("通り", "川", "高層ビル", "着陸", "空港", "渋滞"),
        "kk": ("Көше", "Өзен", "Зәулім ғимараттар", "Қону", "Әуежай", "Кептеліс"),
        "kn": ("ರಸ್ತೆ", "ನದಿ", "ಗಗನಚುಂಬಿ ಕಟ್ಟಡಗಳು", "ಇಳಿಯುವಿಕೆ", "ವಿಮಾನ ನಿಲ್ದಾಣ", "ಟ್ರಾಫಿಕ್ ಜಾಮ್"),
        "ko": ("거리", "강", "고층 빌딩", "착륙", "공항", "교통 체증"),
        "lt": ("Gatvė", "Upė", "Dangoraižiai", "Nusileidimas", "Oro uostas", "Spūstis"),
        "lv": ("Iela", "Upe", "Debesskrāpji", "Nolaišanās", "Lidosta", "Sastrēgums"),
        "ml": ("തെരുവ്", "നദി", "അംബരചുംബികൾ", "ലാൻഡിംഗ്", "വിമാനത്താവളം", "ഗതാഗതക്കുരുക്ക്"),
        "mr": ("रस्ता", "नदी", "गगनचुंबी इमारती", "लँडिंग", "विमानतळ", "वाहतूक कोंडी"),
        "ms": ("Jalan", "Sungai", "Pencakar langit", "Pendaratan", "Lapangan terbang", "Kesesakan"),
        "nb": ("Gate", "Elv", "Skyskrapere", "Landing", "Flyplass", "Kø"),
        "nl": ("Straat", "Rivier", "Wolkenkrabbers", "Landing", "Luchthaven", "File"),
        "or": ("ରାସ୍ତା", "ନଦୀ", "ଗଗନଚୁମ୍ବୀ ଅଟ୍ଟାଳିକା", "ଅବତରଣ", "ବିମାନବନ୍ଦର", "ଟ୍ରାଫିକ ଜାମ"),
        "pa": ("ਗਲੀ", "ਨਦੀ", "ਗਗਨਚੁੰਬੀ ਇਮਾਰਤਾਂ", "ਲੈਂਡਿੰਗ", "ਹਵਾਈ ਅੱਡਾ", "ਟ੍ਰੈਫਿਕ ਜਾਮ"),
        "pl": ("Ulica", "Rzeka", "Wieżowce", "Lądowanie", "Lotnisko", "Korek"),
        "pt": ("Rua", "Rio", "Arranha-céus", "Pouso", "Aeroporto", "Engarrafamento"),
        "ro": ("Stradă", "Râu", "Zgârie-nori", "Aterizare", "Aeroport", "Ambuteiaj"),
        "ru": ("Улица", "Река", "Небоскрёбы", "Посадка", "Аэропорт", "Пробка"),
        "sk": ("Ulica", "Rieka", "Mrakodrapy", "Pristátie", "Letisko", "Zápcha"),
        "sl": ("Ulica", "Reka", "Nebotičniki", "Pristanek", "Letališče", "Zastoj"),
        "sr": ("Улица", "Река", "Небодери", "Слетање", "Аеродром", "Гужва"),
        "sv": ("Gata", "Flod", "Skyskrapor", "Landning", "Flygplats", "Kö"),
        "ta": ("தெரு", "நதி", "வானளாவிகள்", "தரையிறக்கம்", "விமான நிலையம்", "போக்குவரத்து நெரிசல்"),
        "te": ("వీధి", "నది", "ఆకాశహర్మ్యాలు", "ల్యాండింగ్", "విమానాశ్రయం", "ట్రాఫిక్ జామ్"),
        "th": ("ถนน", "แม่น้ำ", "ตึกระฟ้า", "การลงจอด", "สนามบิน", "รถติด"),
        "tr": ("Sokak", "Nehir", "Gökdelenler", "İniş", "Havalimanı", "Trafik"),
        "uk": ("Вулиця", "Річка", "Хмарочоси", "Посадка", "Аеропорт", "Затор"),
        "ur": ("گلی", "دریا", "فلک بوس عمارتیں", "لینڈنگ", "ہوائی اڈہ", "ٹریفک جام"),
        "vi": ("Đường phố", "Dòng sông", "Nhà chọc trời", "Hạ cánh", "Sân bay", "Kẹt xe"),
        "zh-Hans": ("街道", "河流", "摩天大楼", "着陆", "机场", "堵车"),
        "zh-Hant": ("街道", "河流", "摩天大樓", "降落", "機場", "塞車"),
    ]

    /// [language: "Sound"] — every language macOS can be set to.
    private static let soundNames: [String: String] = [
        "ar": "الصوت",
        "bg": "Звук",
        "bn": "শব্দ",
        "ca": "So",
        "cs": "Zvuk",
        "da": "Lyd",
        "de": "Ton",
        "el": "Ήχος",
        "en": "Sound",
        "es": "Sonido",
        "et": "Heli",
        "fi": "Ääni",
        "fr": "Son",
        "gu": "ધ્વનિ",
        "he": "צליל",
        "hi": "ध्वनि",
        "hr": "Zvuk",
        "hu": "Hang",
        "id": "Suara",
        "it": "Suono",
        "ja": "サウンド",
        "kk": "Дыбыс",
        "kn": "ಧ್ವನಿ",
        "ko": "사운드",
        "lt": "Garsas",
        "lv": "Skaņa",
        "ml": "ശബ്ദം",
        "mr": "ध्वनी",
        "ms": "Bunyi",
        "nb": "Lyd",
        "nl": "Geluid",
        "or": "ଧ୍ୱନି",
        "pa": "ਧੁਨੀ",
        "pl": "Dźwięk",
        "pt": "Som",
        "ro": "Sunet",
        "ru": "Звук",
        "sk": "Zvuk",
        "sl": "Zvok",
        "sr": "Звук",
        "sv": "Ljud",
        "ta": "ஒலி",
        "te": "ధ్వని",
        "th": "เสียง",
        "tr": "Ses",
        "uk": "Звук",
        "ur": "آواز",
        "vi": "Âm thanh",
        "zh-Hans": "声音",
        "zh-Hant": "聲音",
    ]

    /// The best match for the user's languages (Chinese script by region, Norwegian → Bokmål).
    private static func lookup<T>(_ t: [String: T]) -> T {
        for id in Locale.preferredLanguages {
            let locale = Locale(identifier: id)
            let language = locale.language.languageCode?.identifier ?? id
            if language == "zh" {
                let script = locale.language.script?.identifier
                let region = locale.region?.identifier
                let traditional = script == "Hant" || (script == nil && ["TW", "HK", "MO"].contains(region ?? ""))
                if let e = t[traditional ? "zh-Hant" : "zh-Hans"] { return e }
            }
            if language == "no" || language == "nn", let e = t["nb"] { return e }
            if let e = t[language] { return e }
        }
        return t["en"]!
    }

    static var street: String { lookup(sceneNames).0 }
    static var river: String { lookup(sceneNames).1 }
    static var towers: String { lookup(sceneNames).2 }
    static var landing: String { lookup(sceneNames).3 }
    static var airport: String { lookup(sceneNames).4 }
    static var traffic: String { lookup(sceneNames).5 }

    static var showClock: String { entry.0 }
    static var done: String { entry.1 }
    static var scene: String { entry.2 }
    static var heavyRain: String { entry.3 }
    static var differentViews: String { entry.4 }
    static var powerSaving: String { entry.5 }
    static var stillCamera: String { entry.6 }
    static var sound: String { lookup(soundNames) }

    // the photo scenes' testing switches: English only
    static let increasedTraffic = "Increased traffic"
    static let increasedPatrol = "Increased patrol"
    static let increasedWind = "Increased wind"
    static let filmColours = "Film colors"
}

/// Diagnostics: `log stream --predicate 'subsystem == "com.mariuszostrowski.Rain"' --level debug`
let rainLog = Logger(subsystem: "com.mariuszostrowski.Rain", category: "options")

// MARK: - Options sheet

#if os(macOS)
final class RainOptionsSheet: NSObject {

    let window: NSWindow
    private let toggle = NSSwitch()
    private let heavyToggle = NSSwitch()
    private let soundToggle = NSSwitch()
    private let viewsToggle = NSSwitch()
    private let powerToggle = NSSwitch()
    private let stillToggle = NSSwitch()
    private let trafficToggle = NSSwitch()
    private let patrolToggle = NSSwitch()
    private let windToggle = NSSwitch()
    private let filmToggle = NSSwitch()
    private var photoCityLabels: [NSTextField] = []
    private var windLabel: NSTextField?
    private let scenes = NSPopUpButton(frame: .zero, pullsDown: false)
    var onClockChange: (Bool) -> Void = { _ in }
    var onHeavyRainChange: (Bool) -> Void = { _ in }
    var onSoundChange: (Bool) -> Void = { _ in }
    var onPowerSavingChange: (Bool) -> Void = { _ in }
    var onStillCameraChange: (Bool) -> Void = { _ in }
    var onIncreasedTrafficChange: (Bool) -> Void = { _ in }
    var onIncreasedPatrolChange: (Bool) -> Void = { _ in }
    var onIncreasedWindChange: (Bool) -> Void = { _ in }
    var onFilmColoursChange: (Bool) -> Void = { _ in }

    /// A new sheet is made for every request (see `RainView.configureSheet`); the window is
    /// never released on close, so the host can't end up holding a dead one.
    override init() {
        // The sheet may be hosted by a different process than the one that last
        // wrote the options; do not display that process's cached values.
        RainOptions.refresh()
        window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 340, height: 160),
                          styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        super.init()

        scenes.addItems(withTitles: RainScene.allCases.map(\.title))
        scenes.selectItem(at: RainScene.allCases.firstIndex(of: RainOptions.scene) ?? 0)
        scenes.target = self
        scenes.action = #selector(sceneChosen(_:))

        toggle.state = RainOptions.showClock ? .on : .off
        toggle.target = self
        toggle.action = #selector(toggled(_:))

        func row(_ title: String, _ control: NSView) -> NSStackView {
            let label = NSTextField(labelWithString: title)
            label.setContentHuggingPriority(.defaultHigh, for: .horizontal)
            let r = NSStackView(views: [label, NSView(), control])
            r.orientation = .horizontal
            r.distribution = .fill
            r.alignment = .centerY
            return r
        }
        let sceneRow = row(RainStrings.scene, scenes)
        let clockRow = row(RainStrings.showClock, toggle)
        heavyToggle.state = RainOptions.heavyRain ? .on : .off
        heavyToggle.target = self
        heavyToggle.action = #selector(heavyToggled(_:))
        let heavyRow = row(RainStrings.heavyRain, heavyToggle)
        soundToggle.state = RainOptions.sound ? .on : .off
        soundToggle.target = self
        soundToggle.action = #selector(soundToggled(_:))
        let soundRow = row(RainStrings.sound, soundToggle)
        viewsToggle.state = RainOptions.differentViews ? .on : .off
        viewsToggle.target = self
        viewsToggle.action = #selector(viewsToggled(_:))
        let viewsRow = row(RainStrings.differentViews, viewsToggle)
        powerToggle.state = RainOptions.powerSaving ? .on : .off
        powerToggle.target = self
        powerToggle.action = #selector(powerToggled(_:))
        let powerRow = row(RainStrings.powerSaving, powerToggle)
        stillToggle.state = RainOptions.stillCamera ? .on : .off
        stillToggle.target = self
        stillToggle.action = #selector(stillToggled(_:))
        let stillRow = row(RainStrings.stillCamera, stillToggle)
        trafficToggle.state = RainOptions.increasedTraffic ? .on : .off
        trafficToggle.target = self
        trafficToggle.action = #selector(trafficToggled(_:))
        let trafficRow = row(RainStrings.increasedTraffic, trafficToggle)
        patrolToggle.state = RainOptions.increasedPatrol ? .on : .off
        patrolToggle.target = self
        patrolToggle.action = #selector(patrolToggled(_:))
        let patrolRow = row(RainStrings.increasedPatrol, patrolToggle)
        filmToggle.state = RainOptions.filmColours ? .on : .off
        filmToggle.target = self
        filmToggle.action = #selector(filmToggled(_:))
        let filmRow = row(RainStrings.filmColours, filmToggle)
        photoCityLabels = [trafficRow, patrolRow, filmRow].compactMap { $0.views.first as? NSTextField }
        windToggle.state = RainOptions.increasedWind ? .on : .off
        windToggle.target = self
        windToggle.action = #selector(windToggled(_:))
        let windRow = row(RainStrings.increasedWind, windToggle)
        windLabel = windRow.views.first as? NSTextField
        updatePhotoCityRows()

        let done = NSButton(title: RainStrings.done, target: self, action: #selector(close(_:)))
        done.bezelStyle = .push
        done.keyEquivalent = "\r"
        let buttons = NSStackView(views: [NSView(), done])
        buttons.orientation = .horizontal

        // header: name and version, the project page, then a hairline above the options
        let version = Bundle(for: RainView.self).object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? ""
        let title = NSTextField(labelWithString: version.isEmpty ? "Rain" : "Rain \(version)")
        title.font = .systemFont(ofSize: 20, weight: .semibold)

        let link = NSButton(title: "", target: self, action: #selector(openProjectPage(_:)))
        link.isBordered = false
        link.attributedTitle = NSAttributedString(string: Self.projectURL.host.map { $0 + Self.projectURL.path } ?? "", attributes: [
            .font: NSFont.systemFont(ofSize: 12),
            .foregroundColor: NSColor.linkColor,
        ])
        link.toolTip = Self.projectURL.absoluteString

        let separator = NSBox()
        separator.boxType = .separator

        let stack = NSStackView(views: [title, link, separator, sceneRow, trafficRow, patrolRow,
                                        windRow, filmRow, viewsRow, heavyRow, soundRow, clockRow, stillRow, powerRow, buttons])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 20
        stack.setCustomSpacing(2, after: title)
        stack.setCustomSpacing(14, after: link)
        stack.setCustomSpacing(16, after: separator)
        stack.edgeInsets = NSEdgeInsets(top: 20, left: 20, bottom: 20, right: 20)
        stack.translatesAutoresizingMaskIntoConstraints = false
        for v in [separator, sceneRow, trafficRow, patrolRow, windRow, filmRow, viewsRow, heavyRow, soundRow, clockRow, stillRow, powerRow, buttons] {
            v.translatesAutoresizingMaskIntoConstraints = false
            v.widthAnchor.constraint(equalTo: stack.widthAnchor, constant: -40).isActive = true
        }

        let content = NSView()
        content.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: content.leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: content.trailingAnchor),
            stack.topAnchor.constraint(equalTo: content.topAnchor),
            stack.bottomAnchor.constraint(equalTo: content.bottomAnchor),
            content.widthAnchor.constraint(greaterThanOrEqualToConstant: 340),
        ])
        window.contentView = content
        content.layoutSubtreeIfNeeded()
        let size = content.fittingSize
        window.setContentSize(NSSize(width: max(size.width, 340), height: max(size.height, 150)))
    }

    private static let projectURL = URL(string: "https://mariuszostrowski.com/rain")!

    @objc private func openProjectPage(_ sender: Any?) {
        NSWorkspace.shared.open(Self.projectURL)
    }

    /// Shows the stored settings (they may have changed since the sheet was last open).
    func refresh() {
        RainOptions.refresh()
        toggle.state = RainOptions.showClock ? .on : .off
        heavyToggle.state = RainOptions.heavyRain ? .on : .off
        soundToggle.state = RainOptions.sound ? .on : .off
        viewsToggle.state = RainOptions.differentViews ? .on : .off
        powerToggle.state = RainOptions.powerSaving ? .on : .off
        stillToggle.state = RainOptions.stillCamera ? .on : .off
        trafficToggle.state = RainOptions.increasedTraffic ? .on : .off
        patrolToggle.state = RainOptions.increasedPatrol ? .on : .off
        windToggle.state = RainOptions.increasedWind ? .on : .off
        filmToggle.state = RainOptions.filmColours ? .on : .off
        scenes.selectItem(at: RainScene.allCases.firstIndex(of: RainOptions.scene) ?? 0)
        updatePhotoCityRows()
    }

    /// The photo scenes' testing switches mean nothing in the other scenes.
    private func updatePhotoCityRows() {
        let on = RainOptions.scene.photoCity != nil
        trafficToggle.isEnabled = on
        patrolToggle.isEnabled = on
        filmToggle.isEnabled = on
        for label in photoCityLabels { label.textColor = on ? .labelColor : .disabledControlTextColor }
        // the wind shows only in the trees
        let trees = !(RainOptions.scene.photoCity?.trees.isEmpty ?? true)
        windToggle.isEnabled = trees
        windLabel?.textColor = trees ? .labelColor : .disabledControlTextColor
    }

    @objc private func trafficToggled(_ sender: NSSwitch) {
        let on = sender.state == .on
        RainOptions.increasedTraffic = on
        onIncreasedTrafficChange(on)
    }

    @objc private func patrolToggled(_ sender: NSSwitch) {
        let on = sender.state == .on
        RainOptions.increasedPatrol = on
        onIncreasedPatrolChange(on)
    }

    @objc private func windToggled(_ sender: NSSwitch) {
        let on = sender.state == .on
        RainOptions.increasedWind = on
        onIncreasedWindChange(on)
    }

    @objc private func filmToggled(_ sender: NSSwitch) {
        let on = sender.state == .on
        RainOptions.filmColours = on
        onFilmColoursChange(on)
    }

    @objc private func heavyToggled(_ sender: NSSwitch) {
        let on = sender.state == .on
        RainOptions.heavyRain = on
        onHeavyRainChange(on)
    }

    @objc private func soundToggled(_ sender: NSSwitch) {
        let on = sender.state == .on
        RainOptions.sound = on
        onSoundChange(on)
    }

    @objc private func powerToggled(_ sender: NSSwitch) {
        let on = sender.state == .on
        RainOptions.powerSaving = on
        onPowerSavingChange(on)
    }

    @objc private func stillToggled(_ sender: NSSwitch) {
        let on = sender.state == .on
        RainOptions.stillCamera = on
        onStillCameraChange(on)
    }

    @objc private func viewsToggled(_ sender: NSSwitch) {
        let on = sender.state == .on
        RainOptions.differentViews = on
    }

    @objc private func toggled(_ sender: NSSwitch) {
        let on = sender.state == .on
        RainOptions.showClock = on
        onClockChange(on)
    }

    @objc private func sceneChosen(_ sender: NSPopUpButton) {
        let i = max(0, sender.indexOfSelectedItem)
        let scene = RainScene.allCases[min(i, RainScene.allCases.count - 1)]
        RainOptions.scene = scene
        updatePhotoCityRows()
    }

    @objc private func close(_ sender: Any?) {
        dismiss()
    }

    private(set) var isDismissed = false

    /// Ends the sheet however it was presented, and takes it off screen: on its parent window
    /// (the modern way), or — when the host began it as an application-modal sheet with no
    /// parent we can see — with the legacy `NSApp.endSheet(_:)`, called by selector to keep
    /// the deprecated API out of sight. Taking it off screen without ending it would leave
    /// System Settings believing it is still open.
    ///
    /// Known macOS 26 bug, not ours: after Options → Done → Done → Screen Saver, System Settings
    /// gives the preview a dead host window, and Options shows nothing until it is relaunched.
    func dismiss() {
        isDismissed = true
        if let parent = window.sheetParent {
            parent.endSheet(window)
        } else if let parent = NSApp.windows.first(where: { $0.attachedSheet === window }) {
            parent.endSheet(window)
        } else if window.isSheet || window.isVisible {
            NSApp.perform(NSSelectorFromString("endSheet:"), with: window)
        }
        window.orderOut(nil)
        rainLog.debug("options sheet dismissed")
    }
}
#endif
