import Foundation

/// Which server genres get a tile in Home's Genres row.
///
/// Jellyfin and Emby fetch genre names from TMDB in the library's metadata language, so a German
/// library lists "Komödie" where an English one lists "Comedy". Matching only the English names kept
/// every translated genre off the row while "Horror" and "Drama" (same word in both) stayed
/// (Discord, 2026-12-16). Each primary genre therefore carries its TMDB names in the app's
/// languages, plus the variants other metadata sources use.
enum GenreFilter {
    /// The canonical English genre, then the names a server may list it under.
    static let aliases: [(canonical: String, names: [String])] = [
        ("Action", [
            "Action", "Actie", "Acción", "Ação", "Acção", "Azione", "Akcja", "Akční", "Akčný", "Akció",
            "Acțiune", "Akcija", "Aksiyon", "Toiminta", "Боевик", "Бойовик", "Δράση", "アクション", "액션", "动作", "動作",
        ]),
        ("Adventure", [
            "Adventure", "Abenteuer", "Aventure", "Aventura", "Avventura", "Avontuur", "Przygodowy", "Äventyr", "Eventyr",
            "Dobrodružný", "Kaland", "Aventuri", "Avantura", "Macera", "Seikkailu", "Приключения", "Пригоди", "Περιπέτεια",
            "アドベンチャー", "모험", "冒险", "冒險",
        ]),
        ("Animation", [
            "Animation", "Animação", "Animación", "Animazione", "Animatie", "Animacja", "Animerat", "Animasjon",
            "Animovaný", "Animációs", "Animáció", "Animație", "Animacija", "Animasyon", "Animaatio", "Zeichentrick",
            "Мультфильм", "Мультфільм", "Анімація", "Κινούμενα Σχέδια", "アニメーション", "애니메이션", "动画", "動畫",
        ]),
        ("Comedy", [
            "Comedy", "Komödie", "Comédie", "Comedia", "Comédia", "Commedia", "Komedie", "Komedia", "Komedi", "Komédia",
            "Vígjáték", "Comedie", "Komedija", "Комедия", "Комедія", "Κωμωδία", "コメディ", "코미디", "喜剧", "喜劇",
        ]),
        ("Crime", [
            "Crime", "Krimi", "Crimen", "Crimine", "Misdaad", "Kryminał", "Kriminal", "Kriminalitet", "Krim", "Brott",
            "Bűnügyi", "Crimă", "Kriminalistički", "Suç", "Rikos", "Policier", "Криминал", "Кримінал", "Έγκλημα",
            "犯罪", "범죄",
        ]),
        ("Documentary", [
            "Documentary", "Dokumentarfilm", "Dokumentation", "Documentaire", "Documental", "Documentário",
            "Documentario", "Dokumentalny", "Dokumentär", "Dokumentar", "Dokumentární", "Dokumentárny", "Dokumentum",
            "Documentar", "Dokumentarni", "Belgesel", "Dokumentti", "Документальный", "Документальний", "Ντοκιμαντέρ",
            "ドキュメンタリー", "다큐멘터리", "纪录", "紀錄", "纪录片", "紀錄片",
        ]),
        ("Drama", [
            "Drama", "Drame", "Dramma", "Drammatico", "Dramat", "Dráma", "Dramă", "Dram", "Draama", "Драма",
            "Δράμα", "ドラマ", "드라마", "剧情", "劇情",
        ]),
        ("Family", [
            "Family", "Familie", "Familienfilm", "Familial", "Familiale", "Familia", "Familiar", "Família", "Famiglia",
            "Familijny", "Familj", "Rodinný", "Családi", "Obiteljski", "Aile", "Perhe", "Семейный", "Сімейний",
            "Οικογενειακή", "ファミリー", "가족", "家庭",
        ]),
        ("Fantasy", [
            "Fantasy", "Fantastique", "Fantasía", "Fantasia", "Fantastico", "Fantasie", "Fantastic", "Fantastika",
            "Fantastik", "Фэнтези", "Фентезі", "Φαντασίας", "ファンタジー", "판타지", "奇幻",
        ]),
        ("History", [
            "History", "Historie", "Geschichte", "Histoire", "Historique", "Historia", "História", "Storia", "Storico",
            "Geschiedenis", "Historisch", "Historyczny", "Historický", "Történelmi", "Istoric", "Povijesni", "Tarih",
            "История", "Історія", "Історичний", "Ιστορική", "歴史", "履歴", "역사", "历史", "歷史",
        ]),
        ("Horror", [
            "Horror", "Horreur", "Terror", "Orrore", "Skräck", "Gyser", "Grøsser", "Horor", "Korku", "Kauhu",
            "Ужасы", "Жахи", "Τρόμου", "ホラー", "공포", "恐怖",
        ]),
        ("Music", [
            "Music", "Musik", "Musikfilm", "Musique", "Música", "Musica", "Muziek", "Muzyczny", "Musikk", "Hudební",
            "Hudobný", "Zenei", "Muzică", "Glazbeni", "Müzik", "Musiikki", "Музыка", "Музика", "Μουσική", "音楽",
            "음악", "音乐", "音樂",
        ]),
        ("Mystery", [
            "Mystery", "Mystère", "Misterio", "Mistério", "Mistero", "Mysterie", "Tajemnica", "Mysterium",
            "Mysteriózní", "Mysteriózny", "Rejtély", "Misztikus", "Mister", "Misterij", "Gizem", "Mysteeri",
            "Детектив", "Містика", "Μυστηρίου", "ミステリー", "謎", "미스터리", "悬疑", "懸疑",
        ]),
        ("Romance", [
            "Romance", "Liebesfilm", "Romantik", "Romántico", "Romantico", "Romantiek", "Romans", "Romantikk",
            "Romantický", "Romantikus", "Romantic", "Romantični", "Ljubavni", "Romantiikka", "Мелодрама",
            "Ρομαντική", "ロマンス", "로맨스", "爱情", "愛情",
        ]),
        ("Science Fiction", [
            "Science Fiction", "Science-Fiction", "Sci-Fi", "SF", "Ciencia ficción", "Ficção científica", "Fantascienza",
            "Sciencefiction", "Vědeckofantastický", "Znanstvena fantastika", "Bilim-Kurgu", "Bilim Kurgu",
            "Tieteiselokuva", "Фантастика", "Επιστημονική Φαντασία", "サイエンスフィクション", "科幻",
        ]),
        ("Thriller", [
            "Thriller", "Suspense", "Suspenso", "Triler", "Gerilim", "Jännitys", "Триллер", "Трилер", "Θρίλερ",
            "スリラー", "스릴러", "惊悚", "驚悚",
        ]),
        ("War", [
            "War", "Kriegsfilm", "Krieg", "Guerre", "Bélica", "Guerra", "Oorlog", "Wojenny", "Krig", "Válečný",
            "Vojnový", "Háborús", "Război", "Ratni", "Savaş", "Sota", "Военный", "Військовий", "Πολεμική", "戦争",
            "전쟁", "战争", "戰爭",
        ]),
        ("Western", [
            "Western", "Faroeste", "Vestern", "Vahşi Batı", "Lännenelokuva", "Вестерн", "Γουέστερν", "西部劇", "서부", "西部",
        ]),
    ]

