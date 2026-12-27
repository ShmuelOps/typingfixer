import AppKit

enum Script { case latin, hebrew }

enum Layout {
    // US QWERTY key -> what the macOS "Hebrew" layout types on the same physical key.
    static let enToHe: [Character: Character] = [
        "q": "/", "w": "׳", "e": "ק", "r": "ר", "t": "א", "y": "ט", "u": "ו", "i": "ן", "o": "ם", "p": "פ",
        "a": "ש", "s": "ד", "d": "ג", "f": "כ", "g": "ע", "h": "י", "j": "ח", "k": "ל", "l": "ך", ";": "ף", "'": ",",
        "z": "ז", "x": "ס", "c": "ב", "v": "ה", "b": "נ", "n": "מ", "m": "צ", ",": "ת", ".": "ץ", "/": ".",
    ]
    static let heToEn = Dictionary(uniqueKeysWithValues: enToHe.map { ($1, $0) })

    // US QWERTY key -> virtual key code (kVK_ANSI_*).
    static let keyCodes: [Character: CGKeyCode] = [
        "a": 0, "s": 1, "d": 2, "f": 3, "h": 4, "g": 5, "z": 6, "x": 7, "c": 8, "v": 9, "b": 11,
        "q": 12, "w": 13, "e": 14, "r": 15, "y": 16, "t": 17, "o": 31, "u": 32, "i": 34, "p": 35,
        "l": 37, "j": 38, "'": 39, "k": 40, ";": 41, ",": 43, "/": 44, "n": 45, "m": 46, ".": 47, " ": 49,
    ]

    /// The physical key that types `ch` in the `to` layout (`ת` -> `,` key), so the posted
    /// event is right even when the input source re-translates key codes and drops our text.
    /// `to` matters for punctuation: `/` is the `q` key in Hebrew.
    static func keyCode(_ ch: Character, to: Script) -> CGKeyCode {
        keyCodes[to == .hebrew ? heToEn[ch] ?? ch : ch] ?? 0
    }

    static func convert(_ s: String, _ map: [Character: Character]) -> String? {
        var out = ""
        for c in s {
            guard let m = map[c] else { return nil }
            out.append(m)
        }
        return out
    }

    /// The word the user meant, if `word` was typed in the wrong layout.
    /// Only fires when the typed word is not a word but its conversion is.
    static func fix(_ word: String, valid: (String, String) -> Bool) -> (text: String, to: Script)? {
        guard word.count >= 2 else { return nil }
        if word.unicodeScalars.contains(where: { (0x05D0...0x05EA).contains($0.value) }) {
            guard let en = convert(word, heToEn), !valid(word, "he"), valid(en, "en") else { return nil }
            return (en, .latin)
        }
        guard let he = convert(word.lowercased(), enToHe), !valid(word, "en"), valid(he, "he") else { return nil }
        return (he, .hebrew)
    }

    /// A real word in `lang` per the macOS spell-checker dictionaries, and exactly one word.
    /// The checker splits at punctuation and accepts single letters, so without the word count
    /// `aws` -> `ש׳ד` passes as "ש" + "ד".
    static func isWord(_ w: String, _ lang: String) -> Bool {
        let checker = NSSpellChecker.shared
        return checker.countWords(in: w, language: lang) == 1
            && checker.checkSpelling(of: w, startingAt: 0, language: lang, wrap: false,
                                     inSpellDocumentWithTag: 0, wordCount: nil).location == NSNotFound
    }

    /// The previous word, converted to `script`, when the word after it just got fixed into
    /// `script` and the conversion is a real word. Catches words that are valid in both
    /// languages and so were left alone on their own (`tbh` before `tuvc` -> `אני אוהב`).
    static func retro(_ prev: String, to script: Script, valid: (String, String) -> Bool) -> String? {
        let isHebrew = prev.unicodeScalars.contains { (0x05D0...0x05EA).contains($0.value) }
        let converted: String?
        switch script {
        case .hebrew: converted = isHebrew ? nil : convert(prev.lowercased(), enToHe)
        case .latin: converted = isHebrew ? convert(prev, heToEn) : nil
        }
        guard let converted, valid(converted, script == .hebrew ? "he" : "en") else { return nil }
        return converted
    }
}

/// What's typed around the caret, rebuilt from keystrokes alone.
struct Tracker {
    private(set) var word = ""
    /// The word before the last space, if it was left unfixed (for `Layout.retro`).
    private var prev: String?
    /// What's on screen right before the last space, so backspacing over that space
    /// puts the caret back at the end of a word we know.
    private var behind: String?
    /// The caret went back into text we never saw, so `word` is only its tail: don't fix it.
    private var partial = false
    /// The word as typed before our last fix. Typed again right after, the fix was unwanted.
    private var undone: String?

    mutating func type(_ s: String) { word += s }

    mutating func backspace() {
        if !word.isEmpty {
            word.removeLast()
        } else if let b = behind {
            word = b // deleted the space: back at the end of the previous word
            behind = nil
            prev = nil
        } else {
            partial = true
            prev = nil
        }
    }

    /// The caret may have moved (click, arrows, shortcuts): forget everything.
    /// `undone` survives: deleting the fixed word (⌥⌫, select + delete) also resets.
    mutating func reset() {
        let u = undone
        self = Tracker()
        undone = u
    }

