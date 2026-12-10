// SPDX-License-Identifier: GPL-3.0-or-later

import Foundation

/// The ownership confirmation asked before Nintendo Switch games join the library.
/// Only a copy of a game the player owns (their own cartridge, or an eShop purchase
/// dumped from their console) may be added; a downloaded copy is not allowed, even
/// for an owned game. Games found in the Astris library are not asked about: they were
/// added in Astris, not here. Pure: the view shows the texts and acts on the split.
enum SwitchOwnership {

    /// Files dropped or picked together, split into the Switch games that need the
    /// confirmation and everything else, which is added at once. Order is kept.
    static func split(_ urls: [URL], switchExtensions: Set<String>) -> (switchGames: [URL], others: [URL]) {
        var games: [URL] = [], others: [URL] = []
        for url in urls {
            if switchExtensions.contains(url.pathExtension.lowercased()) { games.append(url) }
            else { others.append(url) }
        }
        return (games, others)
    }

    static func title(count: Int) -> String {
        count == 1 ? String(localized: "Add this Switch game?") : String(localized: "Add these \(count) Switch games?")
    }

    static func message(names: [String]) -> String {
        let what = names.count == 1 ? String(localized: "“\(names[0])”") + "\n\n" : ""
        return what + String(localized: "Only add games you own: a copy of your own cartridge, or of a game bought on the eShop, made from your console. A downloaded copy is not allowed, even if you own the game.")
    }

    static func confirmLabel(count: Int) -> String {
        count == 1 ? String(localized: "It’s a copy of a game I own") : String(localized: "They’re copies of games I own")
    }

    static func refuseLabel(count: Int) -> String {
        count == 1 ? String(localized: "Don’t Add It") : String(localized: "Don’t Add Them")
    }
}
