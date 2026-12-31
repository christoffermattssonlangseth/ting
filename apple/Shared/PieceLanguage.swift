import Foundation
import NaturalLanguage
import LuntaReaderKit

/// The language a piece is written in, from its text.
enum PieceLanguage {
    /// "sv", "nb", "en"…; nil when there is too little text to tell, or it isn't clear.
    static func of(_ items: [NarrationItem]) -> String? {
        var text = ""
        for i in items where i.kind == "text" {
            text += i.text + "\n"
            if text.count > 3000 { break }
        }
        return of(text)
    }

    static func of(_ text: String) -> String? {
        guard text.count >= 80 else { return nil }
        let r = NLLanguageRecognizer()
        // Norwegian and Danish are easily taken for each other: Ting's own sources are Norwegian
        r.languageHints = [.english: 0.32, .swedish: 0.32, .norwegian: 0.32, .danish: 0.04]
        r.processString(text)
        guard let (lang, sure) = r.languageHypotheses(withMaximum: 1).first, sure >= 0.6 else { return nil }
        return lang.rawValue
    }
}