    /// At space/return/tab: the replacement to type, if the finished word was in the wrong layout.
    /// `learn` gets a word the user retyped right after we fixed it, so it's never fixed again.
    mutating func delimiter(isSpace: Bool, valid: (String, String) -> Bool,
                            learn: (String) -> Void = { _ in }) -> (erase: Int, text: String, to: Script)? {
        defer { word = "" }
        // ponytail: "same word retyped right after the fix" = rejected; no counting or confirmation
        let rejected = !word.isEmpty && word == undone
        undone = nil
        if rejected { learn(word) }
        let fix = partial || rejected ? nil : Layout.fix(word, valid: valid)
        partial = false
        guard let fix else {
            prev = isSpace && !word.isEmpty ? word : nil
            behind = prev
            return nil
        }
        var erase = word.count
        var text = fix.text
        if let p = prev, let fixed = Layout.retro(p, to: fix.to, valid: valid) {
            erase += 1 + p.count
            text = fixed + " " + text
        }
        prev = nil
        undone = word
        behind = isSpace ? text.split(separator: " ").last.map(String.init) : nil
        return (erase, text, fix.to)
    }
}

func selftest() {
    let words: [String: Set<String>] = ["en": ["check", "why", "want", "tbh", "i"], "he": ["תהיה", "שלום", "אני", "אוהב"]]
    let valid = { (w: String, lang: String) in words[lang]!.contains(w) }
    func check(_ input: String, _ want: (String, Script)?) {
        let got = Layout.fix(input, valid: valid)
        precondition(got?.text == want?.0 && got?.to == want?.1, "\(input): got \(String(describing: got))")
    }
    check("ביקבל", ("check", .latin))
    check("׳יט", ("why", .latin))
    check(",vhv", ("תהיה", .hebrew))
    check("AKUO", ("שלום", .hebrew))
    check("check", nil)     // already a word
    check("שלום", nil)      // already a word
    check("x", nil)         // too short to judge
    check("hello2", nil)    // digit has no mapping
    // "אני אוהב" typed in English: "tbh" is valid English on its own, fixed once "tuvc" is
    check("tbh", nil)
    check("tuvc", ("אוהב", .hebrew))
    precondition(Layout.retro("tbh", to: .hebrew, valid: valid) == "אני")
    precondition(Layout.retro("ן", to: .latin, valid: valid) == "i")
    precondition(Layout.retro("want", to: .hebrew, valid: valid) == nil)  // no Hebrew reading
    precondition(Layout.retro("אני", to: .hebrew, valid: valid) == nil)   // already Hebrew

    // Every character we can type goes out on its own physical key, never the `a` fallback
    for (en, he) in Layout.enToHe {
        precondition(Layout.keyCodes[en] != nil && Layout.keyCode(he, to: .hebrew) == Layout.keyCode(en, to: .latin))
    }
    precondition(Layout.keyCode("ת", to: .hebrew) == 43 && Layout.keyCode("/", to: .hebrew) == 12
                 && Layout.keyCode("/", to: .latin) == 44 && Layout.keyCode(" ", to: .hebrew) == 49)
    // Keystroke replays through the tracker
    let dict: [String: Set<String>] = ["en": ["checking", "tbh"], "he": ["אני", "אוהב", "מע"]]
    let ok = { (w: String, lang: String) in dict[lang]!.contains(w) }
    var learned: [String] = []
    func replay(_ keys: [String]) -> [(erase: Int, text: String, to: Script)] {
        var t = Tracker(), out: [(erase: Int, text: String, to: Script)] = []
        for k in keys {
            switch k {
            case "⌫": t.backspace()
            case "↺": t.reset()
            case " ": if let f = t.delimiter(isSpace: true, valid: ok, learn: { learned.append($0) }) { out.append(f) }
            default: t.type(k)
            }
        }
        return out
    }
    // "checki", space, back over the space, "ng", space: the word is "checking", not "ng" -> "מע"
    precondition(replay(["checki", " ", "⌫", "ng", " "]).isEmpty)
    // backspacing past a word we never saw: the edited word's tail is left alone
    precondition(replay(["⌫", "ng", " "]).isEmpty)
    // the retro fix still works, and its result can be backspaced into
    let r = replay(["tbh", " ", "tuvc", " "])
    precondition(r.count == 1 && r[0].erase == 8 && r[0].text == "אני אוהב" && r[0].to == .hebrew)
    // fixed, user deletes it (⌥⌫ resets) and retypes the same: kept as typed, and learned
    learned = []
    precondition(replay(["tuvc", " ", "↺", "tuvc", " "]).count == 1 && learned == ["tuvc"])
    // a different word after a fix learns nothing
    learned = []
    precondition(replay(["tuvc", " ", "tbh", " "]).count == 1 && learned.isEmpty)
    // Real dictionaries: local builds only. CI runners list Hebrew but their dictionaries
    // give different verdicts, so this would test the runner, not the app.
    if ProcessInfo.processInfo.environment["CI"] == nil {
        precondition(Layout.fix("aws", valid: Layout.isWord) == nil)            // ש׳ד is two "words"
        precondition(Layout.fix("akuo", valid: Layout.isWord)?.text == "שלום")
        precondition(Layout.fix("ביקבל", valid: Layout.isWord)?.text == "check")
    }
    print("selftest ok")
}