    private static let canonicalByKey: [String: String] = {
        var map: [String: String] = [:]
        for entry in aliases {
            for name in entry.names { map[key(name)] = entry.canonical }
        }
        return map
    }()

    /// Case, accent and width blind, so "KOMODIE" meets "Komödie" and a ţ spelling meets ț.
    static func key(_ name: String) -> String {
        name.trimmingCharacters(in: .whitespacesAndNewlines)
            .folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive], locale: nil)
    }

    /// The canonical English name a server genre stands for, nil when it is not a primary genre.
    static func canonical(_ genreName: String) -> String? {
        canonicalByKey[key(genreName)]
    }

    static func isPrimary(_ genreName: String) -> Bool {
        canonical(genreName) != nil
    }

    /// What two servers' genres share when they are one tile: "Komödie" on one and "Comedy" on
    /// another.
    static func identity(_ genreName: String) -> String {
        canonical(genreName) ?? key(genreName)
    }

    /// The genres that get a Home tile, in server order, one per genre: a library with mixed
    /// metadata that lists both "Krimi" and "Crime" keeps the first. A library whose names the
    /// table doesn't know at all (a language it lacks) keeps every genre rather than losing the row.
    /// `.all` keeps the library's own genres too, such as "Weihnachten".
    static func homeTiles(_ genres: [NamedItem], scope: HomeGenreScope = .standard) -> [NamedItem] {
        let primary = scope == .all ? [] : genres.filter { isPrimary($0.name) }
        var seen = Set<String>()
        return capped((primary.isEmpty ? genres : primary).filter { seen.insert(identity($0.name)).inserted })
    }

    /// Every tile costs an artwork probe on each Home load and a 50-item grid pre-warm, so a server
    /// with a few hundred tags must not turn into a few hundred requests (Sodalite#12, audit BROWSE-1).
    static let maxTiles = 36

    /// Keeps every primary genre, then fills up with the others in server order.
    static func capped(_ tiles: [NamedItem]) -> [NamedItem] {
        guard tiles.count > maxTiles else { return tiles }
        var room = maxTiles - tiles.filter { isPrimary($0.name) }.count
        return tiles.filter { tile in
            if isPrimary(tile.name) { return true }
            guard room > 0 else { return false }
            room -= 1
            return true
        }
    }
}
