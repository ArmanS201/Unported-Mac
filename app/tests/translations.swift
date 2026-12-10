// SPDX-License-Identifier: GPL-3.0-or-later
// Checks that the French translation covers the whole interface.
// The app always ships in English and French: every localizable text found in the
// Swift code must have a line in fr.lproj/Localizable.strings, with the same
// placeholders, and fr.lproj must not keep lines for texts that no longer exist.
//
// Usage: translations <dir of .stringsdata> <Resources dir>
// The .stringsdata files come from `swiftc -emit-localized-strings` (see run.sh).
import Foundation

let args = CommandLine.arguments
guard args.count == 3 else {
    FileHandle.standardError.write("usage: translations <stringsdata dir> <Resources dir>\n".data(using: .utf8)!)
    exit(2)
}
let dataDir = URL(fileURLWithPath: args[1])
let resources = URL(fileURLWithPath: args[2])
var failures = 0

func fail(_ title: String, _ items: [String]) {
    guard !items.isEmpty else { return }
    failures += items.count
    print("  ✗ \(title) (\(items.count)):")
    for item in items.sorted() { print("      \(item)") }
}

/// Keys and values of a .strings file, plus the keys written more than once.
func readStrings(_ url: URL) -> (table: [String: String], duplicates: [String]) {
    guard let data = try? Data(contentsOf: url),
          let table = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: String]
    else {
        print("  ✗ unreadable: \(url.lastPathComponent) in \(url.deletingLastPathComponent().lastPathComponent)")
        failures += 1
        return ([:], [])
    }
    // PropertyListSerialization keeps the last of two identical keys without a word.
    let text = String(decoding: data, as: UTF8.self)
    var seen = Set<String>(), duplicates: [String] = []
    let keyRegex = try! NSRegularExpression(pattern: #"^"((?:[^"\\]|\\.)*)"\s*="#, options: .anchorsMatchLines)
    for m in keyRegex.matches(in: text, range: NSRange(text.startIndex..., in: text)) {
        let key = String(text[Range(m.range(at: 1), in: text)!])
        if !seen.insert(key).inserted { duplicates.append(key) }
    }
    return (table, duplicates)
}

/// Format specifiers of a text, position and flags removed, sorted: "%1$@ … %2$lld"
/// and "%lld … %@" give the same list. "%%" is a literal percent sign, not counted.
func placeholders(_ s: String) -> [String] {
    let regex = try! NSRegularExpression(
        pattern: #"%(?:\d+\$)?[-+ #0']*\d*(?:\.\d+)?((?:hh|h|ll|l|q|z|t|j|L)?[@dDiuUxXoOfFeEgGcCsSpaA%])"#)
    return regex.matches(in: s, range: NSRange(s.startIndex..., in: s))
        .map { String(s[Range($0.range(at: 1), in: s)!]) }
        .filter { $0 != "%" }
        .sorted()
}

// 1. Texts of the Swift code.
struct StringsData: Decodable {
    struct Entry: Decodable { let key: String }
    let source: String
    let tables: [String: [Entry]]
}
var codeKeys: [String: String] = [:]   // key -> first source file using it
let files = (try? FileManager.default.contentsOfDirectory(at: dataDir, includingPropertiesForKeys: nil)) ?? []
for file in files where file.pathExtension == "stringsdata" {
    guard let data = try? Data(contentsOf: file),
          let decoded = try? JSONDecoder().decode(StringsData.self, from: data) else {
        print("  ✗ unreadable: \(file.lastPathComponent)"); failures += 1; continue
    }
    for (table, entries) in decoded.tables {
        guard table == "Localizable" else {
            fail("texts in a table other than Localizable (\(table))", entries.map(\.key)); continue
        }
        for e in entries where codeKeys[e.key] == nil {
            codeKeys[e.key] = (decoded.source as NSString).lastPathComponent
        }
    }
}
if codeKeys.isEmpty {
    print("  ✗ no text extracted from the Swift code: the extraction step failed")
    exit(1)
}

// 2. French table against the code.
let (fr, frDuplicates) = readStrings(resources.appendingPathComponent("fr.lproj/Localizable.strings"))
fail("lines written twice in fr.lproj/Localizable.strings", frDuplicates)
fail("texts with no French line in fr.lproj/Localizable.strings",
     codeKeys.keys.filter { fr[$0] == nil }.map { "\"\($0)\"  (\(codeKeys[$0]!))" })
fail("French lines for texts that are no longer in the code (remove them)",
     fr.keys.filter { codeKeys[$0] == nil }.map { "\"\($0)\"" })
fail("French lines whose placeholders differ from the English text",
     fr.compactMap { key, value in
         codeKeys[key] != nil && placeholders(key) != placeholders(value)
             ? "\"\(key)\" = \"\(value)\"" : nil
     })
fail("empty French lines", fr.filter {
    !$0.key.isEmpty && $0.value.trimmingCharacters(in: .whitespaces).isEmpty
}.map { "\"\($0.key)\"" })

// 3. InfoPlist.strings: the same keys in both languages.
let (enInfo, enInfoDuplicates) = readStrings(resources.appendingPathComponent("en.lproj/InfoPlist.strings"))
let (frInfo, frInfoDuplicates) = readStrings(resources.appendingPathComponent("fr.lproj/InfoPlist.strings"))
fail("lines written twice in InfoPlist.strings", enInfoDuplicates + frInfoDuplicates)
fail("keys of en.lproj/InfoPlist.strings missing in fr.lproj", enInfo.keys.filter { frInfo[$0] == nil })
fail("keys of fr.lproj/InfoPlist.strings missing in en.lproj", frInfo.keys.filter { enInfo[$0] == nil })

if failures > 0 {
    print("\nFrench translation: \(failures) problem(s). The app always ships in English and French (see CONTRIBUTING.md, \"Interface text\").")
    exit(1)
}
print("  ✓ French translation complete: \(codeKeys.count) texts, \(enInfo.count) InfoPlist keys")
