import Foundation

/// Looks up a user-facing string in this module's string tables.
///
/// SwiftUI's `Text("…")` searches `Bundle.main`, but SwiftPM puts our
/// `Localizable.strings` in the module's resource bundle, so every
/// user-facing string goes through here. Interpolate only `String`s (keys use
/// `%@`); `L10nCoverageTests` checks that every key exists in every language.
func L(_ key: String.LocalizationValue) -> String {
    String(localized: key, bundle: localizedBundle)
}

/// The `.lproj` of the resource bundle matching the user's languages.
///
/// Foundation picks a non-main bundle's language only among the main
/// bundle's localizations; a bare executable (tests, `--snapshot` run from
/// `.build`) has none and would always get English. Choosing the `.lproj`
/// ourselves gives the same answer inside the app and outside it.
let localizedBundle: Bundle = {
    let module = Bundle.module
    guard let language = Bundle.preferredLocalizations(from: module.localizations,
                                                       forPreferences: Locale.preferredLanguages).first,
          let path = module.path(forResource: language, ofType: "lproj"),
          let bundle = Bundle(path: path)
    else { return module }
    return bundle
}()
