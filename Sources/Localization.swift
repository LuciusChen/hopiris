import Foundation

func localized(_ key: String, _ arguments: CVarArg...) -> String {
  let text = Bundle.main.localizedString(forKey: key, value: nil, table: nil)
  return arguments.isEmpty ? text : String(format: text, locale: Locale.current, arguments: arguments)
}
