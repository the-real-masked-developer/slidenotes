import Foundation

/// Un seul changement de préférence ne doit pas réécrire tous les outils.
/// Les tableaux et dictionnaires property-list sont comparés par valeur.
enum PreferenceWriter {
    @discardableResult
    static func setIfChanged(_ value: Any?, key: String, in defaults: UserDefaults) -> Bool {
        let existing = defaults.object(forKey: key)
        if let value {
            if let old = existing as? NSObject, let new = value as? NSObject, old.isEqual(new) {
                return false
            }
            defaults.set(value, forKey: key)
        } else {
            guard existing != nil else { return false }
            defaults.removeObject(forKey: key)
        }
        return true
    }
}
