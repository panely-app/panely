import SwiftUI

/// Symbols offered for a project or a group: ones that fit how work is usually sorted.
let appearanceIcons: [(name: String, symbol: String)] = [
    ("Folder", "folder"), ("Star", "star"), ("Heart", "heart"), ("Work", "briefcase"),
    ("Code", "chevron.left.forwardslash.chevron.right"), ("Server", "server.rack"), ("Cloud", "cloud"),
    ("Globe", "globe"), ("Phone", "iphone"), ("Game", "gamecontroller"), ("Tools", "wrench.and.screwdriver"),
    ("Flask", "flask"), ("Archive", "archivebox"), ("Flag", "flag"), ("Bolt", "bolt"), ("Home", "house"),
]

/// "Icon" submenu; `defaultTitle` is what going back to the automatic look is called.
struct IconMenu: View {
    let current: String?
    var defaultTitle = "Default"
    let choose: (String?) -> Void

    var body: some View {
        Menu("Icon") {
            ForEach(appearanceIcons, id: \.symbol) { item in
                Button { choose(item.symbol) } label: {
                    if current == item.symbol { Label(item.name, systemImage: "checkmark") } else { Label(item.name, systemImage: item.symbol) }
                }
            }
            Divider()
            Button(defaultTitle) { choose(nil) }
        }
    }
}

/// "Color" submenu with the same colors tabs use.
struct ColorMenu: View {
    let current: TabColor?
    var defaultTitle = "Default"
    let choose: (TabColor?) -> Void

    var body: some View {
        Menu("Color") {
            ForEach(TabColor.allCases) { color in
                Button { choose(color) } label: {
                    if current == color { Label(color.name, systemImage: "checkmark") } else { Text(color.name) }
                }
            }
            Divider()
            Button(defaultTitle) { choose(nil) }
        }
    }
}
